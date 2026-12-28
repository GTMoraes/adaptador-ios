import Foundation

/// Um registro do histórico do ESP32 (v6): normalmente 1 minuto com carga ou descarga.
/// 32 bytes, little-endian, como no firmware (struct Reg).
struct Registro: Hashable {
    let seq: UInt32
    let seg: UInt16        // segmento do relógio do ESP32 (muda quando ele liga do zero)
    let dur: UInt16        // segundos cobertos
    let t: UInt32          // relógio do segmento no fim do registro (s)
    let eBatSai: UInt16    // mWh
    let eBatEntra: UInt16
    let eCSai: UInt16
    let eCEntra: UInt16
    let mahSai: UInt8
    let mahEntra: UInt8
    let soc: UInt8         // 255 = sem
    let flags: UInt8
    let vbat10mV: UInt16
    /// ESP32 v9: bateria em uso (id do perfil, 4 bits mais altos da tensão; 0 = não registrada).
    /// O app troca pela escolhida à mão na sessão, se houver.
    var perfil: UInt8
    let pMaxDW: UInt16     // 0,1 W
    let pCMaxDW: UInt16

    var carregando: Bool { flags & 0x01 != 0 }
    var descarregando: Bool { flags & 0x02 != 0 }
    /// O IP2366 disse que a carga completou (no fim deste minuto).
    var cheia: Bool { flags & 0x04 != 0 }
    var cobreSono: Bool { flags & 0x08 != 0 }
    /// O que o próprio adaptador gastou nesse tempo (Wh, estimado como no ESP32 v10.5: 0,3 W com quase nada passando,
    /// 0,8 W em uso). Nenhum contador vê.
    var whProprio: Double {
        guard !cobreSono, dur > 0 else { return 0 }
        let w = Double(eBatSai) * 3.6 / Double(dur)
        return (w >= 0.3 ? 0.8 : 0.3) * Double(dur) / 3600
    }
    /// ESP32 v9.4: a USB-A foi usada: eBatSai inclui a estimativa da bateria para ela (na v9.4, eCSai
    /// também incluía o que saiu por ela).
    var usbA: Bool { flags & 0x40 != 0 }
    /// ESP32 v9.5: a USB-A separada: pCMaxDW passa a ser os mWh que saíram por ela, e eCSai é só a USB-C.
    var usbASeparada: Bool { flags & 0x80 != 0 }
    /// mWh que saíram pela USB-A (0 antes da v9.5; na v9.4 ficaram somados em eCSai).
    var eASai: UInt16 { usbASeparada ? pCMaxDW : 0 }
    /// mWh estimados que saíram da bateria para a USB-A (÷ 0,88).
    var eBatA: Double { Double(eASai) / Telemetria.eficUsbA }
    /// Carga: o IP2366 carregando com energia entrando, mesmo com a USB-A puxando mais (antes da v9.5 era
    /// "o que foi maior", e a carga com a USB-A ligada se partia em pedaços). Cheia no carregador com a
    /// USB-A ligada é saída. Sem nenhum dos dois bits, pelo que foi maior.
    var ehCarga: Bool {
        if carregando && eBatEntra > 0 { return true }
        if carregando || descarregando { return false }
        return eBatEntra > eBatSai
    }
    /// Só arredondamento do U2 com tudo parado (1–2 mWh, potência ~0): bateria cheia no carregador, em repouso.
    /// Não abre nem faz parte de sessão (o ESP32 v9.3 nem grava mais).
    var fantasma: Bool {
        !usbA && Int(eBatSai) + Int(eBatEntra) + Int(eCSai) + Int(eCEntra) <= 5 && pMaxDW < 3 && pCMaxDW < 3
    }
    var inicioT: UInt32 { t >= UInt32(dur) ? t - UInt32(dur) : 0 }
    /// Potência média da bateria no registro (W).
    var potenciaMedia: Double {
        let e = Double(max(eBatSai, eBatEntra))
        return dur > 0 ? e * 3.6 / Double(dur) : 0
    }

    static func crc16(_ b: [UInt8], _ o: Int, _ n: Int) -> UInt16 {
        var c: UInt16 = 0xFFFF
        for i in 0..<n {
            c ^= UInt16(b[o + i]) << 8
            for _ in 0..<8 {
                if c & 0x8000 != 0 { c = (c << 1) ^ 0x1021 } else { c = c << 1 }
            }
        }
        return c
    }

    static func parse(_ b: [UInt8], at o: Int) -> Registro? {
        guard o >= 0, o + 32 <= b.count else { return nil }
        func u16(_ i: Int) -> UInt16 {
            let lo = UInt16(b[o + i])
            let hi = UInt16(b[o + i + 1])
            return lo | (hi << 8)
        }
        func u32(_ i: Int) -> UInt32 {
            let a0 = UInt32(b[o + i])
            let a1 = UInt32(b[o + i + 1]) << 8
            let a2 = UInt32(b[o + i + 2]) << 16
            let a3 = UInt32(b[o + i + 3]) << 24
            return a0 | a1 | a2 | a3
        }
        guard crc16(b, o, 30) == u16(30) else { return nil }
        let seq = u32(0)
        guard seq != 0, seq != 0xFFFF_FFFF else { return nil }
        return Registro(seq: seq, seg: u16(4), dur: u16(6), t: u32(8),
                        eBatSai: u16(12), eBatEntra: u16(14), eCSai: u16(16), eCEntra: u16(18),
                        mahSai: b[o + 20], mahEntra: b[o + 21], soc: b[o + 22], flags: b[o + 23],
                        vbat10mV: u16(24) & 0x0FFF, perfil: UInt8(u16(24) >> 12),
                        pMaxDW: u16(26), pCMaxDW: u16(28))
    }

    /// Os 32 bytes, com o CRC, como o ESP32 grava.
    var bytes: Data {
        var b: [UInt8] = []
        func p16(_ v: UInt16) { b.append(UInt8(v & 0xFF)); b.append(UInt8(v >> 8)) }
        func p32(_ v: UInt32) { p16(UInt16(v & 0xFFFF)); p16(UInt16(v >> 16)) }
        p32(seq); p16(seg); p16(dur); p32(t)
        p16(eBatSai); p16(eBatEntra); p16(eCSai); p16(eCEntra)
        b += [mahSai, mahEntra, soc, flags]
        p16((vbat10mV & 0x0FFF) | (UInt16(perfil & 0x0F) << 12))
        p16(pMaxDW); p16(pCMaxDW)
        p16(Registro.crc16(b, 0, 30))
        return Data(b)
    }
}

/// Um registro com hora, para o gráfico do Painel.
struct SegGrafico {
    let ini: Date
    let fim: Date
    let pb: Double          // W na bateria, líquida, com sinal (+ entrando, − saindo; com a estimativa da USB-A)
    let pc: Double          // W na USB-C, com sinal (+ entrando, − saindo)
    let pa: Double          // W na USB-A (v9.5; só sai)
    let soc: Double?
}

/// Ligação entre o relógio de um segmento do ESP32 e a hora de verdade.
/// Automática a cada conexão (o celular sabe a hora), ou manual (você define a data de uma carga).
struct Ancora: Codable, Hashable {
    var seg: UInt16
    var s: UInt32
    var data: Date
    var manual: Bool
}

/// Uma carga ou descarga: registros seguidos, no mesmo sentido, sem buraco maior que 3 min.
struct Sessao: Identifiable, Hashable {
    let id: UInt32               // seq do primeiro registro
    let registros: [Registro]
    let inicio: Date?
    let fim: Date?
    let carga: Bool
    let whBatSaiu: Double
    let whBatEntrou: Double
    let whCSaiu: Double
    let whCEntrou: Double
    /// v9.5: Wh que saíram pela USB-A (0 antes; na v9.4 ficaram somados na USB-C).
    let whASaiu: Double
    let mahSaiu: Int
    let mahEntrou: Int
    let picoW: Double
    let socInicio: Int?
    let socFim: Int?
    let segundos: Int
    /// Bateria em uso (id do perfil; 0 = não registrada, antes do ESP32 v9).
    let perfil: UInt8
    var seg: UInt16 { registros.first?.seg ?? 0 }
    var temData: Bool { inicio != nil }
    /// v9.4: a USB-A foi usada em algum registro (a saída inclui ela; a bateria tem parte estimada).
    var usbA: Bool { registros.contains { $0.usbA } }
    /// v9.5: a USB-A separada da USB-C nos registros (dá para ver cada porta).
    var usbASeparada: Bool { registros.contains { $0.usbASeparada } }
    /// Wh estimados que saíram da bateria para a USB-A, e o resto (para a USB-C).
    var whBatA: Double { whASaiu / Telemetria.eficUsbA }
    /// Líquido da bateria (+ ganhou, − perdeu): numa carga com a USB-A ligada, o que sobrou.
    var whBatLiq: Double { whBatEntrou - whBatSaiu }
    /// Conta como sessão: 0,3 Wh ou mais na bateria ou nas portas (a mesma regra das estatísticas do ESP32).
    /// As "carguinhas" de um aparelho já cheio (liga e desliga sozinho) e os retoques do carregador na
    /// bateria cheia ficam de fora da lista; a energia delas continua nos totais do dia.
    var relevante: Bool {
        max(whBatSaiu, whBatEntrou) >= 0.3 || whCSaiu + whCEntrou + whASaiu >= 0.3
    }
    var whBatC: Double { max(0, whBatSaiu - whBatA) }
}

/// Totais de um dia, com as 24 horas.
struct DiaHist: Identifiable, Hashable {
    let id: Date                 // início do dia
    var whBatSaiu: Double = 0
    var whBatEntrou: Double = 0
    var whCSaiu: Double = 0
    var whCEntrou: Double = 0
    var whASaiu: Double = 0
    var horaSaiu = [Double](repeating: 0, count: 24)
    var horaEntrou = [Double](repeating: 0, count: 24)
    /// v9.5: por porta, Wh por hora
    var horaCSaiu = [Double](repeating: 0, count: 24)
    var horaCEntrou = [Double](repeating: 0, count: 24)
    var horaASaiu = [Double](repeating: 0, count: 24)
    var sessoes: [Sessao] = []
    /// v9.4: a USB-A foi usada no dia.
    var usbA = false
}

@MainActor
final class Historico: ObservableObject {
    static let shared = Historico()

    @Published private(set) var registros: [Registro] = []
    @Published private(set) var sessoes: [Sessao] = []          // mais recente primeiro
    @Published private(set) var dias: [DiaHist] = []            // mais recente primeiro
    @Published private(set) var semData: [Sessao] = []          // em ordem (mais antiga primeiro)
    @Published private(set) var sincronizando = false
    @Published private(set) var recebidos = 0
    @Published private(set) var ultimaSync: Date?
    @Published private(set) var espMenor: UInt32?
    @Published private(set) var espMaior: UInt32?
    @Published private(set) var conectado = false
    /// v9.2: recebendo pela internet (sem Bluetooth).
    @Published private(set) var pelaInternet = false
    /// Mostrar só uma bateria (id do perfil; 0 = as não registradas). nil = todas.
    @Published var filtroPerfil: UInt8? = nil { didSet { if filtroPerfil != oldValue { reconstruir() } } }
    /// Baterias que aparecem nos registros (0 = registros antigos, sem a bateria).
    @Published private(set) var perfisVistos: [UInt8] = []

    /// Chamado depois de cada sincronização completa (o teste de capacidade soma por aqui).
    var aoAtualizar: (@MainActor () -> Void)?
    /// Segmento e relógio do ESP32 pelo último estado recebido nesta conexão.
    private(set) var segAtual: UInt16?
    private var relogioStatus: (s: UInt32, em: Date)?

    private var brutos: [UInt32: Data] = [:]
    /// Trazidos de um CSV: valem até chegar o original, do ESP32 ou do servidor (que tem a bateria e os detalhes).
    private var importados: [UInt32: Registro] = [:]
    /// Registros já lidos (o reconstruir roda a cada registro novo; com 1 a cada 10 s, não relê tudo).
    private var cacheParse: [UInt32: Registro] = [:]
    private var ancoras: [Ancora] = [] { didSet { ancorasPorSeg = nil } }
    /// Âncoras separadas por segmento e em ordem (data() é chamada para cada registro: não refaz a cada vez).
    private var ancorasPorSeg: [UInt16: [Ancora]]?
    /// v9.3: cada registro com hora, pronto para o gráfico do Painel (sem os fantasmas), em ordem.
    @Published private(set) var segmentosGrafico: [SegGrafico] = []
    /// Bateria escolhida à mão por registro (seq → id do perfil, 4 bits), vale sobre a que o ESP32 gravou.
    private var perfilManual: [UInt32: UInt8] = [:]
    private var enviar: ((Data) -> Void)?
    private var pedidoEm = Date.distantPast
    private var tentativasDeBuraco = 0

    private let arqRegistros: URL
    private let arqAncoras: URL
    private let arqBaterias: URL
    private let arqImportados: URL

    init() {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        arqRegistros = base.appendingPathComponent("historico.bin")
        arqAncoras = base.appendingPathComponent("historico-ancoras.json")
        arqBaterias = base.appendingPathComponent("historico-baterias.json")
        arqImportados = base.appendingPathComponent("historico-importado.bin")
        if let d = try? Data(contentsOf: arqBaterias),
           let m = try? JSONDecoder().decode([String: UInt8].self, from: d) {
            for (k, v) in m { if let s = UInt32(k) { perfilManual[s] = v } }
        }
        carregar()
        reconstruir()
    }

    /// O primeiro e o último registro originais (os trazidos de um CSV não contam: é daqui que sai o que falta pedir).
    private(set) var ultimoSeq: UInt32 = 0
    private var primeiroSeq: UInt32 = 0

    // MARK: Conexão com o ESP32 (chamado pelo Conversor)

    func conectou(enviar: @escaping (Data) -> Void) {
        self.enviar = enviar
        conectado = true
        pelaInternet = false
        tentativasDeBuraco = 0
        pedirStatus()
    }

    func desconectou() {
        enviar = nil
        conectado = false
        sincronizando = false
        segAtual = nil
        relogioStatus = nil
    }

    /// Segmento e relógio do ESP32 agora (precisa de um estado recebido nesta conexão).
    func relogioAgora() -> (seg: UInt16, s: UInt32)? {
        guard let seg = segAtual, let r = relogioStatus else { return nil }
        return (seg: seg, s: r.s + UInt32(max(0, Date().timeIntervalSince(r.em)).rounded()))
    }

    func pedirStatus() {
        guard let e = enviar else { return }
        pedidoEm = Date()
        e(Data([0x04]))
    }

    /// A telemetria traz o byte baixo do último registro do ESP32: mudou, baixa.
    func verificaNovo(_ byte: UInt8) {
        guard enviar != nil, !sincronizando, Date().timeIntervalSince(pedidoEm) > 5 else { return }
        if byte != UInt8(truncatingIfNeeded: ultimoSeq) { pedirStatus() }
        else if Date().timeIntervalSince(pedidoEm) > 600 { pedirStatus() }   // âncora nova a cada 10 min
    }

    func recebeu(_ d: Data) {
        let b = [UInt8](d)
        guard let tipo = b.first else { return }
        if tipo == 0x02, b.count >= 2 {
            let n = Int(b[1])
            for i in 0..<n {
                let o = 2 + i * 32
                guard let r = Registro.parse(b, at: o) else { continue }
                if brutos[r.seq] == nil {
                    brutos[r.seq] = Data(b[o..<(o + 32)])
                    recebidos += 1
                }
            }
        } else if tipo == 0x03, b.count >= 16 {
            let menor = Self.u32(b, 1), maior = Self.u32(b, 5)
            let seg = UInt16(b[9]) | (UInt16(b[10]) << 8)
            let agora = Self.u32(b, 11)
            espMenor = menor
            espMaior = maior
            segAtual = seg
            relogioStatus = (s: agora, em: Date())
            adicionaAncora(Ancora(seg: seg, s: agora, data: Date(), manual: false))
            if sincronizando {
                sincronizando = false
                ultimaSync = Date()
                reconstruir()
                salvar()
            }
            pedeOQueFalta(menor: menor, maior: maior)
            if !sincronizando { aoAtualizar?() }
        }
    }

    // MARK: Pela internet (v9.2: o ESP32 manda o histórico ao Worker junto com o estado)

    private var ultimaHoraRemota: Double = 0

    /// Estado do anel do ESP32 guardado no Worker: menor, maior, segmento e relógio no momento do envio (hora).
    func statusRemoto(_ h: [String: Any]) {
        guard !conectado else { return }                   // pelo Bluetooth vale o de lá
        pelaInternet = true
        func n(_ k: String) -> Double? { (h[k] as? NSNumber)?.doubleValue }
        guard let seg = n("seg"), let ag = n("agora"), let hora = n("hora"), hora > 1_600_000_000,
              hora != ultimaHoraRemota else { return }
        ultimaHoraRemota = hora
        if let m = n("menor") { espMenor = UInt32(m) }
        if let m = n("maior") { espMaior = UInt32(m) }
        let quando = Date(timeIntervalSince1970: hora)
        let s16 = UInt16(seg), s32 = UInt32(ag)
        segAtual = s16
        relogioStatus = (s: s32, em: quando)
        let semAncora = !ancoras.contains { $0.seg == s16 }
        adicionaAncora(Ancora(seg: s16, s: s32, data: quando, manual: false))
        if semAncora { reconstruir() }
    }

    /// Registros (32 bytes cada) baixados do Worker.
    func recebeuRemoto(_ regs: Data, status h: [String: Any]?) {
        let b = [UInt8](regs)
        var novos = 0
        var o = 0
        while o + 32 <= b.count {
            if let r = Registro.parse(b, at: o), brutos[r.seq] == nil {
                brutos[r.seq] = Data(b[o..<(o + 32)])
                novos += 1
            }
            o += 32
        }
        if let h { statusRemoto(h) }
        if novos > 0 {
            recebidos += novos
            ultimaSync = Date()
            reconstruir()
            salvar()
            aoAtualizar?()
        }
    }

    private func pedeOQueFalta(menor: UInt32, maior: UInt32) {
        guard maior >= menor, maior > 0, let e = enviar else { return }
        var de: UInt32?
        if ultimoSeq < maior {
            de = max(ultimoSeq + 1, menor)
        }
        // buraco no meio (pacote perdido): pede de novo a partir dele, no máximo 2 vezes por conexão
        if tentativasDeBuraco < 2 {
            var s = max(menor, primeiroSeq)
            while s <= min(maior, ultimoSeq) {
                if brutos[s] == nil { de = min(de ?? s, s); tentativasDeBuraco += 1; break }
                s += 1
            }
        }
        guard let inicio = de else { return }
        sincronizando = true
        recebidos = 0
        pedidoEm = Date()
        var p = Data([0x01])
        withUnsafeBytes(of: inicio.littleEndian) { p.append(contentsOf: $0) }
        e(p)
    }

    private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        let a0 = UInt32(b[i])
        let a1 = UInt32(b[i + 1]) << 8
        let a2 = UInt32(b[i + 2]) << 16
        let a3 = UInt32(b[i + 3]) << 24
        return a0 | a1 | a2 | a3
    }

    // MARK: Âncoras e datas

    private func adicionaAncora(_ a: Ancora) {
        // automáticas: no máximo uma a cada 10 min por segmento (troca a última)
        if !a.manual, let i = ancoras.lastIndex(where: { $0.seg == a.seg && !$0.manual }),
           a.data.timeIntervalSince(ancoras[i].data) < 600 {
            ancoras[i] = a
        } else {
            ancoras.append(a)
        }
        salvarAncoras()
    }

    /// Data de um instante (relógio do segmento). Interpola entre âncoras (corrige o atraso
    /// ou adiantamento do relógio do ESP32); fora delas, conta 1 s por segundo.
    func data(seg: UInt16, s: UInt32) -> Date? {
        if ancorasPorSeg == nil {
            ancorasPorSeg = Dictionary(grouping: ancoras, by: \.seg).mapValues { $0.sorted { $0.s < $1.s } }
        }
        let a = ancorasPorSeg?[seg] ?? []
        guard let primeira = a.first, let ultima = a.last else { return nil }
        if s <= primeira.s { return primeira.data.addingTimeInterval(-Double(primeira.s - s)) }
        if s >= ultima.s { return ultima.data.addingTimeInterval(Double(s - ultima.s)) }
        // a primeira âncora com s >= o pedido (busca binária: é chamada várias vezes por registro)
        var lo = 1, hi = a.count - 1
        while lo < hi {
            let m = (lo + hi) / 2
            if a[m].s < s { lo = m + 1 } else { hi = m }
        }
        let p = a[lo - 1], q = a[lo]
        let frac = Double(s - p.s) / Double(max(1, q.s - p.s))
        return p.data.addingTimeInterval(frac * q.data.timeIntervalSince(p.data))
    }

    /// Você diz quando uma carga sem data começou: o segmento inteiro dela ganha data.
    func definirInicio(_ sessao: Sessao, em data: Date) {
        guard let r = sessao.registros.first else { return }
        ancoras.removeAll { $0.seg == r.seg && $0.manual }
        ancoras.append(Ancora(seg: r.seg, s: r.inicioT, data: data, manual: true))
        salvarAncoras()
        reconstruir()
    }

    /// Para uma carga sem data: ela aconteceu depois de `depoisDe` e antes de `antesDe`
    /// (o fim da carga com data anterior e o começo da seguinte, pela ordem dos registros).
    func janela(de sessao: Sessao) -> (depoisDe: Date?, antesDe: Date?) {
        let anterior = sessoes.filter { $0.id < sessao.id && $0.temData }.compactMap { $0.fim ?? $0.inicio }.max()
        let seguinte = sessoes.filter { $0.id > sessao.id && $0.temData }.compactMap { $0.inicio }.min()
        return (depoisDe: anterior, antesDe: seguinte)
    }

    // MARK: Resumos

    private func reconstruir() {
        let originais = brutos.keys.sorted()
        primeiroSeq = originais.first ?? 0
        ultimoSeq = originais.last ?? 0
        var regs = originais.compactMap { k -> Registro? in
            var r: Registro
            if let c = cacheParse[k] {
                r = c
            } else {
                guard let p = Registro.parse([UInt8](brutos[k]!), at: 0) else { return nil }
                cacheParse[k] = p
                r = p
            }
            if let m = perfilManual[r.seq] { r.perfil = m }
            return r
        }
        let soDoCSV = importados.values.filter { brutos[$0.seq] == nil }
        if !soDoCSV.isEmpty {
            regs += soDoCSV.map { r in
                var r = r
                if let m = perfilManual[r.seq] { r.perfil = m }
                return r
            }
            regs.sort { $0.seq < $1.seq }
        }
        registros = regs
        // sessões
        var lista: [Sessao] = []
        var atual: [Registro] = []
        func fecha() {
            guard !atual.isEmpty else { return }
            lista.append(montaSessao(atual))
            atual = []
        }
        for r in regs where !r.fantasma {
            let carga = r.ehCarga
            if let u = atual.last {
                let uCarga = u.ehCarga
                let trocou = r.perfil != 0 && u.perfil != 0 && r.perfil != u.perfil
                let buraco = r.seg != u.seg || r.inicioT > u.t + 180 || r.cobreSono || carga != uCarga || trocou
                if buraco { fecha() }
            }
            atual.append(r)
        }
        fecha()
        perfisVistos = Array(Set(regs.map(\.perfil))).sorted()
        // o gráfico do Painel mostra no máximo 24 h: só os registros das últimas 48 h
        let corteGrafico = Date().addingTimeInterval(-48 * 3600)
        segmentosGrafico = regs.compactMap { r -> SegGrafico? in
            guard !r.fantasma, let fim = data(seg: r.seg, s: r.t), fim >= corteGrafico,
                  let ini = data(seg: r.seg, s: r.inicioT) else { return nil }
            let dur = max(1, Double(r.dur))
            return SegGrafico(ini: ini, fim: fim,
                              pb: (Double(r.eBatEntra) - Double(r.eBatSai)) * 3.6 / dur,
                              pc: (Double(r.eCEntra) - Double(r.eCSai)) * 3.6 / dur,
                              pa: Double(r.eASai) * 3.6 / dur,
                              soc: r.soc == 255 ? nil : Double(r.soc))
        }.sorted { $0.ini < $1.ini }
        if let f = filtroPerfil { lista = lista.filter { $0.perfil == f } }
        lista = lista.filter(\.relevante)
        sessoes = lista.reversed()
        semData = lista.filter { !$0.temData }
        // dias
        let cal = Calendar.current
        var porDia: [Date: DiaHist] = [:]
        for r in regs where filtroPerfil == nil || r.perfil == filtroPerfil! {
            guard let quando = data(seg: r.seg, s: r.t) else { continue }
            let dia = cal.startOfDay(for: quando)
            var d = porDia[dia] ?? DiaHist(id: dia)
            if r.usbA { d.usbA = true }
            let h = cal.component(.hour, from: quando)
            let saiu = Double(r.eBatSai) / 1000, entrou = Double(r.eBatEntra) / 1000
            d.whBatSaiu += saiu
            d.whBatEntrou += entrou
            let cS = Double(r.eCSai) / 1000, cE = Double(r.eCEntra) / 1000, aS = Double(r.eASai) / 1000
            d.whCSaiu += cS
            d.whCEntrou += cE
            d.whASaiu += aS
            d.horaSaiu[h] += saiu
            d.horaEntrou[h] += entrou
            d.horaCSaiu[h] += cS
            d.horaCEntrou[h] += cE
            d.horaASaiu[h] += aS
            porDia[dia] = d
        }
        for s in lista {
            guard let i = s.inicio else { continue }
            let dia = cal.startOfDay(for: i)
            if porDia[dia] == nil { porDia[dia] = DiaHist(id: dia) }
            porDia[dia]?.sessoes.append(s)
        }
        dias = porDia.values.sorted { $0.id > $1.id }.map { (d: DiaHist) -> DiaHist in
            var x = d
            x.sessoes.sort { ($0.inicio ?? .distantPast) > ($1.inicio ?? .distantPast) }
            return x
        }
    }

    private func montaSessao(_ rs: [Registro]) -> Sessao {
        var saiu = 0.0, entrou = 0.0, cSaiu = 0.0, cEntrou = 0.0, aSaiu = 0.0, pico = 0.0
        var mahS = 0, mahE = 0, seg = 0
        for r in rs {
            saiu += Double(r.eBatSai) / 1000
            entrou += Double(r.eBatEntra) / 1000
            cSaiu += Double(r.eCSai) / 1000
            cEntrou += Double(r.eCEntra) / 1000
            aSaiu += Double(r.eASai) / 1000
            mahS += Int(r.mahSai)
            mahE += Int(r.mahEntra)
            pico = max(pico, Double(r.pMaxDW) / 10)
            seg += Int(r.dur)
        }
        let primeiro = rs.first!, ultimo = rs.last!
        let soc0 = rs.first(where: { $0.soc != 255 }).map { Int($0.soc) }
        let soc1 = rs.last(where: { $0.soc != 255 }).map { Int($0.soc) }
        return Sessao(id: primeiro.seq, registros: rs,
                      inicio: data(seg: primeiro.seg, s: primeiro.inicioT),
                      fim: data(seg: ultimo.seg, s: ultimo.t),
                      carga: primeiro.ehCarga,
                      whBatSaiu: saiu, whBatEntrou: entrou, whCSaiu: cSaiu, whCEntrou: cEntrou, whASaiu: aSaiu,
                      mahSaiu: mahS, mahEntrou: mahE, picoW: pico,
                      socInicio: soc0, socFim: soc1,
                      segundos: Int(ultimo.t) - Int(primeiro.inicioT),
                      perfil: Historico.maisComum(rs.map(\.perfil)))
    }

    static func maisComum(_ v: [UInt8]) -> UInt8 {
        var c: [UInt8: Int] = [:]
        for x in v where x != 0 { c[x, default: 0] += 1 }
        return c.max { $0.value < $1.value }?.key ?? 0
    }

    /// Soma dos últimos `n` dias (n = 0: tudo).
    func totais(ultimosDias n: Int) -> (saiu: Double, entrou: Double) {
        let limite = n > 0 ? Calendar.current.date(byAdding: .day, value: -(n - 1),
                                                    to: Calendar.current.startOfDay(for: Date())) : nil
        var s = 0.0, e = 0.0
        for d in dias where limite == nil || d.id >= limite! {
            s += d.whBatSaiu
            e += d.whBatEntrou
        }
        return (s, e)
    }

    // MARK: Arquivos

    private func carregar() {
        if let d = try? Data(contentsOf: arqRegistros) {
            let b = [UInt8](d)
            var o = 0
            while o + 32 <= b.count {
                if let r = Registro.parse(b, at: o) { brutos[r.seq] = Data(b[o..<(o + 32)]) }
                o += 32
            }
        }
        if let d = try? Data(contentsOf: arqAncoras),
           let a = try? JSONDecoder().decode([Ancora].self, from: d) {
            ancoras = a
        }
        if let d = try? Data(contentsOf: arqImportados) {
            let b = [UInt8](d)
            for o in stride(from: 0, to: b.count - 31, by: 32) {
                if let r = Registro.parse(b, at: o) { importados[r.seq] = r }
            }
        }
    }

    private func salvar() {
        var d = Data(capacity: brutos.count * 32)
        for k in brutos.keys.sorted() { d.append(brutos[k]!) }
        try? d.write(to: arqRegistros, options: .atomic)
    }

    // MARK: Bateria escolhida à mão

    /// Troca a bateria de uma sessão (nil = volta à que o ESP32 gravou).
    func defineBateria(_ s: Sessao, perfil: UInt8?) {
        for r in s.registros {
            if let p = perfil { perfilManual[r.seq] = p } else { perfilManual.removeValue(forKey: r.seq) }
        }
        let m = Dictionary(uniqueKeysWithValues: perfilManual.map { (String($0.key), $0.value) })
        if let d = try? JSONEncoder().encode(m) { try? d.write(to: arqBaterias, options: .atomic) }
        reconstruir()
        aoAtualizar?()
    }

    func temBateriaManual(_ s: Sessao) -> Bool { s.registros.contains { perfilManual[$0.seq] != nil } }

    private func salvarAncoras() {
        if let d = try? JSONEncoder().encode(ancoras) { try? d.write(to: arqAncoras, options: .atomic) }
    }

    // MARK: Trazer um CSV

    struct Importacao {
        var lidos = 0
        /// Registros que não existiam aqui.
        var novos = 0
        var comData = 0
        /// Linhas que não deu para ler.
        var ruins = 0
        var de: Date?
        var ate: Date?
    }

    struct FalhaImportacao: Error { var texto: String }

    /// Traz o CSV que este app exporta (`csv()`), do app antigo ou de uma cópia guardada. As datas do arquivo servem também
    /// aos registros que o ESP32 e o servidor mandam sem data. Pode ser repetido: nada fica em dobro.
    func importar(csv texto: String) throws -> Importacao {
        var linhas = texto.split(whereSeparator: \.isNewline).makeIterator()
        guard var cab = linhas.next().map(String.init) else { throw FalhaImportacao(texto: "O arquivo está vazio.") }
        if cab.hasPrefix("\u{FEFF}") { cab.removeFirst() }
        let sep: Character = cab.contains(";") ? ";" : (cab.contains("\t") ? "\t" : ",")
        func campos(_ l: some StringProtocol) -> [String] {
            l.split(separator: sep, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"")) }
        }
        let onde = Dictionary(campos(cab).enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })
        guard onde["seq"] != nil, onde["segmento"] != nil, onde["relogio_s"] != nil, onde["bat_saiu_mWh"] != nil else {
            throw FalhaImportacao(texto: "Este arquivo não é o histórico exportado pelo Adaptador.")
        }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        var r = Importacao()
        var pontos: [UInt16: [(s: UInt32, data: Date)]] = [:]
        while let l = linhas.next() {
            let c = campos(l)
            func txt(_ nome: String) -> String { onde[nome].flatMap { $0 < c.count ? c[$0] : nil } ?? "" }
            func num(_ nome: String) -> Double? { Double(txt(nome).replacingOccurrences(of: ",", with: ".")) }
            func u16(_ nome: String, _ vezes: Double = 1) -> UInt16 {
                let v: Double = (num(nome) ?? 0) * vezes
                return UInt16(max(0, min(65535, v.rounded())))
            }
            guard let sq = num("seq"), sq >= 1, sq < 4_294_967_295, let sg = num("segmento"), (0...65535).contains(sg),
                  let rel = num("relogio_s"), rel >= 0, rel < 4_294_967_295 else { r.ruins += 1; continue }
            let saiu = u16("bat_saiu_mWh"), entrou = u16("bat_entrou_mWh")
            let porta = txt("usba"), daA = u16("usba_saiu_mWh")
            // o CSV não tem os estados do IP2366: pelo sentido da energia (os originais, quando chegarem, trazem os certos)
            var marcas: UInt8 = entrou > 0 && u16("usbc_entrou_mWh") > 0 ? 0x01 : (saiu > 0 ? 0x02 : 0)
            if porta == "separada" { marcas |= daA > 0 ? 0xC0 : 0x80 } else if !porta.isEmpty { marcas |= 0x40 }
            let reg = Registro(
                seq: UInt32(sq), seg: UInt16(sg), dur: u16("duracao_s"), t: UInt32(rel),
                eBatSai: saiu, eBatEntra: entrou, eCSai: u16("usbc_saiu_mWh"), eCEntra: u16("usbc_entrou_mWh"),
                mahSai: UInt8(min(255, u16("mAh_saiu"))), mahEntra: UInt8(min(255, u16("mAh_entrou"))),
                soc: num("soc").map { UInt8(max(0, min(100, $0))) } ?? 255, flags: marcas,
                vbat10mV: min(0x0FFF, u16("tensao_V", 100)), perfil: 0, pMaxDW: u16("pico_W", 10),
                pCMaxDW: porta == "separada" ? daA : 0)
            r.lidos += 1
            if brutos[reg.seq] == nil {
                if importados[reg.seq] == nil { r.novos += 1 }
                importados[reg.seq] = reg
            }
            if let d = f.date(from: txt("data_fim")) {
                r.comData += 1
                r.de = min(r.de ?? d, d)
                r.ate = max(r.ate ?? d, d)
                pontos[reg.seg, default: []].append((s: reg.t, data: d))
            }
        }
        guard r.lidos > 0 else { throw FalhaImportacao(texto: "O arquivo não tem nenhum registro.") }
        for (seg, lista) in pontos { ancoras += datas(de: lista, seg: seg) }
        salvarAncoras()
        var d = Data(capacity: importados.count * 32)
        for k in importados.keys.sorted() { d.append(importados[k]!.bytes) }
        try? d.write(to: arqImportados, options: .atomic)
        reconstruir()
        aoAtualizar?()
        return r
    }

    /// Âncoras tiradas das datas do CSV: uma a cada 10 min de relógio e a última, sem mexer nas que já existem.
    private func datas(de lista: [(s: UInt32, data: Date)], seg: UInt16) -> [Ancora] {
        let atuais = ancoras.filter { $0.seg == seg }
        if atuais.contains(where: \.manual) { return [] }                 // você já disse a data desse período
        let l = lista.sorted { $0.s < $1.s }
        guard let primeira = l.first, let ultima = l.last else { return [] }
        // o mesmo número de segmento com outro relógio (o ESP32 foi zerado no meio): não mistura
        if let a = atuais.first {
            let anda = Double(primeira.s) - Double(a.s)
            if abs(primeira.data.timeIntervalSince(a.data) - anda) > 300 + abs(anda) * 0.05 { return [] }
        }
        var novas: [Ancora] = []
        for p in l where novas.isEmpty || p.s >= novas.last!.s + 600 || p.s == ultima.s {
            if p.s == novas.last?.s || atuais.contains(where: { abs(Int($0.s) - Int(p.s)) < 600 }) { continue }
            novas.append(Ancora(seg: seg, s: p.s, data: p.data, manual: false))
        }
        return novas
    }

    /// CSV de todos os registros (para planilha).
    func csv() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        var linhas = ["seq;data_fim;segmento;relogio_s;duracao_s;bat_saiu_mWh;bat_entrou_mWh;usbc_saiu_mWh;usbc_entrou_mWh;mAh_saiu;mAh_entrou;soc;tensao_V;pico_W;usba_saiu_mWh;usba"]
        for r in registros {
            let quando = data(seg: r.seg, s: r.t).map { f.string(from: $0) } ?? ""
            let soc = r.soc == 255 ? "" : String(r.soc)
            linhas.append("\(r.seq);\(quando);\(r.seg);\(r.t);\(r.dur);\(r.eBatSai);\(r.eBatEntra);\(r.eCSai);\(r.eCEntra);"
                          + "\(r.mahSai);\(r.mahEntra);\(soc);\(Double(r.vbat10mV) / 100);\(Double(r.pMaxDW) / 10);"
                          + "\(r.eASai);\(r.usbASeparada ? "separada" : (r.usbA ? "somada na USB-C" : ""))")
        }
        return linhas.joined(separator: "\n")
    }
}
