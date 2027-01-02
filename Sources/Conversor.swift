import Foundation
import CoreBluetooth
import UserNotifications
import UIKit
import CryptoKit

enum Conexao: Equatable {
    case bluetoothDesligado
    case procurando
    case conectando
    case conectado
    /// v9: sem Bluetooth, pelo MQTT (wss://mqtt.frx9.com).
    case internet

    var rotulo: String {
        switch self {
        case .bluetoothDesligado: return "Bluetooth desligado"
        case .procurando:         return "Procurando o conversor…"
        case .conectando:         return "Conectando…"
        case .conectado:          return "Conectado"
        case .internet:           return "Pela internet"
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
    case oledMostrarTexto = 0x36 // v7: mostra o texto guardado por 20 s
    case apagarTexto   = 0x63   // v7: apaga o texto guardado
    case ventAutomatica = 0x41  // v8: ventoinha automática
    case ventLigada    = 0x42   // v8: ligada (só com o conversor trabalhando)
    case ventDesligada = 0x43   // v8: desligada (liga mesmo assim a partir de 4 A)
    case gravarU2Nova  = 0x47   // o ESP32 grava o U2 novo pelo SWD (ESP32 v9.7: v3.4; v8: v3.3)
    case voltarU2      = 0x48   // volta o U2 para o anterior (ESP32 v9.7: v3.3; v8: v3.2)
    // 0x70–0x7F: configuração do Wi-Fi (v9), só pelo Bluetooth — ver WifiAdaptador.swift
    case ficarAcordado = 0x49   // v8.1: o ESP32 não dorme por 90 s (Ajustes abertos)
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
    /// Pelo histórico do ESP32 (v6+): segmento e relógio dele no começo. O ESP32 grava cada minuto
    /// mesmo com o iPhone longe, e o app soma os registros quando eles chegam. nil = teste ao vivo (antigo).
    var seg: UInt16? = nil
    var s0: UInt32? = nil
    /// Teste pela carga (da bateria vazia até completar): o que entra. Opcionais para ler testes antigos.
    var entrouWh: Double? = nil
    var entrouMah: Double? = nil
    var segundosCarregando: Double? = nil
    var ultimoContadorWhEntrou: Double? = nil
    var ultimoContadorMahEntrou: Double? = nil
    var carregandoNoInicio: Bool? = nil

    var peloHistorico: Bool { seg != nil }
    var duracao: TimeInterval { ultimaAtualizacao.timeIntervalSince(inicio) }
    /// Mede a carga em vez da descarga: entrou mais do que saiu (ou, sem nada ainda, começou carregando).
    var pelaCarga: Bool {
        let e = entrouWh ?? 0
        return e > wh || (e == wh && carregandoNoInicio == true)
    }
    /// Pela carga, o líquido: o que entrou menos o que saiu ao mesmo tempo (a USB-A ligada durante a carga).
    var whMedido: Double { pelaCarga ? max(0, (entrouWh ?? 0) - wh) : wh }
    var mahMedido: Double { pelaCarga ? max(0, (entrouMah ?? 0) - mah) : mah }
    /// Começou do jeito certo: cheia para a descarga, vazia para a carga.
    var completo: Bool { pelaCarga ? socInicial <= 2 : cheiaNoInicio }
    var potenciaMedia: Double {
        let s = pelaCarga ? (segundosCarregando ?? 0) : segundosDescarregando
        return s > 0 ? whMedido * 3600 / s : 0
    }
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
    /// Medido pela carga (da bateria vazia até completar). nil nos resultados antigos (descarga).
    var pelaCarga: Bool? = nil
    /// Bateria (id do perfil) em uso. nil nos resultados antigos.
    var perfil: Int? = nil

    /// Capacidade medida em relação à nominal (pelos mAh).
    var percentualNominal: Double { nominalAh > 0 ? mah / (nominalAh * 1000) * 100 : 0 }
}

@MainActor
final class Conversor: NSObject, ObservableObject {

    static let shared = Conversor()

    // MARK: Estado publicado

    @Published private(set) var conexao: Conexao = .procurando
    /// v9: conexão pela internet (MQTT), usada quando o Bluetooth não está conectado.
    @Published private(set) var remotoEstado: Remoto.Estado = .desligado
    /// v9: último {"estado": ...} do adaptador no MQTT ("ativo", "dormindo", "offline").
    @Published private(set) var statusRemoto: String?
    /// v9.1: quando chegou o último sinal de vida do adaptador pela internet (ele manda a cada 2–5 s).
    private var remotoVistoEm: Date?
    private var vigiaRemoto: Task<Void, Never>?
    @Published var usarInternet: Bool = UserDefaults.standard.object(forKey: "usarInternet") as? Bool ?? true {
        didSet { UserDefaults.standard.set(usarInternet, forKey: "usarInternet"); avaliaRemoto(); avisaRelogio() }
    }
    /// v9.2: o site do adaptador (o Worker); o app lê /estado e manda /cmd por https.
    static let sitePadrao = "https://batt.frx9.com"
    @Published var siteURL: String = UserDefaults.standard.string(forKey: "siteURL") ?? Conversor.sitePadrao {
        didSet { UserDefaults.standard.set(siteURL, forKey: "siteURL"); avisaRelogio() }
    }
    /// v9.1: para onde o adaptador manda (o Worker; http simples, assinado com a chave).
    static let enderecoAdaptadorPadrao = "http://batt.frx9.com/e"
    @Published var enderecoAdaptador: String = UserDefaults.standard.string(forKey: "enderecoAdaptador") ?? Conversor.enderecoAdaptadorPadrao {
        didSet { UserDefaults.standard.set(enderecoAdaptador, forKey: "enderecoAdaptador") }
    }
    /// v9: redes, rede própria e versão da configuração do Wi-Fi do adaptador (senhas no Keychain).
    @Published var wifiCfg: ConfigWifi = ConfigWifi.salva() {
        didSet { if let d = try? JSONEncoder().encode(wifiCfg) { UserDefaults.standard.set(d, forKey: "wifiCfg") } }
    }
    let remoto = Remoto()
    private(set) var bleConectado = false
    private var conexaoBLE: Conexao = .procurando
    private var bleCaiuEm: Date? = Date()
    private var remotoTentouEm: Date?
    /// Acordado pelo relógio, o app roda sem tela: não fica lendo o servidor sem parar.
    private var emPrimeiroPlano = UIApplication.shared.applicationState != .background
    var wifiEnviadaEm: Date?
    @Published private(set) var tel: Telemetria?
    /// O último pacote como chegou do ESP32, para repassar ao relógio.
    private(set) var pacoteBruto: Data?
    @Published private(set) var ultimoPacote: Date?
    @Published private(set) var historico: [Amostra] = []
    @Published private(set) var pacotes = 0
    /// O ESP32 avisou que entrou em sono profundo (nada carregando nem saindo).
    @Published private(set) var dormindo = false
    /// Até quando o ESP32 fica no modo atualização (Wi-Fi), depois do pedido pelo app.
    @Published private(set) var atualizandoAte: Date?
    var atualizando: Bool { (atualizandoAte ?? .distantPast) > Date() }
    @Published var erro: String?
    /// Envio do texto da telinha em andamento (0 a 1).
    @Published private(set) var progressoTexto: Double?
    private var filaTexto: [Data] = []
    private var totalTexto = 0

    @Published private(set) var teste: TesteCapacidade?
    @Published private(set) var resultados: [ResultadoCapacidade] = []

    /// AppNovo.swift: buscando no servidor o que um app recém-instalado não tem.
    @Published var completandoHistorico = false
    @Published var trazendoBaterias = false
    /// Quando este processo começou (acordado pelo relógio, o Bluetooth leva ~1 s para conectar).
    let nasceu = Date()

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
    /// Baterias (perfis). A primeira vez, vem das escolhas antigas (nominal e medida) + uma de 2 Ah.
    @Published var perfis: [PerfilBateria] = Conversor.perfisSalvos() {
        didSet {
            perfisProntos = true
            if let d = try? JSONEncoder().encode(perfis) { UserDefaults.standard.set(d, forKey: "perfisBateria") }
            if perfis != oldValue { enviarPerfis(); avisaRelogio() }
        }
    }
    /// App recém-instalado: `perfis` é a lista de fábrica e não pode ir ao ESP32, porque apagaria a que está nele.
    /// Vira true quando a lista vem do adaptador (`trazBaterias`) ou quando você mexe nela.
    @Published private(set) var perfisProntos = UserDefaults.standard.data(forKey: "perfisBateria") != nil
    /// Bateria escolhida à mão; nil = detectar sozinho (ESP32 v8).
    @Published var perfilFixo: Int? = Conversor.perfilFixoSalvo() {
        didSet {
            UserDefaults.standard.set(perfilFixo ?? -1, forKey: "perfilFixo")
            if perfilFixo != oldValue { perfisProntos = true; enviarPerfis() }
        }
    }
    @Published var avisos: Bool = UserDefaults.standard.object(forKey: "avisos") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(avisos, forKey: "avisos")
            if avisos { pedirPermissaoDeAvisos() }
            registraInicio()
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

    nonisolated private static func perfisSalvos() -> [PerfilBateria] {
        if let d = UserDefaults.standard.data(forKey: "perfisBateria"),
           var p = try? JSONDecoder().decode([PerfilBateria].self, from: d), !p.isEmpty {
            // os nomes que o app criou como "4,0 Ah" viram "4 Ah"
            for i in p.indices where p[i].nome.hasSuffix(",0 Ah") { p[i].nome = p[i].nome.replacingOccurrences(of: ",0 Ah", with: " Ah") }
            return p
        }
        let n = UserDefaults.standard.object(forKey: "nominalAh") as? Double ?? 4.0
        let m = UserDefaults.standard.double(forKey: "medidaWh")
        let usar = UserDefaults.standard.bool(forKey: "usarMedida")
        var lista = [PerfilBateria(id: 1, nome: PerfilBateria.nomeAh(n), nominalAh: n, medidaWh: usar && m > 0 ? m : nil)]
        if n != 2 { lista.append(PerfilBateria(id: 2, nome: "2 Ah", nominalAh: 2)) }
        return lista
    }
    nonisolated private static func perfilFixoSalvo() -> Int? {
        let v = UserDefaults.standard.object(forKey: "perfilFixo") as? Int ?? -1
        return v < 0 ? nil : v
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
    private let wifiUUID = CBUUID(string: "A1D50005-7C3E-4B8A-9D2F-5E6C0B4A3D21")   // redes que o ESP32 vê (v9)
    private var histChar: CBCharacteristic?
    private(set) var wifiChar: CBCharacteristic?
    /// v9: redes que o ESP32 achou (comando 78), da mais forte para a mais fraca.
    @Published var redesVistas: [RedeVista] = []
    @Published var procurandoRedes = false
    var redesChegando: [RedeVista] = []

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
        Historico.shared.aoAtualizar = { [weak self] in self?.avaliaTeste(); self?.aprendeCapacidadePeloHistorico() }
        motor.prefs = prefsAlertas
        if let d = UserDefaults.standard.data(forKey: "motorSessao") { motor.retoma(d) }
        UNUserNotificationCenter.current().delegate = Notificador.shared
        // 1.3: com este nome, o iOS guarda o pedido de conexão e abre o app em segundo plano quando o adaptador aparece
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionRestoreIdentifierKey: "com.gtm.adaptador.central"])
        remoto.aoMudar = { [weak self] e in self?.remotoMudou(e) }
        remoto.aoReceberTel = { [weak self] d, vivo in self?.recebeuRemoto(d, aoVivo: vivo) }
        remoto.aoReceberStatus = { [weak self] j, vivo in self?.recebeuStatusRemoto(j, aoVivo: vivo) }
        remoto.aoFalharComando = { [weak self] m in self?.erro = "Comando pela internet: \(m)." }
        remoto.aoReceberHist = { [weak self] h in self?.histRemoto(h) }
        remoto.aoReceberLA = { [weak self] l in self?.laRemota = Conversor.textoLA(l) }
        AtividadeAoVivo.shared.aoMudarToken = { [weak self] atual, antes in self?.avisaLA(token: atual, anterior: antes) }
        AtividadeAoVivo.shared.aoMudarInicio = { [weak self] in self?.registraInicio() }
        AtividadeAoVivo.shared.aoPrecisarComecar = { [weak self] s, t in self?.pedeInicio(s, t) }
        AtividadeAoVivo.shared.aoNaoAparecer = { [weak self] t in self?.convidarAoVivo(t) }
        AtividadeAoVivo.shared.aoAparecer = { Conversor.tiraConvite() }
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.emPrimeiroPlano = false
                self?.procura()
                self?.avaliaRemoto()
                self?.avisaLA()
            }
        }
        nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.emPrimeiroPlano = true; self?.avaliaRemoto(); self?.avisaLA() }
        }
        relogio = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.avaliaRemoto()
                self?.verificaSilencio()
                self?.batidaLA()
                AtividadeAoVivo.shared.verifica()
            }
        }
    }

    // MARK: Comandos

    /// Manda um comando pelo Bluetooth ou, sem ele, pela internet (v9). false = sem caminho.
    @discardableResult
    private func escreve(_ d: Data) -> Bool {
        if escreveBLE(d) { return true }
        if remoto.estado == .conectado {
            guard let k = Chaveiro.chaveAdaptador else {
                erro = "Falta a chave do adaptador (Ajustes › Nome, Wi-Fi e internet)."
                return false
            }
            remoto.publica(d, chave: k)
            return true
        }
        return false
    }

    /// Só pelo Bluetooth (configuração do Wi-Fi, atualização).
    @discardableResult
    func escreveBLE(_ d: Data) -> Bool {
        guard bleConectado, let p = peripheral, let ch = cmdChar, p.state == .connected else { return false }
        p.writeValue(d, for: ch, type: .withResponse)
        return true
    }

    /// v9: potência dos rádios (0 normal, 1 máxima durante o uso, 2 máxima sempre). Vale também pela internet.
    @discardableResult
    func enviarRadio(_ m: UInt8) -> Bool { escreve(Data([0x4A, m])) }

    func enviar(_ c: Comando) {
        if !escreve(Data([c.rawValue])) { erro = "Sem conexão com o conversor." }
    }

    /// v8.1: enquanto os Ajustes estão abertos, o ESP32 não dorme (sem aviso de erro se não houver conexão).
    func manterAcordado() {
        guard conexao == .conectado || conexao == .internet else { return }
        escreve(Data([Comando.ficarAcordado.rawValue]))
    }

    /// Manda a capacidade da bateria (Wh) ao ESP32, para o tempo restante no OLED (v5.2).
    /// Firmware antigo ignora o comando 0x40.
    func enviarCapacidade() {
        let wh = UInt16(max(0, min(65535, capacidadeWh.rounded())))
        escreve(Data([0x40, UInt8(wh & 0xFF), UInt8(wh >> 8)]))
    }

    /// Ventoinha: 0 automática, 1 ligada, 2 desligada (ESP32 v8 + U2 v3.3).
    func definirVentoinha(_ modo: Int) {
        switch modo {
        case 1: enviar(.ventLigada)
        case 2: enviar(.ventDesligada)
        default: enviar(.ventAutomatica)
        }
    }

    /// v9.3: um registro do histórico a cada N segundos (5–60; o ESP32 guarda na memória dele).
    func definirRegistro(_ segundos: Int) {
        guard (5...60).contains(segundos) else { return }
        if !escreve(Data([0x4B, UInt8(segundos)])) { erro = "Sem conexão com o conversor." }
    }

    /// Intervalo da checagem do ESP32 pelo relógio, em minutos (ESP32 v6).
    func definirIntervalo(_ minutos: Int) {
        guard (1...60).contains(minutos) else { return }
        escreve(Data([0x50, UInt8(minutos)]))
    }

    /// ESP32 v9.7 + U2 v3.4: liga ou desliga a saída USB-C (o U2 aperta o botão do conversor).
    func definirUsbc(_ ligada: Bool) {
        enviarBytes([0x4C, ligada ? 1 : 0])
    }

    /// ESP32 v10.2: desliga e liga de novo a USB-C (um comando só; o ESP32 dá os toques).
    /// v10.3: dois toques curtos, a pausa escolhida em Ajustes (padrão 250 ms) e um toque, como na mão.
    func reiniciarUsbc() {
        let ms = UserDefaults.standard.object(forKey: "pausaReliga") as? Int ?? 250
        enviarBytes([0x4C, 3, UInt8(max(10, min(100, ms / 10)))])
    }

    /// ESP32 v10.5: a USB-C desliga sozinha quando o aparelho termina. O ESP32 guarda a escolha.
    func definirUsbcAutomatica(_ ligada: Bool) {
        enviarBytes([0x4D, ligada ? 1 : 0])
    }

    /// ESP32 v10: um toque pelo transistor do pino 10; a telinha tem que contar (confirma a montagem).
    func testarFio() {
        enviarBytes([0x4C, 2])
    }

    private func enviarBytes(_ b: [UInt8]) {
        if !escreve(Data(b)) { erro = "Sem conexão com o conversor." }
    }

    /// Telas do revezamento (bit0 painel, bit1 gráfico, bit2 energia, bit3 USB-C, bit4 texto)
    /// e segundos de cada uma (ESP32 v7).
    func definirTelas(_ mascara: Int, ciclo: Int) {
        enviarBytes([0x35, UInt8(mascara & 0x1F), UInt8(max(1, min(60, ciclo)))])
    }

    /// Contraste do OLED, 0 a 255 (ESP32 v7).
    func definirBrilho(_ valor: Int) {
        enviarBytes([0x37, UInt8(max(0, min(255, valor)))])
    }

    /// Por quanto tempo o texto aparece ao encaixar a bateria, em dezenas de segundos (0 = não mostra).
    func definirPartida(_ dezenas: Int) {
        enviarBytes([0x3A, UInt8(max(0, min(30, dezenas)))])
    }

    func apagarTexto() {
        enviar(.apagarTexto)
    }

    /// Manda a imagem do texto em pedaços: 60 (cabeçalho), 61 (dados), 62 (CRC). Um por vez:
    /// o próximo sai quando o ESP32 confirma o anterior.
    func enviarTexto(_ img: ImagemOLED) {
        let pedaco: Int
        if bleConectado, let p = peripheral, cmdChar != nil, p.state == .connected {
            pedaco = max(20, min(244, p.maximumWriteValueLength(for: .withoutResponse))) - 3
        } else if remoto.estado == .conectado {
            pedaco = 180                     // o ESP32 aceita até 200 bytes por mensagem do MQTT
        } else {
            erro = "Sem conexão com o conversor."
            return
        }
        var fila: [Data] = []
        let w = UInt16(img.w), h = UInt16(img.h)
        fila.append(Data([0x60, UInt8(w & 0xFF), UInt8(w >> 8), UInt8(h & 0xFF), UInt8(h >> 8),
                          UInt8(img.modo), UInt8(max(1, min(255, img.vel))), 0]))
        var off = 0
        while off < img.bits.count {
            let n = min(pedaco, img.bits.count - off)
            var pacote: [UInt8] = [0x61, UInt8(off & 0xFF), UInt8(off >> 8)]
            pacote.append(contentsOf: img.bits[off..<(off + n)])
            fila.append(Data(pacote))
            off += n
        }
        let crc = Registro.crc16(img.bits, 0, img.bits.count)
        fila.append(Data([0x62, UInt8(crc & 0xFF), UInt8(crc >> 8)]))
        filaTexto = fila
        totalTexto = fila.count
        progressoTexto = 0
        if bleConectado { mandaProximoTexto(); return }
        // pela internet: sem confirmação de cada pedaço; um a cada 80 ms, na ordem
        Task { @MainActor in
            while !filaTexto.isEmpty {
                guard remoto.estado == .conectado else {
                    filaTexto = []
                    progressoTexto = nil
                    erro = "A conexão caiu no meio do envio do texto."
                    return
                }
                guard let k = Chaveiro.chaveAdaptador else {
                    filaTexto = []
                    progressoTexto = nil
                    erro = "Falta a chave do adaptador (Ajustes › Nome, Wi-Fi e internet)."
                    return
                }
                remoto.publica(filaTexto.removeFirst(), chave: k)
                progressoTexto = Double(totalTexto - filaTexto.count) / Double(max(1, totalTexto))
                try? await Task.sleep(for: .milliseconds(80))
            }
            progressoTexto = nil
        }
    }

    private func mandaProximoTexto() {
        guard !filaTexto.isEmpty else { progressoTexto = nil; return }
        guard let p = peripheral, let ch = cmdChar, p.state == .connected else {
            filaTexto = []
            progressoTexto = nil
            erro = "A conexão caiu no meio do envio do texto."
            return
        }
        p.writeValue(filaTexto.removeFirst(), for: ch, type: .withResponse)
        progressoTexto = Double(totalTexto - filaTexto.count) / Double(max(1, totalTexto))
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
        guard bleConectado, peripheral != nil, cmdChar != nil else {
            erro = "A atualização só pode ser pedida pelo Bluetooth, perto do conversor."
            return
        }
        atualizandoAte = Date().addingTimeInterval(5 * 60 + 30)
        cancelaAvisoDeConexao()
        enviar(.modoAtualizacao)
    }

    // MARK: Estimativas

    /// A bateria em uso: a que o ESP32 v8 informa (escolhida ou detectada); sem ele, a escolhida aqui.
    var perfilEmUso: PerfilBateria? { perfil(de: tel) }

    func perfil(de t: Telemetria?) -> PerfilBateria? {
        if let t, t.esp32v8, let id = t.perfilId, let p = perfis.first(where: { $0.id == id }) { return p }
        if let f = perfilFixo, let p = perfis.first(where: { $0.id == f }) { return p }
        return perfis.first
    }

    var capacidadeWh: Double { perfilEmUso?.capacidadeWh ?? 4 * Self.tensaoNominal }

    func proximoIdPerfil() -> Int { min(254, (perfis.map(\.id).max() ?? 0) + 1) }

    /// Manda a tabela de baterias e a escolha ao ESP32 v8 (`44 N [id Wh Wh mΩ mΩ]×N`, `45 ID`/`45 FF`)
    /// e a capacidade da escolhida ao ESP32 antigo (`40`).
    func enviarPerfis() {
        guard perfisProntos, bleConectado || remoto.estado == .conectado else { return }
        var b: [UInt8] = [0x44, UInt8(min(8, perfis.count))]
        for x in perfis.prefix(8) {
            let wh = UInt16(max(1, min(65535, x.capacidadeWh.rounded())))
            let r = UInt16(max(1, min(65535, x.rGuia)))
            b += [UInt8(x.id & 0xFF), UInt8(wh & 0xFF), UInt8(wh >> 8), UInt8(r & 0xFF), UInt8(r >> 8)]
        }
        escreve(Data(b))
        escreve(Data([0x45, UInt8((perfilFixo ?? 0xFF) & 0xFF)]))
        enviarCapacidade()
        // v9: os nomes, para as estatísticas da página (o ESP32 grava a bateria em cada minuto do histórico)
        for x in perfis.prefix(8) {
            let u = Conversor.bytes(x.nome, max: 15)
            escreve(Data([0x46, UInt8(x.id & 0xFF), UInt8(u.count)] + u))
        }
    }

    /// Aprende a resistência da bateria escolhida à mão (ou confirmada pela capacidade estimada).
    private func aprendeResistencia(_ t: Telemetria) {
        guard perfisProntos, t.esp32v8, let r = t.rMohm, t.rAmostras >= 3, let id = t.perfilId,
              let i = perfis.firstIndex(where: { $0.id == id }) else { return }
        let confirmada = perfilFixo == id || (t.capEstAh.map { abs(log($0 / perfis[i].nominalAh)) < 0.25 } ?? false)
        guard confirmada else { return }
        let atual = perfis[i].rMohm ?? r
        let novo = Int((Double(atual) * 0.7 + Double(r) * 0.3).rounded())
        let antes = perfis[i].rMohm ?? 0
        if antes == 0 || abs(novo - antes) * 10 > antes { perfis[i].rMohm = novo }
    }

    /// Potência líquida média da bateria nos últimos `s` segundos (W, com sinal: + entrando, − saindo).
    func potenciaMedia(ultimos s: TimeInterval) -> Double {
        let corte = Date().addingTimeInterval(-s)
        let pts = historico.filter { $0.t >= corte }
        guard !pts.isEmpty else { return tel?.pBatLiq ?? 0 }
        return pts.map(\.pBat).reduce(0, +) / Double(pts.count)
    }

    /// Energia restante (Wh) e tempo estimado (descarregando: até acabar; carregando: até encher).
    func estimativa() -> (restanteWh: Double, tempo: TimeInterval?)? {
        // a média é líquida: carregando com a USB-A, o que sobra
        tel?.estimativa(capacidadeWh: capacidadeWh, potencia: potenciaMedia(ultimos: 60))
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
        novo.ultimoContadorWhEntrou = t.eEntrouBat
        novo.ultimoContadorMahEntrou = t.mahEntrou
        novo.carregandoNoInicio = t.carregando
        if let r = Historico.shared.relogioAgora() {      // ESP32 v6+: o teste não depende do iPhone por perto
            novo.seg = r.seg
            novo.s0 = r.s
        }
        teste = novo
        salvaTeste()
        atualizaTelaAcesa()
        if avisos { pedirPermissaoDeAvisos() }
    }

    func terminarTeste(motivo: String = "Terminado à mão") {
        if teste?.peloHistorico == true { somaPeloHistorico() }
        guard let t = teste else { return }
        let r = ResultadoCapacidade(
            data: t.inicio, nome: t.nome, nominalAh: t.nominalAh, wh: t.whMedido, mah: t.mahMedido,
            duracao: t.duracao, potenciaMedia: t.potenciaMedia, socInicial: t.socInicial,
            cheiaNoInicio: t.completo, vFinal: t.ultimoV, motivo: motivo, pelaCarga: t.pelaCarga,
            perfil: perfilEmUso?.id)
        // já guardado do histórico (a mesma descarga): o teste fica no lugar dele
        var trocou = false
        if let velho = resultadoDaMesma(inicio: r.data, fim: r.data.addingTimeInterval(r.duracao), pelaCarga: t.pelaCarga) {
            resultados.removeAll { $0.id == velho.id }
            trocou = true
        }
        resultados.insert(r, at: 0)
        teste = nil
        salvaTeste()
        salvaResultados()
        atualizaTelaAcesa()
        avisar("Teste de capacidade terminou",
               "\(t.nome): \(Fmt.wh(r.wh)) · \(Fmt.mah(r.mah)). \(motivo)."
               + (trocou ? " Trocou o resultado da mesma descarga guardado do histórico." : ""))
    }

    func cancelarTeste() {
        teste = nil
        salvaTeste()
        atualizaTelaAcesa()
    }

    // MARK: Teste pelo histórico do ESP32

    /// Soma os registros do ESP32 desde o começo do teste e devolve o motivo do fim, se já acabou.
    @discardableResult
    private func somaPeloHistorico() -> String? {
        guard var x = teste, let seg = x.seg, let s0 = x.s0 else { return nil }
        let h = Historico.shared
        var wh = 0.0, mah = 0.0, segundos = 0.0
        var whE = 0.0, mahE = 0.0, segundosE = 0.0
        var menorV = x.vInicial, vFim = x.vInicial, vFimCarga = x.vInicial
        var ultimo: Registro?
        // sentido do teste: o da primeira atividade (ou o do começo, se começou carregando)
        var sentido: Int? = x.carregandoNoInicio == true ? 2 : nil      // 1 descarga, 2 carga
        var descarregou = false, carregou = false, encheu = false
        var fim: String?
        for r in h.registros where r.seg == seg && r.t > s0 {
            // pelo IP2366 (v9.5): carregando com a USB-A ligada continua sendo carga
            let entrando = r.ehCarga, saindo = !entrando && (r.descarregando || r.eBatSai > r.eBatEntra)
            if sentido == nil {
                if saindo { sentido = 1 } else if entrando { sentido = 2 }
            }
            if sentido == 1 && entrando && descarregou {     // voltou a carregar: a descarga acabou
                fim = vFim < Self.vVazia ? "Bateria vazia: o conversor desligou a saída"
                                         : "Começou a carregar antes de a bateria esvaziar"
                break
            }
            if sentido == 2 && saindo && carregou {          // começou a descarregar: a carga acabou
                fim = encheu ? "Carga completa" : "Começou a descarregar antes de a bateria encher"
                break
            }
            // o primeiro registro pode ter começado antes do teste: só a parte de dentro
            let frac = (r.inicioT < s0 && r.dur > 0) ? Double(r.t - s0) / Double(r.dur) : 1
            wh += Double(r.eBatSai) / 1000 * frac
            mah += Double(r.mahSai) * frac
            whE += Double(r.eBatEntra) / 1000 * frac
            mahE += Double(r.mahEntra) * frac
            let v = Double(r.vbat10mV) / 100
            if saindo {
                descarregou = true
                segundos += Double(r.dur) * frac
                if v > 5 {
                    menorV = min(menorV, v)
                    vFim = v
                }
            }
            if entrando {
                carregou = true
                segundosE += Double(r.dur) * frac
                if v > 5 { vFimCarga = v }
                if r.cheia { encheu = true }
            }
            ultimo = r
            if sentido == 2 && encheu { fim = "Carga completa"; break }
        }
        x.wh = wh
        x.mah = mah
        x.entrouWh = whE
        x.entrouMah = mahE
        x.segundosDescarregando = segundos
        x.segundosCarregando = segundosE
        x.menorVComCarga = menorV
        x.ultimoV = sentido == 2 ? vFimCarga : vFim
        if let u = ultimo, let d = h.data(seg: u.seg, s: u.t) { x.ultimaAtualizacao = d }
        if fim == nil, let agora = h.segAtual, agora != seg {
            fim = vFim < 17 ? "A bateria desligou (o ESP32 reiniciou depois de \(Fmt.v(vFim)))"
                            : "O ESP32 reiniciou no meio do teste (bateria retirada?)"
        }
        if fim == nil, sentido != 2, descarregou, vFim < Self.vVazia, let t = tel, !t.descarregando {
            fim = "Bateria vazia: o conversor desligou a saída"
        }
        if fim == nil, sentido == 2, carregou, let t = tel, t.cargaCompleta {
            fim = "Carga completa"
        }
        teste = x
        salvaTeste()
        return fim
    }

    /// Chamado a cada sincronização do histórico.
    private func avaliaTeste() {
        guard teste?.peloHistorico == true else { return }
        if let motivo = somaPeloHistorico() { terminarTeste(motivo: motivo) }
    }

    /// Uma descarga do histórico vira resultado de teste (para quando não deu para tocar em Começar).
    /// Um resultado já guardado da mesma descarga (ou carga): os intervalos se cruzam.
    func resultadoDaMesma(inicio: Date, fim: Date, pelaCarga: Bool) -> ResultadoCapacidade? {
        let f = max(fim, inicio.addingTimeInterval(60))
        return resultados.first { r in
            (r.pelaCarga ?? false) == pelaCarga && r.data < f && inicio < r.data.addingTimeInterval(max(60, r.duracao))
        }
    }

    func resultadoDaMesma(_ s: Sessao) -> ResultadoCapacidade? {
        guard let i = s.inicio else { return nil }
        return resultadoDaMesma(inicio: i, fim: s.fim ?? i.addingTimeInterval(TimeInterval(s.segundos)), pelaCarga: s.carga)
    }

    /// `trocar`: tira antes o resultado da mesma descarga (o app perguntou).
    func guardarComoTeste(_ s: Sessao, trocar: Bool = false) {
        if trocar, let velho = resultadoDaMesma(s) { resultados.removeAll { $0.id == velho.id } }
        let nominal = UserDefaults.standard.object(forKey: "ultimoNominal") as? Double ?? 4.0
        let ativos = s.registros.filter { s.carga ? $0.ehCarga : !$0.ehCarga }
        let segundos = ativos.reduce(0.0) { $0 + Double($1.dur) }
        let vFinal = ativos.last(where: { $0.vbat10mV > 0 }).map { Double($0.vbat10mV) / 100 } ?? 0
        // carga com a USB-A ligada: o líquido (o que entrou menos a estimativa do que saiu por ela)
        let wh = s.carga ? max(0, s.whBatEntrou - (s.usbA ? s.whBatSaiu : 0)) : s.whBatSaiu
        let mah = s.carga ? max(0, s.mahEntrou - (s.usbA ? s.mahSaiu : 0)) : s.mahSaiu
        let soc0 = s.socInicio ?? (s.carga ? 100 : 0)
        let encheu = s.registros.contains { $0.cheia }
        let r = ResultadoCapacidade(
            data: s.inicio ?? Date(), nome: resultados.first?.nome ?? "Bateria", nominalAh: nominal,
            wh: wh, mah: Double(mah), duracao: TimeInterval(s.segundos),
            potenciaMedia: segundos > 0 ? wh * 3600 / segundos : 0,
            socInicial: Double(soc0), cheiaNoInicio: s.carga ? soc0 <= 2 : soc0 >= 100,
            vFinal: vFinal,
            motivo: (s.carga ? (encheu ? "Guardado do histórico · carga completa" : "Guardado do histórico · carga sem completar")
                             : "Guardado do histórico") + (s.usbA ? " · com a USB-A (estimado)" : ""),
            pelaCarga: s.carga, perfil: s.perfil != 0 ? Int(s.perfil) : perfilEmUso?.id)
        resultados.insert(r, at: 0)
        resultados.sort { $0.data > $1.data }
        salvaResultados()
    }

    func apagarResultado(_ r: ResultadoCapacidade) {
        resultados.removeAll { $0.id == r.id }
        salvaResultados()
    }

    func usarComoCapacidade(_ r: ResultadoCapacidade, perfil id: Int) {
        guard let i = perfis.firstIndex(where: { $0.id == id }) else { return }
        // pela carga, os Wh incluem as perdas de carregar: usa os mAh na tensão nominal
        let wh = r.pelaCarga == true ? r.mah / 1000 * Self.tensaoNominal : r.wh
        perfis[i].medidaWh = wh
        // a média aprendida recomeça deste valor (as próximas descargas completas entram junto)
        perfis[i].aprendidas = [MedidaCapacidade(id: "r" + r.id.uuidString, wh: wh, data: r.data)]
    }

    // MARK: Capacidade aprendida (cada descarga completa: da bateria cheia até o conversor cortar)

    @Published var aprenderCapacidade: Bool = UserDefaults.standard.object(forKey: "aprenderCapacidade") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(aprenderCapacidade, forKey: "aprenderCapacidade")
            if aprenderCapacidade { aprendeCapacidadePeloHistorico() }
        }
    }
    static let maxAprendidas = 5

    /// Procura no histórico do ESP32 descargas completas (começou cheia, terminou com o conversor cortando)
    /// e põe a energia que saiu na média da bateria (as últimas 5). Cada descarga entra uma vez só.
    func aprendeCapacidadePeloHistorico() {
        guard aprenderCapacidade, perfisProntos else { return }
        let chave = "sessoesAprendidas"
        var vistas = Set(UserDefaults.standard.stringArray(forKey: chave) ?? [])
        var mudou = false
        for s in Historico.shared.sessoes where !s.carga && s.perfil != 0 {
            let id = "h\(s.seg)-\(s.id)"
            guard !vistas.contains(id) else { continue }
            guard let fim = s.fim, Date().timeIntervalSince(fim) > 180 else { continue }   // ainda pode continuar
            vistas.insert(id)
            mudou = true
            let desc = s.registros.filter { $0.eBatSai > $0.eBatEntra && $0.vbat10mV > 0 }
            guard let pri = desc.first, let ult = desc.last else { continue }
            let cheia = (s.socInicio ?? 0) >= 97 || Double(pri.vbat10mV) / 100 >= 20.3
            let cortou = Double(ult.vbat10mV) / 100 < Self.vVazia + 0.3
            guard cheia, cortou else { continue }
            // o que o próprio adaptador gastou nesse tempo também saiu da bateria (o ESP32 v10.5 desconta da %)
            let proprio = s.registros.reduce(0.0) { $0 + $1.whProprio }
            registraMedida(perfil: Int(s.perfil), id: id, wh: s.whBatSaiu + proprio, data: s.inicio ?? fim)
        }
        if mudou { UserDefaults.standard.set(Array(vistas), forKey: chave) }
    }

    /// Bateria de uma sessão do histórico escolhida à mão (nil = a que o ESP32 gravou). Se a descarga já estava
    /// na capacidade aprendida de outra bateria, sai de lá; a média é refeita com a bateria certa.
    func mudarBateria(_ s: Sessao, para id: Int?) {
        let chave = "h\(s.seg)-\(s.id)"
        for i in perfis.indices {
            guard var l = perfis[i].aprendidas, l.contains(where: { $0.id == chave }) else { continue }
            l.removeAll { $0.id == chave }
            perfis[i].aprendidas = l.isEmpty ? nil : l
            perfis[i].medidaWh = l.isEmpty ? nil : l.map(\.wh).reduce(0, +) / Double(l.count)
        }
        var vistas = Set(UserDefaults.standard.stringArray(forKey: "sessoesAprendidas") ?? [])
        vistas.remove(chave)
        UserDefaults.standard.set(Array(vistas), forKey: "sessoesAprendidas")
        Historico.shared.defineBateria(s, perfil: id.map { UInt8($0 & 0x0F) })   // refaz e reavalia
    }

    private func registraMedida(perfil id: Int, id idMedida: String, wh: Double, data: Date) {
        guard let i = perfis.firstIndex(where: { $0.id == id }) else { return }
        var p = perfis[i]
        let nominal = p.nominalAh * Self.tensaoNominal
        guard wh > nominal * 0.4, wh < nominal * 1.3 else { return }     // fora disso, não foi uma descarga inteira
        var l = p.aprendidas ?? []
        guard !l.contains(where: { $0.id == idMedida }) else { return }
        // a primeira vez: a medida que já estava (um teste) entra na média, até ser empurrada pelas novas
        if l.isEmpty, let m = p.medidaWh { l.append(MedidaCapacidade(id: "anterior", wh: m, data: .distantPast)) }
        l.append(MedidaCapacidade(id: idMedida, wh: wh, data: data))
        l.sort { $0.data < $1.data }
        l = Array(l.suffix(Self.maxAprendidas))
        p.aprendidas = l
        p.medidaWh = l.map(\.wh).reduce(0, +) / Double(l.count)
        perfis[i] = p
    }

    private func processaTeste(_ t: Telemetria) {
        guard let atual = teste, !atual.peloHistorico else { return }   // pelo histórico: soma em avaliaTeste
        var x = atual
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
        if let ant = x.ultimoContadorWhEntrou {
            let d = t.eEntrouBat - ant
            x.entrouWh = (x.entrouWh ?? 0) + (d >= 0 ? d : t.eEntrouBat)
        }
        if let ant = x.ultimoContadorMahEntrou {
            let d = t.mahEntrou - ant
            x.entrouMah = (x.entrouMah ?? 0) + (d >= 0 ? d : t.mahEntrou)
        }
        x.ultimoContadorWhEntrou = t.eEntrouBat
        x.ultimoContadorMahEntrou = t.mahEntrou
        if t.descarregando {
            x.segundosDescarregando += min(5, agora.timeIntervalSince(x.ultimaAtualizacao))
            x.menorVComCarga = min(x.menorVComCarga, t.vbat)
        }
        if t.carregando {
            x.segundosCarregando = (x.segundosCarregando ?? 0) + min(5, agora.timeIntervalSince(x.ultimaAtualizacao))
        }
        if t.acordado || t.vbat > 5 { x.ultimoV = t.vbat }
        x.ultimaAtualizacao = agora
        teste = x
        salvaTeste()

        // Pela carga: o IP2366 disse que completou.
        if x.pelaCarga, x.whMedido > 0.5, t.cargaCompleta {
            terminarTeste(motivo: "Carga completa")
            return
        }
        // A saída desligou com a bateria lá embaixo: acabou.
        if !x.pelaCarga, !t.descarregando, !t.carregando, x.wh > 0.5, t.vbat > 5, t.vbat < Self.vVazia {
            terminarTeste(motivo: "Bateria vazia: o conversor desligou a saída")
        }
    }

    /// Sem pacotes por um tempo durante o teste: se a tensão já estava baixa,
    /// a bateria provavelmente cortou (e levou o ESP32 junto).
    private func verificaSilencio() {
        guard let x = teste, !x.peloHistorico else { return }      // pelo histórico, longe é normal
        let silencio = Date().timeIntervalSince(x.ultimaAtualizacao)
        if silencio > 120, x.ultimoV < 17.0, x.wh > 0.5 {
            terminarTeste(motivo: "Bateria desligou (o conversor parou de responder com \(Fmt.v(x.ultimoV)))")
        }
    }

    func voltouAoApp() {
        emPrimeiroPlano = true
        // o relógio está com o adaptador: com o app do iPhone aberto, a vez é do iPhone
        if !bleConectado, central.state == .poweredOn { PonteRelogio.shared.pedirParaSoltar() }
        procura()
        registraInicio()
        completaAppNovo()
        verificaSilencio()
        atualizaTelaAcesa()
        conferePermissao()
        // o convite já cumpriu o papel: com o app aberto, a Live Activity começa sozinha
        Self.tiraConvite()
    }

    private static func tiraConvite() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["aovivo"])
    }

    /// App fechado, começou uma carga ou descarga, e a Apple não pôde começar a Live Activity (sem internet, por
    /// exemplo): vai uma notificação; o toque abre o app e ela começa.
    private func convidarAoVivo(_ t: Telemetria) {
        guard ativ.querConvite else { return }
        if prefsAlertas.convite {
            var texto = "Toque para ver ao vivo na tela de bloqueio."
            if t.socValida { texto += " Bateria em \(Fmt.pct(t.soc))." }
            avisar(Self.tituloInicio(t), texto, id: "aovivo")
        } else if prefsAlertas.inicio {
            avisar(Self.tituloInicio(t), t.socValida ? "Bateria em \(Fmt.pct(t.soc))." : "", id: "inicio")
        }
    }

    private static func tituloInicio(_ t: Telemetria) -> String {
        t.carregando ? "Carregando a bateria · \(Fmt.w(t.pUsbc))" : "Alimentando · \(Fmt.w(t.pPortas))"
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
        pacoteBruto = d
        if bleConectado { statusRemoto = nil }
        verificaWifi(t)
        if let b = t.histUltimo { Historico.shared.verificaNovo(b) }
        batidaLA()
        aprendeResistencia(t)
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
            // com sinal (+ entrando, − saindo): a bateria líquida e a USB-C; a USB-A só sai
            historico.append(Amostra(t: Date(), pBat: t.descarregando || t.carregando ? t.pBatLiq : 0,
                                     pUsbc: t.pUsbcSinal, pUsbA: t.pUsbA, soc: t.soc, vbat: t.vbat))
            if historico.count > 3600 { historico.removeFirst(historico.count - 3600) }
            processaTeste(t)

            let est = estimativa()
            for a in motor.processa(t, agora: Date(), tempoRestante: t.descarregando ? est?.tempo : nil) {
                if a.id == "inicio", ativ.avisaOComeco { continue }     // a Live Activity (ou o convite) já avisa
                avisar(a.titulo, a.texto, id: a.id)
            }
            if let d = motor.paraGuardar(Date()) { UserDefaults.standard.set(d, forKey: "motorSessao") }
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

    /// O relógio está ligado no adaptador: o iPhone não está sem notícia dele.
    func relogioAssumiu() { cancelaAvisoDeConexao() }

    // MARK: Internet (v9)

    private func atualizaConexao() {
        let c: Conexao = !bleConectado && remotoEstado == .conectado ? .internet : conexaoBLE
        if c != conexao { conexao = c }
    }

    /// Sem Bluetooth há 5 s, com o app aberto e a senha salva: entra pela internet.
    func avaliaRemoto() {
        let quer = usarInternet && emPrimeiroPlano && !bleConectado
            && Date().timeIntervalSince(bleCaiuEm ?? .distantPast) > 5
        switch remoto.estado {
        case .desligado, .erro:
            if quer, Date().timeIntervalSince(remotoTentouEm ?? .distantPast) > 10,
               let url = URL(string: siteURL.trimmingCharacters(in: .whitespaces)), url.scheme == "https" || url.scheme == "http" {
                remotoTentouEm = Date()
                remoto.conecta(site: url)
            }
        case .conectando, .conectado:
            if !quer { remoto.desconecta() }
        }
    }

    /// Botão "conectar agora" dos Ajustes (sem esperar os 10 s entre tentativas).
    func reconectarRemoto() {
        remotoTentouEm = nil
        if case .erro = remoto.estado { remoto.desconecta() }
        avaliaRemoto()
    }

    private var buscandoHist = false

    // MARK: Live Activity pela internet (v9.3)

    /// v9.3: o que o Worker conseguiu na última atualização pela Apple (visto pelo app pela internet).
    @Published private(set) var laRemota: String?

    static func textoLA(_ l: [String: Any]) -> String? {
        let cod = (l["cod"] as? NSNumber)?.intValue ?? 0
        let motivo = l["motivo"] as? String ?? ""
        let h = (l["hora"] as? NSNumber)?.doubleValue ?? 0
        guard h > 0 else { return nil }
        let quando = Date(timeIntervalSince1970: h).formatted(date: .omitted, time: .shortened)
        if cod == 200 { return "última atualização pela Apple às \(quando)" }
        var s = cod == 0 ? "a Apple não respondeu" : "a Apple recusou (\(cod)\(motivo.isEmpty ? "" : " " + motivo))"
        switch motivo {
        case "InvalidProviderToken", "MissingProviderToken": s += ": confira APNS_KEY, APNS_KEY_ID e APNS_TEAM_ID no Worker"
        case "TopicDisallowed", "BadTopic", "DeviceTokenNotForTopic": s += ": o app precisa da permissão de Push (App ID)"
        default: break
        }
        return s + " · \(quando)"
    }

    private var laAvisoEm = Date.distantPast
    private var laAvisoLocal: Bool?

    /// O app está atualizando a Live Activity sozinho (Bluetooth, ou aberto pela internet).
    private var laLocal: Bool { bleConectado || (remoto.estado == .conectado && emPrimeiroPlano) }

    /// Diz ao Worker o código da Live Activity e se ele deve atualizar (o app não está atualizando sozinho).
    /// `anterior` sem `token`: a atividade acabou.
    func avisaLA(token: String? = nil, anterior: String? = nil) {
        let atual = token ?? (anterior == nil ? ativ.tokenPush : nil)
        var j: [String: Any]
        if let atual {
            j = ["token": atual, "cap": capacidadeWh, "min": ativ.minutosDepois, "ble": laLocal]
            if let s = ativ.paraOWorker { j["ses"] = s }
        } else if let anterior {
            j = ["token": anterior, "fim": true]
        } else { return }
        laAvisoEm = Date()
        laAvisoLocal = atual != nil ? laLocal : nil
        mandaLA(j)
    }

    /// POST /la: a hora (8 bytes) | o JSON | a assinatura. `volta`: o código http (0 = não saiu daqui) e o JSON da resposta.
    private func mandaLA(_ j: [String: Any], volta: (@MainActor (Int, [String: Any]) -> Void)? = nil) {
        guard let k = Chaveiro.chaveAdaptador, let site = URL(string: siteURL.trimmingCharacters(in: .whitespaces)),
              let js = try? JSONSerialization.data(withJSONObject: j) else { volta?(0, [:]); return }
        let ms = UInt64(Date().timeIntervalSince1970 * 1000)
        var corpo = Data()
        for i in 0..<8 { corpo.append(UInt8((ms >> (8 * UInt64(i))) & 0xFF)) }
        corpo.append(js)
        var assinar = Data([0x4C])                              // "L"
        assinar.append(corpo)
        corpo.append(Data(HMAC<SHA256>.authenticationCode(for: assinar, using: SymmetricKey(data: k))))
        var req = URLRequest(url: site.appendingPathComponent("la"))
        req.httpMethod = "POST"
        req.httpBody = corpo
        req.timeoutInterval = 10
        // em segundo plano (o Bluetooth caiu, o app saiu da tela): pede uns segundos para terminar
        let caixa = TarefaFundo()
        caixa.id = UIApplication.shared.beginBackgroundTask(withName: "la") { caixa.termina() }
        URLSession.shared.dataTask(with: req) { d, r, _ in
            let cod = (r as? HTTPURLResponse)?.statusCode ?? 0
            Task { @MainActor in
                let o = d.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
                volta?(cod, o ?? [:])
                caixa.termina()
            }
        }.resume()
    }

    // MARK: Live Activity com o app fechado (1.3)

    /// Como está o começo pela Apple, para mostrar em Ajustes; nil = ainda não falou com o Worker.
    @Published private(set) var inicioLA: String?
    @Published private(set) var inicioPronto = false
    private var inicioMarca = ""
    private var inicioEm = Date.distantPast

    private var dadosInicio: [String: Any]? {
        guard let c = ativ.codigoInicio else { return nil }
        let ligada: Bool = ativ.automatica && ativ.permitidaNoSistema
        let cap: Double = (capacidadeWh * 10).rounded() / 10
        return ["inicio": c, "ligada": ligada, "cap": cap, "min": ativ.minutosDepois, "som": avisos]
    }

    /// Conta ao Worker o código de início e os ajustes: é com eles que a Apple começa a Live Activity com o app fechado.
    /// Só quando algo mudou, quando o último não chegou, ou a cada 6 h.
    func registraInicio() {
        guard let j = dadosInicio else {
            inicioLA = ativ.permitidaNoSistema ? "Ainda sem o código da Apple (só vem no app instalado pelo link)" : nil
            return
        }
        var marca = siteURL
        for k in j.keys.sorted() { marca += " \(j[k]!)" }
        let validade: TimeInterval = inicioPronto ? 21_600 : 20
        if marca == inicioMarca, Date().timeIntervalSince(inicioEm) < validade { return }
        inicioMarca = marca
        inicioEm = Date()
        mandaLA(j) { [weak self] cod, r in self?.respostaInicio(cod, r) }
    }

    private func respostaInicio(_ cod: Int, _ r: [String: Any]) {
        inicioPronto = cod == 200 && r["pronto"] as? Bool == true
        switch cod {
        case 200 where inicioPronto: inicioLA = nil
        case 200: inicioLA = "Faltam os segredos APNS_ no Worker"
        case 0: inicioLA = Chaveiro.chaveAdaptador == nil ? "Falta a chave do adaptador (Nome, Wi-Fi e internet)" : "Sem internet"
        case 400: inicioLA = "O Worker de batt.frx9.com é antigo: publique o worker.js novo"
        case 401: inicioLA = "A chave do app não é a do Worker"
        default: inicioLA = "O Worker respondeu \(cod)"
        }
    }

    /// Começou uma carga ou descarga com o app fechado: o Worker pede à Apple que comece a Live Activity neste iPhone.
    private func pedeInicio(_ s: AdaptadorAtributos.ContentState, _ t: Telemetria) {
        guard var j = dadosInicio, let d = try? JSONEncoder().encode(s), let cs = try? JSONSerialization.jsonObject(with: d) else {
            convidarAoVivo(t)
            return
        }
        j["comeca"] = true
        j["cs"] = cs
        j["titulo"] = Self.tituloInicio(t)
        j["texto"] = t.socValida ? "Bateria em \(Fmt.pct(t.soc))" : "Live Activity do adaptador"
        mandaLA(j) { [weak self] cod, r in
            guard let self else { return }
            self.respostaInicio(cod, r)
            if cod == 200, r["foi"] as? Bool == true { self.ativ.pedidoAceito(); return }
            if let m = r["motivo"] as? String, !m.isEmpty { self.inicioLA = "A Apple recusou o último pedido (\(m))" }
            self.convidarAoVivo(t)
        }
    }

    /// De tempos em tempos (e a cada pacote do Bluetooth): o Worker fica quieto só enquanto ouvir o app.
    func batidaLA() {
        guard ativ.tokenPush != nil else { return }
        let local = laLocal
        if local != laAvisoLocal || (local && Date().timeIntervalSince(laAvisoEm) > 50) { avisaLA() }
    }

    /// v9.2: pela internet, o histórico vem do Worker (o ESP32 manda junto com o estado). Baixa o que falta.
    private func histRemoto(_ h: [String: Any]) {
        guard !bleConectado else { return }
        let hs = Historico.shared
        hs.statusRemoto(h)
        let maior = (h["maior"] as? NSNumber)?.uint32Value ?? 0
        let menor = (h["menor"] as? NSNumber)?.uint32Value ?? 1
        guard !buscandoHist, maior > hs.ultimoSeq else { return }
        if hs.ultimoSeq == 0, !historicoCompleto { completaHistorico(); return }     // app novo: tudo o que o servidor tem
        buscandoHist = true
        Task { @MainActor [weak self] in
            defer { self?.buscandoHist = false }
            var desde = max(hs.ultimoSeq + 1, menor)
            for _ in 0..<20 {
                guard let self, !self.bleConectado, let r = await self.remoto.buscaHist(desde: desde) else { return }
                hs.recebeuRemoto(r.regs, status: r.hist)
                if !r.mais || r.regs.isEmpty { return }
                desde = hs.ultimoSeq + 1
            }
        }
    }

    private func remotoMudou(_ e: Remoto.Estado) {
        remotoEstado = e
        vigiaRemoto?.cancel()
        vigiaRemoto = nil
        if e != .conectado { statusRemoto = nil; remotoVistoEm = nil }
        if e == .conectado {
            // v9.1: sem o "último desejo" do MQTT, a queda do adaptador aparece pelo silêncio (30 s sem nada)
            vigiaRemoto = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    guard let self, !Task.isCancelled else { return }
                    if self.statusRemoto == "ativo", let v = self.remotoVistoEm, Date().timeIntervalSince(v) > 30 {
                        self.statusRemoto = "offline"
                    }
                }
            }
        }
        if e == .conectado { cancelaAvisoDeConexao() }
        atualizaConexao()
    }

    private func recebeuRemoto(_ d: Data, aoVivo: Bool) {
        guard !bleConectado else { return }
        if aoVivo {
            remotoVistoEm = Date()
            if statusRemoto == "offline" { statusRemoto = "ativo" }
            recebeu(d)
        } else if let t = Telemetria.parse(d) {
            // retido: o último estado guardado no broker (pode ser antigo). Só mostra; não entra
            // no gráfico, nos avisos nem no teste de capacidade.
            tel = t
            pacoteBruto = d
            dormindo = t.vaiDormir
        }
    }

    private func recebeuStatusRemoto(_ j: [String: Any], aoVivo: Bool) {
        guard !bleConectado else { return }
        var e = j["estado"] as? String
        let h = (j["hora"] as? NSNumber)?.doubleValue ?? 0
        if e == "ativo" {
            // o Worker grava a hora de cada envio; parado há mais de 30 s = o adaptador saiu da internet
            if h > 1_600_000_000, Date().timeIntervalSince1970 - h > 30 { e = "offline" }
            else { remotoVistoEm = Date() }
        }
        statusRemoto = e
        if e == "dormindo" {
            dormindo = true
            if let h = (j["hora"] as? NSNumber)?.doubleValue, h > 1_600_000_000 {
                ultimoPacote = Date(timeIntervalSince1970: h)
            }
        } else if e == "ativo" {
            dormindo = tel?.vaiDormir ?? false
        }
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

    /// 1.3: o iOS abriu o app em segundo plano por causa do adaptador: devolve a conexão (ou o pedido dela) que guardou.
    /// Vem antes do `centralManagerDidUpdateState`, que continua daqui.
    func centralManager(_ c: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let p = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first else { return }
        peripheral = p
        p.delegate = self
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        if c.state == .poweredOn {
            conexaoBLE = .procurando
            procura()
        } else {
            if bleConectado {
                soltou()
                batidaLA()
            }
            conexaoBLE = .bluetoothDesligado
            peripheral = nil                 // deixa de valer; o identificador guardado traz de volta
        }
        atualizaConexao()
    }

    private static let chavePeriferico = "adaptadorBLE"

    /// O pedido de conexão fica com o iOS até o adaptador aparecer, sem prazo e sem gastar a busca; é ele que acorda o
    /// app. A busca serve para achar na primeira vez, e com o app na tela, se o iPhone tiver esquecido o aparelho.
    func procura() {
        guard central.state == .poweredOn, !bleConectado else { return }
        if peripheral == nil, let s = UserDefaults.standard.string(forKey: Self.chavePeriferico), let id = UUID(uuidString: s) {
            peripheral = central.retrievePeripherals(withIdentifiers: [id]).first
        }
        if let p = peripheral {
            p.delegate = self
            if p.state == .connected {           // o iOS manteve a conexão: falta só reencontrar os canais
                central.stopScan()
                p.discoverServices([svcUUID])
                return
            }
            central.connect(p)
        }
        if peripheral == nil || emPrimeiroPlano { central.scanForPeripherals(withServices: [svcUUID]) } else { central.stopScan() }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        c.stopScan()
        if let velho = peripheral, velho.identifier != p.identifier { c.cancelPeripheralConnection(velho) }
        peripheral = p
        p.delegate = self
        conexaoBLE = .conectando
        atualizaConexao()
        c.connect(p)
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        c.stopScan()
        peripheral = p
        p.delegate = self
        UserDefaults.standard.set(p.identifier.uuidString, forKey: Self.chavePeriferico)
        conexaoBLE = .conectando
        atualizaConexao()
        p.discoverServices([svcUUID])
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral,
                        error: Error?) {
        guard p.identifier == peripheral?.identifier else { return }     // um que já foi trocado por outro
        soltou()
        conexaoBLE = .procurando
        atualizaConexao()
        desconectouEm = Date()
        batidaLA()                           // v9.3: o Worker volta a atualizar a Live Activity
        agendaAvisoDeConexao()
        // Volta a conectar sozinho quando o conversor reaparecer (vale em segundo plano).
        c.connect(p)
    }

    /// A conexão acabou: ele sumiu, dormiu, ou o Bluetooth do iPhone foi desligado.
    private func soltou() {
        cmdChar = nil
        histChar = nil
        wifiChar = nil
        procurandoRedes = false
        if progressoTexto != nil {
            filaTexto = []
            progressoTexto = nil
            erro = "A conexão caiu no meio do envio do texto."
        }
        Historico.shared.desconectou()
        bleConectado = false
        bleCaiuEm = Date()
        ativ.semConexao()
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral,
                        error: Error?) {
        conexaoBLE = .procurando
        atualizaConexao()
        procura()                            // pede de novo (o pedido não tem prazo)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        p.services?.filter { $0.uuid == svcUUID }.forEach {
            // As duas. Esquecer uma aqui deixa ela nil para sempre.
            // (O workflow de build confere que todo UUID declarado está nesta lista.)
            p.discoverCharacteristics([telUUID, cmdUUID, histUUID, wifiUUID], for: $0)
        }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService,
                    error: Error?) {
        for ch in s.characteristics ?? [] {
            if ch.uuid == cmdUUID {
                cmdChar = ch
                bleConectado = true          // antes do enviarPerfis: ele escreve pelo Bluetooth
                remoto.desconecta()
                enviarPerfis()
            }
            if ch.uuid == wifiUUID {
                wifiChar = ch
                p.setNotifyValue(true, for: ch)
            }
            if ch.uuid == histUUID {
                histChar = ch
                // o histórico começa quando a assinatura confirmar; se o iOS a manteve, já está
                if ch.isNotifying { ligaHistorico(p, ch) } else { p.setNotifyValue(true, for: ch) }
            }
            if ch.uuid == telUUID {
                p.setNotifyValue(true, for: ch)
                p.readValue(for: ch)
            }
        }
        bleConectado = true
        central.stopScan()
        conexaoBLE = .conectado
        remoto.desconecta()                  // perto: o Bluetooth manda
        atualizaConexao()
        cancelaAvisoDeConexao()
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic,
                    error: Error?) {
        guard let d = ch.value else { return }
        // v9: a lista de redes vem pelo canal do histórico (10/11/12); tem de ser vista antes do histórico
        if ch.uuid == histUUID, let t = d.first, (0x10...0x12).contains(t) { recebeuRedes(d); return }
        if ch.uuid == histUUID { Historico.shared.recebeu(d); return }
        if ch.uuid == wifiUUID { recebeuRedes(d); return }
        guard ch.uuid == telUUID else { return }
        recebeu(d)
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor ch: CBCharacteristic, error: Error?) {
        guard ch.uuid == histUUID, ch.isNotifying, error == nil else { return }
        ligaHistorico(p, ch)
    }

    private func ligaHistorico(_ p: CBPeripheral, _ ch: CBCharacteristic) {
        Historico.shared.conectou { [weak p] dado in
            guard let p, p.state == .connected else { return }
            p.writeValue(dado, for: ch, type: .withResponse)
        }
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor ch: CBCharacteristic, error: Error?) {
        if ch.uuid == cmdUUID, progressoTexto != nil {
            if let e = error {
                filaTexto = []
                progressoTexto = nil
                erro = "O texto não chegou: \(e.localizedDescription)"
            } else {
                mandaProximoTexto()
            }
            return
        }
        if let e = error { erro = "Comando não chegou: \(e.localizedDescription)" }
    }
}

/// Tarefa de segundo plano que termina uma vez só (pela resposta ou pelo prazo do iOS).
final class TarefaFundo {
    var id: UIBackgroundTaskIdentifier = .invalid
    func termina() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
