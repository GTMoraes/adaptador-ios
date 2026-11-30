# App "Adaptador" (iPhone)

Mostra a bateria DeWalt e o conversor USB-C em tempo real, pelo Bluetooth do ESP32 (Fase 2).
SwiftUI + CoreBluetooth + Swift Charts, sem dependências. iOS 17 ou mais novo, só iPhone.

- **Painel:**
  - porcentagem e estado (carregando, alimentando, parado, em repouso); com o ESP32 v8, a % é pela energia
    (referência na carga completa e no corte, contando o que entra e sai), e o texto embaixo diz de onde ela vem;
  - energia restante e tempo estimado;
  - a bateria em uso, num menu logo abaixo: escolher uma ou "Detectar sozinho" (ESP32 v8: pela resistência
    interna e pela capacidade estimada), e "Editar baterias…";
  - tensão, corrente e potência da bateria e da USB-C;
  - eficiência e perda;
  - gráfico de potência e de carga (5, 15 ou 60 min);
  - energia e mAh desde que a bateria foi encaixada;
  - detalhes técnicos.
- **Capacidade:** teste de capacidade, da bateria cheia até o conversor desligar, ou pela carga, da bateria
  vazia até completar (vale pelos mAh; nas estimativas, usa os mAh × 18 V). O app percebe qual dos dois é.
  - Soma a energia que sai da bateria e guarda o resultado (Wh, mAh, % da nominal, duração, potência média).
  - Termina sozinho quando a bateria acaba, mesmo se ela cortar e levar o ESP32 junto: 2 min sem dados com a tensão abaixo de 17 V.
  - O progresso fica salvo a cada segundo. Se o app fechar, ele continua de onde parou.
  - Um resultado pode virar a capacidade usada nas estimativas do Painel.
  - Com o ESP32 v6 ou mais novo, o teste é somado pelos registros do histórico: o iPhone pode ir embora
    no meio, e o resultado sai quando ele volta. Uma descarga ou carga do Histórico também pode virar resultado
    ("Guardar como teste de capacidade").
- **Avisos** (Ajustes › Avisos; cada um liga e desliga):
  - alimentando outro aparelho: meia bateria (50%), bateria fraca (20%, ajustável), quase no fim (10%),
    "faltam N min" (15, ajustável), o aparelho passou a puxar menos (abaixo de 60% do pico por 30 s),
    o aparelho parece quase carregado (abaixo de 25% do pico e de 4 W por 1 min);
  - carregando a bateria: acima de 95%, cheia, carregador lento (menos de 18 W por 1 min), queda de velocidade
    (só abaixo de 90%, porque perto de cheia a carga diminui de propósito);
  - começo e fim: parou de alimentar (com Wh entregues e duração; vira "bateria esgotada" se a tensão caiu),
    a bateria parou de carregar antes de encher, e (desligado por padrão) começou a alimentar ou a carregar;
  - conexão: sem sinal do conversor por 1 minuto, se ele estava ocupado ou num teste;
  - um estado só vale depois de 4 s seguidos (a negociação do PD não vira aviso), e cada aviso de nível só volta a
    valer depois de a bateria sair da faixa com folga. Ao abrir o app, o que já passou do limite não avisa.
- **Live Activity** (tela de bloqueio e Dynamic Island), no estilo do ChargeSpeed:
  - potência na USB-C, % da bateria, potência na bateria, tensão e corrente, eficiência, energia da sessão;
  - hora em que a bateria acaba (alimentando) ou enche (carregando), com contagem regressiva feita pelo próprio iOS;
  - começa sozinha ao abrir o app com o conversor alimentando ou carregando (ou pelo botão no Painel e em Ajustes);
  - com o app fechado, o iOS não deixa criá-la: no começo da carga ou da descarga chega um convite (notificação);
    um toque abre o app e ela começa;
  - ao terminar, mostra o resumo ("Entregou 12 Wh em 40 min") e some 5 min depois (ajustável), mesmo com o ESP32
    já dormindo; 10 min sem conexão também encerra; renovada ao abrir o app depois de 7 h.
- **Histórico** (ESP32 v6):
  - cada minuto de carga ou descarga, baixado do ESP32 e guardado no iPhone;
  - gráfico dos últimos 14 dias e totais de hoje, 7 dias, 30 dias e tudo;
  - cada dia com o gráfico por hora e as sessões, e cada sessão com a curva minuto a minuto;
  - cargas sem data ficam na ordem certa, e você define a data no app;
  - exporta CSV.
- **Ajustes:**
  - baterias (Ajustes › Baterias): até 8, com nome, Ah nominais, capacidade medida e a resistência aprendida;
  - acender, apagar e alternar a tela do conversor; reiniciar a telinha se ela travar;
  - zerar contadores e marcar bateria cheia;
  - avisos e Live Activity;
  - ventoinha automática, ligada ou desligada (ESP32 v8 + U2 v3.3);
  - versão do U2 e "Atualizar o U2 para a v3.3" / "Voltar para a v3.2": o ESP32 v8 grava o U2 pelo SWD, sem o Pico;
  - modo SWD (para gravar o U2 com o Pico);
  - atualizar o ESP32 por Wi-Fi (abre a rede DW-USBC-OTA por 5 min; sem aviso de conexão perdida nesse tempo);
  - tela do ESP32 (OLED), em Ajustes › Tela do ESP32: quais telas se revezam e por quanto tempo, brilho,
    texto ao encaixar a bateria, avisos de manutenção e teste da tela (ESP32 v7; até a v6, nada, painel,
    gráfico ou alternando);
  - texto da telinha: editor com prévia no pixel exato (as mesmas fontes da U8g2, em `FontesOLEDDados.swift`),
    fonte, alinhamento, espaçamento, inverter, parado ou rolando para a esquerda ou para cima, e a velocidade;
  - build instalada, reinícios da telinha e o motivo do último (ESP32 v5 + U2 v3.2), e o diagnóstico
    dos fios 3 e 4 que acordam o ESP32 (v5.2).

Com tudo parado, o ESP32 entra em sono profundo (firmware v4). O app mostra "repouso profundo" com os últimos números,
encerra a Live Activity e não avisa de conexão perdida. Ele acorda quando o conversor acorda (botão, aparelho ou
carregador), e o app reconecta sozinho.

Funciona com o app em segundo plano (`bluetooth-central`): o teste continua, os avisos chegam e a Live Activity anda
com o iPhone bloqueado. Fechar o app à força (deslizar para cima no seletor) para tudo isso até abrir de novo.

## Estrutura

```
app-ios/                          ← esta pasta é o repositório
├── project.yml                   XcodeGen: gera o .xcodeproj no GitHub Actions
├── Sources/                      o app
│   ├── AdaptadorApp.swift        entrada, abas e peças de tela
│   ├── Telemetria.swift          pacote BLE de 58 bytes, estados, formatação
│   ├── Conversor.swift           Bluetooth, histórico, estimativas, teste de capacidade, envio dos avisos
│   ├── Remoto.swift              v9: MQTT por WebSocket (wss://mqtt.frx9.com) e senhas no Keychain
│   ├── WifiAdaptador.swift       v9: redes, rede própria e acesso pela internet (Ajustes › Wi-Fi e internet)
│   ├── Alertas.swift             regras dos avisos (o que vira notificação e quando)
│   ├── AtividadeAoVivo.swift     cria, atualiza e encerra a Live Activity
│   ├── PainelView.swift
│   ├── CapacidadeView.swift
│   ├── AjustesView.swift
│   ├── AlertasView.swift         Ajustes › Avisos
│   ├── BuildInfo.swift           reescrito pelo workflow (build e commit no rodapé)
│   └── Assets.xcassets           ícone (desenho original, gerado por ferramentas/icone.py)
├── Atividade/                    extensão da Live Activity (tela de bloqueio e Dynamic Island)
│   └── AdaptadorAtividade.swift
├── Compartilhado/                entra nos dois alvos
│   └── AtividadeAtributos.swift  o que o app manda para a Live Activity
├── PARA-A-PASTA-.github-workflows/build-ipa.yml   → vai para .github/workflows/
├── .gitignore, .gitattributes
└── ferramentas/icone.py
```

O caminho é o do NFSU2 (Manual de builds, seção 9): app nativo em Swift, subida **por git** e TestFlight com a
**assinatura gerenciada pela Apple**.

## Uma vez só

### Apple (você faz; são os passos da seção 9.3 do manual)

1. developer.apple.com › Identifiers › **+** › App IDs › App: dois App IDs explícitos, **sem marcar nenhuma capability**
   (notificação local e Live Activity não precisam):
   - `com.gtm.adaptador`, descrição "Adaptador";
   - `com.gtm.adaptador.atividade`, descrição "Adaptador Live Activity" (a extensão; vai dentro do app).
2. App Store Connect › Apps › **+** › New App: o mesmo bundle ID, um SKU qualquer e um nome que não exista na loja
   (ex.: "Adaptador USB-C GTM"). Esse nome não aparece no iPhone; lá aparece "Adaptador".
3. A chave da API do App Store Connect (Team Key, função Admin) é da equipe, não do app. **Pode usar a mesma do NFSU2.**
4. TestFlight › Test Information: descrição e e-mail de feedback. TestFlight › Internal Testing › **+**: grupo com você,
   distribuição automática.

### GitHub

1. Crie o repositório **público** e vazio `GTMoraes/adaptador-ios`. Público tem minutos de macOS ilimitados, e não há
   segredo nenhum no código.
2. Settings › Secrets and variables › Actions: os mesmos quatro segredos do repositório do NFSU2:
   `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` (o texto do `.p8`, com BEGIN/END) e `APPLE_TEAM_ID`.
   Sem eles, o build compila mas pula o TestFlight.
3. No PowerShell:

```powershell
cd C:\claudin\gtm\2026\random\adaptador-usbc-dewalt\app-ios
New-Item -ItemType Directory -Force .github\workflows | Out-Null
Move-Item -Force PARA-A-PASTA-.github-workflows\build-ipa.yml .github\workflows\build-ipa.yml
Remove-Item PARA-A-PASTA-.github-workflows
git init -b main
git add .
git status            # confira: nada de .p8, .env, build ou .xcodeproj
git commit -m "Primeira versão do app"
git remote add origin https://github.com/GTMoraes/adaptador-ios.git
git push -u origin main
```

O push dispara o workflow **Gerar e enviar ao TestFlight**. Ele leva uns 10 min. A build aparece no app TestFlight do
iPhone uns 10 a 20 min depois. O rodapé do Painel mostra `build N · commit`: se não bater com o do Actions, a
build instalada não é a nova.

## Dia a dia

Eu gravo os arquivos nesta pasta (conferidos por hash) e você roda:

```powershell
git add -A
git commit -m "<o que mudou>"
git push
```

Mudança só em `.md` ou em `ferramentas/` não dispara build. O botão **Run workflow** do Actions faz uma build sob
demanda, por exemplo para renovar os 90 dias do TestFlight.

## Protocolo (resumo; detalhes em ../esp32/FASE2.md)

- Serviço `a1d50001-7c3e-4b8a-9d2f-5e6c0b4a3d21`, anunciado como `DW-USBC`.
- `a1d50002`: read + notify, 1 vez por segundo, pacote binário v1 (58 bytes; 68 no ESP32 v7, 82 na v8, 84 na v8.1, 98 na v9).
- `a1d50003`: write, 1 byte (e alguns com parâmetros; o texto vai em pedaços `60`/`61`/`62`, ver FASE2.md).
  - `01` alterna a tela, `02` acende, `03` apaga;
  - `04` zera a energia, `05` marca bateria cheia, `06` reinicia a telinha (U2);
  - `10` liga o modo SWD, `11` desliga;
  - `20` modo atualização: o ESP32 reinicia com Wi-Fi próprio por 5 min (o PC manda o firmware com o
    `7-atualizar-sem-fio.bat`).

A temperatura do pacote é ignorada: o "NTC" desta placa é um resistor fixo de 10 kΩ (leitura constante a 85 W).

## Se der erro no build

O passo **Resumo dos erros** do Actions lista as linhas `error:` do Xcode e, no envio, as `ITMS-`. Me mande esse
trecho. Não há compilador Swift no meu ambiente: o Actions é o primeiro a compilar.
