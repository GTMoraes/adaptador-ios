import Foundation
import CoreBluetooth
import UserNotifications
import UIKit

enum Conexao: Equatable {
    case bluetoothDesligado
    case procurando
    case conectando
    case conectado

    var rotulo: String {
        switch self {
        case .bluetoothDesligado: return "Bluetooth desligado"
        case .procurando:         return "Procurando o conversor…"
        case .conectando:         return "Conectando…"
        case .conectado:          return "Conectado"
        }
    }
}

/// Comandos (1 byte na característica a1d50003). Ver FASE2.md.
enum Comando: UInt8 {
    case alternarTela = 0x01
    case ligarTela    = 0x02
    case apagarTela   = 0x03
    case zerarEnergia = 0x04
    case bateriaCheia = 0x05
    case reiniciarU2  = 0x06   // pulso no NRST do U2 (a telinha)
    case modoAtualizacao = 0x20 // o ESP32 reinicia com Wi-Fi próprio por 5 min (sem Bluetooth)
    case oledNada      = 0x30   // OLED do ESP32 (v5.2): o que mostrar durante carga ou descarga
    case oledPainel    = 0x31
    case oledGrafico   = 0x32
    case oledAlternando = 0x33
    case oledTeste     = 0x34   // v6.1: tela toda acesa por 15 s, para ver se o OLED funciona
    case oledAvisosDesl = 0x38
    case oledAvisosLiga = 0x39
    case modoSWDLiga  = 0x10
    case modoSWDDesl  = 0x11
}

/// Teste de capacidade em andamento: soma a energia que sai da bateria,
/// da carga completa até o conversor desligar.
struct TesteCapacidade: Codable, Equatable {
    var inicio: Date
    var nome: String
    var nominalAh: Double
    var socInicial: Double
    var vInicial: Double
    var cheiaNoInicio: Bool
    var wh: Double = 0
    var mah: Double = 0
    var segundosDescarregando: Double = 0
    var ultimoContadorWh: Double?
    var ultimoContadorMah: Double?
    var ultimoV: Double
    var menorVComCarga: Double
    var ultimaAtualizacao: Date

    var duracao: TimeInterval { ultimaAtualizacao.timeIntervalSince(inicio) }
    var potenciaMedia: Double { segundosDescarregando > 0 ? wh * 3600 / segundosDescarregando : 0 }
}

struct ResultadoCapacidade: Codable, Identifiable, Equatable {
    var id = UUID()
    var data: Date
    var nome: String
    var nominalAh: Double
    var wh: Double
    var mah: Double
    var duracao: TimeInterval
    var potenciaMedia: Double
    var socInicial: Double
    var cheiaNoInicio: Bool
    var vFinal: Double
    var motivo: String

    /// Capacidade medida em relação à nominal (pelos mAh).
    var percentualNominal: Double { nominalAh > 0 ? mah / (nominalAh * 1000) * 100 : 0 }
}

@MainActor
final class Conversor: NSObject, ObservableObject {

    static let shared = Conversor()

    // MARK: Estado publicado

    @Published private(set) var conexao: Conexao = .procurando
    @Published private(set) var tel: Telemetria?
    @Published private(set) var ultimoPacote: Date?
    @Published private(set) var historico: [Amostra] = []
    @Published private(set) var pacotes = 0
    /// O ESP32 avisou que entrou em sono profundo (nada carregando nem saindo).
    @Published private(set) var dormindo = false
    /// Até quando o ESP32 fica no modo atualização (Wi-Fi), depois do pedido pelo app.
    @Published private(set) var atualizandoAte: Date?
    var atualizando: Bool { (atualizandoAte ?? .distantPast) > Date() }
    @Published var erro: String?

    @Published private(set) var teste: TesteCapacidade?
    @Published private(set) var resultados: [ResultadoCapacidade] = []

    /// Capacidade nominal da bateria (Ah), usada nas estimativas se não houver medida.
    @Published var nominalAh: Double = UserDefaults.standard.object(forKey: "nominalAh") as? Double ?? 4.0 {
        didSet { UserDefaults.standard.set(nominalAh, forKey: "nominalAh"); enviarCapacidade() }
    }
    /// Capacidade medida num teste (Wh) e se ela deve ser usada nas estimativas.
    @Published var capacidadeMedidaWh: Double? = Conversor.medidaSalva() {
        didSet { UserDefaults.standard.set(capacidadeMedidaWh ?? 0, forKey: "medidaWh"); enviarCapacidade() }
    }
    @Published var usarMedida: Bool = UserDefaults.standard.bool(forKey: "usarMedida") {
        didSet { UserDefaults.standard.set(usarMedida, forKey: "usarMedida"); enviarCapacidade() }
    }
    @Published var avisos: Bool = UserDefaults.standard.object(forKey: "avisos") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(avisos, forKey: "avisos")
            if avisos { pedirPermissaoDeAvisos() }
        }
    }
    /// Quais avisos estão ligados (tela Avisos).
    @Published var prefsAlertas: PrefsAlertas = Conversor.prefsSalvas() {
        didSet {
            motor.prefs = prefsAlertas
            if let d = try? JSONEncoder().encode(prefsAlertas) {
                UserDefaults.standard.set(d, forKey: "prefsAlertas")
            }
        }
    }
    /// nil = ainda não sabe; false = negados em Ajustes do iPhone.
    @Published private(set) var avisosPermitidos: Bool?

    @Published var manterTelaAcesaNoTeste: Bool = UserDefaults.standard.object(forKey: "telaAcesa") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(manterTelaAcesaNoTeste, forKey: "telaAcesa")
            atualizaTelaAcesa()
        }
    }

    nonisolated private static func prefsSalvas() -> PrefsAlertas {
        guard let d = UserDefaults.standard.data(forKey: "prefsAlertas"),
              let p = try? JSONDecoder().decode(PrefsAlertas.self, from: d) else { return PrefsAlertas() }
        return p
    }

    nonisolated private static func medidaSalva() -> Double? {
        let m = UserDefaults.standard.double(forKey: "medidaWh")
        return m > 0 ? m : nil
    }

    static let tensaoNominal = 18.0      // DeWalt 20V MAX = 5 células, 18 V nominais
    static let vVazia = 16.0             // abaixo disso, sem carga, a bateria acabou

    // MARK: Bluetooth

    private let svcUUID = CBUUID(string: "A1D50001-7C3E-4B8A-9D2F-5E6C0B4A3D21")
    private let telUUID = CBUUID(string: "A1D50002-7C3E-4B8A-9D2F-5E6C0B4A3D21")
    private let cmdUUID = CBUUID(string: "A1D50003-7C3E-4B8A-9D2F-5E6C0B4A3D21")
    private let histUUID = CBUUID(string: "A1D50004-7C3E-4B8A-9D2F-5E6C0B4A3D21")   // histórico (ESP32 v6)
    private var histChar: CBCharacteristic?

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var cmdChar: CBCharacteristic?
    private var ultimoSeq = -1
    private var estavaCompleta = false
    private let motor = MotorAlertas()
    private var ativ: AtividadeAoVivo { AtividadeAoVivo.shared }
    private var desconectouEm: Date?
    private var relogio: Timer?

    override init() {
        super.init()
        carregaPersistido()
        motor.prefs = prefsAlertas
        UNUserNotificationCenter.current().delegate = Notificador.shared
        central = CBCentralManager(delegate: self, queue: .main)
        relogio = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.verificaSilencio()
                AtividadeAoVivo.shared.verifica()
            }
        }
    }

    // MARK: Comandos

    func enviar(_ c: Comando) {
        guard let p = peripheral, let ch = cmdChar else {
            erro = "Sem conexão com o conversor."
            return
        }
        p.writeValue(Data([c.rawValue]), for: ch, type: .withResponse)
    }

    /// Manda a capacidade da bateria (Wh) ao ESP32, para o tempo restante no OLED (v5.2).
    /// Firmware antigo ignora o comando 0x40.
    func enviarCapacidade() {
        guard let p = peripheral, let ch = cmdChar else { return }
        let wh = UInt16(max(0, min(65535, capacidadeWh.rounded())))
        p.writeValue(Data([0x40, UInt8(wh & 0xFF), UInt8(wh >> 8)]), for: ch, type: .withResponse)
    }

    /// Intervalo da checagem do ESP32 pelo relógio, em minutos (ESP32 v6).
    func definirIntervalo(_ minutos: Int) {
        guard let p = peripheral, let ch = cmdChar, (1...60).contains(minutos) else { return }
        p.writeValue(Data([0x50, UInt8(minutos)]), for: ch, type: .withResponse)
    }

    /// Modo do OLED a partir do número (0 nada, 1 painel, 2 gráfico, 3 alternando).
    func definirOled(_ modo: Int) {
        let cmds: [Comando] = [.oledNada, .oledPainel, .oledGrafico, .oledAlternando]
        guard cmds.indices.contains(modo) else { return }
        enviar(cmds[modo])
    }

    /// Pede o modo atualização: o ESP32 reinicia e abre a rede "DW-USBC-OTA" por 5 min.
    /// O PC manda o firmware com o 7-atualizar-sem-fio.bat. Sem aviso de conexão perdida nesse tempo.
    func pedirAtualizacao() {
        guard peripheral != nil, cmdChar != nil else {
            erro = "Sem conexão com o conversor."
            return
        }
        atualizandoAte = Date().addingTimeInterval(5 * 60 + 30)
        cancelaAvisoDeConexao()
        enviar(.modoAtualizacao)
    }

    // MARK: Estimativas

    var capacidadeWh: Double {
        if usarMedida, let m = capacidadeMedidaWh { return m }
        return nominalAh * Self.tensaoNominal
    }

    /// Potência média da bateria nos últimos `s` segundos (W).
    func potenciaMedia(ultimos s: TimeInterval) -> Double {
        let corte = Date().addingTimeInterval(-s)
        let pts = historico.filter { $0.t >= corte }
        guard !pts.isEmpty else { return tel?.pBat ?? 0 }
        return pts.map(\.pBat).reduce(0, +) / Double(pts.count)
    }

    /// Energia restante (Wh) e tempo estimado (descarregando: até acabar; carregando: até encher).
    func estimativa() -> (restanteWh: Double, tempo: TimeInterval?)? {
        guard let t = tel, t.socValida else { return nil }
        let restante = capacidadeWh * t.soc / 100
        let p = potenciaMedia(ultimos: 60)
        if t.descarregando, p > 1 { return (restante, restante / p * 3600) }
        if t.carregando, p > 1 { return (restante, max(0, capacidadeWh - restante) / p * 3600) }
        return (restante, nil)
    }

    // MARK: Teste de capacidade

    func iniciarTeste(nome: String, nominalAh: Double) {
        guard let t = tel else { erro = "Conecte ao conversor antes de começar."; return }
        var novo = TesteCapacidade(
            inicio: Date(), nome: nome.isEmpty ? "Bateria" : nome, nominalAh: nominalAh,
            socInicial: t.soc, vInicial: t.vbat,
            cheiaNoInicio: estavaCompleta || t.soc >= 98,
            ultimoV: t.vbat, menorVComCarga: t.vbat, ultimaAtualizacao: Date())
        novo.ultimoContadorWh = t.eSaiuBat
        novo.ultimoContadorMah = t.mahSaiu
        teste = novo
        salvaTeste()
        atualizaTelaAcesa()
        if avisos { pedirPermissaoDeAvisos() }
    }

    func terminarTeste(motivo: String = "Terminado à mão") {
        guard let t = teste else { return }
        let r = ResultadoCapacidade(
            data: t.inicio, nome: t.nome, nominalAh: t.nominalAh, wh: t.wh, mah: t.mah,
            duracao: t.duracao, potenciaMedia: t.potenciaMedia, socInicial: t.socInicial,
            cheiaNoInicio: t.cheiaNoInicio, vFinal: t.ultimoV, motivo: motivo)
        resultados.insert(r, at: 0)
        teste = nil
        salvaTeste()
        salvaResultados()
        atualizaTelaAcesa()
        avisar("Teste de capacidade terminou",
               "\(t.nome): \(Fmt.wh(r.wh)) · \(Fmt.mah(r.mah)). \(motivo).")
    }

    func cancelarTeste() {
        teste = nil
        salvaTeste()
        atualizaTelaAcesa()
    }

    func apagarResultado(_ r: ResultadoCapacidade) {
        resultados.removeAll { $0.id == r.id }
        salvaResultados()
    }

    func usarComoCapacidade(_ r: ResultadoCapacidade) {
        capacidadeMedidaWh = r.wh
        usarMedida = true
    }

    private func processaTeste(_ t: Telemetria) {
        guard var x = teste else { return }
        let agora = Date()
        // Contadores do U2: zeram quando ele reinicia (ou com "zerar energia").
        if let ant = x.ultimoContadorWh {
            let d = t.eSaiuBat - ant
            x.wh += d >= 0 ? d : t.eSaiuBat
        }
        if let ant = x.ultimoContadorMah {
            let d = t.mahSaiu - ant
            x.mah += d >= 0 ? d : t.mahSaiu
        }
        x.ultimoContadorWh = t.eSaiuBat
        x.ultimoContadorMah = t.mahSaiu
        if t.descarregando {
            x.segundosDescarregando += min(5, agora.timeIntervalSince(x.ultimaAtualizacao))
            x.menorVComCarga = min(x.menorVComCarga, t.vbat)
        }
        if t.acordado || t.vbat > 5 { x.ultimoV = t.vbat }
        x.ultimaAtualizacao = agora
        teste = x
        salvaTeste()

        // A saída desligou com a bateria lá embaixo: acabou.
        if !t.descarregando, !t.carregando, x.wh > 0.5, t.vbat > 5, t.vbat < Self.vVazia {
            terminarTeste(motivo: "Bateria vazia: o conversor desligou a saída")
        }
    }

    /// Sem pacotes por um tempo durante o teste: se a tensão já estava baixa,
    /// a bateria provavelmente cortou (e levou o ESP32 junto).
    private func verificaSilencio() {
        guard let x = teste else { return }
        let silencio = Date().timeIntervalSince(x.ultimaAtualizacao)
        if silencio > 120, x.ultimoV < 17.0, x.wh > 0.5 {
            terminarTeste(motivo: "Bateria desligou (o conversor parou de responder com \(Fmt.v(x.ultimoV)))")
        }
    }

    func voltouAoApp() {
        verificaSilencio()
        atualizaTelaAcesa()
        conferePermissao()
        // o convite já cumpriu o papel: com o app aberto, a Live Activity começa sozinha
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["aovivo"])
    }

    /// App fechado e começou uma carga ou descarga: o iOS não deixa criar a Live Activity
    /// em segundo plano, então vai uma notificação; o toque abre o app e ela começa.
    private func convidarAoVivo(_ t: Telemetria) {
        let titulo = t.carregando ? "Carregando a bateria · \(Fmt.w(t.pUsbc))" : "Alimentando · \(Fmt.w(t.pUsbc))"
        var texto = "Toque para ver ao vivo na tela de bloqueio."
        if t.socValida { texto += " Bateria em \(Fmt.pct(t.soc))." }
        avisar(titulo, texto, id: "aovivo")
    }

    private func atualizaTelaAcesa() {
        UIApplication.shared.isIdleTimerDisabled = teste != nil && manterTelaAcesaNoTeste
    }

    // MARK: Pacotes

    private func recebeu(_ d: Data) {
        guard let t = Telemetria.parse(d) else {
            if d.count < Telemetria.tamanho {
                erro = "Pacote incompleto (\(d.count) de \(Telemetria.tamanho) bytes)."
            }
            return
        }
        erro = nil
        tel = t
        if let b = t.histUltimo { Historico.shared.verificaNovo(b) }
        ultimoPacote = Date()
        pacotes += 1
        // voltou do modo atualização (pacote chegando 20 s ou mais depois do pedido)
        if let a = atualizandoAte, Date() > a.addingTimeInterval(-(5 * 60 + 30) + 20) { atualizandoAte = nil }
        if t.vaiDormir != dormindo {
            dormindo = t.vaiDormir
            if dormindo { ativ.conversorDormiu() }
        }
        if t.seq != ultimoSeq, t.dadosFrescos {
            ultimoSeq = t.seq
            historico.append(Amostra(t: Date(), pBat: t.descarregando || t.carregando ? t.pBat : 0,
                                     pUsbc: t.pUsbc, soc: t.soc, vbat: t.vbat))
            if historico.count > 3600 { historico.removeFirst(historico.count - 3600) }
            processaTeste(t)

            let est = estimativa()
            for a in motor.processa(t, agora: Date(), tempoRestante: t.descarregando ? est?.tempo : nil) {
                if a.id == "inicio" {
                    if prefsAlertas.convite && ativ.querConvite {
                        convidarAoVivo(t)
                    } else if prefsAlertas.inicio {
                        avisar(a.titulo, a.texto, id: a.id)
                    }
                    continue
                }
                avisar(a.titulo, a.texto, id: a.id)
            }
            ativ.recebeu(t, tempo: est?.tempo)
        }
        if t.cargaCompleta { estavaCompleta = true }
        if t.descarregando { estavaCompleta = false }
    }

    // MARK: Avisos

    /// Chamado quando a tela principal aparece: o iOS só pergunta uma vez.
    func pedirPermissoes() {
        if avisos { pedirPermissaoDeAvisos() } else { conferePermissao() }
    }

    private func pedirPermissaoDeAvisos() {
        Task {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            conferePermissao()
        }
    }

    func conferePermissao() {
        Task {
            let s = await UNUserNotificationCenter.current().notificationSettings()
            switch s.authorizationStatus {
            case .authorized, .provisional, .ephemeral: avisosPermitidos = true
            case .denied: avisosPermitidos = false
            default: avisosPermitidos = nil
            }
        }
    }

    func testarAviso() {
        avisar("Teste de aviso", "Os avisos do Adaptador estão chegando.", id: "teste", forcar: true)
    }

    /// `id` fixo por tipo: um aviso novo do mesmo tipo substitui o anterior na Central.
    private func avisar(_ titulo: String, _ texto: String, id: String? = nil, forcar: Bool = false,
                        depoisDe segundos: TimeInterval? = nil) {
        guard avisos || forcar else { return }
        let c = UNMutableNotificationContent()
        c.title = titulo
        c.body = texto
        c.sound = .default
        c.threadIdentifier = "adaptador"
        let gatilho = segundos.map { UNTimeIntervalNotificationTrigger(timeInterval: $0, repeats: false) }
        let r = UNNotificationRequest(identifier: id ?? UUID().uuidString, content: c, trigger: gatilho)
        UNUserNotificationCenter.current().add(r)
    }

    /// Conexão caiu no meio de algo: avisa se não voltar em 1 minuto.
    private func agendaAvisoDeConexao() {
        guard prefsAlertas.conexaoPerdida, !dormindo, !atualizando else { return }
        let ocupado = motor.estadoFirme == .saindo || motor.estadoFirme == .carregando || teste != nil
        guard ocupado else { return }
        let oQue: String
        if teste != nil { oQue = "O teste de capacidade estava rodando" }
        else if motor.estadoFirme == .carregando { oQue = "A bateria estava carregando" }
        else { oQue = "O conversor estava alimentando um aparelho" }
        var texto = oQue
        if let t = tel, t.socValida { texto += " (\(Fmt.pct(t.soc)))" }
        texto += ". Ele pode ter ficado longe do iPhone, ou a bateria foi retirada."
        avisar("Sem sinal do conversor há 1 minuto", texto, id: "conexao", depoisDe: 60)
    }

    private func cancelaAvisoDeConexao() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["conexao"])
    }

    // MARK: Persistência

    private func carregaPersistido() {
        let d = UserDefaults.standard
        if let dado = d.data(forKey: "resultados"),
           let r = try? JSONDecoder().decode([ResultadoCapacidade].self, from: dado) {
            resultados = r
        }
        if let dado = d.data(forKey: "teste"),
           let t = try? JSONDecoder().decode(TesteCapacidade.self, from: dado) {
            teste = t
        }
    }

    private func salvaTeste() {
        let d = UserDefaults.standard
        if let t = teste, let dado = try? JSONEncoder().encode(t) {
            d.set(dado, forKey: "teste")
        } else {
            d.removeObject(forKey: "teste")
        }
    }

    private func salvaResultados() {
        if let dado = try? JSONEncoder().encode(resultados) {
            UserDefaults.standard.set(dado, forKey: "resultados")
        }
    }
}

// MARK: - CoreBluetooth

extension Conversor: CBCentralManagerDelegate, CBPeripheralDelegate {

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        if c.state == .poweredOn {
            conexao = .procurando
            c.scanForPeripherals(withServices: [svcUUID])
        } else {
            conexao = .bluetoothDesligado
        }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        c.stopScan()
        peripheral = p
        p.delegate = self
        conexao = .conectando
        c.connect(p)
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        conexao = .conectando
        p.discoverServices([svcUUID])
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral,
                        error: Error?) {
        cmdChar = nil
        histChar = nil
        Historico.shared.desconectou()
        conexao = .procurando
        desconectouEm = Date()
        agendaAvisoDeConexao()
        ativ.semConexao()
        // Volta a conectar sozinho quando o conversor reaparecer (vale em segundo plano).
        c.connect(p)
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral,
                        error: Error?) {
        peripheral = nil
        conexao = .procurando
        c.scanForPeripherals(withServices: [svcUUID])
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        p.services?.filter { $0.uuid == svcUUID }.forEach {
            // As duas. Esquecer uma aqui deixa ela nil para sempre.
            // (O workflow de build confere que todo UUID declarado está nesta lista.)
            p.discoverCharacteristics([telUUID, cmdUUID, histUUID], for: $0)
        }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService,
                    error: Error?) {
        for ch in s.characteristics ?? [] {
            if ch.uuid == cmdUUID { cmdChar = ch; enviarCapacidade() }
            if ch.uuid == histUUID {
                histChar = ch
                p.setNotifyValue(true, for: ch)     // o histórico começa quando a assinatura confirmar
            }
            if ch.uuid == telUUID {
                p.setNotifyValue(true, for: ch)
                p.readValue(for: ch)
            }
        }
        conexao = .conectado
        cancelaAvisoDeConexao()
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic,
                    error: Error?) {
        guard let d = ch.value else { return }
        if ch.uuid == histUUID { Historico.shared.recebeu(d); return }
        guard ch.uuid == telUUID else { return }
        recebeu(d)
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor ch: CBCharacteristic, error: Error?) {
        guard ch.uuid == histUUID, ch.isNotifying, error == nil else { return }
        Historico.shared.conectou { [weak p] dado in
            guard let p, p.state == .connected else { return }
            p.writeValue(dado, for: ch, type: .withResponse)
        }
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor ch: CBCharacteristic, error: Error?) {
        if let e = error { erro = "Comando não chegou: \(e.localizedDescription)" }
    }
}
