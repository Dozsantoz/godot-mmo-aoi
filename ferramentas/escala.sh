#!/usr/bin/env bash
# Escala: mesma praça de 150 x 150 m, aumentando o número de jogadores.
# Compara o estado completo para todos (binário, em lote, sem AOI) com o canal por célula.
# Uso: GODOT=/caminho/do/godot ferramentas/escala.sh "100 200 300 500"
set -euo pipefail
cd "$(dirname "$0")/.."
GODOT="${GODOT:-godot}"
LISTA="${1:-100 200 300 500}"
DURACAO=40
AQUECIMENTO=10
NUCLEOS_SERVIDOR="${NUCLEOS_SERVIDOR:-0,1}"
NUCLEOS_BOTS="${NUCLEOS_BOTS:-2,3,6,7}"
SAIDA=resultados/brutos/escala
mkdir -p "$SAIDA"
declare -a MODOS=(
  "sem-aoi     --formato=bin --lote=1 --aoi=0 --freq=0 --delta=0"
  "canal       --formato=bin --lote=1 --aoi=1 --freq=1 --delta=1 --canal=1 --celula=25"
)
porta=9300
for n in $LISTA; do
  for modo in "${MODOS[@]}"; do
    rotulo="$(awk '{print $1}' <<<"$modo")-$n"
    flags=$(cut -d' ' -f2- <<<"$modo")
    porta=$((porta + 1))
    csv="$SAIDA/$rotulo.csv"
    echo ">> $rotulo"
    taskset -c "$NUCLEOS_SERVIDOR" "$GODOT" --headless --path . -s res://servidor/servidor.gd -- \
      $flags --porta=$porta --duracao=$DURACAO --aquecimento=$AQUECIMENTO --rotulo="$rotulo" --csv="$csv" \
      > "$csv.log" 2>&1 &
    pid=$!
    sleep 1
    taskset -c "$NUCLEOS_BOTS" "$GODOT" --headless --path . -s res://bots/bots.gd -- \
      --n="$n" --rampa=$((n / 100 + 2)) --porta=$porta --duracao=$((DURACAO + 3)) > "$csv.bots.log" 2>&1 || true
    wait "$pid" || true
    grep -h '^bots:' "$csv.bots.log" || true
    sleep 3
  done
done
echo "pronto: $SAIDA"
