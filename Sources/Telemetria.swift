import Foundation
import SwiftUI

/// Um pacote do ESP32 (característica a1d50002), v1: 58 bytes, little-endian.
/// O layout é o do FASE2.md e do firmware fase2-telemetria.ino.
struct Telemetria: Equatable {
    var flags: UInt8 = 0
    var seq: Int = 0
    var vbat: Double = 0        // V
    var ibat: Double = 0        // A (módulo; o sentido vem dos flags)
    var vsys: Double = 0        // V, porta USB-C
    var isys: Double = 0        // A, porta USB-C
    var pUsbc: Double = 0       // W, porta USB-C
    var s31: UInt8 = 0
    var s32: UInt8 = 0
    var s33: UInt8 = 0
    var s34: UInt8 = 0
    var soc: Double = 0         // %
    var pctOriginal: Int = 0    // % que o firmware original mostraria
    var link: UInt8 = 0
    var eSaiuBat: Double = 0    // Wh, desde que a bateria foi encaixada (ou desde o "zerar")
    var eEntrouBat: Double = 0
    var eSaiuC: Double = 0
    var eEntrouC: Double = 0
    var mahSaiu: Double = 0
    var mahEntrou: Double = 0
    var uptimeU2: Int = 0       // s
    var vadc: Double = 0        // V, medida pelo próprio U2
    var idadeMs: Int = 0
    /// Vezes que o ESP32 reiniciou o U2 (firmware v5). nil = ESP32 antigo.
    var u2Reinicios: Int? = nil
    /// Motivo do último reset do U2 e reinícios quentes (U2 v3.2 + ESP32 v5). nil = sem a informação.
    var u2Partida: Int? = nil
    /// OLED do ESP32 (v5.2): 0 nada, 1 painel, 2 gráfico, 3 alternando. nil = ESP32 antigo.
    var oledModo: Int? = nil
    var oledAvisos: Bool? = nil
    /// Diagnóstico dos fios 3 e 4 (v5.2): bits 0/1 bordas nos últimos 2 s, 2/3 já vistas, 4 último sono só pelo relógio.
    var diag: Int? = nil
    var fio3Agora: Bool { (diag ?? 0) & 0x01 != 0 }
    var fio4Agora: Bool { (diag ?? 0) & 0x02 != 0 }
    var fio3Visto: Bool { (diag ?? 0) & 0x04 != 0 }
    var fio4Visto: Bool { (diag ?? 0) & 0x08 != 0 }
    var ultimoSonoSoRelogio: Bool { (diag ?? 0) & 0x10 != 0 }
    /// ESP32 v8.1: o que impediu armar os fios no último sono (bits 0–3) e sonos sem os fios desde que ligou.
    var sonoFios: Int? = nil
    /// ESP32 v8.1: duração do último sono (s).
    var sonoDuracaoS: Int? = nil
    /// ESP32 v9: Wi-Fi (bytes 84–97). nil = ESP32 sem Wi-Fi.
    var wifi: Int? = nil
    var wifiRede: Int? = nil
    var wifiRSSI = 0
    var apClientes = 0
    var apMinRestantes = 0
    var apMin = 60
    var wifiCfgVersao = 0
    var ip = ""
    var mqttErro = 0
    var heapKb = 0
    /// ESP32 v9: última tentativa de entrar numa rede (0 ok, 1 senha errada, 2 rede não achada, 3 sem resposta).
    var wifiFalha = 0
    var wifiFalhaRede = 0
    /// ESP32 v9: Wi-Fi desligado pelo app (comando 79).
    var wifiDesligadoApp = false
    /// ESP32 v9: potência dos rádios escolhida (0 normal, 1 máxima no uso, 2 máxima sempre) e se está na máxima agora.
    var radioModo: Int? = nil
    var radioNaMaxima = false
    /// ESP32 v9: diagnóstico do TLS do MQTT (códigos do esp-tls e do mbedTLS), memória livre e servidor em uso.
    var tlsErro = 0
    var mbedErro = 0
    var heapLivreKb: Int? = nil
    var mqttViaLocal = false
    /// v9.1: 2 = manda ao Worker por http assinado (tlsErro passa a ser o último código HTTP).
    var mqttVia = 0
    var envioHttp: Bool { mqttVia == 2 }
    /// v9.3: segundos entre os registros do histórico (byte 103; nil = firmware antigo, 1 por minuto).
    var registroS: Int? = nil
    /// ESP32 v9.4: USB-A, medida pelo ADC do U2 (ela não passa pelo IP2366). nil = firmware sem ela.
    var usbaV: Double? = nil
    var usbaA = 0.0
    var usbaEmUso = false
    /// Média de 10 s do sensor de corrente da USB-A (mA), mesmo com nada ligado: diagnóstico.
    var usbaMediaMA: Double? = nil
    /// Wh que saíram pela USB-A e Wh estimados que saíram da bateria por ela (já somados em `eSaiuBat`).
    var eSaiuA = 0.0
    var eSaiuBatA = 0.0
    /// Eficiência estimada do regulador de 5 V da USB-A (ninguém mede a corrente da bateria nela).
    static let eficUsbA = 0.88
    /// ESP32 v9.6: segundos acordado e dormindo desde que a bateria foi encaixada (ou o ESP32 reiniciou).
    var segAcordado: Int? = nil
    var segDormindo = 0
    /// Minutos parado (sem carga, descarga nem USB-A); 0 = em uso.
    var repousoMin = 0
    /// Última correção da % pela tensão em repouso (de → para, há quantos minutos); nil = nenhuma.
    var correcaoDe: Int? = nil
    var correcaoPara = 0
    var correcaoHaMin = 0
    /// ESP32 v9.7: saída USB-C (0 nunca mexida, 1 ligada, 2 desligada); nil = ESP32 antigo.
    var usbcModo: Int? = nil
    /// O U2 v3.4 aperta o botão do conversor (é ele que liga e desliga a USB-C).
    var usbcU2Aperta = false
    var usbcFalhou = false
    var usbcOcupado = false
    /// Minutos até o ESP32 dormir se nada mudar; 0xFE não dorme (USB-C desligada), 0xFF acordado por outro motivo.
    var sonoEmMinRaw: Int? = nil
    var esp32v97: Bool { usbcModo != nil }
    /// ESP32 v9.8: toques de verdade no botão contados pelo U2 (0-15, recomeçam) e diagnóstico da linha.
    var btnToques: Int? = nil
    var btnDuplos = 0
    var btnLinhaAlta = false
    var btnSoltoConhecido = false
    var btnSoltoAlto = false
    var btnEmpurrou = false
    /// Registradores do IP2366 lidos pelo U2 v3.5 (só leitura): 0x00, 0x02, 0x03, 0x0B; nil = não lidos.
    var ipRegs: RegsIP? = nil
    var esp32v98: Bool { btnToques != nil }
    /// ESP32 v10: transistor do pino 10 em paralelo com o botão da placa principal (quem aperta de verdade).
    /// fioToques = toques do ESP32 que a telinha contou; fioOk = confirmado; fioFalhou = a telinha não contou o último.
    var fioToques: Int? = nil
    var fioOk = false
    var fioFalhou = false
    var fioConferindo = false
    /// ESP32 v10.2: aceita o "desligar e ligar" (4C 03); bit 7 do byte 145.
    var usbcReinicia = false
    var usbcControle: Bool { usbcModo != nil && usbcU2Aperta }
    /// Desligada por você (app ou dois toques no botão) ou sozinha (v10.5).
    var usbcDesligada: Bool { usbcModo == 2 || usbcDesligouSozinha }
    /// ESP32 v10.5: a USB-C desliga sozinha quando o aparelho termina (média abaixo de 0,4 W por 15 min).
    /// `usbcAutomatica` é a chave (nil = ESP32 antigo); `usbcAutoEmMin`, quanto falta se continuar assim.
    var usbcAutomatica: Bool? = nil
    var usbcDesligouSozinha = false
    var usbcAutoEmMin: Int? = nil
    /// ESP32 v10.5: o que o próprio adaptador gasta agora (W; nil = ESP32 antigo) e desde que a bateria foi encaixada
    /// (Wh). Estimado: não passa por nenhum contador, mas sai da bateria.
    var proprioW: Double? = nil
    var proprioWh = 0.0
    var tlsDiagnostico: String? {
        if envioHttp {
            switch tlsErro {
            case 0, 200: return nil
            case 301, 302, 307, 308:
                return "HTTP \(tlsErro): o Cloudflare mandou para https (desligue \"Always Use HTTPS\"; veja o FASE2.md)"
            case 401: return "HTTP 401: a chave do adaptador não é a mesma do Worker (segredo CHAVE)"
            case 404: return "HTTP 404: endereço errado (termina em /e?)"
            case 500: return "HTTP 500: falta no Worker o segredo CHAVE ou a ligação DB (banco D1)"
            case 502: return "HTTP 502: o banco D1 do Worker falhou"
            default: return "HTTP \(tlsErro)"
            }
        }
        guard tlsErro != 0 || mbedErro != 0 else { return nil }
        var s = String(format: "TLS 0x%X · mbedTLS -0x%X", tlsErro, mbedErro)
        switch mbedErro {
        case 0x2700: s += " (certificado não conferiu)"
        case 0x7780: s += " (o servidor recusou)"
        case 0x0010, 0x3F80, 0x2880, 0x4D80, 0x6F80, 0x7F00: s += " (faltou memória)"
        case 0x0050, 0x004C, 0x0052: s += " (a conexão caiu)"
        default: break
        }
        return s
    }
    /// 0 desligado, 1 procurando/conectando, 2 na rede, 3 rede própria.
    var wifiModo: Int { (wifi ?? 0) & 3 }
    var mqttConectado: Bool { (wifi ?? 0) & 4 != 0 }
    var horaCerta: Bool { (wifi ?? 0) & 8 != 0 }
    var usaRedes: Bool { (wifi ?? 0) & 16 != 0 }
    var redePropriaLigada: Bool { (wifi ?? 0) & 32 != 0 }
    var mqttPausado: Bool { (wifi ?? 0) & 64 != 0 }
    var mqttSemSenha: Bool { (wifi ?? 0) & 128 != 0 }
    var mqttErroTexto: String? {
        if envioHttp {
            switch mqttErro {
            case 1: return "falta a chave ou o endereço"
            case 2: return "chave recusada"
            case 3: return "sem memória"
            case 4: return "não achou o endereço"
            case 5: return "resposta inesperada do servidor"
            case 6: return "o servidor não respondeu"
            default: return nil
            }
        }
        switch mqttErro {
        case 1: return "falta a senha"
        case 2: return "usuário ou senha recusados"
        case 3: return "sem memória para a conexão segura"
        case 4: return "não achou o servidor"
        case 5: return "erro na conexão segura (certificado?)"
        case 6: return "a conexão caiu"
        default: return nil
        }
    }
    var sonoSemFiosVezes: Int { (sonoFios ?? 0) >> 4 }
    /// Por que o último sono foi só pelo relógio, em palavras.
    var sonoMotivo: String? {
        guard let f = sonoFios, f & 0x0F != 0 else { return nil }
        var p: [String] = []
        if f & 0x04 != 0 { p.append("pino 3 preso em baixo") } else if f & 0x01 != 0 { p.append("barulho no pino 3") }
        if f & 0x08 != 0 { p.append("pino 4 preso em baixo") } else if f & 0x02 != 0 { p.append("barulho no pino 4") }
        return p.joined(separator: " e ")
    }
    /// ESP32 v7: telas do revezamento (bit0 painel, bit1 gráfico, bit2 energia, bit3 USB-C, bit4 texto),
    /// segundos de cada, brilho (0-255), texto ao encaixar a bateria (dezenas de segundos) e CRC do texto (0 = nenhum).
    var telas: Int? = nil
    var cicloS: Int? = nil
    var brilho: Int? = nil
    var partida10s: Int? = nil
    var textoCRC: Int? = nil
    /// ESP32 v8: ventoinha (modo pedido e o modo no U2; nil no U2 = U2 sem a função), versão do U2,
    /// gravação do U2 pelo SWD, % pela energia (então `soc` passa a ser essa) e a energia restante.
    var esp32v8 = false
    var ventoinhaPedida: Int? = nil
    var ventoinhaNoU2: Int? = nil
    var ventoinhaAutoQuer = false
    var pctNaTelaDoConversor = false
    var u2Versao: Int? = nil
    var u2Grava = 0
    var u2GravaPct = 0
    var socPelaEnergia = false
    /// 1 começou pela tensão, 2 contando desde a carga completa, 3 desde o corte da descarga,
    /// 4 (v9.6) corrigida pela tensão depois de um descanso (v10.5: também em uso)
    var socRef = 0
    /// a % do U2, pela tensão (guardada quando `soc` é a pela energia)
    var socTensao: Double? = nil
    var restanteWh: Double? = nil
    /// ESP32 v8: bateria em uso (id do perfil), detectar sozinho, a medida confirma a bateria,
    /// resistência medida e capacidade estimada.
    var perfilId: Int? = nil
    var perfilAuto = false
    var perfilConfirmado = false
    var rMohm: Int? = nil
    var rAmostras = 0
    var capEstAh: Double? = nil
    /// ESP32 v6.1: a tela (OLED) respondeu no I2C na partida? nil = firmware sem o teste.
    var oledResponde: Bool? { (diag ?? 0) & 0x20 != 0 ? (diag ?? 0) & 0x40 != 0 : nil }
    /// ESP32 v6: intervalo da checagem pelo relógio (min) e byte baixo do último registro do histórico.
    var intervaloMin: Int? = nil
    var histUltimo: UInt8? = nil
    /// Reinícios do U2 sem perder a % e os contadores (watchdog, pino ou comando).
    var u2ReiniciosQuentes: Int? { u2Partida.map { $0 >> 8 } }
    /// Texto do motivo do último reset do U2.
    var u2MotivoReset: String? {
        guard let p = u2Partida else { return nil }
        let f = p & 0xFF
        if f & 0x20 != 0 { return "watchdog (travou e voltou sozinho)" }
        if f & 0x10 != 0 { return "comando de reinício ou gravação" }
        if f & 0x08 != 0 { return "bateria encaixada" }
        if f & 0x04 != 0 { return "pino de reset" }
        if f & 0x02 != 0 { return "option bytes" }
        return "desconhecido"
    }

    var acordado: Bool      { flags & 0x01 != 0 }
    var telaLigada: Bool    { flags & 0x02 != 0 }
    var ventoinha: Bool     { flags & 0x04 != 0 }
    var luzDeFundo: Bool    { flags & 0x10 != 0 }
    var socValida: Bool     { flags & 0x20 != 0 || socPelaEnergia }
    /// Saindo pela USB-C (o IP2366 diz) ou pela USB-A (v9.4).
    var descarregando: Bool { flags & 0x40 != 0 || (usbaEmUso && flags & 0x80 == 0) }
    var carregando: Bool    { flags & 0x80 != 0 }
    var cargaCompleta: Bool { carregando && (s31 & 0x10) != 0 }
    var dadosFrescos: Bool  { link & 0x01 != 0 }
    var modoSWD: Bool       { link & 0x02 != 0 }
    /// Rótulo, ícone e cor do estado. Com a carga completa e o carregador ainda ligado,
    /// o IP2366 continua dizendo "carregando" com 0 A: aí o certo é "Bateria cheia".
    var cheiaNoCarregador: Bool { estado == .carregando && cargaCompleta }
    var rotuloEstado: String {
        if cheiaNoCarregador { return "Bateria cheia" }
        if soUsbA { return "Alimentando pela USB-A" }
        return estado.rotulo
    }
    /// Segunda linha do estado (v9.5), em vez de emendar na primeira: a USB-A ligada junto com a carga
    /// (ou com a bateria cheia no carregador), ou as duas portas saindo.
    var rotuloEstado2: String? {
        guard usbaEmUso else { return nil }
        if carregando { return "USB-A ligada" }
        if flags & 0x40 != 0 { return "pela USB-C e pela USB-A" }
        return nil
    }
    var iconeEstado: String { cheiaNoCarregador ? "checkmark.circle.fill" : estado.icone }
    var corEstado: Color { cheiaNoCarregador ? .green : estado.cor }

    /// Último pacote antes do sono profundo do ESP32 (tudo parado).
    var vaiDormir: Bool     { link & 0x04 != 0 }
    /// O ESP32 reiniciou o U2 (a telinha) no último minuto, porque ele parou de responder.
    var u2ReiniciadoAgora: Bool { link & 0x08 != 0 }

    /// Potência líquida da bateria (W, com sinal: + entrando, − saindo): o que o IP2366 mede menos a
    /// estimativa da USB-A. Carregando com a USB-A ligada, é o que sobra (pode até ficar negativo).
    var pBatLiq: Double {
        let ip = carregando ? pBatIP : (flags & 0x40 != 0 ? -pBatIP : 0)
        return ip - (usbaEmUso ? pUsbA / Self.eficUsbA : 0)
    }
    /// Potência na bateria (W, sem sinal): a líquida.
    var pBat: Double { abs(pBatLiq) }
    /// Só o que o IP2366 mede (USB-C).
    var pBatIP: Double { vbat * ibat }
    /// Corrente da bateria (líquida, com a estimativa da USB-A).
    var ibatTotal: Double { bateriaEstimada && vbat > 5 ? pBat / vbat : ibat }
    /// Parte da potência da bateria é estimada (a USB-A em uso).
    var bateriaEstimada: Bool { usbaEmUso }
    /// USB-C com sinal: + entrando (carregador), − saindo (aparelho).
    var pUsbcSinal: Double { carregando ? pUsbc : (flags & 0x40 != 0 ? -pUsbc : 0) }

    /// W saindo pela USB-A (só com algo ligado nela).
    var pUsbA: Double { usbaEmUso ? (usbaV ?? 0) * usbaA : 0 }
    /// Só a USB-A: o IP2366 nem carrega nem descarrega.
    var soUsbA: Bool { usbaEmUso && flags & 0xC0 == 0 }
    /// W nas portas: entrando pela USB-C na carga; saindo pela USB-C e pela USB-A no resto.
    var pPortas: Double { carregando ? pUsbc : pUsbc + pUsbA }
    /// Wh que saíram pelas portas (USB-C e USB-A).
    var eSaida: Double { eSaiuC + eSaiuA }

    /// Eficiência da conversão: saindo = USB-C / bateria; carregando = bateria / USB-C.
    /// Só com potência suficiente para a conta fazer sentido, e só o caminho do IP2366 (a USB-A é estimada).
    var eficiencia: Double? {
        if flags & 0x40 != 0, pBatIP > 3, pUsbc > 1 { return min(pUsbc / pBatIP, 1.0) }
        if carregando, pUsbc > 3, pBatIP > 1 { return min(pBatIP / pUsbc, 1.0) }
        return nil
    }

    var estado: EstadoConversor {
        if carregando { return .carregando }
        if descarregando { return .saindo }
        if acordado { return .parado }
        return .dormindo
    }

    static let tamanho = 58

    static func parse(_ dado: Data) -> Telemetria? {
        let b = [UInt8](dado)
        guard b.count >= tamanho, b[0] == 1 else { return nil }
        func u16(_ i: Int) -> Int { Int(b[i]) | (Int(b[i + 1]) << 8) }
        func i16(_ i: Int) -> Int { Int(Int16(bitPattern: UInt16(b[i]) | (UInt16(b[i + 1]) << 8))) }
        func u32(_ i: Int) -> Int {
            Int(b[i]) | (Int(b[i + 1]) << 8) | (Int(b[i + 2]) << 16) | (Int(b[i + 3]) << 24)
        }
        var t = Telemetria()
        t.flags = b[1]
        t.seq = u16(2)
        t.vbat = Double(u16(4)) / 1000
        t.ibat = abs(Double(i16(6))) / 1000
        t.vsys = Double(u16(8)) / 1000
        t.isys = abs(Double(i16(10))) / 1000
        t.pUsbc = Double(u16(12)) / 100
        t.s31 = b[14]; t.s32 = b[15]; t.s33 = b[16]; t.s34 = b[17]
        // bytes 18-19 e 54-55: até a v4 do ESP32, temperatura e tensão do NTC (o "NTC" é um
        // resistor fixo). Na v5 (bit 4 do link): reinícios do U2 feitos pelo ESP32 e motivo do
        // último reset do U2 (0xFFFF = U2 v3.1, sem a informação).
        if b[23] & 0x10 != 0 {
            t.u2Reinicios = u16(18)
            let p = u16(54)
            t.u2Partida = p == 0xFFFF ? nil : p
        }
        t.soc = Double(u16(20)) / 10
        t.pctOriginal = Int(b[22])
        t.link = b[23]
        t.eSaiuBat = Double(u32(24)) / 1000
        t.eEntrouBat = Double(u32(28)) / 1000
        t.eSaiuC = Double(u32(32)) / 1000
        t.eEntrouC = Double(u32(36)) / 1000
        t.mahSaiu = Double(u32(40))
        t.mahEntrou = Double(u32(44))
        t.uptimeU2 = u32(48)
        t.vadc = Double(u16(52)) / 1000
        t.idadeMs = u16(56)
        if b.count >= 60 {                       // ESP32 v5.2
            t.oledModo = Int(b[58] & 0x03)
            t.oledAvisos = b[58] & 0x80 != 0
            t.diag = Int(b[59])
        }
        if b.count >= 62 {                       // ESP32 v6
            t.intervaloMin = Int(b[60])
            t.histUltimo = b[61]
        }
        if b.count >= 68 {                       // ESP32 v7
            t.telas = Int(b[62])
            t.cicloS = Int(b[63])
            t.brilho = Int(b[64])
            t.partida10s = Int(b[65])
            t.textoCRC = u16(66)
        }
        if b.count >= 76 {                       // ESP32 v8
            t.esp32v8 = true
            let v = b[68]
            t.ventoinhaPedida = Int(v & 0x03)
            let noU2 = Int((v >> 2) & 0x03)
            t.ventoinhaNoU2 = noU2 == 3 ? nil : noU2
            t.ventoinhaAutoQuer = v & 0x10 != 0
            t.pctNaTelaDoConversor = v & 0x20 != 0
            t.u2Versao = b[69] == 0 ? nil : Int(b[69])
            t.u2Grava = Int(b[70])
            t.u2GravaPct = Int(b[71])
            if b[72] != 255 {
                t.socTensao = t.soc
                t.soc = Double(b[72])
                t.socPelaEnergia = true
                t.socRef = Int(b[73])
                let r = u16(74)
                if r != 0xFFFF { t.restanteWh = Double(r) / 10 }
            }
        }
        if b.count >= 82 {                       // ESP32 v8: baterias
            t.perfilId = b[76] == 0xFF ? nil : Int(b[76])
            t.perfilAuto = b[77] & 0x01 != 0
            t.perfilConfirmado = b[77] & 0x02 != 0
            t.rAmostras = Int(b[77] >> 4)
            let r = u16(78)
            t.rMohm = r == 0 ? nil : Int(r)
            let c = u16(80)
            t.capEstAh = c == 0 ? nil : Double(c) / 1000
        }
        if b.count >= 84 {                       // ESP32 v8.1: sono
            t.sonoFios = Int(b[82])
            t.sonoDuracaoS = b[83] == 0 ? nil : Int(b[83]) * 15
        }
        if b.count >= 98 {                       // ESP32 v9: Wi-Fi
            t.wifi = Int(b[84])
            t.wifiRede = b[85] == 255 ? nil : Int(b[85])
            t.wifiRSSI = Int(Int8(bitPattern: b[86]))
            t.apClientes = Int(b[87])
            t.apMinRestantes = Int(b[88])
            t.apMin = Int(b[89])
            t.wifiCfgVersao = u16(90)
            t.ip = b[92] == 0 ? "" : "\(b[92]).\(b[93]).\(b[94]).\(b[95])"
            t.mqttErro = Int(b[96])
            t.heapKb = Int(b[97])
        }
        if b.count >= 99 {
            t.wifiFalha = Int(b[98] & 0x0F)
            t.wifiFalhaRede = Int(b[98] >> 4)
        }
        if b.count >= 100 { t.wifiDesligadoApp = b[99] == 1 }
        if b.count >= 101 {
            t.radioModo = Int(b[100] & 3)
            t.radioNaMaxima = b[100] & 4 != 0
        }
        if b.count >= 107 {
            t.tlsErro = u16(101)
            t.heapLivreKb = Int(b[105])
            t.mqttViaLocal = b[106] == 1
            t.mqttVia = Int(b[106])
            if t.mqttVia == 2 {
                // v9.3: com o envio por http o código do mbedTLS não existe mais; o byte 103 é o intervalo
                let rs = Int(b[103])
                t.registroS = (5...60).contains(rs) ? rs : nil
            } else {
                t.mbedErro = u16(103)
            }
        }
        if b.count >= 123, b[113] & 0x02 != 0 {          // ESP32 v9.4: USB-A
            t.usbaV = Double(u16(107)) / 1000
            t.usbaA = Double(u16(109)) / 1000
            t.usbaMediaMA = Double(u16(111)) / 10 * 18.3
            t.usbaEmUso = b[113] & 0x01 != 0
            t.eSaiuA = Double(u32(115)) / 1000
            t.eSaiuBatA = Double(u32(119)) / 1000
            t.eSaiuBat += t.eSaiuBatA
        }
        if b.count >= 137 {                               // ESP32 v9.6: sono e correção pela tensão
            t.segAcordado = u32(123)
            t.segDormindo = u32(127)
            t.repousoMin = u16(131)
            if b[134] != 255, u16(135) != 0xFFFF {
                t.correcaoDe = Int(b[133])
                t.correcaoPara = Int(b[134])
                t.correcaoHaMin = u16(135)
            }
        }
        if b.count >= 139 {                               // ESP32 v9.7: saída USB-C e sono
            let u = Int(b[137])
            t.usbcModo = u & 3
            t.usbcU2Aperta = u & 4 != 0
            t.usbcFalhou = u & 8 != 0
            t.usbcOcupado = u & 16 != 0
            t.sonoEmMinRaw = Int(b[138])
        }
        if b.count >= 145 {                               // ESP32 v9.8: botão e registradores
            t.btnToques = Int(b[139] & 15)
            t.btnDuplos = Int(b[139] >> 4)
            let d = Int(b[140])
            t.btnLinhaAlta = d & 1 != 0
            t.btnSoltoConhecido = d & 2 != 0
            t.btnSoltoAlto = d & 4 != 0
            t.btnEmpurrou = d & 8 != 0
            if d & 16 != 0 { t.ipRegs = RegsIP(r00: Int(b[141]), r02: Int(b[142]), r03: Int(b[143]), r0b: Int(b[144])) }
        }
        if b.count >= 146 {                               // ESP32 v9.9: fio no botão
            t.fioToques = Int(b[145] & 15)
            t.fioOk = b[145] & 16 != 0
            t.fioFalhou = b[145] & 32 != 0
            t.fioConferindo = b[145] & 64 != 0
            t.usbcReinicia = b[145] & 128 != 0
        }
        if b.count >= 150 {                               // ESP32 v10.5: gasto próprio e "desliga sozinha"
            t.proprioW = Double(b[104]) / 100
            t.proprioWh = Double(u32(146)) / 1000
            if b[137] & 128 != 0 {
                t.usbcAutomatica = b[137] & 64 != 0
                t.usbcDesligouSozinha = b[137] & 32 != 0
                t.usbcAutoEmMin = b[114] == 255 ? nil : Int(b[114])
            }
        }
        return t
    }
}

/// ESP32 v9.8 + U2 v3.5: registradores do IP2366 (só leitura): controle, tensão e corrente de carga, saída.
struct RegsIP: Equatable {
    let r00: Int, r02: Int, r03: Int, r0b: Int
}

enum EstadoConversor: String, Codable {
    case carregando, saindo, parado, dormindo

    var rotulo: String {
        switch self {
        case .carregando: return "Carregando a bateria"
        case .saindo:     return "Alimentando"
        case .parado:     return "Parado"
        case .dormindo:   return "Em repouso"
        }
    }
    var icone: String {
        switch self {
        case .carregando: return "bolt.fill"
        case .saindo:     return "arrow.up.forward.circle.fill"
        case .parado:     return "pause.circle.fill"
        case .dormindo:   return "moon.zzz.fill"
        }
    }
    var cor: Color {
        switch self {
        case .carregando: return .green
        case .saindo:     return .orange
        case .parado:     return .gray
        case .dormindo:   return .indigo
        }
    }
}

/// Um ponto do gráfico.
struct Amostra: Identifiable {
    let id = UUID()
    let t: Date
    let pBat: Double            // W na bateria (com a estimativa da USB-A)
    let pUsbc: Double           // W na USB-C
    var pUsbA: Double = 0       // W na USB-A (v9.4)
    let soc: Double
    let vbat: Double
}

/// v9.5: o que os gráficos mostram: as duas portas ou uma só. Nos gráficos de potência, a USB-C é verde (acima
/// do zero entrando, abaixo saindo), a USB-A laranja (só sai) e a carga da bateria (%) azul, na escala da
/// esquerda. No gráfico por hora do dia, Juntas é a bateria (o que entrou e saiu dela).
enum VistaPortas: Int, CaseIterable, Identifiable {
    case juntas, usbC, usbA
    var id: Int { rawValue }
    var nome: String { ["Juntas", "USB-C", "USB-A"][rawValue] }
    static let corC = Color.green
    static let corA = Color.orange
    static let corCarga = Color.blue
}

// MARK: - Formatação (vírgula decimal)

enum Fmt {
    static func n(_ v: Double, _ casas: Int) -> String {
        String(format: "%.\(casas)f", v).replacingOccurrences(of: ".", with: ",")
    }
    static func v(_ x: Double) -> String { n(x, 2) + " V" }
    static func a(_ x: Double) -> String { n(x, 2) + " A" }
    static func w(_ x: Double) -> String { n(x, x >= 100 ? 0 : 1) + " W" }
    static func wh(_ x: Double) -> String { n(x, x >= 100 ? 0 : (x >= 10 ? 1 : 2)) + " Wh" }
    static func mah(_ x: Double) -> String { String(Int(x.rounded())) + " mAh" }
    static func pct(_ x: Double) -> String { n(x, 0) + "%" }

    /// Uma previsão: de dois dias em diante, em dias.
    static func prazo(_ s: TimeInterval) -> String {
        s >= 48 * 3600 ? "\(Int((s / 86400).rounded())) dias" : duracao(s)
    }

    static func duracao(_ s: TimeInterval) -> String {
        let total = Int(max(0, s))
        let h = total / 3600, m = (total % 3600) / 60, seg = total % 60
        if h > 0 { return "\(h)h \(String(format: "%02d", m))min" }
        if m > 0 { return "\(m)min \(String(format: "%02d", seg))s" }
        return "\(seg)s"
    }
}
