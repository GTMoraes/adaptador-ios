import SwiftUI

struct AjustesView: View {
    @EnvironmentObject var conv: Conversor
    @EnvironmentObject var ativ: AtividadeAoVivo
    @State private var confirmarZerar = false

    var body: some View {
        NavigationStack {
            Form {
                bateria
                telaDoConversor
                contadores
                avisos
                liveActivity
                gravacao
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
            Text("O modo SWD devolve o furo SWDIO do J5 para o Pico. Enquanto ele estiver ligado, não chega telemetria.")
        }
    }

    private var sobre: some View {
        Section("Sobre") {
            Linha(rotulo: "Conexão", valor: conv.conexao.rotulo)
            Linha(rotulo: "Pacotes recebidos", valor: "\(conv.pacotes)")
            Linha(rotulo: "Build", valor: "\(BuildInfo.run) · \(BuildInfo.commit)")
            Linha(rotulo: "Compilado em", valor: BuildInfo.date)
        }
    }
}
