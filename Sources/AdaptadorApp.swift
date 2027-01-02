import SwiftUI
import UIKit

@main
struct AdaptadorApp: App {
    @UIApplicationDelegateAdaptor(Delegado.self) private var delegado
    @StateObject private var conv = Conversor.shared
    @StateObject private var ativ = AtividadeAoVivo.shared

    // Antes de qualquer tela: acordado pelo relógio, o app roda sem tela nenhuma.
    init() { PonteRelogio.shared.ligar() }

    var body: some Scene {
        WindowGroup {
            RaizView()
                .environmentObject(conv)
                .environmentObject(ativ)
                .preferredColorScheme(.dark)
        }
    }
}

/// 1.3: o iOS também abre o app em segundo plano, sem tela: quando o adaptador aparece no Bluetooth e quando a Apple começa
/// a Live Activity. Quem atende os dois tem de existir já aqui; esperar a tela seria esperar você abrir o app.
final class Delegado: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        MainActor.assumeIsolated {
            _ = Conversor.shared
            AtividadeAoVivo.shared.observa()
        }
        return true
    }
}

struct RaizView: View {
    @EnvironmentObject var conv: Conversor
    @Environment(\.scenePhase) private var fase
    @State private var avisoAtualizacao: String?

    var body: some View {
        abas
            .safeAreaInset(edge: .top, spacing: 0) { FaixaAtualizacao() }
            // o toque no aviso do Bark abre adaptador://atualizar
            .onOpenURL { url in _ = Atualizacao.shared.abriu(url) }
            .onAppear { ligarAtualizacao() }
            .onChange(of: fase) { _, nova in
                AtividadeAoVivo.shared.appFicouAtivo(nova == .active)
                if nova == .active { conv.voltouAoApp() }
                Atualizacao.shared.faseMudou(nova)
            }
            .task {
                AtividadeAoVivo.shared.appFicouAtivo(fase == .active)
                if fase == .active { conv.voltouAoApp() }
                conv.pedirPermissoes()
            }
            .alert("Atualização", isPresented: mostrarAviso) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(avisoAtualizacao ?? "")
            }
    }

    private var abas: some View {
        TabView {
            PainelView()
                .tabItem { Label("Painel", systemImage: "gauge.medium") }
            HistoricoView()
                .tabItem { Label("Histórico", systemImage: "clock.arrow.circlepath") }
            CapacidadeView()
                .tabItem { Label("Capacidade", systemImage: "battery.100percent") }
            AjustesView()
                .tabItem { Label("Ajustes", systemImage: "gearshape") }
        }
    }

    private var mostrarAviso: Binding<Bool> {
        Binding(get: { avisoAtualizacao != nil }, set: { if !$0 { avisoAtualizacao = nil } })
    }

    private func ligarAtualizacao() {
        Atualizacao.shared.avisar = { avisoAtualizacao = $0 }
        Atualizacao.shared.ocupado = { Conversor.shared.ocupado }
        Atualizacao.shared.lembrete = "Depois abra o Adaptador de novo, para ele voltar a ouvir o Bluetooth."
        Task { await Atualizacao.shared.procurar() }
    }
}

// MARK: - Peças reaproveitadas pelas telas

struct Cartao<Conteudo: View>: View {
    let titulo: String
    let icone: String
    @ViewBuilder var conteudo: Conteudo

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(titulo, systemImage: icone)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            conteudo
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(.secondarySystemBackground)))
    }
}

struct Linha: View {
    let rotulo: String
    let valor: String

    var body: some View {
        HStack {
            Text(rotulo).foregroundStyle(.secondary)
            Spacer()
            Text(valor).monospacedDigit()
        }
        .font(.callout)
    }
}

struct Grandeza: View {
    let valor: String
    let rotulo: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(valor)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(rotulo).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Selo: View {
    let texto: String
    let icone: String
    let cor: Color

    var body: some View {
        Label(texto, systemImage: icone)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(cor.opacity(0.18)))
            .foregroundStyle(cor)
    }
}

/// Faixa com o estado da conexão e a idade do último pacote.
struct FaixaConexao: View {
    @EnvironmentObject var conv: Conversor
    @ObservedObject private var relogio = PonteRelogio.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            HStack(spacing: 8) {
                Circle().fill(cor).frame(width: 9, height: 9)
                Text(texto(agora: ctx.date)).font(.footnote)
                Spacer()
            }
            .foregroundStyle(.secondary)
        }
    }

    private var cor: Color {
        if conv.dormindo && conv.conexao != .conectado { return .indigo }
        switch conv.conexao {
        case .conectado: return (conv.tel?.dadosFrescos ?? false) ? .green : .yellow
        case .internet: return conv.statusRemoto == "offline" ? .orange : .teal
        case .conectando, .procurando: return .yellow
        case .bluetoothDesligado: return .red
        }
    }

    private func texto(agora: Date) -> String {
        if conv.dormindo && conv.conexao != .conectado {
            var s = "Conversor em repouso profundo · aperte o botão dele para acordar"
            if let t = conv.tel, t.ultimoSonoSoRelogio, let d = t.sonoDuracaoS {
                s += " (pode levar até \(AjustesView.duracao(d)))"
            }
            if let u = conv.ultimoPacote { s += " · dados de \(u.formatted(date: .omitted, time: .shortened))" }
            return s
        }
        var s = conv.conexao.rotulo
        if relogio.relogioNoBluetooth && conv.conexao != .conectado { s = "O relógio está ligado no adaptador" }
        if conv.conexao == .internet {
            if conv.statusRemoto == "offline" { return s + " · o adaptador saiu da internet (últimos números)" }
            if let u = conv.ultimoPacote { s += " · há \(Int(agora.timeIntervalSince(u)))s" }
            return s
        }
        if conv.conexao == .conectado, let t = conv.tel {
            if t.modoSWD { s += " · modo SWD (sem dados do U2)" }
            else if !t.dadosFrescos { s += " · sem dados do U2" }
            else if let u = conv.ultimoPacote {
                s += " · há \(Int(agora.timeIntervalSince(u)))s"
            }
        }
        return s
    }
}
