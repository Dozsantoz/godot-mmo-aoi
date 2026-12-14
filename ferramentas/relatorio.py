#!/usr/bin/env python3
"""Lê resultados/brutos/r*/<etapa>.csv.json e gera a tabela antes/depois e o gráfico.

Para cada etapa usa a MEDIANA entre as rodadas. Saídas:
  resultados/RESULTADOS.md   tabela em markdown
  resultados/resumo.csv      mesma tabela em CSV
  resultados/grafico.png     banda por cliente e tick p99 por etapa (precisa de matplotlib)
"""
import csv
import glob
import json
import os
import statistics
import sys

RAIZ = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "resultados")
BRUTOS = os.path.join(RAIZ, "brutos")

DESCRICAO = {
    "1-ingenuo": "JSON, 1 mensagem por entidade, todos para todos",
    "2-lote": "+ 1 mensagem por cliente por tick",
    "3-binario": "+ binário quantizado (6 B/entidade)",
    "4-aoi": "+ área de interesse (grade, raio 50 m)",
    "5-freq-distancia": "+ frequência por distância",
    "6-delta": "+ só o que mudou (delta)",
    "7-canal-celula": "+ AOI por canal de célula (1 consulta e 1 serialização por célula)",
}
CAMPOS = ["tick_p50_ms", "tick_p99_ms", "ticks_por_s", "kbit_s_por_cliente", "msgs_s",
          "visiveis_por_cliente", "carga_pct", "jogadores", "falhas_envio"]


def carregar():
    etapas = {}
    for arq in sorted(glob.glob(os.path.join(BRUTOS, "r*", "*.csv.json"))):
        with open(arq) as f:
            d = json.load(f)
        etapas.setdefault(d["rotulo"], []).append(d)
    if not etapas:
        sys.exit("nenhum resumo em " + BRUTOS)
    tabela = []
    for rotulo in sorted(etapas):
        runs = etapas[rotulo]
        linha = {"etapa": rotulo, "rodadas": len(runs)}
        for c in CAMPOS:
            linha[c] = statistics.median(r[c] for r in runs)
        linha["bytes_por_tick_cliente"] = statistics.median(
            r["bytes_s"] / max(r["ticks_por_s"], 1e-9) / max(r["jogadores"], 1) for r in runs)
        tabela.append(linha)
    return tabela


def br(v, casas=1):
    """Número no formato brasileiro: 12.345,6"""
    t = f"{v:,.{casas}f}"
    return t.replace(",", "X").replace(".", ",").replace("X", ".")


def markdown(tabela):
    base = tabela[0]
    linhas = [
        "| Etapa | O que liga | Tick p50 / p99 (ms) | Ticks/s reais (meta 20) | Bytes por cliente por tick | Banda por cliente (kbit/s) | Mensagens/s (servidor) | Entidades visíveis por cliente | CPU do servidor (% de 1 núcleo) |",
        "|---|---|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for t in tabela:
        linhas.append(
            f"| {t['etapa']} | {DESCRICAO.get(t['etapa'], '')} | {br(t['tick_p50_ms'])} / {br(t['tick_p99_ms'])} | "
            f"{br(t['ticks_por_s'])} | {br(t['bytes_por_tick_cliente'], 0)} | {br(t['kbit_s_por_cliente'])} | {br(t['msgs_s'], 0)} | "
            f"{br(t['visiveis_por_cliente'], 0)} | {br(t['carga_pct'], 0)}% |"
        )
    ult = tabela[-1]
    linhas.append("")
    linhas.append(
        f"Do ingênuo à última etapa: bytes por cliente por tick **{br(base['bytes_por_tick_cliente'] / max(ult['bytes_por_tick_cliente'], 1e-9), 0)}x menos**, "
        f"banda por cliente **{br(base['kbit_s_por_cliente'] / max(ult['kbit_s_por_cliente'], 1e-9), 0)}x menor** (mesmo rodando {br(ult['ticks_por_s'], 0)} ticks/s contra {br(base['ticks_por_s'], 0)}), "
        f"mensagens por segundo **{br(base['msgs_s'] / max(ult['msgs_s'], 1e-9), 0)}x menos**, "
        f"tick p99 de **{br(base['tick_p99_ms'])} ms** para **{br(ult['tick_p99_ms'])} ms**."
    )
    return "\n".join(linhas)


def grafico(tabela, destino):
    try:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
    except ImportError:
        print("matplotlib ausente: gráfico não gerado")
        return
    nomes = [t["etapa"] for t in tabela]
    fig, (a, b) = plt.subplots(1, 2, figsize=(12, 4.5))
    a.bar(nomes, [t["bytes_por_tick_cliente"] for t in tabela], color="#3b82f6")
    a.set_yscale("log")
    a.set_title("Bytes por cliente por tick (escala log)")
    b.bar(nomes, [t["tick_p99_ms"] for t in tabela], color="#f59e0b")
    b.axhline(50, color="#ef4444", linestyle="--", linewidth=1, label="orçamento do tick a 20 Hz (50 ms)")
    b.set_yscale("log")
    b.set_title("Duração do tick, p99 (ms, escala log)")
    b.legend(loc="upper right")
    for ax in (a, b):
        ax.tick_params(axis="x", rotation=30)
        ax.grid(axis="y", alpha=0.3)
    jogadores = int(round(tabela[0]["jogadores"]))
    fig.suptitle(f"{jogadores} jogadores na mesma praça de 150 x 150 m: uma otimização por vez")
    fig.tight_layout()
    fig.savefig(destino, dpi=120)
    print("gráfico:", destino)


def escala():
    """Tabela e gráfico do teste de escala (resultados/brutos/escala), se existir."""
    arqs = sorted(glob.glob(os.path.join(BRUTOS, "escala", "*.csv.json")))
    if not arqs:
        return ""
    runs = []
    for a in arqs:
        with open(a) as f:
            d = json.load(f)
        modo, n = d["rotulo"].rsplit("-", 1)
        d["modo"], d["n"] = modo, int(n)
        runs.append(d)
    runs.sort(key=lambda d: (d["modo"], d["n"]))
    linhas = ["| Modo | Jogadores | Ticks/s reais (meta 20) | Tick p99 (ms) | Banda por cliente (kbit/s) | Entidades visíveis por cliente |",
              "|---|---:|---:|---:|---:|---:|"]
    for d in runs:
        linhas.append(f"| {d['modo']} | {d['n']} | {br(d['ticks_por_s'])} | {br(d['tick_p99_ms'])} | "
                      f"{br(d['kbit_s_por_cliente'])} | {br(d['visiveis_por_cliente'], 0)} |")
    try:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
        fig, (a, b) = plt.subplots(1, 2, figsize=(12, 4.5))
        for modo, cor in (("sem-aoi", "#ef4444"), ("canal", "#22c55e")):
            xs = [d["n"] for d in runs if d["modo"] == modo]
            a.plot(xs, [d["kbit_s_por_cliente"] for d in runs if d["modo"] == modo], "o-", color=cor, label=modo)
            b.plot(xs, [d["tick_p99_ms"] for d in runs if d["modo"] == modo], "o-", color=cor, label=modo)
        b.axhline(50, color="#6b7280", linestyle="--", linewidth=1, label="orçamento do tick (50 ms)")
        a.set_title("Banda por cliente (kbit/s)")
        b.set_title("Duração do tick, p99 (ms)")
        for ax in (a, b):
            ax.set_xlabel("jogadores na mesma praça")
            ax.grid(alpha=0.3)
            ax.legend()
        fig.tight_layout()
        fig.savefig(os.path.join(RAIZ, "escala.png"), dpi=120)
        print("gráfico:", os.path.join(RAIZ, "escala.png"))
    except ImportError:
        pass
    return "\n".join(linhas)


def main():
    tabela = carregar()
    with open(os.path.join(RAIZ, "resumo.csv"), "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=["etapa", "rodadas"] + CAMPOS + ["bytes_por_tick_cliente"])
        w.writeheader()
        w.writerows(tabela)
    maquina = ""
    arq_maquina = os.path.join(BRUTOS, "maquina.txt")
    if os.path.exists(arq_maquina):
        maquina = open(arq_maquina).read().strip()
    md = markdown(tabela)
    with open(os.path.join(RAIZ, "RESULTADOS.md"), "w") as f:
        f.write("# Resultados medidos\n\nMediana de %d rodada(s) por etapa, janela de medição depois do aquecimento.\n\n"
                % tabela[0]["rodadas"])
        f.write(md + "\n\n```\n" + maquina + "\n```\n")
        tab_escala = escala()
        if tab_escala:
            f.write("\n## Escala (mesma praça, mais jogadores)\n\n" + tab_escala + "\n")
            print(tab_escala)
    print(md)
    grafico(tabela, os.path.join(RAIZ, "grafico.png"))


if __name__ == "__main__":
    main()
