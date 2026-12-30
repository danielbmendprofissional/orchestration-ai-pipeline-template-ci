#!/bin/sh
# Testa o Dockerfile (image/image.yml, entre "# >>> dockerfile") e o nginx (common/nginx.yml) que o
# job de imagem gera. Precisa de yq. Sem ele, roda na imagem alpine/k8s via docker.
# Uso (raiz do repositório): sh tools/tests/imagem/run.sh
set -eu
RAIZ=$(cd "$(dirname "$0")/../../.." && pwd)
if ! command -v yq >/dev/null 2>&1; then
  if command -v cygpath >/dev/null 2>&1; then R=$(cygpath -w "$RAIZ"); else R="$RAIZ"; fi
  MSYS_NO_PATHCONV=1 exec docker run --rm -v "$R:/r:ro" alpine/k8s:1.37.1 sh /r/tools/tests/imagem/run.sh
fi
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
tr -d '\r' < "$RAIZ/common/nginx.yml" | yq '.[".nginx-lib"].script[0]' > "$TMP/nginx.sh"
tr -d '\r' < "$RAIZ/image/image.yml" | sed -n '/# >>> dockerfile$/,/# <<< dockerfile$/p' | sed '1d;$d' | sed 's/^      //' > "$TMP/dockerfile.sh"
[ -s "$TMP/dockerfile.sh" ] || { echo "[ERRO] trecho não encontrado em image/image.yml"; exit 1; }

cd "$TMP"
mkdir -p publish/web publish/api publish/migrator nginx
echo Minha.Api > publish/api/.assembly
FALHAS=0
ok() { echo "ok   $1"; }
ko() { echo "FALHOU $1"; FALHAS=$((FALHAS + 1)); }
tem() { if grep -qF -- "$2" "$3"; then ok "$1"; else ko "$1 (faltou '$2')"; fi; }
gera() { # nome tipo saída
  env CI_PROJECT_DIR="$TMP" NGINX_DIR=nginx NGINX_IMAGE=nginx-base DOTNET_RUNTIME_IMAGE=aspnet DOTNET_RUNTIME_DEPS_IMAGE=deps \
    sh -c 'set -eu; . "$0"; . "$1"; GerarDockerfile "$2" "$3" "$4"' "$TMP/nginx.sh" "$TMP/dockerfile.sh" "$1" "$2" "$3" > log.txt 2>&1
}
gera web angular web.Dockerfile || { ko "angular gera"; cat log.txt; }
tem "front sem root" 'USER 101' web.Dockerfile
tem "front na 8080" 'EXPOSE 8080' web.Dockerfile
tem "sem flag, tudo desligado" "APP_FEATURES_JSON='{}'" web.Dockerfile
tem "nginx serve os flags" 'location = /features.json' .ci-nginx/web/app.conf.template
tem "nginx com saúde" '/healthz' .ci-nginx/web/app.conf.template
tem "cabeçalhos de segurança" 'Content-Type-Options' .ci-nginx/web/security-headers.inc.template
echo '{ "B2": true }' > publish/web/features.json
gera web angular web.Dockerfile
tem "flag do build vira o padrão" 'APP_FEATURES_JSON='"'"'{"B2":true}'"'" web.Dockerfile
gera api dotnet api.Dockerfile
tem "API sem root" 'USER $APP_UID' api.Dockerfile
tem "API usa o assembly real" 'Minha.Api.dll' api.Dockerfile
gera migrator migrator m.Dockerfile
tem "migrator roda o efbundle" 'ENTRYPOINT ["./efbundle"]' m.Dockerfile

printf '#@extra\nlocation = /x { return 200; }\n#@end\n' > nginx/ajustes.conf
gera web angular web.Dockerfile
tem "ajuste do projeto entra" 'location = /x' .ci-nginx/web/app.conf.template
printf '#@section csp-extra-connect-src\nhttps://x.example; evil\n#@end\n' > nginx/ajustes.conf
gera web angular web.Dockerfile && ko "CSP com ';' é recusada" || ok "CSP com ';' é recusada"
echo 'server_tokens on;' > nginx/ajustes.conf
gera web angular web.Dockerfile && ko "ajuste sem marcador é recusado" || ok "ajuste sem marcador é recusado"

# Artefato já publicado não é reconstruído: a consulta ao registry
tr -d '\r' < "$RAIZ/image/image.yml" | sed -n '/# >>> registro$/,/# <<< registro$/p' | sed '1d;$d' | sed 's/^      //' > registro.sh
[ -s registro.sh ] || { echo "[ERRO] trecho do registry não encontrado"; exit 1; }
D="sha256:$(printf '%064d' 0 | tr 0 a)"
consulta() { # resposta-do-manifesto
  env R="$1" D="$D" CI_REGISTRY=reg.x CI_REGISTRY_USER=u CI_JOB_TOKEN=t CI_SERVER_URL=https://gl.x sh -c 'set -eu
    wget() { case "$*" in
      */jwt/auth*) [ "$R" = semtoken ] && echo "{}" || echo "{\"token\":\"abc\"}" ;;
      *) case "$R" in
        200) printf "  HTTP/1.1 200 OK\n  Docker-Content-Digest: %s\r\n" "$D" >&2 ;;
        semdigest) echo "  HTTP/1.1 200 OK" >&2 ;;
        *) echo "  HTTP/1.1 $R x" >&2; return 1 ;;
      esac ;;
    esac; }
    . "$0"; DigestPublicado reg.x/g/p/api abc' "$TMP/registro.sh" > saida.txt 2> log.txt
}
if consulta 200 && [ "$(cat saida.txt)" = "$D" ]; then ok "imagem publicada devolve o digest"; else ko "imagem publicada devolve o digest"; fi
if consulta 404 && [ ! -s saida.txt ]; then ok "sem imagem, constrói"; else ko "sem imagem, constrói"; fi
for r in 401 500 semdigest semtoken; do consulta "$r" && ko "resposta $r derruba o job" || ok "resposta $r derruba o job"; done

[ "$FALHAS" -eq 0 ] || exit 1
