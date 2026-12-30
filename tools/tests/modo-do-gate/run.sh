#!/bin/sh
# Testa quando o security-gate bloqueia ou só avisa. O código testado é o MESMO do job: extraído de security/gate.yml
# entre os marcadores "# >>> modo" e "# <<< modo".
set -eu
RAIZ=$(cd "$(dirname "$0")/../../.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
sed -n '/# >>> modo/,/# <<< modo/p' "$RAIZ/security/gate.yml" | tr -d '\r' | sed '1d;$d' | sed 's/^      //' > "$TMP/modo.sh"
[ -s "$TMP/modo.sh" ] || { echo "[ERRO] trecho não encontrado (marcadores)"; exit 1; }

FALHAS=0
caso() { # descrição esperado(avisa|bloqueia) processo [VAR=valor]
  d="$1"; e="$2"; P="$3"; shift 3
  obtido=$(env -u ENTREGA_ID -u ESTEIRA_FALLBACK PIPELINE_PROCESS="$P" PIPELINE_ENV=qa PIPELINE_TAG=x CI_PROJECT_PATH=g/p \
    SECURITY_FAIL_ON=HIGH "$@" sh -c 'set -eu; . "$0" >/dev/null; case " $* " in *" --warn-only "*) echo avisa ;; *) echo bloqueia ;; esac' "$TMP/modo.sh")
  if [ "$obtido" = "$e" ]; then echo "ok   $d"; else echo "FALHOU $d: esperava $e, veio $obtido"; FALHAS=$((FALHAS + 1)); fi
}
caso "MR avisa"                                  avisa    mr
caso "main de aplicação gerenciada avisa"        avisa    main
caso "main fora da Esteira bloqueia"             bloqueia main ESTEIRA_FALLBACK=true
caso "fluxo gerenciado deixa para o esteira-gate" avisa   fluxo ENTREGA_ID=1
caso "fluxo sem Entrega bloqueia"                bloqueia fluxo ESTEIRA_FALLBACK=true
caso "promoção gerenciada deixa para o esteira-gate" avisa promocao ENTREGA_ID=1
[ "$FALHAS" -eq 0 ] || exit 1
