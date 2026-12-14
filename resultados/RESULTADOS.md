# Resultados medidos

Mediana de 2 rodada(s) por etapa, janela de medição depois do aquecimento.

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

```
cpu: Intel(R) Core(TM) i7-8565U CPU @ 1.80GHz
threads: 8
ram_gb: 15
godot: 4.8.stable.official.6b1d9928d
jogadores: 300
nucleos_servidor: 0,1  nucleos_bots: 2,3,6,7
```

## Escala (mesma praça, mais jogadores)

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
