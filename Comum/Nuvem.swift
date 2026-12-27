import CryptoKit
import Foundation

/// O Worker de batt.frx9.com, uma pergunta por vez. Usam: o relógio sem o iPhone, e o iPhone acordado pelo relógio (com o
/// app aberto, quem lê sem parar é o Remoto.swift).
struct Nuvem: Sendable {
    var site: URL
    /// 32 bytes. nil: só dá para ler.
    var chave: Data?

    struct Leitura: Sendable {
        var pacote: Data?
        /// Hora do último envio do adaptador ao Worker.
        var hora: Date?
        /// "ativo", "dormindo" ou "offline" (mais de 30 s sem enviar).
        var situacao = "offline"
        /// Baterias que o adaptador conhece: id e nome.
        var baterias: [(id: Int, nome: String)] = []
    }

    /// Um motivo em palavras, para mostrar.
    struct Falha: Error, Sendable { var texto: String }

    init(site: URL, chave: Data?) {
        self.site = site
        self.chave = chave
    }

    init?(ajustes a: AjustesRelogio) {
        guard let u = URL(string: a.site), u.scheme == "https" || u.scheme == "http" else { return nil }
        self.init(site: u, chave: Self.bytes(a.chave))
    }

    func ler() async throws -> Leitura {
        let j = try await pedir(URLRequest(url: site.appendingPathComponent("estado")))
        if let e = j["erro"] as? String { throw Falha(texto: e) }
        var l = Leitura()
        l.pacote = (j["tel"] as? String).flatMap { Data(base64Encoded: $0) }
        let agora = (j["agora"] as? NSNumber)?.doubleValue ?? Date().timeIntervalSince1970
        if let st = j["status"] as? [String: Any], let h = (st["hora"] as? NSNumber)?.doubleValue, h > 0 {
            // pelo relógio do servidor; vira a hora daqui
            l.hora = Date().addingTimeInterval(h - agora)
            let e = st["estado"] as? String ?? ""
            l.situacao = e == "dormindo" ? e : (agora - h > 30 ? "offline" : "ativo")
        }
        let nomes = (j["stats"] as? [String: Any])?["nomes"] as? [[String: Any]] ?? []
        l.baterias = nomes.compactMap { x in
            guard let id = (x["id"] as? NSNumber)?.intValue, let n = x["n"] as? String, id > 0, !n.isEmpty else { return nil }
            return (id: id, nome: n)
        }
        return l
    }

    /// Deixa um comando na fila do Worker, assinado; o ESP32 busca em 2 a 5 s e confere de novo.
    func mandar(_ comando: Data) async throws {
        var corpo = Self.agora()
        corpo.append(comando)
        _ = try await enviar("cmd", 0x43, corpo)                 // "C"
    }

    /// A chave daqui é a do Worker? Assina um "acabou" de uma Atividade ao Vivo que não existe: não muda nada lá.
    func chaveConfere() async throws -> Bool {
        var corpo = Self.agora()
        corpo.append(Data(#"{"fim":true,"token":"0000000000000000"}"#.utf8))
        do {
            _ = try await enviar("la", 0x4C, corpo)              // "L"
            return true
        } catch let f as Falha where f.texto == Self.recusada { return false }
    }

    /// Registros do histórico guardados no Worker, a partir de `desde` (até 1000 por vez).
    func historico(desde: UInt32) async throws -> (registros: Data, mais: Bool) {
        var c = URLComponents(url: site.appendingPathComponent("hist"), resolvingAgainstBaseURL: false)
        c?.queryItems = [URLQueryItem(name: "desde", value: String(desde))]
        guard let u = c?.url else { throw Falha(texto: "endereço errado") }
        let j = try await pedir(URLRequest(url: u))
        guard let b = j["regs"] as? String, let d = Data(base64Encoded: b) else { throw Falha(texto: "resposta estranha do servidor") }
        return (d, j["mais"] as? Bool ?? false)
    }

    // MARK: por dentro

    private static let recusada = "a chave não é a do servidor"

    private static let sessao: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    /// A hora em ms (8 bytes, little-endian): também é o número do comando, e o ESP32 só aceita número crescente.
    private static func agora() -> Data {
        let ms = UInt64(Date().timeIntervalSince1970 * 1000)
        var d = Data()
        for i in 0..<8 { d.append(UInt8(truncatingIfNeeded: ms >> UInt64(8 * i))) }
        return d
    }

    /// `corpo` + HMAC-SHA256(marca + corpo).
    private func enviar(_ caminho: String, _ marca: UInt8, _ corpo: Data) async throws -> Data {
        guard let chave else { throw Falha(texto: "falta a chave do adaptador") }
        var assinar = Data([marca])
        assinar.append(corpo)
        var tudo = corpo
        tudo.append(Data(HMAC<SHA256>.authenticationCode(for: assinar, using: SymmetricKey(data: chave))))
        var p = URLRequest(url: site.appendingPathComponent(caminho))
        p.httpMethod = "POST"
        p.httpBody = tudo
        p.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (d, cod) = try await buscar(p)
        guard cod == 200 else {
            throw Falha(texto: cod == 401 ? Self.recusada : "o servidor recusou (\(cod))")
        }
        return d
    }

    private func pedir(_ p: URLRequest) async throws -> [String: Any] {
        let (d, cod) = try await buscar(p)
        guard let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else {
            throw Falha(texto: cod == 200 ? "resposta estranha do servidor" : "o servidor respondeu \(cod)")
        }
        return j
    }

    private func buscar(_ p: URLRequest) async throws -> (Data, Int) {
        var p = p
        p.timeoutInterval = 8
        do {
            let (d, r) = try await Self.sessao.data(for: p)
            return (d, (r as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            switch (error as? URLError)?.code {
            case .timedOut:                                       throw Falha(texto: "o servidor não respondeu")
            case .notConnectedToInternet, .networkConnectionLost: throw Falha(texto: "sem internet")
            case .cannotFindHost, .dnsLookupFailed:               throw Falha(texto: "não achei o servidor")
            case .cancelled:                                      throw Falha(texto: "interrompido")
            default: throw Falha(texto: "erro \((error as NSError).code)")
            }
        }
    }

    /// 64 caracteres hexadecimais → 32 bytes.
    static func bytes(_ hexa: String) -> Data? {
        let h = Array(hexa.utf8)
        guard h.count == 64 else { return nil }
        func v(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: return c - 48
            case 97...102: return c - 87
            case 65...70: return c - 55
            default: return nil
            }
        }
        var d = Data()
        for i in stride(from: 0, to: 64, by: 2) {
            guard let a = v(h[i]), let b = v(h[i + 1]) else { return nil }
            d.append(a << 4 | b)
        }
        return d
    }
}
