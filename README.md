# godot-mmo-aoi

**300 jogadores na mesma praça, servidor autoritativo em Godot 4 a 20 ticks/s: o que pesa, como medir e o que resolve.**

Servidor headless em Godot 4 (GDScript) que recebe jogadores por WebSocket, simula o movimento e
manda para cada cliente o estado do mundo. Cada otimização clássica de rede de MMO é uma **flag
independente**, e uma bateria de teste de carga liga **uma de cada vez, na mesma cena**, com 300
clientes simulados. Assim cada ganho (e cada custo) aparece separado, com número medido.

![300 jogadores: uma otimização por vez](resultados/grafico.png)

## O problema

Um mundo com 300 jogadores na mesma área começa a atrasar. Os suspeitos de sempre:

- **Banda O(n²):** cada movimento vai para todos. Com 300 jogadores são 90 mil atualizações por tick.
- **Mensagens demais:** uma mensagem por evento multiplica o custo fixo de cada envio (cabeçalho, chamada, syscall).
- **Formato gordo:** JSON de posição custa ~6x mais bytes que o binário quantizado (medido abaixo).
- **CPU do tick:** o que se ganha em banda pode custar CPU. Se o tick passa de 50 ms, o servidor não segura 20 Hz.

O método aqui é o mesmo de produção: **medir antes de mexer, mudar uma coisa por vez, provar com antes
e depois na mesma cena.**

## Resultados medidos

Cena: **300 jogadores numa praça de 150 x 150 m**, 30% parados e o resto andando a 5 m/s, servidor a
20 ticks/s, raio de interesse de 50 m. Mediana de 2 rodadas de 45 s por etapa (10 s de aquecimento).
Máquina: notebook Intel Core i7-8565U (4 núcleos / 8 threads), 16 GB de RAM, Linux, Godot 4.8 estável;
servidor preso em 2 núcleos e bots em outros 4. Tabela gerada por `ferramentas/relatorio.py` a partir dos
CSV em `resultados/brutos/` (detalhes em [resultados/RESULTADOS.md](resultados/RESULTADOS.md)).

| Etapa | O que liga | Tick p50 / p99 (ms) | Ticks/s reais (meta 20) | Bytes por cliente por tick | Banda por cliente (kbit/s) | Mensagens/s (servidor) | Entidades visíveis por cliente | CPU do servidor (% de 1 núcleo) |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| 1-ingenuo | JSON, 1 mensagem por entidade, todos para todos | 420,0 / 676,9 | 2,2 | 18.819 | 327,1 | 195.429 | 300 | 91% |
| 2-lote | + 1 mensagem por cliente por tick | 15,5 / 40,4 | 19,8 | 11.752 | 1.865,6 | 5.953 | 300 | 45% |
| 3-binario | + binário quantizado (6 B/entidade) | 12,3 / 28,9 | 20,0 | 1.813 | 289,7 | 5.991 | 300 | 42% |
| 4-aoi | + área de interesse (grade, raio 50 m) | 101,6 / 203,9 | 6,7 | 497 | 26,8 | 2.010 | 81 | 74% |
| 5-freq-distancia | + frequência por distância | 86,2 / 183,7 | 8,9 | 227 | 16,0 | 2.674 | 80 | 73% |
| 6-delta | + só o que mudou (delta) | 104,3 / 215,3 | 6,3 | 156 | 7,9 | 1.903 | 79 | 71% |
| 7-canal-celula | + AOI por canal de célula (1 consulta e 1 serialização por célula) | 16,5 / 53,2 | 19,4 | 160 | 25,0 | 5.833 | 80 | 50% |

Do ingênuo à última etapa: bytes por cliente por tick **117x menos**, banda por cliente **13x menor** (mesmo rodando 19 ticks/s contra 2), mensagens por segundo **34x menos**, tick p99 de **676,9 ms** para **53,2 ms**.

### Escala: a mesma praça com mais gente

Estado completo em binário para todos (etapa 3) contra o canal por célula (etapa 7), de 100 a 500 jogadores:

![Escala de 100 a 500 jogadores](resultados/escala.png)

| Modo | Jogadores | Ticks/s reais (meta 20) | Tick p99 (ms) | Banda por cliente (kbit/s) | Entidades visíveis por cliente |
|---|---:|---:|---:|---:|---:|
| canal | 100 | 20,0 | 23,6 | 9,6 | 26 |
| canal | 200 | 19,8 | 41,6 | 18,0 | 54 |
| canal | 300 | 19,7 | 50,3 | 25,2 | 80 |
| canal | 500 | 19,8 | 40,0 | 43,2 | 137 |
| sem-aoi | 100 | 20,0 | 15,9 | 98,1 | 100 |
| sem-aoi | 200 | 19,7 | 41,9 | 191,2 | 200 |
| sem-aoi | 300 | 19,7 | 50,1 | 285,7 | 300 |
| sem-aoi | 500 | 18,9 | 74,2 | 455,6 | 500 |

Com 300 jogadores o estado completo já custa ~286 kbit/s por cliente, **~86 Mbit/s de saída** do
servidor; com 500, ~456 kbit/s por cliente (~228 Mbit/s) e o tick p99 passa do orçamento de 50 ms. O canal
por célula fica em ~25 kbit/s por cliente com 300 (~7,5 Mbit/s no total) e mantém ~20 ticks/s com 500.
(Uma rodada por ponto: o p99 de um ponto isolado varia alguns ms com a carga de fundo da máquina.)

### O que os números contam

1. **Ingênuo (JSON, uma mensagem por entidade, todos para todos):** ~195 mil mensagens por segundo e
   tick de ~420 ms. O servidor só consegue ~2 ticks/s em vez de 20: o jogo "trava" para todo mundo.
2. **Agrupar por tick** (uma mensagem por cliente por tick) é a correção mais barata e a de maior
   impacto em CPU: o tick cai para ~15 ms e volta aos 20 Hz. A banda continua O(n²).
3. **Binário quantizado** (6 bytes por entidade, posição em decímetros) corta os bytes por tick em ~6,5x
   sem custo de CPU.
4. **Área de interesse** corta mais ~3,6x de bytes (cada cliente vê ~80 dos 300). Mas feita **por
   cliente** em GDScript, ela **estourou o tick** (~100 ms, ~7 ticks/s): o gargalo saiu da rede e foi
   para a CPU. É o caso clássico de otimização que só aparece medindo o tick, não a banda.
5. e 6. **Frequência por distância** e **delta** (só o que mudou desde o último envio) cortam mais
   bytes, mas não resolvem o tick, porque o custo dominante é a consulta e a serialização por cliente.
7. **Canal por célula:** a consulta, o delta e a serialização são feitos **uma vez por célula ocupada**
   (36 células em vez de 300 clientes) e o mesmo pacote vai para todos os clientes da célula; quem troca
   de célula recebe um *Retrato* completo. O tick volta para ~16 ms (p50) e ~20 ticks/s, com a banda da
   etapa 6.

Resumo da etapa 1 para a 7: **~117x menos bytes por cliente por tick** e o tick de volta ao orçamento,
na mesma máquina e na mesma cena.

## Arquitetura

```
 bots/bots.gd (N clientes WebSocket, 1 processo)            servidor/servidor.gd (headless, 20 Hz)
 ┌───────────────────────────────┐   entrada 3 B, 10 Hz   ┌──────────────────────────────────────────┐
 │ conecta em rampa              │ ─────────────────────▶ │ TCPServer + WebSocketPeer por cliente    │
 │ 30% parados, 70% andando      │                        │ simulação autoritativa (5 m/s)           │
 │ troca de rumo a cada 1-3 s    │ ◀───────────────────── │ grade espacial (servidor/grade.gd)       │
 │ conta bytes/msgs recebidos    │   estado por tick      │ AOI / frequência / delta / canal / lote  │
 │ bot 0 confere o protocolo     │                        │ métricas por tick → CSV + resumo JSON    │
 └───────────────────────────────┘                        └──────────────────────────────────────────┘
        núcleos 2,3,6,7 (taskset)                                    núcleos 0,1 (taskset)
```

- **Servidor autoritativo:** o cliente só manda a direção (3 bytes); posição é do servidor.
- **Grade espacial uniforme** reconstruída a cada tick (O(n)); a consulta só varre as células que o raio toca.
- **Frequência por distância:** perto (< 15 m) todo tick; médio (< 35 m) a cada 2; longe a cada 4,
  escalonado pelo id para não concentrar envios no mesmo tick.
- **Delta por cliente (ou por canal):** guarda a última posição quantizada enviada; só manda o que mudou
  e a lista de quem saiu da área. Funciona sem ack porque o WebSocket roda sobre TCP (entrega ordenada).
- **Canal por célula:** o disco de células dentro do raio define o que a célula enxerga; a frequência usa
  a distância ao centro da célula. Troca precisão fina por um custo que cresce com as células ocupadas,
  não com os jogadores.

## Protocolo (binário, little-endian)

| Pacote | Direção | Layout |
|---|---|---|
| Boas-vindas | S → C | `u8 0` · `u16 id` |
| Estado | S → C | `u8 1` · `u32 tick` · `u16 n` · n × (`u16 id`, `s16 x`, `s16 y`) · `u16 m` · m × `u16 id_removido` |
| Entrada | C → S | `u8 2` · `s8 dir_x` · `s8 dir_y` (direção × 127) |
| Retrato | S → C | `u8 3` · mesmo layout do Estado; substitui tudo o que o cliente conhece |

Posições em decímetros (`s16` cobre ±3.276,7 m). O modo de comparação em JSON manda
`{"t": tick, "e": [[id, x, y], ...], "r": [...]}`.

## Como rodar

Requisitos: Godot 4 (testado na 4.8 estável), Linux com `taskset`, Python 3 com matplotlib (só para o gráfico).

```bash
# servidor (flags: --formato=json|bin --lote --aoi --freq --delta --canal --celula --raio --tick_hz)
godot --headless --path . -s res://servidor/servidor.gd -- --canal=1 --celula=25

# 300 bots em outro terminal
godot --headless --path . -s res://bots/bots.gd -- --n=300

# bateria completa (7 etapas x 2 rodadas, ~15 min) e relatório
GODOT=$(which godot) ferramentas/bateria.sh 2 300
GODOT=$(which godot) ferramentas/escala.sh "100 200 300 500"
python3 ferramentas/relatorio.py
```

Cada execução grava `resultados/brutos/.../<etapa>.csv` (uma linha por segundo: jogadores, ticks,
tick p50/p95/p99/máx, bytes/s, mensagens/s, carga do servidor, falhas de envio) e `<etapa>.csv.json`
com o resumo da janela medida (depois de 10 s de aquecimento).

## Como medir sem enganar a si mesmo

- **Servidor e bots em núcleos separados** (`taskset`), para o gerador de carga não roubar CPU do servidor.
- **Aquecimento** de 10 s antes de medir (todos conectados, caches quentes).
- **Mesma cena** em todas as etapas: mesma semente dos bots, mesma praça, mesmos 30% parados.
- **Duas rodadas** por etapa, relatório com a mediana.
- **Bytes por cliente por tick** além de kbit/s: quando o servidor não aguenta 20 Hz ele manda menos
  ticks, e a banda por segundo cai "de graça". Por tick a comparação é justa.
- **Tick p99**, não só a média: é o pior tick que o jogador sente como engasgo.
- Bytes contados com o cabeçalho do quadro WebSocket (TCP/IP fora da conta).

## Limitações e próximos passos

- Os bots rodam na mesma máquina que o servidor (loopback): mede CPU e bytes do servidor, não latência de
  rede real. O próximo passo é rodar os bots em outra máquina e medir RTT p95 no cliente.
- A máquina de teste não é dedicada: tem outros serviços rodando, o que explica parte da variação do p99.
- GDScript é o gargalo da etapa 4 à 6. Os caminhos seguintes, em ordem de custo/benefício: AOI incremental
  (só reconsulta quem trocou de célula), serialização em C++ via GDExtension, e dividir o mundo em
  threads ou processos por região.
- O canal por célula aproxima a AOI pelo disco de células e a frequência pelo centro da célula; para
  combate de precisão o servidor ainda faria a checagem fina por cliente só nos vizinhos próximos.
- Sem interpolação, compressão ou criptografia (TLS) no cliente: o foco aqui é o custo do servidor.

## Licença

MIT.
