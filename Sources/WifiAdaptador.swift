import SwiftUI
import UIKit

// v9: Wi-Fi do adaptador. As redes e a rede própria vão ao ESP32 pelo Bluetooth (comandos
// 0x70–0x7F, nunca pela internet). As senhas ficam no Keychain do iPhone e na memória do ESP32.
//   70 i nS ssid nP senha · 72 n uri · 73 n usuário · 74 n senha (MQTT) · 75 n nome da rede própria
//   76 min flags (bit0 usar redes, bit1 rede própria) · 7F vv vv (fim, versão)

struct RedeWifi: Codable, Identifiable, Equatable {
    var id = UUID()
    var ssid: String
}

/// Rede que o ESP32 vê (comando 78, característica a1d50005).
struct RedeVista: Identifiable, Equatable {
    var id: String { ssid }
    var ssid: String
    var rssi: Int
    var segura: Bool
    var canal: Int
}

struct ConfigWifi: Codable, Equatable {
    var redes: [RedeWifi] = []
    var usarRedes = true
    var redePropria = false          // gasta mais que o resto do adaptador junto: só para quem ligar
    var apNome = "Adaptador-USBC"
    var apMin = 60
    /// Versão mandada ao ESP32 (ele devolve no pacote). 0 = nunca salva neste iPhone.
    var versao = 0
    /// App recém-instalado: as redes estão só no adaptador e a lista vazia daqui não as apaga. Some ao pôr uma rede aqui.
    var redesDoAdaptador: Bool? = nil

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
        let soNoAdaptador = c.redesDoAdaptador == true
        for i in 0..<4 where !soNoAdaptador {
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
        // v9.1: 72 = endereço do Worker (http), 74 = chave do adaptador (64 hexa). 73 não é mais usado.
        campo(0x72, enderecoAdaptador.trimmingCharacters(in: .whitespaces), 64)
        campo(0x73, "adaptador", 32)
        // sem a chave aqui (app recém-instalado), o adaptador continua com a que ele já tem
        if let k = Chaveiro.chaveAdaptadorHex { campo(0x74, k, 64) }
        if !soNoAdaptador || c.apNome != ConfigWifi().apNome {
            campo(0x75, c.apNome.trimmingCharacters(in: .whitespaces).isEmpty ? "Adaptador-USBC" : c.apNome, 32)
        }
        escreveBLE(Data([0x76, UInt8(max(0, min(120, c.apMin))), UInt8((c.usarRedes ? 1 : 0) | (c.redePropria ? 2 : 0))]))
        let v = UInt16(c.versao & 0xFFFF)
        escreveBLE(Data([0x7F, UInt8(v & 0xFF), UInt8(v >> 8)]))
        wifiEnviadaEm = Date()
        return true
    }

    /// Salva no iPhone e manda ao adaptador se o Bluetooth estiver conectado.
    @discardableResult
    func salvarWifi(_ nova: ConfigWifi, senhas: [UUID: String], site: String, endereco: String) -> Bool {
        var c = nova
        c.redes = Array(c.redes.map { RedeWifi(id: $0.id, ssid: $0.ssid.trimmingCharacters(in: .whitespaces)) }
                          .filter { !$0.ssid.isEmpty }.prefix(4))
        for r in wifiCfg.redes where !c.redes.contains(where: { $0.ssid == r.ssid }) { Chaveiro.grava("wifi:" + r.ssid, nil) }
        for r in c.redes { Chaveiro.grava("wifi:" + r.ssid, senhas[r.id] ?? "") }
        let s = site.trimmingCharacters(in: .whitespaces)
        let novoSite = s.isEmpty ? Conversor.sitePadrao : s
        let mudouAcesso = novoSite != siteURL
        siteURL = novoSite
        let e = endereco.trimmingCharacters(in: .whitespaces)
        enderecoAdaptador = e.isEmpty ? Conversor.enderecoAdaptadorPadrao : e
        c.redesDoAdaptador = c.redes.isEmpty && (wifiCfg.versao == 0 || wifiCfg.redesDoAdaptador == true) ? true : nil
        // sempre acima da que está no adaptador: num app recém-instalado, a contagem daqui recomeça
        c.versao = max(wifiCfg.versao, tel?.wifiCfgVersao ?? 0) % 65535 + 1
        wifiCfg = c
        avisaRelogio()
        if mudouAcesso { remoto.desconecta(); reconectarRemoto() }
        return enviarWifi()
    }

    /// Nome no Bluetooth (comando 7B, só pelo Bluetooth; até 29 bytes). O app acha o adaptador pelo
    /// serviço, não pelo nome, então trocar não atrapalha a conexão.
    static let nomeBLEPadrao = "[GT — Powerbank]"
    var nomeBLE: String { UserDefaults.standard.string(forKey: "nomeBLE") ?? Conversor.nomeBLEPadrao }

    @discardableResult
    func definirNomeBLE(_ nome: String) -> Bool {
        let n = nome.trimmingCharacters(in: .whitespaces)
        let u = Conversor.bytes(n, max: 29)
        guard !u.isEmpty, escreveBLE(Data([0x7B, UInt8(u.count)] + u)) else { return false }
        UserDefaults.standard.set(n, forKey: "nomeBLE")
        return true
    }

    /// Pede ao ESP32 a lista de redes que ele vê (só pelo Bluetooth). A resposta chega em recebeuRedes.
    /// nil = pediu; senão, o motivo de não dar para pedir.
    @discardableResult
    func procurarRedes() -> String? {
        guard bleConectado else { return "A procura é pelo Bluetooth: fique perto do adaptador." }
        guard tel?.wifi != nil else { return "O ESP32 ainda não tem Wi-Fi. Atualize para a v9." }
        guard escreveBLE(Data([0x78])) else { return "Não consegui falar com o adaptador agora." }
        redesChegando = []
        procurandoRedes = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(25))
            if procurandoRedes { procurandoRedes = false }
        }
        return nil
    }

    /// v9: 0 automático, 1 desligado, 2 liga a rede agora (conta como uso; fica pelo tempo escolhido). Só pelo Bluetooth.
    @discardableResult
    func wifiManual(_ m: UInt8) -> Bool { escreveBLE(Data([0x79, m])) }

    /// Nome de uma bateria pelo id gravado no histórico (4 bits).
    func nomeDaBateria(_ p: UInt8) -> String {
        if p == 0 { return "bateria não registrada" }
        if let x = perfis.first(where: { $0.id & 0x0F == Int(p) }) { return x.nome }
        return "bateria \(p)"
    }

    func recebeuRedes(_ d: Data) {
        let b = [UInt8](d)
        guard let tipo = b.first else { return }
        switch tipo {
        case 0x01, 0x10:
            guard b.count >= 7, b.count >= 7 + Int(b[6]) else { return }
            let ssid = String(decoding: b[7..<(7 + Int(b[6]))], as: UTF8.self)
            redesChegando.append(RedeVista(ssid: ssid, rssi: Int(Int8(bitPattern: b[3])), segura: b[4] != 0, canal: Int(b[5])))
        case 0x02, 0x11:
            redesVistas = redesChegando
            procurandoRedes = false
        case 0x03, 0x12:
            redesVistas = []
            procurandoRedes = false
            erro = "O adaptador não conseguiu procurar as redes agora. Tente de novo."
        default:
            break
        }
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
    @State private var site = ""
    @State private var endereco = ""
    @State private var chaveHex: String?
    @State private var confirmarChaveNova = false
    @State private var avisoChave: String?
    @State private var carregou = false
    @State private var aviso: String?
    @State private var mostrarRedes = false
    @State private var motivoSemProcura: String?
    @State private var avisoManual: String?
    @State private var nome = ""
    @State private var avisoNome: String?

    private let opcoesMin = [0, 15, 30, 60, 120]

    var body: some View {
        Form {
            nomeAdaptador
            alcance
            agora
            if redesSoNoAdaptador { avisoRedes }
            redes
            redePropria
            internet
            Section {
                Button {
                    let foi = conv.salvarWifi(cfg, senhas: senhas, site: site, endereco: endereco)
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
        .sheet(isPresented: $mostrarRedes) {
            RedesVistasView(jaCadastradas: Set(cfg.redes.map(\.ssid)), motivo: $motivoSemProcura) { rede, senha in
                escolheu(rede, senha: senha)
            }
            .environmentObject(conv)
        }
        .onAppear {
            guard !carregou else { return }
            carregou = true
            cfg = conv.wifiCfg
            if cfg.versao == 0, let t = conv.tel, t.wifiCfgVersao > 0 {      // app recém-instalado: o que o pacote conta
                cfg.usarRedes = t.usaRedes
                cfg.redePropria = t.redePropriaLigada
                cfg.apMin = t.apMin
            }
            for r in cfg.redes { senhas[r.id] = ConfigWifi.senha(r.ssid) }
            site = conv.siteURL
            endereco = conv.enderecoAdaptador
            chaveHex = Chaveiro.chaveAdaptadorHex
            nome = conv.nomeBLE
        }
    }

    // MARK: seções

    private var alcance: some View {
        Section {
            if let t = conv.tel, let m = t.radioModo {
                Picker("Potência", selection: Binding(get: { m }, set: { conv.enviarRadio(UInt8($0)) })) {
                    Text("Normal").tag(0)
                    Text("Máx. no uso").tag(1)
                    Text("Máx. sempre").tag(2)
                }
                .pickerStyle(.segmented)
                Linha(rotulo: "Agora", valor: t.radioNaMaxima ? "na máxima" : "normal")
            } else {
                Text("Precisa do ESP32 v9 mais novo.").foregroundStyle(.secondary)
            }
        } header: {
            Text("Alcance (Bluetooth e Wi-Fi)")
        } footer: {
            Text("Normal: Bluetooth +9 dBm, Wi-Fi 13 dBm. Máxima: Bluetooth +20 dBm, Wi-Fi 19,5 dBm (mais ou menos o "
                 + "dobro do alcance em campo aberto; quem ouve o iPhone continua igual). \"Máx. no uso\" sobe só "
                 + "durante carga ou descarga. Gasto extra estimado: poucos mW (o rádio transmite em rajadas curtas).")
        }
    }

    private var nomeAdaptador: some View {
        Section {
            TextField("Nome no Bluetooth", text: $nome)
                .autocorrectionDisabled()
            Button("Mudar o nome") {
                avisoNome = conv.definirNomeBLE(nome)
                    ? "Pronto. Vale já para quem procurar o adaptador; o nome completo aparece depois que ele reiniciar ou dormir."
                    : "Não mandei: precisa estar conectado pelo Bluetooth e o nome não pode ficar vazio."
            }
            .disabled(!conv.bleConectado || nome.trimmingCharacters(in: .whitespaces).isEmpty
                      || nome == conv.nomeBLE)
        } header: {
            Text("Nome do adaptador")
        } footer: {
            Text(avisoNome ?? "O nome que aparece nos apps de Bluetooth (até 29 bytes). O app acha o adaptador pelo "
                 + "serviço, não pelo nome. A rede própria tem o nome dela, mais abaixo.")
        }
    }

    private var agora: some View {
        Section {
            if let t = conv.tel, t.wifi != nil {
                Toggle("Wi-Fi do adaptador ligado", isOn: Binding(
                    get: { !t.wifiDesligadoApp },
                    set: { liga in avisoManual = conv.wifiManual(liga ? 0 : 1) ? nil : "Só pelo Bluetooth, perto do adaptador." }))
                if !t.wifiDesligadoApp && t.wifiModo != 2 {
                    Button {
                        avisoManual = conv.wifiManual(2)
                            ? (t.redePropriaLigada
                               ? "Ligando: rede de casa se estiver por perto; senão, a rede própria por \(cfg.apMin == 0 ? 15 : cfg.apMin) min."
                               : "Procurando a rede de casa. A rede própria está desligada, então ela não abre.")
                            : "Só pelo Bluetooth, perto do adaptador."
                    } label: {
                        Label("Ligar o Wi-Fi agora", systemImage: "wifi")
                    }
                }
                if let a = avisoManual { Text(a).font(.caption).foregroundStyle(.secondary) }
                Linha(rotulo: "Wi-Fi do adaptador", valor: t.wifiDesligadoApp ? "desligado por você" : modoWifi(t))
                if t.wifiModo == 2 {
                    Linha(rotulo: "Sinal", valor: "\(t.wifiRSSI) dBm")
                    if !t.ip.isEmpty { Linha(rotulo: "IP", valor: t.ip) }
                }
                if t.wifiModo == 3 {
                    Linha(rotulo: "Aparelhos conectados", valor: "\(t.apClientes)")
                    Linha(rotulo: "Desliga", valor: t.apMinRestantes == 255 ? "\(t.apMin) min depois do uso"
                                                                           : "em \(t.apMinRestantes) min")
                }
                if t.wifiFalha != 0 {
                    let nome = cfg.redes.indices.contains(t.wifiFalhaRede) ? "\"\(cfg.redes[t.wifiFalhaRede].ssid)\"" : "a rede"
                    Linha(rotulo: "Última tentativa", valor: t.wifiFalha == 1 ? "senha errada em \(nome)"
                          : t.wifiFalha == 2 ? "\(nome) não apareceu" : "\(nome) não respondeu")
                        .foregroundStyle(.orange)
                }
                Linha(rotulo: "Adaptador na internet", valor: internetDoAdaptador(t))
                if t.mqttConectado && !t.envioHttp {
                    Linha(rotulo: "Servidor", valor: t.mqttViaLocal ? "o da rede de casa" : "o da internet")
                }
                if !t.mqttConectado, let d = t.tlsDiagnostico {
                    Linha(rotulo: "Detalhe do erro", valor: d)
                }
                if let l = t.heapLivreKb, t.mqttErro != 0 {
                    Linha(rotulo: "Memória livre", valor: "\(l) KB (maior bloco \(t.heapKb) KB)")
                }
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

    /// App recém-instalado: o adaptador já tem as redes gravadas, e a lista daqui está vazia.
    private var redesSoNoAdaptador: Bool {
        conv.wifiCfg.redes.isEmpty && (conv.wifiCfg.versao == 0 || conv.wifiCfg.redesDoAdaptador == true)
            && (conv.tel?.wifiCfgVersao ?? 0) > 0
    }

    private var avisoRedes: some View {
        Section {
            Label {
                Text("As redes que você já cadastrou continuam no adaptador; ele só não conta quais são. Com a lista abaixo "
                     + "vazia, salvar não mexe nelas. Se puser uma rede aqui, a lista daqui entra no lugar da dele: ponha todas.")
                    .font(.callout)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
    }

    private var redes: some View {
        Section {
            Toggle("Usar as redes cadastradas", isOn: $cfg.usarRedes)
            Button {
                motivoSemProcura = conv.procurarRedes()
                mostrarRedes = true
            } label: {
                Label("Procurar redes perto do adaptador", systemImage: "wifi")
            }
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
                    Label("Digitar uma rede", systemImage: "plus")
                }
            }
        } header: {
            Text("Redes (até 4)")
        } footer: {
            Text("\"Procurar redes\" pede a lista ao próprio adaptador (perto, pelo Bluetooth): toque na rede e digite a senha. "
                 + "Acordado, o adaptador procura estas redes e entra na de sinal mais forte. Conectado, ele publica "
                 + "o estado em batt.frx9.com e aceita comandos do app pela internet. Gasto: ~0,1 W (~1% da bateria "
                 + "de 4 Ah a cada 6 a 7 h acordado). Dormindo, nada muda. Deslize para apagar uma rede.")
        }
    }

    private var redePropria: some View {
        Section {
            Toggle("Rede própria aberta", isOn: $cfg.redePropria)
            if let t = conv.tel, t.wifi != nil {
                Linha(rotulo: "No adaptador", valor: t.redePropriaLigada ? "ligada" : "desligada")
                if t.redePropriaLigada != cfg.redePropria {
                    Text("Falta mandar: toque em \"Salvar e mandar ao adaptador\", no fim desta tela.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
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
            Text("Desligada, o adaptador nunca abre rede (só a da atualização, quando você pede). Ligada, ela sobe depois de "
                 + "uma carga ou descarga (encaixar a bateria não liga) e fica no ar durante o uso e pelo tempo escolhido "
                 + "depois; o adaptador não dorme nesse tempo. Ao conectar, a página abre sozinha; se fechar, toque em "
                 + "\"Usar Sem Internet\" para continuar conectado. Gasto: ~0,4 W a mais que sem ela, ~0,7% da bateria de "
                 + "4 Ah (1,3% da de 2 Ah) por hora.")
        }
    }

    private var internet: some View {
        Group {
            Section {
                TextField("Endereço", text: $endereco, prompt: Text(Conversor.enderecoAdaptadorPadrao))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                Linha(rotulo: "Chave", valor: chaveHex.map { String($0.prefix(8)) + "…" } ?? "nenhuma ainda")
                if let k = chaveHex {
                    Button {
                        UIPasteboard.general.string = k
                        avisoChave = "Chave copiada. Cole no Cloudflare: Worker batt › Settings › Variables and Secrets › CHAVE."
                    } label: {
                        Label("Copiar a chave", systemImage: "doc.on.doc")
                    }
                }
                Button {
                    let r = conv.colarChave()
                    chaveHex = Chaveiro.chaveAdaptadorHex
                    avisoChave = r
                } label: {
                    Label(chaveHex == nil ? "Colar a chave" : "Colar outra chave", systemImage: "doc.on.clipboard")
                }
                Button {
                    if chaveHex == nil { novaChave() } else { confirmarChaveNova = true }
                } label: {
                    Label(chaveHex == nil ? "Gerar a chave" : "Gerar outra chave", systemImage: "key")
                }
                if let a = avisoChave { Text(a).font(.caption).foregroundStyle(.secondary) }
            } header: {
                Text("Adaptador na internet")
            } footer: {
                Text("O adaptador manda o estado ao batt.frx9.com por http simples (não sobra memória para conexão "
                     + "segura junto com o Bluetooth), assinado com esta chave. Os números ficam visíveis para quem "
                     + "estiver na mesma rede, mas ninguém sem a chave publica dados falsos nem manda comandos: cada "
                     + "comando sai daqui assinado e o ESP32 confere. Depois de gerar: \"Salvar e mandar ao "
                     + "adaptador\" (perto, Bluetooth) e cole a mesma chave no Worker.")
            }
            .confirmationDialog("Gerar outra chave?", isPresented: $confirmarChaveNova, titleVisibility: .visible) {
                Button("Gerar outra", role: .destructive) { novaChave() }
            } message: {
                Text("A atual para de valer: depois mande ao adaptador e troque o segredo CHAVE no Worker.")
            }
            Section {
                Toggle("Usar pela internet longe do Bluetooth", isOn: $conv.usarInternet)
                TextField("Site", text: $site, prompt: Text(Conversor.sitePadrao))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                if remotoComErro {
                    Button("Tentar conectar agora") { conv.reconectarRemoto() }
                }
            } header: {
                Text("Este iPhone pela internet")
            } footer: {
                Text("O app lê o adaptador no batt.frx9.com (https) e deixa lá os comandos, assinados com a mesma "
                     + "chave. Com o app aberto e sem Bluetooth há 5 s, o app entra pela internet; perto, o Bluetooth "
                     + "volta a mandar. Pela internet não dá para atualizar o ESP32 nem mudar o Wi-Fi.")
            }
        }
    }

    private func novaChave() {
        chaveHex = Chaveiro.geraChaveAdaptador()
        conv.avisaRelogio()
        avisoChave = "Chave nova gerada. Toque em \"Salvar e mandar ao adaptador\" e copie para o Worker."
    }

    /// Rede escolhida na lista: entra (ou troca a senha) e manda ao adaptador na hora.
    private func escolheu(_ rede: RedeVista, senha: String) {
        mostrarRedes = false
        if let i = cfg.redes.firstIndex(where: { $0.ssid == rede.ssid }) {
            senhas[cfg.redes[i].id] = senha
        } else {
            guard cfg.redes.count < 4 else {
                aviso = "Já há 4 redes. Apague uma (deslize para a esquerda) e escolha de novo."
                return
            }
            let n = RedeWifi(ssid: rede.ssid)
            cfg.redes.append(n)
            senhas[n.id] = senha
        }
        cfg.usarRedes = true
        let foi = conv.salvarWifi(cfg, senhas: senhas, site: site, endereco: endereco)
        let novo = conv.wifiCfg
        var s: [UUID: String] = [:]
        for r in novo.redes { s[r.id] = cfg.redes.first(where: { $0.ssid == r.ssid }).flatMap { senhas[$0.id] } ?? "" }
        cfg = novo
        senhas = s
        aviso = foi ? "Mandado. O adaptador tenta entrar em \"\(rede.ssid)\" agora; o resultado aparece em Agora."
                    : "Salvo no iPhone. Vai para o adaptador na próxima conexão pelo Bluetooth."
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
        if t.mqttSemSenha { return t.envioHttp ? "falta a chave" : "falta a senha" }
        if let e = t.mqttErroTexto { return t.mqttPausado ? "\(e) · tenta de novo em 5 min" : e }
        return "conectando…"
    }

    private var textoRemoto: String {
        switch conv.remotoEstado {
        case .desligado:
            if !conv.usarInternet { return "desligado" }
            return conv.bleConectado ? "não precisa (Bluetooth)" : "aguardando"
        case .conectando: return "conectando…"
        case .conectado: return "conectado"
        case .erro(let m): return m
        }
    }
}

/// Lista das redes que o adaptador vê. Toque: pede a senha (rede aberta: entra direto).
struct RedesVistasView: View {
    @EnvironmentObject var conv: Conversor
    @Environment(\.dismiss) private var fechar
    let jaCadastradas: Set<String>
    @Binding var motivo: String?
    let aoEscolher: (RedeVista, String) -> Void
    @State private var escolhida: RedeVista?
    @State private var pedirSenha = false
    @State private var senha = ""

    var body: some View {
        NavigationStack {
            List {
                if let m = motivo {
                    Text(m).foregroundStyle(.secondary)
                } else if conv.procurandoRedes {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("O adaptador está procurando…").foregroundStyle(.secondary)
                    }
                } else if conv.redesVistas.isEmpty {
                    Text("Nenhuma rede encontrada.").foregroundStyle(.secondary)
                }
                ForEach(conv.redesVistas) { r in
                    Button {
                        escolhida = r
                        senha = ConfigWifi.senha(r.ssid)
                        if r.segura { pedirSenha = true } else { aoEscolher(r, "") }
                    } label: {
                        HStack {
                            Image(systemName: "wifi", variableValue: nivel(r.rssi))
                            VStack(alignment: .leading) {
                                Text(r.ssid).foregroundStyle(.primary)
                                Text(detalhe(r)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if r.segura { Image(systemName: "lock.fill").foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            .navigationTitle("Redes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fechar") { fechar() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("Procurar de novo") { motivo = conv.procurarRedes() }.disabled(conv.procurandoRedes)
                }
            }
            .alert("Senha de \(escolhida?.ssid ?? "")", isPresented: $pedirSenha) {
                SecureField("Senha", text: $senha)
                Button("Conectar") { if let r = escolhida { aoEscolher(r, senha) } }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("O adaptador guarda a senha e tenta entrar na rede em seguida.")
            }
        }
    }

    private func nivel(_ rssi: Int) -> Double {
        rssi >= -55 ? 1 : rssi >= -67 ? 0.66 : rssi >= -78 ? 0.33 : 0.05
    }

    private func detalhe(_ r: RedeVista) -> String {
        var s = "\(r.rssi) dBm · canal \(r.canal)"
        if r.rssi < -75 { s += " · sinal fraco" }
        if jaCadastradas.contains(r.ssid) { s += " · já cadastrada" }
        return s
    }
}
