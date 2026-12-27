import Foundation
import UIKit

// Duas coisas que o app faz fora da tela:
// - instalado do zero, busca no adaptador e no servidor o que os dados antigos tinham (baterias e histórico);
// - atende o relógio (PonteRelogio.swift), com o app fechado ou aberto.

extension Conversor {

    /// O servidor do adaptador; nil com a internet desligada nos Ajustes.
    var nuvem: Nuvem? {
        guard usarInternet, let u = URL(string: siteURL.trimmingCharacters(in: .whitespaces)),
              u.scheme == "https" || u.scheme == "http" else { return nil }
        return Nuvem(site: u, chave: Chaveiro.chaveAdaptador)
    }

    /// No meio de algo que fechar o app estragaria: a atualização espera (Atualizacao.swift).
    var ocupado: Bool {
        progressoTexto != nil || procurandoRedes || (bleConectado && (1...4).contains(tel?.u2Grava ?? 0))
    }

    // MARK: app recém-instalado

    /// Ao abrir o app. Com os dados no lugar, não faz nada.
    func completaAppNovo() {
        if !perfisProntos { Task { await trazBaterias() } }
        if !historicoCompleto { completaHistorico() }
    }

    /// Todos os registros que o servidor guarda já foram baixados.
    var historicoCompleto: Bool {
        get { UserDefaults.standard.bool(forKey: "histCompleto") }
        set { UserDefaults.standard.set(newValue, forKey: "histCompleto") }
    }

    /// O servidor guarda cada registro desde a v9.2 do ESP32, inclusive os que já saíram da memória dele.
    func completaHistorico() {
        guard !completandoHistorico, let n = nuvem else { return }
        completandoHistorico = true
        Task { @MainActor in
            defer { completandoHistorico = false }
            var desde: UInt32 = 1
            for _ in 0..<60 {
                guard let r = try? await n.historico(desde: desde) else { return }    // sem internet: na próxima vez que abrir
                Historico.shared.recebeuRemoto(r.registros, status: nil)
                let fim = [UInt8](r.registros.suffix(32).prefix(4))
                guard r.mais, fim.count == 4 else { break }
                let ultimo = UInt32(fim[0]) | UInt32(fim[1]) << 8 | UInt32(fim[2]) << 16 | UInt32(fim[3]) << 24
                guard ultimo >= desde else { break }
                desde = ultimo + 1
            }
            historicoCompleto = true
        }
    }

    /// As baterias que o adaptador conhece (número e nome). Sem isto, a lista de fábrica apagaria a dele.
    /// nil = trouxe; senão, o motivo.
    @discardableResult
    func trazBaterias() async -> String? {
        guard !trazendoBaterias else { return nil }
        guard let n = nuvem else { return "O acesso pela internet está desligado em Ajustes › Nome, Wi-Fi e internet." }
        trazendoBaterias = true
        defer { trazendoBaterias = false }
        let l: Nuvem.Leitura
        do { l = try await n.ler() } catch { return "Não deu para perguntar ao servidor: \((error as? Nuvem.Falha)?.texto ?? "erro")." }
        guard !l.baterias.isEmpty else { return "O servidor não tem os nomes das baterias. Confira a lista à mão." }
        var lista = l.baterias.prefix(8).map {
            PerfilBateria(id: $0.id, nome: $0.nome, nominalAh: PerfilBateria.ah(doNome: $0.nome) ?? 4)
        }
        // a capacidade que o ESP32 usa na bateria encaixada sai da energia que resta e da %
        if let t = tel ?? l.pacote.flatMap(Telemetria.parse), t.socPelaEnergia, t.soc >= 30, let resta = t.restanteWh,
           let i = lista.firstIndex(where: { $0.id == t.perfilId }) {
            let wh = resta / (t.soc / 100), nominal = lista[i].nominalAh * Conversor.tensaoNominal
            if abs(wh - nominal) > 1.5, wh > nominal * 0.4, wh < nominal * 1.3 {
                lista[i].medidaWh = (wh * 10).rounded() / 10
            }
        }
        perfis = Array(lista)
        aprendeCapacidadePeloHistorico()
        return nil
    }

    /// A chave copiada no app antigo (Copiar a chave), no gerenciador de senhas ou no Worker. Devolve o que dizer na tela.
    func colarChave() -> String {
        guard let t = UIPasteboard.general.string, !t.isEmpty else {
            return "Não há texto copiado, ou o iPhone não deixou colar. Copie a chave e toque de novo."
        }
        guard Chaveiro.guardaChaveAdaptador(t) else {
            return "O que está copiado não é a chave: ela tem 64 caracteres, só números e letras de a até f."
        }
        avisaLA()
        avisaRelogio()
        return "Chave guardada neste iPhone."
    }

    /// Compara a chave daqui com a do servidor, sem mudar nada em lugar nenhum.
    func conferirChave() async -> (certa: Bool, texto: String) {
        guard let n = nuvem else { return (false, "O acesso pela internet está desligado em Nome, Wi-Fi e internet.") }
        guard n.chave != nil else { return (false, "Ainda não há chave aqui.") }
        do {
            return try await n.chaveConfere()
                ? (true, "É a chave certa: o servidor aceitou.")
                : (false, "Não é a chave do servidor. Copie de novo no app antigo.")
        } catch { return (false, "Não deu para conferir: \((error as? Nuvem.Falha)?.texto ?? "erro").") }
    }

    // MARK: relógio

    /// Um ajuste que o relógio usa mudou. (Numa tarefa: pode ser chamado enquanto o Conversor ainda está nascendo.)
    func avisaRelogio() {
        Task { @MainActor in PonteRelogio.shared.mandarAjustes() }
    }

    var ajustesParaRelogio: AjustesRelogio {
        var a = AjustesRelogio()
        if usarInternet {
            a.site = siteURL.trimmingCharacters(in: .whitespaces)
            a.chave = Chaveiro.chaveAdaptadorHex ?? ""
        }
        a.pausa = UserDefaults.standard.object(forKey: "pausaReliga") as? Int ?? 250
        a.baterias = perfis.map { AjustesRelogio.Bateria(id: $0.id, nome: $0.nome, wh: $0.capacidadeWh) }
        return a
    }

    /// O adaptador agora, pelo caminho que o iPhone tiver.
    func retratoParaRelogio() async -> Retrato {
        // acabou de ser acordado pelo relógio: o Bluetooth costuma conectar em ~1 s
        if !bleConectado, Date().timeIntervalSince(nasceu) < 5 { await esperaBluetooth(1.5) }
        if bleConectado {
            await esperaPacote(depoisDe: Date().addingTimeInterval(-3), por: 2)
            if let p = pacoteBruto, let em = ultimoPacote, Date().timeIntervalSince(em) < 10 {
                return retrato(p, em: em, via: "Bluetooth", situacao: "ativo")
            }
        }
        // com o app aberto e sem Bluetooth, ele já está lendo o servidor a cada 2 s
        if conexao == .internet, statusRemoto == "ativo", let p = pacoteBruto, let em = ultimoPacote,
           Date().timeIntervalSince(em) < 6 {
            return retrato(p, em: em, via: "internet", situacao: "ativo")
        }
        var motivo: String? = "a internet do adaptador está desligada no iPhone"
        if let n = nuvem {
            do {
                let l = try await n.ler()
                let hora = l.hora ?? .distantPast
                // o que o Bluetooth trouxe por último pode ser mais novo que o do servidor
                if let p = l.pacote, hora >= (ultimoPacote ?? .distantPast) || l.situacao == "ativo" {
                    return retrato(p, em: hora, via: "internet", situacao: l.situacao)
                }
                motivo = nil                                     // o servidor respondeu: ele está mesmo fora do ar
            } catch { motivo = (error as? Nuvem.Falha)?.texto ?? "erro" }
        }
        // sem caminho: o último pacote que este iPhone recebeu, se recebeu
        var r = Retrato()
        if let p = pacoteBruto, let em = ultimoPacote { r = retrato(p, em: em, via: "", situacao: "offline") }
        r.situacao = dormindo ? "dormindo" : "offline"
        if r.pacote.isEmpty { r.erro = motivo ?? "sem dados do adaptador" }
        else if !dormindo { r.erro = motivo }                     // dormindo, não alcançar é o normal
        return r
    }

    private func retrato(_ pacote: Data, em: Date, via: String, situacao: String) -> Retrato {
        var r = Retrato()
        r.pacote = pacote
        r.em = em
        r.via = via
        r.situacao = situacao
        let b = perfil(de: Telemetria.parse(pacote))
        r.capacidadeWh = b?.capacidadeWh ?? 4 * Conversor.tensaoNominal
        r.bateria = b?.nome ?? ""
        // só com os pacotes chegando aqui há a média do último minuto
        if pacote == pacoteBruto, situacao == "ativo" { r.tempo = estimativa()?.tempo }
        return r
    }

    /// Uma ação do relógio. `erro` nil = o adaptador recebeu (ou está na fila do servidor); quem confirma o efeito é o
    /// pacote seguinte.
    func mandarDoRelogio(_ a: Acao) async -> String? {
        if !bleConectado, Date().timeIntervalSince(nasceu) < 5 { await esperaBluetooth(2) }
        let saida = Date()
        if escreveBLE(a.bytes) {
            await esperaPacote(depoisDe: saida.addingTimeInterval(0.15), por: 1.5)     // o ESP32 responde logo com o estado novo
            return nil
        }
        guard let n = nuvem else { return "o iPhone está sem Bluetooth com o adaptador" }
        guard n.chave != nil else { return "falta a chave do adaptador no iPhone" }
        do { try await n.mandar(a.bytes); return nil } catch { return (error as? Nuvem.Falha)?.texto ?? "erro" }
    }

    /// Os últimos 10 min da potência da bateria, uma média a cada 10 s (só onde há dados).
    func graficoParaRelogio() -> (haS: [Double], potencias: [Double]) {
        let agora = Date()
        var soma = [Double](repeating: 0, count: 60), n = [Int](repeating: 0, count: 60)
        for a in historico.reversed() {
            let i = Int(agora.timeIntervalSince(a.t) / 10)
            guard i < 60 else { break }
            soma[max(0, i)] += a.pBat
            n[max(0, i)] += 1
        }
        let com = soma.indices.filter { n[$0] > 0 }
        return (com.map { Double($0) * 10 + 5 }, com.map { (soma[$0] / Double(n[$0]) * 10).rounded() / 10 })
    }

    private func esperaBluetooth(_ segundos: Double) async {
        let fim = Date().addingTimeInterval(segundos)
        while !bleConectado, conexao != .bluetoothDesligado, Date() < fim { try? await Task.sleep(for: .milliseconds(100)) }
    }

    private func esperaPacote(depoisDe inicio: Date, por segundos: Double) async {
        let fim = Date().addingTimeInterval(segundos)
        while bleConectado, (ultimoPacote ?? .distantPast) < inicio, Date() < fim { try? await Task.sleep(for: .milliseconds(80)) }
    }
}

extension PerfilBateria {
    /// "5 Ah", "PowerStack 1,7Ah" → 5; 1,7.
    static func ah(doNome nome: String) -> Double? {
        guard let r = nome.range(of: #"\d+([.,]\d+)?\s*[Aa][Hh]"#, options: .regularExpression) else { return nil }
        let n = nome[r].prefix { $0.isNumber || $0 == "." || $0 == "," }.replacingOccurrences(of: ",", with: ".")
        guard let v = Double(n), (0.5...12).contains(v) else { return nil }
        return v
    }
}
