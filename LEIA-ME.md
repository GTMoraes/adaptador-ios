# App "Adaptador" (iPhone e Apple Watch)

Mostra a bateria DeWalt e o conversor USB-C em tempo real, pelo Bluetooth do ESP32 (Fase 2).
SwiftUI + CoreBluetooth + Swift Charts, sem dependências. iOS 26 e watchOS 11 ou mais novos.

**Instala e atualiza pelo link assinado** (Safari, sem TestFlight e sem AltStore), desde a 1.1. O passo do TestFlight saiu
do workflow. Como funciona: `Cowork-Config\Manuais\MANUAL-APP-IPHONE-LINK-ASSINADO-E-RELOGIO.md`.

## Apple Watch (1.1)

Uma tela só: a % num anel com os Wh que restam, W, V e A do que está passando, quanto tempo dura (ou para encher) e os Wh
que já saíram e entraram. Embaixo, o botão que liga e desliga a USB-C e o ↻ (desligar e ligar de novo, com a mesma pausa
do iPhone). Rolando: V, A e W da bateria e de cada porta, o gráfico dos últimos 10 min, a energia desde que a bateria
encaixou, a tela do conversor e a ventoinha.

**Por onde ele fala com o adaptador.** O ESP32 aceita uma conexão Bluetooth por vez e some da busca enquanto ela dura. A
preferência é do iPhone, que cuida dos avisos, do histórico e da Atividade ao Vivo:

1. Ao abrir, o relógio procura por Bluetooth e pergunta ao iPhone ao mesmo tempo. A pergunta acorda o app do iPhone, mesmo
   fechado.
2. Se o iPhone está ligado no adaptador, o relógio para de procurar e pega os dados por ele, a cada 1,5 s.
3. Se não está (ficou longe), o relógio conecta direto, só enquanto o app está na tela, e avisa o iPhone, que não manda o
   aviso de "sem sinal". Se o app do iPhone abrir nesse meio tempo, ele pede a vez: o relógio solta por 8 s e, se o iPhone
   não conseguir conectar, volta e fica (não solta de novo por 2 min).
4. Sem Bluetooth em nenhum dos dois, o iPhone lê o `batt.frx9.com`. Se o iPhone não atender em 7 s, o relógio lê sozinho,
   com o endereço e a chave que o iPhone mandou a ele.

Uma ação vai por um caminho de cada vez, e só aparece como feita quando um pacote de depois dela mostra o efeito. Pelo
iPhone passam só as ações da lista (`Acao`, em `Comum/Relogio.swift`). O rodapé diz o caminho, a idade dos dados e a build.

A **Atividade ao Vivo** no Smart Stack ganhou um layout próprio (%, W, V, A, Wh da sessão e a hora em que acaba), e o toque
nela abre o app do relógio.

## Versão 1.3: a Live Activity aparece com o app fechado

Até a 1.2 só o app aberto podia criá-la, e o iOS não acordava o app depois de tirá-lo da memória. Agora, ao conectar um
aparelho ou o carregador, ela aparece sozinha no iPhone e no relógio (Conjunto Inteligente), por dois caminhos:

1. **Pelo Bluetooth.** O iPhone fica com um pedido de conexão pendente, que é do iOS, não do app. O adaptador acorda e
   anuncia; o iOS conecta e abre o app em segundo plano (`CBCentralManagerOptionRestoreIdentifierKey`). O app espera 6 s (a
   negociação do USB-C) e pede ao Worker (`POST /la`, `comeca`), que pede à Apple que comece a atividade (push-to-start).
2. **Pelo Wi-Fi do adaptador.** O Worker vê a carga ou a descarga começar nos envios do ESP32 e pede sozinho. Serve com o
   iPhone longe.

Os dois podem pedir ao mesmo tempo: o Worker só manda uma vez. Se não der (iPhone sem internet, a Apple recusou, ou aceitou
e nada apareceu em 25 s), chega o convite de antes: uma notificação, um toque, e ela começa.

**Quando começa:** na hora para o carregador e para um aparelho depois de 15 min sem nada saindo. Com menos que isso, só
depois de 0,3 Wh: um aparelho já cheio puxa um pouquinho de tempos em tempos. Dispensou? Não volta até a próxima sessão.

**Precisa de:**
- **abrir o app uma vez depois de instalar ou atualizar.** O iOS não acorda um app atualizado que ainda não foi aberto, e o
  código de início da Apple vem nessa hora;
- **não fechar o app deslizando para cima.** O iOS entende como "não me acorde mais". O Worker ainda começa a atividade
  quando o adaptador está no Wi-Fi, mas sem o app ela não recebe os números seguintes;
- **abrir o app de novo depois de desligar o Bluetooth** (Ajustes, Central de Controle ou modo avião). Com o app fora da
  memória, o iOS 26 só volta a acordar quem foi pareado pelo AccessorySetupKit (TN3115 da Apple), que este app não usa;
- o `worker.js` novo publicado. Ajustes › Live Activity diz "Pronta para começar com o app fechado", ou o que falta.

**No relógio** ela vem do iPhone, sem Bluetooth próprio. Para saltar à frente do mostrador: relógio › Ajustes › Conjunto
Inteligente › Atividades ao Vivo › "Inicie as Atividades ao Vivo Automaticamente". O iOS não deixa um app se abrir sozinho
na tela, nem no iPhone nem no relógio; um toque na atividade abre.

O app também pode ser encerrado e acordado no meio de uma carga: a sessão (início, energia de partida, se foi dispensada) e
os avisos ficam guardados, e a conta continua de onde estava. Com o adaptador fora do alcance, continua do que o Worker viu.

## Versão 1.2 (com o ESP32 v10.5)

- **A USB-C desliga sozinha quando o aparelho termina** (Ajustes › Saída USB-C; já vem ligada). Menos de 0,4 W em média por
  15 min e o ESP32 dá os dois toques; 30 min depois ele dorme. O Painel avisa quanto falta e o que aconteceu, o aviso de fim
  vira "O aparelho terminou: desliguei a USB-C", e o relógio mostra "desligou sozinha". Um toque no botão do conversor liga
  de novo (pelo app, só com o ESP32 acordado).
- **O gasto do próprio adaptador** entra no tempo que falta (Painel, relógio, Atividade ao Vivo) e aparece em "Energia desde
  que a bateria foi encaixada". A % quem calcula é o ESP32. A capacidade aprendida das descargas completas também soma esse
  gasto.
- **Rede própria:** a tela do Wi-Fi mostra se ela está ligada no adaptador e lembra de "Salvar e mandar" quando a chave
  daqui é outra. Num app novo, vem desligada.
- Previsão de mais de 23 h não vai para a Atividade ao Vivo (lá ela aparece como hora do dia); de 2 dias em diante, o Painel
  e o relógio dizem em dias.

## App recém-instalado: trazer do app antigo

O app do TestFlight tem o mesmo identificador: o iPhone pede para apagá-lo antes, e os dados vão junto. O Painel mostra
"Traga os dados do app antigo" (também em Ajustes › Sobre):

- **Chave:** no antigo, Ajustes › Nome, Wi-Fi e internet › Copiar a chave; no novo, Colar a chave. "Conferir com o servidor"
  compara com a do Worker sem mudar nada. Perdeu? Gere outra no app, "Salvar e mandar ao adaptador" (perto, Bluetooth) e
  cole no Worker `batt` › Settings › Variables and Secrets › `CHAVE`.
- **Histórico:** o servidor guarda todos os registros desde a v9.2 e o app baixa sozinho, mas os períodos antigos vêm sem
  data. O CSV exportado pelo antigo traz as datas (e registros que o servidor não tenha). Pode ser importado de novo.
- **Baterias:** número e nome vêm do adaptador, sozinhos; os Ah saem do nome. A capacidade medida volta das descargas
  completas do histórico. Até a lista chegar, o app não manda a de fábrica ao ESP32 (apagaria a dele).
- **Wi-Fi:** as redes continuam no ESP32. Com a lista daqui vazia, salvar não mexe nelas; pondo uma rede, a lista daqui
  entra no lugar da dele. Sem a chave aqui, salvar não mexe na do adaptador.
- **Não vêm:** avisos, ajustes da Atividade ao Vivo e resultados de capacidade.

## O que o app do iPhone faz

- **Painel:**
  - porcentagem e estado (carregando, alimentando, parado, em repouso); com o ESP32 v8, a % é pela energia
    (referência na carga completa e no corte, contando o que entra e sai), e o texto embaixo diz de onde ela vem;
  - energia restante e tempo estimado (com o gasto do próprio adaptador, ESP32 v10.5);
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
  - começa sozinha ao conectar um aparelho ou o carregador, também com o app fechado (1.3), ou pelo botão no Painel e em
    Ajustes; sem internet no iPhone, chega um convite (notificação) e um toque a começa;
  - ao terminar, mostra o resumo ("Entregou 12 Wh em 40 min") e some 5 min depois (ajustável), mesmo com o ESP32
    já dormindo; 10 min sem conexão também encerra; renovada ao abrir o app depois de 7 h.
  - no relógio, layout próprio (1.1);
- **Histórico** (ESP32 v6):
  - cada minuto de carga ou descarga, baixado do ESP32 e guardado no iPhone;
  - gráfico dos últimos 14 dias e totais de hoje, 7 dias, 30 dias e tudo;
  - cada dia com o gráfico por hora e as sessões, e cada sessão com a curva minuto a minuto;
  - cargas sem data ficam na ordem certa, e você define a data no app;
  - exporta e importa CSV.
- **Ajustes:**
  - baterias (Ajustes › Baterias): até 8, com nome, Ah nominais, capacidade medida e a resistência aprendida;
  - a USB-C desligar sozinha quando o aparelho terminar (ESP32 v10.5);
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
com o iPhone bloqueado. Se o iOS tirar o app da memória, ele o abre de novo quando o adaptador aparece ou manda um pacote
(1.3). Fechar o app à força (deslizar para cima no seletor) para tudo isso até abrir de novo.

## Estrutura

```
app-ios/                          ← esta pasta é o repositório (GTMoraes/adaptador-ios, público)
├── project.yml                   XcodeGen: gera o .xcodeproj no GitHub Actions
├── Sources/                      o app do iPhone
│   ├── AdaptadorApp.swift        entrada (também em segundo plano, 1.3), abas, faixa de atualização e peças de tela
│   ├── Telemetria.swift          pacote BLE, estados, formatação (também entra no relógio)
│   ├── Conversor.swift           Bluetooth, estimativas, teste de capacidade, envio dos avisos
│   ├── AppNovo.swift             1.1: o que um app recém-instalado busca, e o que responde ao relógio
│   ├── AppNovoView.swift         1.1: "Trazer do app antigo"
│   ├── PonteRelogio.swift        1.1: a conversa com o relógio
│   ├── Atualizacao.swift         1.1: atualização pelo próprio app (o mesmo arquivo do Ventilador, sem mudar)
│   ├── Tema.swift                as duas cores que o Atualizacao.swift usa
│   ├── Remoto.swift              o app aberto pela internet (batt.frx9.com) e as senhas no Keychain
│   ├── WifiAdaptador.swift       redes, rede própria e acesso pela internet
│   ├── Historico.swift           registros do ESP32, datas, exportar e importar
│   ├── Alertas.swift             regras dos avisos (o que vira notificação e quando)
│   ├── AtividadeAoVivo.swift     cria, recebe da Apple, atualiza e encerra a Live Activity
│   ├── *View.swift               as telas
│   ├── BuildInfo.swift           reescrito pelo workflow (também entra no relógio)
│   └── Assets.xcassets           ícone (desenho original, gerado por ferramentas/icone.py)
├── Relogio/                      1.1: o app do relógio
│   ├── RelogioApp.swift          a tela
│   ├── Controle.swift            escolha do caminho, ações e confirmação
│   ├── Radio.swift               Bluetooth direto
│   └── Assets.xcassets           o mesmo ícone, para watchOS
├── Comum/                        1.1: iPhone e relógio
│   ├── Relogio.swift             ações, mensagens e a conta do tempo restante
│   └── Nuvem.swift               o Worker, uma pergunta por vez
├── Atividade/                    extensão da Live Activity (tela de bloqueio, Dynamic Island e Smart Stack)
├── Compartilhado/                iPhone e Live Activity: AtividadeAtributos.swift
├── .github/workflows/            build-ipa.yml e reexecutar.yml
└── ferramentas/                  atualizacao.py (manda ao servidor e avisa) e icone.py
```

## Uma vez só

1. **GitHub › adaptador-ios › Settings › Secrets and variables › Actions**: `APPS_ENVIO`, o mesmo dos outros apps (WSL do
   GT-SRV: `python3 ~/apps-iphone/preparar-apps.py --ver`, já copia). Os outros quatro já estão lá: `ASC_KEY_ID`,
   `ASC_ISSUER_ID`, `ASC_KEY_P8` e `APPLE_TEAM_ID`.
2. **Primeira instalação:** o Bark manda "Adaptador: instale por aqui". Abra no Safari › Instalar. O app do TestFlight tem
   de sair antes (veja "App recém-instalado").
3. **Relógio:** se o app não aparecer sozinho, iPhone › app Watch › Apps Disponíveis › Instalar. Na primeira vez que abrir,
   permita o Bluetooth.

O App ID do relógio (`com.gtm.adaptador.watchkitapp`) não precisa ser criado à mão: o build cria. Os outros dois já existem:
`com.gtm.adaptador`, com Push Notifications, e `com.gtm.adaptador.atividade`.

## Dia a dia

O Claude grava os arquivos nesta pasta (conferidos por hash) e você roda:

```powershell
git add -A
git commit -m "<o que mudou>"
git push
```

O push gera dois IPAs: o assinado vai para o GT-SRV, num endereço secreto (leva dentro os UDIDs, então nunca vai para o
Release), e o Bark avisa; o da AltStore, sem assinatura e sem o relógio, vai para um Release e é o plano B. Mudança só em
`.md` ou em `ferramentas/` não gera build. A assinatura vale 1 ano; cada build renova.

- O número da build é o da execução do Actions. Não renomeie o `build-ipa.yml`: a contagem voltaria para 1 e o servidor
  recusaria a build por ser "mais velha".
- "Re-run" numa execução que já terminou falha no fim, no Release (ele já existe). Para tentar de novo, faça outro push ou
  Actions › Gerar o IPA (AltStore e link assinado) › Run workflow.
- O Claude não grava dentro de `.github`: um workflow novo chega em `..\PARA-A-PASTA-.github-workflows\` e você move com
  `Move-Item`.

## Protocolo (resumo; detalhes em ../esp32/FASE2.md)

- Serviço `a1d50001-7c3e-4b8a-9d2f-5e6c0b4a3d21`, anunciado como `DW-USBC`.
- `a1d50002`: read + notify, 1 vez por segundo, pacote binário v1 (58 bytes; 68 no ESP32 v7, 82 na v8, 84 na v8.1, 99 na v9,
  146 na v9.9, 150 na v10.5).
- `a1d50003`: write, 1 byte (e alguns com parâmetros; o texto vai em pedaços `60`/`61`/`62`, ver FASE2.md).
  - `01` alterna a tela, `02` acende, `03` apaga;
  - `04` zera a energia, `05` marca bateria cheia, `06` reinicia a telinha (U2);
  - `10` liga o modo SWD, `11` desliga;
  - `20` modo atualização: o ESP32 reinicia com Wi-Fi próprio por 5 min (o PC manda o firmware com o
    `7-atualizar-sem-fio.bat`).

A temperatura do pacote é ignorada: o "NTC" desta placa é um resistor fixo de 10 kΩ (leitura constante a 85 W).

## Se der erro no build

O erro aparece escrito na execução "Reexecutar quando falta Mac" do Actions, que o Claude lê sem login.

**Checar sem Mac:** o pacote `@swiftbrowser/cli` do npm traz o compilador Swift 6.4 em WebAssembly e roda no ambiente do
Claude (`swiftbrowser check|build|test . --compiler wasm`). As bibliotecas da Apple que ele não tem (CoreBluetooth,
ActivityKit, WidgetKit, WatchConnectivity e WatchKit) entram como moldes só com as declarações. A 1.1 foi compilada e
testada assim antes do primeiro push; o que ele não pega é diferença entre o molde e o SDK de verdade.
