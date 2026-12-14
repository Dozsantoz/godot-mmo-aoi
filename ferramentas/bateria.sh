#!/usr/bin/env bash
# Roda a bateria antes/depois na MESMA cena: 300 jogadores numa praça de 150 x 150 m,
# 30% parados, o resto andando a 5 m/s, servidor a 20 ticks/s.
# Cada linha liga UMA otimização a mais que a anterior, para medir o ganho de cada uma.
#
# Uso: GODOT=/caminho/do/godot ferramentas/bateria.sh [rodadas] [jogadores]
# Servidor e bots ficam em núcleos separados (taskset) para um não roubar CPU do outro.
set -euo pipefail
cd "$(dirname "$0")/.."
GODOT="${GODOT:-godot}"
RODADAS="${1:-2}"
N="${2:-300}"
DURACAO=45
AQUECIMENTO=10
NUCLEOS_SERVIDOR="${NUCLEOS_SERVIDOR:-0,1}"
NUCLEOS_BOTS="${NUCLEOS_BOTS:-2,3,6,7}"
SAIDA=resultados/brutos

declare -a ETAPAS=(
  "1-ingenuo        --formato=json --lote=0 --aoi=0 --freq=0 --delta=0"
  "2-lote           --formato=json --lote=1 --aoi=0 --freq=0 --delta=0"
  "3-binario        --formato=bin  --lote=1 --aoi=0 --freq=0 --delta=0"
  "4-aoi            --formato=bin  --lote=1 --aoi=1 --freq=0 --delta=0"
  "5-freq-distancia --formato=bin  --lote=1 --aoi=1 --freq=1 --delta=0"
  "6-delta          --formato=bin  --lote=1 --aoi=1 --freq=1 --delta=1"
  "7-canal-celula   --formato=bin  --lote=1 --aoi=1 --freq=1 --delta=1 --canal=1 --celula=25"
)

mkdir -p "$SAIDA"
{
  echo "cpu: $(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2- | sed 's/^ *//')"
  echo "threads: $(nproc)"
  echo "ram_gb: $(awk '/MemTotal/{printf "%.0f", $2/1048576}' /proc/meminfo)"
  echo "godot: $("$GODOT" --headless --version 2>/dev/null | tail -1)"
  echo "jogadores: $N"
  echo "nucleos_servidor: $NUCLEOS_SERVIDOR  nucleos_bots: $NUCLEOS_BOTS"
} > "$SAIDA/maquina.txt"

"$GODOT" --headless --path . --import >/dev/null 2>&1 || true

porta=9100
for r in $(seq 1 "$RODADAS"); do
  for etapa in "${ETAPAS[@]}"; do
    rotulo=$(awk '{print $1}' <<<"$etapa")
    flags=$(cut -d' ' -f2- <<<"$etapa")
    porta=$((porta + 1))
    csv="$SAIDA/r$r/$rotulo.csv"
    mkdir -p "$SAIDA/r$r"
    echo ">> rodada $r  $rotulo  ($N jogadores, porta $porta)"
    taskset -c "$NUCLEOS_SERVIDOR" "$GODOT" --headless --path . -s res://servidor/servidor.gd -- \
      $flags --porta=$porta --duracao=$DURACAO --aquecimento=$AQUECIMENTO --rotulo="$rotulo" --csv="$csv" \
      > "$csv.log" 2>&1 &
    pid=$!
    sleep 1
    taskset -c "$NUCLEOS_BOTS" "$GODOT" --headless --path . -s res://bots/bots.gd -- \
      --n="$N" --porta=$porta --duracao=$((DURACAO + 3)) > "$csv.bots.log" 2>&1 || true
    wait "$pid" || true
    grep -h '^bots:' "$csv.bots.log" || true
    sleep 3
  done
done
echo "pronto: $SAIDA"
