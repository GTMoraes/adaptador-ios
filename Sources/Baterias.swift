import SwiftUI
import Foundation

// Perfis de bateria: cada bateria tem a sua capacidade (nominal ou medida) e, com o uso, a sua
// resistência interna. O ESP32 v8 recebe a tabela e, em "Detectar sozinho", escolhe a bateria
// encaixada pela resistência (medida nos degraus de corrente) e, depois de uns 15% de uso, pela
// capacidade estimada (tensão em repouso × carga que passou).

/// Uma descarga completa (cheia até o corte) que entrou na capacidade aprendida.
struct MedidaCapacidade: Codable, Equatable {
    var id: String
    var wh: Double
    var data: Date
}

struct PerfilBateria: Codable, Identifiable, Equatable {
    var id: Int
    var nome: String
    var nominalAh: Double
    /// Capacidade medida num teste (Wh); nil = usa a nominal.
    var medidaWh: Double? = nil
    /// Resistência interna aprendida (mΩ), para reconhecer a bateria.
    var rMohm: Int? = nil
    /// Descargas completas que formam a média (as últimas 5); medidaWh = a média delas.
    var aprendidas: [MedidaCapacidade]? = nil

    var capacidadeWh: Double { medidaWh ?? nominalAh * Conversor.tensaoNominal }

    /// "4 Ah", "2,5 Ah" (sem o ",0").
    static func nomeAh(_ ah: Double) -> String {
        ah == ah.rounded() ? "\(Int(ah)) Ah" : "\(Fmt.n(ah, 1)) Ah"
    }
    /// O que o ESP32 usa para comparar: a aprendida ou um palpite pelo tamanho
    /// (4 Ah ≈ 65 mΩ, medido em 30/11; 2 Ah ≈ 130 mΩ).
    var rGuia: Int { rMohm ?? Int((260 / max(0.5, nominalAh)).rounded()) }
}

/// Menu do Painel: escolher a bateria encaixada ou deixar detectar.
struct SeletorBateria: View {
    @EnvironmentObject var conv: Conversor
    @State private var editar = false

    var body: some View {
        Menu {
            Picker("Bateria", selection: Binding(
                get: { conv.perfilFixo ?? -1 },
                set: { (v: Int) in conv.perfilFixo = v < 0 ? nil : v })) {
                Label("Detectar sozinho", systemImage: "wand.and.stars").tag(-1)
                ForEach(conv.perfis) { p in
                    Text("\(p.nome) · \(Fmt.wh(p.capacidadeWh))").tag(p.id)
                }
            }
            if conv.perfilFixo == nil, let t = conv.tel, t.esp32v8, !t.perfilConfirmado {
                Text(t.proprioW == nil ? "Confirma quando um aparelho ou o carregador puxar 1 A ou mais"
                                       : "Confirma quando passar 1 A ou mais, ou depois de uns 25% de uso")
            }
            Button {
                editar = true
            } label: {
                Label("Editar baterias…", systemImage: "pencil")
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "battery.75percent")
                Text(rotulo)
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.thinMaterial, in: Capsule())
        }
        .sheet(isPresented: $editar) {
            NavigationStack {
                BateriasView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("OK") { editar = false } }
                    }
            }
            .environmentObject(conv)
        }
    }

    private var rotulo: String {
        let nome = conv.perfilEmUso?.nome ?? "Bateria"
        guard conv.perfilFixo == nil else { return nome }
        guard let t = conv.tel, t.esp32v8 else { return nome }
        return t.perfilConfirmado ? "\(nome) · detectada" : "\(nome) · a confirmar"
    }
}

/// Lista de baterias (Ajustes › Baterias e o "Editar baterias…" do Painel).
struct BateriasView: View {
    @EnvironmentObject var conv: Conversor
    @State private var editando: PerfilBateria?

    var body: some View {
        Form {
            if let t = conv.tel, t.esp32v8 {
                Section {
                    LabeledContent("Em uso", value: emUso(t))
                    if let r = t.rMohm {
                        LabeledContent("Resistência medida", value: "≈ \(r) mΩ (\(t.rAmostras) medidas)")
                    }
                    if let c = t.capEstAh {
                        LabeledContent("Capacidade estimada", value: "≈ \(Fmt.n(c, 1)) Ah")
                        if !conv.perfis.contains(where: { abs(log(c / $0.nominalAh)) < 0.3 }) {
                            Button {
                                editando = PerfilBateria(id: conv.proximoIdPerfil(),
                                                         nome: PerfilBateria.nomeAh((c * 2).rounded() / 2),
                                                         nominalAh: (c * 2).rounded() / 2)
                            } label: {
                                Label("Criar bateria com ≈ \(Fmt.n(c, 1)) Ah", systemImage: "plus.circle")
                            }
                        }
                    }
                } header: {
                    Text("Encaixada agora")
                } footer: {
                    Text("A resistência sai das mudanças de carga (ligar ou tirar um aparelho). A capacidade estimada "
                         + "aparece depois de uns \(t.proprioW == nil ? 15 : 25)% de uso, comparando a tensão da bateria com a "
                         + "carga que passou.")
                }
            }

            Section {
                Picker("Escolha", selection: Binding(
                    get: { conv.perfilFixo ?? -1 },
                    set: { (v: Int) in conv.perfilFixo = v < 0 ? nil : v })) {
                    Text("Detectar sozinho").tag(-1)
                    ForEach(conv.perfis) { p in Text(p.nome).tag(p.id) }
                }
                ForEach(conv.perfis) { p in
                    Button {
                        editando = p
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.nome).foregroundStyle(.primary)
                            Text(detalhe(p)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { idx in conv.perfis.remove(atOffsets: idx) }
                Button {
                    editando = PerfilBateria(id: conv.proximoIdPerfil(), nome: "", nominalAh: 2)
                } label: {
                    Label("Adicionar bateria", systemImage: "plus")
                }
                .disabled(conv.perfis.count >= 8)
                Toggle(isOn: $conv.aprenderCapacidade) {
                    VStack(alignment: .leading) {
                        Text("Aprender a capacidade sozinha")
                        Text("Cada descarga da bateria cheia até o conversor cortar entra na média das últimas 5")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Baterias")
            } footer: {
                Text("Detectar sozinho precisa do ESP32 v8. Ele começa pela última bateria usada e troca quando a medida "
                     + "não bate. Ele aprende a resistência de cada bateria quando você escolhe ela à mão, e fica "
                     + "mais certeiro com o tempo. Até 8 baterias.")
            }
        }
        .navigationTitle("Baterias")
        .sheet(item: $editando) { p in
            NavigationStack {
                EditarBateriaView(perfil: p) { novo in
                    if let i = conv.perfis.firstIndex(where: { $0.id == novo.id }) { conv.perfis[i] = novo }
                    else { conv.perfis.append(novo) }
                }
            }
        }
    }

    private func emUso(_ t: Telemetria) -> String {
        let nome = conv.perfilEmUso?.nome ?? "—"
        if conv.perfilFixo != nil { return "\(nome) (escolhida)" }
        if t.perfilConfirmado { return "\(nome) (detectada)" }
        return "\(nome) (a confirmar: falta passar 1 A\(t.proprioW == nil ? " ou mais" : ", ou 25% de uso"))"
    }

    private func detalhe(_ p: PerfilBateria) -> String {
        var s = "\(Fmt.n(p.nominalAh, 1)) Ah"
        if let m = p.medidaWh {
            s += " · medida \(Fmt.wh(m))"
            if let n = p.aprendidas?.count, n > 1 { s += " (média de \(n))" }
        } else { s += " · \(Fmt.wh(p.capacidadeWh)) nominais" }
        if let r = p.rMohm { s += " · \(r) mΩ" }
        return s
    }
}

struct EditarBateriaView: View {
    @Environment(\.dismiss) private var dismiss
    @State var perfil: PerfilBateria
    let salvar: (PerfilBateria) -> Void

    init(perfil: PerfilBateria, salvar: @escaping (PerfilBateria) -> Void) {
        _perfil = State(initialValue: perfil)
        self.salvar = salvar
    }

    var body: some View {
        Form {
            Section {
                TextField("Nome (ex.: 2 Ah de 2022)", text: $perfil.nome)
                Stepper(value: $perfil.nominalAh, in: 0.5...12, step: 0.5) {
                    Text("Nominal: \(Fmt.n(perfil.nominalAh, 1)) Ah")
                }
            }
            Section {
                Toggle("Usar a capacidade medida", isOn: Binding(
                    get: { perfil.medidaWh != nil },
                    set: { (v: Bool) in perfil.medidaWh = v ? (perfil.medidaWh ?? perfil.nominalAh * Conversor.tensaoNominal) : nil }))
                if let m = perfil.medidaWh {
                    Stepper(value: Binding(get: { m }, set: { (v: Double) in perfil.medidaWh = v }), in: 5...300, step: 0.5) {
                        Text("Medida: \(Fmt.wh(m))")
                    }
                }
            } footer: {
                Text("A medida vem do teste de capacidade (aba Capacidade › \"Usar como capacidade de…\").")
            }
            if let r = perfil.rMohm {
                Section {
                    LabeledContent("Resistência aprendida", value: "\(r) mΩ")
                    Button("Esquecer (aprende de novo)", role: .destructive) { perfil.rMohm = nil }
                }
            }
        }
        .navigationTitle(perfil.nome.isEmpty ? "Nova bateria" : perfil.nome)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Salvar") {
                    if perfil.nome.trimmingCharacters(in: .whitespaces).isEmpty {
                        perfil.nome = PerfilBateria.nomeAh(perfil.nominalAh)
                    }
                    salvar(perfil)
                    dismiss()
                }
            }
        }
    }
}
