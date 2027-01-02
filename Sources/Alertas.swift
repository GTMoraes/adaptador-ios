import Foundation
import UserNotifications

/// Quais avisos estão ligados. Guardado em JSON no UserDefaults; chave que faltar
/// (versão antiga) cai no padrão, em vez de perder tudo.
struct PrefsAlertas: Codable, Equatable {
    // nível da bateria alimentando outro aparelho
    var metade = true
    var bateriaFraca = true
    var limiteFraca = 20
    var bateriaCritica = true
    var tempoRestante = true
    var minutosRestantes = 15
    // carregando a bateria
    var acima95 = true
    var cheia = true
    var carregadorLento = true
    // começo e fim
    var parouSaida = true
    var parouEntrada = true
    var inicio = false
    /// Com o app fechado, se a Apple não puder começar a Live Activity: notificação que a abre com um toque.
    var convite = true
    // velocidade
    var queda = true
    var fimDispositivo = true
    // conexão
    var conexaoPerdida = true

    init() {}

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let p = PrefsAlertas()
        func b(_ k: CodingKeys, _ v: Bool) -> Bool { (try? c.decode(Bool.self, forKey: k)) ?? v }
        func i(_ k: CodingKeys, _ v: Int) -> Int { (try? c.decode(Int.self, forKey: k)) ?? v }
        metade = b(.metade, p.metade)
        bateriaFraca = b(.bateriaFraca, p.bateriaFraca)
        limiteFraca = i(.limiteFraca, p.limiteFraca)
        bateriaCritica = b(.bateriaCritica, p.bateriaCritica)
        tempoRestante = b(.tempoRestante, p.tempoRestante)
        minutosRestantes = i(.minutosRestantes, p.minutosRestantes)
        acima95 = b(.acima95, p.acima95)
        cheia = b(.cheia, p.cheia)
        carregadorLento = b(.carregadorLento, p.carregadorLento)
        parouSaida = b(.parouSaida, p.parouSaida)
        parouEntrada = b(.parouEntrada, p.parouEntrada)
        inicio = b(.inicio, p.inicio)
        convite = b(.convite, p.convite)
        queda = b(.queda, p.queda)
        fimDispositivo = b(.fimDispositivo, p.fimDispositivo)
        conexaoPerdida = b(.conexaoPerdida, p.conexaoPerdida)
    }
}

struct Alerta {
    let id: String
    let titulo: String
    let texto: String
}

/// Transforma a sequência de pacotes em avisos. Roda a cada pacote novo (1 por
/// segundo), inclusive com o app em segundo plano.
///
/// - O estado (alimentando, carregando...) só "vale" depois de 4 s seguidos,
///   para a negociação do PD (que passa por 0 A) não virar aviso.
/// - Cada aviso de nível dispara uma vez e só volta a valer depois de a
///   bateria sair da faixa com folga (histerese).
/// - Potência: média móvel de ~15 s. "Queda" = abaixo de 60% do pico da sessão
///   por 30 s; "fim do dispositivo" = abaixo de 25% do pico (e de 4 W) por 60 s.
/// - 1.3: o iOS pode encerrar o app no meio de uma sessão e acordá-lo no pacote seguinte. Ela fica guardada, para o
///   aviso do fim contar a energia e o tempo desde o começo de verdade.
final class MotorAlertas {

    var prefs = PrefsAlertas()

    private struct Sessao: Codable {
        let tipo: EstadoConversor
        let inicio: Date
        let eInicialC: Double
        let eInicialBat: Double
        let socInicial: Double
        /// v9.4: o que já tinha saído por cada porta no começo (para dividir o total no fim)
        var eIniC = 0.0
        var eIniA = 0.0
        /// v9.5: uma saída só vira aviso (começo e fim) depois de entregar 0,3 Wh.
        /// Um aparelho já cheio dá "carguinhas" de tempos em tempos (liga e desliga sozinho): não avisa.
        var confirmada = false
        var querInicio = false
        var ema: Double = 0
        var pico: Double = 0
        var amostras = 0
        var sQueda = 0
        var sFim = 0
        var sLento = 0
        var sTempo = 0
        var avisouQueda = false
        var avisouFim = false
        var avisouLento = false
        var avisouTempo = false
        /// Menor tensão da bateria com carga (o ponto do corte; parada ela volta a subir).
        var vMinCarga: Double = 99
    }

    /// v9.4: na saída, cada porta (USB-C e USB-A) começa e termina por conta própria (4 s seguidos),
    /// com a sua média, o seu pico e os seus avisos de queda e de fim do aparelho. Assim, tirar o aparelho
    /// de uma porta com a outra em uso vira "a USB-C parou", e não "passou a puxar menos".
    private enum Porta: String {
        case c = "USB-C", a = "USB-A"
        var outra: Porta { self == .c ? .a : .c }
        /// Pico mínimo e queda mínima (W) para os avisos: a USB-A vai até ~12 W, a USB-C até 100 W.
        var picoQueda: Double { self == .c ? 15 : 4 }
        var difQueda: Double { self == .c ? 8 : 2 }
        var picoFim: Double { self == .c ? 10 : 3 }
        var pisoFim: Double { self == .c ? 4 : 1.5 }
    }
    private struct SessaoPorta: Codable {
        let inicio: Date
        let eInicial: Double
        /// v9.5: só avisa (começo e fim) depois de a porta entregar 0,3 Wh (as "carguinhas" ficam quietas)
        var confirmada = false
        var querInicio = false
        var ema = 0.0
        var pico = 0.0
        var amostras = 0
        var sQueda = 0
        var sFim = 0
        var avisouQueda = false
        var avisouFim = false
    }
    private var portas: [Porta: SessaoPorta] = [:]
    private var portaCand: [Porta: (ativa: Bool, desde: Date)] = [:]

    private var firme: EstadoConversor?
    private var candidato: EstadoConversor?
    private var candidatoDesde = Date.distantPast
    private var sessao: Sessao?

    private var temBase = false
    private var temBaseCheia = false
    private var avisouMetade = false
    private var avisouFraca = false
    private var avisouCritica = false
    private var avisou95 = false
    private var avisouCheia = false

    /// Estado "firme" atual (para o aviso de conexão perdida).
    var estadoFirme: EstadoConversor? { firme }

    // MARK: A sessão de um processo para o outro (1.3)

    private struct Guardada: Codable {
        var em: Date
        var sessao: Sessao?
        var portas: [String: SessaoPorta]
        var cheia: Bool
    }
    private var anterior: Guardada?
    private var guardouEm = Date.distantPast
    private var guardouSessao = false

    func retoma(_ d: Data) {
        anterior = try? JSONDecoder().decode(Guardada.self, from: d)
        guardouSessao = anterior?.sessao != nil
    }

    /// O que guardar agora; nil = nada mudou que valha a pena (com sessão, de 30 em 30 s).
    func paraGuardar(_ agora: Date) -> Data? {
        let tem = sessao != nil
        guard firme != nil, tem != guardouSessao || (tem && agora.timeIntervalSince(guardouEm) >= 30) else { return nil }
        guardouSessao = tem
        guardouEm = agora
        let p = Dictionary(uniqueKeysWithValues: portas.map { ($0.key.rawValue, $0.value) })
        return try? JSONEncoder().encode(Guardada(em: agora, sessao: sessao, portas: p, cheia: avisouCheia))
    }

    /// No primeiro estado firme do processo: a sessão que o anterior deixou, se ainda puder ser a mesma.
    private func retomaSessao(_ t: Telemetria, _ agora: Date) {
        defer { anterior = nil }
        guard let a = anterior, let s = a.sessao, agora.timeIntervalSince(a.em) < 600 else { return }
        let c = s.tipo == .saindo ? t.eSaida : t.eEntrouC, b = s.tipo == .saindo ? t.eSaiuBat : t.eEntrouBat
        guard c >= s.eInicialC - 0.001, b >= s.eInicialBat - 0.001 else { return }      // trocou de bateria: zerou
        sessao = s
        avisouCheia = avisouCheia || a.cheia
        for (k, x) in a.portas { if let p = Porta(rawValue: k) { portas[p] = x } }
    }

    func processa(_ t: Telemetria, agora: Date, tempoRestante: TimeInterval?) -> [Alerta] {
        var saida: [Alerta] = []

        // 1. estado firme (4 s seguidos)
        let e = t.estado
        if e != candidato { candidato = e; candidatoDesde = agora }
        if e != firme, agora.timeIntervalSince(candidatoDesde) >= 4 {
            saida += transicao(de: firme, para: e, t, agora)
            firme = e
        }

        // 1b. v9.4: cada porta da saída
        saida += processaPortas(t, agora)

        // 2. níveis da bateria
        if !temBaseCheia {
            temBaseCheia = true
            avisouCheia = t.cargaCompleta   // já cheia ao abrir o app: não avisa
        }
        if t.socValida {
            let soc = t.soc
            if !temBase {
                // ao abrir o app: o que já passou do limite não vira aviso, só as próximas travessias
                temBase = true
                avisouMetade = soc <= 50
                avisouFraca = soc <= Double(prefs.limiteFraca)
                avisouCritica = soc <= 10
                avisou95 = soc >= 95
            }
            if soc > 55 { avisouMetade = false }
            if soc > Double(prefs.limiteFraca) + 5 { avisouFraca = false }
            if soc > 15 { avisouCritica = false }
            if soc < 90 { avisou95 = false }
            if soc < 95 && firme != .carregando { avisouCheia = false }

            if firme == .saindo {
                if prefs.metade, !avisouMetade, soc <= 50 {
                    avisouMetade = true
                    saida.append(Alerta(id: "metade", titulo: "Meia bateria",
                                        texto: "A bateria chegou a \(Fmt.pct(soc)) alimentando \(Fmt.w(t.pPortas))\(textoDura(tempoRestante))."))
                }
                if prefs.bateriaFraca, !avisouFraca, soc <= Double(prefs.limiteFraca) {
                    avisouFraca = true
                    avisouMetade = true
                    saida.append(Alerta(id: "fraca", titulo: "Bateria fraca",
                                        texto: "\(Fmt.pct(soc)) restantes alimentando \(Fmt.w(t.pPortas))\(textoDura(tempoRestante))."))
                }
                if prefs.bateriaCritica, !avisouCritica, soc <= 10 {
                    avisouCritica = true
                    avisouFraca = true
                    saida.append(Alerta(id: "critica", titulo: "Bateria quase no fim",
                                        texto: "\(Fmt.pct(soc)). O conversor vai desligar a saída em breve."))
                }
            }
            if firme == .carregando {
                if prefs.acima95, !avisou95, soc >= 95, !t.cargaCompleta {
                    avisou95 = true
                    saida.append(Alerta(id: "95", titulo: "Bateria acima de 95%",
                                        texto: "Está em \(Fmt.pct(soc)) e terminando de carregar (\(Fmt.w(t.pBat)) entrando)."))
                }
            }
        }
        if t.cargaCompleta, !avisouCheia {
            avisouCheia = true
            avisou95 = true
            if prefs.cheia {
                var texto = "Carga completa (\(Fmt.v(t.vbat)))."
                if let s = sessao, s.tipo == .carregando {
                    texto += " Entraram \(Fmt.wh(max(0, t.eEntrouBat - s.eInicialBat))) em \(Fmt.duracao(agora.timeIntervalSince(s.inicio)))."
                }
                saida.append(Alerta(id: "cheia", titulo: "Bateria cheia", texto: texto))
            }
        }

        // 3. potência dentro da sessão
        if var s = sessao, firme == s.tipo {
            // v9.5: a saída confirma com 0,3 Wh entregues; só então o aviso de começo
            if s.tipo == .saindo, !s.confirmada, t.eSaida - s.eInicialC >= 0.3 {
                s.confirmada = true
                if s.querInicio {
                    saida.append(Alerta(id: "inicio", titulo: "Alimentando um aparelho",
                                        texto: "\(Fmt.w(t.pPortas)) saindo pela \(t.soUsbA ? "USB-A" : (t.usbaEmUso ? "USB-C e pela USB-A" : "USB-C")). Bateria em \(Fmt.pct(t.soc))."))
                }
            }
            if t.descarregando, t.ibat > 0.5, t.vbat > 5 { s.vMinCarga = min(s.vMinCarga, t.vbat) }
            let p = t.pPortas      // v9.4: com a USB-A
            s.amostras += 1
            s.ema = s.amostras == 1 ? p : s.ema + (p - s.ema) / 15
            if s.amostras >= 10 { s.pico = max(s.pico, s.ema) }

            // queda de velocidade da própria carga (a do aparelho alimentado é por porta: processaPortas)
            let quedaValida = s.tipo == .carregando && t.soc < 90   // perto de cheia, a carga cai de propósito
            if prefs.queda, !s.avisouQueda, quedaValida, s.pico >= 15,
               s.ema < 0.6 * s.pico, s.pico - s.ema >= 8 {
                s.sQueda += 1
                if s.sQueda >= 30 {
                    s.avisouQueda = true
                    if s.tipo == .saindo {
                        saida.append(Alerta(id: "queda", titulo: "O aparelho passou a puxar menos",
                                            texto: "A potência caiu de ~\(Fmt.w(s.pico)) para ~\(Fmt.w(s.ema))."))
                    } else {
                        saida.append(Alerta(id: "queda", titulo: "A carga da bateria ficou mais lenta",
                                            texto: "Caiu de ~\(Fmt.w(s.pico)) para ~\(Fmt.w(s.ema)) (\(Fmt.v(t.vsys)) no carregador)."))
                    }
                }
            } else {
                s.sQueda = 0
            }

            // o fim de carga do aparelho alimentado é por porta (processaPortas, v9.4)

            // carregador lento
            if s.tipo == .carregando, prefs.carregadorLento, !s.avisouLento, s.amostras > 60,
               s.ema < 18, t.soc < 90 {
                s.sLento += 1
                if s.sLento >= 60 {
                    s.avisouLento = true
                    saida.append(Alerta(id: "lento", titulo: "Carregador lento",
                                        texto: "Entram só ~\(Fmt.w(s.ema)) (\(Fmt.v(t.vsys))). Com um carregador USB-C de 45 W ou mais, carrega bem mais rápido."))
                }
            } else {
                s.sLento = 0
            }

            // tempo restante
            if s.tipo == .saindo, prefs.tempoRestante, !s.avisouTempo, let tr = tempoRestante,
               tr < Double(prefs.minutosRestantes) * 60, s.amostras > 60 {
                s.sTempo += 1
                if s.sTempo >= 30 {
                    s.avisouTempo = true
                    saida.append(Alerta(id: "tempo", titulo: "Bateria acaba em ~\(Int((tr / 60).rounded())) min",
                                        texto: "Mantendo ~\(Fmt.w(s.ema)), a bateria (\(Fmt.pct(t.soc))) dura mais uns \(Fmt.duracao(tr))."))
                }
            } else {
                s.sTempo = 0
            }
            sessao = s
        }
        return saida
    }

    // MARK: Portas (v9.4)

    /// USB-C: o IP2366 descarregando com potência passando. USB-A: algo ligado (o ESP32 decide pela média de 5 s).
    private func ativa(_ p: Porta, _ t: Telemetria) -> Bool {
        p == .c ? (t.flags & 0x40 != 0 && (t.pUsbc >= 0.5 || t.isys >= 0.1)) : t.usbaEmUso
    }
    private func potencia(_ p: Porta, _ t: Telemetria) -> Double { p == .c ? t.pUsbc : t.pUsbA }
    private func energia(_ p: Porta, _ t: Telemetria) -> Double { p == .c ? t.eSaiuC : t.eSaiuA }

    private func processaPortas(_ t: Telemetria, _ agora: Date) -> [Alerta] {
        var saida: [Alerta] = []
        // alimentando, ou carregando pela USB-C com a USB-A ligada (aí só a USB-A é uma porta de saída)
        let carregando = firme == .carregando
        let emSessao = firme == .saindo || carregando
        for p in [Porta.c, .a] {
            let at = ativa(p, t)
            if portaCand[p]?.ativa != at { portaCand[p] = (at, agora) }
            guard emSessao else { portas[p] = nil; continue }
            let firmeAt = agora.timeIntervalSince(portaCand[p]?.desde ?? agora) >= 4 ? at : (portas[p] != nil)
            // só avisa de uma porta com outra coisa acontecendo agora (a outra porta ou a carga): sozinha, o
            // começo e o fim são os da sessão
            let outraAgora = (portas[p.outra] != nil && ativa(p.outra, t)) || (carregando && t.carregando)
            let sessaoAntiga = sessao.map { agora.timeIntervalSince($0.inicio) > 6 } ?? false
            if firmeAt, portas[p] == nil {
                var nova = SessaoPorta(inicio: agora, eInicial: energia(p, t))
                nova.querInicio = outraAgora && sessaoAntiga && prefs.inicio      // avisa quando confirmar
                portas[p] = nova
            } else if !firmeAt, let s = portas[p] {
                portas[p] = nil
                let dur = agora.timeIntervalSince(s.inicio)
                if outraAgora, prefs.parouSaida, s.confirmada, dur >= 30 {
                    let wh = max(0, energia(p, t) - s.eInicial)
                    let porque = s.avisouFim ? "O aparelho deve ter terminado de carregar"
                                             : "O aparelho foi tirado ou terminou de carregar"
                    let resto = carregando ? "A bateria continua carregando (\(Fmt.w(t.pUsbc)) entrando)."
                                           : "A \(p.outra.rawValue) continua (\(Fmt.w(potencia(p.outra, t))))."
                    saida.append(Alerta(id: "parou-\(p.rawValue)", titulo: "A \(p.rawValue) parou",
                                        texto: "\(porque). Entregou \(Fmt.wh(wh)) em \(Fmt.duracao(dur)). " + resto))
                }
            }
            guard var s = portas[p] else { continue }
            // confirma a porta (0,3 Wh): só então o aviso de começo
            if !s.confirmada, energia(p, t) - s.eInicial >= 0.3 {
                s.confirmada = true
                if s.querInicio {
                    if carregando {
                        saida.append(Alerta(id: "inicio-\(p.rawValue)", titulo: "Alimentando pela \(p.rawValue) enquanto carrega",
                                            texto: "\(Fmt.w(potencia(p, t))) saindo pela \(p.rawValue). Na bateria ficam "
                                                + "≈ \(Fmt.w(max(0, t.pBatLiq))). Bateria em \(Fmt.pct(t.soc))."))
                    } else {
                        saida.append(Alerta(id: "inicio-\(p.rawValue)", titulo: "Também alimentando pela \(p.rawValue)",
                                            texto: "\(Fmt.w(potencia(p, t))) pela \(p.rawValue). As duas saídas somam "
                                                + "\(Fmt.w(t.pPortas)). Bateria em \(Fmt.pct(t.soc))."))
                    }
                }
            }
            // média (~15 s) e pico desta porta
            let w = potencia(p, t)
            s.amostras += 1
            s.ema = s.amostras == 1 ? w : s.ema + (w - s.ema) / 15
            if s.amostras >= 10 { s.pico = max(s.pico, s.ema) }
            let duas = portas[p.outra] != nil || carregando     // carregando: diz qual porta (a USB-A)
            let onde = duas ? " na \(p.rawValue)" : ""
            // queda: abaixo de 60% do pico por 30 s
            if prefs.queda, s.confirmada, !s.avisouQueda, s.pico >= p.picoQueda, s.ema < 0.6 * s.pico,
               s.pico - s.ema >= p.difQueda {
                s.sQueda += 1
                if s.sQueda >= 30 {
                    s.avisouQueda = true
                    saida.append(Alerta(id: "queda-\(p.rawValue)", titulo: "O aparelho\(onde) passou a puxar menos",
                                        texto: "A potência\(duas ? " da \(p.rawValue)" : "") caiu de ~\(Fmt.w(s.pico)) "
                                            + "para ~\(Fmt.w(s.ema))."))
                }
            } else {
                s.sQueda = 0
            }
            // quase carregado: abaixo de 25% do pico (e do piso da porta) por 60 s
            if prefs.fimDispositivo, s.confirmada, !s.avisouFim, s.pico >= p.picoFim,
               s.ema < max(p.pisoFim, 0.25 * s.pico) {
                s.sFim += 1
                if s.sFim >= 60 {
                    s.avisouFim = true
                    saida.append(Alerta(id: "fimdisp-\(p.rawValue)", titulo: "O aparelho\(onde) parece quase carregado",
                                        texto: "Está puxando só ~\(Fmt.w(s.ema)) (chegou a \(Fmt.w(s.pico))). Entregues "
                                            + "\(Fmt.wh(max(0, energia(p, t) - s.eInicial))) até agora."))
                }
            } else {
                s.sFim = 0
            }
            portas[p] = s
        }
        return saida
    }

    private func transicao(de antes: EstadoConversor?, para depois: EstadoConversor,
                           _ t: Telemetria, _ agora: Date) -> [Alerta] {
        var saida: [Alerta] = []
        if antes == nil { retomaSessao(t, agora) }
        // fim da sessão anterior
        if let s = sessao, s.tipo != depois {
            let dur = agora.timeIntervalSince(s.inicio)
            if s.tipo == .saindo, prefs.parouSaida, s.confirmada, dur >= 30 {
                let wh = max(0, t.eSaida - s.eInicialC)
                // v9.4: por qual porta saiu
                let whC = max(0, t.eSaiuC - s.eIniC), whA = max(0, t.eSaiuA - s.eIniA)
                let portasTxt = whA >= 0.05 && whC >= 0.05 ? " (USB-C \(Fmt.wh(whC)), USB-A \(Fmt.wh(whA)))"
                    : (whA >= 0.05 ? " pela USB-A" : "")
                let vCorte = s.vMinCarga < 90 ? s.vMinCarga : t.vbat
                if (t.socValida && t.soc <= 3) || (t.vbat > 5 && t.vbat < 16.3) || vCorte < 15.3 {
                    var texto = "O conversor desligou a saída com a bateria em \(Fmt.v(vCorte)), com carga"
                    if t.vbat > vCorte + 0.1 { texto += " (parada, voltou a \(Fmt.v(t.vbat)))" }
                    texto += ". Entregou \(Fmt.wh(wh))\(portasTxt) em \(Fmt.duracao(dur))."
                    saida.append(Alerta(id: "parousaida", titulo: "Bateria esgotada", texto: texto))
                } else {
                    // v10.5: foi o ESP32 que desligou a saída, porque o aparelho não puxava mais nada
                    let sozinha = t.usbcDesligouSozinha
                    saida.append(Alerta(id: "parousaida",
                                        titulo: sozinha ? "O aparelho terminou: desliguei a USB-C" : "Parou de alimentar o aparelho",
                                        texto: "Entregou \(Fmt.wh(wh))\(portasTxt) em \(Fmt.duracao(dur)). Bateria em \(Fmt.pct(t.soc))."
                                            + (sozinha ? " Um toque no botão do conversor liga de novo." : "")))
                }
            }
            if s.tipo == .carregando, prefs.parouEntrada, dur >= 30, !avisouCheia {
                let wh = max(0, t.eEntrouBat - s.eInicialBat)
                saida.append(Alerta(id: "parouentrada", titulo: "A bateria parou de carregar",
                                    texto: "Parou em \(Fmt.pct(t.soc)), antes de completar. Entraram \(Fmt.wh(wh)) em \(Fmt.duracao(dur))."))
            }
            sessao = nil
        }
        // começo de sessão nova
        if sessao == nil, depois == .saindo || depois == .carregando {
            sessao = Sessao(tipo: depois, inicio: agora, eInicialC: depois == .saindo ? t.eSaida : t.eEntrouC,
                            eInicialBat: depois == .saindo ? t.eSaiuBat : t.eEntrouBat, socInicial: t.soc,
                            eIniC: t.eSaiuC, eIniA: t.eSaiuA)
            if prefs.inicio, antes != nil {
                if depois == .saindo {
                    sessao?.querInicio = true           // sai quando a saída confirmar (0,3 Wh): processa()
                } else {
                    saida.append(Alerta(id: "inicio", titulo: "Carregando a bateria",
                                        texto: "\(Fmt.w(t.pUsbc)) entrando (\(Fmt.v(t.vsys))). Bateria em \(Fmt.pct(t.soc))."))
                }
            }
        }
        return saida
    }

    private func textoDura(_ tr: TimeInterval?) -> String {
        guard let tr else { return "" }
        return "; dura mais ~\(Fmt.duracao(tr))"
    }
}

/// Mostra o aviso também com o app aberto (por padrão o iOS esconde).
final class Notificador: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notificador()

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}
