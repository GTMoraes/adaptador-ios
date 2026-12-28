import SwiftUI
import Combine
import Charts

struct PainelView: View {
    @EnvironmentObject var conv: Conversor
    @EnvironmentObject var ativ: AtividadeAoVivo
    @StateObject private var grafico = GraficoPainel()
    /// v9.7: o que foi pedido à USB-C, até o pacote confirmar (ou 20 s)
    @State private var usbcPedida: (ligada: Bool, ate: Date)?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    FaixaConexao()
                    CartaoAppNovo()
                    if let t = conv.tel {
                        if let e = conv.erro { aviso(e) }
                        anel(t)
                        selos(t)
                        HStack(spacing: 12) {
                            cartaoBateria(t)
                            cartaoUsbc(t)
                        }
                        if t.usbcControle { saidaUsbc(t) }
                        if t.usbaV != nil { cartaoUsbA(t) }
                        cartaoEficiencia(t)
                        GraficoPainelView(g: grafico, temUsbA: t.usbaV != nil)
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
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    if let x = t.rotuloEstado2 {         // v9.5: a USB-A numa linha só dela
                        Text(x)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(t.corEstado.opacity(0.8))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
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
            s += t.carregando ? " · cheia em ~\(Fmt.prazo(tempo))" : " · dura ~\(Fmt.prazo(tempo))"
        }
        let p = conv.perfilEmUso
        let base = "bateria \(p?.nome ?? "?")" + (p?.medidaWh != nil ? ", medida" : ", nominal")
        var origem = "% pela tensão"
        if t.socPelaEnergia {
            switch t.socRef {
            case 2: origem = "% pela energia, desde a carga completa"
            case 3: origem = "% pela energia, desde a bateria vazia"
            case 4: origem = "% pela energia, acertada pela tensão"
            default: origem = "% pela energia (começou pela tensão)"
            }
        }
        var r = s + "\n(\(base): \(Fmt.wh(conv.capacidadeWh)) · \(origem))"
        // ESP32 v9.6: a % pela energia discordou da tensão (parado há 1 h, 8 pontos; v10.5: em uso, 15 pontos)
        if let de = t.correcaoDe, t.correcaoHaMin < 24 * 60 {
            let quando = Date().addingTimeInterval(-Double(t.correcaoHaMin) * 60)
            r += "\nCorrigida pela tensão às \(quando.formatted(date: .omitted, time: .shortened)): \(de)% → \(t.correcaoPara)%"
                + (t.proprioW == nil ? " (o adaptador gasta um pouco parado e nenhum contador vê)" : "")
        }
        return r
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
        // v9.4: com a USB-A, a corrente da bateria é estimada (≈): ninguém a mede nessa saída
        // carregando com a USB-A ligada, o líquido (o que entra menos o que ela tira)
        let est = t.bateriaEstimada ? "≈ " : ""
        let sentido = t.pBatLiq > 0.05 ? "entrando" : (t.pBatLiq < -0.05 ? "saindo" : "corrente")
        return Cartao(titulo: "Bateria", icone: "battery.75percent") {
            Grandeza(valor: Fmt.v(t.vbat), rotulo: "tensão")
            Grandeza(valor: est + Fmt.a(t.ibatTotal), rotulo: sentido)
            Grandeza(valor: est + Fmt.w(t.pBat), rotulo: t.bateriaEstimada ? "potência líquida" : "potência")
        }
    }

    /// v9.7: liga e desliga a saída USB-C. Quem aperta o botão do conversor é o U2 v3.4.
    private func saidaUsbc(_ t: Telemetria) -> some View {
        let pedida = usbcPedida.flatMap { $0.ate > Date() && $0.ligada == t.usbcDesligada ? $0.ligada : nil }
        let ligada = pedida ?? !t.usbcDesligada
        let esperando = pedida != nil || t.usbcOcupado      // v10.1: só o spinner; o botão trava só até o ESP32 responder
        let texto: String
        if t.usbcFalhou && pedida == nil {
            texto = "O toque no botão não fez efeito. Tente de novo ou use o botão do conversor."
        } else if !ligada && pedida == nil && t.usbcDesligouSozinha {        // v10.5
            texto = "Desligou sozinha: o aparelho terminou. Um toque no botão do conversor liga de novo; "
                + "por aqui, só enquanto o adaptador está acordado."
        } else if !ligada {
            texto = "Um toque no botão do conversor liga de novo. Desligada, o ESP32 não dorme."
        } else if let m = t.usbcAutoEmMin, pedida == nil {
            texto = m <= 1 ? "Quase nada passando: desliga sozinha em 1 min."
                : "Quase nada passando: desliga sozinha em \(m) min, se continuar assim."
        } else {
            texto = t.usbcReinicia
                ? "↻ desliga e liga de novo. Dois toques no botão do conversor também desligam."
                : "Dois toques no botão do conversor também desligam."
        }
        return HStack(spacing: 12) {
            Image(systemName: ligada ? "powerplug.fill" : "powerplug")
                .font(.title3)
                .foregroundStyle(ligada ? Color.green : Color.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(ligada ? "Saída USB-C ligada" : "Saída USB-C desligada")
                    .font(.subheadline.weight(.semibold))
                Text(texto)
                    .font(.caption)
                    .foregroundStyle(t.usbcFalhou && pedida == nil ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            if esperando { ProgressView() }
            if t.usbcReinicia && ligada && pedida == nil {           // v10.2
                Button {
                    conv.reiniciarUsbc()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.body.weight(.semibold))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .disabled(t.usbcOcupado)
                .accessibilityLabel("Desligar e ligar de novo")
            }
            Toggle("Saída USB-C", isOn: Binding(
                get: { ligada },
                set: { nova in
                    usbcPedida = (nova, Date().addingTimeInterval(20))
                    conv.definirUsbc(nova)
                }))
                .labelsHidden()
                .disabled(pedida != nil)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(.secondarySystemBackground)))
        .sensoryFeedback(.selection, trigger: t.usbcDesligada)
    }

    /// v9.4: a USB-A, medida pelo U2 (a mesma conta da tela do conversor).
    private func cartaoUsbA(_ t: Telemetria) -> some View {
        Cartao(titulo: "USB-A", icone: "cable.connector.horizontal") {
            HStack(spacing: 8) {
                Grandeza(valor: Fmt.v(t.usbaV ?? 0), rotulo: "tensão")
                Grandeza(valor: Fmt.a(t.usbaEmUso ? t.usbaA : 0), rotulo: t.usbaEmUso ? "saindo" : "nada ligado")
                Grandeza(valor: Fmt.w(t.pUsbA), rotulo: "potência")
                Grandeza(valor: Fmt.wh(t.eSaiuA), rotulo: "saiu por ela")
            }
        }
    }

    private func cartaoUsbc(_ t: Telemetria) -> some View {
        Cartao(titulo: "USB-C", icone: "cable.connector") {
            Grandeza(valor: Fmt.v(t.vsys), rotulo: "tensão")
            Grandeza(valor: Fmt.a(t.isys), rotulo: t.carregando ? "entrando" : (t.flags & 0x40 != 0 ? "saindo" : "corrente"))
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
                    // só o caminho do IP2366 (a USB-A tem a bateria estimada)
                    let perda = t.carregando ? t.pUsbc - t.pBatIP : t.pBatIP - t.pUsbc
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("perda ≈ \(Fmt.w(max(0, perda)))").monospacedDigit()
                        Text(t.carregando ? "USB-C → bateria" : "bateria → USB-C")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
            } else if t.soUsbA {
                Text("Na USB-A a bateria não é medida: o app conta \(Fmt.pct(Telemetria.eficUsbA * 100)) (estimada).")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Text("Aparece quando houver potência passando.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func cartaoEnergia(_ t: Telemetria) -> some View {
        Cartao(titulo: "Energia desde que a bateria foi encaixada", icone: "bolt.batteryblock") {
            Linha(rotulo: "Saiu da bateria", valor: (t.eSaiuBatA > 0.005 ? "≈ " : "") + Fmt.wh(t.eSaiuBat)
                  + " · \(Fmt.mah(t.mahSaiu))")
            Linha(rotulo: "Entrou na bateria", valor: "\(Fmt.wh(t.eEntrouBat)) · \(Fmt.mah(t.mahEntrou))")
            Linha(rotulo: "Saiu pela USB-C", valor: Fmt.wh(t.eSaiuC))
            if t.usbaV != nil { Linha(rotulo: "Saiu pela USB-A", valor: Fmt.wh(t.eSaiuA)) }
            Linha(rotulo: "Entrou pela USB-C", valor: Fmt.wh(t.eEntrouC))
            if let w = t.proprioW {                                          // v10.5
                Linha(rotulo: "Gasto próprio", valor: "≈ \(Fmt.wh(t.proprioWh)) · agora \(Fmt.w(w))")
            }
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
// Os pontos (últimas 24 h) são montados fora da tela, no máximo a cada 2 s: os pacotes ao vivo um a um e, onde
// faltam, os registros de 1 minuto do ESP32. O gráfico desenha SÓ a janela visível (no máximo ~600 pontos) e
// anda com o dedo. A rolagem do próprio Swift Charts (chartScrollableAxes) desenhava as 24 h inteiras na escala
// do zoom: com 5 min na tela, uma faixa de ~290 telas de largura, e o app travava ao conectar.

/// v9.5: um ponto do gráfico das portas: a USB-C (W, com sinal: + entrando, − saindo), a USB-A (W, só sai)
/// e a carga da bateria (%).
struct PontoPortas<X: Plottable>: Identifiable {
    let id: Int
    let x: X
    let c: Double
    let a: Double
    let soc: Double?
}

/// v9.5: gráfico das portas, o mesmo no Painel e na sessão do Histórico.
/// Verde: USB-C, acima do zero entrando e abaixo saindo. Laranja: USB-A, que só sai (abaixo do zero); some
/// quando não foi usada. Azul: a carga da bateria em %, na escala da esquerda (0 % embaixo, 100 % em cima).
struct GraficoPortas<X: Plottable & Comparable>: View {
    let pontos: [PontoPortas<X>]
    let dominioX: ClosedRange<X>
    let rotuloX: String
    var rotuloEixoX: String? = nil
    var vista: VistaPortas = .juntas

    static func temC(_ p: [PontoPortas<X>]) -> Bool { p.contains { abs($0.c) > 0.05 } }
    static func temA(_ p: [PontoPortas<X>]) -> Bool { p.contains { $0.a > 0.05 } }

    /// O que vai embaixo do gráfico.
    static func legenda(_ p: [PontoPortas<X>], vista: VistaPortas) -> String {
        var partes: [String] = []
        if vista != .usbA && temC(p) { partes.append("Verde: USB-C (acima do zero entrando, abaixo saindo).") }
        if vista != .usbC && temA(p) { partes.append("Laranja: USB-A (saindo).") }
        partes.append("Azul: carga da bateria, na escala da esquerda.")
        return partes.joined(separator: " ")
    }

    private var mostraC: Bool { vista != .usbA && Self.temC(pontos) }
    private var mostraA: Bool { vista != .usbC && Self.temA(pontos) }
    private var semAtividade: String? {
        switch vista {
        case .usbC: return Self.temC(pontos) ? nil : "Sem atividade na USB-C"
        case .usbA: return Self.temA(pontos) ? nil : "Sem atividade na USB-A"
        case .juntas: return Self.temC(pontos) || Self.temA(pontos) ? nil : "Sem atividade nas portas"
        }
    }

    /// Faixa da potência (W): do menor ao maior valor mostrado, com o zero sempre dentro e uma folga.
    private var faixaW: ClosedRange<Double> {
        var lo = 0.0, hi = 0.0
        let c = mostraC, a = mostraA
        for p in pontos {
            if c { lo = min(lo, p.c); hi = max(hi, p.c) }
            if a { lo = min(lo, -p.a) }
        }
        if hi - lo < 0.5 { return -1...1 }
        let folga = (hi - lo) * 0.08
        return (lo - folga)...(hi + folga)
    }

    /// A carga (0 a 100 %) na altura toda do gráfico, na escala da potência.
    private static func y(daCarga s: Double, _ f: ClosedRange<Double>) -> Double {
        f.lowerBound + min(100, max(0, s)) / 100 * (f.upperBound - f.lowerBound)
    }

    private var escala: (dominio: [String], cores: [Color]) {
        var d: [String] = [], c: [Color] = []
        if mostraC { d.append("USB-C"); c.append(VistaPortas.corC) }
        if mostraA { d.append("USB-A"); c.append(VistaPortas.corA) }
        if pontos.contains(where: { $0.soc != nil }) { d.append("Carga (%)"); c.append(VistaPortas.corCarga) }
        return (d, c)
    }

    var body: some View {
        if let r = rotuloEixoX { grafico.chartXAxisLabel(r) } else { grafico }
    }

    private var grafico: some View {
        let e = escala
        let fw = faixaW
        let mc = mostraC, ma = mostraA
        let vazio = semAtividade
        return Chart {
            RuleMark(y: .value("W", 0))
                .foregroundStyle(Color.secondary.opacity(0.8))
                .lineStyle(StrokeStyle(lineWidth: 1))
            ForEach(pontos) { p in
                if mc {
                    LineMark(x: .value(rotuloX, p.x), y: .value("W", p.c), series: .value("Série", "USB-C"))
                        .foregroundStyle(by: .value("Série", "USB-C"))
                        .interpolationMethod(.monotone)
                }
                if ma {
                    LineMark(x: .value(rotuloX, p.x), y: .value("W", -p.a), series: .value("Série", "USB-A"))
                        .foregroundStyle(by: .value("Série", "USB-A"))
                        .interpolationMethod(.monotone)
                }
                if let s = p.soc {
                    LineMark(x: .value(rotuloX, p.x), y: .value("W", Self.y(daCarga: s, fw)),
                             series: .value("Série", "Carga (%)"))
                        .foregroundStyle(by: .value("Série", "Carga (%)"))
                        .lineStyle(StrokeStyle(lineWidth: 2))
                }
            }
        }
        .chartForegroundStyleScale(domain: e.dominio, range: e.cores)
        .chartXScale(domain: dominioX)
        .chartYScale(domain: fw)
        .chartYAxis {
            // direita: a potência (W), com sinal; esquerda: a carga (%), em azul
            AxisMarks(position: .trailing) { v in
                AxisGridLine()
                AxisValueLabel {
                    if let w = v.as(Double.self) { Text(String(format: "%.0f", w)) }
                }
            }
            AxisMarks(position: .leading, values: [0.0, 50, 100].map { Self.y(daCarga: $0, fw) }) { v in
                AxisValueLabel {
                    if let w = v.as(Double.self) {
                        Text("\(Int(((w - fw.lowerBound) / (fw.upperBound - fw.lowerBound) * 100).rounded()))%")
                            .foregroundStyle(VistaPortas.corCarga)
                    }
                }
            }
        }
        .chartYAxisLabel("W", position: .trailing)
        .chartPlotStyle { area in area.clipped() }      // a linha não passa da borda
        .overlay {
            if let vazio {
                Text(vazio)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.thinMaterial, in: Capsule())
            }
        }
    }
}

struct PontoG: Identifiable {
    let id: Int
    let t: Date
    let pBat: Double
    let pUsbc: Double
    var pUsbA: Double = 0       // v9.5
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
        var saida: [(t: Date, pb: Double, pc: Double, pa: Double, soc: Double)] = []
        saida.reserveCapacity(2000)

        // 1) onde os pacotes ao vivo faltam: os registros do ESP32 (zeros quando parado)
        var buracos: [(Date, Date)] = [(corte, vivos.first?.t ?? agora)]
        for i in vivos.indices.dropFirst() where vivos[i].t.timeIntervalSince(vivos[i - 1].t) > 30 {
            buracos.append((vivos[i - 1].t, vivos[i].t))
        }
        let segs = Historico.shared.segmentosGrafico
        let socBase = vivos.first?.soc ?? 0
        // o primeiro registro que acaba depois do corte (busca binária: são milhares com 1 a cada 10 s)
        var j = 0, hi = segs.count
        while j < hi { let m = (j + hi) / 2; if segs[m].fim > corte { hi = m } else { j = m + 1 } }
        for (a, b) in buracos where b.timeIntervalSince(a) > 5 {
            var anterior = a
            var soc = socBase
            while j < segs.count && segs[j].fim <= a.addingTimeInterval(5) { j += 1 }
            var k = j
            while k < segs.count && segs[k].ini < b.addingTimeInterval(-5) {
                let x = segs[k]
                if let s = x.soc { soc = s }
                let ini = max(x.ini, a), fim = min(x.fim, b)
                // o ESP32 não grava parado: registros seguidos se encostam; um vão é pausa (desce a zero)
                if ini.timeIntervalSince(anterior) > 5 {
                    saida.append((anterior.addingTimeInterval(1), 0, 0, 0, soc))
                    saida.append((ini.addingTimeInterval(-1), 0, 0, 0, soc))
                }
                // um ponto no meio do registro (a média dele): a linha passa suave de um registro ao outro,
                // em vez de degraus
                saida.append((ini.addingTimeInterval(fim.timeIntervalSince(ini) / 2), x.pb, x.pc, x.pa, soc))
                anterior = fim
                k += 1
            }
            // até o agora sem pacote ao vivo: o registro em andamento ainda não chegou (até 60 s)
            if b.timeIntervalSince(anterior) > (b == agora ? 65 : 5) {
                saida.append((anterior.addingTimeInterval(1), 0, 0, 0, soc))
                saida.append((b.addingTimeInterval(-1), 0, 0, 0, soc))
            }
        }

        // 2) os pacotes ao vivo, um a um (o app guarda a última hora)
        for a in vivos { saida.append((a.t, a.pBat, a.pUsbc, a.pUsbA, a.soc)) }

        saida.sort { $0.t < $1.t }
        pts = saida.enumerated().map { PontoG(id: $0.offset, t: $0.element.t, pBat: $0.element.pb,
                                              pUsbc: $0.element.pc, pUsbA: $0.element.pa, soc: $0.element.soc) }
    }
}

struct GraficoPainelView: View {
    @ObservedObject var g: GraficoPainel
    /// ESP32 v9.4+: mostra o seletor das portas (Juntas, USB-C, USB-A).
    var temUsbA = false
    @State private var vista = VistaPortas.juntas
    @State private var janelaMin = 5           // 0 = esta sessão
    @State private var fimFixo: Date?          // fim da janela escolhido com o dedo; nil = acompanha o agora
    @State private var fimNoArraste: Date?
    @State private var largura: CGFloat = 330  // largura do gráfico: o dedo e a linha andam juntos
    @State private var inercia: Task<Void, Never>?

    /// "Esta sessão": do fim para trás, o trecho com potência passando (pausas de até 3 min não cortam).
    /// Sem nada passando agora, a última sessão.
    private func trechoDaSessao(_ pts: [PontoG]) -> ClosedRange<Date>? {
        let ativo: (PontoG) -> Bool = { abs($0.pBat) > 0.5 || abs($0.pUsbc) > 0.5 || $0.pUsbA > 0.5 }
        guard let ultimo = pts.last(where: ativo) else { return nil }
        var inicio = ultimo.t, visto = ultimo.t
        for p in pts.reversed() where p.t <= ultimo.t && ativo(p) {
            if visto.timeIntervalSince(p.t) > 180 { break }
            inicio = p.t
            visto = p.t
        }
        let fim = (pts.last?.t ?? ultimo.t).timeIntervalSince(ultimo.t) < 180 ? (pts.last?.t ?? ultimo.t)
                                                                             : ultimo.t.addingTimeInterval(60)
        return inicio.addingTimeInterval(-30)...max(fim, inicio.addingTimeInterval(60))
    }

    /// Os pontos da faixa (mais um de cada lado, para a linha chegar à borda), no máximo ~600 (média por fatia).
    static func reduz(_ pts: [PontoG], em f: ClosedRange<Date>) -> [PontoG] {
        guard !pts.isEmpty else { return [] }
        var lo = 0, hi = pts.count
        while lo < hi { let m = (lo + hi) / 2; if pts[m].t < f.lowerBound { lo = m + 1 } else { hi = m } }
        let ini = max(0, lo - 1)
        var fim = lo
        while fim < pts.count && pts[fim].t <= f.upperBound { fim += 1 }
        let dentro = Array(pts[ini..<min(pts.count, fim + 1)])
        let maximo = 400
        guard dentro.count > maximo else { return dentro }
        let fatia = f.upperBound.timeIntervalSince(f.lowerBound) / Double(maximo)
        var saida: [PontoG] = []
        var chave = Int.min, n = 0.0, t0 = dentro[0].t, b = 0.0, c = 0.0, a = 0.0, s = 0.0
        func fecha() {
            if n > 0 { saida.append(PontoG(id: saida.count, t: t0, pBat: b / n, pUsbc: c / n, pUsbA: a / n, soc: s / n)) }
            n = 0; b = 0; c = 0; a = 0; s = 0
        }
        for p in dentro {
            let k = Int(floor(p.t.timeIntervalSince(f.lowerBound) / fatia))
            if k != chave { fecha(); chave = k; t0 = p.t }
            n += 1; b += p.pBat; c += p.pUsbc; a += p.pUsbA; s += p.soc
        }
        fecha()
        return saida
    }

    var body: some View {
        let pts = g.pts
        let ultimo = pts.last?.t ?? Date()
        let janela = Double(janelaMin) * 60
        let menorFim = min(ultimo, (pts.first?.t ?? ultimo).addingTimeInterval(janela))
        let faixa: ClosedRange<Date>?
        if janelaMin == 0 {
            faixa = trechoDaSessao(pts)
        } else {
            let fim = min(max(fimFixo ?? ultimo, menorFim), ultimo)
            faixa = fim.addingTimeInterval(-janela)...fim
        }
        let mostrar = faixa.map { Self.reduz(pts, em: $0) } ?? []
        return Cartao(titulo: "Histórico", icone: "chart.xyaxis.line") {
            // v9.5: a USB-C (verde), a USB-A (laranja) e a carga em % (azul) no mesmo gráfico; o seletor
            // mostra as duas portas ou uma só
            let v = temUsbA ? vista : .juntas
            let ps: [PontoPortas<Date>] = mostrar.map {
                PontoPortas(id: $0.id, x: $0.t, c: $0.pUsbc, a: $0.pUsbA, soc: $0.soc)
            }
            if temUsbA {
                Picker("Portas", selection: $vista) {
                    ForEach(VistaPortas.allCases) { Text($0.nome).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            if let f = faixa, mostrar.count >= 2 {
                Group {
                    GraficoPortas(pontos: ps, dominioX: f, rotuloX: "Hora", vista: v)
                }
                .frame(height: 200)
                .background(GeometryReader { geo in
                    Color.clear
                        .onAppear { largura = max(100, geo.size.width) }
                        .onChange(of: geo.size.width) { _, w in largura = max(100, w) }
                })
                .contentShape(Rectangle())
                .simultaneousGesture(arraste(janela: janela, ultimo: ultimo, menorFim: menorFim))
            } else {
                Text(janelaMin == 0 ? "Nenhuma carga ou descarga nas últimas 24 h." : "Juntando dados…")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 160)
            }
            Picker("Janela", selection: $janelaMin) {
                Text("5 min").tag(5)
                Text("15 min").tag(15)
                Text("60 min").tag(60)
                Text("Sessão").tag(0)
            }
            .pickerStyle(.segmented)
            .onChange(of: janelaMin) { _, _ in inercia?.cancel(); fimFixo = nil }
            Text(GraficoPortas.legenda(ps, vista: v))
                .font(.caption2).foregroundStyle(.secondary)
            if janelaMin > 0 {
                HStack {
                    if let f = faixa, fimFixo != nil {
                        Text(f.lowerBound.formatted(date: .omitted, time: .shortened) + " – "
                             + f.upperBound.formatted(date: .omitted, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Voltar ao agora") { inercia?.cancel(); fimFixo = nil }.font(.caption.weight(.semibold))
                    } else {
                        Text("Arraste o gráfico para o lado para ver as últimas 24 h.")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    /// Arrastar para a direita volta no tempo, seguindo o dedo; soltando com velocidade, continua e vai
    /// freando (como uma lista). Chegando ao fim, volta a acompanhar o agora.
    private func arraste(janela: Double, ultimo: Date, menorFim: Date) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { v in
                guard janelaMin > 0, abs(v.translation.width) > abs(v.translation.height) else { return }
                inercia?.cancel()
                let base = fimNoArraste ?? (fimFixo ?? ultimo)
                if fimNoArraste == nil { fimNoArraste = base }
                move(para: base.addingTimeInterval(-Double(v.translation.width / largura) * janela),
                     ultimo: ultimo, menorFim: menorFim)
            }
            .onEnded { v in
                defer { fimNoArraste = nil }
                guard janelaMin > 0, let base = fimNoArraste else { return }
                let solto = base.addingTimeInterval(-Double(v.translation.width / largura) * janela)
                let sobra = -Double((v.predictedEndTranslation.width - v.translation.width) / largura) * janela
                guard abs(sobra) > janela * 0.02 else { return }
                inercia?.cancel()
                inercia = Task { @MainActor in
                    let passos = 30                                  // ~0,5 s a 60 quadros por segundo
                    for i in 1...passos {
                        try? await Task.sleep(for: .milliseconds(16))
                        if Task.isCancelled { return }
                        let x = Double(i) / Double(passos)
                        let suave = 1 - pow(1 - x, 3)                // freia no fim
                        move(para: solto.addingTimeInterval(sobra * suave), ultimo: ultimo, menorFim: menorFim)
                    }
                }
            }
    }

    private func move(para novo: Date, ultimo: Date, menorFim: Date) {
        let preso = min(max(novo, menorFim), ultimo)
        fimFixo = ultimo.timeIntervalSince(preso) < 3 ? nil : preso
    }
}
