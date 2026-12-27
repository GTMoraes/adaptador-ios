import SwiftUI
import UniformTypeIdentifiers

/// Traz para um app recém-instalado o que estava no antigo: a chave, o histórico (CSV) e as baterias.
struct AppNovoView: View {
    @EnvironmentObject var conv: Conversor
    @ObservedObject private var hist = Historico.shared
    @AppStorage("appNovoPronto") private var pronto = false
    @Environment(\.dismiss) private var fechar

    @State private var chaveHex = Chaveiro.chaveAdaptadorHex
    @State private var avisoChave: String?
    @State private var chaveCerta: Bool?
    @State private var conferindo = false
    @State private var escolhendo = false
    @State private var avisoHist: String?
    @State private var histFalhou = false
    @State private var avisoBat: String?

    var body: some View {
        Form {
            chave
            historico
            baterias
            Section {
                Button("Está tudo aqui") {
                    pronto = true
                    fechar()
                }
            } footer: {
                Text("Tira o lembrete do Painel. Esta tela continua em Ajustes. Avisos, Atividade ao Vivo e resultados de "
                     + "capacidade não têm como vir do app antigo: refaça à mão.")
            }
        }
        .navigationTitle("Trazer do app antigo")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $escolhendo, allowedContentTypes: [.commaSeparatedText, .plainText, .text]) { importar($0) }
    }

    // MARK: chave

    private var chave: some View {
        Section {
            Linha(rotulo: "Chave aqui", valor: chaveHex.map { String($0.prefix(8)) + "…" } ?? "nenhuma")
            Button {
                avisoChave = conv.colarChave()
                chaveCerta = nil
                chaveHex = Chaveiro.chaveAdaptadorHex
                if chaveHex != nil { conferir() }
            } label: {
                Label(chaveHex == nil ? "Colar a chave" : "Colar outra chave", systemImage: "doc.on.clipboard")
            }
            if chaveHex != nil {
                Button { conferir() } label: {
                    HStack {
                        Label("Conferir com o servidor", systemImage: "checkmark.shield")
                        Spacer()
                        if conferindo { ProgressView() }
                    }
                }
                .disabled(conferindo)
            }
            if let a = avisoChave {
                Text(a).font(.caption).foregroundStyle(corDaChave)
            }
        } header: {
            Text("1. Chave do adaptador")
        } footer: {
            Text("Copie no app antigo, em Ajustes › Nome, Wi-Fi e internet › Copiar a chave. Sem ela, longe do adaptador o app "
                 + "só mostra os números: não liga nem desliga nada, e a Atividade ao Vivo não atualiza pela internet.")
        }
    }

    private var corDaChave: Color {
        guard let certa = chaveCerta else { return .secondary }
        return certa ? .green : .orange
    }

    private func conferir() {
        conferindo = true
        Task {
            let r = await conv.conferirChave()
            conferindo = false
            chaveCerta = r.certa
            avisoChave = r.texto
        }
    }

    // MARK: histórico

    private var historico: some View {
        Section {
            Linha(rotulo: "Registros aqui", valor: "\(hist.registros.count)")
            if !hist.semData.isEmpty {
                Linha(rotulo: "Cargas e descargas sem data", valor: "\(hist.semData.count)")
            }
            if conv.completandoHistorico {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Baixando do servidor…").foregroundStyle(.secondary)
                }
            }
            Button { escolhendo = true } label: {
                Label("Escolher o CSV do histórico", systemImage: "tray.and.arrow.down")
            }
            if let a = avisoHist {
                Text(a).font(.caption).foregroundStyle(histFalhou ? Color.orange : .green)
            }
        } header: {
            Text("2. Histórico")
        } footer: {
            Text("O servidor manda os registros sozinho, mas sem a data dos períodos antigos. O CSV traz as datas e o que o "
                 + "servidor não tem. No app antigo: aba Histórico › botão de compartilhar › Salvar em Arquivos.")
        }
    }

    private func importar(_ escolha: Result<URL, Error>) {
        histFalhou = true
        guard case .success(let url) = escolha else { avisoHist = "Não consegui abrir o arquivo."; return }
        let liberado = url.startAccessingSecurityScopedResource()
        defer { if liberado { url.stopAccessingSecurityScopedResource() } }
        guard let d = try? Data(contentsOf: url) else { avisoHist = "Não consegui ler o arquivo."; return }
        do {
            let r = try hist.importar(csv: String(decoding: d, as: UTF8.self))
            histFalhou = false
            var t = "\(r.lidos) registros lidos, \(r.novos) que faltavam"
            if let a = r.de, let b = r.ate {
                t += ", de \(a.formatted(date: .numeric, time: .omitted)) a \(b.formatted(date: .numeric, time: .omitted))"
            }
            t += "."
            if r.comData < r.lidos { t += " \(r.lidos - r.comData) sem data no arquivo." }
            if r.ruins > 0 { t += " \(r.ruins) linhas não deram para ler." }
            avisoHist = t
        } catch {
            avisoHist = (error as? Historico.FalhaImportacao)?.texto ?? error.localizedDescription
        }
    }

    // MARK: baterias

    private var baterias: some View {
        Section {
            if conv.perfisProntos {
                ForEach(conv.perfis) { p in
                    Linha(rotulo: p.nome, valor: Fmt.n(p.nominalAh, 1) + " Ah · " + Fmt.wh(p.capacidadeWh))
                }
            } else {
                Text("Ainda não vieram. Enquanto isso, o adaptador continua com a lista dele.").foregroundStyle(.secondary)
                Button {
                    Task { avisoBat = await conv.trazBaterias() }
                } label: {
                    HStack {
                        Label("Trazer do adaptador", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if conv.trazendoBaterias { ProgressView() }
                    }
                }
                .disabled(conv.trazendoBaterias)
            }
            NavigationLink("Conferir e editar") { BateriasView() }
            if let a = avisoBat { Text(a).font(.caption).foregroundStyle(.orange) }
        } header: {
            Text("3. Baterias")
        } footer: {
            Text("O adaptador só guarda o nome: os Ah saem dele (\"4 Ah\") e a capacidade medida volta com o histórico, das "
                 + "descargas completas.")
        }
    }
}

/// Lembrete no Painel de um app recém-instalado.
struct CartaoAppNovo: View {
    @EnvironmentObject var conv: Conversor
    @AppStorage("appNovoPronto") private var pronto = false

    var body: some View {
        if !pronto {
            NavigationLink {
                AppNovoView()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "tray.and.arrow.down.fill").font(.title3).foregroundStyle(Tema.acento)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Traga os dados do app antigo").font(.subheadline.weight(.semibold))
                        Text("A chave, as datas do histórico e as baterias.").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color(.secondarySystemBackground)))
            }
            .buttonStyle(.plain)
        }
    }
}
