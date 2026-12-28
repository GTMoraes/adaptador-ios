import Foundation

// O que o app do iPhone e o do relógio têm em comum: o que o relógio pode pedir, o que recebe de volta e os ajustes que
// o iPhone manda. O pacote vai inteiro, como saiu do ESP32: os dois lados leem com o mesmo Telemetria.parse.

/// O que o relógio pode mandar o adaptador fazer. São os bytes do Bluetooth (FASE2.md); o iPhone só repassa o que
/// estiver nesta lista.
enum Acao: Equatable, Sendable {
    case usbc(Bool)
    /// Desligar e ligar de novo, com a pausa em ms.
    case reiniciarUsbc(Int)
    case tela(Bool)
    /// 0 automática, 1 ligada, 2 desligada.
    case ventoinha(Int)

    var bytes: Data {
        switch self {
        case .usbc(let liga): return Data([0x4C, liga ? 1 : 0])
        case .reiniciarUsbc(let ms): return Data([0x4C, 3, UInt8(max(10, min(100, ms / 10)))])
        case .tela(let acende): return Data([acende ? 0x02 : 0x03])
        case .ventoinha(let modo): return Data([UInt8(0x41 + max(0, min(2, modo)))])
        }
    }

    init?(bytes d: Data) {
        let b = [UInt8](d)
        switch (b.first, b.count) {
        case (0x4C, 2) where b[1] <= 1: self = .usbc(b[1] == 1)
        case (0x4C, 3) where b[1] == 3 && (10...100).contains(b[2]): self = .reiniciarUsbc(Int(b[2]) * 10)
        case (0x02, 1): self = .tela(true)
        case (0x03, 1): self = .tela(false)
        case (0x41, 1), (0x42, 1), (0x43, 1): self = .ventoinha(Int(b[0]) - 0x41)
        default: return nil
        }
    }

    /// Este pacote já mostra o que foi pedido? (Tem de ser um pacote de depois do pedido.)
    func feita(em t: Telemetria) -> Bool {
        switch self {
        case .usbc(let liga): return !t.usbcOcupado && t.usbcDesligada == !liga
        case .reiniciarUsbc: return !t.usbcOcupado && !t.usbcDesligada
        case .tela(let acende): return t.telaLigada == acende
        case .ventoinha(let modo): return t.ventoinhaPedida == modo
        }
    }
}

/// O adaptador num instante: o pacote dele e por onde quem respondeu o alcança.
struct Retrato: Equatable, Sendable {
    /// Como saiu do ESP32. Vazio: quem respondeu não tem nenhum.
    var pacote = Data()
    /// Quando o pacote chegou.
    var em = Date.distantPast
    /// "Bluetooth" ou "internet"; vazio: não alcança o adaptador.
    var via = ""
    /// "ativo", "dormindo" (em repouso profundo) ou "offline" (fora do Bluetooth e da internet: números antigos).
    var situacao = "ativo"
    /// Capacidade e nome da bateria em uso, os do iPhone.
    var capacidadeWh = 72.0
    var bateria = ""
    /// Segundos até acabar (alimentando) ou encher (carregando), pela média do último minuto.
    var tempo: Double?
    /// Gráfico: há quantos segundos, e os W na bateria (+ entrando, − saindo).
    var haS: [Double] = []
    var potencias: [Double] = []
    /// Resposta a uma ação: o adaptador recebeu.
    var feito = false
    var erro: String?

    var dicionario: [String: Any] {
        var d: [String: Any] = ["p": pacote, "em": em.timeIntervalSince1970, "via": via, "sit": situacao,
                                "cap": capacidadeWh, "bat": bateria, "ok": feito]
        if let tempo { d["tempo"] = tempo }
        if !potencias.isEmpty { d["gs"] = haS; d["gw"] = potencias }
        if let erro { d["erro"] = erro }
        return d
    }

    init() {}

    init?(dicionario d: [String: Any]) {
        guard let p = d["p"] as? Data, let em = d["em"] as? Double else { return nil }
        pacote = p
        self.em = Date(timeIntervalSince1970: em)
        via = d["via"] as? String ?? ""
        situacao = d["sit"] as? String ?? "ativo"
        capacidadeWh = d["cap"] as? Double ?? 72
        bateria = d["bat"] as? String ?? ""
        tempo = d["tempo"] as? Double
        haS = d["gs"] as? [Double] ?? []
        potencias = d["gw"] as? [Double] ?? []
        if haS.count != potencias.count { haS = []; potencias = [] }
        feito = d["ok"] as? Bool ?? false
        erro = d["erro"] as? String
    }
}

/// As chaves das mensagens entre o relógio e o iPhone.
enum Pedido {
    static let estado = "estado"
    static let acao = "acao"               // Data: Acao.bytes
    static let grafico = "graf"            // o relógio acabou de abrir e quer os últimos minutos
    /// Hora do pedido: um atrasado não pode desfazer um mais novo.
    static let quando = "quando"
    /// Relógio → iPhone: true, estou ligado no adaptador por Bluetooth; false, soltei.
    static let direto = "direto"
    /// iPhone → relógio: o app do iPhone está aberto e quer o Bluetooth do adaptador.
    static let solte = "solte"
}

/// O que o iPhone manda ao relógio para ele se virar sozinho. Vai pelo "contexto" do WatchConnectivity: o sistema entrega
/// assim que der e guarda no relógio até vir outro.
struct AjustesRelogio: Equatable, Sendable {
    /// O site do adaptador; vazio: a internet está desligada nos Ajustes do iPhone.
    var site = ""
    /// A chave do adaptador (64 hexa), para os comandos pela internet; vazio: sem a rede própria o relógio só lê.
    var chave = ""
    /// Pausa do desligar e ligar (ms), a mesma escolhida no iPhone.
    var pausa = 250
    var baterias: [Bateria] = []

    struct Bateria: Equatable, Sendable {
        var id: Int
        var nome: String
        var wh: Double
    }

    var contexto: [String: Any] {
        ["site": site, "chave": chave, "pausa": pausa,
         "bids": baterias.map(\.id), "bnomes": baterias.map(\.nome), "bwh": baterias.map(\.wh)]
    }

    init() {}

    init?(contexto c: [String: Any]) {
        guard let s = c["site"] as? String else { return nil }
        site = s
        chave = c["chave"] as? String ?? ""
        pausa = c["pausa"] as? Int ?? 250
        let ids = c["bids"] as? [Int] ?? [], nomes = c["bnomes"] as? [String] ?? [], wh = c["bwh"] as? [Double] ?? []
        if ids.count == nomes.count, ids.count == wh.count {
            baterias = ids.indices.map { Bateria(id: ids[$0], nome: nomes[$0], wh: wh[$0]) }
        }
    }

    /// A bateria do pacote; nil: o iPhone ainda não mandou, ou ela não está na lista.
    func bateria(_ id: Int?) -> Bateria? { id.flatMap { i in baterias.first { $0.id == i } } }
}

extension Telemetria {
    /// Energia restante (Wh) e tempo (s): alimentando, até acabar; carregando, até encher.
    /// `p` = potência líquida da bateria (W, + entrando, − saindo), de preferência a média de um minuto. O que o próprio
    /// adaptador gasta (ESP32 v10.5) entra na conta: numa carga leve, é a maior parte.
    func estimativa(capacidadeWh: Double, potencia p: Double) -> (restanteWh: Double, tempo: TimeInterval?)? {
        guard socValida else { return nil }
        let restante = restanteWh ?? capacidadeWh * soc / 100          // ESP32 v8: pela energia
        let entra = p - (proprioW ?? 0)
        if carregando { return (restante, entra > 1 ? max(0, capacidadeWh - restante) / entra * 3600 : nil) }
        if descarregando, entra < (proprioW == nil ? -1 : -0.05) { return (restante, restante / -entra * 3600) }
        return (restante, nil)
    }
}
