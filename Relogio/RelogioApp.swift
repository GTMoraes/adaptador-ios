import Charts
import SwiftUI

@main
struct RelogioApp: App {
    init() { Controle.shared.ligar() }

    var body: some Scene {
        WindowGroup { TelaAdaptador() }
    }
}

/// Uma tela só, de cima para baixo: o que se olha de relance, os botões e, rolando, os detalhes.
struct TelaAdaptador: View {
    @ObservedObject private var c = Controle.shared
    @Environment(\.scenePhase) private var fase

    var body: some View {
        NavigationStack {
            tela
                // o estado fica na linha do relógio, no alto: não gasta altura
                .navigationTitle(c.tel.map { Estado($0, c.situacao($0)).nome } ?? "Adaptador")
                .navigationBarTitleDisplayMode(.inline)
        }
        .onChange(of: fase, initial: true) { _, nova in
            switch nova {
            case .active:     c.apareceu()
            case .inactive:   c.pausou()
            case .background: c.saiu()
            @unknown default: break
            }
        }
    }

    private var tela: some View {
        ScrollView {
            VStack(spacing: 10) {
                if let t = c.tel {
                    Topo(t: t)
                    if comando(t) { SaidaUsbc(t: t) }
                    avisos
                    Portas(t: t)
                    if c.pontos.count > 2 { Grafico(pontos: c.pontos) }
                    Energia(t: t)
                    if comando(t) { TelaEVentoinha(t: t) }
                } else {
                    vazio
                    avisos
                }
                Rodape()
            }
            .padding(.horizontal, 4)
        }
    }

    /// Dormindo ou fora do ar, não há quem receba um comando.
    private func comando(_ t: Telemetria) -> Bool { c.situacao(t) == .ativo }

    @ViewBuilder private var avisos: some View {
        if let a = c.aviso {
            Text(a).font(.caption2).foregroundStyle(.orange).multilineTextAlignment(.center)
        }
        if !c.detalhes.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(c.detalhes, id: \.self) { Text($0) }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var vazio: some View {
        VStack(spacing: 8) {
            if c.caminho == .nenhum {
                Image(systemName: "antenna.radiowaves.left.and.right.slash").font(.title2).foregroundStyle(.orange)
                Text("Não alcancei o adaptador").font(.headline).multilineTextAlignment(.center)
            } else {
                ProgressView()
                Text("Procurando o adaptador").font(.headline).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 110)
    }
}

// MARK: - de relance

/// A % e os Wh no anel; ao lado, W, V e A do que está passando; embaixo, o tempo e os Wh que já saíram e entraram.
private struct Topo: View {
    @ObservedObject private var c = Controle.shared
    let t: Telemetria

    var body: some View {
        let e = Estado(t, c.situacao(t))
        let agora = Passando(t)
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Anel(t: t, resta: c.estimativa?.restanteWh, cor: t.socValida && t.soc < 15 ? .red : e.cor)
                VStack(alignment: .leading, spacing: 0) {
                    if e.vivo, let a = agora {
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text(Fmt.n(a.w, a.w >= 100 ? 0 : 1)).font(.system(size: 27, weight: .bold, design: .rounded))
                            Text("W").font(.system(size: 15, weight: .semibold, design: .rounded))
                        }
                        Text(Fmt.v(a.v)).font(.system(size: 17, weight: .medium, design: .rounded))
                        Text(Fmt.a(a.a)).font(.system(size: 17, weight: .medium, design: .rounded))
                        Text(a.porta).font(.system(size: 11)).foregroundStyle(.secondary)
                    } else {
                        Image(systemName: e.icone).font(.system(size: 17)).foregroundStyle(e.cor).padding(.bottom, 3)
                        Text(Fmt.v(t.vbat)).font(.system(size: 21, weight: .bold, design: .rounded))
                        Text("na bateria").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                Spacer(minLength: 0)
            }
            if e.vivo, let s = c.estimativa?.tempo, !t.cargaCompleta {
                Text("\(t.carregando ? "cheia em" : "dura") ~\(Self.tempo(s))")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
            }
            HStack(spacing: 10) {
                Text(entrou ? "− \(Fmt.wh(t.eSaiuBat))" : "\(Fmt.wh(t.eSaiuBat)) saíram").foregroundStyle(.orange)
                if entrou { Text("+ \(Fmt.wh(t.eEntrouBat))").foregroundStyle(.green) }
            }
            .font(.system(size: 14, weight: .medium, design: .rounded))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Saíram \(Fmt.wh(t.eSaiuBat)) da bateria e entraram \(Fmt.wh(t.eEntrouBat))")
        }
        .monospacedDigit()
        .opacity(e.vivo || c.situacao(t) == .dormindo ? 1 : 0.6)
    }

    private var entrou: Bool { t.eEntrouBat >= 0.01 }

    /// "1h 29min", "12 min", "6 dias".
    private static func tempo(_ s: TimeInterval) -> String {
        if s >= 48 * 3600 { return Fmt.prazo(s) }
        let m = Int((s / 60).rounded())
        return m >= 60 ? "\(m / 60)h \(String(format: "%02d", m % 60))min" : "\(max(1, m)) min"
    }
}

private struct Anel: View {
    let t: Telemetria
    let resta: Double?
    let cor: Color

    var body: some View {
        ZStack {
            Circle().stroke(cor.opacity(0.25), lineWidth: 8)
            Circle()
                .trim(from: 0, to: t.socValida ? max(0, min(1, t.soc / 100)) : 0)
                .stroke(cor, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: -1) {
                Text(t.socValida ? Fmt.pct(t.soc) : "--")
                    .font(.system(size: t.soc >= 99.5 ? 20 : 24, weight: .bold, design: .rounded))
                if let resta { Text(Fmt.wh(resta)).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .padding(.horizontal, 10)
        }
        .frame(width: 90, height: 90)
        .padding(4)
    }
}

// MARK: - saída USB-C

private struct SaidaUsbc: View {
    @ObservedObject private var c = Controle.shared
    let t: Telemetria

    var body: some View {
        if t.usbcControle {
            HStack(spacing: 8) {
                Button { c.fazer(.usbc(!ligada)) } label: {
                    HStack(spacing: 6) {
                        if mudando { ProgressView().frame(width: 20, height: 20) }
                        else { Image(systemName: "power").font(.system(size: 17, weight: .semibold)) }
                        VStack(alignment: .leading, spacing: -1) {
                            Text("USB-C").font(.system(size: 14, weight: .semibold))
                            Text(ligada ? "ligada" : sozinha ? "desligou sozinha" : "desligada")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                                .lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(Placa(cor: ligada ? .green : .gray, acesa: ligada))
                .accessibilityLabel("Saída USB-C \(ligada ? "ligada" : "desligada")")
                .accessibilityHint(ligada ? "Toque para desligar" : "Toque para ligar")
                if t.usbcReinicia, ligada {
                    Button { c.fazer(.reiniciarUsbc(c.pausa)) } label: {
                        Group {
                            if reiniciando { ProgressView().frame(width: 20, height: 20) }
                            else { Image(systemName: "arrow.clockwise").font(.system(size: 17, weight: .semibold)) }
                        }
                        .frame(width: 34)
                        .frame(minHeight: 34)
                    }
                    .buttonStyle(Placa(cor: .gray, acesa: false))
                    .accessibilityLabel("Desligar e ligar de novo")
                }
            }
            .disabled(c.enviando != nil || t.usbcOcupado)
            if t.usbcFalhou, c.enviando == nil {
                Text("O toque no botão não fez efeito.").font(.caption2).foregroundStyle(.orange)
            }
        }
    }

    /// O estado do último pacote ou, com um pedido no ar, o que foi pedido.
    private var ligada: Bool {
        if case .usbc(let liga) = c.enviando { return liga }
        return !t.usbcDesligada
    }
    /// ESP32 v10.5: o aparelho terminou e o adaptador desligou a saída.
    private var sozinha: Bool { t.usbcDesligouSozinha && !mudando }
    private var mudando: Bool { if case .usbc = c.enviando { return true } else { return false } }
    private var reiniciando: Bool { if case .reiniciarUsbc = c.enviando { return true } else { return false } }
}

// MARK: - detalhes

/// V, A e W da bateria e de cada porta.
private struct Portas: View {
    let t: Telemetria

    var body: some View {
        Quadro("Agora") {
            Grid(alignment: .trailing, horizontalSpacing: 6, verticalSpacing: 3) {
                GridRow {
                    Text("").gridColumnAlignment(.leading)
                    ForEach(["V", "A", "W"], id: \.self) { Text($0).font(.system(size: 11)).foregroundStyle(.secondary) }
                }
                // com a USB-A, a corrente da bateria é estimada: ninguém a mede nessa saída
                linha("Bateria", t.vbat, t.ibatTotal, t.pBat)
                linha("USB-C", t.vsys, t.isys, t.pUsbc)
                if let v = t.usbaV { linha("USB-A", v, t.usbaEmUso ? t.usbaA : 0, t.pUsbA) }
            }
            .font(.system(size: 14, weight: .medium, design: .rounded))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
    }

    private func linha(_ nome: String, _ v: Double, _ a: Double, _ w: Double) -> some View {
        GridRow {
            Text(nome).font(.system(size: 13)).foregroundStyle(.secondary)
            Text(Fmt.n(v, 2))
            Text(Fmt.n(a, 2))
            Text(Fmt.n(w, 1))
        }
    }
}

private struct Grafico: View {
    let pontos: [Controle.Ponto]

    var body: some View {
        Quadro("Bateria, últimos 10 min (W)") {
            Chart(pontos) { p in
                BarMark(x: .value("Hora", p.hora), y: .value("W", p.w), width: 2)
                    .foregroundStyle(p.w >= 0 ? Color.green : Color.orange)
            }
            .chartXAxis(.hidden)
            .chartXScale(domain: Date().addingTimeInterval(-600)...Date().addingTimeInterval(5))
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { v in
                    AxisGridLine()
                    AxisValueLabel {
                        if let x = v.as(Double.self) { Text(Fmt.n(abs(x), 0)).font(.system(size: 10)) }
                    }
                }
            }
            .frame(height: 62)
        }
    }
}

private struct Energia: View {
    @ObservedObject private var c = Controle.shared
    let t: Telemetria

    var body: some View {
        Quadro("Desde que a bateria encaixou") {
            VStack(spacing: 3) {
                linha("Saiu dela", Fmt.wh(t.eSaiuBat))
                linha("", Fmt.mah(t.mahSaiu))
                linha("Entrou nela", Fmt.wh(t.eEntrouBat))
                linha("Pela USB-C", Fmt.wh(t.eSaiuC))
                if t.usbaV != nil { linha("Pela USB-A", Fmt.wh(t.eSaiuA)) }
                if t.proprioW != nil { linha("Gasto próprio", "≈ " + Fmt.wh(t.proprioWh)) }
                if let e = t.eficiencia { linha("Eficiência", Fmt.pct(e * 100)) }
                if !c.retrato.bateria.isEmpty { linha("Bateria", c.retrato.bateria) }
            }
        }
    }

    private func linha(_ rotulo: String, _ valor: String) -> some View {
        HStack {
            Text(rotulo).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(valor).monospacedDigit()
        }
        .font(.system(size: 13))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

private struct TelaEVentoinha: View {
    @ObservedObject private var c = Controle.shared
    let t: Telemetria

    var body: some View {
        Quadro("Conversor") {
            VStack(spacing: 8) {
                Button { c.fazer(.tela(!t.telaLigada)) } label: {
                    Label(t.telaLigada ? "Apagar a tela" : "Acender a tela", systemImage: t.telaLigada ? "moon.fill" : "sun.max.fill")
                        .font(.system(size: 13, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: 28)
                }
                .buttonStyle(Placa(cor: .gray, acesa: false))
                if let modo = t.ventoinhaPedida {
                    HStack(spacing: 6) {
                        Image(systemName: t.ventoinha ? "fanblades.fill" : "fanblades")
                            .foregroundStyle(t.ventoinha ? Color.cyan : Color.secondary)
                        ForEach(0..<3, id: \.self) { m in
                            Button { c.fazer(.ventoinha(m)) } label: {
                                Text(["Auto", "Lig.", "Desl."][m])
                                    .font(.system(size: 12, weight: .medium))
                                    .frame(maxWidth: .infinity, minHeight: 26)
                            }
                            .buttonStyle(Placa(cor: .cyan, acesa: (pedida ?? modo) == m))
                            .accessibilityLabel("Ventoinha " + ["automática", "ligada", "desligada"][m])
                        }
                    }
                }
            }
            .disabled(c.enviando != nil)
        }
    }

    private var pedida: Int? { if case .ventoinha(let m) = c.enviando { return m } else { return nil } }
}

/// Por onde os dados vêm, a idade deles e a build (é como saber se o app do relógio atualizou).
private struct Rodape: View {
    @ObservedObject private var c = Controle.shared

    var body: some View {
        VStack(spacing: 2) {
            TimelineView(.periodic(from: .now, by: 1)) { x in
                Text(c.legenda(agora: x.date)).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Text("build \(BuildInfo.run) · \(BuildInfo.commit)")
                .font(.system(size: 10).monospaced())
                .foregroundStyle(.tertiary)
        }
        .padding(.top, 2)
    }
}

// MARK: - peças

/// Título pequeno e um fundo discreto.
private struct Quadro<Conteudo: View>: View {
    let titulo: String
    let conteudo: Conteudo

    init(_ titulo: String, @ViewBuilder _ conteudo: () -> Conteudo) {
        self.titulo = titulo
        self.conteudo = conteudo()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(titulo).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            conteudo
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 13))
    }
}

/// Botão em placa, acesa quando a opção está valendo.
private struct Placa: ButtonStyle {
    let cor: Color
    let acesa: Bool
    @Environment(\.isEnabled) private var ativo

    func makeBody(configuration: Configuration) -> some View {
        let fundo: Color = acesa ? cor.opacity(0.32) : Color.white.opacity(0.13)
        let borda: Color = acesa ? cor : Color.clear
        let forca: Double = configuration.isPressed ? 0.6 : (ativo ? 1 : 0.75)
        let forma = RoundedRectangle(cornerRadius: 13)
        return configuration.label
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(fundo, in: forma)
            .overlay(forma.stroke(borda, lineWidth: 1.5))
            .opacity(forca)
    }
}

/// O que está passando agora pela porta em uso. nil: nada.
private struct Passando {
    let w: Double, v: Double, a: Double, porta: String

    init?(_ t: Telemetria) {
        if t.carregando {
            (w, v, a, porta) = (t.pUsbc, t.vsys, t.isys, "entrando, USB-C")
        } else if t.soUsbA {
            (w, v, a, porta) = (t.pUsbA, t.usbaV ?? 0, t.usbaA, "saindo, USB-A")
        } else if t.descarregando {
            // com as duas portas, a soma; V e A são da USB-C (cada uma está no quadro Agora)
            (w, v, a, porta) = (t.pPortas, t.vsys, t.isys, t.usbaEmUso ? "USB-C + USB-A" : "saindo, USB-C")
        } else {
            return nil
        }
    }
}

enum Situacao {
    case ativo, dormindo, foraDoAr
    /// Acabou de abrir: na tela, os números de antes.
    case procurando
}

/// Nome curto, cor e ícone do estado.
private struct Estado {
    let nome: String, cor: Color, icone: String
    /// Há alguém respondendo agora: os W, V e A valem.
    let vivo: Bool

    init(_ t: Telemetria, _ s: Situacao) {
        vivo = s == .ativo
        switch s {
        case .dormindo: (nome, cor, icone) = ("Em repouso", .indigo, "moon.zzz.fill")
        case .foraDoAr: (nome, cor, icone) = ("Fora do ar", .orange, "wifi.slash")
        case .procurando: (nome, cor, icone) = ("Procurando…", .gray, "clock")
        case .ativo:
            if t.cargaCompleta { (nome, cor, icone) = ("Cheia", .green, "checkmark.circle.fill") }
            else if t.carregando { (nome, cor, icone) = ("Carregando", .green, "bolt.fill") }
            else if t.descarregando { (nome, cor, icone) = ("Alimentando", .orange, "arrow.up.forward") }
            else { (nome, cor, icone) = ("Parado", .gray, "pause.fill") }
        }
    }
}

extension Controle {
    func situacao(_ t: Telemetria) -> Situacao {
        let dorme = retrato.situacao == "dormindo" || t.vaiDormir
        switch caminho {
        case .direto, .iphone, .internet:
            return dorme ? .dormindo : retrato.situacao == "offline" ? .foraDoAr : .ativo
        case .nenhum:
            return dorme ? .dormindo : .foraDoAr
        case .procurando, .chamando:
            // trocando de caminho, os números de há pouco ainda valem; os de antes de fechar o app, não
            return Date().timeIntervalSince(retrato.em) > 20 ? .procurando : dorme ? .dormindo : .ativo
        }
    }

    func legenda(agora: Date) -> String {
        var s: String
        switch caminho {
        case .procurando:      s = "procurando por Bluetooth…"
        case .chamando:        s = "chamando o iPhone…"
        case .direto:          s = "direto, por Bluetooth"
        case .iphone(let via): s = via.isEmpty ? "pelo iPhone" : "pelo iPhone · \(via)"
        case .internet:        s = "sem o iPhone · internet"
        case .nenhum:          s = "sem conexão"
        }
        guard tel != nil else { return s }
        let ha = agora.timeIntervalSince(retrato.em)
        if ha > 86_400 { s += "\ndados de \(retrato.em.formatted(date: .numeric, time: .shortened))" }
        else if ha > 90 { s += "\ndados das \(retrato.em.formatted(date: .omitted, time: .shortened))" }
        else if ha > 6 { s += " · há \(Int(ha)) s" }
        return s
    }
}
