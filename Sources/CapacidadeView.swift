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
                        Grandeza(valor: Fmt.wh(x.whMedido), rotulo: x.pelaCarga ? "energia que entrou" : "energia que saiu")
                        Grandeza(valor: Fmt.mah(x.mahMedido), rotulo: x.pelaCarga ? "carga que entrou" : "carga que saiu")
                    }
                    HStack {
                        Grandeza(valor: Fmt.duracao(ctx.date.timeIntervalSince(x.inicio)), rotulo: "tempo")
                        Grandeza(valor: Fmt.w(x.potenciaMedia), rotulo: "potência média")
                    }
                    if x.nominalAh > 0 {
                        let frac = min(1, x.mahMedido / (x.nominalAh * 1000))
                        ProgressView(value: frac) {
                            Text("\(Fmt.pct(frac * 100)) dos \(Fmt.n(x.nominalAh, 1)) Ah nominais")
                                .font(.caption)
                        }
                    }
                    if let t = conv.tel {
                        Linha(rotulo: "Agora", valor: "\(Fmt.v(t.vbat)) · \(Fmt.w(t.pBat)) · \(([t.rotuloEstado] + [t.rotuloEstado2].compactMap { $0 }).joined(separator: ", ").lowercased())")
                    }
                    if !x.pelaCarga {
                        Linha(rotulo: "Menor tensão com carga", valor: Fmt.v(x.menorVComCarga))
                    }
                    if x.peloHistorico {
                        let perto = conv.conexao == .conectado
                        Label(perto
                              ? "Somado pelos registros do ESP32. Pode se afastar com o iPhone."
                              : "Sem conexão. O ESP32 continua gravando; o resultado chega quando ele e o iPhone se encontrarem.",
                              systemImage: perto ? "internaldrive" : "antenna.radiowaves.left.and.right.slash")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if ctx.date.timeIntervalSince(x.ultimaAtualizacao) > 10 {
                        let semDados = ctx.date.timeIntervalSince(x.ultimaAtualizacao)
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
            Text(rodape(x))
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

    private func linhaMotivo(_ r: ResultadoCapacidade) -> String {
        var s = r.pelaCarga == true ? "Pela carga · " : ""
        s += r.motivo
        if !r.cheiaNoInicio { s += " · começou em \(Fmt.pct(r.socInicial)) (parcial)" }
        return s
    }

    private func rodape(_ x: TesteCapacidade) -> String {
        if x.pelaCarga {
            return x.completo
                ? "Pela carga: começou com a bateria vazia. Deixe carregar até completar."
                : "Pela carga, começando em \(Fmt.pct(x.socInicial)): o resultado vai ser parcial."
        }
        return x.completo
            ? "Começou com a bateria cheia. Deixe descarregar até o conversor desligar."
            : "Começou com a bateria em \(Fmt.pct(x.socInicial)): o resultado vai ser parcial."
    }

    // MARK: Novo teste

    private var novoTeste: some View {
        Section {
            TextField("Nome da bateria (ex.: DCB2104 nº 1)", text: $nome)
                .onAppear {
                    if nome.isEmpty, let p = conv.perfilEmUso { nome = p.nome; nominal = p.nominalAh }
                }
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
            Pela descarga (o mais fiel): carregue até a carga completar, toque em Começar e ligue uma carga constante \
            na USB-C (de 20 a 60 W é o ideal) até o conversor desligar.
            Pela carga: com a bateria vazia (o conversor desligou a saída), toque em Começar e ligue o carregador \
            até completar. Vale pelos mAh; os Wh que entram incluem as perdas de carregar.
            O app percebe sozinho qual dos dois é e guarda o resultado quando acaba.
            Com o ESP32 v6 ou mais novo, o iPhone pode ir embora: o ESP32 grava tudo e o app soma quando você voltar. \
            Esqueceu de começar? Abra a descarga no Histórico e toque em "Guardar como teste de capacidade".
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
                        Grandeza(valor: Fmt.wh(r.wh), rotulo: r.pelaCarga == true ? "energia (entrou)" : "energia")
                        Grandeza(valor: Fmt.mah(r.mah), rotulo: r.pelaCarga == true ? "carga (entrou)" : "carga")
                        Grandeza(valor: Fmt.pct(r.percentualNominal), rotulo: "dos \(Fmt.n(r.nominalAh, 1)) Ah")
                    }
                    Text("\(Fmt.duracao(r.duracao)) a \(Fmt.w(r.potenciaMedia)) em média · terminou em \(Fmt.v(r.vFinal))")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(linhaMotivo(r))
                        .font(.caption).foregroundStyle(.secondary)
                    Menu {
                        ForEach(conv.perfis) { p in
                            Button(p.nome) { conv.usarComoCapacidade(r, perfil: p.id) }
                        }
                    } label: {
                        Text("Usar como capacidade de…")
                    }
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
