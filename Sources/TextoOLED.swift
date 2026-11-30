import Foundation

// Texto personalizado da telinha do ESP32 (72 x 40 pixels), ESP32 v7.
// O app desenha a imagem com as mesmas fontes da U8g2 (FontesOLEDDados.swift) e manda pronta:
// a prévia e a telinha mostram exatamente os mesmos pixels.

// MARK: - Fontes

/// Uma fonte da U8g2, com os glifos 32 a 255 (Latin-1).
struct FonteOLED: Identifiable {
    let id: String
    let nome: String
    /// Pixels acima da linha de base (letras maiúsculas).
    let ascendente: Int
    /// Pixels abaixo da linha de base (g, p, q).
    let descendente: Int
    /// Glifos em base64 (formato em FontesOLEDDados.swift).
    let dados: String

    var altura: Int { ascendente + descendente }
    var glifos: [UInt8: GlifoOLED] { CacheGlifos.shared.glifos(self) }

    static func por(id: String) -> FonteOLED {
        todas.first { $0.id == id } ?? todas[1]
    }
}

struct GlifoOLED {
    let avanco: Int
    let largura: Int
    let altura: Int
    /// Deslocamento do desenho em relação à caneta.
    let x: Int
    /// Primeira linha do desenho em relação à linha de base (negativo = acima).
    let topo: Int
    /// Linhas de (largura + 7) / 8 bytes, bit mais alto à esquerda.
    let bits: [UInt8]

    func pixel(_ cx: Int, _ cy: Int) -> Bool {
        let passo = (largura + 7) / 8
        return (bits[cy * passo + cx / 8] >> (7 - cx % 8)) & 1 != 0
    }
}

/// Decodifica cada fonte uma vez só.
final class CacheGlifos {
    static let shared = CacheGlifos()
    private var cache: [String: [UInt8: GlifoOLED]] = [:]
    private let trava = NSLock()

    func glifos(_ f: FonteOLED) -> [UInt8: GlifoOLED] {
        trava.lock()
        defer { trava.unlock() }
        if let g = cache[f.id] { return g }
        var r: [UInt8: GlifoOLED] = [:]
        let b = [UInt8](Data(base64Encoded: f.dados) ?? Data())
        var i = 0
        while i + 6 <= b.count {
            let codigo = b[i]
            let avanco = Int(b[i + 1]), w = Int(b[i + 2]), h = Int(b[i + 3])
            let x = Int(Int8(bitPattern: b[i + 4])), topo = Int(Int8(bitPattern: b[i + 5]))
            let n = (w + 7) / 8 * h
            i += 6
            guard i + n <= b.count else { break }
            r[codigo] = GlifoOLED(avanco: avanco, largura: w, altura: h, x: x, topo: topo,
                                  bits: Array(b[i..<(i + n)]))
            i += n
        }
        cache[f.id] = r
        return r
    }
}

// MARK: - Escolhas do usuário

struct ConfigTextoOLED: Codable, Equatable {
    var texto: String = ""
    var fonte: String = "5x7"
    /// 0 esquerda, 1 centro, 2 direita
    var alinhamento: Int = 1
    /// 0 parado, 1 rolando para a esquerda, 2 rolando para cima
    var efeito: Int = 0
    /// Pixels por segundo, quando rola.
    var velocidade: Int = 20
    /// Pixels entre as linhas.
    var espacamento: Int = 1
    /// Fundo aceso e letras apagadas.
    var inverter: Bool = false

    private static let chave = "textoOLED"

    static func carregar() -> ConfigTextoOLED {
        guard let d = UserDefaults.standard.data(forKey: chave),
              let c = try? JSONDecoder().decode(ConfigTextoOLED.self, from: d) else { return ConfigTextoOLED() }
        return c
    }

    func salvar() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.chave) }
    }

    var vazio: Bool { texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

// MARK: - A imagem que vai para o ESP32

/// w x h pixels, 1 bit por pixel, linha por linha, bit mais alto à esquerda (como o ESP32 lê).
/// A telinha mostra uma janela de 72 x 40 que anda `vel` pixels por segundo (modo 1 ou 2), dando a volta.
struct ImagemOLED: Equatable {
    static let largura = 72
    static let altura = 40
    /// 2 setores de 4 KB no ESP32, menos o cabeçalho.
    static let maxBytes = 2 * 4096 - 32

    var w: Int
    var h: Int
    /// 0 parado, 1 horizontal, 2 vertical
    var modo: Int
    var vel: Int
    var bits: [UInt8]
    var avisos: [String] = []

    var passo: Int { (w + 7) / 8 }

    init(w: Int, h: Int, modo: Int, vel: Int) {
        self.w = w
        self.h = h
        self.modo = modo
        self.vel = vel
        bits = [UInt8](repeating: 0, count: (w + 7) / 8 * h)
    }

    func pixel(_ x: Int, _ y: Int) -> Bool {
        (bits[y * passo + x / 8] >> (7 - x % 8)) & 1 != 0
    }

    mutating func acende(_ x: Int, _ y: Int) {
        guard x >= 0, y >= 0, x < w, y < h else { return }
        bits[y * passo + x / 8] |= UInt8(0x80) >> (x % 8)
    }

    /// CRC-16/CCITT da imagem, como o ESP32 informa na telemetria (0 vira 1: 0 é "sem texto").
    var crc: UInt16 {
        let c = Registro.crc16(bits, 0, bits.count)
        return c == 0 ? 1 : c
    }

    /// Deslocamento da janela depois de t segundos, com a mesma conta do ESP32.
    func deslocamento(_ t: TimeInterval) -> (x: Int, y: Int) {
        let d = Int(max(0, t) * 1000) * vel / 1000
        switch modo {
        case 1: return (d % w, 0)
        case 2: return (0, d % h)
        default: return (0, 0)
        }
    }

    /// Pixel (x, y) da tela com a janela deslocada.
    func naTela(_ x: Int, _ y: Int, _ ox: Int, _ oy: Int) -> Bool {
        pixel((x + ox) % w, (y + oy) % h)
    }
}

// MARK: - Desenho

enum DesenhoOLED {

    static func desenhar(_ c: ConfigTextoOLED) -> ImagemOLED {
        let fonte = FonteOLED.por(id: c.fonte)
        let gl = fonte.glifos
        var avisos: [String] = []
        var semDesenho = false

        // linhas de texto em códigos Latin-1 (o que não existir na fonte vira "?")
        var linhas = c.texto.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        while linhas.count > 1, let u = linhas.last, u.trimmingCharacters(in: .whitespaces).isEmpty {
            linhas.removeLast()
        }
        var cods: [[UInt8]] = []
        for linha in linhas {
            var l: [UInt8] = []
            for s in linha.unicodeScalars {
                if let ks = traduz(s) {
                    for k in ks {
                        if gl[k] != nil { l.append(k) } else { l.append(63); semDesenho = true }
                    }
                } else {
                    l.append(63)
                    semDesenho = true
                }
            }
            cods.append(l)
        }

        func largura(_ l: [UInt8]) -> Int {
            var caneta = 0, fim = 0
            for k in l {
                guard let g = gl[k] else { continue }
                if g.largura > 0 { fim = max(fim, caneta + g.x + g.largura) }
                caneta += g.avanco
            }
            return fim
        }
        let larguras = cods.map { largura($0) }
        let bloco = larguras.max() ?? 0
        let alturaLinha = fonte.altura + max(0, c.espacamento)
        let blocoH = max(0, cods.count * alturaLinha - max(0, c.espacamento))
        let modo = max(0, min(2, c.efeito))
        let vel = max(1, min(120, c.velocidade))

        var W = ImagemOLED.largura, H = ImagemOLED.altura, topo = 0
        switch modo {
        case 1:
            let vao = max(16, fonte.altura * 2)
            W = max(ImagemOLED.largura, bloco + vao)
            let maxW = ImagemOLED.maxBytes / H * 8
            if W > maxW {
                W = maxW
                avisos.append("Texto comprido demais: corta em \(maxW) pixels.")
            }
            topo = (H - blocoH) / 2
            if blocoH > H {
                avisos.append("Mais alto que a tela (\(blocoH) de 40 pixels): use menos linhas ou uma fonte menor.")
            }
        case 2:
            if blocoH <= ImagemOLED.altura {
                topo = (ImagemOLED.altura - blocoH) / 2
            } else {
                H = blocoH + max(alturaLinha * 2, 8)
                topo = 0
            }
            let maxH = ImagemOLED.maxBytes / ((W + 7) / 8)
            if H > maxH {
                H = maxH
                avisos.append("Texto comprido demais: corta em \(maxH) pixels de altura.")
            }
            if bloco > W {
                avisos.append("Alguma linha é mais larga que a tela (\(bloco) de 72 pixels).")
            }
        default:
            topo = (H - blocoH) / 2
            if bloco > W {
                avisos.append("Mais largo que a tela (\(bloco) de 72 pixels): use uma fonte menor ou a rolagem para a esquerda.")
            }
            if blocoH > H {
                avisos.append("Mais alto que a tela (\(blocoH) de 40 pixels): use menos linhas, uma fonte menor ou a rolagem para cima.")
            }
        }
        if semDesenho {
            avisos.append("Algum caractere não existe na fonte e virou \"?\" (emojis, por exemplo).")
        }

        var img = ImagemOLED(w: W, h: H, modo: modo, vel: vel)
        // na rolagem para a esquerda, o alinhamento é dentro do bloco; senão, dentro da tela
        let larguraRef = modo == 1 ? bloco : ImagemOLED.largura
        for (i, l) in cods.enumerated() {
            let base = topo + i * alturaLinha + fonte.ascendente
            var caneta: Int
            switch c.alinhamento {
            case 0: caneta = 0
            case 2: caneta = larguraRef - larguras[i]
            default: caneta = (larguraRef - larguras[i]) / 2
            }
            for k in l {
                guard let g = gl[k] else { continue }
                for cy in 0..<g.altura {
                    for cx in 0..<g.largura where g.pixel(cx, cy) {
                        img.acende(caneta + g.x + cx, base + g.topo + cy)
                    }
                }
                caneta += g.avanco
            }
        }
        if c.inverter {
            for i in img.bits.indices { img.bits[i] = ~img.bits[i] }
        }
        img.avisos = avisos
        return img
    }

    /// Caractere digitado → códigos Latin-1. nil = não tem como desenhar.
    static func traduz(_ s: Unicode.Scalar) -> [UInt8]? {
        switch s.value {
        case 0x2018, 0x2019, 0x201A, 0x2032: return [39]          // aspas simples curvas
        case 0x201C, 0x201D, 0x201E, 0x2033: return [34]          // aspas duplas curvas
        case 0x2010, 0x2011, 0x2013, 0x2014, 0x2212: return [45]  // traços
        case 0x2026: return [46, 46, 46]                          // reticências
        case 0x2022: return [0xB7]                                // marcador
        case 0x00A0, 0x202F: return [32]                          // espaços sem quebra
        case 0x09: return [32, 32]
        case 0x20...0x7E, 0xA0...0xFF: return [UInt8(s.value)]
        default: return nil
        }
    }
}
