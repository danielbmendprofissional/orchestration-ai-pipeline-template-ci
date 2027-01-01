#!/bin/sh
# Testa a conversão do relatório do scanner para o contrato da Esteira (common/esteira.yml, entre os
# marcadores), o mesmo código que roda no job. Precisa de jq. Uso: sh tools/tests/esteira/run.sh
set -eu
if ! command -v jq >/dev/null 2>&1; then
  # sem jq na máquina: roda o próprio script dentro de alpine (Git Bash precisa do caminho do Windows)
  R=$(cd "$(dirname "$0")/../../.." && pwd)
  ! command -v cygpath >/dev/null 2>&1 || R=$(cygpath -w "$R")
  MSYS_NO_PATHCONV=1 exec docker run --rm -v "$R:/r:ro" alpine:3.22 \
    sh -c 'apk add --no-cache jq >/dev/null && tr -d "\r" < /r/tools/tests/esteira/run.sh > /tmp/run.sh && RAIZ=/r sh /tmp/run.sh'
fi
RAIZ=${RAIZ:-$(cd "$(dirname "$0")/../../.." && pwd)}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
sed -n '/# >>> conversao/,/# <<< conversao/p' "$RAIZ/common/esteira.yml" | tr -d '\r' | sed '1d;$d' | sed 's/^      //' > "$TMP/conversao.sh"
[ -s "$TMP/conversao.sh" ] || { echo "[ERRO] conversão não encontrada"; exit 1; }
. "$TMP/conversao.sh"
cat > "$TMP/r.json" <<'JSON'
{ "toolOutcomes": [ {"tool":"trivy-image-web","success":true}, {"tool":"checkov","success":true}, {"tool":"zap","success":false}, {"tool":"opengrep","success":true} ],
  "findings": [
    {"tool":"trivy-image-web","severity":"LOW","title":"b","ruleId":"CVE-2"},
    {"tool":"trivy-image-web","severity":"CRITICAL","title":"a","ruleId":"CVE-1","filePath":"x","line":0},
    {"tool":"checkov","severity":"UNKNOWN","title":"","ruleId":"CKV_1","line":3,"snippet":"RUN x"} ] }
JSON
AnalisesDoRelatorio "$TMP/r.json" > "$TMP/a.json"
OK=0; FALHAS=0
caso() { if jq -e "$2" "$TMP/a.json" >/dev/null; then OK=$((OK+1)); echo "  ok   $1"; else FALHAS=$((FALHAS+1)); echo "  FALHOU $1"; fi; }
caso "uma análise por ferramenta" 'length == 4'
caso "achado crítico vem primeiro e reprova" '.[0].veredito == "reprovado" and .[0].achados[0].severidade == "critical"'
caso "linha 0 é omitida" '.[0].achados[0] | has("linha") | not'
caso "severidade desconhecida vira info" '.[1].achados[0].severidade == "info"'
caso "só informativo não reprova" '.[1].veredito == "aprovado" and (.[1].achados | length) == 1'
caso "título vazio não vai vazio" '.[1].achados[0].titulo == "achado"'
caso "ferramenta sem relatório é erro" '.[2].veredito == "erro"'
caso "sem achado é aprovado" '.[3].veredito == "aprovado" and (.[3].achados | length) == 0'
caso "trecho segue para a Esteira" '.[1].achados[0].trecho == "RUN x"'
caso "sem trecho, sem campo" '.[0].achados[0] | has("trecho") | not'
caso "escopo e tipo do contrato" 'all(.[]; .escopo == "artefato" and .tipo == "ferramenta")'
# o resultado do DAST tem que ler o relatório onde o dast-gate grava
SAIDA=$(sed -n 's/.*--output \([a-z-]*\) .*/\1/p' "$RAIZ/security/zap.yml" | head -1)
LIDOS=$(tr -d '\r' < "$RAIZ/common/esteira.yml" | sed -n '/^\.esteira-resultado-dast:/,$p' | grep -o '[a-z-]*/consolidated\.json' | sort -u)
if [ -n "$SAIDA" ] && [ "$LIDOS" = "$SAIDA/consolidated.json" ]; then OK=$((OK+1)); echo "  ok   resultado do DAST lê o relatório do dast-gate"
else FALHAS=$((FALHAS+1)); echo "  FALHOU resultado do DAST lê '$LIDOS' e o dast-gate grava em '$SAIDA'"; fi
echo "$OK ok, $FALHAS falhas"
[ "$FALHAS" -eq 0 ]
