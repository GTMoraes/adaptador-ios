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
    /// Com o app fechado, no começo da carga ou da descarga: notificação que abre a Live Activity.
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
final class MotorAlertas {

    var prefs = PrefsAlertas()

    private struct Sessao {
        let tipo: EstadoConversor
        let inicio: Date
        let eInicialC: Double
        let eInicialBat: Double
        let socInicial: Double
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

    func processa(_ t: Telemetria, agora: Date, tempoRestante: TimeInterval?) -> [Alerta] {
        var saida: [Alerta] = []

        // 1. estado firme (4 s seguidos)
        let e = t.estado
        if e != candidato { candidato = e; candidatoDesde = agora }
        if e != firme, agora.timeIntervalSince(candidatoDesde) >= 4 {
            saida += transicao(de: firme, para: e, t, agora)
            firme = e
        }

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
            if t.descarregando, t.ibat > 0.5, t.vbat > 5 { s.vMinCarga = min(s.vMinCarga, t.vbat) }
            let p = t.pPortas      // v9.4: com a USB-A
            s.amostras += 1
            s.ema = s.amostras == 1 ? p : s.ema + (p - s.ema) / 15
            if s.amostras >= 10 { s.pico = max(s.pico, s.ema) }

            // queda de velocidade (do aparelho alimentado ou da própria carga)
            let quedaValida = s.tipo == .saindo || t.soc < 90   // perto de cheia, a carga cai de propósito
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

            // possível fim de carga do aparelho alimentado
            if s.tipo == .saindo, prefs.fimDispositivo, !s.avisouFim, s.pico >= 10,
               s.ema < max(4, 0.25 * s.pico) {
                s.sFim += 1
                if s.sFim >= 60 {
                    s.avisouFim = true
                    saida.append(Alerta(id: "fimdisp", titulo: "O aparelho parece quase carregado",
                                        texto: "Está puxando só ~\(Fmt.w(s.ema)) (chegou a \(Fmt.w(s.pico))). Entregues \(Fmt.wh(max(0, t.eSaida - s.eInicialC))) até agora."))
                }
            } else {
                s.sFim = 0
            }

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

    private func transicao(de antes: EstadoConversor?, para depois: EstadoConversor,
                           _ t: Telemetria, _ agora: Date) -> [Alerta] {
        var saida: [Alerta] = []
        // fim da sessão anterior
        if let s = sessao, s.tipo != depois {
            let dur = agora.timeIntervalSince(s.inicio)
            if s.tipo == .saindo, prefs.parouSaida, dur >= 30 {
                let wh = max(0, t.eSaida - s.eInicialC)
                let vCorte = s.vMinCarga < 90 ? s.vMinCarga : t.vbat
                if (t.socValida && t.soc <= 3) || (t.vbat > 5 && t.vbat < 16.3) || vCorte < 15.3 {
                    var texto = "O conversor desligou a saída com a bateria em \(Fmt.v(vCorte)), com carga"
                    if t.vbat > vCorte + 0.1 { texto += " (parada, voltou a \(Fmt.v(t.vbat)))" }
                    texto += ". Entregou \(Fmt.wh(wh)) em \(Fmt.duracao(dur))."
                    saida.append(Alerta(id: "parousaida", titulo: "Bateria esgotada", texto: texto))
                } else {
                    saida.append(Alerta(id: "parousaida", titulo: "Parou de alimentar o aparelho",
                                        texto: "Entregou \(Fmt.wh(wh)) em \(Fmt.duracao(dur)). Bateria em \(Fmt.pct(t.soc))."))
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
        if depois == .saindo || depois == .carregando {
            sessao = Sessao(tipo: depois, inicio: agora, eInicialC: depois == .saindo ? t.eSaida : t.eEntrouC,
                            eInicialBat: depois == .saindo ? t.eSaiuBat : t.eEntrouBat, socInicial: t.soc)
            // "inicio" sai também para o convite da Live Activity; o Conversor decide qual dos dois mandar
            if prefs.inicio || prefs.convite, antes != nil {
                if depois == .saindo {
                    saida.append(Alerta(id: "inicio", titulo: "Alimentando um aparelho",
                                        texto: "\(Fmt.w(t.pPortas)) saindo pela \(t.soUsbA ? "USB-A" : (t.usbaEmUso ? "USB-C e pela USB-A" : "USB-C")). Bateria em \(Fmt.pct(t.soc))."))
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
