import SwiftUI

// v9: Wi-Fi do adaptador. As redes e a rede própria vão ao ESP32 pelo Bluetooth (comandos
// 0x70–0x7F, nunca pela internet). As senhas ficam no Keychain do iPhone e na memória do ESP32.
//   70 i nS ssid nP senha · 72 n uri · 73 n usuário · 74 n senha (MQTT) · 75 n nome da rede própria
//   76 min flags (bit0 usar redes, bit1 rede própria) · 7F vv vv (fim, versão)

struct RedeWifi: Codable, Identifiable, Equatable {
    var id = UUID()
    var ssid: String
}

struct ConfigWifi: Codable, Equatable {
    var redes: [RedeWifi] = []
    var usarRedes = true
    var redePropria = true
    var apNome = "Adaptador-USBC"
    var apMin = 60
    /// Versão mandada ao ESP32 (ele devolve no pacote). 0 = nunca salva neste iPhone.
    var versao = 0

    static func salva() -> ConfigWifi {
        guard let d = UserDefaults.standard.data(forKey: "wifiCfg"),
              let c = try? JSONDecoder().decode(ConfigWifi.self, from: d) else { return ConfigWifi() }
        return c
    }

    static func senha(_ ssid: String) -> String { Chaveiro.le("wifi:" + ssid) ?? "" }
}

extension Conversor {
    /// Corta pelo número de bytes em UTF-8 sem partir um caractere.
    static func bytes(_ s: String, max: Int) -> [UInt8] {
        var t = s
        while t.utf8.count > max { t.removeLast() }
        return Array(t.utf8)
    }

    /// Manda a configuração inteira ao ESP32 (só pelo Bluetooth). false = sem Bluetooth.
    @discardableResult
    func enviarWifi() -> Bool {
        guard bleConectado else { return false }
        let c = wifiCfg
        for i in 0..<4 {
            var b: [UInt8] = [0x70, UInt8(i)]
            if i < c.redes.count {
                let s = Conversor.bytes(c.redes[i].ssid, max: 32)
                let w = Conversor.bytes(ConfigWifi.senha(c.redes[i].ssid), max: 64)
                b += [UInt8(s.count)] + s + [UInt8(w.count)] + w
            } else {
                b += [0]
            }
            escreveBLE(Data(b))
        }
        func campo(_ op: UInt8, _ s: String, _ m: Int) {
            let u = Conversor.bytes(s, max: m)
            escreveBLE(Data([op, UInt8(u.count)] + u))
        }
        campo(0x72, mqttURL.trimmingCharacters(in: .whitespaces), 64)
        campo(0x73, mqttUsuario.trimmingCharacters(in: .whitespaces), 32)
        campo(0x74, Chaveiro.le("mqttSenha") ?? "", 64)
        campo(0x75, c.apNome.trimmingCharacters(in: .whitespaces).isEmpty ? "Adaptador-USBC" : c.apNome, 32)
        escreveBLE(Data([0x76, UInt8(max(0, min(120, c.apMin))), UInt8((c.usarRedes ? 1 : 0) | (c.redePropria ? 2 : 0))]))
        let v = UInt16(c.versao & 0xFFFF)
        escreveBLE(Data([0x7F, UInt8(v & 0xFF), UInt8(v >> 8)]))
        wifiEnviadaEm = Date()
        return true
    }

    /// Salva no iPhone e manda ao adaptador se o Bluetooth estiver conectado.
    @discardableResult
    func salvarWifi(_ nova: ConfigWifi, senhas: [UUID: String], mqttSenha: String, servidor: String, usuario: String) -> Bool {
        var c = nova
        c.redes = Array(c.redes.map { RedeWifi(id: $0.id, ssid: $0.ssid.trimmingCharacters(in: .whitespaces)) }
                          .filter { !$0.ssid.isEmpty }.prefix(4))
        for r in wifiCfg.redes where !c.redes.contains(where: { $0.ssid == r.ssid }) { Chaveiro.grava("wifi:" + r.ssid, nil) }
        for r in c.redes { Chaveiro.grava("wifi:" + r.ssid, senhas[r.id] ?? "") }
        let mudouAcesso = mqttSenha != (Chaveiro.le("mqttSenha") ?? "") || servidor != mqttURL || usuario != mqttUsuario
        Chaveiro.grava("mqttSenha", mqttSenha)
        mqttURL = servidor.trimmingCharacters(in: .whitespaces)
        mqttUsuario = usuario.trimmingCharacters(in: .whitespaces)
        c.versao = wifiCfg.versao % 65535 + 1
        wifiCfg = c
        if mudouAcesso { remoto.desconecta(); reconectarRemoto() }
        return enviarWifi()
    }

    /// Ao conectar pelo Bluetooth: se o ESP32 tem outra versão da configuração, manda de novo.
    func verificaWifi(_ t: Telemetria) {
        guard bleConectado, t.wifi != nil, wifiCfg.versao > 0, t.wifiCfgVersao != wifiCfg.versao & 0xFFFF,
              Date().timeIntervalSince(wifiEnviadaEm ?? .distantPast) > 15 else { return }
        enviarWifi()
    }

    /// Resumo para a linha dos Ajustes.
    var resumoWifi: String {
        if conexao == .internet { return "pela internet agora" }
        guard let t = tel, t.wifi != nil else { return wifiCfg.versao > 0 ? "configurado" : "" }
        switch t.wifiModo {
        case 2: return t.wifiRede.flatMap { i in wifiCfg.redes.indices.contains(i) ? wifiCfg.redes[i].ssid : nil } ?? "na rede"
        case 3: return "rede própria no ar"
        case 1: return "procurando"
        default: return "desligado"
        }
    }
}

struct WifiView: View {
    @EnvironmentObject var conv: Conversor
    @State private var cfg = ConfigWifi()
    @State private var senhas: [UUID: String] = [:]
    @State private var servidor = ""
    @State private var usuario = ""
    @State private var senhaMQTT = ""
    @State private var carregou = false
    @State private var aviso: String?

    private let opcoesMin = [0, 15, 30, 60, 120]

    var body: some View {
        Form {
            agora
            redes
            redePropria
            internet
            Section {
                Button {
                    let foi = conv.salvarWifi(cfg, senhas: senhas, mqttSenha: senhaMQTT, servidor: servidor, usuario: usuario)
                    cfg = conv.wifiCfg
                    aviso = foi ? "Mandado ao adaptador. Ele reinicia o Wi-Fi com a configuração nova."
                                : "Salvo no iPhone. Vai para o adaptador na próxima conexão pelo Bluetooth."
                } label: {
                    Label("Salvar e mandar ao adaptador", systemImage: "square.and.arrow.up")
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let a = aviso { Text(a) }
                    Text("A configuração do Wi-Fi só vai pelo Bluetooth, perto do conversor (nunca pela internet).")
                }
            }
        }
        .navigationTitle("Wi-Fi e internet")
        .onAppear {
            guard !carregou else { return }
            carregou = true
            cfg = conv.wifiCfg
            for r in cfg.redes { senhas[r.id] = ConfigWifi.senha(r.ssid) }
            servidor = conv.mqttURL
            usuario = conv.mqttUsuario
            senhaMQTT = Chaveiro.le("mqttSenha") ?? ""
        }
    }

    // MARK: seções

    private var agora: some View {
        Section {
            if let t = conv.tel, t.wifi != nil {
                Linha(rotulo: "Wi-Fi do adaptador", valor: modoWifi(t))
                if t.wifiModo == 2 {
                    Linha(rotulo: "Sinal", valor: "\(t.wifiRSSI) dBm")
                    if !t.ip.isEmpty { Linha(rotulo: "IP", valor: t.ip) }
                }
                if t.wifiModo == 3 {
                    Linha(rotulo: "Aparelhos conectados", valor: "\(t.apClientes)")
                    Linha(rotulo: "Desliga", valor: t.apMinRestantes == 255 ? "\(t.apMin) min depois do uso"
                                                                           : "em \(t.apMinRestantes) min")
                }
                Linha(rotulo: "Adaptador na internet", valor: internetDoAdaptador(t))
                Linha(rotulo: "Configuração", valor: t.wifiCfgVersao == 0 ? "padrão de fábrica"
                      : t.wifiCfgVersao == conv.wifiCfg.versao & 0xFFFF ? "em dia (versão \(t.wifiCfgVersao))"
                      : "versão \(t.wifiCfgVersao) (aqui: \(conv.wifiCfg.versao))")
            } else if conv.tel != nil {
                Text("O ESP32 ainda não tem Wi-Fi. Atualize para a v9 (Ajustes › Firmware do ESP32).")
                    .foregroundStyle(.secondary)
            } else {
                Text("Sem dados do adaptador agora.").foregroundStyle(.secondary)
            }
            Linha(rotulo: "Este iPhone pela internet", valor: textoRemoto)
            Link(destination: URL(string: "https://batt.frx9.com")!) {
                Label("Abrir batt.frx9.com", systemImage: "safari")
            }
        } header: {
            Text("Agora")
        }
    }

    private var redes: some View {
        Section {
            Toggle("Usar as redes cadastradas", isOn: $cfg.usarRedes)
            ForEach($cfg.redes) { $r in
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Nome da rede (SSID)", text: $r.ssid)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Senha (vazio = rede aberta)", text: Binding(
                        get: { senhas[r.id] ?? "" },
                        set: { senhas[r.id] = $0 }))
                }
            }
            .onDelete { cfg.redes.remove(atOffsets: $0) }
            if cfg.redes.count < 4 {
                Button {
                    let n = RedeWifi(ssid: "")
                    cfg.redes.append(n)
                    senhas[n.id] = ""
                } label: {
                    Label("Adicionar rede", systemImage: "plus")
                }
            }
        } header: {
            Text("Redes (até 4)")
        } footer: {
            Text("Acordado, o adaptador procura estas redes e entra na de sinal mais forte. Conectado, ele publica "
                 + "o estado em batt.frx9.com e aceita comandos do app pela internet. Gasto: ~0,1 W (~1% da bateria "
                 + "de 4 Ah a cada 6 a 7 h acordado). Dormindo, nada muda. Deslize para apagar uma rede.")
        }
    }

    private var redePropria: some View {
        Section {
            Toggle("Rede própria aberta", isOn: $cfg.redePropria)
            if cfg.redePropria {
                TextField("Nome da rede", text: $cfg.apNome)
                    .autocorrectionDisabled()
                Picker("Depois do uso", selection: $cfg.apMin) {
                    ForEach(opcoesMin, id: \.self) { m in
                        Text(m == 0 ? "só durante o uso" : m < 60 ? "\(m) min" : "\(m / 60) h").tag(m)
                    }
                }
            }
        } header: {
            Text("Sem rede conhecida por perto")
        } footer: {
            Text("Só liga depois de uma carga ou descarga (encaixar a bateria não liga) e fica no ar durante o uso e "
                 + "pelo tempo escolhido depois; o adaptador não dorme nesse tempo. Ao conectar, a página abre "
                 + "sozinha; se fechar, toque em \"Usar Sem Internet\" para continuar conectado. Gasto: ~0,6 W com o "
                 + "Bluetooth, ~1% da bateria de 4 Ah (2% da de 2 Ah) por hora.")
        }
    }

    private var internet: some View {
        Section {
            Toggle("Usar pela internet longe do Bluetooth", isOn: $conv.usarInternet)
            TextField("Servidor", text: $servidor)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            TextField("Usuário", text: $usuario)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Senha", text: $senhaMQTT)
            if remotoComErro {
                Button("Tentar conectar agora") { conv.reconectarRemoto() }
            }
        } header: {
            Text("Acesso pela internet (MQTT)")
        } footer: {
            Text("O mesmo usuário vale para o adaptador e para este iPhone (usuário do Home Assistant, como o do "
                 + "ventilador). Com o app aberto e sem Bluetooth há 5 s, o app entra pela internet; perto, o "
                 + "Bluetooth volta a mandar. Pela internet não dá para atualizar o ESP32 nem mudar o Wi-Fi.")
        }
    }

    // MARK: textos

    private var remotoComErro: Bool {
        if case .erro = conv.remotoEstado { return true }
        return false
    }

    private func modoWifi(_ t: Telemetria) -> String {
        switch t.wifiModo {
        case 1: return "procurando as redes"
        case 2:
            if let i = t.wifiRede, cfg.redes.indices.contains(i) { return "na rede \(cfg.redes[i].ssid)" }
            return "conectado a uma rede"
        case 3: return "rede própria no ar"
        default: return t.usaRedes || t.redePropriaLigada ? "desligado agora" : "desligado nos ajustes"
        }
    }

    private func internetDoAdaptador(_ t: Telemetria) -> String {
        if t.wifiModo != 2 { return "não (sem rede de casa)" }
        if t.mqttConectado { return "conectado" }
        if t.mqttSemSenha { return "falta a senha" }
        if let e = t.mqttErroTexto { return t.mqttPausado ? "\(e) · tenta de novo em 5 min" : e }
        return "conectando…"
    }

    private var textoRemoto: String {
        switch conv.remotoEstado {
        case .desligado:
            if !conv.usarInternet { return "desligado" }
            if !conv.temSenhaMQTT { return "falta a senha" }
            return conv.bleConectado ? "não precisa (Bluetooth)" : "aguardando"
        case .conectando: return "conectando…"
        case .conectado: return "conectado"
        case .erro(let m): return m
        }
    }
}
