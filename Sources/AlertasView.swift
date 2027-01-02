import SwiftUI
import UIKit

/// Ajustes > Avisos: o que vira notificação.
struct AlertasView: View {
    @EnvironmentObject var conv: Conversor

    var body: some View {
        Form {
            geral
            if conv.avisos {
                alimentando
                carregando
                fimDeSessao
                conexao
            }
        }
        .navigationTitle("Avisos")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { conv.conferePermissao() }
    }

    private var geral: some View {
        Section {
            Toggle("Avisos ligados", isOn: $conv.avisos)
            if conv.avisosPermitidos == false {
                VStack(alignment: .leading, spacing: 6) {
                    Label("O iPhone está bloqueando as notificações do Adaptador.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Button("Abrir os Ajustes do iPhone") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                }
                .font(.callout)
            }
            Button {
                conv.testarAviso()
            } label: {
                Label("Mandar um aviso de teste", systemImage: "bell.badge")
            }
        } footer: {
            Text("Os avisos chegam com o app fechado e com o iPhone bloqueado: o iOS o acorda quando o conversor aparece no "
                 + "Bluetooth. Se você fechar o app deslizando para cima, eles param até você abri-lo de novo.")
        }
    }

    private var alimentando: some View {
        Section {
            Toggle("Meia bateria (50%)", isOn: $conv.prefsAlertas.metade)
            Toggle(isOn: $conv.prefsAlertas.bateriaFraca) {
                Text("Bateria fraca (\(conv.prefsAlertas.limiteFraca)%)")
            }
            if conv.prefsAlertas.bateriaFraca {
                Stepper("Avisar em \(conv.prefsAlertas.limiteFraca)%",
                        value: $conv.prefsAlertas.limiteFraca, in: 15...40, step: 5)
            }
            Toggle("Bateria quase no fim (10%)", isOn: $conv.prefsAlertas.bateriaCritica)
            Toggle(isOn: $conv.prefsAlertas.tempoRestante) {
                Text("Faltam \(conv.prefsAlertas.minutosRestantes) min de bateria")
            }
            if conv.prefsAlertas.tempoRestante {
                Stepper("Avisar com \(conv.prefsAlertas.minutosRestantes) min",
                        value: $conv.prefsAlertas.minutosRestantes, in: 5...60, step: 5)
            }
            Toggle(isOn: $conv.prefsAlertas.queda) {
                VStack(alignment: .leading) {
                    Text("O aparelho passou a puxar menos")
                    Text("Potência caiu para menos de 60% do pico (USB-C e USB-A, cada uma por si)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $conv.prefsAlertas.fimDispositivo) {
                VStack(alignment: .leading) {
                    Text("O aparelho parece quase carregado")
                    Text("Puxando menos de 25% do pico por 1 minuto, em cada porta").font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Alimentando outro aparelho")
        }
    }

    private var carregando: some View {
        Section {
            Toggle("Bateria acima de 95%", isOn: $conv.prefsAlertas.acima95)
            Toggle("Bateria cheia", isOn: $conv.prefsAlertas.cheia)
            Toggle(isOn: $conv.prefsAlertas.carregadorLento) {
                VStack(alignment: .leading) {
                    Text("Carregador lento")
                    Text("Menos de 18 W entrando por 1 minuto").font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("A queda de velocidade da própria carga usa o mesmo aviso de “puxar menos” acima, "
                 + "e não conta acima de 90%, onde a carga diminui de propósito.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("Carregando a bateria")
        }
    }

    private var fimDeSessao: some View {
        Section {
            Toggle(isOn: $conv.prefsAlertas.parouSaida) {
                VStack(alignment: .leading) {
                    Text("Parou de alimentar o aparelho")
                    Text("Com as duas portas em uso, também quando uma delas para (aparelho tirado ou cheio)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle("A bateria parou de carregar antes de encher", isOn: $conv.prefsAlertas.parouEntrada)
            Toggle(isOn: $conv.prefsAlertas.convite) {
                VStack(alignment: .leading) {
                    Text("Convite para a Live Activity")
                    Text("Com o app fechado, se ela não puder começar sozinha (sem internet, por exemplo). Um toque e ela começa.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $conv.prefsAlertas.inicio) {
                VStack(alignment: .leading) {
                    Text("Começou a alimentar ou a carregar")
                    Text("Aviso simples, quando a Live Activity não avisa. Com uma porta em uso, também quando a outra começa")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Começo e fim")
        } footer: {
            Text("Os avisos de fim trazem quanta energia passou e quanto tempo durou.")
        }
    }

    private var conexao: some View {
        Section {
            Toggle("Sem sinal do conversor por 1 minuto", isOn: $conv.prefsAlertas.conexaoPerdida)
        } header: {
            Text("Conexão")
        } footer: {
            Text("Só enquanto ele estava alimentando, carregando ou num teste de capacidade.")
        }
    }
}
