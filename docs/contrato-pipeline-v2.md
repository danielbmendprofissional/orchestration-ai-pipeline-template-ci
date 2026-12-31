# Contrato do pipeline com a Esteira — `/api/pipeline/v2`

> **v1.0.0:** os processos `fluxo`, `promocao` e `rollback` existem neste template e chamam o `esteira-abrir` (menos com `ESTEIRA_FALLBACK=true`). Os demais deste contrato estão fora da versão (README, "Fora desta versão").

Status: **definição do lado do template** (2026-11-16). O `template-ci` já implementa o cliente; a `esteira-api` ainda precisa implementar o servidor (specs `E*`). A v1 (ADR-0013) segue aceita pela Esteira enquanto houver repositórios no modelo antigo; a v2 muda a semântica de `esteira-abrir` (anexa o Artefato a uma **Entrega já aberta**, em vez de registrar um deploy novo), troca "candidata" por "Artefato" e acrescenta o campo `fatia` e os processos novos.

Autenticação: `id_token` do GitLab (OIDC) do job, no cabeçalho `Authorization: Bearer`, audiência `ESTEIRA_AUDIENCE` (default `esteira`). ADR-0008. Fail-closed: qualquer resposta diferente de `200` reprova o pipeline.

## `POST {ESTEIRA_URL}/api/pipeline/v2/abrir`

Chamado pelo `controlar-pipeline` nos processos do bot: `fluxo`, `promocao`, `liberacao`, `flag`, `rollback`, `rotulo`. Não é chamado em `mr`, `main`, `preview` e `preview-destroy` (esses não geram Artefato nem mexem em ambiente com decisão de processo).

Corpo (JSON):

| Campo | Significado |
|---|---|
| `process` | `fluxo`, `promocao`, `liberacao`, `flag`, `rollback`, `rotulo` |
| `env` | `qa`, `hml` ou `production` (vazio no `rotulo`) |
| `entrega_id`, `fluxo_id` | a Entrega e o Fluxo abertos pela Esteira |
| `sha` | SHA do Artefato (40 hex) |
| `projeto` | `CI_PROJECT_PATH` |
| `pipeline_id` | `CI_PIPELINE_ID` |
| `versao` | `X.Y.Z` (sem "v"), só no `rotulo` |
| `atalho_por`, `atalho_motivo` | obrigatórios quando o `fluxo` vai direto a produção (Atalho) |

Resposta `200` (JSON):

| Campo | Significado |
|---|---|
| `feature_flags` | **estado completo do Ambiente**, `"B2=true,B3=false"` (código da Fatia → `Features:<código>`). O deploy o grava em `features.env` no overlay (ConfigMap `<app>-features`) |
| `destinos` | **opcional, aditivo** (cliente sem ele continua igual). Lista dos Destinos do Projeto naquele Ambiente: `[{"nome":"local","ordem":1,"configuracao":{"K8S_NAMESPACE":"production","KUBE_CONTEXT":"grp/proj:local","APP_URL":"https://..."}}]`. Ausente = o deploy usa as variáveis do GitLab (um deploy só). `[]` = Ambiente sem Destino, deploy pulado. `nome`: minúsculas, números e hífen (até 30), único no Ambiente. `configuracao`: chave→texto/número/booleano, **sem segredo**, sem quebra de linha. O template só lê `K8S_NAMESPACE`, `KUBE_CONTEXT`, `APP_URL`, `SMOKE_EXTRA_URLS`, `HEALTH_PATH`, `K8S_OVERLAY_DIR`, `ROLLOUT_TIMEOUT`, `MIGRATION_TIMEOUT`, `MIGRATION_SECRET`, `MIGRATION_SECRET_KEY`; as outras chaves são ignoradas com aviso (`APP_TECHNOLOGY`, `DOTNET_APPS` etc. ficam no GitLab) |

**Deploy por Destino.** Os Destinos viram um pipeline filho gerado em runtime (`deploy/destinos.yml`): um `deploy-<nome>` e um `smoke-<nome>` por Destino, **em sequência por `ordem`** (o deploy do Destino N espera o smoke do N-1; falhou, os seguintes não rodam). Cada Destino tem log, retry e status próprios e faz o próprio `rollout undo`. A pipeline mãe espera a filha (`strategy: depend`) e reflete o resultado. Environment do GitLab continua `<PIPELINE_ENV>`, com a URL de cada Destino. O DAST (ZAP) roda uma vez, contra o `APP_URL` do 1º Destino.

**Scan do DAST.** A resposta 200 do `abrir` traz `dast`: `completo`, `superficial` ou `desligado`, a escolha do Projeto na Esteira. Ela vale mais que a variável `DAST_SCAN`; sem o campo, vale a variável.
A Esteira recusa (`4xx`) quando: não há Entrega aberta para o Projeto e o SHA; o Ambiente está ocupado por outro Fluxo (hml, produção); o Projeto está em rollback (só o hotfix que o corrige entra); o papel do humano não permite; falta Atalho registrado; há trava de dependência (front sem a API na `main`/em produção, flag de front antes da API liberada).

## O que a Esteira dispara (trigger do projeto, `POST /projects/:id/trigger/pipeline`)

| Variável | Quando |
|---|---|
| `PIPELINE_PROCESS` | sempre: `fluxo`, `promocao`, `liberacao`, `flag`, `rollback`, `rotulo`, `preview`, `preview-destroy` |
| `PIPELINE_ENV` | `qa`, `hml`, `production` |
| `ENTREGA_ID`, `FLUXO_ID` | processos do bot (dispensadas no disparo manual com `ESTEIRA_FALLBACK=true`) |
| `FLUXO_SHA` | `fluxo`: o SHA escolhido (último com pipeline verde); o `ref` é a tag `fluxo/<id>` criada para ele |
| `ARTEFATO_SHA` | `promocao`, `rotulo` |
| `ROLLBACK_SHA`, `ROLLBACK_MOTIVO` | `rollback` |
| `PIPELINE_VERSION` | `promocao` e `fluxo` de produção (o rótulo sai na própria pipeline) e `rotulo` (`X.Y.Z`) |
| `ATALHO_POR`, `ATALHO_MOTIVO` | `fluxo` direto em produção |
| `PREVIEW_FATIA` | `preview`, `preview-destroy` (`b2`, minúsculo) |

O bot também cria e apaga a tag `fluxo/<id>`, cria a tag de versão `X.Y.Z` (protegida) pelo job `rotulo`, comenta, fecha, reabre e mergeia a MR, e cancela pipelines superados no `qa`.

## Gate e resultado

`esteira-gate` e `resultado` estão implementados em `common/esteira.yml`, pelo contrato `docs/contrato-gate-e-resultado.md` do workspace da Esteira. Uma diferença: severidade que o scanner não informa (Checkov sem API key) vai como `info`, que não conta para a Política.
