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
/// - com o app em segundo plano, quem traz a Live Activity é o convite: uma
///   notificação no começo da carga ou da descarga; um toque abre o app e ela começa.
/// - ao terminar, mostra o resumo ("Entregou 12 Wh em 40 min") e some sozinha
///   N minutos depois, mesmo com o ESP32 já dormindo (fim com data de saída).
/// - v9.3: pela internet o app não acorda em segundo plano. A atividade nasce com código de push;
///   o app manda o código ao Worker (batt.frx9.com), e o Worker atualiza pela Apple (APNs) a cada
///   envio do ESP32, com a mesma conta daqui. Enquanto o app atualiza sozinho (Bluetooth, ou app
///   aberto pela internet), o Worker fica quieto.
@MainActor
final class AtividadeAoVivo: ObservableObject {

    static let shared = AtividadeAoVivo()
    private init() {}

    @Published private(set) var rodando = false
    @Published private(set) var falha: String?
    /// v9.3: código de push da atividade (hex). nil = sem atividade ou o iOS ainda não deu.
    @Published private(set) var tokenPush: String?
    /// Mudou o código (atual, anterior): o Conversor avisa o Worker.
    var aoMudarToken: ((String?, String?) -> Void)?
    private var tarefaToken: Task<Void, Never>?

    /// Começa sozinha ao abrir o app com o conversor alimentando ou carregando.
    @Published var automatica: Bool = UserDefaults.standard.object(forKey: "laAuto") as? Bool ?? true {
        didSet { UserDefaults.standard.set(automatica, forKey: "laAuto") }
    }
    /// Minutos que ela fica na tela depois que a carga ou a descarga termina.
    @Published var minutosDepois: Int = UserDefaults.standard.object(forKey: "laSome") as? Int ?? 5 {
        didSet { UserDefaults.standard.set(minutosDepois, forKey: "laSome") }
    }

    var permitidaNoSistema: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    /// Vale mandar o convite: não há Live Activity, o app está fechado e ela poderia começar.
    var querConvite: Bool { activity == nil && !appAtivo && automatica && permitidaNoSistema }

    static let nome = "DeWalt 20V"
    private static let renovarApos: TimeInterval = 7 * 3600
    private static let intervaloMinimo: TimeInterval = 4
    private static let pulsacao: TimeInterval = 30
    private static let validade: TimeInterval = 120
    private static let semConexaoMax: TimeInterval = 10 * 60

    private var activity: Activity<AdaptadorAtributos>?
    private var ultimoEstado: AdaptadorAtributos.ContentState?
    private var ultimoEnvio = Date.distantPast
    private var inicioAtividade: Date?
    private var appAtivo = false
    /// A pessoa encerrou (aqui ou na tela de bloqueio): não volta sozinha até a sessão acabar.
    private var dispensada = false

    private var ultimaTel: Telemetria?
    private var ultimoTempo: TimeInterval?
    private var paradoDesde: Date?
    private var semConexaoDesde: Date?

    // Estado firme (4 s seguidos): a negociação do PD passa por 0 A e não pode virar fim de sessão.
    private var firme = -1
    private var candidato = -1
    private var candidatoDesde = Date.distantPast
    private var baseCandidato = 0.0
    private var baseEnergia = 0.0
    private var resumo: String?
    private var ancoraEstado = -1
    private var ancoraFim: Date?
    private var ancoraInicio: Date?

    // MARK: Ciclo de vida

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
        activity = primeira
        observaToken(primeira)
        inicioAtividade = UserDefaults.standard.object(forKey: "laInicio") as? Date ?? Date()
        rodando = true
        for sobra in vivas.dropFirst() {
            Task { await sobra.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func iniciarManual() {
        dispensada = false
        if !Self.ativo(firme) { paradoDesde = Date() }   // o prazo para sumir conta a partir de agora
        guard let t = ultimaTel else { falha = "Sem dados do conversor ainda."; return }
        if activity == nil { inicia(t) }
    }

    func encerrarManual() {
        dispensada = true
        encerra()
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

        if estado != candidato {
            candidato = estado
            candidatoDesde = agora
            baseCandidato = Self.contador(t, estado)
        }
        if estado != firme, agora.timeIntervalSince(candidatoDesde) >= 4 {
            mudouFirme(de: firme, para: estado, t)
            firme = estado
        }

        // terminou há N minutos (e o ESP32 ainda não dormiu): sai da tela
        if !Self.ativo(firme), firme >= 0, let p = paradoDesde,
           agora.timeIntervalSince(p) > Double(minutosDepois) * 60 {
            if activity != nil { encerra() }
            return
        }

        if activity != nil {
            envia(monta(t, estado: estado, tempo: tempo))
        } else {
            tentaIniciarSozinha(t)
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
        verificaSeAcabou()
        if let d = semConexaoDesde, Date().timeIntervalSince(d) > Self.semConexaoMax {
            semConexaoDesde = nil
            encerra()
        }
    }

    // MARK: Interno

    private static func ativo(_ e: Int) -> Bool {
        e == AdaptadorAtributos.alimentando || e == AdaptadorAtributos.carregando
    }

    private static func contador(_ t: Telemetria, _ e: Int) -> Double {
        e == AdaptadorAtributos.carregando ? t.eEntrouBat : t.eSaida     // v9.4: com a USB-A
    }

    private func mudouFirme(de antes: Int, para depois: Int, _ t: Telemetria) {
        if Self.ativo(depois) {
            // sessão nova (inclusive troca direta de alimentar para carregar)
            baseEnergia = baseCandidato
            inicioSessao = candidatoDesde
            resumo = nil
            paradoDesde = nil
            return
        }
        // acabou (ou começou parado)
        if paradoDesde == nil { paradoDesde = candidatoDesde }
        dispensada = false
        if Self.ativo(antes) {
            let wh = max(0, Self.contador(t, antes) - baseEnergia)
            let ultimo = ultimoEstado
            let duracao = candidatoDesde.timeIntervalSince(inicioSessao ?? candidatoDesde)
            if antes == AdaptadorAtributos.carregando {
                resumo = "Carregou \(Fmt.wh(wh)) em \(Fmt.duracao(duracao))" + ((ultimo?.cheia ?? false) ? " · cheia" : "")
            } else {
                resumo = "Entregou \(Fmt.wh(wh)) em \(Fmt.duracao(duracao))"
            }
        }
    }

    /// Quando a sessão firme começou (para a duração do resumo).
    private var inicioSessao: Date?

    private func tentaIniciarSozinha(_ t: Telemetria) {
        guard appAtivo, automatica, !dispensada else { return }
        let e = Self.codigo(t)
        guard e == AdaptadorAtributos.alimentando || e == AdaptadorAtributos.carregando else { return }
        inicia(t)
    }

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
            if let a = activity { observaToken(a) }
            inicioAtividade = Date()
            UserDefaults.standard.set(inicioAtividade, forKey: "laInicio")
            ultimoEstado = estado
            ultimoEnvio = Date()
            rodando = true
            falha = nil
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
            dispensada = true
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
                let h = d.map { String(format: "%02x", $0) }.joined()
                let antes = self.tokenPush
                guard h != antes else { continue }
                self.tokenPush = h
                self.aoMudarToken?(h, antes)
            }
        }
    }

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
                || s.cheia != u.cheia || s.ventoinha != u.ventoinha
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
            if contador < baseEnergia { baseEnergia = contador }   // contadores zeraram
        } else if contador < baseCandidato {
            baseCandidato = contador
        }
        let base = Self.ativo(firme) ? baseEnergia : baseCandidato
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
            iA: duas ? t.usbaA : nil)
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
