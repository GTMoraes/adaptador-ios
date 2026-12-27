import CoreBluetooth
import Foundation

/// Bluetooth direto do relógio com o adaptador.
///
/// O adaptador aceita uma conexão e some da busca enquanto ela dura: com o iPhone ligado nele, o relógio não o acha, e o
/// caminho é o iPhone. Pelo mesmo motivo, o relógio solta o adaptador ao sair da tela.
@MainActor
final class Radio: NSObject {
    var recebeu: (Data) -> Void = { _ in }
    var ligou: () -> Void = {}
    var caiu: () -> Void = {}
    /// Por que não dá para procurar (Bluetooth desligado, sem permissão).
    private(set) var impedimento: String?
    /// O último pacote inteiro.
    private(set) var ultimo = Date.distantPast

    // Os mesmos do ESP32 e do Conversor.swift (o workflow confere).
    private let svcUUID = CBUUID(string: "A1D50001-7C3E-4B8A-9D2F-5E6C0B4A3D21")
    private let telUUID = CBUUID(string: "A1D50002-7C3E-4B8A-9D2F-5E6C0B4A3D21")
    private let cmdUUID = CBUUID(string: "A1D50003-7C3E-4B8A-9D2F-5E6C0B4A3D21")

    private var central: CBCentralManager?
    private var adaptador: CBPeripheral?
    private var comando: CBCharacteristic?
    private var querendo = false
    private var conectandoDesde: Date?
    private var escrita: CheckedContinuation<Bool, Never>?
    private var escritaNumero = 0
    /// O maior pacote visto: um aviso menor veio cortado pelo tamanho da conexão, e aí o relógio lê o valor inteiro.
    private var inteiro = 0
    private var lendoDesde: Date?

    var ligado: Bool { adaptador?.state == .connected && comando != nil }

    /// Pode ser chamado quantas vezes for: só começa o que ainda não começou.
    func procurar() {
        querendo = true
        guard let central else {
            central = CBCentralManager(delegate: self, queue: .main)      // aqui o relógio pede a permissão
            return
        }
        guard central.state == .poweredOn else { return }
        if ligado {
            // ligado e mudo (o adaptador manda um pacote por segundo): começa de novo
            guard Date().timeIntervalSince(max(ultimo, conectandoDesde ?? .distantPast)) > 12 else { return }
            largar()
        }
        if let a = adaptador {
            // caiu sem avisar, ou a conexão não anda (o iPhone pegou o adaptador antes)
            let demorou = Date().timeIntervalSince(conectandoDesde ?? .distantPast) > 8
            guard a.state == .disconnected || demorou else { return }
            largar()
        }
        if !central.isScanning { central.scanForPeripherals(withServices: [svcUUID]) }
    }

    /// Para a busca, mas não larga o adaptador se já o tem.
    func descansar() {
        guard !ligado else { return }
        querendo = false
        central?.stopScan()
        if adaptador != nil { largar() }
    }

    /// Para tudo e devolve o adaptador, para o iPhone poder conectar.
    func soltar() {
        querendo = false
        central?.stopScan()
        largar()
    }

    /// Manda o comando e espera o adaptador confirmar que recebeu.
    func mandar(_ dados: Data) async -> Bool {
        guard ligado, let a = adaptador, let c = comando, escrita == nil else { return false }
        escritaNumero += 1
        let numero = escritaNumero
        return await withCheckedContinuation { k in
            escrita = k
            a.writeValue(dados, for: c, type: .withResponse)
            Task {
                try? await Task.sleep(for: .seconds(4))
                if numero == self.escritaNumero { self.terminarEscrita(false) }
            }
        }
    }

    private func terminarEscrita(_ ok: Bool) {
        let k = escrita
        escrita = nil
        k?.resume(returning: ok)
    }

    private func largar() {
        if let a = adaptador { central?.cancelPeripheralConnection(a) }
        esquecer()
    }

    private func esquecer() {
        adaptador?.delegate = nil
        adaptador = nil
        comando = nil
        conectandoDesde = nil
        lendoDesde = nil
        terminarEscrita(false)
    }
}

// A central foi criada com a fila principal: tudo aqui chega nela.
extension Radio: CBCentralManagerDelegate, CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        switch c.state {
        case .poweredOn:    impedimento = nil
        case .poweredOff:   impedimento = "o Bluetooth do relógio está desligado"
        case .unauthorized: impedimento = "libere o Bluetooth para o Adaptador nos Ajustes do relógio"
        case .unsupported:  impedimento = "este relógio não tem o Bluetooth necessário"
        default: break
        }
        if c.state == .poweredOn, querendo { procurar() }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard adaptador == nil, querendo else { return }
        c.stopScan()
        adaptador = p
        conectandoDesde = Date()
        p.delegate = self
        c.connect(p)
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        p.discoverServices([svcUUID])
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) { perdeu(p) }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) { perdeu(p) }

    private func perdeu(_ p: CBPeripheral) {
        guard p == adaptador else { return }          // o que já foi solto
        esquecer()
        caiu()
        if querendo { procurar() }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        for s in p.services ?? [] where s.uuid == svcUUID {
            p.discoverCharacteristics([telUUID, cmdUUID], for: s)
        }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        for ch in s.characteristics ?? [] {
            if ch.uuid == cmdUUID { comando = ch }
            if ch.uuid == telUUID {
                p.setNotifyValue(true, for: ch)
                p.readValue(for: ch)
            }
        }
        if ligado { ligou() }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        guard ch.uuid == telUUID, let d = ch.value, !d.isEmpty else { return }
        if d.count < max(inteiro, Telemetria.tamanho) {
            // a leitura traz o valor inteiro; uma de cada vez
            if Date().timeIntervalSince(lendoDesde ?? .distantPast) > 3 {
                lendoDesde = Date()
                p.readValue(for: ch)
            }
            return
        }
        inteiro = d.count
        lendoDesde = nil
        ultimo = Date()
        recebeu(d)
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor ch: CBCharacteristic, error: Error?) {
        if ch.uuid == cmdUUID { terminarEscrita(error == nil) }
    }
}
