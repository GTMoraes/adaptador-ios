import Combine
import Foundation
import UIKit
import WatchConnectivity

/// O lado do iPhone na conversa com o app do relógio.
///
/// O relógio pergunta ou pede uma ação; o iPhone responde com o pacote do adaptador, pelo Bluetooth que ele já mantém ou
/// pelo servidor. O pedido acorda este app em segundo plano, então ele não precisa estar aberto.
///
/// O adaptador aceita uma conexão Bluetooth por vez, e a preferência é do iPhone, que cuida dos avisos, do histórico e da
/// Atividade ao Vivo. O relógio só conecta direto quando o iPhone não está conectado, avisa enquanto estiver, e solta
/// quando o app do iPhone abre (`Pedido.solte`) ou quando sai da tela.
@MainActor
final class PonteRelogio: NSObject, ObservableObject {
    static let shared = PonteRelogio()

    enum Situacao { case conferindo, semRelogio, faltaInstalar, instalado }
    @Published private(set) var situacao = Situacao.conferindo
    /// O último pedido do relógio, para conferir em Ajustes se ele está chegando.
    @Published private(set) var ultimoPedido: String?
    @Published private(set) var envio = "ainda não"
    /// O último aviso do relógio de que está ligado no adaptador (ele repete a cada 20 s).
    @Published private var diretoEm: Date?
    var relogioNoBluetooth: Bool { diretoEm.map { Date().timeIntervalSince($0) < 45 } ?? false }

    /// Chamado ao abrir o app, antes de qualquer tela: acordado pelo relógio, o app roda sem tela nenhuma.
    func ligar() {
        guard WCSession.isSupported() else { situacao = .semRelogio; return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    private func conferir() {
        let s = WCSession.default
        guard s.activationState == .activated else { situacao = .conferindo; return }
        situacao = !s.isPaired ? .semRelogio : (s.isWatchAppInstalled ? .instalado : .faltaInstalar)
        mandarAjustes()
    }

    /// Também quando a chave, o endereço, as baterias ou a pausa do ↻ mudam.
    func mandarAjustes() {
        let s = WCSession.default
        guard WCSession.isSupported(), s.activationState == .activated, s.isPaired, s.isWatchAppInstalled else { return }
        let a = Conversor.shared.ajustesParaRelogio
        do {
            try s.updateApplicationContext(a.contexto)
            envio = a.site.isEmpty ? "sem a internet (desligada aqui)"
                : a.chave.isEmpty ? "sem a chave: pela internet, só leitura" : "endereço, chave e baterias"
        } catch {
            envio = "não foi (erro \((error as NSError).code))"
        }
    }

    /// O app do iPhone está na tela: o relógio solta o adaptador e passa a ver por aqui.
    func pedirParaSoltar() {
        guard relogioNoBluetooth, WCSession.default.isReachable else { return }
        WCSession.default.sendMessage([Pedido.solte: true], replyHandler: nil, errorHandler: nil)
    }

    private func relogioDisse(direto: Bool) {
        diretoEm = direto ? Date() : nil
        // o Conversor nasce aqui se o app estava fechado: já fica esperando a vez no Bluetooth
        guard direto else { return }
        Conversor.shared.relogioAssumiu()
        if UIApplication.shared.applicationState == .active { pedirParaSoltar() }
    }

    private func atender(acao: Data?, grafico: Bool, feitoEm quando: Double) async -> Retrato {
        // Acordado em segundo plano, o app tem poucos segundos: pede mais ao iOS.
        let tarefa = UIApplication.shared.beginBackgroundTask(withName: "relogio")
        defer { UIApplication.shared.endBackgroundTask(tarefa) }
        let conv = Conversor.shared
        let inicio = Date()
        var r: Retrato
        if let acao {
            // O relógio desiste em 9 s e tenta outro caminho: atender depois disso poderia desfazer um pedido mais novo.
            let falha: String?
            if inicio.timeIntervalSince1970 - quando > 9 { falha = "o pedido chegou tarde ao iPhone" }
            else if let a = Acao(bytes: acao) { falha = await conv.mandarDoRelogio(a) }
            else { falha = "o iPhone não conhece esse pedido (app antigo?)" }
            r = await conv.retratoParaRelogio()
            r.feito = falha == nil
            r.erro = falha
        } else {
            r = await conv.retratoParaRelogio()
            if grafico { (r.haS, r.potencias) = conv.graficoParaRelogio() }
        }
        let levou = String(format: "%.1f s", Date().timeIntervalSince(inicio)).replacingOccurrences(of: ".", with: ",")
        ultimoPedido = "\(Date().formatted(date: .omitted, time: .standard)) · \(r.via.isEmpty ? "sem caminho" : r.via) · \(levou)"
        return r
    }
}

// Estes avisos chegam fora da thread principal.
extension PonteRelogio: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                             error: Error?) {
        Task { @MainActor in self.conferir() }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.conferir() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    /// Trocou de relógio: liga a sessão do novo.
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let direto = message[Pedido.direto] as? Bool else { return }
        Task { @MainActor in self.relogioDisse(direto: direto) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        let acao = message[Pedido.acao] as? Data
        let grafico = message[Pedido.grafico] != nil
        let quando = message[Pedido.quando] as? Double ?? 0
        Task { @MainActor in
            let r = await self.atender(acao: acao, grafico: grafico, feitoEm: quando)
            replyHandler(r.dicionario)
        }
    }
}
