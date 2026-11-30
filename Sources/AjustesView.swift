import SwiftUI

struct AjustesView: View {
    @EnvironmentObject var conv: Conversor
    @EnvironmentObject var ativ: AtividadeAoVivo
    @State private var confirmarZerar = false
    @State private var confirmarReinicio = false
    @State private var confirmarAtualizacao = false

    var body: some View {
        NavigationStack {
            Form {
                bateria
                telaDoConversor
                contadores
                avisos
                liveActivity
                telinhaESP32
                checagem
                gravacao
                atualizacaoESP32
                sobre
            }
            .navigationTitle("Ajustes")
        }
    }

    private var bateria: some View {
        Section {
            Stepper(value: $conv.nominalAh, in: 1...12, step: 0.5) {
                Text("Capacidade nominal: \(Fmt.n(conv.nominalAh, 1)) Ah")
            }
            if let m = conv.capacidadeMedidaWh {
                Toggle(isOn: $conv.usarMedida) {
                    VStack(alignment: .leading) {
                        Text("Usar a capacidade medida")
                        Text("\(Fmt.wh(m)), do teste de capacidade").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Bateria")
        } footer: {
            Text("Usada só para estimar a energia restante e o tempo no painel. "
                 + "A porcentagem vem do conversor e não depende disto.")
        }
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

    private var telinhaESP32: some View {
        Section {
            Picker("Mostrar", selection: Binding(
                get: { conv.tel?.oledModo ?? 1 },
                set: { conv.definirOled($0) })) {
                Text("Nada").tag(0)
                Text("Painel").tag(1)
                Text("Gráfico").tag(2)
                Text("Alternando").tag(3)
            }
            Toggle(isOn: Binding(
                get: { conv.tel?.oledAvisos ?? true },
                set: { conv.enviar($0 ? .oledAvisosLiga : .oledAvisosDesl) })) {
                VStack(alignment: .leading) {
                    Text("Avisos de manutenção")
                    Text("Atualização por Wi-Fi, modo SWD, telinha travada e toques do botão")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let r = conv.tel?.oledResponde {
                Label(r ? "A tela respondeu ao ESP32" : "A tela não respondeu ao ESP32",
                      systemImage: r ? "checkmark.circle" : "exclamationmark.triangle")
                    .foregroundStyle(r ? Color.green : Color.orange)
                Button { conv.enviar(.oledTeste) } label: {
                    Label("Testar a tela (tudo aceso por 15 s)", systemImage: "rectangle.inset.filled")
                }
            }
        } header: {
            Text("Tela do ESP32 (OLED)")
        } footer: {
            if conv.tel?.oledModo == nil {
                Text("Precisa do ESP32 v5.2 (atualize por Wi-Fi).")
            } else {
                Text("Acende só durante carga ou descarga e mostra um resumo por 1 min no fim. "
                     + "Painel: potência, %, tempo restante e energia desta carga. "
                     + "Gráfico: potência do último minuto. Alternando: painel, gráfico, energia e USB-C a cada 4 s.")
            }
        }
        .disabled(conv.tel?.oledModo == nil)
    }

    private var checagem: some View {
        Section {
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
            Text(conv.tel?.intervaloMin == nil
                 ? "Precisa do ESP32 v6 (atualize por Wi-Fi)."
                 : "Dormindo, o ESP32 acorda nesse intervalo para ver se começou uma carga ou descarga "
                   + "(além do botão e do carregador, pelos fios 3 e 4). Cada checagem dura ~1,5 s: "
                   + "a cada 2 min, ~1% da bateria em duas semanas; a cada 30 min, quase nada.")
        }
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
            Text("O modo SWD devolve o furo SWDIO do J5 para o Pico. Enquanto ele estiver ligado, não chega telemetria. "
                 + "Ele desliga sozinho depois de 10 min (ESP32 v5).")
        }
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
                Linha(rotulo: "Último sono",
                      valor: t.ultimoSonoSoRelogio ? "só pelo relógio (2 min)" : "botão, carregador ou 2 min")
            }
            Linha(rotulo: "Build", valor: "\(BuildInfo.run) · \(BuildInfo.commit)")
            Linha(rotulo: "Compilado em", valor: BuildInfo.date)
        }
    }
}
