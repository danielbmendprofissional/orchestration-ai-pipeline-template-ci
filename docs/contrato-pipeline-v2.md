# Contrato do pipeline com a Esteira — `/api/pipeline/v2`

Status: **definição do lado do template** (2026-11-16). O `template-ci` já implementa o cliente; a `esteira-api` ainda precisa implementar o servidor (specs `E*`). A v1 (ADR-0013) segue aceita pela Esteira enquanto houver repositórios no modelo antigo; a v2 muda a semântica de `esteira-abrir` (anexa o Artefato a uma **Entrega já aberta**, em vez de registrar um deploy novo), troca "candidata" por "Artefato" e acrescenta o campo `fatia` e os processos novos.

Autenticação: `id_token` do GitLab (OIDC) do job, no cabeçalho `Authorization: Bearer`, audiência `ESTEIRA_AUDIENCE` (default `esteira`). ADR-0008. Fail-closed: qualquer resposta diferente de `200` reprova o pipeline.

## `POST {ESTEIRA_URL}/api/pipeline/v2/abrir`

Chamado pelo `controlar-pipeline` nos processos do bot: `fluxo`, `promocao`, `liberacao`, `flag`, `rollback`, `rotulo`. Não é chamado em `mr`, `main`, `preview`, `preview-destroy` e `limpeza` (esses não geram Artefato nem mexem em ambiente com decisão de processo).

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
| `flag_somente_leitura` | `true` no `flag` de leitura |

Resposta `200` (JSON):

| Campo | Significado |
|---|---|
| `feature_flags` | **estado completo do Ambiente**, `"B2=true,B3=false"` (código da Fatia → `Features:<código>`). O deploy o grava no ConfigMap `<projeto>-features` |

A Esteira recusa (`4xx`) quando: não há Entrega aberta para o Projeto e o SHA; o Ambiente está ocupado por outro Fluxo (hml, produção); o Projeto está em rollback (só o hotfix que o corrige entra); o papel do humano não permite; falta Atalho registrado; há trava de dependência (front sem a API na `main`/em produção, flag de front antes da API liberada).

## O que a Esteira dispara (trigger do projeto, `POST /projects/:id/trigger/pipeline`)

| Variável | Quando |
|---|---|
| `PIPELINE_PROCESS` | sempre: `fluxo`, `promocao`, `liberacao`, `flag`, `rollback`, `rotulo`, `preview`, `preview-destroy`, `limpeza` |
| `PIPELINE_ENV` | `qa`, `hml`, `production` |
| `ENTREGA_ID`, `FLUXO_ID` | processos do bot |
| `FLUXO_SHA` | `fluxo`: o SHA escolhido (último com pipeline verde); o `ref` é a tag `fluxo/<id>` criada para ele |
| `ARTEFATO_SHA` | `promocao`, `rotulo` |
| `ROLLBACK_SHA`, `ROLLBACK_MOTIVO` | `rollback` |
| `PIPELINE_VERSION` | `rotulo` (`X.Y.Z`) |
| `ATALHO_POR`, `ATALHO_MOTIVO` | `fluxo` direto em produção |
| `FLAG_READ_ONLY` | `flag` de leitura (`true`) |
| `PREVIEW_FATIA` | `preview`, `preview-destroy` (`b2`, minúsculo) |

O bot também cria e apaga a tag `fluxo/<id>`, cria a tag de versão `X.Y.Z` (protegida) pelo job `rotulo`, comenta, fecha, reabre e mergeia a MR, e cancela pipelines superados no `qa`.

## Fora deste documento (ainda a definir na Esteira)

`esteira-gate` (a Política de segurança como autoridade do bloqueio) e `esteira-resultado` (envio das Análises) continuam como na ADR-0008: hoje o `security-gate` decide localmente e o relatório é só artifact.
