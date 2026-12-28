import ActivityKit
import SwiftUI
import WidgetKit

@main
struct AdaptadorAtividadeBundle: WidgetBundle {
    var body: some Widget {
        AdaptadorLiveActivity()
    }
}

typealias EstadoLA = AdaptadorAtributos.ContentState

struct AdaptadorLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AdaptadorAtributos.self) { context in
            Conteudo(context: context)
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                // As regiões laterais encostam na curvatura da ilha: sem margem,
                // o primeiro e o último caractere saem cortados.
                DynamicIslandExpandedRegion(.leading) {
                    Bloco(titulo: context.state.estado == AdaptadorAtributos.carregando
                          ? "entrando" : "na " + (context.state.portaSaida ?? "USB-C"),
                          valor: F.w(context.state.pUsbc))
                        .padding(.leading, 10)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Bloco(titulo: "bateria", valor: F.soc(context.state), alinhamento: .trailing)
                        .padding(.trailing, 10)
                }
                DynamicIslandExpandedRegion(.center) {
                    Centro(context: context)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    RodapeIlha(context: context)
                }
            } compactLeading: {
                HStack(spacing: 2) {
                    Image(systemName: Visual.icone(context.state))
                    Text(F.wCompacto(context.state.pUsbc))
                        .monospacedDigit()
                }
                .foregroundStyle(context.isStale ? Color.secondary : Visual.cor(context.state))
            } compactTrailing: {
                if Visual.mostraFim(context.state), let fim = context.state.fim {
                    Text(fim, style: .time)
                        .monospacedDigit()
                        .foregroundStyle(Visual.cor(context.state))
                } else {
                    Text(F.soc(context.state))
                        .monospacedDigit()
                        .foregroundStyle(Visual.cor(context.state))
                }
            } minimal: {
                Image(systemName: Visual.icone(context.state))
                    .foregroundStyle(Visual.cor(context.state))
            }
            .keylineTint(Visual.cor(context.state))
        }
        // sem isto, o relógio mostra só as duas pontas da ilha (potência e hora em que acaba)
        .supplementalActivityFamilies([.small])
    }
}

/// O iPhone usa o cartão inteiro; o Smart Stack do relógio (e o CarPlay), o pequeno.
private struct Conteudo: View {
    @Environment(\.activityFamily) private var familia
    let context: ActivityViewContext<AdaptadorAtributos>
    var body: some View {
        if familia == .small { CartaoRelogio(context: context) } else { CartaoBloqueio(context: context) }
    }
}

// MARK: - Ilha expandida

private struct Centro: View {
    let context: ActivityViewContext<AdaptadorAtributos>
    var body: some View {
        let s = context.state
        VStack(spacing: 0) {
            if Visual.mostraFim(s), let fim = s.fim {
                // A hora prevista é o número principal; o iOS anda com ela sozinho.
                Text(fim, style: .time)
                    .font(.headline)
                    .monospacedDigit()
                Text(Visual.rotuloFim(s))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: Visual.icone(s))
                    .font(.headline)
                    .foregroundStyle(Visual.cor(s))
                Text(Visual.rotulo(s))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
    }
}

private struct RodapeIlha: View {
    let context: ActivityViewContext<AdaptadorAtributos>
    var body: some View {
        let s = context.state
        VStack(spacing: 5) {
            ProgressView(value: F.fracao(s), total: 1)
                .tint(Visual.cor(s))
            HStack(spacing: 6) {
                Text("\(F.v(s.vUsbc)) · \(F.a(s.iUsbc))")
                if let e = s.eficiencia {
                    Text("·").foregroundStyle(.tertiary)
                    Text("efic. \(F.pct(e * 100))")
                }
                if let pa = s.pA {                       // v9.4: as duas portas
                    Text("·").foregroundStyle(.tertiary)
                    Text("USB-A \(F.w(pa))")
                }
                Spacer(minLength: 4)
                Restante(context: context)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
        }
    }
}

/// "faltam 1:23:45" contando sozinho, ou a hora dos últimos dados se pararam de chegar.
private struct Restante: View {
    let context: ActivityViewContext<AdaptadorAtributos>
    var body: some View {
        let s = context.state
        if context.isStale || s.estado == AdaptadorAtributos.semConexao {
            HStack(spacing: 3) {
                Image(systemName: "clock")
                Text(s.atualizado, style: .time)
            }
        } else if Visual.mostraFim(s), let ini = s.inicioFim, let fim = s.fim, fim > ini {
            HStack(spacing: 3) {
                Text("faltam")
                Text(timerInterval: ini...fim, countsDown: true)
                    .monospacedDigit()
            }
        } else if let r = s.resumo {
            Text(r)
        } else if s.energiaSessao >= 0.01 {
            Text(F.energia(s))
        }
    }
}

// MARK: - Tela de bloqueio

private struct CartaoBloqueio: View {
    let context: ActivityViewContext<AdaptadorAtributos>
    var body: some View {
        let s = context.state
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: Visual.icone(s))
                    .foregroundStyle(Visual.cor(s))
                Text(F.w(s.pUsbc))
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(Visual.rotulo(s))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {
                    if Visual.mostraFim(s), let fim = s.fim {
                        Text(fim, style: .time)
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                        Text(Visual.rotuloFim(s))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(F.soc(s))
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                        Text("bateria")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let pa = s.pA, let va = s.vA, let ia = s.iA {
                // v9.4: as duas portas: o número grande é a soma; aqui, cada uma
                HStack(spacing: 6) {
                    Image(systemName: "cable.connector.horizontal")
                    if s.estado == AdaptadorAtributos.carregando {
                        // carregando pela USB-C com a USB-A ligada: o número grande é o que entra
                        Text("USB-A saindo \(F.w(pa))")
                    } else {
                        Text("USB-C \(F.w(max(0, s.pUsbc - pa)))")
                        Text("·").foregroundStyle(.tertiary)
                        Text("USB-A \(F.w(pa))")
                    }
                    Text("\(F.v(va)) · \(F.a(ia))").foregroundStyle(.tertiary)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }

            HStack(spacing: 14) {
                Bloco(titulo: "bateria", valor: F.soc(s))
                Bloco(titulo: "na bateria", valor: F.w(s.pBat))
                Bloco(titulo: s.portaSaida == "USB-A" ? "USB-A" : "USB-C", valor: "\(F.v(s.vUsbc)) · \(F.a(s.iUsbc))")
                if let e = s.eficiencia {
                    Bloco(titulo: "eficiência", valor: F.pct(e * 100))
                }
                Spacer(minLength: 0)
            }

            VStack(spacing: 7) {
                ProgressView(value: F.fracao(s), total: 1)
                    .tint(Visual.cor(s))
                HStack(spacing: 8) {
                    Label(context.attributes.nome, systemImage: "battery.100percent.bolt")
                    if s.energiaSessao >= 0.01,
                       s.estado == AdaptadorAtributos.alimentando || s.estado == AdaptadorAtributos.carregando {
                        Text("·").foregroundStyle(.tertiary)
                        Text(F.energia(s))
                    }
                    if s.ventoinha {
                        Text("·").foregroundStyle(.tertiary)
                        Image(systemName: "fan.fill")
                    }
                    Spacer(minLength: 6)
                    Restante(context: context)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }
}

// MARK: - Relógio (Smart Stack)

/// No alto, a % num anel e, ao lado, a potência e V e A da porta. Embaixo, na largura toda, os Wh da sessão e até quando vai.
/// Cada linha é um texto só, de tamanho fixo: se faltar largura, ela encolhe inteira em vez de cortar com "…".
private struct CartaoRelogio: View {
    let context: ActivityViewContext<AdaptadorAtributos>

    var body: some View {
        let s = context.state
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                anel(s)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 4) {
                        Image(systemName: Visual.icone(s)).foregroundStyle(Visual.cor(s))
                        Text(emUso ? F.w(s.pUsbc) : Visual.rotulo(s)).monospacedDigit()
                    }
                    .font(.system(size: emUso ? 18 : 15, weight: .semibold, design: .rounded))
                    Text(emUso ? "\(F.v(s.vUsbc)) · \(F.a(s.iUsbc))" : "bateria \(F.v(s.vBat))")
                        .font(.system(size: 13))
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
            }
            if let r = rodape(s) {
                Text(r)
                    .font(.system(size: 13, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .padding(.horizontal, 8)      // na altura não: ~61 pt de conteúdo já cabem centrados no cartão de 77 a 83 pt
    }

    private var emUso: Bool {
        context.state.estado == AdaptadorAtributos.alimentando || context.state.estado == AdaptadorAtributos.carregando
    }

    private func anel(_ s: EstadoLA) -> some View {
        ZStack {
            Circle().stroke(Visual.cor(s).opacity(0.28), lineWidth: 5)
            Circle()
                .trim(from: 0, to: F.fracao(s))
                .stroke(Visual.cor(s), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(F.soc(s))
                .font(.system(size: s.soc >= 99.5 ? 10.5 : 13, weight: .bold, design: .rounded))
                .monospacedDigit()
        }
        .frame(width: 42, height: 42)
    }

    /// "saíram 7,5 Wh · até 22:08", "+23,4 Wh · cheia 22:08", ou desde quando não chega nada.
    private func rodape(_ s: EstadoLA) -> String? {
        if context.isStale || s.estado == AdaptadorAtributos.semConexao { return "sem dados desde \(hora(s.atualizado))" }
        guard emUso else { return s.resumo }
        let carregando = s.estado == AdaptadorAtributos.carregando
        let energia = "\(carregando ? "+" : "saíram ")\(F.n(s.energiaSessao, 1)) Wh"
        if s.cheia { return "\(energia) · cheia" }
        guard Visual.mostraFim(s), let fim = s.fim else { return energia }
        return "\(energia) · \(carregando ? "cheia" : "até") \(hora(fim))"
    }

    private func hora(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
}

// MARK: - Utilitários

private struct Bloco: View {
    let titulo: String
    let valor: String
    var alinhamento: HorizontalAlignment = .leading

    var body: some View {
        VStack(alignment: alinhamento, spacing: 0) {
            Text(valor)
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
            Text(titulo)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

private enum Visual {
    static func cor(_ s: EstadoLA) -> Color {
        switch s.estado {
        case AdaptadorAtributos.alimentando: return s.socValida && s.soc <= 20 ? .red : .orange
        case AdaptadorAtributos.carregando:  return .green
        case AdaptadorAtributos.repouso:     return .indigo
        default:                             return .gray
        }
    }
    static func icone(_ s: EstadoLA) -> String {
        switch s.estado {
        case AdaptadorAtributos.alimentando: return "arrow.up.forward.circle.fill"
        case AdaptadorAtributos.carregando:  return s.cheia ? "checkmark.circle.fill" : "bolt.fill"
        case AdaptadorAtributos.repouso:     return "moon.zzz.fill"
        case AdaptadorAtributos.semConexao:  return "antenna.radiowaves.left.and.right.slash"
        default:                             return "pause.circle.fill"
        }
    }
    static func rotulo(_ s: EstadoLA) -> String {
        switch s.estado {
        case AdaptadorAtributos.alimentando: return "alimentando"
        case AdaptadorAtributos.carregando:  return s.cheia ? "bateria cheia" : "carregando"
        case AdaptadorAtributos.repouso:     return s.resumo != nil ? "terminou" : "em repouso"
        case AdaptadorAtributos.semConexao:  return "sem conexão"
        default:                             return s.resumo != nil ? "terminou" : "parado"
        }
    }
    static func rotuloFim(_ s: EstadoLA) -> String {
        s.estado == AdaptadorAtributos.carregando ? "enche" : "acaba"
    }
    static func mostraFim(_ s: EstadoLA) -> Bool {
        (s.estado == AdaptadorAtributos.alimentando || s.estado == AdaptadorAtributos.carregando)
            && s.fim != nil && !s.cheia
    }
}

/// Formatação própria da extensão (vírgula decimal, como no app).
private enum F {
    static func n(_ v: Double, _ casas: Int) -> String {
        String(format: "%.\(casas)f", v).replacingOccurrences(of: ".", with: ",")
    }
    static func w(_ x: Double) -> String { n(x, x >= 100 ? 0 : 1) + " W" }
    static func wCompacto(_ x: Double) -> String { n(x, x >= 10 ? 0 : 1) + "W" }
    static func v(_ x: Double) -> String { n(x, 1) + " V" }
    static func a(_ x: Double) -> String { n(x, 2) + " A" }
    static func pct(_ x: Double) -> String { n(x, 0) + "%" }
    static func soc(_ s: EstadoLA) -> String { s.socValida ? pct(s.soc) : "--" }
    static func fracao(_ s: EstadoLA) -> Double { s.socValida ? min(max(s.soc / 100, 0), 1) : 0 }
    static func wh(_ x: Double) -> String { n(x, x >= 10 ? 1 : 2) + " Wh" }
    static func energia(_ s: EstadoLA) -> String {
        let wh = wh(s.energiaSessao)
        return s.estado == AdaptadorAtributos.carregando ? "\(wh) recebidos" : "\(wh) entregues"
    }
}
