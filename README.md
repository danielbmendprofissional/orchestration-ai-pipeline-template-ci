# template-ci

Template de CI/CD do GitLab para os projetos do **orquestracao-ai**: **.NET 10** e **Angular**, tudo em **container**, publicado em **Kubernetes** (k3s/k3d) via **GitLab Agent**, com imagens no **Container Registry do GitLab**.

Este README é o estado atual do template (não histórico). Ao mudar algo, atualize aqui. Modelo **trunk-based** (ADRs 0018 a 0025 da Esteira); versão atual `v1.0.0`.

```
ci-template (pai)                          ci-execucao (filho) — os jobs dependem do PIPELINE_PROCESS
  controlar-pipeline  ─┐                     mr/main  build ─ test ─ scans de código ─ gate   (main: + imagem efêmera)
  definir-kind        ─┼─► disparar ──►      fluxo    build ─ image(:SHA) ─ trivy ─ gate ─ deploy qa ─ smoke ─ ZAP ativo
                       │                     promocao image(resolve) ─ trivy ─ gate ─ deploy hml/prod ─ smoke ─ ZAP passivo (hml)
                                             liberacao/flag  flags (rollout restart) ─ smoke ─ ZAP passivo
                                             rollback · rotulo · preview · preview-destroy · limpeza
```

## Princípios

- **Trunk-based**: só `main`, `feature/*` e `hotfix/*`. **Ambiente não é branch**; não há `dev`, `qa`, `hml` nem tag `rcN`. Regras em [docs/pipeline-trunk-based.md](docs/pipeline-trunk-based.md).
- **Artefato único**: a imagem oficial nasce **uma vez**, no processo `fluxo` (tag = SHA do commit), e percorre qa, hml e produção **pelo digest**. O merge na `main` só roda CI (build, testes, scans e health check efêmero, sem push).
- **A Esteira decide publicar**: os processos que geram Artefato ou mexem em ambiente só rodam disparados pelo bot (trigger) e perguntam à Esteira antes (`esteira-abrir`, [contrato v2](docs/contrato-pipeline-v2.md)); sem Entrega aberta, nada é publicado (fail-closed).
- **Deploy não é Liberação**: produção sobe com todos os flags desligados; ligar é outro processo (`liberacao`/`flag`), também da Esteira.
- **Configuração por ambiente fora da imagem**: variáveis do GitLab com escopo de ambiente (deploy) e ConfigMap/Secret no cluster (app, incluindo o estado dos flags).
- **Segurança decide num lugar só**: as ferramentas só geram relatório; o `security-gate` normaliza e bloqueia.

## Como consumir

`.gitlab-ci.yml` do projeto — exemplos completos em [examples/dotnet](examples/dotnet) e [examples/angular](examples/angular):

```yaml
include:
  - project: orchestration-ai/ai-pipeline/template-ci
    file: /ci-template.yml
    ref: v1.0.0          # sempre uma tag, nunca main

variables:
  APP_TECHNOLOGY: dotnet # angular, ou "dotnet angular" (monorepo)
  # ... variáveis da tecnologia (abaixo)
```

O projeto não define `workflow:` — o template já roda só: push em `main`, `feature/*` e `hotfix/*` (CI), trigger do bot da Esteira e schedule de limpeza. Tag nunca dispara pipeline por push.

### Padrão: projeto em workspace (um repositório por tecnologia)

Padrão do orchestration-ai (mesmo desenho do próprio `orquestracao-ai`): um **grupo** por projeto no GitLab e uma **pasta comum** local com um repositório git por componente.

```
GitLab: grupo valuto/                   Local: valuto/        ← clone do valuto-workspace
  ├── valuto-workspace  regras + issues          ├── CLAUDE.md, .claude/, docs/, CONTEXT-MAP.md
  ├── valuto-api        APP_TECHNOLOGY: dotnet   ├── valuto-api/       (.git próprio)
  └── valuto-frontend   APP_TECHNOLOGY: angular  └── valuto-frontend/  (.git próprio)
```

- Cada repositório de código consome este template com **uma** tecnologia — SHA, versão, imagem e promoção independentes.
- O `<projeto>-workspace` não tem pipeline de deploy: guarda as regras do ai-base, specs/ADRs e as **issues** do projeto (labels `backend`/`frontend`). A MR de `-api`/`-frontend` vai para a `main`; `Closes <grupo>/<projeto>-workspace#N` funciona numa Fatia de um repositório só — **em Fatia `api + frontend` não use `Closes`** (o `fechar-fatia` fecha depois da última MR).
- Feature que toca API e front: a API sobe antes e precisa ser retrocompatível (expand/contract) — as duas versões convivem nos ambientes.
- O modo monorepo abaixo continua existindo pra quem quer uma versão única, mas não é o padrão.

### Variáveis — .NET

| Variável | Obrigatória | Descrição |
|---|---|---|
| `DOTNET_SOLUTION` | sim | `.sln`/`.slnx` usada no restore/build |
| `DOTNET_APPS` | sim | `nome=caminho/Projeto.csproj`, separados por espaço. O nome vira imagem (`$CI_REGISTRY_IMAGE/<nome>`) e nome do Deployment |
| `DOTNET_TESTS` | não | `.csproj` de teste, separados por espaço. Vazio = sem job de teste. JUnit no GitLab se o projeto referenciar `JunitXml.TestLogger` |
| `EF_PROJECT` / `EF_STARTUP_PROJECT` | não | Liga as migrations: gera `efbundle` (imagem `migrator`) e `migrations.sql` (artifact, pra revisão) |
| `EF_CONTEXT` | não | Nome do DbContext, se houver mais de um |
| `DOTNET_SDK_IMAGE` / `DOTNET_RUNTIME_IMAGE` | default | `mcr.microsoft.com/dotnet/sdk:10.0` / `aspnet:10.0` |

### Variáveis — Angular

| Variável | Obrigatória | Descrição |
|---|---|---|
| `ANGULAR_DIST_PATH` | sim | Saída do build, relativa ao workdir (ex: `dist/meu-app/browser`) |
| `ANGULAR_WORKDIR` | não | Subpasta do projeto Angular no repositório |
| `ANGULAR_APP_NAME` | default `web` | Nome da imagem e do Deployment |
| `BUILD_COMMAND` / `TEST_COMMAND` | `build` / vazio | Scripts do `package.json`. `TEST_COMMAND` vazio = sem job de teste |
| `PREVIEW_BUILD_COMMAND` | default `build:preview` | Script que compila o front em modo preview (sessão falsa e dados falsos, sem API) |
| `NODE_IMAGE` / `NGINX_IMAGE` | default | `node:24-alpine` / `nginxinc/nginx-unprivileged:1.31-alpine` |

O projeto **não precisa de arquivo de nginx**: o template gera a configuração e a CSP no build da imagem. Só se precisar ajustar algo cria `nginx/ajustes.conf` (na raiz de `ANGULAR_WORKDIR`, ou em `NGINX_CONF_DIR`) — veja [Nginx do Angular](#nginx-do-angular). A mesma imagem serve todo ambiente. Com `inlineCritical` ligado o Angular injeta um `onload` inline que o CSP bloqueia — desligue em `angular.json`: `"optimization": { "styles": { "inlineCritical": false } }`.

#### Nginx do Angular

O padrão (texto de cada seção) está em [common/nginx.yml](common/nginx.yml) — única fonte; este README só descreve. O log do job `image` imprime a configuração final gerada. Inclui: hardening de path traversal, headers de segurança e CSP num arquivo só (`security-headers.inc`, repetido em cada `location`), `/healthz`, `/config.json` (configuração em runtime), `/features.json` (flags do Ambiente; `{}` = tudo desligado), cache, gzip e `/csp-report`.

**Ajustes** (`nginx/ajustes.conf`) — blocos que **substituem a seção inteira** do padrão, ou **somam** (`#@extra`):

```
#@section body-size
    client_max_body_size 200M;
#@end

#@section csp-extra-img-src
    https://cdn.exemplo.com
#@end

#@extra
    location ^~ /api/ {
        proxy_pass https://backend.exemplo.com;
        include /etc/nginx/conf.d/security-headers.inc;
    }
#@end
```

Regras: fora dos blocos só comentário `#` e linha em branco; nome de seção exato; `#@extra` no máximo uma vez (entra no `server`, depois de `healthz`/`runtime-config` e antes de `spa-routing`); marcador `#@...` desconhecido, seção repetida, bloco sem `#@end` e `#@section extra` falham o job com a linha do erro.

| Seção | Onde entra | Padrão |
|---|---|---|
| `http-level` | fora do `server` | `map` do caminho cru (`$raw_path`), `log_format csp`, receptor interno do `/csp-report` (loopback:8081) |
| `server-base` | início do `server` | `listen 8080`, `root`, `index`, `server_tokens off` |
| `body-size` | `server` | `client_max_body_size 50M` |
| `hardening-uri` | `server` | 400 para null byte, `//` e `:`, `..`, codificações (`%2e`, `%5c`, overlong, `%uXXXX`) e alvos de LFI — **só no caminho**, a query não é testada |
| `hardening-locations` | `server` | 404 para ocultos, extensões de script/config, `/WEB-INF`, `/META-INF` |
| `healthz` · `runtime-config` | `server` | `/healthz`, `/config.json`, `/features.json` |
| `extra` | `server` | vazio (`#@extra`) |
| `spa-routing` · `index-cache` · `static-cache` | `server` | `try_files` no `index.html`; `index.html` sem cache; estáticos com hash `immutable` por 1 ano |
| `csp-report` | `server` | `/csp-report` (POST) registra o relatório no stdout; `favicon.ico`/`robots.txt` sem log |
| `gzip` | `server` | compressão |
| `security-headers` | `security-headers.inc` | X-Frame-Options, nosniff, Referrer-Policy, HSTS, Permissions-Policy |
| `csp` | `security-headers.inc` | CSP mínima (`script-src 'self'`, sem `unsafe-inline` em script) |
| `csp-extra-<diretiva>` | dentro da `csp` | **soma** origens à diretiva: `script-src`, `style-src`, `font-src`, `img-src`, `connect-src`, `frame-src`, `media-src`. Sem `;`, `"`, `$` nem `\` |

Substituir `hardening-uri`/`hardening-locations`/`security-headers` remove as proteções que você não repetir. Ao substituir `csp`, os `csp-extra-*` do arquivo são ignorados (o job avisa); para manter os somatórios, repita os tokens `@CSP_PROJETO_<DIRETIVA>@` e `${CSP_EXTRA_<DIRETIVA>}` do padrão.

**CSP — onde colocar uma origem nova**
- Vale em **todo ambiente** → `#@section csp-extra-<diretiva>` no `ajustes.conf` (vai na imagem).
- Muda **por ambiente** (ex.: URL da API) → variável `CSP_EXTRA_<DIRETIVA>` no ConfigMap do overlay (`CSP_EXTRA_CONNECT_SRC=https://api.qa.exemplo.com`). Os dois somam.
- **Descobrir o que falta sem quebrar a tela:** `CSP_HEADER=Content-Security-Policy-Report-Only` no ConfigMap — o navegador só reporta. Os relatórios saem como JSON no log do container (`kubectl logs deploy/web | grep csp_report`), com `violated-directive` e `blocked-uri`. Depois de ajustar os extras, volte ao valor padrão `Content-Security-Policy`.

**Cuidados**
- `add_header` num `location` descarta os do `server`: em `location` novo (no `#@extra`), repita `include /etc/nginx/conf.d/security-headers.inc;`.
- `location` com regex (`hardening-locations`, `static-cache`) ganha de `location /api/` comum; use `location ^~ /api/`.
- Em string entre aspas do nginx, `\\` vira `\` — escreva regex com um `\` só (`"\.\."`).
- TLS e redirect HTTP→HTTPS ficam no Ingress; o container só serve HTTP na 8080.

### Variáveis por ambiente (escopo de ambiente no GitLab)

GitLab → Settings → CI/CD → Variables, com **Environment scope** `qa`, `hml`, `production` (não existe `dev`):

| Variável | Descrição |
|---|---|
| `KUBE_CONTEXT` | Contexto do agent. `qa` e `hml` apontam o cluster `esteira-nao-prod`; `production` aponta o `esteira-prd-local` (Destino `local`; trocar para `aws` é trocar o contexto). Vazio = ambiente sem cluster, deploy pulado |
| `K8S_NAMESPACE` | Namespace da app (`qa`, `hml`; produção no outro cluster) |
| `APP_URL` | URL pública do ambiente — environment do GitLab, smoke-test e ZAP. Vazio = smoke/ZAP pulados |
| `SMOKE_EXTRA_URLS` | Opcional: URLs completas a mais pro smoke-test, separadas por espaço (monorepo: a API no host próprio) |

**Destinos vindos da Esteira.** Quando o `esteira-abrir` devolve `destinos` (contrato `docs/contrato-pipeline-v2.md`), `KUBE_CONTEXT`, `K8S_NAMESPACE`, `APP_URL` e `SMOKE_EXTRA_URLS` (e `HEALTH_PATH`, `K8S_OVERLAY_DIR`, `ROLLOUT_TIMEOUT`, `MIGRATION_*`) de cada Destino vêm da Esteira e valem **só no job daquele Destino**, por cima destas variáveis. Sem `destinos` na resposta (Esteira antiga, `ESTEIRA_FALLBACK=true`), nada muda: um deploy com as variáveis acima. No GitLab continuam segredos, segurança, globais e o que define o build (`APP_TECHNOLOGY`, `DOTNET_APPS`, `EF_PROJECT`...).

### Outras variáveis

| Variável | Default | Descrição |
|---|---|---|
| `RUNNER_TAG` | `self-hosted` | Tag do runner |
| `ESTEIRA_URL` | — | URL da Esteira. **Obrigatória** nos processos que publicam (fail-closed) |
| `ESTEIRA_AUDIENCE` | `esteira` | Audiência do `id_token` enviado à Esteira |
| `ESTEIRA_FALLBACK` | `false` | `true` **só** nos repositórios da própria Esteira: fora do esquema de Entrega, promoção manual na tela do GitLab, sem `esteira-abrir` |
| `K8S_OVERLAY_DIR` | `deploy/k8s/overlays` | Aplica `<dir>/<PIPELINE_ENV>` (`qa`, `hml`, `production`) |
| `MIGRATION_SECRET` / `MIGRATION_SECRET_KEY` | `<projeto>-db` / `connection` | Secret do cluster com a connection string das migrations |
| `HEALTH_PATH` | `/healthz` | Rota do smoke-test (`/healthz` = nginx do Angular; API .NET usa `/health`, convenção do ai-base) |
| `EPHEMERAL_HEALTH_PATH` | vazio | Health check efêmero do merge na `main`: se definida (ex: `/health`), o container precisa responder 2xx; vazia = só ficar de pé `EPHEMERAL_WAIT` segundos |
| `EPHEMERAL_ENV` | vazio | Variáveis a mais pro container efêmero (`-e A=1 -e B=2`) |
| `ROLLOUT_TIMEOUT` / `MIGRATION_TIMEOUT` | `5m` / `600` | Limites do deploy |
| `SECURITY_FAIL_ON` | `CRITICAL,HIGH` | Severidades que reprovam o gate |
| `OPENGREP_RULESETS` | `csharp typescript javascript html dockerfile generic` | Pacotes de regra do Opengrep |
| `PREVIEW_KUBE_CONTEXT` / `PREVIEW_DOMAIN` | — | Contexto do agent do `esteira-nao-prod` e domínio base do preview (`<fatia>.<domínio>`) |
| `PREVIEW_NAMESPACE` / `PREVIEW_TTL_DIAS` / `PREVIEW_MAX` | `preview` / `7` / `5` | Namespace, validade e máximo de previews simultâneos |
| `GITLAB_TOKEN` | — | Token do bot (escopo `api`): cria a tag `X.Y.Z` (processo `rotulo`) e limpa o registry (`limpeza`) |
| `SKIP_SECURITY` / `SKIP_DEPLOY` | `false` | Pular etapas (pipeline manual) |

### Monorepo (.NET + Angular no mesmo repositório) — alternativa ao workspace

`APP_TECHNOLOGY: "dotnet angular"` e as variáveis das duas tecnologias ([examples/monorepo](examples/monorepo)). Um SHA/versão pro repositório inteiro: build e teste de cada tecnologia em jobs próprios, todas as imagens (`DOTNET_APPS` + `migrator` + `ANGULAR_APP_NAME`) geradas e promovidas juntas, um overlay do Kustomize publica tudo. Nomes de app não podem se repetir (validado no `definir-kind`). `ANGULAR_WORKDIR` aponta a pasta do front — o `nginx/` fica dentro dela. Versionamento independente por componente não existe: o fluxo é por repositório.

## Imagem

Um job, cinco modos (decididos pelo `PIPELINE_PROCESS`):

| Processo | Modo | O que acontece |
|---|---|---|
| `main` | `efemera` | `docker build` local + sobe o container e confere que ficou de pé. **Sem push**: nada vai pro registry |
| `fluxo` | `build` | `docker build` + push `:<SHA>` — o Artefato oficial |
| `promocao`, `rollback` | `resolve` | confirma que `:<SHA>` existe e pega o digest |
| `rotulo` | `rotulo` | `:<SHA>` ganha também `:X.Y.Z` (sem "v") e o bot cria a tag git no mesmo commit |
| `preview` | `preview` | build do front em modo preview + push `:preview-<fatia>-<sha7>` (descartável) |

Sempre exporta `IMAGE_REFS` (`nome=repo@sha256:...`) — deploy e scan de imagem trabalham por digest. Dockerfile: se o projeto tiver `docker/<nome>.Dockerfile`, usa; senão gera um padrão (aspnet / runtime-deps pro migrator / nginx-unprivileged), não-root, porta 8080.

## Deploy (Kubernetes)

Roda em `fluxo` (qa, ou produção com Atalho), `promocao` (hml, produção) e `rollback`. A aprovação humana é da Esteira, antes do disparo: **não há `when: manual`**.

**Por Destino.** O job `gerar-deploy` escreve um pipeline filho com `deploy-<destino>` + `smoke-<destino>` para cada Destino devolvido pela Esteira, em sequência por `ordem` (o 1º é canário: o próximo só começa se o deploy e o smoke do anterior passarem). O job `deploy` o dispara com `strategy: depend`. Os passos abaixo valem para cada Destino. O ZAP roda uma vez, contra o 1º Destino. Detalhes: `deploy/destinos.yml`. Teste do gerador: `sh tools/tests/destinos/run.sh`.

0. **Flags**: o estado dos flags do Ambiente (`FLAGS_ESTADO`, devolvido pela Esteira) vira o ConfigMap `<projeto>-features` (`Features__<Fatia>=true|false` e `APP_FEATURES_JSON`). Os Deployments o leem com `envFrom ... optional: true`; flag ausente = desligado.
1. **Migrations** (se `EF_PROJECT`; nunca no rollback): Job no cluster rodando o `efbundle` com a connection string do Secret. Falhou → app não é atualizada.
2. **Kustomize**: `kustomize edit set image <app>=<repo>@<digest>` no overlay do ambiente, `kubectl apply -k`.
3. **Rollout**: `rollout status` de cada Deployment; falhou → `rollout undo` e pipeline vermelha.

Nos manifests, a imagem é só o nome da app (`image: api`) e o Deployment tem o mesmo nome. Mudar só os flags (processos `flag` e `liberacao`) atualiza o ConfigMap e **reinicia os pods** (sem build). **Banco é só pra frente**: rollback volta a imagem, não o schema (migrations expand/contract).

## Segurança

| Ferramenta | Job | Quando | Cobre |
|---|---|---|---|
| Trivy (fs) | `security-trivy-fs` | `mr`, `main` | SCA — NuGet/npm |
| Opengrep | `security-opengrep` | `mr`, `main` | SAST (regras do pacote + `.opengrep/` do projeto) |
| Checkov | `security-checkov` | `mr`, `main` | IaC — Dockerfile, Kubernetes, Kustomize |
| BetterLeaks | `security-betterleaks` | `mr`, `main` | Segredos no código |
| Trivy (image) | `security-trivy-image` | `fluxo`, `promocao` | CVEs da imagem (rescan a cada promoção) |
| ZAP | `dast-zap` + `dast-gate` | pós-deploy | DAST **ativo** no qa, **passivo** no hml e em produção (depois da Liberação); nenhum no review |

**Gate** (`security-gate`, imagem `tools/security-scanner`, comando `aggregate`): achado em `SECURITY_FAIL_ON` **só avisa na `mr`** (job laranja), **bloqueia na `main`, no `fluxo` e na `promocao`** (salvo Exceção aprovada na Esteira; o Atalho não pula o gate). O rollback nunca é barrado. Relatório consolidado JSON + PDF como artifact. O DAST roda depois do deploy: não impede aquele deploy, deixa a pipeline vermelha antes da próxima promoção; **em produção só alerta** (job laranja).

- **Falso positivo**: `.security-ignore` na raiz do projeto ([exemplo](examples/.security-ignore)) — `ruleId` ou `ferramenta:ruleId`, sempre com motivo. Continua no relatório, não conta pro bloqueio. No Opengrep o ruleId vem com o caminho (`opt.opengrep-rules.csharp.lang.security.sqli.csharp-sqli`) — copie do log do gate.
- **Checkov sem API key não informa severidade**: os achados entram como `UNKNOWN` e não bloqueiam — são informativos.
- **Severidade normalizada**: `ERROR` do Opengrep conta como HIGH; segredo do BetterLeaks é sempre HIGH.
- **Imagem do ZAP**: `zaproxy/zap-stable:2.17.0`, fixada por versão (`ZAP_IMAGE`); pinar também o digest ao publicar uma versão do template.

Scan local, fora da esteira (mesmas ferramentas e versões, via Docker), a partir da raiz deste repo:

```
dotnet run --project tools/security-scanner/src/SecurityScanner.Cli -- scan --target-path C:\caminho\projeto --export json,pdf
```

## Gate de code review (opt-in)

Com `REVIEW_GATE_ENABLED: "true"` no projeto, push em `feature/*` e `hotfix/*` roda o stage `review`: `verify-code-review` exige `.code-review-ok.json` na raiz com `"commit"` igual ao sha do push, ou ao pai dele quando o push só adiciona a prova (prova do `/code-review` local — nenhuma IA roda no CI) e, se bater, `abrir-mr` abre a MR `feature/* → main`. Se a Esteira fechou a MR pela reprovação, `abrir-mr` **reabre a mesma** (a branch nunca é apagada ao fechar). Precisa de `GITLAB_TOKEN` (project access token, escopo `api`, mascarado) — o `CI_JOB_TOKEN` não cria MR.

## Fechar a fatia no merge (opt-in)

Com `FECHAR_FATIA_ENABLED: "true"`, o push na `main` (o merge de uma MR, feito pelo bot) roda o job `fechar-fatia` (`review/fechar-fatia.yml`, nenhuma IA): acha o código da fatia na MR mergeada (branch `feature/b2-…` ou título `B2 — …`), espera todas as MRs da fatia nos repositórios de `SLICE_REPOS` estarem mergeadas (numa Fatia `api + frontend`, a última) e então comenta na issue-mãe, fecha as filhas e a mãe e tira o label `em-execucao`. Variáveis do projeto: `WORKSPACE_PROJECT` (caminho do projeto das issues) e `SLICE_REPOS` (repositórios de código, separados por espaço). O `GITLAB_TOKEN` precisa enxergar **todos** esses projetos — use um *group access token* (escopo `api`, Developer) mascarado no grupo. O job é `allow_failure`: se falhar, o `/implement-task` seguinte fecha a fatia. A destruição do preview é do processo `preview-destroy`, disparado pela Esteira no merge ou no fechamento da MR.

## Preview estático e limpeza

O processo `preview` (botão "Abrir review" da Esteira) compila o front em modo preview e publica um nginx mínimo no namespace `preview` do `esteira-nao-prod`, com endereço por Fatia (`<fatia>.<PREVIEW_DOMAIN>`), validade de 7 dias e no máximo 5 simultâneos. O GitLab não destrói sozinho: `preview-destroy` (merge ou MR fechada) e o schedule diário `limpeza` (previews vencidos e tags `preview-*` do registry) são scripts deste template. **Crie um schedule diário** no projeto com a variável `PIPELINE_PROCESS=limpeza`.

## Setup único

1. **Runner self-hosted** (Docker executor, **`privileged = true`** — o job de imagem usa `docker:dind`), tag `self-hosted`, sem "run untagged jobs". Roda na **mesma máquina dos clusters**, enxerga o k3d e não gasta minuto do gitlab.com.
2. **GitLab Agent** por cluster — `esteira-nao-prod` e `esteira-prd-local` (`.gitlab/agents/<nome>/config.yaml` no repo do agent) com `ci_access` liberando os projetos — é o que injeta o `KUBE_CONTEXT`. Passo a passo e NetworkPolicy: `ai-ops/docs-human/infra/kubernetes-local.md`.
3. **Pull de imagem no cluster**: deploy token do projeto (`read_registry`) → `kubectl create secret docker-registry gitlab-registry ...` em cada namespace (os exemplos usam `imagePullSecrets: gitlab-registry`).
4. **Secret do banco** por namespace: `kubectl create secret generic <projeto>-db --from-literal=connection=...` (migrations e app usam o mesmo).
5. **Acesso às imagens do template** (`security-scanner`, `opengrep`): em template-ci → Settings → CI/CD → Job token permissions, liberar os projetos consumidores (ou o namespace inteiro) — ou deixar o projeto template-ci público.
6. **Bot da Esteira**: token com escopo para disparar pipelines (trigger), criar e apagar a tag `fluxo/<id>`, criar a tag de versão `X.Y.Z` (protegida), e comentar, fechar, reabrir e mergear MR. `main` protegida com merge só do bot (menos nos repositórios da própria Esteira).

## Publicar uma versão do template

1. Trocar a versão em **todas** as referências: `ref: vX.Y.Z` nos `include`, `TEMPLATE_REF` no `ci-execucao.yml` e o default de `SECURITY_SCANNER_IMAGE`/`OPENGREP_IMAGE` (`grep -rn "v1.0.0" --include=*.yml .`).
2. Commit em `main`, tag `vX.Y.Z` (o template mantém o "v"; o "sem v" é das versões das **aplicações**), push da tag.
3. O pipeline do próprio repo (`.gitlab-ci.yml`) confere que as referências batem com a tag e publica `security-scanner` e `opengrep` no registry.
4. Projetos atualizam o `ref` quando decidirem. A `v1.0.0` só existe depois de a tag ser criada.

## Estrutura

```
ci-template.yml / ci-execucao.yml   pai e filho
common/        controlar-pipeline (decide o processo, autoriza com a Esteira + definir-kind), rules, nginx (padrão do front em seções)
review/        gate de code review em feature/* e hotfix/* e fechamento da fatia no merge na main (opt-in)
build/ test/   .NET e Angular (+ build do preview)
image/         efemera/build/resolve/rotulo/preview no registry
security/      trivy, opengrep, checkov, betterleaks, gate, zap (ativo e passivo)
deploy/        kubernetes (flags + migrations + kustomize + rollout), flags (liga/desliga/lê), preview (+ limpeza)
verify/        smoke-test (só leitura)
tools/         security-scanner (CLI .NET: scan local + aggregate/gate) e opengrep (imagem)
examples/      consumo .NET, Angular e monorepo, nginx, kustomize, .security-ignore
docs/          pipeline trunk-based e contrato v2 com a Esteira
```

## Pendências

1. **Servidor do contrato v2** na `esteira-api`: o template já implementa o cliente (`esteira-abrir`), falta o endpoint (specs `E*` da Esteira). Enquanto isso, os repositórios da própria Esteira usam `ESTEIRA_FALLBACK=true`.
2. **report-api / `esteira-gate` / `esteira-resultado`**: o gate já gera `consolidated.json`; falta o envio das Análises à Esteira (ADR-0008).
3. **Primeiro teste ponta a ponta no GitLab real**: o controlador e os scripts foram validados localmente (sintaxe YAML, `bash -n` e o controlador contra ambientes simulados); o encadeamento de pipelines (trigger, ref `fluxo/<id>`, dotenv entre jobs, `id_token`, variáveis com escopo de ambiente, agent), o health check efêmero e o preview ainda não rodaram no gitlab.com.
4. **ZAP contra k3d local**: o runner precisa resolver a `APP_URL` do ambiente (DNS/hosts do container do runner). O ZAP roda no runner, fora do cluster, e alcança só o que a `APP_URL` aponta; a NetworkPolicy (`ai-ops`, `manifests/networkpolicy-isolamento.yaml`) isola os namespaces entre si e não faz parte do alcance do ZAP.
5. **Digest do ZAP** (`ZAP_IMAGE`): pinar ao publicar a v1.0.0.
