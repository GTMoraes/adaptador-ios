import Foundation
import Security
import CryptoKit

// O adaptador pela internet (v9.2): tudo pelo Worker de batt.frx9.com, por https, sem MQTT.
// O adaptador manda o estado ao Worker (http assinado); o app lê GET /estado a cada 2 s (10 s se o
// adaptador estiver dormindo ou fora do ar) e deixa comandos com POST /cmd, cada um assinado com a
// chave do adaptador (HMAC-SHA256 sobre "C" + seq + comando). O Worker confere e guarda na fila;
// o ESP32 confere de novo. O ESP32 recusa pela internet: atualização (0x20) e Wi-Fi (0x70–0x7F).

@MainActor
final class Remoto {
    enum Estado: Equatable {
        case desligado, conectando, conectado
        case erro(String)
    }

    private(set) var estado: Estado = .desligado { didSet { if estado != oldValue { aoMudar?(estado) } } }
    var aoMudar: ((Estado) -> Void)?
    /// Pacote de telemetria. `aoVivo` = false: o último guardado no Worker (pode ser antigo).
    var aoReceberTel: ((Data, Bool) -> Void)?
    var aoReceberStatus: (([String: Any], Bool) -> Void)?
    var aoFalharComando: ((String) -> Void)?
    /// Estado do histórico do ESP32 no Worker (menor, maior, seg, agora, hora).
    var aoReceberHist: (([String: Any]) -> Void)?
    /// v9.3: o último envio do Worker à Apple (Live Activity): {ativa, cod, motivo, hora}.
    var aoReceberLA: (([String: Any]) -> Void)?

    private let sessao: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()
    private var site: URL?
    private var tarefa: Task<Void, Never>?
    private var envios: Task<Void, Never>?
    private var geracao = 0
    private var ultimaTel: Data?
    private var primeira = true
    private var lento = false
    private var ultimoSeq: UInt64 = 0

    func conecta(site: URL) {
        desconecta()
        geracao += 1
        let g = geracao
        self.site = site
        primeira = true
        ultimaTel = nil
        estado = .conectando
        tarefa = Task { [weak self] in
            var falhas = 0
            while !Task.isCancelled {
                guard let self, g == self.geracao else { return }
                let erro = await self.consulta(g)
                guard g == self.geracao, !Task.isCancelled else { return }
                if let e = erro {
                    falhas += 1
                    if falhas >= 3 || self.estado != .conectado {
                        self.estado = .erro(e)
                        self.tarefa = nil
                        return
                    }
                } else {
                    falhas = 0
                    self.estado = .conectado
                }
                try? await Task.sleep(for: .seconds(self.lento ? 10 : 2))
            }
        }
    }

    func desconecta() {
        geracao += 1
        tarefa?.cancel()
        tarefa = nil
        estado = .desligado
    }

    /// Comando (os mesmos bytes do Bluetooth), assinado, na fila do Worker. Os envios saem um de cada
    /// vez, na ordem (o ESP32 só aceita seq crescente).
    func publica(_ d: Data, chave: Data) {
        guard estado == .conectado, let site else { return }
        let agora = UInt64(Date().timeIntervalSince1970 * 1000)
        ultimoSeq = max(agora, ultimoSeq + 1)
        var corpo = Data()
        for i in 0..<8 { corpo.append(UInt8((ultimoSeq >> (8 * UInt64(i))) & 0xFF)) }
        var assinar = Data([0x43])                              // "C"
        assinar.append(corpo)
        assinar.append(d)
        corpo.append(d)
        corpo.append(Data(HMAC<SHA256>.authenticationCode(for: assinar, using: SymmetricKey(data: chave))))
        var req = URLRequest(url: site.appendingPathComponent("cmd"))
        req.httpMethod = "POST"
        req.httpBody = corpo
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let anterior = envios
        let s = sessao
        envios = Task { [weak self] in
            await anterior?.value
            var falha: String?
            do {
                let (dado, r) = try await s.data(for: req)
                let cod = (r as? HTTPURLResponse)?.statusCode ?? 0
                if cod != 200 {
                    let t = String(decoding: dado, as: UTF8.self)
                    falha = cod == 401 ? "a chave do app não é a mesma do Worker" : "o servidor recusou o comando (\(cod): \(t))"
                }
            } catch {
                falha = Remoto.traduz(error)
            }
            if let f = falha { self?.aoFalharComando?(f) }
        }
    }

    // MARK: por dentro

    /// Uma leitura de /estado. nil = deu certo; senão, o motivo.
    private func consulta(_ g: Int) async -> String? {
        guard let site else { return "sem endereço" }
        let url = site.appendingPathComponent("estado")
        let dado: Data
        let cod: Int
        do {
            let (d, r) = try await sessao.data(from: url)
            dado = d
            cod = (r as? HTTPURLResponse)?.statusCode ?? 0
        } catch {
            return Remoto.traduz(error)
        }
        guard g == geracao else { return nil }
        guard let j = try? JSONSerialization.jsonObject(with: dado) as? [String: Any] else {
            return cod == 200 ? "resposta estranha do servidor" : "o servidor respondeu \(cod)"
        }
        if let e = j["erro"] as? String { return e }
        let agora = (j["agora"] as? NSNumber)?.doubleValue ?? Date().timeIntervalSince1970
        let st = j["status"] as? [String: Any]
        let hora = (st?["hora"] as? NSNumber)?.doubleValue ?? 0
        let fresco = hora > 0 && agora - hora < 15 && (st?["estado"] as? String) == "ativo"
        lento = !fresco
        if let b = j["tel"] as? String, let tel = Data(base64Encoded: b), tel != ultimaTel {
            ultimaTel = tel
            aoReceberTel?(tel, !primeira && fresco)
        }
        if let st { aoReceberStatus?(st, !primeira) }
        if let h = j["hist"] as? [String: Any] { aoReceberHist?(h) }
        if let l = j["la"] as? [String: Any] { aoReceberLA?(l) }
        primeira = false
        return nil
    }

    /// Registros do histórico guardados no Worker a partir de `desde` (até 1000 por vez).
    func buscaHist(desde: UInt32) async -> (regs: Data, mais: Bool, hist: [String: Any]?)? {
        guard estado == .conectado, let site else { return nil }
        var c = URLComponents(url: site.appendingPathComponent("hist"), resolvingAgainstBaseURL: false)
        c?.queryItems = [URLQueryItem(name: "desde", value: String(desde))]
        guard let url = c?.url,
              let res = try? await sessao.data(from: url),
              (res.1 as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: res.0) as? [String: Any],
              let b = j["regs"] as? String, let regs = Data(base64Encoded: b) else { return nil }
        return (regs, (j["mais"] as? Bool) ?? false, j["hist"] as? [String: Any])
    }

    private static func traduz(_ e: Error) -> String {
        let n = e as NSError
        if n.domain == NSURLErrorDomain {
            switch n.code {
            case NSURLErrorNotConnectedToInternet: return "sem internet"
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return "não achei o servidor"
            case NSURLErrorTimedOut: return "o servidor não respondeu"
            default: break
            }
        }
        return n.localizedDescription
    }
}

/// Senhas no Keychain do iPhone (nunca no UserDefaults nem no repositório).
enum Chaveiro {
    /// v9.1: chave do adaptador (32 bytes, em 64 caracteres hexadecimais). Vai ao ESP32 pelo Bluetooth e
    /// você cola no Worker (segredo CHAVE).
    static var chaveAdaptadorHex: String? {
        guard let h = le("chaveAdaptador"), h.count == 64, h.allSatisfy(\.isHexDigit) else { return nil }
        return h.lowercased()
    }
    static var chaveAdaptador: Data? {
        guard let h = chaveAdaptadorHex else { return nil }
        var d = Data()
        var i = h.startIndex
        while i < h.endIndex {
            let j = h.index(i, offsetBy: 2)
            d.append(UInt8(h[i..<j], radix: 16) ?? 0)
            i = j
        }
        return d
    }
    /// Guarda uma chave copiada de outro lugar. false: não são 64 caracteres hexadecimais.
    static func guardaChaveAdaptador(_ texto: String) -> Bool {
        let h = texto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Nuvem.bytes(h) != nil else { return false }
        grava("chaveAdaptador", h)
        return true
    }
    static func geraChaveAdaptador() -> String {
        var b = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, b.count, &b) != errSecSuccess {
            b = (0..<32).map { _ in UInt8.random(in: 0...255) }
        }
        let h = b.map { String(format: "%02x", $0) }.joined()
        grava("chaveAdaptador", h)
        return h
    }

    private static let servico = "frx9.adaptador"

    static func le(_ conta: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: servico,
                                kSecAttrAccount as String: conta,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var r: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func grava(_ conta: String, _ valor: String?) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: servico,
                                kSecAttrAccount as String: conta]
        SecItemDelete(q as CFDictionary)
        guard let v = valor, !v.isEmpty else { return }
        var novo = q
        novo[kSecValueData as String] = Data(v.utf8)
        novo[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(novo as CFDictionary, nil)
    }
}
