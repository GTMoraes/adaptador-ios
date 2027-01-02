import ActivityKit
import Foundation

/// Cria, atualiza e encerra a Live Activity.
///
/// Regras do iOS que mandam aqui (as mesmas do ChargeSpeed):
/// - criar (`Activity.request`) só com o app na frente; em segundo plano falha
///   com "visibility". Atualizar pode em segundo plano, e o Bluetooth acorda o
///   app a cada pacote, então os números seguem andando com a tela bloqueada.
/// - o iOS encerra qualquer Live Activity depois de 8 h. Com o app aberto depois
///   de 7 h, ela é trocada por uma nova.
/// - o tempo restante vai como data: o iOS anda com a contagem sozinho, e ela só
///   é recalculada quando a previsão muda de verdade (senão fica tremendo).
/// - 1.3: com o app fechado, quem começa é a Apple (push-to-start), a pedido do Worker. Quem pede ao Worker é este
///   app, que o iOS acorda quando o adaptador aparece no Bluetooth; ou ninguém: o próprio Worker, quando o adaptador
///   está no Wi-Fi. Se não der (sem internet, por exemplo), vai o convite: uma notificação; um toque abre o app e ela
///   começa.
/// - ao terminar, mostra o resumo ("Entregou 12 Wh em 40 min") e some sozinha
///   N minutos depois, mesmo com o ESP32 já dormindo (fim com data de saída).
/// - v9.3: pela internet o app não acorda em segundo plano. A atividade nasce com código de push;
///   o app manda o código ao Worker (batt.frx9.com), e o Worker atualiza pela Apple (APNs) a cada
///   envio do ESP32, com a mesma conta daqui. Enquanto o app atualiza sozinho (Bluetooth, ou app
///   aberto pela internet), o Worker fica quieto.
///
/// 1.3: o iOS pode encerrar o app no meio de uma sessão e acordá-lo de novo no pacote seguinte. A sessão (quando
/// começou, a energia de partida, se a pessoa dispensou) fica guardada no aparelho para ele continuar de onde estava.
@MainActor
final class AtividadeAoVivo: ObservableObject {

    static let shared = AtividadeAoVivo()
    private init() {
        if let d = UserDefaults.standard.data(forKey: "laSessao"),
           let x = try? JSONDecoder().decode(SessaoLA.self, from: d) { sessao = x }
    }

    @Published private(set) var rodando = false
    @Published private(set) var falha: String?
    /// v9.3: código de push da atividade (hex). nil = sem atividade ou o iOS ainda não deu.
    @Published private(set) var tokenPush: String?
    /// Mudou o código (atual, anterior): o Conversor avisa o Worker.
    var aoMudarToken: ((String?, String?) -> Void)?
    private var tarefaToken: Task<Void, Never>?

    /// 1.3: o código com que a Apple começa a atividade com o app fechado. Guardado: o iOS nem sempre o repete ao abrir.
    @Published private(set) var codigoInicio: String? = UserDefaults.standard.string(forKey: "laCodigoInicio")
    /// O código, a chave "Começar sozinha" ou o tempo na tela mudou: o Conversor conta ao Worker.
    var aoMudarInicio: (() -> Void)?
    /// Começou uma sessão com o app fechado: o Conversor pede a atividade ao Worker.
    var aoPrecisarComecar: ((AdaptadorAtributos.ContentState, Telemetria) -> Void)?
    /// A Apple aceitou o pedido e mesmo assim nada apareceu: o Conversor manda o convite.
    var aoNaoAparecer: ((Telemetria) -> Void)?
    /// A atividade apareceu: o convite, se foi, não serve mais.
    var aoAparecer: (() -> Void)?
    private var observando = false

    /// Começa sozinha com o conversor alimentando ou carregando (com o app aberto ou, pela Apple, fechado).
    @Published var automatica: Bool = UserDefaults.standard.object(forKey: "laAuto") as? Bool ?? true {
        didSet { UserDefaults.standard.set(automatica, forKey: "laAuto"); aoMudarInicio?() }
    }
    /// Minutos que ela fica na tela depois que a carga ou a descarga termina.
    @Published var minutosDepois: Int = UserDefaults.standard.object(forKey: "laSome") as? Int ?? 5 {
        didSet { UserDefaults.standard.set(minutosDepois, forKey: "laSome"); aoMudarInicio?() }
    }

    var permitidaNoSistema: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    /// Vale mandar o convite: não há Live Activity, o app está fechado e ela poderia começar.
    var querConvite: Bool { activity == nil && !appAtivo && automatica && permitidaNoSistema }
    /// Com o app fechado, é ela (ou o convite) que avisa o começo: o aviso simples não precisa ir junto.
    var avisaOComeco: Bool { !appAtivo && automatica && permitidaNoSistema }

    static let nome = "DeWalt 20V"
    private static let renovarApos: TimeInterval = 7 * 3600
    private static let intervaloMinimo: TimeInterval = 4
    private static let pulsacao: TimeInterval = 30
    private static let validade: TimeInterval = 120
    private static let semConexaoMax: TimeInterval = 10 * 60
    /// Com o app fechado: espera a negociação do USB-C assentar antes de pedir a atividade.
    private static let esperaInicio: TimeInterval = 6
    /// Um aparelho já cheio dá "carguinhas": parado há menos que isto, a saída só chama depois de entregar 0,3 Wh.
    private static let quieto: TimeInterval = 15 * 60
    private static let minimoWh = 0.3
    /// A Apple aceitou o pedido: tempo para a atividade aparecer, antes do convite.
    private static let esperaAparecer: TimeInterval = 25

    private var activity: Activity<AdaptadorAtributos>?
    private var ultimoEstado: AdaptadorAtributos.ContentState?
    private var ultimoEnvio = Date.distantPast
    private var inicioAtividade: Date?
    private var appAtivo = false
    private var pedidoEm: Date?
    private var procurouEm = Date.distantPast

    /// Uma carga ou uma descarga, do começo ao fim. Guardada no aparelho (veja o alto do arquivo).
    private struct SessaoLA: Codable {
        var tipo = -1                       // alimentando ou carregando; -1 = nunca houve
        var inicio = Date.distantPast
        var base = 0.0                      // o contador de energia quando começou
        var vista = Date.distantPast        // o último pacote com ela em andamento
        var sono = 0                        // quanto o ESP32 tinha dormido até ali: ele só dorme depois que ela acaba
        var fim: Date?                      // nil = em andamento
        /// A pessoa encerrou (aqui ou na tela de bloqueio): não volta sozinha até a sessão acabar.
        var dispensada = false
        /// A atividade (ou o convite) desta sessão já foi pedida.
        var chamada = false
        /// Aparelho recém-conectado: chama logo, sem esperar 0,3 Wh.
        var nova = true
    }
    private var sessao = SessaoLA() { didSet { sessaoMudou = true } }
    private var sessaoMudou = false
    private var sessaoGuardadaEm = Date.distantPast
    private var pacoteEm = Date.distantPast

    private var ultimaTel: Telemetria?
    private var ultimoTempo: TimeInterval?
    private var paradoDesde: Date?
    private var semConexaoDesde: Date?
    private var verificouEm = Date.distantPast

    // Estado firme (4 s seguidos): a negociação do PD passa por 0 A e não pode virar fim de sessão.
    private var firme = -1
    private var candidato = -1
    private var candidatoDesde = Date.distantPast
    private var baseCandidato = 0.0
    private var resumo: String?
    private var ancoraEstado = -1
    private var ancoraFim: Date?
    private var ancoraInicio: Date?

    // MARK: Ciclo de vida

    /// 1.3: na abertura do processo, com ou sem tela. O iOS abre o app em segundo plano quando a Apple começa a
    /// atividade: dali saem o código para ela andar e a própria atividade.
    func observa() {
        guard !observando else { return }
        observando = true
        adota()
        Task { @MainActor [weak self] in
            for await d in Activity<AdaptadorAtributos>.pushToStartTokenUpdates {
                guard let self else { return }
                let h = Self.hexa(d)
                if h != self.codigoInicio {
                    self.codigoInicio = h
                    UserDefaults.standard.set(h, forKey: "laCodigoInicio")
                }
                self.aoMudarInicio?()
            }
        }
        Task { @MainActor [weak self] in
            for await a in Activity<AdaptadorAtributos>.activityUpdates { self?.chegou(a) }
        }
    }

    /// Uma atividade nova no iPhone: a que a Apple começou, ou a que o próprio app acabou de criar.
    private func chegou(_ a: Activity<AdaptadorAtributos>) {
        verificaSeAcabou()
        guard a.activityState == .active || a.activityState == .stale else { return }
        guard let atual = activity else { assume(a); return }
        // as duas pontas ao mesmo tempo (o app abriu com o pedido a caminho): fica a que já estava
        if atual.id != a.id { Task { await a.end(nil, dismissalPolicy: .immediate) } }
    }

    private func assume(_ a: Activity<AdaptadorAtributos>) {
        activity = a
        ultimoEstado = a.content.state
        ultimoEnvio = .distantPast
        marcaInicio(a)
        rodando = true
        falha = nil
        pedidoEm = nil
        sessao.chamada = true
        guardaSessao()
        observaToken(a)
        // parada há tempo (o app foi fechado à força, por exemplo): sem notícia do adaptador em 20 s, sai da tela (verifica)
        let vista = a.content.state.atualizado
        if Date().timeIntervalSince(vista) > Self.semConexaoMax { semConexaoDesde = vista }
        aoAparecer?()
    }

    /// Quando esta atividade começou (o iOS não diz): para a troca depois de 7 h.
    private func marcaInicio(_ a: Activity<AdaptadorAtributos>) {
        let d = UserDefaults.standard
        if d.string(forKey: "laId") != a.id || d.object(forKey: "laInicio") == nil {
            d.set(a.id, forKey: "laId")
            d.set(Date(), forKey: "laInicio")
        }
        inicioAtividade = d.object(forKey: "laInicio") as? Date
    }

    func appFicouAtivo(_ ativo: Bool) {
        appAtivo = ativo
        guard ativo else { return }
        adota()
        // Troca por uma nova antes do corte das 8 h.
        if let ini = inicioAtividade, Date().timeIntervalSince(ini) > Self.renovarApos, let t = ultimaTel {
            encerra()
            inicia(t)
        } else if activity == nil, let t = ultimaTel {
            tentaIniciarSozinha(t)
        }
    }

    /// Reassume a atividade que já está na tela (app relançado). Sem isso o app
    /// criaria uma segunda, e a antiga ficaria congelada.
    func adota() {
        verificaSeAcabou()
        guard activity == nil else { return }
        let vivas = Activity<AdaptadorAtributos>.activities.filter {
            $0.activityState == .active || $0.activityState == .stale
        }
        guard let primeira = vivas.first else { return }
        assume(primeira)
        for sobra in vivas.dropFirst() {
            Task { await sobra.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func iniciarManual() {
        sessao.dispensada = false
        if !Self.ativo(firme) { paradoDesde = Date() }   // o prazo para sumir conta a partir de agora
        guard let t = ultimaTel else { falha = "Sem dados do conversor ainda."; return }
        adota()
        if activity == nil { inicia(t) }
    }

    func encerrarManual() {
        dispensou()
        encerra()
    }

    /// Só conta com a carga ou a descarga em andamento: tirar da tela o resumo de uma que acabou não vale para a próxima.
    private func dispensou() {
        guard Self.ativo(firme) || Self.ativo(candidato) else { return }
        sessao.dispensada = true
        guardaSessao()
    }

    // MARK: Dados

    /// Chamado a cada pacote novo do conversor.
    func recebeu(_ t: Telemetria, tempo: TimeInterval?) {
        ultimaTel = t
        ultimoTempo = tempo
        semConexaoDesde = nil
        verificaSeAcabou()

        let estado = Self.codigo(t)
        let agora = Date()

        if agora.timeIntervalSince(pacoteEm) > 60 { alcanca(t, agora) }
        pacoteEm = agora
        if estado != candidato {
            candidato = estado
            candidatoDesde = agora
            baseCandidato = Self.contador(t, estado)
        }
        if estado != firme, agora.timeIntervalSince(candidatoDesde) >= 4 {
            mudouFirme(de: firme, para: estado, t)
            firme = estado
        }

        // terminou há N minutos (e o ESP32 ainda não dormiu): sai da tela. Com algo começando agora, não: a atividade
        // pode ser a que a Apple acabou de criar para isso
        if !Self.ativo(firme), !Self.ativo(estado), firme >= 0, let p = paradoDesde,
           agora.timeIntervalSince(p) > Double(minutosDepois) * 60 {
            if activity != nil { encerra() }
            return
        }

        if Self.ativo(firme), estado == firme {
            sessao.vista = agora
            sessao.sono = t.segDormindo
            if agora.timeIntervalSince(sessaoGuardadaEm) > 30 { guardaSessao() }
        }

        if activity != nil {
            envia(monta(t, estado: estado, tempo: tempo))
        } else if appAtivo {
            tentaIniciarSozinha(t)
        } else {
            tentaPelaApple(t)
        }
    }

    /// O ESP32 vai dormir porque está tudo parado. Daqui em diante o app não recebe nada,
    /// então ela termina agora, com o resumo, e o próprio iOS tira da tela no horário certo.
    func conversorDormiu() {
        verificaSeAcabou()
        guard let a = activity else { return }
        guard var s = ultimoEstado ?? ultimaTel.map({ monta($0, estado: AdaptadorAtributos.repouso, tempo: nil) })
        else { encerra(); return }
        s.estado = AdaptadorAtributos.repouso
        s.pUsbc = 0
        s.pBat = 0
        s.iUsbc = 0
        s.portaSaida = nil
        s.pA = nil; s.vA = nil; s.iA = nil
        s.fim = nil
        s.inicioFim = nil
        s.energiaSessao = 0
        s.resumo = resumo
        s.atualizado = Date()
        let ate = (paradoDesde ?? Date()).addingTimeInterval(Double(minutosDepois) * 60)
        largaToken()
        activity = nil
        ultimoEstado = nil
        inicioAtividade = nil
        rodando = false
        UserDefaults.standard.removeObject(forKey: "laInicio")
        let politica: ActivityUIDismissalPolicy = ate > Date() ? .after(ate) : .immediate
        let final = s
        Task { await a.end(ActivityContent(state: final, staleDate: nil), dismissalPolicy: politica) }
    }

    /// O Bluetooth caiu: mostra "sem conexão" com os últimos números.
    func semConexao() {
        guard activity != nil, var s = ultimoEstado else { return }
        if semConexaoDesde == nil { semConexaoDesde = Date() }
        s.estado = AdaptadorAtributos.semConexao
        s.fim = nil
        s.inicioFim = nil
        envia(s, forcar: true)
    }

    /// Chamado de tempos em tempos pelo app.
    func verifica() {
        adota()                                 // com uma em mãos, só confere se ela acabou
        // 1.3: o app estava suspenso e acordou: quase sempre porque o adaptador voltou. Espera os pacotes dele.
        let agora = Date()
        if let d = semConexaoDesde, agora.timeIntervalSince(verificouEm) > 30 {
            semConexaoDesde = max(d, agora.addingTimeInterval(20 - Self.semConexaoMax))
        }
        verificouEm = agora
        if let d = semConexaoDesde, agora.timeIntervalSince(d) > Self.semConexaoMax {
            semConexaoDesde = nil
            encerra()
            sessao.chamada = false              // se ele voltar com a sessão ainda andando, ela vem de novo
            guardaSessao()
        }
    }

    // MARK: Interno

    private static func ativo(_ e: Int) -> Bool {
        e == AdaptadorAtributos.alimentando || e == AdaptadorAtributos.carregando
    }

    private static func contador(_ t: Telemetria, _ e: Int) -> Double {
        e == AdaptadorAtributos.carregando ? t.eEntrouBat : t.eSaida     // v9.4: com a USB-A
    }

    /// 1.3: o primeiro pacote depois de um tempo sem nenhum (o adaptador longe, ou o app fora da memória). A sessão que
    /// estava em andamento é a que a atividade mostra, se o Worker a seguiu nesse tempo, ou a daqui.
    private func alcanca(_ t: Telemetria, _ agora: Date) {
        let parado = Double(t.repousoMin) * 60
        if let u = activity?.content.state, u.atualizado.timeIntervalSince(sessao.vista) > 60, u.atualizado > pacoteEm {
            if Self.ativo(u.estado) {
                // o que passou desde a última atualização dele, na mesma potência
                let desde = max(0, agora.timeIntervalSince(u.atualizado) - parado)
                let wh = u.energiaSessao + (u.estado == AdaptadorAtributos.carregando ? u.pBat : u.pUsbc) * desde / 3600
                sessao = SessaoLA(tipo: u.estado, inicio: u.inicioSessao ?? u.atualizado,
                                  base: max(0, Self.contador(t, u.estado) - wh), vista: u.atualizado, sono: t.segDormindo,
                                  chamada: true)
                continua()
            } else if let r = u.resumo {
                resumo = r                      // ele estava lá e viu o fim
                firme = u.estado
                paradoDesde = agora.addingTimeInterval(-parado)
            }
            return
        }
        guard Self.ativo(sessao.tipo), sessao.fim == nil else { return }
        if t.segDormindo == sessao.sono, Self.contador(t, sessao.tipo) >= sessao.base - 0.001 {
            if firme < 0 { continua() }         // o iOS encerrou o app no meio dela
        } else {
            // o ESP32 dormiu desde então, ou os contadores zeraram (outra bateria): aquela acabou, e o que houver é novo
            sessao.fim = sessao.vista
            if firme >= 0 { firme = AdaptadorAtributos.parado; candidato = firme }
        }
    }

    /// A sessão segue, sem esperar os 4 s: se ela já acabou, os próximos pacotes dizem.
    private func continua() {
        firme = sessao.tipo
        candidato = sessao.tipo
        candidatoDesde = sessao.inicio
        resumo = nil
        paradoDesde = nil
    }

    private func mudouFirme(de antes: Int, para depois: Int, _ t: Telemetria) {
        defer { guardaSessao() }
        if Self.ativo(depois) {
            // sessão nova (inclusive troca direta de alimentar para carregar)
            let parada = candidatoDesde.timeIntervalSince(sessao.fim ?? sessao.vista)
            sessao = SessaoLA(tipo: depois, inicio: candidatoDesde, base: baseCandidato, vista: candidatoDesde, sono: t.segDormindo,
                              dispensada: antes >= 0 && sessao.dispensada, chamada: activity != nil,
                              nova: depois == AdaptadorAtributos.carregando || depois != sessao.tipo || parada >= Self.quieto)
            resumo = nil
            paradoDesde = nil
            return
        }
        // acabou (ou começou parado)
        if paradoDesde == nil { paradoDesde = candidatoDesde }
        sessao.dispensada = false
        pedidoEm = nil
        guard Self.ativo(antes), sessao.fim == nil else { return }
        // sem pacotes há mais de 1 min, ela acabou no caminho: o ESP32 conta os minutos parado
        var fim = candidatoDesde
        if fim.timeIntervalSince(sessao.vista) > 60 { fim = max(sessao.vista, fim.addingTimeInterval(-Double(t.repousoMin) * 60)) }
        sessao.fim = fim
        let wh = max(0, Self.contador(t, antes) - sessao.base)
        let duracao = fim.timeIntervalSince(sessao.inicio)
        if antes == AdaptadorAtributos.carregando {
            resumo = "Carregou \(Fmt.wh(wh)) em \(Fmt.duracao(duracao))" + ((ultimoEstado?.cheia ?? false) ? " · cheia" : "")
        } else {
            resumo = "Entregou \(Fmt.wh(wh)) em \(Fmt.duracao(duracao))"
        }
    }

    private func guardaSessao() {
        guard sessaoMudou, let d = try? JSONEncoder().encode(sessao) else { return }
        sessaoMudou = false
        sessaoGuardadaEm = Date()
        UserDefaults.standard.set(d, forKey: "laSessao")
    }

    private func tentaIniciarSozinha(_ t: Telemetria) {
        guard appAtivo, automatica, !sessao.dispensada else { return }
        let e = Self.codigo(t)
        guard e == AdaptadorAtributos.alimentando || e == AdaptadorAtributos.carregando else { return }
        adota()                                 // o iOS pode demorar a contar ao app recém-aberto de uma que já está na tela
        if activity == nil { inicia(t) }
    }

    /// 1.3: com o app fechado, o iOS não deixa criar a atividade: o Worker pede à Apple. Uma vez por sessão.
    private func tentaPelaApple(_ t: Telemetria) {
        let agora = Date()
        if let p = pedidoEm, agora.timeIntervalSince(p) > Self.esperaAparecer {
            pedidoEm = nil
            aoNaoAparecer?(t)
            return
        }
        // pode já haver uma: a que o Worker começou, ou a de antes, que o iOS demorou a contar ao app recém-aberto
        if agora.timeIntervalSince(procurouEm) >= 5 {
            procurouEm = agora
            adota()
            if activity != nil { envia(monta(t, estado: Self.codigo(t), tempo: ultimoTempo)); return }
        }
        guard automatica, !sessao.dispensada, !sessao.chamada, Self.ativo(firme), Self.codigo(t) == firme,
              agora.timeIntervalSince(sessao.inicio) >= Self.esperaInicio,
              sessao.nova || Self.contador(t, firme) - sessao.base >= Self.minimoWh,
              permitidaNoSistema else { return }
        sessao.chamada = true
        guardaSessao()
        aoPrecisarComecar?(monta(t, estado: firme, tempo: ultimoTempo), t)
    }

    /// A sessão em andamento, para o Worker seguir a mesma conta quando o app sair de perto.
    var paraOWorker: [String: Any]? {
        guard Self.ativo(firme), sessao.fim == nil else { return nil }
        let base: Double = (sessao.base * 1000).rounded() / 1000
        let ini = Int(sessao.inicio.timeIntervalSince1970)
        return ["e": firme, "base": base, "ini": ini]
    }

    /// A Apple aceitou: a atividade deve aparecer em segundos.
    func pedidoAceito() { if activity == nil { pedidoEm = Date() } }

    private func inicia(_ t: Telemetria) {
        guard appAtivo else { falha = "Abra o app para começar a Live Activity."; return }
        guard permitidaNoSistema else {
            falha = "As Live Activities estão desligadas para o Adaptador em Ajustes do iPhone."
            return
        }
        // tira da tela uma que terminou e ainda está esperando a hora de sair
        for velha in Activity<AdaptadorAtributos>.activities where velha.activityState == .ended {
            Task { await velha.end(nil, dismissalPolicy: .immediate) }
        }
        let estado = monta(t, estado: Self.codigo(t), tempo: ultimoTempo)
        let conteudo = ActivityContent(state: estado, staleDate: Date().addingTimeInterval(Self.validade))
        do {
            // com código de push (v9.3); se o iOS recusar (app sem a permissão de push), sem ele
            if let a = try? Activity.request(attributes: AdaptadorAtributos(nome: Self.nome), content: conteudo,
                                             pushType: .token) {
                activity = a
            } else {
                activity = try Activity.request(attributes: AdaptadorAtributos(nome: Self.nome), content: conteudo,
                                                pushType: nil)
            }
            if let a = activity { observaToken(a); marcaInicio(a) }
            ultimoEstado = estado
            ultimoEnvio = Date()
            rodando = true
            falha = nil
            pedidoEm = nil
            sessao.chamada = true
            guardaSessao()
        } catch {
            activity = nil
            rodando = false
            falha = "O iOS recusou: \(error.localizedDescription)"
        }
    }

    private func encerra() {
        largaToken()
        let fim = activity
        let ultimo = ultimoEstado
        activity = nil
        ultimoEstado = nil
        inicioAtividade = nil
        rodando = false
        UserDefaults.standard.removeObject(forKey: "laInicio")
        guard let fim else { return }
        Task {
            await fim.end(ultimo.map { ActivityContent(state: $0, staleDate: nil) }, dismissalPolicy: .immediate)
        }
    }

    /// A pessoa dispensou na tela de bloqueio, ou o iOS encerrou (8 h).
    private func verificaSeAcabou() {
        guard let a = activity else { return }
        switch a.activityState {
        case .dismissed:
            dispensou()
            largaToken()
            activity = nil
            ultimoEstado = nil
            rodando = false
        case .ended:
            largaToken()
            activity = nil
            ultimoEstado = nil
            rodando = false
        default:
            break
        }
    }

    // MARK: Push (v9.3)

    private func observaToken(_ a: Activity<AdaptadorAtributos>) {
        tarefaToken?.cancel()
        tarefaToken = Task { @MainActor [weak self] in
            for await d in a.pushTokenUpdates {
                guard let self, !Task.isCancelled else { return }
                let h = Self.hexa(d)
                let antes = self.tokenPush
                guard h != antes else { continue }
                self.tokenPush = h
                self.aoMudarToken?(h, antes)
            }
        }
    }

    private static func hexa(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

    private func largaToken() {
        tarefaToken?.cancel()
        tarefaToken = nil
        let antes = tokenPush
        tokenPush = nil
        if antes != nil { aoMudarToken?(nil, antes) }
    }

    private func envia(_ s: AdaptadorAtributos.ContentState, forcar: Bool = false) {
        guard let a = activity else { return }
        let agora = Date()
        if !forcar, let u = ultimoEstado {
            let mudou = s.estado != u.estado || Int(s.soc) != Int(u.soc) || s.fim != u.fim
                || s.cheia != u.cheia || s.ventoinha != u.ventoinha || s.resumo != u.resumo
            let andou = abs(s.pUsbc - u.pUsbc) >= 0.5
            let espera = agora.timeIntervalSince(ultimoEnvio)
            guard mudou || (andou && espera >= Self.intervaloMinimo) || espera >= Self.pulsacao else { return }
        }
        ultimoEstado = s
        ultimoEnvio = agora
        let validade = s.estado == AdaptadorAtributos.semConexao ? agora : agora.addingTimeInterval(Self.validade)
        Task { await a.update(ActivityContent(state: s, staleDate: validade)) }
    }

    private func monta(_ t: Telemetria, estado: Int, tempo: TimeInterval?) -> AdaptadorAtributos.ContentState {
        let agora = Date()
        let ativo = estado == AdaptadorAtributos.alimentando || estado == AdaptadorAtributos.carregando

        // Previsão ancorada: só muda com o estado ou quando erra por mais de 3 min. Ela aparece como hora ("até 22:08"):
        // de um dia para o outro não diria nada.
        if !ativo || t.cargaCompleta || (tempo ?? .infinity) > 23 * 3600 {
            ancoraFim = nil
            ancoraInicio = nil
        } else if let tempo {
            let novo = agora.addingTimeInterval(tempo)
            if estado != ancoraEstado || ancoraFim == nil
                || abs(novo.timeIntervalSince(ancoraFim!)) > max(180, tempo * 0.1) {
                ancoraFim = novo
                ancoraInicio = agora
            }
        }
        ancoraEstado = estado

        // energia da sessão: do começo do estado firme (ou do candidato, nos primeiros 4 s)
        let emSessao = ativo || Self.ativo(firme)
        let tipo = Self.ativo(firme) ? firme : estado
        let contador = Self.contador(t, tipo)
        if Self.ativo(firme) {
            if contador < sessao.base { sessao.base = contador }   // contadores zeraram
        } else if contador < baseCandidato {
            baseCandidato = contador
        }
        let base = Self.ativo(firme) ? sessao.base : baseCandidato
        // v9.4: a USB-A entra na potência das portas; só ela: tensão e corrente dela
        let soA = t.soUsbA
        let porta: String? = t.usbaEmUso && !t.carregando ? (soA ? "USB-A" : "USB-C e A") : nil
        // a USB-A à parte: com a USB-C também saindo, ou carregando pela USB-C com ela ligada
        let duas = ativo && t.usbaEmUso && !soA

        return AdaptadorAtributos.ContentState(
            estado: estado,
            soc: t.soc,
            socValida: t.socValida,
            pUsbc: ativo ? t.pPortas : 0,
            pBat: ativo ? t.pBat : 0,
            vUsbc: soA ? (t.usbaV ?? 0) : t.vsys,
            iUsbc: ativo ? (soA ? t.usbaA : t.isys) : 0,
            vBat: t.vbat,
            eficiencia: t.eficiencia,
            energiaSessao: emSessao ? max(0, contador - base) : 0,
            fim: ancoraFim,
            inicioFim: ancoraInicio,
            cheia: t.cargaCompleta,
            ventoinha: t.ventoinha,
            resumo: emSessao ? nil : resumo,
            atualizado: agora,
            portaSaida: ativo ? porta : nil,
            pA: duas ? t.pUsbA : nil,
            vA: duas ? t.usbaV : nil,
            iA: duas ? t.usbaA : nil,
            inicioSessao: Self.ativo(firme) ? sessao.inicio : nil)
    }

    static func codigo(_ t: Telemetria) -> Int {
        switch t.estado {
        case .saindo:     return AdaptadorAtributos.alimentando
        case .carregando: return AdaptadorAtributos.carregando
        case .parado:     return AdaptadorAtributos.parado
        case .dormindo:   return AdaptadorAtributos.repouso
        }
    }
}
