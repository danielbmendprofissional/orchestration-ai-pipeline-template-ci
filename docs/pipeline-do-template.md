# O pipeline do próprio template-ci

O `.gitlab-ci.yml` da raiz **não é o template**: é a esteira deste repositório. Ela confere o template e publica as duas
imagens que os jobs dele usam. Roda em `main`, em merge request e em tag `vX.Y.Z`.

## Checagens (runner `k8s-linux`)

| Job | O que prova |
|---|---|
| `security-scanner-build` | `tools/tests/gate/run.sh`: o gate compila e bloqueia crítico, alto e segredo; exceção libera; relatório ilegível ou ausente não aprova |
| `destinos-testes` | os testes abaixo, sobre o **mesmo** código que roda nos jobs |
| `versao-consistente` (só em tag) | todo `ref:`, `TEMPLATE_VERSAO` e imagem `template-ci/*` apontam para a tag publicada |

| Teste | Cobre |
|---|---|
| `tools/tests/destinos/run.sh` | deploy por Destino e rótulo depois da promoção |
| `tools/tests/alvo/run.sh` | qual imagem vai na promoção e no rollback |
| `tools/tests/gitops/run.sh` | decisão do processo, flags, preview e rótulo |
| `tools/tests/imagem/run.sh` | Dockerfile e nginx gerados |

Dois verificadores rodam na mão, porque a imagem do job não tem Python com YAML:
`python3 tools/tests/gitlab/regras.py` (nomes reservados, variável circular) e
`python3 tools/tests/gitlab/simular.py` (quais jobs entram em cada cenário).

**Sem teste:** `review/code-review.yml` e `review/fechar-fatia.yml` (dependem da API do GitLab); os scanners em si; e o
que só o GitLab valida (pipeline filho, `id_token`, login no registry).

## Publicação (só em tag, runner `k8s-build`)

`publicar-imagens` constrói `security-scanner` e `opengrep` com BuildKit rootless e dá push em
`$CI_REGISTRY_IMAGE/<imagem>:<tag>`.

## Publicar uma versão

Ver o [README](../README.md#publicar-uma-versão-do-template). Mover a tag já vale para quem inclui; não precisa esperar o
pipeline da tag terminar.

## Atualizar o opengrep e as regras

A versão do binário e o commit das regras são os `ARG` do [tools/opengrep/Dockerfile](../tools/opengrep/Dockerfile).
Troque, publique a tag e rode um projeto consumidor: regra nova pode reprovar o gate.

## Armadilhas que já aconteceram

- Job chamado `image` vira a imagem global: o GitLab recusa o pipeline filho.
- `NOME: $NOME` em job de trigger é referência circular. O pai passa `CTL_<nome>` e o deploy por Destino, `FWD_<nome>`.
- O `apt` usa a porta 80, bloqueada no runner: a imagem do opengrep parte de uma base que já traz o necessário.
- Os jobs rodam como UID 1000: nada de `apk add`, e ferramenta que grava no `HOME` precisa de `HOME: /tmp`.

## Uma imagem por commit

O `build-image` consulta o registry antes de construir. Se já existe `<imagem>:<SHA>`, devolve o mesmo digest e não
constrói: vale para Reexecutar, para um segundo `fluxo` do mesmo commit e para a publicação pelo GitLab. Se o registry
não responder com clareza, o job falha em vez de sobrescrever. Os scans rodam do mesmo jeito.

Como o job confia no que está no registry, cada projeto precisa da
[regra de tag protegida](https://docs.gitlab.com/user/packages/container_registry/protected_container_tags/)
`^[0-9a-f]{40}$`, com push e delete só de Maintainer (o bot que publica já é).
