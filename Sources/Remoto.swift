import Foundation
import Security

// v9: o adaptador pela internet. MQTT 3.1.1 por WebSocket (wss://mqtt.frx9.com, o mesmo
// Mosquitto do Home Assistant). Assina adaptador/tel (o mesmo pacote do Bluetooth) e
// adaptador/status; manda comandos em adaptador/cmd (os mesmos bytes do Bluetooth).
// O ESP32 recusa pela internet: atualização (0x20) e a configuração do Wi-Fi (0x70–0x7F).

@MainActor
final class Remoto {
    enum Estado: Equatable {
        case desligado, conectando, conectado
        case erro(String)
    }

    private(set) var estado: Estado = .desligado { didSet { if estado != oldValue { aoMudar?(estado) } } }
    var aoMudar: ((Estado) -> Void)?
    /// Pacote de telemetria. `aoVivo` = false: mensagem retida (o último estado guardado no broker).
    var aoReceberTel: ((Data, Bool) -> Void)?
    var aoReceberStatus: (([String: Any], Bool) -> Void)?

    static let topicoTel = "adaptador/tel"
    static let topicoStatus = "adaptador/status"
    static let topicoCmd = "adaptador/cmd"

    private var tarefa: URLSessionWebSocketTask?
    private var sessao: URLSession?
    private var buf: [UInt8] = []
    private var ping: Task<Void, Never>?
    private var geracao = 0

    func conecta(url: URL, usuario: String, senha: String) {
        desconecta()
        geracao += 1
        let g = geracao
        estado = .conectando
        let s = URLSession(configuration: .ephemeral)
        sessao = s
        let t = s.webSocketTask(with: url, protocols: ["mqtt"])
        tarefa = t
        t.resume()
        let id = "adaptador-app-" + String(UUID().uuidString.prefix(8)).lowercased()
        var corpo: [UInt8] = Remoto.str("MQTT")
        corpo += [4, 0xC2, 0, 60]                  // versão 3.1.1, usuário + senha + sessão limpa, 60 s
        corpo += Remoto.str(id)
        corpo += Remoto.str(usuario)
        corpo += Remoto.str(senha)
        envia(Remoto.pacote(0x10, corpo))
        recebe(g)
    }

    func desconecta() {
        geracao += 1
        ping?.cancel()
        ping = nil
        if let t = tarefa {
            if estado == .conectado { t.send(.data(Data([0xE0, 0]))) { _ in } }
            t.cancel(with: .normalClosure, reason: nil)
        }
        tarefa = nil
        sessao?.finishTasksAndInvalidate()
        sessao = nil
        buf = []
        estado = .desligado
    }

    /// Comando (os mesmos bytes do Bluetooth), QoS 0.
    func publica(_ d: Data) {
        guard estado == .conectado else { return }
        var corpo: [UInt8] = Remoto.str(Remoto.topicoCmd)
        corpo += [UInt8](d)
        envia(Remoto.pacote(0x30, corpo))
    }

    // MARK: por dentro

    private func envia(_ d: [UInt8]) {
        tarefa?.send(.data(Data(d))) { _ in }
    }

    private func recebe(_ g: Int) {
        tarefa?.receive { [weak self] r in
            Task { @MainActor in
                guard let self, g == self.geracao else { return }
                switch r {
                case .success(let m):
                    switch m {
                    case .data(let d): self.buf += [UInt8](d)
                    case .string(let s): self.buf += [UInt8](s.utf8)
                    @unknown default: break
                    }
                    self.processa()
                    if g == self.geracao { self.recebe(g) }
                case .failure(let e):
                    self.falhou(Remoto.traduz(e))
                }
            }
        }
    }

    private func falhou(_ motivo: String) {
        let antes = estado
        desconecta()
        estado = .erro(antes == .conectado ? "a conexão caiu (\(motivo))" : motivo)
    }

    private func processa() {
        while buf.count >= 2 {
            var mult = 1, n = 0, i = 1
            var b: UInt8 = 0
            repeat {
                guard i < buf.count else { return }
                b = buf[i]
                i += 1
                n += Int(b & 127) * mult
                mult *= 128
                if mult > 128 * 128 * 128 * 128 { falhou("pacote inválido"); return }
            } while b & 128 != 0
            guard buf.count >= i + n else { return }
            let tipo = buf[0]
            let c = Array(buf[i..<(i + n)])
            buf.removeFirst(i + n)
            trata(tipo, c)
            if tarefa == nil { return }
        }
    }

    private func trata(_ tipo: UInt8, _ c: [UInt8]) {
        switch tipo & 0xF0 {
        case 0x20:                                                  // CONNACK
            guard c.count >= 2 else { return }
            if c[1] != 0 {
                falhou(c[1] == 4 || c[1] == 5 ? "usuário ou senha recusados" : "o servidor recusou (\(c[1]))")
                return
            }
            var sub: [UInt8] = [0, 1]
            sub += Remoto.str(Remoto.topicoTel)
            sub.append(0)
            sub += Remoto.str(Remoto.topicoStatus)
            sub.append(0)
            envia(Remoto.pacote(0x82, sub))
            estado = .conectado
            let g = geracao
            ping = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    guard let self, g == self.geracao else { return }
                    self.envia([0xC0, 0])                               // PINGREQ
                }
            }
        case 0x30:                                                  // PUBLISH
            guard c.count >= 2 else { return }
            let tl = Int(c[0]) << 8 | Int(c[1])
            guard c.count >= 2 + tl else { return }
            let topico = String(decoding: c[2..<(2 + tl)], as: UTF8.self)
            var p = 2 + tl
            let qos = (tipo >> 1) & 3
            if qos > 0 {
                guard c.count >= p + 2 else { return }
                if qos == 1 { envia([0x40, 2, c[p], c[p + 1]]) }    // PUBACK
                p += 2
            }
            let dado = Data(c[p...])
            let aoVivo = tipo & 1 == 0
            if topico == Remoto.topicoTel {
                aoReceberTel?(dado, aoVivo)
            } else if topico == Remoto.topicoStatus,
                      let j = try? JSONSerialization.jsonObject(with: dado) as? [String: Any] {
                aoReceberStatus?(j, aoVivo)
            }
        case 0x90:                                                  // SUBACK
            if c.count >= 4, c[2] == 0x80 || c[3] == 0x80 { falhou("sem permissão para ler o adaptador") }
        default:
            break                                                   // PINGRESP e outros
        }
    }

    static func str(_ s: String) -> [UInt8] {
        let b = [UInt8](s.utf8)
        var r: [UInt8] = [UInt8(b.count >> 8), UInt8(b.count & 255)]
        r += b
        return r
    }

    static func pacote(_ tipo: UInt8, _ corpo: [UInt8]) -> [UInt8] {
        var r: [UInt8] = [tipo]
        var n = corpo.count
        repeat {
            var x = UInt8(n % 128)
            n /= 128
            if n > 0 { x |= 128 }
            r.append(x)
        } while n > 0
        r += corpo
        return r
    }

    private static func traduz(_ e: Error) -> String {
        let n = e as NSError
        if n.domain == NSURLErrorDomain {
            switch n.code {
            case NSURLErrorNotConnectedToInternet: return "sem internet"
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return "não achei o servidor"
            case NSURLErrorTimedOut: return "o servidor não respondeu"
            case NSURLErrorBadServerResponse: return "o servidor não aceitou a conexão (endereço certo?)"
            default: break
            }
        }
        return n.localizedDescription
    }
}

/// Senhas no Keychain do iPhone (nunca no UserDefaults nem no repositório).
enum Chaveiro {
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
