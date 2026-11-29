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
@MainActor
final class AtividadeAoVivo: ObservableObject {

    static let shared = AtividadeAoVivo()
    private init() {}

    @Published private(set) var rodando = false
    @Published private(set) var falha: String?

    /// Começa sozinha ao abrir o app com o conversor alimentando ou carregando.
    @Published var automatica: Bool = UserDefaults.standard.object(forKey: "laAuto") as? Bool ?? true {
        didSet { UserDefaults.standard.set(automatica, forKey: "laAuto") }
    }
    /// Encerra depois de tantos minutos parado ou em repouso (0 = nunca).
    @Published var minutosParado: Int = UserDefaults.standard.object(forKey: "laParado") as? Int ?? 10 {
        didSet { UserDefaults.standard.set(minutosParado, forKey: "laParado") }
    }

    var permitidaNoSistema: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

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

    private var estadoSessao = -1
    private var baseEnergia = 0.0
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
        inicioAtividade = UserDefaults.standard.object(forKey: "laInicio") as? Date ?? Date()
        rodando = true
        for sobra in vivas.dropFirst() {
            Task { await sobra.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func iniciarManual() {
        dispensada = false
        paradoDesde = Date()   // o prazo de "parado" conta a partir de agora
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

        // energia da sessão: conta a partir de quando o estado começou
        if estado != estadoSessao {
            estadoSessao = estado
            baseEnergia = estado == AdaptadorAtributos.carregando ? t.eEntrouBat : t.eSaiuC
        }

        // parado ou em repouso por muito tempo: encerra; sessão nova pode voltar sozinha
        if estado == AdaptadorAtributos.parado || estado == AdaptadorAtributos.repouso {
            if paradoDesde == nil { paradoDesde = agora }
            dispensada = false
            if minutosParado > 0, let p = paradoDesde,
               agora.timeIntervalSince(p) > Double(minutosParado) * 60 {
                if activity != nil { encerra() }
                return
            }
        } else {
            paradoDesde = nil
        }

        if activity != nil {
            envia(monta(t, estado: estado, tempo: tempo))
        } else {
            tentaIniciarSozinha(t)
        }
    }

    /// O ESP32 vai dormir porque está tudo parado: encerra (volta sozinha ao abrir o app com atividade).
    func conversorDormiu() {
        paradoDesde = nil
        if activity != nil { encerra() }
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
        let estado = monta(t, estado: Self.codigo(t), tempo: ultimoTempo)
        do {
            activity = try Activity.request(
                attributes: AdaptadorAtributos(nome: Self.nome),
                content: ActivityContent(state: estado, staleDate: Date().addingTimeInterval(Self.validade)),
                pushType: nil)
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
            activity = nil
            ultimoEstado = nil
            rodando = false
        case .ended:
            activity = nil
            ultimoEstado = nil
            rodando = false
        default:
            break
        }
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

        // Previsão ancorada: só muda com o estado ou quando erra por mais de 3 min.
        if !ativo || t.cargaCompleta || tempo == nil {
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

        let contador = estado == AdaptadorAtributos.carregando ? t.eEntrouBat : t.eSaiuC
        if contador < baseEnergia { baseEnergia = contador }   // contadores zeraram

        return AdaptadorAtributos.ContentState(
            estado: estado,
            soc: t.soc,
            socValida: t.socValida,
            pUsbc: ativo ? t.pUsbc : 0,
            pBat: ativo ? t.pBat : 0,
            vUsbc: t.vsys,
            iUsbc: ativo ? t.isys : 0,
            vBat: t.vbat,
            eficiencia: t.eficiencia,
            energiaSessao: ativo ? max(0, contador - baseEnergia) : 0,
            fim: ancoraFim,
            inicioFim: ancoraInicio,
            cheia: t.cargaCompleta,
            ventoinha: t.ventoinha,
            atualizado: agora)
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
