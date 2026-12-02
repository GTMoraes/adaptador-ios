import SwiftUI

struct AjustesView: View {
    @EnvironmentObject var conv: Conversor
    @EnvironmentObject var ativ: AtividadeAoVivo
    @Environment(\.scenePhase) private var fase
    @State private var confirmarZerar = false
    @State private var confirmarReinicio = false
    @State private var confirmarAtualizacao = false
    @State private var ventPendente: (modo: Int, ate: Date)?
    @State private var confirmarU2Nova = false
    @State private var confirmarU2Volta = false

    var body: some View {
        NavigationStack {
            Form {
                bateria
                wifi
                telaDoConversor
                ventoinha
                contadores
                usbA
                avisos
                liveActivity
                telinhaESP32
                checagem
                botaoConversor
                registro
                gravacao
                atualizacaoESP32
                sobre
            }
            .navigationTitle("Ajustes")
        }
        // v8.1: com os Ajustes na tela, o ESP32 não dorme (dá tempo de atualizar sem nada ligado)
        .task(id: fase == .active && (conv.conexao == .conectado || conv.conexao == .internet)) {
            guard fase == .active else { return }
            while !Task.isCancelled {
                conv.manterAcordado()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private var bateria: some View {
        Section {
            NavigationLink {
                BateriasView()
            } label: {
                LabeledContent("Baterias", value: resumoBateria)
            }
        } header: {
            Text("Bateria")
        } footer: {
            Text("Usada na porcentagem pela energia (ESP32 v8), na energia restante e no tempo do painel. "
                 + "Com o ESP32 antigo, a porcentagem vem da tensão e não depende disto.")
        }
    }

    private var wifi: some View {
        Section {
            NavigationLink {
                WifiView()
            } label: {
                LabeledContent("Nome, Wi-Fi e internet", value: conv.resumoWifi)
            }
        } footer: {
            Text("Nome no Bluetooth, redes do adaptador, rede própria aberta e acesso pela internet (batt.frx9.com). ESP32 v9.")
        }
    }

    private var resumoBateria: String {
        let nome = conv.perfilEmUso?.nome ?? ""
        return conv.perfilFixo == nil ? "\(nome) (detectar sozinho)" : nome
    }

    private var telaDoConversor: some View {
        Section("Tela do conversor") {
            Button { conv.enviar(.ligarTela) } label: { Label("Acender", systemImage: "sun.max.fill") }
            Button { conv.enviar(.apagarTela) } label: { Label("Apagar", systemImage: "moon.fill") }
            Button { conv.enviar(.alternarTela) } label: { Label("Alternar (como o botão)", systemImage: "arrow.triangle.2.circlepath") }
            Button { confirmarReinicio = true } label: {
                Label("Reiniciar a telinha", systemImage: "restart")
            }
            .confirmationDialog("Reiniciar a telinha do conversor (U2)?", isPresented: $confirmarReinicio,
                                titleVisibility: .visible) {
                Button("Reiniciar", role: .destructive) { conv.enviar(.reiniciarU2) }
            } message: {
                Text("Use se a telinha travar. O conversor continua carregando e alimentando normalmente; "
                     + "a porcentagem e os contadores do U2 recomeçam.")
            }
        }
    }

    // MARK: Ventoinha (ESP32 v8 + U2 v3.3)

    private var ventModo: Int {
        if let p = ventPendente, p.ate > Date() { return p.modo }
        return conv.tel?.ventoinhaPedida ?? 0
    }

    private var ventoinha: some View {
        Section {
            Picker("Ventoinha", selection: Binding(
                get: { ventModo },
                set: { (m: Int) in
                    ventPendente = (modo: m, ate: Date().addingTimeInterval(4))
                    conv.definirVentoinha(m)
                })) {
                Text("Automática").tag(0)
                Text("Ligada").tag(1)
                Text("Desligada").tag(2)
            }
            .pickerStyle(.segmented)
            .disabled(conv.tel?.ventoinhaPedida == nil)
            if let t = conv.tel {
                Label(t.ventoinha ? "Girando agora" : "Parada agora",
                      systemImage: t.ventoinha ? "fanblades.fill" : "fanblades")
                    .foregroundStyle(t.ventoinha ? Color.cyan : Color.secondary)
            }
        } header: {
            Text("Ventoinha")
        } footer: {
            Text(rodapeVentoinha)
        }
    }

    private var rodapeVentoinha: String {
        var s = "Automática: liga acima de 2 A na USB-C e desliga 30 s depois de cair. "
        s += "Ligada: gira sempre que o conversor estiver trabalhando (parado, ela desliga para não gastar a bateria). "
        s += "Desligada: não gira, mas liga mesmo assim a partir de 4 A, por segurança. "
        s += "A escolha fica guardada no ESP32."
        if let t = conv.tel {
            if !t.esp32v8 { s += " Precisa do ESP32 v8." }
            else if t.ventoinhaNoU2 == nil { s += " Precisa do U2 v3.3 (Ajustes › Gravação do firmware do U2)." }
        }
        return s
    }

    // MARK: U2 pelo ESP32

    private func textoGravacao(_ e: Int) -> String {
        switch e {
        case 1: return "Preparando…"
        case 2: return "Lendo o U2…"
        case 3: return "Gravando…"
        case 4: return "Conferindo…"
        case 5: return "U2 gravado e conferido."
        case 6: return "O U2 já estava nessa versão."
        case 0x81: return "Sem resposta do SWD. Confira os fios dos pinos 0 e 1."
        case 0x82: return "O U2 não parou para gravar. Tente de novo."
        case 0x83: return "O U2 tem um firmware desconhecido: não gravei nada. Grave com o Pico."
        case 0x84: return "Falhou ao apagar. Tente de novo."
        case 0x85: return "A gravação não conferiu. Tente de novo: o ESP32 continua de onde parou."
        case 0x86: return "Falhou ao ler o U2. Tente de novo."
        case 0x87: return "A flash do U2 não destravou. Tente de novo."
        case 0x88: return "Bateria abaixo de 16 V: carregue um pouco antes de gravar."
        default: return "Erro \(e) na gravação."
        }
    }

    private var versaoU2: String {
        guard let t = conv.tel else { return "" }
        guard let v = t.u2Versao else { return t.esp32v8 ? "sem dados" : "" }
        return "v\(v / 10).\(v % 10)"
    }

    private var telinhaESP32: some View {
        Section {
            NavigationLink {
                TelaESP32View()
            } label: {
                LabeledContent("Tela do ESP32", value: resumoTelinha)
            }
        } header: {
            Text("Tela do ESP32 (OLED)")
        } footer: {
            Text("Quais telas aparecem durante carga ou descarga, o tempo de cada uma, o brilho, "
                 + "o texto ao encaixar a bateria e o teste da tela.")
        }
    }

    private var resumoTelinha: String {
        guard let t = conv.tel else { return "" }
        if let m = t.telas {
            let n = (m & 0x1F).nonzeroBitCount
            return n == 0 ? "Apagada" : (n == 1 ? "1 tela" : "\(n) telas")
        }
        switch t.oledModo ?? -1 {
        case 0: return "Nada"
        case 1: return "Painel"
        case 2: return "Gráfico"
        case 3: return "Alternando"
        default: return ""
        }
    }

    /// v9.3: de quantos em quantos segundos o ESP32 grava um registro do histórico.
    private var registro: some View {
        Section {
            Picker("Um registro a cada", selection: Binding(
                get: { conv.tel?.registroS ?? 10 },
                set: { conv.definirRegistro($0) })) {
                Text("10 s").tag(10)
                Text("15 s").tag(15)
                Text("30 s").tag(30)
                Text("60 s").tag(60)
            }
            .disabled(conv.tel?.registroS == nil)
        } header: {
            Text("Histórico do ESP32")
        } footer: {
            Text(conv.tel?.registroS == nil
                 ? "Precisa do ESP32 v9.3 (atualize por Wi-Fi). Até lá, um registro por minuto."
                 : "Cabem 3.840 registros no ESP32 (os mais antigos saem). Parado não grava, então conta só o "
                   + "tempo carregando ou alimentando: a cada 10 s, ~10,7 h de uso; 15 s, ~16 h; 30 s, ~32 h; "
                   + "60 s, ~64 h. O iPhone guarda tudo o que já baixou.")
        }
    }

    private var checagem: some View {
        Section {
            if let t = conv.tel, let a = t.segAcordado {      // ESP32 v9.6
                if let s = SonoESP32.desdeQueSaiu(t) {
                    SonoESP32.LinhaSono(titulo: "Desde que você saiu do app (\(SonoESP32.quando(s.quando)))",
                                    acordado: s.acordado, dormindo: s.dormindo)
                }
                SonoESP32.LinhaSono(titulo: "Desde que a bateria foi encaixada", acordado: a, dormindo: t.segDormindo)
                if t.repousoMin > 0 {
                    LabeledContent("Parado há", value: Fmt.duracao(Double(t.repousoMin) * 60))
                }
            }
            if let s = conv.tel?.sonoEmMinRaw {                // ESP32 v9.7
                LabeledContent("Dorme", value: s == 0xFE ? "não (saída USB-C desligada)"
                               : s == 0xFF ? "30 min depois de tudo parar" : "em \(s) min, se nada mudar")
            }
            Picker("Checagem pelo relógio", selection: Binding(
                get: { conv.tel?.intervaloMin ?? 2 },
                set: { conv.definirIntervalo($0) })) {
                Text("1 min").tag(1)
                Text("2 min").tag(2)
                Text("5 min").tag(5)
                Text("15 min").tag(15)
                Text("30 min").tag(30)
            }
            .disabled(conv.tel?.intervaloMin == nil)
        } header: {
            Text("Sono do ESP32")
        } footer: {
            Text(rodapeSono)
        }
    }

    /// Texto do rodapé do sono (montado aos pedaços: numa expressão só, o compilador demora a conferir os tipos).
    private var rodapeSono: String {
        guard let t = conv.tel, t.intervaloMin != nil else { return "Precisa do ESP32 v6 (atualize por Wi-Fi)." }
        var s = ""
        if t.esp32v97 { s += "Acordado, ele dorme 30 min depois de tudo parar (com a saída USB-C desligada, não dorme). " }
        s += "Dormindo, o ESP32 acorda nesse intervalo para ver se começou uma carga ou descarga "
        s += "(além do botão e do carregador, pelos fios 3 e 4). Cada checagem dura ~1,5 s: "
        s += "a cada 2 min, ~1% da bateria em duas semanas; a cada 30 min, quase nada."
        if t.segAcordado != nil {
            s += " Acordado (Bluetooth e Wi-Fi ligados), ele gasta bem mais: muito tempo acordado com nada "
            s += "ligado é o que desce a % parado. Com esta tela aberta ele não dorme."
        }
        return s
    }

    static func duracao(_ s: Int) -> String {
        s < 60 ? "\(s) s" : s % 60 == 0 ? "\(s / 60) min" : "\(s / 60) min \(s % 60) s"
    }

    static func ultimoSono(_ t: Telemetria) -> String {
        let n = t.intervaloMin.map { "\($0) min" } ?? "o intervalo"
        guard t.ultimoSonoSoRelogio else { return "botão, carregador ou a cada \(n)" }
        var s = "só pelo relógio"
        if let d = t.sonoDuracaoS { s += ", \(duracao(d))" }
        if let m = t.sonoMotivo { s += " (\(m))" }
        return s
    }

    private var atualizacaoESP32: some View {
        Section {
            if conv.atualizando, let ate = conv.atualizandoAte {
                Label("Rede DW-USBC-OTA aberta até \(ate.formatted(date: .omitted, time: .shortened))",
                      systemImage: "wifi")
                    .foregroundStyle(.orange)
            }
            Button { confirmarAtualizacao = true } label: {
                Label("Atualizar o ESP32 por Wi-Fi (5 min)", systemImage: "arrow.down.circle")
            }
            .disabled(conv.tel == nil || conv.atualizando)
            .confirmationDialog("Abrir o modo atualização do ESP32?", isPresented: $confirmarAtualizacao,
                                titleVisibility: .visible) {
                Button("Abrir por 5 min") { conv.pedirAtualizacao() }
            } message: {
                Text("O ESP32 reinicia com uma rede Wi-Fi própria e o Bluetooth some até a atualização terminar "
                     + "(ou até passar 5 min).")
            }
        } header: {
            Text("Firmware do ESP32")
        } footer: {
            Text("No PC, rode o 7-atualizar-sem-fio.bat: ele compila, entra na rede DW-USBC-OTA e manda o programa. "
                 + "Depois o ESP32 reinicia sozinho e o app volta a conectar.")
        }
    }

    private var contadores: some View {
        Section {
            Button { confirmarZerar = true } label: {
                Label("Zerar os contadores de energia", systemImage: "arrow.counterclockwise")
            }
            .confirmationDialog("Zerar os contadores de energia do conversor?", isPresented: $confirmarZerar,
                                titleVisibility: .visible) {
                Button("Zerar", role: .destructive) { conv.enviar(.zerarEnergia) }
            }
            Button { conv.enviar(.bateriaCheia) } label: {
                Label("Marcar a bateria como cheia (100%)", systemImage: "battery.100percent")
            }
        } header: {
            Text("Contadores")
        } footer: {
            Text("Os contadores também zeram sozinhos quando a bateria é tirada do conversor.")
        }
    }

    /// v9.4: a USB-A pelo sensor do U2, com a média de 10 s para ver se o próprio ESP32 aparece nele.
    private var usbA: some View {
        Section {
            if let t = conv.tel, let v = t.usbaV {
                LabeledContent("Agora", value: t.usbaEmUso
                               ? "\(Fmt.v(v)) · \(Fmt.a(t.usbaA)) · \(Fmt.w(t.pUsbA))"
                               : "nada ligado · \(Fmt.v(v))")
                LabeledContent("Sensor, média de 10 s", value: "\(Int((t.usbaMediaMA ?? 0).rounded())) mA")
                LabeledContent("Saiu por ela", value: Fmt.wh(t.eSaiuA))
                if t.wifi != nil {
                    Toggle("Wi-Fi do adaptador ligado", isOn: Binding(
                        get: { !t.wifiDesligadoApp },
                        set: { liga in _ = conv.wifiManual(liga ? 0 : 1) }))
                        .disabled(conv.conexao != .conectado)
                }
            } else {
                Text("Precisa do ESP32 v9.4 (atualize por Wi-Fi).")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("USB-A")
        } footer: {
            Text("O ESP32 lê o mesmo sensor da tela do conversor (18 mA por unidade). Conta como ligado acima de "
                 + "~130 mA na média de 5 s. A bateria não é medida nessa saída: o que sai dela é estimado "
                 + "como USB-A ÷ \(Fmt.n(Telemetria.eficUsbA, 2)).\n"
                 + "Teste: com nada na USB-A, olhe a média de 10 s com o Wi-Fi do adaptador ligado e depois "
                 + "desligado (espere uns 15 s em cada). Se mudar, o consumo do próprio ESP32 passa pelo sensor.")
        }
    }

    private var avisos: some View {
        Section {
            NavigationLink {
                AlertasView()
            } label: {
                HStack {
                    Label("Avisos", systemImage: "bell.badge.fill")
                    Spacer()
                    Text(conv.avisos ? (conv.avisosPermitidos == false ? "bloqueados" : "ligados") : "desligados")
                        .foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("Níveis da bateria, fim de carga do aparelho, queda de velocidade, carregador lento e mais.")
        }
    }

    private var liveActivity: some View {
        Section {
            if ativ.rodando {
                Label("Na tela de bloqueio e na Dynamic Island", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Button(role: .destructive) { ativ.encerrarManual() } label: {
                    Label("Encerrar agora", systemImage: "xmark.circle")
                }
            } else {
                Button { ativ.iniciarManual() } label: {
                    Label("Começar agora", systemImage: "play.circle.fill")
                }
                .disabled(conv.tel == nil)
            }
            Toggle(isOn: $ativ.automatica) {
                VStack(alignment: .leading) {
                    Text("Começar sozinha")
                    Text("Com o app aberto, ou pelo convite quando ele estiver fechado")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Picker("Some depois de terminar", selection: $ativ.minutosDepois) {
                Text("2 min").tag(2)
                Text("5 min").tag(5)
                Text("10 min").tag(10)
                Text("30 min").tag(30)
            }
            if !ativ.permitidaNoSistema {
                Label("Desligadas para o Adaptador em Ajustes do iPhone", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            if let f = ativ.falha {
                Text(f).font(.caption).foregroundStyle(.orange)
            }
            if ativ.rodando {
                Label(ativ.tokenPush != nil ? "Atualiza também pela internet, com o app fechado"
                                            : "Só pelo app (sem o código de push do iOS)",
                      systemImage: ativ.tokenPush != nil ? "icloud" : "icloud.slash")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let l = conv.laRemota {
                Text("Pela internet: " + l).font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("Live Activity")
        } footer: {
            Text("O iOS só deixa começar com o app aberto. Com ele fechado, no começo de uma carga ou descarga chega um "
                 + "convite (Ajustes › Avisos); um toque e ela começa. Ao terminar, mostra o resumo e some no tempo escolhido. "
                 + "É trocada por uma nova quando o app é aberto depois de 7 h (o limite do iOS é 8 h).")
        }
    }

    private var gravacao: some View {
        Section {
            if let t = conv.tel, t.esp32v8 {
                LabeledContent("Versão do U2", value: versaoU2)
                if (1...4).contains(t.u2Grava) {
                    HStack {
                        Text(textoGravacao(t.u2Grava))
                        Spacer()
                        ProgressView(value: Double(t.u2GravaPct) / 100).frame(width: 110)
                    }
                } else if t.u2Grava >= 5 {
                    Label(textoGravacao(t.u2Grava),
                          systemImage: t.u2Grava < 0x80 ? "checkmark.circle" : "exclamationmark.triangle")
                        .foregroundStyle(t.u2Grava < 0x80 ? Color.green : Color.orange)
                }
                // cada ESP32 traz um U2 novo e o anterior (para voltar)
                let v = Self.versoesU2(t)
                if t.u2Versao != v.alvo {
                    Button(t.u2Versao == nil ? "Gravar o U2 \(v.nova) (recuperar)" : "Atualizar o U2 para a \(v.nova)") {
                        confirmarU2Nova = true
                    }
                    .disabled((1...4).contains(t.u2Grava))
                } else {
                    Button("Voltar o U2 para a \(v.anterior)", role: .destructive) { confirmarU2Volta = true }
                        .disabled((1...4).contains(t.u2Grava))
                }
            }
            let swd = conv.tel?.modoSWD ?? false
            Label(swd ? "Modo SWD ligado: pode gravar o U2 com o Pico" : "Modo normal (telemetria ligada)",
                  systemImage: swd ? "wrench.and.screwdriver.fill" : "dot.radiowaves.left.and.right")
                .foregroundStyle(swd ? Color.orange : Color.secondary)
            Button(swd ? "Voltar ao modo normal" : "Ligar o modo SWD") {
                conv.enviar(swd ? .modoSWDDesl : .modoSWDLiga)
            }
        } header: {
            Text("Gravação do firmware do U2")
        } footer: {
            Text(rodapeGravacao)
        }
        .confirmationDialog("Atualizar o U2 para a \(conv.tel.map { Self.versoesU2($0).nova } ?? "nova versão")?",
                            isPresented: $confirmarU2Nova, titleVisibility: .visible) {
            Button("Gravar") { conv.enviar(.gravarU2Nova) }
        } message: {
            Text(textoGravarU2)
        }
        .confirmationDialog("Voltar o U2 para a \(conv.tel.map { Self.versoesU2($0).anterior } ?? "versão anterior")?",
                            isPresented: $confirmarU2Volta, titleVisibility: .visible) {
            Button("Voltar", role: .destructive) { conv.enviar(.voltarU2) }
        } message: {
            Text(conv.tel?.esp32v98 == true
                 ? "Sai o controle da saída USB-C pelo app e a leitura dos registradores. Dá para gravar a v3.5 de novo depois."
                 : conv.tel?.esp32v97 == true
                 ? "Sai o controle da saída USB-C pelo app. Dá para gravar a v3.4 de novo depois."
                 : "Sai a ventoinha manual e a % pela energia na tela do conversor. Dá para gravar a v3.3 de novo depois.")
        }
    }

    /// O U2 que este ESP32 grava e o anterior (para voltar).
    static func versoesU2(_ t: Telemetria) -> (alvo: Int, nova: String, anterior: String) {
        if t.esp32v98 { return (35, "v3.5", "v3.4") }
        if t.esp32v97 { return (34, "v3.4", "v3.3") }
        return (33, "v3.3", "v3.2")
    }

    /// v9.8: diagnóstico do botão do conversor e os registradores do chip de carga (só leitura).
    @ViewBuilder private var botaoConversor: some View {
        if let t = conv.tel, let tq = t.btnToques {
            Section {
                LabeledContent("Linha do botão agora", value: t.btnLinhaAlta ? "alta (3,3 V)" : "baixa (0 V)")
                LabeledContent("Solto, ela fica", value: !t.btnSoltoConhecido ? "aprendendo…"
                               : (t.btnSoltoAlto ? "em cima (aperta para 0 V)" : "embaixo (aperta para 3,3 V)"))
                LabeledContent("Toques contados", value: "\(tq) · duplos \(t.btnDuplos)")
                if let n = t.fioToques {                      // ESP32 v10
                    LabeledContent("Transistor no botão (pino 10)", value: Self.textoFio(t, n))
                    Button {
                        conv.testarFio()
                    } label: {
                        HStack {
                            Text("Testar o transistor (um toque)")
                            Spacer()
                            if t.fioConferindo { ProgressView() }
                        }
                    }
                    .disabled(t.fioConferindo)
                }
                if let r = t.ipRegs {
                    LabeledContent("0x00 controle", value: Self.hex(r.r00) + (r.r00 & 1 != 0 ? " · carga liberada" : " · carga bloqueada"))
                    LabeledContent("0x02 tensão de carga", value: Self.hex(r.r02) + " · ≈ " + Fmt.n(Double(2500 + 10 * r.r02) / 1000, 2) + " V por célula")
                    LabeledContent("0x03 corrente de carga", value: Self.hex(r.r03) + " · ≈ " + Fmt.n(Double(r.r03) / 10, 1) + " A")
                    LabeledContent("0x0B saída", value: Self.hex(r.r0b) + (r.r0b & 0x80 != 0 ? " · liberada" : " · bloqueada"))
                }
            } header: {
                Text("Botão do conversor (diagnóstico)")
            } footer: {
                Text(rodapeBotao(t))
            }
        }
    }

    static func hex(_ v: Int) -> String { String(format: "0x%02X", v) }

    static func textoFio(_ t: Telemetria, _ n: Int) -> String {
        if t.fioConferindo { return "conferindo…" }
        if t.fioOk { return t.fioFalhou ? "a telinha não contou o último toque" : "funcionando · \(n) toques contados" }
        return t.fioFalhou ? "o teste falhou: a telinha não contou o toque" : "ainda não testado"
    }

    private func rodapeBotao(_ t: Telemetria) -> String {
        var s = "Toque no botão do conversor e veja \"Toques contados\" subir (de 0 a 15, depois recomeça). "
        if t.fioToques != nil {
            s += t.fioOk
                ? "O ESP32 aperta o botão por um transistor no pino 10, e a telinha confere cada toque. "
                : "Quem liga e desliga a USB-C é um transistor no pino 10, em paralelo com o botão da placa principal. "
                  + "Depois de montar, toque em \"Testar o transistor\": se a telinha contar o toque, o controle aparece no Painel. "
        }
        if t.ipRegs != nil {
            s += "Os registradores do chip de carga são só lidos, nunca escritos. O mapa deles não é oficial: "
            s += "se o 0x02 der ~4,10 V por célula (onde este conversor para de carregar), o mapa bate com este chip."
        } else if t.u2Versao == 35 {
            s += "Os registradores aparecem com o chip de carga acordado (carregando ou alimentando)."
        }
        return s
    }

    private var rodapeGravacao: String {
        var s = conv.tel?.esp32v97 == true ? "O ESP32 grava" : "O ESP32 v8 grava"
        s += " o U2 pelos mesmos fios, sem o Pico, em poucos segundos. Ele só grava se o U2 estiver "
        if let t = conv.tel, t.esp32v97 {
            let v = Self.versoesU2(t)
            s += "na \(v.anterior) ou na \(v.nova) (os arquivos das duas e o backup do original ficam no PC). "
        } else {
            s += "na v3.2 ou na v3.3 (o backup é o arquivo da v3.2 no PC). "
        }
        s += "O modo SWD devolve o furo SWDIO do J5 para o Pico; enquanto ele estiver ligado, não chega telemetria. "
        s += "Ele desliga sozinho depois de 10 min."
        return s
    }

    private var textoGravarU2: String {
        var s = "O ESP32 grava pelo SWD, em uns 5 s. A telinha do conversor congela durante a gravação e depois "
        s += "reinicia (a % e os contadores do U2 recomeçam); o conversor continua carregando e alimentando. "
        s += "Não tire a bateria nesse meio tempo. "
        if conv.tel?.esp32v98 == true {
            s += "A v3.5 aperta o botão do conversor para o lado certo (ligar e desligar a saída USB-C pelo app), "
            s += "conta os toques nele e lê, só lendo, os registradores do chip de carga."
        } else if conv.tel?.esp32v97 == true {
            s += "A v3.4 deixa o ESP32 apertar o botão do conversor (ligar e desligar a saída USB-C pelo app) e conta os toques nele."
        } else {
            s += "A v3.3 traz a ventoinha manual e a % pela energia na tela do conversor."
        }
        return s
    }

    private var sobre: some View {
        Section("Sobre") {
            Linha(rotulo: "Conexão", valor: conv.conexao.rotulo)
            Linha(rotulo: "Pacotes recebidos", valor: "\(conv.pacotes)")
            if let r = conv.tel?.u2Reinicios {
                Linha(rotulo: "Telinha reiniciada pelo ESP32", valor: r == 1 ? "1 vez" : "\(r) vezes")
            }
            if let m = conv.tel?.u2MotivoReset {
                Linha(rotulo: "Último reinício da telinha", valor: m)
            }
            if let q = conv.tel?.u2ReiniciosQuentes, q > 0 {
                Linha(rotulo: "Reinícios sem perder a %", valor: "\(q)")
            }
            if let t = conv.tel, t.diag != nil {
                Linha(rotulo: "Fio do pino 3 (SDA)",
                      valor: t.fio3Agora ? "com atividade" : (t.fio3Visto ? "visto desde que ligou" : "nunca visto"))
                Linha(rotulo: "Fio do pino 4 (SCL)",
                      valor: t.fio4Agora ? "com atividade" : (t.fio4Visto ? "visto desde que ligou" : "nunca visto"))
                Linha(rotulo: "Último sono", valor: Self.ultimoSono(t))
                if t.sonoSemFiosVezes > 0 {
                    Linha(rotulo: "Sonos sem os fios", valor: t.sonoSemFiosVezes >= 15 ? "15 ou mais" : "\(t.sonoSemFiosVezes)")
                }
            }
            Linha(rotulo: "Build", valor: "\(BuildInfo.run) · \(BuildInfo.commit)")
            Linha(rotulo: "Compilado em", valor: BuildInfo.date)
        }
    }
}

/// ESP32 v9.6: quanto tempo o ESP32 ficou acordado e dormindo. Ao sair do app guarda os contadores
/// do último pacote; nos Ajustes mostra a diferença até agora.
enum SonoESP32 {
    private static let ud = UserDefaults.standard

    static func guardar(_ t: Telemetria?, _ quando: Date?) {
        guard let t, let a = t.segAcordado, let quando else { return }
        ud.set(a, forKey: "sono.acordado")
        ud.set(t.segDormindo, forKey: "sono.dormindo")
        ud.set(quando.timeIntervalSince1970, forKey: "sono.quando")
    }

    static func desdeQueSaiu(_ t: Telemetria) -> (acordado: Int, dormindo: Int, quando: Date)? {
        guard let a = t.segAcordado, ud.object(forKey: "sono.quando") != nil else { return nil }
        let a0 = ud.integer(forKey: "sono.acordado"), d0 = ud.integer(forKey: "sono.dormindo")
        guard a >= a0, t.segDormindo >= d0 else { return nil }       // o ESP32 recomeçou (bateria trocada)
        return (a - a0, t.segDormindo - d0, Date(timeIntervalSince1970: ud.double(forKey: "sono.quando")))
    }

    static func quando(_ d: Date) -> String {
        Calendar.current.isDateInToday(d) ? d.formatted(date: .omitted, time: .shortened)
            : d.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }

    struct LinhaSono: View {
        let titulo: String
        let acordado: Int
        let dormindo: Int

        var body: some View {
            let total = acordado + dormindo
            VStack(alignment: .leading, spacing: 3) {
                Text(titulo)
                Text("Acordado \(Fmt.duracao(Double(acordado))) · dormindo \(Fmt.duracao(Double(dormindo)))"
                     + (total > 0 ? " (\(acordado * 100 / total)% acordado)" : ""))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }
}
