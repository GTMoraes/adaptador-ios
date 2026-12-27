import Combine
import Foundation
import WatchConnectivity
import WatchKit

/// O estado do app do relógio e a escolha do caminho até o adaptador:
///
/// 1. Bluetooth direto, se o iPhone não estiver ligado nele: funciona com o iPhone longe.
/// 2. O iPhone, pelo Bluetooth que ele mantém ou pela internet.
/// 3. A internet do próprio relógio, só se o iPhone não atender.
///
/// O adaptador aceita uma conexão Bluetooth por vez, e a preferência é do iPhone. A busca e a pergunta ao iPhone começam
/// juntas: se ele responde que está ligado no adaptador, o relógio para de procurar.
@MainActor
final class Controle: NSObject, ObservableObject {
    static let shared = Controle()

    enum Caminho: Equatable {
        case procurando           // por Bluetooth
        case chamando             // esperando o iPhone (acordar o app dele leva alguns segundos)
        case direto               // Bluetooth do relógio
        case iphone(String)       // por onde o iPhone fala com o adaptador
        case internet             // a internet do relógio
        case nenhum
    }

    /// Potência da bateria (W, + entrando, − saindo), a média de 10 s.
    struct Ponto: Identifiable {
        let id: Int               // dezenas de segundos desde 1970
        var w: Double
        var n = 1.0
        var hora: Date { Date(timeIntervalSince1970: Double(id) * 10 + 5) }
    }

    /// O último pacote, de qualquer caminho (o de antes de fechar o app também).
    @Published private(set) var retrato = Retrato()
    @Published private(set) var tel: Telemetria?
    @Published private(set) var caminho = Caminho.procurando
    /// A ação pedida, até o adaptador mostrar que fez.
    @Published private(set) var enviando: Acao?
    /// Por que a última ação não deu certo.
    @Published private(set) var aviso: String?
    /// Sem conexão: o que cada caminho respondeu, uma linha por caminho.
    @Published private(set) var detalhes: [String] = []
    /// Os últimos 10 minutos.
    @Published private(set) var pontos: [Ponto] = []

    private let radio = Radio()
    private var ciclo: Task<Void, Never>?
    private var sessao: WCSession { WCSession.default }
    private var motivos: [Resposta.Fonte: String] = [:]
    private var iphoneFalhou = false
    private var avisoAte = Date.distantPast
    /// A potência do último minuto, para a previsão.
    private var minuto: [(t: Date, w: Double)] = []

    /// A última vez que o iPhone respondeu pelo Bluetooth dele.
    private var iphoneTinhaEm: Date?
    /// O iPhone pediu a vez: até aqui, o relógio não procura.
    private var vezDoIphoneAte = Date.distantPast
    /// Já deu a vez há pouco e o iPhone não conectou: não solta de novo.
    private var naoSoltaAte = Date.distantPast
    private var avisadoEm = Date.distantPast

    override init() {
        super.init()
        abrirGuardado()
        radio.recebeu = { [weak self] d in self?.recebeuDireto(d) }
        radio.ligou = { [weak self] in self?.avisarIphone(true) }
        radio.caiu = { [weak self] in
            if self?.caminho == .direto { self?.caminho = .procurando }
        }
    }

    func ligar() {
        sessao.delegate = self
        sessao.activate()
    }

    /// Os ajustes que o iPhone mandou; o sistema guarda o último. nil = nunca chegaram.
    private var ajustes: AjustesRelogio? { AjustesRelogio(contexto: sessao.receivedApplicationContext) }
    private var nuvem: Nuvem? { ajustes.flatMap { Nuvem(ajustes: $0) } }
    /// Pausa do desligar e ligar (ms), a do iPhone.
    var pausa: Int { ajustes?.pausa ?? 250 }

    // MARK: tela

    func apareceu() {
        ciclo?.cancel()
        ciclo = Task { [weak self] in
            while !Task.isCancelled {
                guard let espera = await self?.conferir() else { return }
                try? await Task.sleep(for: .seconds(espera))
            }
        }
    }

    /// Pulso abaixado: para de perguntar, mas não larga o adaptador.
    func pausou() {
        ciclo?.cancel()
        ciclo = nil
        radio.descansar()
        guardar()
    }

    func saiu() {
        pausou()
        if radio.ligado { avisarIphone(false) }
        radio.soltar()
        aviso = nil
        detalhes = []
        iphoneTinhaEm = nil
        if caminho != .procurando { caminho = .procurando }
    }

    // MARK: estado

    /// Uma volta; devolve em quantos segundos dar a próxima.
    private func conferir() async -> Double {
        if aviso != nil, Date() > avisoAte { aviso = nil }
        procurarOuEsperar()
        // por Bluetooth, o adaptador manda um pacote por segundo sozinho
        if radio.ligado { avisarIphone(true); return 1 }
        guard enviando == nil else { return 0.5 }
        await sessaoPronta()
        guard !radio.ligado, enviando == nil, !Task.isCancelled else { return 0.5 }
        if caminho == .procurando || caminho == .nenhum, sessao.isReachable { caminho = .chamando }
        let r = await perguntar()
        guard !radio.ligado, enviando == nil, !Task.isCancelled else { return 0.5 }
        if let r {
            aplicar(r)
            return iphoneTinhaEm != nil ? 1.5 : 3
        }
        caminho = .nenhum
        detalhes = explicar()
        return 4
    }

    /// O adaptador é do iPhone enquanto ele estiver ligado nele, ou se acabou de pedir a vez.
    private func procurarOuEsperar() {
        let doIphone = iphoneTinhaEm.map { Date().timeIntervalSince($0) < 8 } ?? false
        if !radio.ligado, doIphone || Date() < vezDoIphoneAte { radio.descansar() } else { radio.procurar() }
    }

    /// O iPhone primeiro. A internet do relógio só entra se ele estiver fora de alcance, falhar ou demorar 7 s.
    private func perguntar() async -> Resposta? {
        motivos = [:]
        iphoneFalhou = !sessao.isReachable
        let nuvem = nuvem
        let grafico = pontos.count < 3
        return await withTaskGroup(of: Resposta.self) { g in
            g.addTask { await comPrazo(12, .iphone) { await self.peloIphone(grafico: grafico) } }
            if let nuvem {
                g.addTask {
                    await self.esperarIphone(7)
                    return await comPrazo(9, .internet) { await Self.pelaInternet(nuvem) }
                }
            }
            for await r in g {
                if r.boa { g.cancelAll(); return r }
                self.motivos[r.fonte] = r.motivo ?? r.retrato?.erro ?? "não alcança o adaptador"
                if r.fonte == .iphone { self.iphoneFalhou = true }
            }
            return nil
        }
    }

    private func esperarIphone(_ segundos: Double) async {
        let fim = Date().addingTimeInterval(segundos)
        while !iphoneFalhou, !Task.isCancelled, Date() < fim { try? await Task.sleep(for: .milliseconds(200)) }
    }

    private func aplicar(_ resposta: Resposta) {
        guard var r = resposta.retrato else { return }
        if resposta.fonte == .iphone {
            iphoneTinhaEm = r.via == "Bluetooth" ? Date() : nil
            caminho = .iphone(r.via)
            if iphoneTinhaEm != nil { radio.descansar() }
        } else {
            caminho = .internet
            porBateria(&r, Telemetria.parse(r.pacote))
        }
        detalhes = []
        mostrar(r)
    }

    private func recebeuDireto(_ d: Data) {
        guard let t = Telemetria.parse(d) else { return }
        var r = Retrato()
        r.pacote = d
        r.em = Date()
        r.via = "Bluetooth"
        r.situacao = t.vaiDormir ? "dormindo" : "ativo"
        porBateria(&r, t)
        caminho = .direto
        detalhes = []
        mostrar(r)
    }

    /// O nome e a capacidade da bateria, que o pacote não traz: da lista que o iPhone mandou.
    private func porBateria(_ r: inout Retrato, _ t: Telemetria?) {
        let b = ajustes?.bateria(t?.perfilId)
        r.bateria = b?.nome ?? retrato.bateria
        r.capacidadeWh = b?.wh ?? retrato.capacidadeWh
    }

    private func mostrar(_ r: Retrato) {
        for (ha, w) in zip(r.haS, r.potencias) { juntar(Date().addingTimeInterval(-ha), w, antigo: true) }
        // a resposta da internet pode ser de antes do que já está na tela: vale só a situação
        guard r.em >= retrato.em || tel == nil, let t = Telemetria.parse(r.pacote) else {
            retrato.situacao = r.situacao
            return
        }
        let novo = r.em > retrato.em
        retrato = r
        tel = t
        guard novo, r.situacao == "ativo" else { return }
        minuto.append((t: r.em, w: t.pBatLiq))
        minuto.removeAll { r.em.timeIntervalSince($0.t) > 60 }
        juntar(r.em, t.pBatLiq)
    }

    /// Põe a potência no gráfico: a média de cada 10 s. `antigo`: do iPhone, só onde falta.
    private func juntar(_ t: Date, _ w: Double, antigo: Bool = false) {
        let i = Int(t.timeIntervalSince1970 / 10)
        if let k = pontos.lastIndex(where: { $0.id == i }) {
            guard !antigo else { return }
            pontos[k].w = (pontos[k].w * pontos[k].n + w) / (pontos[k].n + 1)
            pontos[k].n += 1
        } else if let depois = pontos.firstIndex(where: { $0.id > i }) {
            pontos.insert(Ponto(id: i, w: w), at: depois)
        } else {
            pontos.append(Ponto(id: i, w: w))
        }
        let limite = Int(Date().timeIntervalSince1970 / 10) - 60
        pontos.removeAll { $0.id < limite }
    }

    /// Energia restante e tempo até acabar ou encher: a previsão do iPhone, ou a mesma conta com o que o relógio viu.
    var estimativa: (restanteWh: Double, tempo: TimeInterval?)? {
        guard let t = tel else { return nil }
        let soma = minuto.reduce(0.0) { $0 + $1.w }
        let media = minuto.isEmpty ? t.pBatLiq : soma / Double(minuto.count)
        guard let e = t.estimativa(capacidadeWh: retrato.capacidadeWh, potencia: media) else { return nil }
        return (e.restanteWh, retrato.tempo ?? e.tempo)
    }

    private func explicar() -> [String] {
        var l = ["Bluetooth: " + (radio.impedimento ?? "não achei o adaptador por perto"),
                 "iPhone: " + (motivos[.iphone] ?? "não respondeu")]
        if ajustes == nil {
            l.append("Internet: os ajustes não chegaram do iPhone. Abra o Adaptador nele.")
        } else {
            l.append("Internet: " + (nuvem == nil ? "desligada nos Ajustes do iPhone" : motivos[.internet] ?? "não respondeu"))
        }
        return l
    }

    // MARK: ação

    func fazer(_ a: Acao) {
        guard enviando == nil else { return }
        enviando = a
        aviso = nil
        Task {
            let inicio = Date()
            var falha = await mandar(a)
            if falha == nil, await !confirmar(a, desde: inicio) { falha = "O adaptador não confirmou. Veja se ele mudou." }
            enviando = nil
            if let falha {
                aviso = falha
                avisoAte = Date().addingTimeInterval(10)
            }
            WKInterfaceDevice.current().play(falha == nil ? .success : .failure)
        }
    }

    /// nil = o adaptador recebeu; senão, o motivo.
    private func mandar(_ a: Acao) async -> String? {
        if radio.ligado, await radio.mandar(a.bytes) { return nil }
        await sessaoPronta()
        // Um caminho de cada vez: por dois ao mesmo tempo, o pedido poderia chegar em dobro.
        let r = await comPrazo(9, .iphone) { await self.peloIphone(acao: a) }
        if let t = r.retrato, t.feito {
            aplicar(r)
            return nil
        }
        let doIphone = r.motivo ?? r.retrato?.erro ?? "não respondeu"
        if radio.ligado, await radio.mandar(a.bytes) { return nil }          // conectou enquanto isso
        guard let nuvem else { return "Não foi. iPhone: \(doIphone)." }
        do {
            try await nuvem.mandar(a.bytes)
            caminho = .internet
            return nil
        } catch {
            return "Não foi. iPhone: \(doIphone). Internet: \((error as? Nuvem.Falha)?.texto ?? "erro")."
        }
    }

    /// Só vale como feito o que aparece num pacote de depois do pedido.
    private func confirmar(_ a: Acao, desde inicio: Date) async -> Bool {
        var perto = radio.ligado || iphoneTinhaEm != nil
        let fim = Date().addingTimeInterval(perto ? 6 : 14)                  // pela internet, o ESP32 busca a cada 2 a 5 s
        while Date() < fim {
            if retrato.em > inicio.addingTimeInterval(0.3), let t = tel, a.feita(em: t) { return true }
            perto = radio.ligado
            if !perto, let r = await perguntar(), !radio.ligado { aplicar(r) }
            try? await Task.sleep(for: .milliseconds(perto ? 100 : 400))
        }
        return false
    }

    // MARK: iPhone

    /// Pede ao app do iPhone (acorda ele, se preciso). Sem `acao`, só o estado.
    private func peloIphone(acao: Acao? = nil, grafico: Bool = false) async -> Resposta {
        guard sessao.activationState == .activated else { return Resposta(fonte: .iphone, motivo: "a sessão não abriu") }
        guard sessao.isReachable else { return Resposta(fonte: .iphone, motivo: "fora de alcance") }
        var mensagem: [String: Any] = [Pedido.quando: Date().timeIntervalSince1970]
        if let acao { mensagem[Pedido.acao] = acao.bytes } else { mensagem[Pedido.estado] = true }
        if grafico { mensagem[Pedido.grafico] = true }
        let resposta = UmaVez()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { k in
                resposta.guardar(k)
                Self.enviar(mensagem, resposta)
            }
        } onCancel: {
            resposta.entregar(Resposta(fonte: .iphone, motivo: "interrompido"))
        }
    }

    // Fora da thread principal: é onde o WatchConnectivity chama as respostas.
    nonisolated private static func enviar(_ mensagem: [String: Any], _ resposta: UmaVez) {
        WCSession.default.sendMessage(mensagem, replyHandler: { d in
            let r = Retrato(dicionario: d)
            resposta.entregar(Resposta(fonte: .iphone, retrato: r, motivo: r == nil ? "resposta estranha" : r?.erro))
        }, errorHandler: { e in
            resposta.entregar(Resposta(fonte: .iphone, motivo: "não atendeu (erro \((e as NSError).code))"))
        })
        DispatchQueue.global().asyncAfter(deadline: .now() + 12) {
            resposta.entregar(Resposta(fonte: .iphone, motivo: "não respondeu em 12 s"))
        }
    }

    /// Enquanto o relógio está ligado no adaptador, o iPhone fica sabendo (a cada 20 s) e não estranha a falta dele.
    private func avisarIphone(_ direto: Bool) {
        guard sessao.activationState == .activated, sessao.isReachable else { return }
        if direto, Date().timeIntervalSince(avisadoEm) < 20 { return }
        avisadoEm = direto ? Date() : .distantPast
        sessao.sendMessage([Pedido.direto: direto], replyHandler: nil, errorHandler: nil)
    }

    /// O app do iPhone abriu e quer o Bluetooth: solta por 8 s. Se ele não conectar (está longe), o relógio volta e fica.
    private func darAVez() {
        guard radio.ligado, Date() > naoSoltaAte else { return }
        naoSoltaAte = Date().addingTimeInterval(120)
        vezDoIphoneAte = Date().addingTimeInterval(8)
        avisadoEm = .distantPast
        radio.soltar()
        caminho = .chamando
    }

    /// Logo que o app abre, a sessão com o iPhone ainda está subindo.
    private func sessaoPronta() async {
        for _ in 0..<10 where sessao.activationState != .activated {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    // MARK: internet do relógio

    nonisolated private static func pelaInternet(_ nuvem: Nuvem) async -> Resposta {
        do {
            let l = try await nuvem.ler()
            guard let p = l.pacote, let hora = l.hora else { return Resposta(fonte: .internet, motivo: "sem dados do adaptador") }
            var r = Retrato()
            r.pacote = p
            r.em = hora
            r.via = "internet"
            r.situacao = l.situacao
            return Resposta(fonte: .internet, retrato: r)
        } catch {
            return Resposta(fonte: .internet, motivo: (error as? Nuvem.Falha)?.texto ?? "erro")
        }
    }

    // MARK: guardado

    /// Ao abrir, os últimos números aparecem na hora, com a idade deles, enquanto os novos não chegam.
    private func guardar() {
        guard tel != nil else { return }
        var d = retrato.dicionario
        d["gs"] = nil
        d["gw"] = nil
        UserDefaults.standard.set(d, forKey: "retrato")
    }

    private func abrirGuardado() {
        guard let d = UserDefaults.standard.dictionary(forKey: "retrato"), var r = Retrato(dicionario: d),
              let t = Telemetria.parse(r.pacote) else { return }
        r.tempo = nil
        retrato = r
        tel = t
    }
}

/// A resposta de um caminho: o retrato, ou por que não deu.
struct Resposta: Sendable {
    enum Fonte: Hashable, Sendable { case iphone, internet }
    var fonte: Fonte
    var retrato: Retrato?
    var motivo: String?

    /// Sabe do adaptador, mesmo que seja para dizer que ele dorme ou está fora do ar.
    var boa: Bool { retrato.map { $0.erro == nil && !$0.pacote.isEmpty } ?? false }
}

/// Corta o que passar do prazo: nenhum caminho pode segurar os outros.
func comPrazo(_ segundos: Int, _ fonte: Resposta.Fonte,
              _ pergunta: @escaping @Sendable () async -> Resposta) async -> Resposta {
    await withTaskGroup(of: Resposta.self) { g in
        g.addTask(operation: pergunta)
        g.addTask {
            try? await Task.sleep(for: .seconds(segundos))
            return Resposta(fonte: fonte, motivo: "não respondeu em \(segundos) s")
        }
        let r = await g.next() ?? Resposta(fonte: fonte)
        g.cancelAll()
        return r
    }
}

/// Entrega só a primeira resposta: a do iPhone, o erro, o fim do prazo ou a desistência.
private final class UmaVez: @unchecked Sendable {
    private let trava = NSLock()
    private var k: CheckedContinuation<Resposta, Never>?
    private var adiantada: Resposta?
    private var acabou = false

    func guardar(_ k: CheckedContinuation<Resposta, Never>) {
        trava.lock()
        if let r = adiantada {               // desistiram antes de começar
            trava.unlock()
            k.resume(returning: r)
            return
        }
        self.k = k
        trava.unlock()
    }

    func entregar(_ r: Resposta) {
        trava.lock()
        guard !acabou else { trava.unlock(); return }
        acabou = true
        let quem = k
        k = nil
        if quem == nil { adiantada = r }
        trava.unlock()
        quem?.resume(returning: r)
    }
}

extension Controle: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                             error: Error?) {}

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard message[Pedido.solte] != nil else { return }
        Task { @MainActor in self.darAVez() }
    }
}
