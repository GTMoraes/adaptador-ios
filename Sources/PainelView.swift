import SwiftUI
import Combine
import Charts

struct PainelView: View {
    @EnvironmentObject var conv: Conversor
    @EnvironmentObject var ativ: AtividadeAoVivo
    @StateObject private var grafico = GraficoPainel()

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
                        GraficoPainelView(g: grafico)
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

// MARK: - Gráfico do Painel (v9.3)
// Os pontos são montados fora da tela, no máximo a cada 2 s (antes: a cada pacote, 24 h inteiras, e o app
// travava). Resolução por idade: últimos 15 min a cada segundo, até 1 h a cada 10 s, o resto pelos registros
// de 1 minuto do ESP32. O gráfico só redesenha quando os pontos mudam.

struct PontoG: Identifiable {
    let id: Int
    let t: Date
    let pBat: Double
    let pUsbc: Double
    let soc: Double
}

@MainActor
final class GraficoPainel: ObservableObject {
    @Published private(set) var pts: [PontoG] = []
    private var montadoEm = Date.distantPast
    private var agendado = false
    private var assinaturas: [AnyCancellable] = []

    init() {
        Conversor.shared.$historico
            .sink { [weak self] _ in Task { @MainActor in self?.pede() } }
            .store(in: &assinaturas)
        Historico.shared.$segmentosGrafico
            .sink { [weak self] _ in Task { @MainActor in self?.pede(ja: true) } }
            .store(in: &assinaturas)
    }

    /// No máximo uma montagem a cada 2 s (a que chegar no meio fica para o fim do intervalo).
    func pede(ja: Bool = false) {
        let falta = 2 - Date().timeIntervalSince(montadoEm)
        if ja || falta <= 0 { monta(); return }
        guard !agendado else { return }
        agendado = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(falta))
            self?.agendado = false
            self?.monta()
        }
    }

    private func monta() {
        montadoEm = Date()
        let agora = Date()
        let corte = agora.addingTimeInterval(-24 * 3600)
        let vivos = Conversor.shared.historico.filter { $0.t >= corte }
        var saida: [(t: Date, pb: Double, pc: Double, soc: Double)] = []
        saida.reserveCapacity(2000)

        // 1) onde os pacotes ao vivo faltam: os registros de 1 minuto do ESP32 (zeros quando parado)
        var buracos: [(Date, Date)] = [(corte, vivos.first?.t ?? agora)]
        for i in vivos.indices.dropFirst() where vivos[i].t.timeIntervalSince(vivos[i - 1].t) > 30 {
            buracos.append((vivos[i - 1].t, vivos[i].t))
        }
        let segs = Historico.shared.segmentosGrafico
        let socBase = vivos.first?.soc ?? 0
        var j = segs.firstIndex { $0.fim > corte } ?? segs.count
        for (a, b) in buracos where b.timeIntervalSince(a) > 5 {
            var anterior = a
            var soc = socBase
            while j < segs.count && segs[j].fim <= a.addingTimeInterval(5) { j += 1 }
            var k = j
            while k < segs.count && segs[k].ini < b.addingTimeInterval(-5) {
                let x = segs[k]
                if let s = x.soc { soc = s }
                let ini = max(x.ini, a), fim = min(x.fim, b)
                if ini.timeIntervalSince(anterior) > 90 {
                    saida.append((anterior.addingTimeInterval(1), 0, 0, soc))
                    saida.append((ini.addingTimeInterval(-1), 0, 0, soc))
                }
                saida.append((ini, x.pb, x.pc, soc))
                saida.append((fim, x.pb, x.pc, soc))
                anterior = fim
                k += 1
            }
            if b.timeIntervalSince(anterior) > 90 {
                saida.append((anterior.addingTimeInterval(1), 0, 0, soc))
                saida.append((b.addingTimeInterval(-1), 0, 0, soc))
            }
        }

        // 2) os pacotes ao vivo: os dos últimos 15 min um a um; os mais velhos, média de cada 10 s
        let recente = agora.addingTimeInterval(-15 * 60)
        var chave = Int.min, n = 0.0, t0 = agora, sb = 0.0, sc = 0.0, ss = 0.0
        func fecha() {
            if n > 0 { saida.append((t0, sb / n, sc / n, ss / n)) }
            n = 0; sb = 0; sc = 0; ss = 0
        }
        for a in vivos {
            if a.t >= recente {
                fecha()
                saida.append((a.t, a.pBat, a.pUsbc, a.soc))
                continue
            }
            let c = Int(a.t.timeIntervalSince1970 / 10)
            if c != chave { fecha(); chave = c; t0 = a.t }
            n += 1; sb += a.pBat; sc += a.pUsbc; ss += a.soc
        }
        fecha()

        saida.sort { $0.t < $1.t }
        pts = saida.enumerated().map { PontoG(id: $0.offset, t: $0.element.t, pBat: $0.element.pb,
                                              pUsbc: $0.element.pc, soc: $0.element.soc) }
    }
}

struct GraficoPainelView: View {
    @ObservedObject var g: GraficoPainel
    @State private var janelaMin = 5          // 0 = esta sessão
    @State private var posX = Date().addingTimeInterval(-300)
    @State private var fimVisto = Date()
    @State private var grafico = 0            // 0 potência, 1 carga (%)

    /// "Esta sessão": do fim para trás, o trecho com potência passando (pausas de até 3 min não cortam).
    /// Sem nada passando agora, a última sessão.
    private func trechoDaSessao(_ pts: [PontoG]) -> ClosedRange<Date>? {
        let ativo: (PontoG) -> Bool = { $0.pBat > 0.5 || $0.pUsbc > 0.5 }
        guard let ultimo = pts.last(where: ativo) else { return nil }
        var inicio = ultimo.t, visto = ultimo.t
        for p in pts.reversed() where p.t <= ultimo.t && ativo(p) {
            if visto.timeIntervalSince(p.t) > 180 { break }
            inicio = p.t
            visto = p.t
        }
        let agora = Date()
        let fim = agora.timeIntervalSince(ultimo.t) < 180 ? agora : ultimo.t.addingTimeInterval(60)
        return inicio.addingTimeInterval(-30)...max(fim, inicio.addingTimeInterval(60))
    }

    var body: some View {
        let pts = g.pts
        let agora = Date()
        let janela = Double(janelaMin) * 60
        let primeiro = min(pts.first?.t ?? agora, agora.addingTimeInterval(-janela))
        let fimDados = max(pts.last?.t ?? agora, primeiro.addingTimeInterval(janela))
        let sessao = janelaMin == 0 ? trechoDaSessao(pts) : nil
        let dominio = sessao ?? (primeiro...fimDados)
        let mostrar = sessao.map { s in pts.filter { s.contains($0.t) } } ?? pts
        return Cartao(titulo: "Histórico", icone: "chart.xyaxis.line") {
            Picker("Gráfico", selection: $grafico) {
                Text("Potência").tag(0)
                Text("Carga").tag(1)
            }
            .pickerStyle(.segmented)
            if janelaMin == 0 && sessao == nil {
                Text("Nenhuma carga ou descarga nas últimas 24 h.").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else if mostrar.count < 2 {
                Text("Juntando dados…").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else if grafico == 0 {
                Chart(mostrar) { a in
                    LineMark(x: .value("Hora", a.t), y: .value("W", a.pBat))
                        .foregroundStyle(by: .value("Série", "Bateria"))
                    LineMark(x: .value("Hora", a.t), y: .value("W", a.pUsbc))
                        .foregroundStyle(by: .value("Série", "USB-C"))
                }
                .chartForegroundStyleScale(["Bateria": Color.orange, "USB-C": Color.cyan])
                .chartYAxisLabel("W")
                .chartXScale(domain: dominio)
                .modifier(Rolagem(ativa: janelaMin > 0, janela: janela, posicao: $posX))
                .frame(height: 180)
            } else {
                Chart(mostrar) { a in
                    LineMark(x: .value("Hora", a.t), y: .value("%", a.soc))
                        .foregroundStyle(Color.green)
                }
                .chartYScale(domain: 0...100)
                .chartYAxisLabel("%")
                .chartXScale(domain: dominio)
                .modifier(Rolagem(ativa: janelaMin > 0, janela: janela, posicao: $posX))
                .frame(height: 180)
            }
            Picker("Janela", selection: $janelaMin) {
                Text("5 min").tag(5)
                Text("15 min").tag(15)
                Text("60 min").tag(60)
                Text("Sessão").tag(0)
            }
            .pickerStyle(.segmented)
            .onChange(of: janelaMin) { _, j in
                let fim = g.pts.last?.t ?? Date()
                posX = fim.addingTimeInterval(-Double(j) * 60)
                fimVisto = fim
            }
            .onChange(of: g.pts.last?.t) { _, novo in
                // acompanhando o fim (a borda direita perto do último ponto): segue junto
                guard janelaMin > 0, let novo else { return }
                if posX.addingTimeInterval(janela) >= fimVisto.addingTimeInterval(-15) {
                    posX = novo.addingTimeInterval(-janela)
                }
                fimVisto = novo
            }
            if janelaMin > 0 {
                Text("Arraste o gráfico para o lado para ver as últimas 24 h.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

/// Gráfico que rola para o lado (janela de `janela` segundos), ou fixo (a sessão inteira).
struct Rolagem: ViewModifier {
    let ativa: Bool
    let janela: Double
    @Binding var posicao: Date

    func body(content: Content) -> some View {
        if ativa {
            content
                .chartScrollableAxes(.horizontal)
                .chartXVisibleDomain(length: janela)
                .chartScrollPosition(x: $posicao)
        } else {
            content
        }
    }
}
