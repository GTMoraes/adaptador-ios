import SwiftUI
import Charts
import UniformTypeIdentifiers

/// Histórico de cargas e descargas, baixado do ESP32 (v6) e guardado no iPhone.
struct HistoricoView: View {
    @ObservedObject private var hist = Historico.shared
    @EnvironmentObject var conv: Conversor

    var body: some View {
        NavigationStack {
            List {
                secaoSync
                if hist.perfisVistos.count > 1 || hist.filtroPerfil != nil { secaoFiltro }
                if hist.dias.isEmpty && hist.semData.isEmpty {
                    Section {
                        Text("Ainda não há histórico. Com o ESP32 v6, cada carga ou descarga fica gravada "
                             + "nele e chega aqui sozinha quando o celular estiver perto.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    secaoGrafico
                    secaoTotais
                    secaoDias
                    if !hist.semData.isEmpty { secaoSemData }
                }
                Section {
                    NavigationLink("Trazer um histórico exportado (CSV)") { AppNovoView() }
                }
            }
            .navigationTitle("Histórico")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: CSVHistorico(), preview: SharePreview("Histórico do adaptador (CSV)")) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(hist.registros.isEmpty)
                }
            }
            .refreshable { await Historico.shared.pedirStatus() }
        }
    }

    // MARK: Seções

    /// v9: o ESP32 grava a bateria em uso em cada registro.
    private var secaoFiltro: some View {
        Section {
            Picker("Bateria", selection: $hist.filtroPerfil) {
                Text("Todas").tag(UInt8?.none)
                ForEach(hist.perfisVistos, id: \.self) { p in
                    Text(conv.nomeDaBateria(p)).tag(UInt8?.some(p))
                }
            }
        } footer: {
            Text("Desde o ESP32 v9, cada registro guarda qual bateria estava em uso. Os registros de antes "
                 + "aparecem como \"bateria não registrada\".")
        }
    }

    private var secaoSync: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: icone)
                    .foregroundStyle(cor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(statusTexto)
                    Text(detalheTexto).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var icone: String {
        if !hist.conectado { return "antenna.radiowaves.left.and.right.slash" }
        return hist.sincronizando ? "arrow.triangle.2.circlepath" : "checkmark.circle.fill"
    }

    private var cor: Color {
        if !hist.conectado { return .secondary }
        return hist.sincronizando ? .orange : .green
    }

    private var statusTexto: String {
        if hist.sincronizando { return "Recebendo do ESP32… \(hist.recebidos)" }
        if conv.completandoHistorico { return "Baixando do servidor o histórico inteiro…" }
        if hist.conectado { return hist.ultimaSync != nil ? "Em dia com o ESP32" : "Conectado" }
        if hist.pelaInternet {
            if let m = hist.espMaior, hist.ultimoSeq >= m { return "Em dia pela internet" }
            return "Recebendo pela internet…"
        }
        return "Sem conexão: mostrando o que já foi baixado"
    }

    private var detalheTexto: String {
        var t = "\(hist.registros.count) registros no iPhone"
        if let a = hist.espMenor, let b = hist.espMaior, b >= a {
            t += " · \(b - a + 1) no ESP32"
        }
        return t
    }

    private var ultimos14: [DiaHist] {
        let cal = Calendar.current
        let limite = cal.date(byAdding: .day, value: -13, to: cal.startOfDay(for: Date())) ?? Date.distantPast
        return hist.dias.filter { $0.id >= limite }
    }

    private var secaoGrafico: some View {
        Section {
            Chart {
                ForEach(ultimos14) { d in
                    BarMark(x: .value("Dia", d.id, unit: .day), y: .value("Wh", d.whBatEntrou))
                        .foregroundStyle(by: .value("Bateria", "Entrou"))
                    BarMark(x: .value("Dia", d.id, unit: .day), y: .value("Wh", -d.whBatSaiu))
                        .foregroundStyle(by: .value("Bateria", "Saiu"))
                }
            }
            .chartForegroundStyleScale(["Entrou": Color.green, "Saiu": Color.orange])
            .chartYAxis {
                AxisMarks { v in
                    AxisGridLine()
                    AxisValueLabel {
                        if let x = v.as(Double.self) { Text(String(format: "%.0f", abs(x))) }
                    }
                }
            }
            .frame(height: 180)
        } header: {
            Text("Últimos 14 dias (Wh)")
        } footer: {
            Text("Acima da linha, o que entrou na bateria; abaixo, o que saiu.")
        }
    }

    private var secaoTotais: some View {
        Section("Bateria") {
            linhaTotal("Hoje", hist.totais(ultimosDias: 1))
            linhaTotal("7 dias", hist.totais(ultimosDias: 7))
            linhaTotal("30 dias", hist.totais(ultimosDias: 30))
            linhaTotal("Tudo", hist.totais(ultimosDias: 0))
        }
    }

    private func linhaTotal(_ rotulo: String, _ v: (saiu: Double, entrou: Double)) -> some View {
        HStack {
            Text(rotulo)
            Spacer()
            Text("−" + Fmt.wh(v.saiu)).foregroundStyle(.orange)
            Text("+" + Fmt.wh(v.entrou)).foregroundStyle(.green)
        }
        .monospacedDigit()
    }

    private var secaoDias: some View {
        Section("Dias") {
            ForEach(hist.dias) { d in
                NavigationLink {
                    DiaView(dia: d)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(d.id.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                        HStack(spacing: 10) {
                            Label(Fmt.wh(d.whBatSaiu), systemImage: "arrow.up.circle")
                                .foregroundStyle(.orange)
                            Label(Fmt.wh(d.whBatEntrou), systemImage: "arrow.down.circle")
                                .foregroundStyle(.green)
                            Text(d.sessoes.count == 1 ? "1 sessão" : "\(d.sessoes.count) sessões")
                                .foregroundStyle(.secondary)
                        }
                        .font(.caption)
                    }
                }
            }
        }
    }

    private var secaoSemData: some View {
        Section {
            ForEach(hist.semData) { s in
                NavigationLink {
                    SessaoView(sessao: s)
                } label: {
                    LinhaSessao(sessao: s)
                }
            }
        } header: {
            Text("Sem data")
        } footer: {
            Text("O ESP32 ligou do zero e o celular não apareceu depois. A ordem está certa. "
                 + "Toque numa para dizer quando começou: as do mesmo período ganham data junto.")
        }
    }
}

// MARK: - Um dia

struct DiaView: View {
    let dia: DiaHist
    @State private var vista = VistaPortas.juntas

    /// v9.5: Wh por hora da bateria (juntas) ou de uma porta.
    private var porHora: (entrou: [Double], saiu: [Double]) {
        switch dia.whASaiu > 0 ? vista : .juntas {
        case .juntas: return (dia.horaEntrou, dia.horaSaiu)
        case .usbC:   return (dia.horaCEntrou, dia.horaCSaiu)
        case .usbA:   return ([Double](repeating: 0, count: 24), dia.horaASaiu)
        }
    }

    var body: some View {
        let ph = porHora
        let ambas = dia.whASaiu > 0
        return List {
            Section {
                if ambas {
                    Picker("Portas", selection: $vista) {
                        ForEach(VistaPortas.allCases) { Text($0.nome).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                Chart {
                    ForEach(0..<24, id: \.self) { h in
                        BarMark(x: .value("Hora", String(format: "%02d", h)), y: .value("Wh", ph.entrou[h]))
                            .foregroundStyle(by: .value("Sentido", "Entrou"))
                        BarMark(x: .value("Hora", String(format: "%02d", h)), y: .value("Wh", -ph.saiu[h]))
                            .foregroundStyle(by: .value("Sentido", "Saiu"))
                    }
                }
                .chartForegroundStyleScale(["Entrou": Color.green, "Saiu": Color.orange])
                .chartXAxis {
                    AxisMarks(values: ["00", "06", "12", "18"])
                }
                .chartYAxis {
                    AxisMarks { v in
                        AxisGridLine()
                        AxisValueLabel {
                            if let x = v.as(Double.self) { Text(String(format: "%.0f", abs(x))) }
                        }
                    }
                }
                .frame(height: 180)
            } header: {
                Text("Por hora (Wh)" + (ambas ? (vista == .juntas ? " · bateria" : " · " + vista.nome) : ""))
            }
            Section("Bateria") {
                Linha(rotulo: "Saiu", valor: (dia.usbA ? "≈ " : "") + Fmt.wh(dia.whBatSaiu))
                Linha(rotulo: "Entrou", valor: Fmt.wh(dia.whBatEntrou))
            }
            // na v9.4 a USB-A ficava somada na USB-C; da v9.5 em diante, cada uma
            Section(dia.usbA && !ambas ? "USB-C e USB-A" : "USB-C") {
                Linha(rotulo: "Saiu", valor: Fmt.wh(dia.whCSaiu))
                Linha(rotulo: "Entrou", valor: Fmt.wh(dia.whCEntrou))
            }
            if ambas {
                Section("USB-A") {
                    Linha(rotulo: "Saiu", valor: Fmt.wh(dia.whASaiu))
                }
                Section("As duas portas") {
                    Linha(rotulo: "Saiu", valor: Fmt.wh(dia.whCSaiu + dia.whASaiu))
                }
            }
            Section("Sessões") {
                ForEach(dia.sessoes) { s in
                    NavigationLink {
                        SessaoView(sessao: s)
                    } label: {
                        LinhaSessao(sessao: s)
                    }
                }
            }
        }
        .navigationTitle(dia.id.formatted(.dateTime.day().month(.wide)))
    }
}

// MARK: - Uma carga ou descarga

struct LinhaSessao: View {
    let sessao: Sessao
    @EnvironmentObject var conv: Conversor

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Image(systemName: sessao.carga ? "bolt.fill" : "powerplug.fill")
                    .foregroundStyle(sessao.carga ? Color.green : Color.orange)
                Text(titulo).font(.subheadline.weight(.semibold))
                Spacer()
                Text(Fmt.wh(sessao.carga ? sessao.whBatEntrou : sessao.whBatSaiu))
                    .monospacedDigit()
            }
            Text(detalhe).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var titulo: String {
        let tipo = sessao.carga ? (sessao.usbA ? "Carga e USB-A" : "Carga") : "Descarga"
        if let i = sessao.inicio { return tipo + " às " + i.formatted(date: .omitted, time: .shortened) }
        return tipo + " (sem data)"
    }

    private var detalhe: String {
        var p: [String] = [Fmt.duracao(TimeInterval(sessao.segundos))]
        if let a = sessao.socInicio, let b = sessao.socFim { p.append("\(a)% → \(b)%") }
        p.append("pico " + Fmt.w(sessao.picoW))
        if sessao.whASaiu > 0.005 { p.append("USB-A " + Fmt.wh(sessao.whASaiu)) }     // v9.5
        else if sessao.usbA { p.append("com USB-A") }
        if sessao.perfil != 0 { p.append(conv.nomeDaBateria(sessao.perfil)) }
        return p.joined(separator: " · ")
    }
}

struct SessaoView: View {
    private let inicial: Sessao
    @EnvironmentObject var conv: Conversor
    @ObservedObject private var hist = Historico.shared
    @State private var novaData = Date()
    @State private var guardado = false
    @State private var repetido: ResultadoCapacidade?
    @State private var zoom = 0                // minutos visíveis; 0 = a sessão inteira
    @State private var inicioZoom = 0.0        // minuto onde a janela começa (com o dedo)
    @State private var inicioNoArraste: Double?
    @State private var largura: CGFloat = 330
    @State private var vista = VistaPortas.juntas

    init(sessao: Sessao) { inicial = sessao }

    /// A versão atual da sessão (muda quando a bateria é trocada à mão).
    private var sessao: Sessao { hist.sessoes.first { $0.id == inicial.id } ?? inicial }

    var body: some View {
        let pts = pontos
        let total = max(1, pts.last?.minuto ?? 1)
        let comZoom = zoom > 0 && Double(zoom) < total
        let ini = comZoom ? min(max(0, inicioZoom), total - Double(zoom)) : 0
        let faixa = comZoom ? ini...(ini + Double(zoom)) : 0...total
        let visiveis = SessaoView.reduz(comZoom ? pts.filter { $0.minuto >= ini - 1 && $0.minuto <= ini + Double(zoom) + 1 }
                                                : pts, em: faixa)
        // v9.5: as portas juntas ou uma só (só com a USB-A separada nos registros); na v9.4, somadas
        let v: VistaPortas = sessao.usbASeparada ? vista : .juntas
        let ps: [PontoPortas<Double>] = visiveis.map {
            PontoPortas(id: $0.id, x: $0.minuto, c: $0.c, a: $0.a, soc: $0.soc)
        }
        return List {
            Section {
                if sessao.usbASeparada {
                    Picker("Portas", selection: $vista) {
                        ForEach(VistaPortas.allCases) { Text($0.nome).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                // o mesmo gráfico do Painel
                GraficoPortas(pontos: ps, dominioX: faixa, rotuloX: "Minuto", rotuloEixoX: "minutos", vista: v)
                .frame(height: 200)
                .background(GeometryReader { geo in
                    Color.clear
                        .onAppear { largura = max(100, geo.size.width) }
                        .onChange(of: geo.size.width) { _, w in largura = max(100, w) }
                })
                .contentShape(Rectangle())
                .simultaneousGesture(
                    DragGesture(minimumDistance: 10)
                        .onChanged { v in
                            guard comZoom, abs(v.translation.width) > abs(v.translation.height) else { return }
                            let base = inicioNoArraste ?? ini
                            if inicioNoArraste == nil { inicioNoArraste = base }
                            let novo = base - Double(v.translation.width / largura) * Double(zoom)
                            inicioZoom = min(max(0, novo), total - Double(zoom))
                        }
                        .onEnded { _ in inicioNoArraste = nil }
                )
                if total > 5 {
                    Picker("Zoom", selection: $zoom) {
                        Text("5 min").tag(5)
                        if total > 15 { Text("15 min").tag(15) }
                        if total > 60 { Text("60 min").tag(60) }
                        Text("Sessão").tag(0)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: zoom) { _, _ in inicioZoom = 0 }
                }
            } header: {
                Text("Potência (média de cada registro)")
            } footer: {
                Text(GraficoPortas.legenda(ps, vista: v))
            }
            Section("Resumo") {
                Linha(rotulo: "Início", valor: sessao.inicio.map { $0.formatted(date: .abbreviated, time: .shortened) }
                      ?? "sem data")
                Linha(rotulo: "Duração", valor: Fmt.duracao(TimeInterval(sessao.segundos)))
                LabeledContent("Bateria em uso") {
                    Menu {
                        ForEach(conv.perfis) { p in
                            Button(p.nome) { conv.mudarBateria(sessao, para: p.id) }
                        }
                        if hist.temBateriaManual(sessao) {
                            Divider()
                            Button("Voltar à que o ESP32 gravou") { conv.mudarBateria(sessao, para: nil) }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(conv.nomeDaBateria(sessao.perfil))
                            Image(systemName: "chevron.up.chevron.down").font(.caption2)
                        }
                    }
                }
                // v9.4: com a USB-A, o que saiu da bateria tem parte estimada; na v9.4 a USB-A ficava somada
                // na USB-C, da v9.5 em diante cada porta tem a sua linha
                Linha(rotulo: "Bateria", valor: (sessao.usbA ? "≈ −" : "−") + Fmt.wh(sessao.whBatSaiu)
                      + " · +" + Fmt.wh(sessao.whBatEntrou))
                if sessao.carga && sessao.usbA {
                    // carregando com a USB-A ligada: o que ficou na bateria
                    let l = sessao.whBatLiq
                    Linha(rotulo: "Bateria, líquido", valor: "≈ " + (l >= 0 ? "+" : "−") + Fmt.wh(abs(l)))
                }
                Linha(rotulo: sessao.usbA && !sessao.usbASeparada ? "USB-C e USB-A" : "USB-C",
                      valor: "−" + Fmt.wh(sessao.whCSaiu) + " · +" + Fmt.wh(sessao.whCEntrou))
                if sessao.usbASeparada {
                    Linha(rotulo: "USB-A", valor: "−" + Fmt.wh(sessao.whASaiu))
                    if sessao.whCSaiu > 0.005 {
                        Linha(rotulo: "As duas portas", valor: "−" + Fmt.wh(sessao.whCSaiu + sessao.whASaiu))
                    }
                }
                Linha(rotulo: "Carga", valor: "−\(sessao.mahSaiu) mAh · +\(sessao.mahEntrou) mAh")
                if let a = sessao.socInicio, let b = sessao.socFim {
                    Linha(rotulo: "Porcentagem", valor: "\(a)% → \(b)%")
                }
                Linha(rotulo: "Pico", valor: Fmt.w(sessao.picoW))
                if let e = eficiencia {
                    Linha(rotulo: sessao.usbASeparada ? "Eficiência da USB-C" : "Eficiência", valor: Fmt.pct(e * 100))
                }
            }
            if sessao.whBatSaiu + sessao.whBatEntrou > 0.5 {
                Section {
                    Button {
                        if let e = conv.resultadoDaMesma(sessao) {
                            repetido = e
                        } else {
                            conv.guardarComoTeste(sessao)
                            guardado = true
                        }
                    } label: {
                        Label(guardado ? "Guardado na aba Capacidade" : "Guardar como teste de capacidade",
                              systemImage: guardado ? "checkmark.circle" : "battery.100percent")
                    }
                    .disabled(guardado)
                    .confirmationDialog("Esta descarga já tem um resultado", isPresented: Binding(
                        get: { repetido != nil }, set: { if !$0 { repetido = nil } }), titleVisibility: .visible) {
                        Button("Trocar pelo do histórico") {
                            conv.guardarComoTeste(sessao, trocar: true)
                            guardado = true
                        }
                        Button("Guardar os dois") {
                            conv.guardarComoTeste(sessao)
                            guardado = true
                        }
                    } message: {
                        if let e = repetido {
                            Text("Na aba Capacidade já há \(Fmt.wh(e.wh)) · \(Fmt.mah(e.mah)) de "
                                 + e.data.formatted(date: .abbreviated, time: .shortened) + " (" + e.motivo + ").")
                        }
                    }
                } footer: {
                    Text((sessao.carga
                         ? "Para uma carga que começou com a bateria vazia e foi até completar (vale pelos mAh)."
                         : "Para uma descarga que começou com a bateria cheia e foi até o conversor desligar.")
                         + (sessao.usbA ? " Teve USB-A: o que saiu da bateria por ela é estimado (÷ 0,88)." : ""))
                }
            }
            if !sessao.temData {
                Section {
                    DatePicker("Começou em", selection: $novaData)
                    Button("Definir a data") { hist.definirInicio(sessao, em: novaData) }
                } header: {
                    Text("Sem data")
                } footer: {
                    Text(janelaTexto)
                }
            }
        }
        .navigationTitle(sessao.carga ? (sessao.usbA ? "Carga e USB-A" : "Carga") : "Descarga")
        .onAppear {
            let j = hist.janela(de: sessao)
            if let d = j.depoisDe { novaData = d } else if let a = j.antesDe { novaData = a }
        }
    }

    private struct Ponto {
        var id = 0
        let minuto: Double
        var bat = 0.0           // W na bateria, líquida, com sinal (+ entrando, − saindo)
        var c = 0.0             // W na USB-C, com sinal
        var a = 0.0             // W na USB-A (v9.5)
        var soc: Double? = nil  // carga (%)
    }

    /// Um ponto no meio de cada registro (a média dele). Pausa no meio da sessão (o ESP32 não grava
    /// parado) desce a zero em vez de virar uma reta entre os dois lados.
    private var pontos: [Ponto] {
        guard let t0 = sessao.registros.first?.inicioT else { return [] }
        func m(_ s: UInt32) -> Double { Double(Int(s) - Int(t0)) / 60 }
        var saida: [Ponto] = []
        var anterior: Registro?
        for r in sessao.registros {
            if let u = anterior, r.inicioT > u.t + 5 {
                saida.append(Ponto(minuto: m(u.t + 1)))
                saida.append(Ponto(minuto: m(r.inicioT - 1)))
            }
            // com sinal (+ entrando, − saindo): a bateria líquida e a USB-C; a USB-A só sai
            let dur = max(1, Double(r.dur))
            saida.append(Ponto(minuto: (m(r.inicioT) + m(r.t)) / 2,
                               bat: (Double(r.eBatEntra) - Double(r.eBatSai)) * 3.6 / dur,
                               c: (Double(r.eCEntra) - Double(r.eCSai)) * 3.6 / dur, a: Double(r.eASai) * 3.6 / dur,
                               soc: r.soc == 255 ? nil : Double(r.soc)))
            anterior = r
        }
        for i in saida.indices { saida[i].id = i }
        return saida
    }

    /// No máximo 400 pontos no gráfico (média por fatia de tempo): uma sessão longa com um registro
    /// a cada 10 s tem milhares, e o Swift Charts trava desenhando todos.
    private static func reduz(_ pts: [Ponto], em f: ClosedRange<Double>) -> [Ponto] {
        let maximo = 400
        guard pts.count > maximo else { return pts }
        let fatia = max(1e-9, (f.upperBound - f.lowerBound) / Double(maximo))
        var saida: [Ponto] = []
        var chave = Int.min, n = 0.0, b = 0.0, c = 0.0, a = 0.0, mSoma = 0.0, sS = 0.0, nS = 0.0
        func fecha() {
            if n > 0 {
                saida.append(Ponto(id: saida.count, minuto: mSoma / n, bat: b / n, c: c / n, a: a / n,
                                   soc: nS > 0 ? sS / nS : nil))
            }
            n = 0; b = 0; c = 0; a = 0; mSoma = 0; sS = 0; nS = 0
        }
        for p in pts {
            let k = Int(floor((p.minuto - f.lowerBound) / fatia))
            if k != chave { fecha(); chave = k }
            n += 1; b += p.bat; c += p.c; a += p.a; mSoma += p.minuto
            if let x = p.soc { sS += x; nS += 1 }
        }
        fecha()
        return saida
    }

    private var eficiencia: Double? {
        // v9.4: com a USB-A somada na USB-C, não dá para separar; v9.5: só a USB-C (a parte da bateria que
        // foi para ela é o que saiu menos a estimativa da USB-A)
        if sessao.usbA && !sessao.usbASeparada { return nil }
        if sessao.carga, sessao.whCEntrou > 0.05 { return min(1, sessao.whBatEntrou / sessao.whCEntrou) }
        if !sessao.carga, sessao.whCSaiu > 0.05, sessao.whBatC > 0.05 { return min(1, sessao.whCSaiu / sessao.whBatC) }
        return nil
    }

    private var janelaTexto: String {
        let j = hist.janela(de: sessao)
        let f: (Date) -> String = { $0.formatted(date: .abbreviated, time: .shortened) }
        switch (j.depoisDe, j.antesDe) {
        case let (a?, b?): return "Pela ordem dos registros, foi depois de \(f(a)) e antes de \(f(b))."
        case let (a?, nil): return "Pela ordem dos registros, foi depois de \(f(a))."
        case let (nil, b?): return "Pela ordem dos registros, foi antes de \(f(b))."
        default: return "Defina quando começou: as outras do mesmo período ganham data junto."
        }
    }
}

/// O CSV é montado só na hora de compartilhar.
struct CSVHistorico: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { _ in
            let texto = await MainActor.run { Historico.shared.csv() }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("historico-adaptador.csv")
            try texto.write(to: url, atomically: true, encoding: .utf8)
            return SentTransferredFile(url)
        }
    }
}

