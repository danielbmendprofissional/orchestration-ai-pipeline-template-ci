#!/bin/sh
# Testa a gravação dos flags (deploy/kubernetes.yml) e a pasta do preview (deploy/preview.yml).
# O código testado é o MESMO dos jobs: extraído entre os marcadores "# >>> flags" e "# >>> preview".
# Precisa de yq (mikefarah) e kustomize. Sem eles, roda na imagem do próprio job (alpine/k8s) via docker.
# Uso (raiz do repositório): sh tools/tests/gitops/run.sh
set -eu
RAIZ=$(cd "$(dirname "$0")/../../.." && pwd)
if ! command -v yq >/dev/null 2>&1 || ! command -v kustomize >/dev/null 2>&1; then
  if command -v cygpath >/dev/null 2>&1; then R=$(cygpath -w "$RAIZ"); else R="$RAIZ"; fi
  MSYS_NO_PATHCONV=1 exec docker run --rm -v "$R:/r:ro" alpine/k8s:1.37.1 sh /r/tools/tests/gitops/run.sh
fi
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
trecho() { # arquivo marcador
  tr -d '\r' < "$RAIZ/$1" | sed -n "/# >>> $2\$/,/# <<< $2\$/p" | sed '1d;$d' | sed 's/^      //' > "$TMP/$2.sh"
  [ -s "$TMP/$2.sh" ] || { echo "[ERRO] trecho $2 não encontrado em $1"; exit 1; }
}
trecho deploy/kubernetes.yml flags
trecho deploy/preview.yml preview
trecho deploy/kubernetes.yml vencidos
trecho deploy/rotulo.yml rotulo
trecho deploy/kubernetes.yml link
# o script inteiro do controlar-pipeline
tr -d '\r' < "$RAIZ/common/controlar-pipeline.yml" | yq '.[".controlar-pipeline"].script[0]' > "$TMP/controle.sh"

cd "$TMP"
mkdir -p apps/d/web/base apps/d/web/overlays/qa
cat > apps/d/web/base/kustomization.yaml <<'Y'
resources: [deployment.yaml, service.yaml]
Y
cat > apps/d/web/base/deployment.yaml <<'Y'
apiVersion: apps/v1
kind: Deployment
metadata: {name: web}
spec:
  replicas: 3
  selector: {matchLabels: {app.kubernetes.io/name: web}}
  template:
    metadata: {labels: {app.kubernetes.io/name: web}}
    spec:
      containers:
        - name: web
          image: web
          envFrom:
            - configMapRef: {name: web-config}
            - configMapRef: {name: web-features, optional: true}
Y
cat > apps/d/web/base/service.yaml <<'Y'
apiVersion: v1
kind: Service
metadata: {name: web}
spec:
  selector: {app.kubernetes.io/name: web}
  ports: [{port: 80, targetPort: 8080}]
Y
cat > apps/d/web/overlays/qa/kustomization.yaml <<'Y'
# comentário do overlay
namespace: app-d-qa
resources: [../../base, ingress.yaml]
configMapGenerator:
  - name: web-config
    literals: ['APP_RUNTIME_CONFIG={"ambiente":"QA"}']
Y
cat > apps/d/web/overlays/qa/ingress.yaml <<'Y'
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: web
  annotations: {cert-manager.io/cluster-issuer: local-ca}
spec:
  ingressClassName: traefik
  tls: [{hosts: [d-qa.localhost], secretName: web-tls}]
  rules:
    - host: d-qa.localhost
      http:
        paths: [{path: /, pathType: Prefix, backend: {service: {name: web, port: {number: 80}}}}]
Y

FALHAS=0
ok() { echo "ok   $1"; }
ko() { echo "FALHOU $1"; FALHAS=$((FALHAS + 1)); }
tem() { if grep -qF -- "$2" "$3"; then ok "$1"; else ko "$1 (faltou '$2')"; fi; }

flags() { # processo estado
  env PIPELINE_PROCESS="$1" FLAGS_ESTADO="$2" PIPELINE_ENV=qa APP=web OVERLAY=apps/d/web/overlays/qa \
    sh -c 'set -eu; Erro() { echo "ERRO $*"; exit 1; }; . "$0"' "$TMP/flags.sh" > saida.txt 2>&1
}
O=apps/d/web/overlays/qa
flags fluxo "" && [ ! -f $O/features.env ] && ok "fluxo sem flags não cria arquivo" || ko "fluxo sem flags não cria arquivo"
flags flag "B2=true,B3=false" || ko "flag grava"
tem "formato do .NET" 'Features__B2=true' $O/features.env
tem "formato do front" 'APP_FEATURES_JSON={"B2":true,"B3":false}' $O/features.env
kustomize build $O > um.yaml
N1=$(grep -oE 'web-features-[a-z0-9]+' um.yaml | sort -u)
[ "$(printf '%s\n' "$N1" | wc -l)" = 1 ] && [ -n "$N1" ] && ok "ConfigMap com hash" || ko "ConfigMap com hash"
[ "$(yq ea 'select(.kind == "Deployment") | .spec.template.spec.containers[0].envFrom[1].configMapRef.name' um.yaml)" = "$N1" ] && ok "Deployment aponta para o nome novo" || ko "Deployment aponta para o nome novo"
tem "comentário do overlay preservado" '# comentário do overlay' $O/kustomization.yaml
flags flag "B2=false,B3=false" || ko "flag troca"
[ "$(kustomize build $O | grep -oE 'web-features-[a-z0-9]+' | sort -u)" != "$N1" ] && ok "mudou o flag, mudou o nome (Pods trocam)" || ko "mudou o flag, mudou o nome"
[ "$(yq '[.configMapGenerator[] | select(.name == "web-features")] | length' $O/kustomization.yaml)" = 1 ] && ok "gerador não duplica" || ko "gerador não duplica"
cp $O/features.env antes.env
flags rollback "" && cmp -s antes.env $O/features.env && ok "rollback sem flags não mexe no arquivo" || ko "rollback sem flags não mexe no arquivo"
flags rollback "B2=true,B3=false" || ko "rollback grava"
tem "rollback grava o estado devolvido pela Esteira" 'Features__B2=true' $O/features.env
flags flag "B2=sim" && ko "valor inválido é recusado" || ok "valor inválido é recusado"
flags liberacao "B2=true; rm -rf /=true" && ko "código inválido é recusado" || ok "código inválido é recusado"


controle() { # VAR=valor... (disparo manual de repositório da própria Esteira)
  rm -rf c && mkdir c
  (cd c && env CI_PIPELINE_SOURCE=web ESTEIRA_FALLBACK=true CI_COMMIT_BRANCH=main CI_DEFAULT_BRANCH=main \
    CI_COMMIT_SHA=0123456789012345678901234567890123456789 "$@" sh "$TMP/controle.sh" > ../saida.txt 2>&1)
}
aceita() { d="$1"; shift; if controle "$@"; then ok "$d"; else ko "$d"; tail -3 saida.txt; fi; }
recusa() { d="$1"; shift; if controle "$@"; then ko "$d"; else ok "$d"; fi; }
aceita "flag com o estado" PIPELINE_PROCESS=flag FEATURE_FLAGS=B2=true
tem "flag leva o estado" 'FLAGS_ESTADO=B2=true' c/context.env
recusa "flag sem FEATURE_FLAGS não apaga tudo" PIPELINE_PROCESS=flag
aceita "liberação" PIPELINE_PROCESS=liberacao FEATURE_FLAGS=B2=true DAST_SCAN=superficial
tem "liberação é em production" 'PIPELINE_ENV=production' c/context.env
tem "liberação tem DAST passivo" 'ZAP_MODE=passive' c/context.env
aceita "liberação sem escolha de scan" PIPELINE_PROCESS=liberacao FEATURE_FLAGS=B2=true
tem "sem escolha não há DAST" 'ZAP_MODE=none' c/context.env
aceita "rótulo" PIPELINE_PROCESS=rotulo PIPELINE_VERSION=1.2.0
aceita "promoção com versão" PIPELINE_PROCESS=promocao PIPELINE_VERSION=1.2.0
recusa "promoção com versão inválida" PIPELINE_PROCESS=promocao PIPELINE_VERSION=1.2
recusa "rótulo com v" PIPELINE_PROCESS=rotulo PIPELINE_VERSION=v1.2.0
aceita "preview numa feature" PIPELINE_PROCESS=preview PREVIEW_FATIA=b2 CI_COMMIT_BRANCH=feature/x
tem "tag descartável" 'PIPELINE_TAG=preview-b2-0123456' c/context.env
recusa "preview com código inválido" PIPELINE_PROCESS=preview 'PREVIEW_FATIA=b2;x'
recusa "flag fora da main" PIPELINE_PROCESS=flag FEATURE_FLAGS=B2=true CI_COMMIT_BRANCH=feature/x
recusa "processo desconhecido" PIPELINE_PROCESS=limpeza

preview() { # fatia [MAX]
  env PREVIEW_FATIA="$1" DOMINIO=d APP=web NOME="d-web-$1" IMAGEM=web REF="reg/web@sha256:$(printf '%064d' 0)" \
    PREVIEW_DOMAIN=preview.localhost PREVIEW_MAX="${2:-5}" PREVIEW_TTL_DIAS=7 DEPLOY_REPO=r \
    sh -c 'set -eu; Erro() { echo "ERRO $*"; exit 1; }; . "$0"' "$TMP/preview.sh" > saida.txt 2>&1
}
P=previews/d/web/b2
preview b2 || { ko "preview gera"; cat saida.txt; }
kustomize build $P > p.yaml 2>saida.txt || { ko "preview monta"; cat saida.txt; }
tem "nome por domínio, app e fatia" 'name: d-web-b2' p.yaml
tem "host próprio" 'host: d-web-b2.preview.localhost' p.yaml
tem "selector próprio" 'preview: d-web-b2' p.yaml
tem "flag da fatia ligado" '{"B2":true}' p.yaml
tem "mantém o emissor do qa" 'cert-manager.io/cluster-issuer: local-ca' p.yaml
tem "imagem por digest" 'image: reg/web@sha256:' p.yaml
tem "uma réplica" 'replicas: 1' p.yaml
[ "$(yq ea 'select(.kind == "Ingress") | .spec.rules[0].http.paths[0].backend.service.name' p.yaml)" = d-web-b2 ] && ok "Ingress aponta para o Service do preview" || ko "Ingress aponta para o Service do preview"
grep -q 'namespace:' p.yaml && ko "sem namespace fixo (vem do Argo)" || ok "sem namespace fixo (vem do Argo)"
preview b3 1 && ko "respeita o limite" || ok "respeita o limite"
preview b2 1 && ok "atualizar o próprio preview não conta no limite" || ko "atualizar o próprio preview não conta no limite"
mkdir -p v/previews/d/web/velho v/previews/d/web/novo
(cd v && git init -q . && git config user.name t && git config user.email t@t \
  && echo 1 > previews/d/web/velho/expira-em && echo 9999999999 > previews/d/web/novo/expira-em \
  && git add -A && git commit -qm x && sh -c 'set -eu; . "$0"; ApagarVencidos' "$TMP/vencidos.sh" >/dev/null)
[ ! -e v/previews/d/web/velho ] && [ -f v/previews/d/web/novo/expira-em ] && ok "apaga só o vencido" || ko "apaga só o vencido"
# rótulo, com um crane de mentira: registra o que seria marcado
mkdir -p bin && cat > bin/crane <<'C'
#!/bin/sh
case "$1 $2" in
  "digest "*"@sha256:"*) echo "${2#*@}" ;;
  "digest "*":1.0.0") echo sha256:outra ;;
  "digest "*":9.9.9") exit 1 ;;
  "digest "*) case "$2" in *nunca*) exit 1 ;; *:1.*|*:2.*) exit 1 ;; *) echo sha256:abc ;; esac ;;
  "tag "*) echo "$2 $3" >> marcadas ;;
esac
C
chmod +x bin/crane
SHA=0123456789012345678901234567890123456789
rotulo() { # VAR=valor...
  rm -f marcadas rotulo.env
  env PATH="$TMP/bin:$PATH" PIPELINE_VERSION=1.2.0 CI_REGISTRY_IMAGE=reg/app ANGULAR_APP_NAME=web "$@" \
    sh -c 'set -eu; Erro() { echo "ERRO $*"; exit 1; }; . "$0"' "$TMP/rotulo.sh" > saida.txt 2>&1
}
rotulo ROTULO_REFS="web=reg/app/web@sha256:abc" ARTEFATO=$SHA PIPELINE_TAG=outro
tem "rótulo marca a imagem promovida" 'reg/app/web@sha256:abc 1.2.0' marcadas
tem "rótulo usa o commit promovido" "ROTULO_SHA=$SHA" rotulo.env
rotulo BUILD_DOTNET=true DOTNET_APPS="api=x.csproj" EF_PROJECT=d PIPELINE_TAG=$SHA
[ "$(wc -l < marcadas)" = 2 ] && ok "rótulo marca api e migrator" || ko "rótulo marca api e migrator"
rotulo ROTULO_REFS="web=reg/app/web@sha256:abc" ARTEFATO=$SHA PIPELINE_VERSION=1.0.0 && ko "versão de outra imagem é recusada" || ok "versão de outra imagem é recusada"
rotulo BUILD_ANGULAR=true PIPELINE_TAG=$SHA ANGULAR_APP_NAME=nunca && ko "commit não publicado é recusado" || ok "commit não publicado é recusado"
# link do ambiente no GitLab
link() { # porta url
  : > link.env
  env -u INGRESS_PORTA_PUBLICA ${1:+INGRESS_PORTA_PUBLICA=$1} APP_URL="$2" CI_PROJECT_DIR="$TMP" sh -c 'set -eu; . "$0"; mv "$CI_PROJECT_DIR/deploy.env" link.env' "$TMP/link.sh"
}
link 8444 https://app.localhost && tem "link ganha a porta pública" 'LINK_AMBIENTE=https://app.localhost:8444' link.env
link 8444 https://app.localhost/x && tem "link mantém o caminho" 'LINK_AMBIENTE=https://app.localhost:8444/x' link.env
link 8444 https://app.localhost:9000 && tem "URL com porta fica como está" 'LINK_AMBIENTE=https://app.localhost:9000' link.env
link "" https://app.localhost && tem "sem a variável nada muda" 'LINK_AMBIENTE=https://app.localhost' link.env
[ "$FALHAS" -eq 0 ] || exit 1
