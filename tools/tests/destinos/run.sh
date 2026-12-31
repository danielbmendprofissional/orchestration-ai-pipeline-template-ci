#!/bin/sh
# Testa o gerador de deploy por Destino embutido em deploy/destinos.yml.
# O código testado é o MESMO que roda no job: extraído entre os marcadores
# "# >>> gerador" e "# <<< gerador" (consumidores só enxergam o YAML, não tools/).
#
# Precisa de jq e yq (mikefarah) no PATH. Sem eles, roda dentro de alpine:3.22 via docker.
# Uso (raiz do repositório): sh tools/tests/destinos/run.sh
set -eu
RAIZ=$(cd "$(dirname "$0")/../../.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

sed -n '/# >>> gerador/,/# <<< gerador/p' "$RAIZ/deploy/destinos.yml" | sed '1d;$d' | sed 's/^      //' > "$TMP/gerador.sh"
[ -s "$TMP/gerador.sh" ] || { echo "[ERRO] gerador não encontrado em deploy/destinos.yml (marcadores)"; exit 1; }
# e o trecho do controlar-pipeline que decide o ZAP_MODE
tr -d '\r' < "$RAIZ/common/controlar-pipeline.yml" | sed -n '/^      ZAP_MODE=none$/,/^      esac$/p' > "$TMP/modo.sh"
[ -s "$TMP/modo.sh" ] || { echo "[ERRO] decisão do ZAP_MODE não encontrada em common/controlar-pipeline.yml"; exit 1; }

if command -v jq >/dev/null 2>&1 && command -v yq >/dev/null 2>&1; then
  sh "$RAIZ/tools/tests/destinos/casos.sh" "$TMP/gerador.sh" "$TMP/modo.sh"
else
  # Git Bash no Windows: o docker precisa de caminho do Windows e sem conversão automática
  if command -v cygpath >/dev/null 2>&1; then
    G=$(cygpath -w "$TMP"); T=$(cygpath -w "$RAIZ/tools/tests/destinos")
  else
    G="$TMP"; T="$RAIZ/tools/tests/destinos"
  fi
  MSYS_NO_PATHCONV=1 docker run --rm -v "$G:/g:ro" -v "$T:/t:ro" alpine:3.22 \
    sh -c 'apk add --no-cache jq yq >/dev/null && sh /t/casos.sh /g/gerador.sh /g/modo.sh'
fi
