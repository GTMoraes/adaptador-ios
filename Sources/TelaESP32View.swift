import SwiftUI

/// Ajustes › Tela do ESP32: telas do revezamento, tempo, brilho, texto e teste da tela.
struct TelaESP32View: View {
    @EnvironmentObject var conv: Conversor
    // o ESP32 confirma pela telemetria (1 vez por segundo); até lá, vale o que foi tocado
    @State private var telasPendentes: (telas: Int, ciclo: Int, ate: Date)?
    @State private var brilhoPendente: (valor: Int, ate: Date)?
    @State private var partidaPendente: (valor: Int, ate: Date)?

    static let brilhos = [0x10, 0x50, 0xAF, 0xFF]

    private var v7: Bool { conv.tel?.telas != nil }

    private var telas: Int {
        if let p = telasPendentes, p.ate > Date() { return p.telas }
        return conv.tel?.telas ?? 1
    }
    private var ciclo: Int {
        if let p = telasPendentes, p.ate > Date() { return p.ciclo }
        return conv.tel?.cicloS ?? 4
    }
    private var nivelBrilho: Int {
        var b = conv.tel?.brilho ?? 0xAF
        if let p = brilhoPendente, p.ate > Date() { b = p.valor }
        let dist = Self.brilhos.map { abs($0 - b) }
        return dist.firstIndex(of: dist.min() ?? 0) ?? 2
    }
    private var partida: Int {
        if let p = partidaPendente, p.ate > Date() { return p.valor }
        return conv.tel?.partida10s ?? 6
    }

    private func muda(telas t: Int? = nil, ciclo c: Int? = nil) {
        let nt = t ?? telas, nc = c ?? ciclo
        telasPendentes = (telas: nt, ciclo: nc, ate: Date().addingTimeInterval(4))
        conv.definirTelas(nt, ciclo: nc)
    }

    private func marca(_ bit: Int) -> Binding<Bool> {
        Binding(get: { telas & bit != 0 },
                set: { muda(telas: $0 ? (telas | bit) : (telas & ~bit)) })
    }

    var body: some View {
        Form {
            if v7 {
                revezamento
                brilho
                texto
            } else {
                modoAntigo
            }
            avisos
            teste
        }
        .navigationTitle("Tela do ESP32")
    }

    private var revezamento: some View {
        Section {
            Toggle("Painel", isOn: marca(0x01))
            Toggle("Gráfico", isOn: marca(0x02))
            Toggle("Energia", isOn: marca(0x04))
            Toggle("USB-C", isOn: marca(0x08))
            Toggle("Texto personalizado", isOn: marca(0x10))
            if (telas & 0x1F).nonzeroBitCount > 1 {
                Stepper(value: Binding(get: { ciclo }, set: { muda(ciclo: $0) }), in: 1...60) {
                    Text("Cada tela: \(ciclo) s")
                }
            }
        } header: {
            Text("Durante carga ou descarga")
        } footer: {
            Text(rodapeRevezamento)
        }
        .disabled(conv.tel == nil)
    }

    private var rodapeRevezamento: String {
        var s = "Painel: potência, %, tempo restante e energia desta carga (no fim, o resumo por 1 min). "
        s += "Gráfico: potência do último minuto. Energia: Wh e mAh desta carga. USB-C: tensão, corrente e potência. "
        s += "Com mais de uma marcada, elas se revezam. Nenhuma: a tela fica apagada."
        if telas & 0x10 != 0 && (conv.tel?.textoCRC ?? 0) == 0 { s += " Sem texto gravado, o texto é pulado." }
        return s
    }

    private var brilho: some View {
        Section("Brilho") {
            Picker("Brilho", selection: Binding(
                get: { nivelBrilho },
                set: { (i: Int) in
                    let v = Self.brilhos[i]
                    brilhoPendente = (valor: v, ate: Date().addingTimeInterval(4))
                    conv.definirBrilho(v)
                })) {
                Text("Baixo").tag(0)
                Text("Médio").tag(1)
                Text("Alto").tag(2)
                Text("Máximo").tag(3)
            }
            .pickerStyle(.segmented)
        }
        .disabled(conv.tel == nil)
    }

    private var texto: some View {
        Section {
            NavigationLink {
                TextoOLEDView()
            } label: {
                LabeledContent("Texto personalizado", value: statusTexto)
            }
            Picker("Ao encaixar a bateria", selection: Binding(
                get: { partida },
                set: { (v: Int) in
                    partidaPendente = (valor: v, ate: Date().addingTimeInterval(4))
                    conv.definirPartida(v)
                })) {
                Text("Não mostrar").tag(0)
                Text("10 s").tag(1)
                Text("30 s").tag(3)
                Text("1 min").tag(6)
                Text("2 min").tag(12)
                Text("5 min").tag(30)
            }
            .disabled(conv.tel == nil)
            Button {
                conv.enviar(.oledMostrarTexto)
            } label: {
                Label("Mostrar na telinha agora (20 s)", systemImage: "eye")
            }
            .disabled((conv.tel?.textoCRC ?? 0) == 0)
        } header: {
            Text("Texto")
        } footer: {
            Text("Aparece quando a bateria é encaixada (o ESP32 liga do zero), parado ou rolando, pelo tempo escolhido. "
                 + "Também pode entrar no revezamento acima.")
        }
    }

    private var statusTexto: String {
        guard let crc = conv.tel?.textoCRC else { return "" }
        if crc == 0 { return "Nenhum" }
        let cfg = ConfigTextoOLED.carregar()
        return !cfg.vazio && Int(DesenhoOLED.desenhar(cfg).crc) == crc ? "Na telinha" : "Outro na telinha"
    }

    /// ESP32 v5.2 e v6: quatro opções fixas.
    private var modoAntigo: some View {
        Section {
            Picker("Mostrar", selection: Binding(
                get: { conv.tel?.oledModo ?? 1 },
                set: { conv.definirOled($0) })) {
                Text("Nada").tag(0)
                Text("Painel").tag(1)
                Text("Gráfico").tag(2)
                Text("Alternando").tag(3)
            }
            .disabled(conv.tel?.oledModo == nil)
            NavigationLink("Texto personalizado") { TextoOLEDView() }
        } header: {
            Text("Durante carga ou descarga")
        } footer: {
            Text("Atualize o ESP32 para a v7 (Ajustes › Atualizar o ESP32 por Wi-Fi) para escolher as telas, "
                 + "o tempo de cada uma, o brilho e o texto.")
        }
    }

    private var avisos: some View {
        Section {
            Toggle(isOn: Binding(
                get: { conv.tel?.oledAvisos ?? true },
                set: { conv.enviar($0 ? .oledAvisosLiga : .oledAvisosDesl) })) {
                VStack(alignment: .leading) {
                    Text("Avisos de manutenção")
                    Text("Atualização por Wi-Fi, modo SWD, telinha travada e toques do botão")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(conv.tel?.oledAvisos == nil)
        }
    }

    @ViewBuilder
    private var teste: some View {
        if let r = conv.tel?.oledResponde {
            Section {
                Label(r ? "A tela respondeu ao ESP32" : "A tela não respondeu ao ESP32",
                      systemImage: r ? "checkmark.circle" : "exclamationmark.triangle")
                    .foregroundStyle(r ? Color.green : Color.orange)
                Button { conv.enviar(.oledTeste) } label: {
                    Label("Testar a tela (tudo aceso por 15 s)", systemImage: "rectangle.inset.filled")
                }
            } header: {
                Text("Teste")
            }
        }
    }
}

/// Editor do texto, com a prévia no pixel exato.
struct TextoOLEDView: View {
    @EnvironmentObject var conv: Conversor
    @State private var cfg = ConfigTextoOLED.carregar()
    @State private var confirmarApagar = false

    var body: some View {
        let img = DesenhoOLED.desenhar(cfg)
        Form {
            Section {
                PreviaOLED(img: img)
                    .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
                ForEach(img.avisos, id: \.self) { a in
                    Label(a, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            } footer: {
                Text("Prévia no pixel exato: 72 × 40 pixels, como na telinha.")
            }

            Section {
                TextEditor(text: $cfg.texto)
                    .frame(minHeight: 88)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            } header: {
                Text("Texto")
            } footer: {
                Text("Cada linha aqui é uma linha na telinha. Acentos e ç funcionam; emojis não.")
            }

            Section("Aparência") {
                Picker("Fonte", selection: $cfg.fonte) {
                    ForEach(FonteOLED.todas) { f in
                        Text(f.nome).tag(f.id)
                    }
                }
                Picker("Alinhamento", selection: $cfg.alinhamento) {
                    Text("Esquerda").tag(0)
                    Text("Centro").tag(1)
                    Text("Direita").tag(2)
                }
                .pickerStyle(.segmented)
                Stepper("Espaço entre linhas: \(cfg.espacamento) px", value: $cfg.espacamento, in: 0...8)
                Toggle("Inverter (fundo aceso)", isOn: $cfg.inverter)
            }

            Section {
                Picker("Movimento", selection: $cfg.efeito) {
                    Text("Parado").tag(0)
                    Text("Rolar ←").tag(1)
                    Text("Rolar ↑").tag(2)
                }
                .pickerStyle(.segmented)
                if cfg.efeito != 0 {
                    VStack(alignment: .leading) {
                        Text("Velocidade: \(cfg.velocidade) pixels por segundo")
                        Slider(value: Binding(get: { Double(cfg.velocidade) },
                                              set: { cfg.velocidade = Int($0.rounded()) }),
                               in: 5...60, step: 1)
                    }
                }
            } header: {
                Text("Movimento")
            } footer: {
                Text("Rolar ←: tudo anda para a esquerda e recomeça, como um letreiro. "
                     + "Rolar ↑: as linhas sobem, como créditos de filme.")
            }

            Section {
                Button {
                    conv.enviarTexto(img)
                } label: {
                    if let p = conv.progressoTexto {
                        HStack {
                            Text("Enviando…")
                            Spacer()
                            ProgressView(value: p).frame(width: 110)
                        }
                    } else {
                        Label("Enviar para a telinha", systemImage: "paperplane")
                    }
                }
                .disabled(conv.tel?.textoCRC == nil || conv.progressoTexto != nil || cfg.vazio)
                status(img)
                Button {
                    conv.enviar(.oledMostrarTexto)
                } label: {
                    Label("Mostrar na telinha agora (20 s)", systemImage: "eye")
                }
                .disabled((conv.tel?.textoCRC ?? 0) == 0)
                Button(role: .destructive) {
                    confirmarApagar = true
                } label: {
                    Label("Apagar o texto da telinha", systemImage: "trash")
                }
                .disabled((conv.tel?.textoCRC ?? 0) == 0)
                .confirmationDialog("Apagar o texto guardado no ESP32?", isPresented: $confirmarApagar,
                                    titleVisibility: .visible) {
                    Button("Apagar", role: .destructive) { conv.apagarTexto() }
                }
            } header: {
                Text("Telinha")
            } footer: {
                Text("Depois de enviado, ele aparece na telinha por 20 s. Ocupa \(img.bits.count) de \(ImagemOLED.maxBytes) bytes. Quando ele aparece fica em Ajustes › Tela do ESP32.")
            }
        }
        .navigationTitle("Texto da telinha")
        .onChange(of: cfg) { _, novo in novo.salvar() }
    }

    @ViewBuilder
    private func status(_ img: ImagemOLED) -> some View {
        if let crc = conv.tel?.textoCRC {
            if crc == 0 {
                Label("A telinha não tem texto", systemImage: "circle.dashed")
                    .foregroundStyle(.secondary)
            } else if crc == Int(img.crc) && !cfg.vazio {
                Label("A telinha está com este texto", systemImage: "checkmark.circle")
                    .foregroundStyle(.green)
            } else {
                Label("A telinha está com outro texto", systemImage: "arrow.triangle.2.circlepath")
                    .foregroundStyle(.orange)
            }
        } else {
            Text(conv.tel == nil ? "Sem conexão com o conversor." : "Precisa do ESP32 v7 (atualize por Wi-Fi).")
                .foregroundStyle(.secondary)
        }
    }
}

/// A telinha em tamanho grande: pixels acesos em branco sobre preto, rolando como no ESP32.
struct PreviaOLED: View {
    let img: ImagemOLED
    @State private var inicio = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: img.modo == 0)) { ctx in
            Canvas { g, tam in
                let d = img.deslocamento(ctx.date.timeIntervalSince(inicio))
                let p = tam.width / CGFloat(ImagemOLED.largura)
                let lado = max(1, p * 0.86)
                var caminho = Path()
                for y in 0..<ImagemOLED.altura {
                    for x in 0..<ImagemOLED.largura where img.naTela(x, y, d.x, d.y) {
                        caminho.addRect(CGRect(x: CGFloat(x) * p, y: CGFloat(y) * p, width: lado, height: lado))
                    }
                }
                g.fill(caminho, with: .color(.white))
            }
        }
        .aspectRatio(CGFloat(ImagemOLED.largura) / CGFloat(ImagemOLED.altura), contentMode: .fit)
        .padding(10)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 10))
        .onChange(of: img) { _, _ in inicio = Date() }
    }
}
