import SwiftUI
import Charts

struct PainelView: View {
    @EnvironmentObject var conv: Conversor
    @EnvironmentObject var ativ: AtividadeAoVivo
    @State private var janelaMin = 5
    @State private var grafico = 0      // 0 potência, 1 carga (%)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    FaixaConexao()
                    if let t = conv.tel {
                        if let e = conv.erro { aviso(e) }
                        anel(t)
                        selos(t)
                        HStack(spacing: 12) {
                            cartaoBateria(t)
                            cartaoUsbc(t)
                        }
                        cartaoEficiencia(t)
                        cartaoGrafico
                        cartaoEnergia(t)
                        detalhes(t)
                    } else {
                        esperando
                    }
                    rodape
                }
                .padding()
            }
            .navigationTitle("Adaptador")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    // Liga e desliga a Live Activity (o iOS só deixa começar com o app aberto).
                    Button {
                        if ativ.rodando { ativ.encerrarManual() } else { ativ.iniciarManual() }
                    } label: {
                        Image(systemName: ativ.rodando ? "livephoto" : "livephoto.slash")
                            .foregroundStyle(ativ.rodando ? Color.green : Color.secondary)
                    }
                    .disabled(conv.tel == nil)
                    .accessibilityLabel(ativ.rodando ? "Encerrar a Live Activity" : "Começar a Live Activity")
                }
            }
        }
    }

    // MARK: Anel da bateria

    private func anel(_ t: Telemetria) -> some View {
        let frac = max(0, min(1, t.soc / 100))
        let cor: Color = t.soc < 15 ? .red : (t.soc < 35 ? .orange : .green)
        return VStack(spacing: 10) {
            ZStack {
                Circle().stroke(Color.gray.opacity(0.2), lineWidth: 18)
                Circle()
                    .trim(from: 0, to: frac)
                    .stroke(cor, style: StrokeStyle(lineWidth: 18, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut(duration: 0.6), value: frac)
                VStack(spacing: 4) {
                    Text(t.socValida ? Fmt.pct(t.soc) : "--")
                        .font(.system(size: 54, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Label(t.rotuloEstado, systemImage: t.iconeEstado)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(t.corEstado)
                }
            }
            .frame(width: 220, height: 220)
            .padding(.top, 6)
            if let e = conv.estimativa() {
                Text(textoEstimativa(e, t))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            SeletorBateria()
        }
    }

    private func textoEstimativa(_ e: (restanteWh: Double, tempo: TimeInterval?), _ t: Telemetria) -> String {
        var s = "≈ \(Fmt.wh(e.restanteWh)) na bateria"
        if let tempo = e.tempo {
            s += t.carregando ? " · cheia em ~\(Fmt.duracao(tempo))" : " · dura ~\(Fmt.duracao(tempo))"
        }
        let p = conv.perfilEmUso
        let base = "bateria \(p?.nome ?? "?")" + (p?.medidaWh != nil ? ", medida" : ", nominal")
        var origem = "% pela tensão"
        if t.socPelaEnergia {
            switch t.socRef {
            case 2: origem = "% pela energia, desde a carga completa"
            case 3: origem = "% pela energia, desde a bateria vazia"
            default: origem = "% pela energia (começou pela tensão)"
            }
        }
        return s + "\n(\(base): \(Fmt.wh(conv.capacidadeWh)) · \(origem))"
    }

    private func selos(_ t: Telemetria) -> some View {
        HStack(spacing: 8) {
            if t.ventoinha { Selo(texto: "Ventoinha", icone: "fanblades.fill", cor: .cyan) }
            // tocar alterna a tela do conversor (como o botão dele)
            Button { conv.enviar(.alternarTela) } label: {
                Selo(texto: t.telaLigada ? "Tela acesa" : "Tela apagada",
                     icone: t.telaLigada ? "display" : "display.trianglebadge.exclamationmark",
                     cor: t.telaLigada ? .yellow : .gray)
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.selection, trigger: t.telaLigada)
            .accessibilityHint("Toque para \(t.telaLigada ? "apagar" : "acender") a tela do conversor")
            if t.cargaCompleta { Selo(texto: "Carga completa", icone: "checkmark.circle.fill", cor: .green) }
            if !t.dadosFrescos { Selo(texto: "Dados antigos", icone: "clock.badge.exclamationmark", cor: .orange) }
        }
    }

    // MARK: Cartões

    private func cartaoBateria(_ t: Telemetria) -> some View {
        Cartao(titulo: "Bateria", icone: "battery.75percent") {
            Grandeza(valor: Fmt.v(t.vbat), rotulo: "tensão")
            Grandeza(valor: Fmt.a(t.ibat), rotulo: t.carregando ? "entrando" : (t.descarregando ? "saindo" : "corrente"))
            Grandeza(valor: Fmt.w(t.pBat), rotulo: "potência")
        }
    }

    private func cartaoUsbc(_ t: Telemetria) -> some View {
        Cartao(titulo: "USB-C", icone: "cable.connector") {
            Grandeza(valor: Fmt.v(t.vsys), rotulo: "tensão")
            Grandeza(valor: Fmt.a(t.isys), rotulo: t.carregando ? "entrando" : (t.descarregando ? "saindo" : "corrente"))
            Grandeza(valor: Fmt.w(t.pUsbc), rotulo: "potência")
        }
    }

    private func cartaoEficiencia(_ t: Telemetria) -> some View {
        Cartao(titulo: "Eficiência", icone: "gauge.with.dots.needle.67percent") {
            if let ef = t.eficiencia {
                HStack(alignment: .firstTextBaseline) {
                    Text(Fmt.pct(ef * 100))
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Spacer()
                    let perda = t.descarregando ? t.pBat - t.pUsbc : t.pUsbc - t.pBat
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("perda ≈ \(Fmt.w(max(0, perda)))").monospacedDigit()
                        Text(t.descarregando ? "bateria → USB-C" : "USB-C → bateria")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
            } else {
                Text("Aparece quando houver potência passando.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    /// Pontos da janela: os pacotes ao vivo (desde que o app abriu) e, antes deles, os registros de 1 minuto
    /// do histórico do ESP32 (média de cada minuto). Sem registro (parado ou dormindo), a potência é zero.
    private func pontos(desde corte: Date) -> [Amostra] {
        let vivos = conv.historico.filter { $0.t >= corte }
        let limite = (vivos.first?.t ?? Date()).addingTimeInterval(-5)
        let h = Historico.shared
        var antes: [Amostra] = []
        var fimAnterior: Date?
        for r in h.registros.suffix(400) {
            guard let fim = h.data(seg: r.seg, s: r.t), fim >= corte, fim <= limite,
                  let ini = h.data(seg: r.seg, s: r.inicioT) else { continue }
            let dur = max(1, Double(r.dur))
            let pb = Double(max(r.eBatSai, r.eBatEntra)) * 3.6 / dur
            let pc = Double(max(r.eCSai, r.eCEntra)) * 3.6 / dur
            let soc = r.soc == 255 ? (antes.last?.soc ?? vivos.first?.soc ?? 0) : Double(r.soc)
            let v = Double(r.vbat10mV) / 100
            if let f = fimAnterior, ini.timeIntervalSince(f) > 90 {       // buraco: parado
                antes.append(Amostra(t: f.addingTimeInterval(1), pBat: 0, pUsbc: 0, soc: soc, vbat: v))
                antes.append(Amostra(t: ini.addingTimeInterval(-1), pBat: 0, pUsbc: 0, soc: soc, vbat: v))
            }
            antes.append(Amostra(t: max(ini, corte), pBat: pb, pUsbc: pc, soc: soc, vbat: v))
            antes.append(Amostra(t: fim, pBat: pb, pUsbc: pc, soc: soc, vbat: v))
            fimAnterior = fim
        }
        return antes.sorted { $0.t < $1.t } + vivos
    }

    private var cartaoGrafico: some View {
        let agora = Date()
        let corte = agora.addingTimeInterval(-Double(janelaMin) * 60)
        let pts = pontos(desde: corte)
        return Cartao(titulo: "Histórico", icone: "chart.xyaxis.line") {
            Picker("Gráfico", selection: $grafico) {
                Text("Potência").tag(0)
                Text("Carga").tag(1)
            }
            .pickerStyle(.segmented)
            if pts.count < 2 {
                Text("Juntando dados…").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else if grafico == 0 {
                Chart {
                    ForEach(pts) { a in
                        LineMark(x: .value("Hora", a.t), y: .value("W", a.pBat))
                            .foregroundStyle(by: .value("Série", "Bateria"))
                        LineMark(x: .value("Hora", a.t), y: .value("W", a.pUsbc))
                            .foregroundStyle(by: .value("Série", "USB-C"))
                    }
                }
                .chartForegroundStyleScale(["Bateria": Color.orange, "USB-C": Color.cyan])
                .chartXScale(domain: corte...agora)
                .chartYAxisLabel("W")
                .frame(height: 180)
            } else {
                Chart {
                    ForEach(pts) { a in
                        LineMark(x: .value("Hora", a.t), y: .value("%", a.soc))
                            .foregroundStyle(Color.green)
                    }
                }
                .chartYScale(domain: 0...100)
                .chartXScale(domain: corte...agora)
                .chartYAxisLabel("%")
                .frame(height: 180)
            }
            Picker("Janela", selection: $janelaMin) {
                Text("5 min").tag(5)
                Text("15 min").tag(15)
                Text("60 min").tag(60)
            }
            .pickerStyle(.segmented)
        }
    }

    private func cartaoEnergia(_ t: Telemetria) -> some View {
        Cartao(titulo: "Energia desde que a bateria foi encaixada", icone: "bolt.batteryblock") {
            Linha(rotulo: "Saiu da bateria", valor: "\(Fmt.wh(t.eSaiuBat)) · \(Fmt.mah(t.mahSaiu))")
            Linha(rotulo: "Entrou na bateria", valor: "\(Fmt.wh(t.eEntrouBat)) · \(Fmt.mah(t.mahEntrou))")
            Linha(rotulo: "Saiu pela USB-C", valor: Fmt.wh(t.eSaiuC))
            Linha(rotulo: "Entrou pela USB-C", valor: Fmt.wh(t.eEntrouC))
            Linha(rotulo: "Tempo ligado", valor: Fmt.duracao(TimeInterval(t.uptimeU2)))
        }
    }

    private func detalhes(_ t: Telemetria) -> some View {
        DisclosureGroup("Detalhes técnicos") {
            VStack(spacing: 6) {
                Linha(rotulo: "Tensão pelo ADC do U2", valor: Fmt.v(t.vadc))
                Linha(rotulo: "% do firmware original", valor: "\(t.pctOriginal)%")
                Linha(rotulo: "Estados IP2366 (31 32 33 34)",
                      valor: String(format: "%02X %02X %02X %02X", t.s31, t.s32, t.s33, t.s34))
                Linha(rotulo: "Quadro do U2", valor: "#\(t.seq) · há \(t.idadeMs) ms")
                Linha(rotulo: "Pacotes recebidos", valor: "\(conv.pacotes)")
            }
            .padding(.top, 6)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(.secondarySystemBackground)))
    }

    // MARK: Outros

    private func aviso(_ texto: String) -> some View {
        Label(texto, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var esperando: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Esperando o conversor")
                .font(.headline)
            Text("O ESP32 precisa estar ligado e perto. O app conecta sozinho quando ele aparecer.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 300)
    }

    private var rodape: some View {
        Text("build \(BuildInfo.run) · \(BuildInfo.commit) · \(BuildInfo.date)")
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .padding(.top, 8)
    }
}
