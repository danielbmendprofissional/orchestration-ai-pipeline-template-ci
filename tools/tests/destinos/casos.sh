#!/bin/sh
# Casos do gerador de deploy por Destino (deploy/destinos.yml, job .gerar-deploy-destinos).
# Uso: sh casos.sh <gerador.sh>   (precisa de jq e yq no PATH; o run.sh cuida disso)
set -u
GERADOR="$1"
MODO="$2"
TMP=$(mktemp -d)
FALHAS=0
TOTAL=0

passa() { TOTAL=$((TOTAL + 1)); echo "  ok   $1"; }
falha() { TOTAL=$((TOTAL + 1)); FALHAS=$((FALHAS + 1)); echo "  FALHOU $1"; }

# roda <caso> <json>  → cria $TMP/<caso>, grava destinos.json (se json != "-"), roda o gerador lá dentro
roda() {
  caso="$1"; json="$2"
  mkdir -p "$TMP/$caso"
  [ "$json" = "-" ] || printf '%s' "$json" > "$TMP/$caso/destinos.json"
  (cd "$TMP/$caso" && sh "$GERADOR" > saida.txt 2>&1)
  echo $? > "$TMP/$caso/exit"
}
saiu() { [ "$(cat "$TMP/$1/exit")" = "$2" ]; }
tem() { grep -qF -- "$2" "$TMP/$1/$3"; }

echo "[caso 1] destinos null (Esteira antiga ou fallback): um deploy com as variáveis do GitLab"
roda c1 'null'
saiu c1 0 && passa "exit 0" || falha "exit 0"
yq e '.' "$TMP/c1/deploy-destinos.yml" > /dev/null 2>&1 && passa "YAML válido" || falha "YAML válido"
[ "$(yq e '.deploy-padrao.extends' "$TMP/c1/deploy-destinos.yml")" = ".deploy-kubernetes" ] && passa "deploy-padrao estende .deploy-kubernetes" || falha "deploy-padrao estende .deploy-kubernetes"
[ "$(yq e '.smoke-padrao.needs[0]' "$TMP/c1/deploy-destinos.yml")" = "deploy-padrao" ] && passa "smoke-padrao depende do deploy" || falha "smoke-padrao depende do deploy"
tem c1 'ARGOCD_APP' deploy-destinos.yml && falha "não deve sobrescrever ARGOCD_APP" || passa "não sobrescreve ARGOCD_APP"
tem c1 'APP_URL=' deploy-destinos.env && falha "não deve exportar APP_URL" || passa "não exporta APP_URL"

echo "[caso 2] destinos [] (ambiente habilitado sem Destino): deploy pulado"
roda c2 '[]'
saiu c2 0 && passa "exit 0" || falha "exit 0"
yq e '.' "$TMP/c2/deploy-destinos.yml" > /dev/null 2>&1 && passa "YAML válido" || falha "YAML válido"
[ "$(yq e 'has("deploy-pulado")' "$TMP/c2/deploy-destinos.yml")" = "true" ] && passa "gera deploy-pulado" || falha "gera deploy-pulado"
tem c2 'extends: .deploy-kubernetes' deploy-destinos.yml && falha "não deve gerar deploy real" || passa "não gera deploy real"

echo "[caso 3] dois Destinos fora de ordem: sequencial por ordem, config por Destino"
roda c3 '[{"nome":"aws","ordem":2,"configuracao":{"ARGOCD_APP":"app-prod-aws","DEPLOY_OVERLAY_DIR":"apps/x/aws","APP_URL":"https://aws.exemplo.dev"}},{"nome":"local","ordem":1,"configuracao":{"ARGOCD_APP":"app-prod","DEPLOY_OVERLAY_DIR":"apps/x/local","APP_URL":"https://local.exemplo.dev","SMOKE_EXTRA_URLS":"https://api.local.exemplo.dev/health"}}]'
Y="$TMP/c3/deploy-destinos.yml"
saiu c3 0 && passa "exit 0" || falha "exit 0"
yq e '.' "$Y" > /dev/null 2>&1 && passa "YAML válido" || falha "YAML válido"
[ "$(yq e '.deploy-local.needs' "$Y")" = "null" ] && passa "1º Destino não espera ninguém" || falha "1º Destino não espera ninguém"
[ "$(yq e '.deploy-aws.needs[0]' "$Y")" = "smoke-local" ] && passa "2º Destino espera o smoke do 1º" || falha "2º Destino espera o smoke do 1º"
[ "$(yq e '.deploy-local.variables.ARGOCD_APP' "$Y")" = "app-prod" ] && passa "ARGOCD_APP do local" || falha "ARGOCD_APP do local"
[ "$(yq e '.deploy-aws.variables.DEPLOY_OVERLAY_DIR' "$Y")" = "apps/x/aws" ] && passa "DEPLOY_OVERLAY_DIR do aws" || falha "DEPLOY_OVERLAY_DIR do aws"
[ "$(yq e '.smoke-local.variables.SMOKE_EXTRA_URLS' "$Y")" = "https://api.local.exemplo.dev/health" ] && passa "SMOKE_EXTRA_URLS no smoke" || falha "SMOKE_EXTRA_URLS no smoke"
[ "$(yq e '.default.retry.max' "$Y")" = "2" ] && passa "retry de infraestrutura no pipeline gerado" || falha "retry de infraestrutura no pipeline gerado"
tem c3 'APP_URL=https://local.exemplo.dev' deploy-destinos.env && passa "APP_URL do 1º Destino vai para o ZAP" || falha "APP_URL do 1º Destino vai para o ZAP"
[ "$(yq e '.include[0].ref' "$Y")" = '$TEMPLATE_REF' ] && passa "include usa \$TEMPLATE_REF" || falha "include usa \$TEMPLATE_REF"
for V in RUNNER_TAG PIPELINE_PROCESS PIPELINE_ENV PIPELINE_TAG FLAGS_ESTADO IMAGE_REFS; do
  [ "$(yq e ".variables.$V" "$Y")" = "\$FWD_$V" ] && passa "variables.$V devolve \$FWD_$V" || falha "variables.$V devolve \$FWD_$V"
done

echo "[caso 4] chave fora da lista permitida é ignorada com aviso"
roda c4 '[{"nome":"local","ordem":1,"configuracao":{"ARGOCD_APP":"app-qa","APP_TECHNOLOGY":"dotnet","DOTNET_APPS":"api=src/Api.csproj"}}]'
saiu c4 0 && passa "exit 0" || falha "exit 0"
tem c4 'APP_TECHNOLOGY' deploy-destinos.yml && falha "APP_TECHNOLOGY não pode entrar no YAML" || passa "APP_TECHNOLOGY fora do YAML"
tem c4 '[AVISO]' saida.txt && passa "avisa a chave ignorada" || falha "avisa a chave ignorada"

echo "[caso 5] \$ no valor é escapado ('\$\$'), valor numérico vira texto"
roda c5 '[{"nome":"local","ordem":1,"configuracao":{"APP_URL":"https://x.dev/$HOME","ARGOCD_TIMEOUT":300}}]'
saiu c5 0 && passa "exit 0" || falha "exit 0"
yq e '.' "$TMP/c5/deploy-destinos.yml" > /dev/null 2>&1 && passa "YAML válido" || falha "YAML válido"
tem c5 '$$HOME' deploy-destinos.yml && passa "\$ escapado" || falha "\$ escapado"
[ "$(yq e '.deploy-local.variables.ARGOCD_TIMEOUT' "$TMP/c5/deploy-destinos.yml")" = "300" ] && passa "número vira texto" || falha "número vira texto"

echo "[caso 6] entradas inválidas reprovam (fail-closed)"
roda c6a '[{"nome":"Local X","ordem":1,"configuracao":{}}]'
saiu c6a 1 && passa "nome fora do padrão" || falha "nome fora do padrão"
roda c6b '[{"nome":"a","ordem":1,"configuracao":{}},{"nome":"a","ordem":2,"configuracao":{}}]'
saiu c6b 1 && passa "nome repetido" || falha "nome repetido"
roda c6c '{"nome":"a"}'
saiu c6c 1 && passa "objeto no lugar da lista" || falha "objeto no lugar da lista"
roda c6d '[{"nome":"a","ordem":1,"configuracao":{"APP_URL":{"x":1}}}]'
saiu c6d 1 && passa "valor não escalar" || falha "valor não escalar"
roda c6e '-'
saiu c6e 1 && passa "destinos.json ausente" || falha "destinos.json ausente"
roda c6f '[{"nome":"a","ordem":1,"configuracao":{"APP_URL":"x\ny: injetado"}}]'
saiu c6f 1 && passa "quebra de linha no valor (injeção no dotenv/YAML)" || falha "quebra de linha no valor (injeção no dotenv/YAML)"

echo "[caso 7] DAST no pipeline gerado, contra o 1º Destino, depois do smoke do último"
tem c1 'dast-zap' deploy-destinos.yml && falha "sem ZAP_MODE não há DAST" || passa "sem ZAP_MODE não há DAST"
export ZAP_MODE=active
roda c7 '[{"nome":"a","ordem":1},{"nome":"b","ordem":2}]'
Y="$TMP/c7/deploy-destinos.yml"
yq e '.' "$Y" > /dev/null 2>&1 && passa "YAML válido" || falha "YAML válido"
[ "$(yq e '.dast-zap.needs[0]' "$Y")" = "deploy-a" ] && passa "URL vem do deploy do 1º" || falha "URL vem do deploy do 1º"
[ "$(yq e '.dast-zap.needs[1].job' "$Y")" = "smoke-b" ] && passa "espera o smoke do último" || falha "espera o smoke do último"
[ "$(yq e '.dast-gate.needs[1]' "$Y")" = "dast-zap" ] && passa "gate lê o relatório do ZAP" || falha "gate lê o relatório do ZAP"
export SKIP_SECURITY=true
roda c7b '[{"nome":"a","ordem":1}]'
tem c7b 'dast-zap' deploy-destinos.yml && falha "SKIP_SECURITY tira o DAST" || passa "SKIP_SECURITY tira o DAST"
unset SKIP_SECURITY
roda c7c '[]'
tem c7c 'dast-zap' deploy-destinos.yml && falha "sem Destino não há DAST" || passa "sem Destino não há DAST"
unset ZAP_MODE

echo "[caso 8] ZAP_MODE pela escolha do scan, processo e ambiente"
# o trecho que decide, tirado do próprio controlar-pipeline.yml pelo run.sh
BLOCO=$(cat "$MODO")
modo() { SCAN=$1 PROCESS=$2 ENV_NAME=$3 sh -c "Erro() { echo erro; exit 1; }; $BLOCO
echo \$ZAP_MODE"; }
for c in completo:fluxo:qa:active superficial:fluxo:qa:passive desligado:fluxo:qa:none \
         completo:promocao:hml:passive superficial:promocao:hml:passive desligado:promocao:hml:none \
         completo:liberacao:production:passive desligado:liberacao:production:none \
         completo:promocao:production:none superficial:rollback:qa:none talvez:fluxo:qa:erro; do
  IFS=: read -r s p a quer <<EOC
$c
EOC
  veio=$(modo "$s" "$p" "$a") || true
  [ "$veio" = "$quer" ] && passa "$s $p $a = $quer" || falha "$s $p $a = $quer (veio: $veio)"
done

echo "[caso] promoção com versão rotula o que foi promovido"
export PIPELINE_PROCESS=promocao PIPELINE_VERSION=1.2.0
roda cv 'null'
saiu cv 0 && passa "exit 0" || falha "exit 0"
[ "$(yq e '.rotulo-imagem.needs[0]' "$TMP/cv/deploy-destinos.yml")" = "deploy-padrao" ] && passa "rótulo depois do deploy" || falha "rótulo depois do deploy"
[ "$(yq e '.rotulo-versao.variables.PIPELINE_VERSION' "$TMP/cv/deploy-destinos.yml")" = "1.2.0" ] && passa "leva a versão" || falha "leva a versão"
export PIPELINE_PROCESS=fluxo
roda cf 'null'
tem cf 'rotulo-imagem:' deploy-destinos.yml && falha "fluxo do qa não rotula" || passa "fluxo do qa não rotula"
export PIPELINE_ENV=production
roda ca 'null'
[ "$(yq e '.rotulo-imagem.allow_failure' "$TMP/ca/deploy-destinos.yml")" = "true" ] && passa "Atalho rotula, sem derrubar a produção" || falha "Atalho rotula, sem derrubar a produção"
[ "$(yq e '.rotulo-versao.allow_failure' "$TMP/ca/deploy-destinos.yml")" = "true" ] && passa "a release também não derruba" || falha "a release também não derruba"
unset PIPELINE_ENV
unset PIPELINE_PROCESS PIPELINE_VERSION

echo
echo "$((TOTAL - FALHAS))/$TOTAL verificações passaram"
rm -rf "$TMP"
[ "$FALHAS" -eq 0 ]
