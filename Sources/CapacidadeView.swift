import SwiftUI

/// Teste de capacidade: da bateria cheia até o conversor desligar, somando a
/// energia que sai da bateria (medida pelo IP2366 e contada pelo U2).
struct CapacidadeView: View {
    @EnvironmentObject var conv: Conversor
    @State private var nome = UserDefaults.standard.string(forKey: "ultimoNome") ?? ""
    @State private var nominal = UserDefaults.standard.object(forKey: "ultimoNominal") as? Double ?? 4.0
    @State private var confirmarFim = false
    @State private var confirmarCancelar = false

    var body: some View {
        NavigationStack {
            List {
                if let x = conv.teste {
                    emAndamento(x)
                } else {
                    novoTeste
                }
                resultados
            }
            .navigationTitle("Capacidade")
        }
    }

    // MARK: Teste em andamento

    @ViewBuilder
    private func emAndamento(_ x: TesteCapacidade) -> some View {
        Section {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                VStack(alignment: .leading, spacing: 10) {
                    Text(x.nome).font(.headline)
                    HStack {
                        Grandeza(valor: Fmt.wh(x.wh), rotulo: "energia que saiu")
                        Grandeza(valor: Fmt.mah(x.mah), rotulo: "carga que saiu")
                    }
                    HStack {
                        Grandeza(valor: Fmt.duracao(ctx.date.timeIntervalSince(x.inicio)), rotulo: "tempo")
                        Grandeza(valor: Fmt.w(x.potenciaMedia), rotulo: "potência média")
                    }
                    if x.nominalAh > 0 {
                        let frac = min(1, x.mah / (x.nominalAh * 1000))
                        ProgressView(value: frac) {
                            Text("\(Fmt.pct(frac * 100)) dos \(Fmt.n(x.nominalAh, 1)) Ah nominais")
                                .font(.caption)
                        }
                    }
                    if let t = conv.tel {
                        Linha(rotulo: "Agora", valor: "\(Fmt.v(t.vbat)) · \(Fmt.w(t.pBat)) · \(t.estado.rotulo.lowercased())")
                    }
                    Linha(rotulo: "Menor tensão com carga", valor: Fmt.v(x.menorVComCarga))
                    let semDados = ctx.date.timeIntervalSince(x.ultimaAtualizacao)
                    if semDados > 10 {
                        Label("Sem dados há \(Fmt.duracao(semDados)). Se a bateria desligou, o teste termina sozinho em 2 min.",
                              systemImage: "antenna.radiowaves.left.and.right.slash")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("Teste em andamento")
        } footer: {
            Text(x.cheiaNoInicio
                 ? "Começou com a bateria cheia. Deixe descarregar até o conversor desligar."
                 : "Começou com a bateria em \(Fmt.pct(x.socInicial)): o resultado vai ser parcial.")
        }

        Section {
            Toggle("Manter a tela do iPhone acesa", isOn: $conv.manterTelaAcesaNoTeste)
            Button("Terminar agora") { confirmarFim = true }
                .confirmationDialog("Terminar o teste e guardar o resultado?", isPresented: $confirmarFim,
                                    titleVisibility: .visible) {
                    Button("Terminar e guardar") { conv.terminarTeste() }
                }
            Button("Cancelar sem guardar", role: .destructive) { confirmarCancelar = true }
                .confirmationDialog("Descartar este teste?", isPresented: $confirmarCancelar,
                                    titleVisibility: .visible) {
                    Button("Descartar", role: .destructive) { conv.cancelarTeste() }
                }
        }
    }

    // MARK: Novo teste

    private var novoTeste: some View {
        Section {
            TextField("Nome da bateria (ex.: DCB2104 nº 1)", text: $nome)
            Stepper(value: $nominal, in: 1...12, step: 0.5) {
                Text("Capacidade nominal: \(Fmt.n(nominal, 1)) Ah")
            }
            if let t = conv.tel {
                let cheia = t.cargaCompleta || t.soc >= 98
                Label(cheia ? "Bateria cheia: pode começar."
                            : "Bateria em \(Fmt.pct(t.soc)). Para medir a capacidade toda, carregue até completar.",
                      systemImage: cheia ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .foregroundStyle(cheia ? Color.green : Color.orange)
                    .font(.callout)
            }
            Button {
                UserDefaults.standard.set(nome, forKey: "ultimoNome")
                UserDefaults.standard.set(nominal, forKey: "ultimoNominal")
                conv.iniciarTeste(nome: nome, nominalAh: nominal)
            } label: {
                Label("Começar o teste", systemImage: "play.fill")
            }
            .disabled(conv.tel == nil)
        } header: {
            Text("Novo teste")
        } footer: {
            Text("""
            1. Carregue a bateria até o app avisar que a carga completou.
            2. Toque em Começar e ligue uma carga constante na USB-C (de 20 a 60 W é o ideal).
            3. Deixe descarregar até o conversor desligar. O app soma a energia que sai da bateria e guarda o resultado sozinho.
            O iPhone precisa ficar perto, com o app aberto ou em segundo plano.
            """)
        }
    }

    // MARK: Resultados

    private var resultados: some View {
        Section {
            if conv.resultados.isEmpty {
                Text("Nenhum teste ainda.").foregroundStyle(.secondary)
            }
            ForEach(conv.resultados) { r in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(r.nome).font(.headline)
                        Spacer()
                        Text(r.data.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Grandeza(valor: Fmt.wh(r.wh), rotulo: "energia")
                        Grandeza(valor: Fmt.mah(r.mah), rotulo: "carga")
                        Grandeza(valor: Fmt.pct(r.percentualNominal), rotulo: "dos \(Fmt.n(r.nominalAh, 1)) Ah")
                    }
                    Text("\(Fmt.duracao(r.duracao)) a \(Fmt.w(r.potenciaMedia)) em média · terminou em \(Fmt.v(r.vFinal))")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(r.cheiaNoInicio ? r.motivo : "\(r.motivo) · começou em \(Fmt.pct(r.socInicial)) (parcial)")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Usar nas estimativas do painel") { conv.usarComoCapacidade(r) }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderless)
                }
                .padding(.vertical, 4)
                .swipeActions {
                    Button(role: .destructive) { conv.apagarResultado(r) } label: {
                        Label("Apagar", systemImage: "trash")
                    }
                }
            }
        } header: {
            Text("Resultados")
        }
    }
}
