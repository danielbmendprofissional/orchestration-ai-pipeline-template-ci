# Pipeline trunk-based: processos, ordem e regras

> **v1.0.0:** todos os processos abaixo existem, menos o `hml`, que descreve o desenho completo. Na tela do GitLab
> aparecem só `fluxo`, `promocao`, `rollback`, `flag`, `preview` e `preview-destroy`; `liberacao` e `rotulo` são da Esteira.

Substitui `fluxo-de-tags.md` (modelo antigo `dev → qa → hml → main` com tags `vX.Y.Z-rcN`, que **não existe mais**).
Decisões de origem: ADRs 0018 a 0025 da Esteira (`ai-pipeline/esteira/docs/adr/`).

## Em uma frase

Só existem `main`, `feature/*` e `hotfix/*`. **Ambiente não é branch.** O Artefato (a imagem) nasce **uma vez**, na pipeline de um Fluxo aberto pela Esteira, é identificado pelo **SHA** do commit e percorre qa, hml e produção por digest. O merge na `main` só roda CI.

## Quem dispara o quê

| Origem | Processo | Quem decide |
|---|---|---|
| push em `feature/*`, `hotfix/*` | `mr` | ninguém: é CI |
| push na `main` (merge feito pelo bot) | `main` | ninguém: é CI |
| trigger do bot da Esteira | `fluxo`, `promocao`, `liberacao`, `flag`, `rollback`, `rotulo`, `preview`, `preview-destroy` | a Esteira, depois da aprovação humana registrada nela |
| tela do GitLab (`web`/`api`) | só com `ESTEIRA_FALLBACK=true` (repositórios da própria Esteira), na `main`; publica o commit escolhido (`fluxo`), sem variável obrigatória | você, manual |

**Disparo manual na tela do GitLab não publica** em nenhum outro repositório (fail-closed). Push de tag nunca dispara pipeline: a tag `fluxo/<id>` (ref temporária do Fluxo) e a tag de versão `X.Y.Z` (sem "v") são criadas pelo bot.

## O que cada processo faz

| Processo | Jobs | Efeito |
|---|---|---|
| `mr` | build, testes, scans de código, gate (**só avisa**) | a MR já nasce testada; nada é publicado |
| `main` | build, testes, scans de código, gate (**bloqueia**), sem imagem | sem push no registry, sem deploy, sem Artefato oficial. `main` vermelha = a Esteira não abre Entrega. Conteúdo idêntico ao já aprovado na branch (gate limpo) não é reprocessado: só registra o commit |
| `fluxo` | build, imagem (`:SHA`), trivy da imagem, gate, deploy, smoke, ZAP **ativo** (qa), gate do DAST | Artefato oficial + deploy no `qa`. Com Atalho (hotfix, ordem superior) vai direto a produção |
| `promocao` | imagem (resolve), trivy, gate, deploy, smoke, ZAP **passivo** (hml) | o **mesmo** Artefato, por digest, em hml ou produção. Produção sobe com **todos os flags desligados** |
| `liberacao` | flag, smoke (só leitura), ZAP passivo | liga os flags das Fatias escolhidas em produção, uma vez para o conjunto |
| `flag` | flag | altera o estado dos flags de um Ambiente; sem smoke nem ZAP |
| `rollback` | imagem (resolve), deploy, smoke | redeploy do SHA anterior **só no Ambiente afetado**; sem migrations, sem gate de segurança |
| `rotulo` | imagem | refaz o rótulo que falhou na produção: `:SHA` ganha `:X.Y.Z` (mesmo digest) e nasce a tag git `X.Y.Z` |
| `preview` | build do front em modo preview, imagem, deploy | nginx mínimo no namespace `preview` do cluster `esteira-nao-prod`, sem API nem banco |
| previews vencidos (7 dias) | — | saem no próximo `preview` ou `preview-destroy`; as tags `preview-*`, pela política de limpeza do registry |
| `preview-destroy` | destroy | apaga o preview (e o `review-<fatia>` se existir) no merge ou MR fechada |

## Regras

- **SHA do Fluxo.** A Esteira escolhe o último SHA da `main` com pipeline verde, cria a tag `fluxo/<id>` apontando para ele e dispara o pipeline nela. O controlador confere `CI_COMMIT_SHA == FLUXO_SHA`: se a `main` andou, o pipeline **nunca** usa outro código.
- **Sem Entrega, sem Artefato.** Os processos do bot chamam o `esteira-abrir` (contrato v2, [contrato-pipeline-v2.md](contrato-pipeline-v2.md)); sem Entrega aberta para o Projeto e o SHA, ele recusa e o pipeline falha.
- **Estado dos flags é do Ambiente**, não da imagem. A Esteira devolve o estado no `esteira-abrir`; o deploy grava `features.env` no overlay e o kustomize gera o ConfigMap `<app>-features` (`Features__<Fatia>` para o .NET; `APP_FEATURES_JSON` para o `/features.json` do front). Mudou o valor, o nome muda e **os Pods são trocados**. Flag ausente conta como desligado, no código.
- **Atalho** (`fluxo` com `PIPELINE_ENV=production`): exige `ATALHO_POR` e `ATALHO_MOTIVO`. Pula qa e hml, **não** pula o gate de segurança.
- **Ocupação por Projeto** (decisão da Esteira): `qa` sem fila (Artefato novo supera o anterior; a Esteira cancela o pipeline antigo, e `smoke`/`ZAP` são `interruptible`); `hml` e produção um por vez. O `resource_group` `deploy-<ambiente>` impede dois deploys (ou um deploy e um flag) simultâneos no mesmo Ambiente.
- **Banco só pra frente.** Migrations `expand` com a feature; o `contract` nunca no mesmo deploy da feature. Rollback não roda migrations nem desfaz o schema, e um `contract` invalida o rollback para versões anteriores a ele (a Esteira avisa ou bloqueia).
- **Artefato único.** O build do merge na `main` NÃO é o Artefato: a imagem oficial é reconstruída no `fluxo`, sobre o SHA registrado (lockfiles e imagem base fixada por digest reduzem a diferença). O que importa é o mesmo Artefato percorrer qa, hml e produção.
- **Versão `X.Y.Z`, sem "v"**, só nasce na confirmação em produção (Esteira); o rótulo sai na própria pipeline de produção; o processo `rotulo` só refaz o que falhou.
- **Repositórios da própria Esteira** (`ESTEIRA_FALLBACK=true`) ficam fora do esquema: sem `esteira-abrir`, promoção manual na tela do GitLab, flags por variável `FEATURE_FLAGS`.

## DAST

O escopo é escolhido por projeto: **completo**, **superficial** ou **desligado**. Em aplicação gerenciada a escolha fica na Esteira (aba DAST, por Aprovador técnico ou MOR; o padrão é superficial) e chega na resposta do `esteira-abrir`. Fora dela, é a variável `DAST_SCAN` (padrão `desligado`).

| Onde | `ZAP_MODE` | Efeito |
|---|---|---|
| `qa`, completo | `active` | scan ativo (com login, se configurado). Bloqueia crítica e alta, salvo Exceção |
| `qa`, superficial | `passive` | `zap-baseline`. Mesma regra |
| `hml` | `passive` | `zap-baseline`. Mesma regra |
| produção (depois da Liberação) | `passive` | só **alerta** (job laranja): vira desligar o flag, hotfix ou nova Fatia; nunca reverte sozinho |
| review, main, rollback | `none` | nenhum |

O agente `security` só lê o relatório (`zap.json`, `dast-report/`); quem bloqueia é a Política de segurança da Esteira.
