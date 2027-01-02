import ActivityKit
import Foundation

/// Compilado nos dois alvos (app e extensão da Live Activity).
/// Mudar um campo aqui exige rebuild dos dois: o iOS decodifica o estado
/// mandado pelo app com a versão da extensão.
struct AdaptadorAtributos: ActivityAttributes {

    public struct ContentState: Codable, Hashable {
        /// 0 parado, 1 alimentando, 2 carregando, 3 em repouso, 4 sem conexão
        var estado: Int
        var soc: Double               // %
        var socValida: Bool
        var pUsbc: Double             // W na porta USB-C (saindo ou entrando)
        var pBat: Double              // W na bateria
        var vUsbc: Double             // V
        var iUsbc: Double             // A
        var vBat: Double              // V
        var eficiencia: Double?       // 0...1
        var energiaSessao: Double     // Wh entregues (alimentando) ou recebidos (carregando) nesta sessão
        var fim: Date?                // quando acaba (alimentando) ou enche (carregando)
        var inicioFim: Date?          // desde quando a previsão vale (contagem regressiva)
        var cheia: Bool
        var ventoinha: Bool
        var resumo: String?           // ao terminar: "Entregou 12 Wh em 40 min"
        var atualizado: Date
        /// v9.4: por onde sai (nil = USB-C; "USB-A"; "USB-C e A"). pUsbc passa a ser a soma das portas,
        /// e vUsbc/iUsbc são os da USB-A quando só ela está em uso.
        var portaSaida: String? = nil
        /// v9.4: com as duas portas em uso, a USB-A (W, V, A); pUsbc - pA é a USB-C.
        var pA: Double? = nil
        var vA: Double? = nil
        var iA: Double? = nil
        /// 1.3: quando a carga ou a descarga começou. O app acordado no meio dela continua a conta daqui.
        var inicioSessao: Date? = nil
    }

    var nome: String

    static let parado = 0
    static let alimentando = 1
    static let carregando = 2
    static let repouso = 3
    static let semConexao = 4
}
