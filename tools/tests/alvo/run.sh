#!/bin/sh
# Testa a escolha da imagem em promoção e rollback, embutida em deploy/kubernetes.yml.
# O código testado é o MESMO do job: extraído entre os marcadores "# >>> alvo" e "# <<< alvo".
# Precisa de git e yq (mikefarah). Sem eles, roda na imagem do próprio job (alpine/k8s) via docker.
set -eu
RAIZ=$(cd "$(dirname "$0")/../../.." && pwd)
if ! command -v yq >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1; then
  if command -v cygpath >/dev/null 2>&1; then R=$(cygpath -w "$RAIZ"); else R="$RAIZ"; fi
  MSYS_NO_PATHCONV=1 exec docker run --rm -v "$R:/r:ro" alpine/k8s:1.37.1 sh /r/tools/tests/alvo/run.sh
fi
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
sed -n '/# >>> alvo/,/# <<< alvo/p' "$RAIZ/deploy/kubernetes.yml" | tr -d '\r' | sed '1d;$d' | sed 's/^      //' > "$TMP/alvo.sh"
[ -s "$TMP/alvo.sh" ] || { echo "[ERRO] trecho não encontrado (marcadores)"; exit 1; }

cd "$TMP"
git init -q repo && cd repo
git config user.name t && git config user.email t@t
mkdir -p apps/d/a/overlays/qa apps/d/a/overlays/production
S1=1111111111111111111111111111111111111111
S2=2222222222222222222222222222222222222222
grava() { # ambiente letra sha
  printf 'images:\n- name: web\n  newName: reg/web\n  digest: sha256:%s\n' "$2" > apps/d/a/overlays/$1/kustomization.yaml
  git add -A && git commit -q -m "fluxo $1 web $3 (pipeline 1)"
}
grava qa aaa $S1
grava production aaa $S1
grava qa bbb $S2

roda() { # processo ambiente [VAR=valor]
  P="$1"; A="$2"; shift 2
  env PIPELINE_PROCESS="$P" PIPELINE_ENV="$A" PIPELINE_TAG=x CI_PIPELINE_ID=9 DEPLOY_OVERLAY_DIR=apps/d/a/overlays DEPLOY_REPO=r \
    OVERLAY=apps/d/a/overlays/$A "$@" sh -c 'set -euo pipefail; Erro() { echo "ERRO $*"; exit 1; }; . "$0"; echo "$IMAGE_REFS $ARTEFATO"' "$TMP/alvo.sh"
}
FALHAS=0
confere() { # descrição esperado obtido
  case "$3" in *"$2"*) echo "ok   $1" ;; *) echo "FALHOU $1: esperava '$2', veio '$3'"; FALHAS=$((FALHAS+1)) ;; esac
}
confere "promoção leva o que está no qa"      "web=reg/web@sha256:bbb $S2" "$(roda promocao production)"
confere "promoção de um artefato escolhido"   "web=reg/web@sha256:aaa $S1" "$(roda promocao production ARTEFATO_SHA=$S1)"
confere "promoção de artefato desconhecido"   "ERRO o qa nunca recebeu"    "$(roda promocao production ARTEFATO_SHA=3333 || true)"
confere "rollback sem versão anterior falha"  "ERRO não há versão anterior" "$(roda rollback production || true)"
grava production bbb $S2
confere "rollback volta a anterior"           "web=reg/web@sha256:aaa $S1" "$(roda rollback production)"
confere "rollback para um artefato escolhido" "web=reg/web@sha256:bbb $S2" "$(roda rollback production ROLLBACK_SHA=$S2)"
printf 'images:\n- name: web\n  newName: reg/web\n  digest: sha256:aaa\n' > apps/d/a/overlays/production/kustomization.yaml
git commit -qam "rollback production web $S1 (pipeline 9)"
confere "rollback repetido não desfaz"        "web=reg/web@sha256:aaa $S1" "$(roda rollback production)"
# um commit só de flags no kustomization não pode virar "a versão anterior" nem "o que está no qa"
grava qa ccc $S2
printf 'configMapGenerator: []\n' >> apps/d/a/overlays/qa/kustomization.yaml && git commit -qam "flag qa a (pipeline 3)"
confere "promoção ignora commit só de flags"  "web=reg/web@sha256:ccc $S2" "$(roda promocao production)"
confere "rollback ignora commit só de flags"  "web=reg/web@sha256:bbb $S2" "$(roda rollback qa)"
printf 'images:\n- name: web\n' > apps/d/a/overlays/qa/kustomization.yaml && git commit -qam vazio
confere "promoção sem imagem no qa falha"     "ERRO o qa ainda não tem"    "$(roda promocao production || true)"
# o mesmo artefato publicado duas vezes (Entrega reaberta): vale o mais novo, sem o job morrer com 141 (SIGPIPE).
# O assunto longo garante que a busca não caiba no buffer do pipe.
S4=4444444444444444444444444444444444444444
LONGO=$(printf '%070000d' 0)
grava qa ddd "$S4 $LONGO"
grava qa eee "$S4 $LONGO"
confere "promoção de artefato republicado"    "web=reg/web@sha256:eee $S4" "$(roda promocao production ARTEFATO_SHA=$S4 | cut -c1-200 || echo "saiu $?")"
[ "$FALHAS" -eq 0 ] || exit 1
