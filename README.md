# template-ci

Template de CI/CD do GitLab para os projetos do **orquestracao-ai**: **.NET 10** e **Angular**, tudo em **container**, publicado em **Kubernetes** (k3s/k3d) por **GitOps com Argo CD**, com imagens no **Container Registry do GitLab**.

Este README é o estado atual do template (não histórico). Ao mudar algo, atualize aqui. Modelo **trunk-based** (ADRs 0018 a 0025 da Esteira); versão atual `v1.0.0`.

**Como funciona na v1.0.0.** O CI roda em **runners do cluster, sem `privileged`**: a imagem é construída pelo **BuildKit rootless** (sem Docker), e o deploy **não usa mais `kubectl`**: o job grava o digest no repositório de deploy e o **Argo CD** aplica. O que dependia de Docker ou de `kubectl` ficou fora da versão: veja [Fora desta versão](#fora-desta-versão).

```
ci-template (pai)                          ci-execucao (filho) — os jobs dependem do PIPELINE_PROCESS
  controlar-pipeline  ─┐                     mr/main  build ─ test ─ scans de código ─ gate
                       ├─► disparar ──►      fluxo    build ─ image(BuildKit, :SHA) ─ trivy ─ gate ─ deploy (git + Argo) ─ smoke ─ ZAP ativo (opcional)
                                             promocao deploy (digest do qa → production) ─ smoke
                                             rollback deploy (digest anterior) ─ smoke
                                             flag     deploy (só os flags) ─ smoke
                                             liberacao deploy (flags em production) ─ smoke ─ ZAP passivo (opcional)
                                             rotulo   crane tag X.Y.Z ─ tag git e release
                                             preview  build do front ─ image ─ pasta no repo de deploy + Argo
                                             preview-destroy  apaga a pasta
```

## Princípios

- **Trunk-based**: só `main`, `feature/*` e `hotfix/*`. **Ambiente não é branch**; não há `dev`, `qa`, `hml` nem tag `rcN`. Regras em [docs/pipeline-trunk-based.md](docs/pipeline-trunk-based.md).
- **Artefato único**: a imagem oficial nasce **uma vez**, no processo `fluxo` (tag = SHA do commit), e é identificada **pelo digest**. O merge na `main` só roda CI (build, testes e scans, sem imagem), e nem isso quando o conteúdo já foi aprovado na branch.
- **A Esteira decide publicar**: o processo que gera Artefato ou mexe em ambiente só roda disparado pelo bot (trigger) e pergunta à Esteira antes (`esteira-abrir`, [contrato v2](docs/contrato-pipeline-v2.md)); sem Entrega aberta, nada é publicado (fail-closed).
- **Quem aplica no cluster é o Argo CD**: o CI só escreve no Git (o digest, no overlay do repo de deploy) e espera o Argo. Nenhum job fala com a API do Kubernetes.
- **Sem privilégio no CI**: nenhum job usa `privileged` nem Docker-in-Docker. Os jobs rodam como UID 1000, sem `apk add` (as ferramentas vêm na imagem do job). Só o build da imagem roda num runner próprio, com a exceção de segurança que o BuildKit rootless exige.
- **Configuração por ambiente fora da imagem**: variáveis do GitLab com escopo de ambiente (deploy) e ConfigMap/Secret no cluster (app).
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
| `EF_PROJECT` / `EF_STARTUP_PROJECT` / `EF_CONTEXT` | não | Com `EF_PROJECT`, o CI constrói a imagem `migrator`; no repo de deploy, um Job `PreSync` do Argo aplica as migrations antes da app (`EF_CONTEXT` se houver mais de um `DbContext`) |
| `EF_CONTEXT` | não | Nome do DbContext, se houver mais de um |
| `DOTNET_SDK_IMAGE` / `DOTNET_RUNTIME_IMAGE` | default | `mcr.microsoft.com/dotnet/sdk:10.0` / `aspnet:10.0` |

### Variáveis — Angular

| Variável | Obrigatória | Descrição |
|---|---|---|
| `ANGULAR_DIST_PATH` | sim | Saída do build, relativa ao workdir (ex: `dist/meu-app/browser`) |
| `ANGULAR_WORKDIR` | não | Subpasta do projeto Angular no repositório |
| `ANGULAR_APP_NAME` | default `web` | Nome da imagem e do Deployment |
| `BUILD_COMMAND` / `TEST_COMMAND` | `build` / vazio | Scripts do `package.json`. `TEST_COMMAND` vazio = sem job de teste |
| `NODE_IMAGE` / `NGINX_IMAGE` | default | `node:24-alpine` / `nginxinc/nginx-unprivileged:1.31-alpine-slim`, com `apk upgrade` no build |

O projeto **não precisa de arquivo de nginx**: o template gera a configuração e a CSP no build da imagem. Só se precisar ajustar algo cria `nginx/ajustes.conf` (na raiz de `ANGULAR_WORKDIR`, ou em `NGINX_CONF_DIR`) — veja [Nginx do Angular](#nginx-do-angular). A mesma imagem serve todo ambiente. Com `inlineCritical` ligado o Angular injeta um `onload` inline que o CSP bloqueia — desligue em `angular.json`: `"optimization": { "styles": { "inlineCritical": false } }`.

#### Nginx do Angular

O padrão (texto de cada seção) está em [common/nginx.yml](common/nginx.yml) — única fonte; este README só descreve. O log do job `build-image` imprime a configuração final gerada. Inclui: hardening de path traversal, headers de segurança e CSP num arquivo só (`security-headers.inc`, repetido em cada `location`), `/healthz`, `/config.json` (configuração em runtime), `/features.json` (flags: o ConfigMap do Ambiente vence; sem ele, o `features.json` do build; sem os dois, `{}`), cache, gzip e `/csp-report`.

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

### Variáveis do deploy (GitOps)

**No grupo** (GitLab → Settings → CI/CD → Variables), valem para todos os projetos:

| Variável | Descrição |
|---|---|
| `ARGOCD_SERVER` | Host do Argo CD, sem `https://` (ex: `argocd-server.argocd.svc`) |
| `ARGOCD_OIDC_CONNECTOR` | Id do conector do GitLab no `dex.config` do Argo (padrão `gitlab-ci`). Não há token: o job troca o próprio `id_token` por um token curto |

**No projeto**, com **Environment scope** `qa` ou `production` (não existe `dev`; `hml` fica para a próxima versão):

| Variável | Descrição |
|---|---|
| `ARGOCD_APP` | Opcional. Por convenção é `<domínio>-<app>-<ambiente>` (domínio = grupo do GitLab; app = projeto sem o prefixo). Quem foge declara `APP_NAME` |
| `DEPLOY_OVERLAY_DIR` | Pasta, no repo de deploy, com uma subpasta por ambiente (ex: `apps/esteira/api/overlays` → o deploy de `qa` mexe em `apps/esteira/api/overlays/qa`) |
| `APP_URL` | Opcional. Sem ela, o deploy usa o host do Ingress do overlay e o passa ao smoke e ao ZAP |
| `DAST_SCAN` | `completo`, `superficial` ou `desligado` (padrão `desligado`). Completo e superficial diferem só no qa; hml e produção são sempre superficiais. Em aplicação gerenciada quem decide é a Esteira, por projeto |
| `OPENAPI_PATH` | Projeto de API (ex: `/openapi/v1.json`): no qa o ZAP faz o scan de API guiado pelo documento. O passivo (produção) não o usa |
| `INGRESS_CONNECT_TO` | Grupo, só em cluster local: `traefik.kube-system.svc:443`. O `curl` do smoke e o do `esteira-abrir` conectam aí |
| `INGRESS_CA_CERT` | Grupo, só com autoridade local: certificado público da CA em base64 (Variable, Masked and hidden) |
| `ZAP_LOGIN_PATH`, `ZAP_SESSION_CHECK_PATH`, `ZAP_SESSION_COOKIE` | Scan ativo com login: caminho que leva à tela de login, caminho que responde 401 sem sessão e nome do cookie. `ZAP_APP_URL` quando o login é em outro endereço |
| `ZAP_USER`, `ZAP_PASSWORD` | Projeto, senha mascarada: usuário só do scan, **sem papel** (o scan ativo escreve o que o usuário puder) |
| `INGRESS_PORTA_PUBLICA` | Grupo, só quando o Ingress é aberto de fora por outra porta (aqui, `8444`). Muda só o link do ambiente no GitLab; smoke e ZAP seguem pela `APP_URL` |
| `SMOKE_EXTRA_URLS` | Opcional: URLs completas a mais pro smoke-test, separadas por espaço (monorepo: a API no host próprio) |

**Destinos vindos da Esteira.** Quando o `esteira-abrir` devolve `destinos` (contrato `docs/contrato-pipeline-v2.md`), `ARGOCD_APP`, `DEPLOY_OVERLAY_DIR`, `DEPLOY_REPO`, `DEPLOY_BRANCH`, `ARGOCD_TIMEOUT`, `APP_URL`, `SMOKE_EXTRA_URLS` e `HEALTH_PATH` de cada Destino vêm da Esteira e valem **só no job daquele Destino**, por cima destas variáveis. Sem `destinos` na resposta (Esteira antiga, `ESTEIRA_FALLBACK=true`), nada muda: um deploy com as variáveis acima. No GitLab continuam segredos, segurança, globais e o que define o build (`APP_TECHNOLOGY`, `DOTNET_APPS`...).

### Outras variáveis

| Variável | Default | Descrição |
|---|---|---|
| `RUNNER_TAG` | `k8s-linux` | Tag do runner geral do cluster (todos os jobs, menos o build da imagem) |
| `BUILD_RUNNER_TAG` | `k8s-build` | Tag do runner só de build (BuildKit rootless, único com seccomp Unconfined) |
| `ESTEIRA_URL` | — | URL da Esteira. **Obrigatória** no processo que publica (fail-closed) |
| `ESTEIRA_AUDIENCE` | `esteira` | Audiência do `id_token` enviado à Esteira |
| `ESTEIRA_FALLBACK` | `false` | `true` **só** nos repositórios da própria Esteira: fora do esquema de Entrega, sem `esteira-abrir`. No disparo manual (Run pipeline na `main`) não é preciso informar nenhuma variável: o template publica o commit escolhido |
| `DEPLOY_REPO` | `orchestration-ai/ai-pipeline/deploy-apps` | Caminho do repositório de deploy (o que o Argo observa) |
| `DEPLOY_REPO_URL` | vazio | URL completa do repo de deploy; vazia = `https://gitlab-ci-token:<job token>@<servidor>/<DEPLOY_REPO>.git` |
| `DEPLOY_BRANCH` | `main` | Branch do repo de deploy que o Argo observa |
| `ARGOCD_TIMEOUT` | `300` | Segundos de espera pelo Argo (`Synced` e `Healthy`) |
| `ARGOCD_INSECURE` | `true` | `true` enquanto o `argocd-server` usar certificado autoassinado (usa `-k` e `--insecure`) |
| `HEALTH_PATH` | `/healthz` | Rota do smoke-test (`/healthz` = nginx do Angular; API .NET usa `/health`, convenção do ai-base) |
| `SECURITY_FAIL_ON` | `CRITICAL,HIGH` | Severidades que reprovam o gate |
| `OPENGREP_RULESETS` | `csharp typescript javascript html dockerfile generic` | Pacotes de regra do Opengrep |
| `GITLAB_TOKEN` | — | Token do bot (escopo `api`): abre a MR do gate de review e fecha a fatia |
| `SKIP_SECURITY` / `SKIP_DEPLOY` | `false` | Pular etapas (pipeline manual) |

### Monorepo (.NET + Angular no mesmo repositório) — alternativa ao workspace

`APP_TECHNOLOGY: "dotnet angular"` e as variáveis das duas tecnologias ([examples/monorepo](examples/monorepo)). Um SHA/versão pro repositório inteiro: build e teste de cada tecnologia em jobs próprios, todas as imagens (`DOTNET_APPS` + `migrator` + `ANGULAR_APP_NAME`) geradas e promovidas juntas, um overlay do Kustomize publica tudo. Nomes de app não podem se repetir (validado no `definir-kind`). `ANGULAR_WORKDIR` aponta a pasta do front — o `nginx/` fica dentro dela. Versionamento independente por componente não existe: o fluxo é por repositório.

## Imagem

Um job (`image`), que roda no runner de build (`BUILD_RUNNER_TAG`, `k8s-build`) com `moby/buildkit:v0.35.2-rootless` e `buildctl-daemonless.sh`, **sem Docker e sem `privileged`**. Um modo só nesta versão:

| Processo | Modo | O que acontece |
|---|---|---|
| `fluxo` | `build` | build (BuildKit) + push `:<SHA>` — o Artefato oficial |

O digest de cada imagem vem do `--metadata-file` do `buildctl` (`containerimage.digest`). O job sempre exporta `IMAGE_REFS` (`nome=repo@sha256:...`) — deploy e scan de imagem trabalham por digest. Dockerfile: se o projeto tiver `docker/<nome>.Dockerfile`, usa; senão gera um padrão (aspnet / nginx-unprivileged), não-root, porta 8080. O contexto do build é a raiz do repositório, com o `publish/` do job de build.

O job roda como **UID 1000** (não-root): não dá para `apk add`. O BuildKit rootless exige seccomp `Unconfined` e `SETUID`/`SETGID` no container, e isso só existe no runner `k8s-build` (o runner geral não tem). O porquê e os testes estão nas anotações da plataforma (BuildKit rootless num namespace só para build).

## Deploy (GitOps com Argo CD)

Roda em `fluxo` (qa, ou produção com Atalho), `promocao` e `rollback`. A aprovação humana é da Esteira, antes do disparo: **não há `when: manual`**.

**Por Destino.** O job `gerar-deploy` escreve um pipeline filho com `deploy-<destino>` + `smoke-<destino>` para cada Destino devolvido pela Esteira, em sequência por `ordem` (o 1º é canário: o próximo só começa se o deploy e o smoke do anterior passarem). O job `deploy` o dispara com `strategy: depend`. Os passos abaixo valem para cada Destino. O ZAP roda uma vez, contra o 1º Destino. Detalhes: `deploy/destinos.yml`. Teste do gerador: `sh tools/tests/destinos/run.sh`.

1. **Clone** do repositório de deploy (`DEPLOY_REPO`, branch `DEPLOY_BRANCH`) com o **job token** do próprio job.
2. **Kustomize**: `kustomize edit set image <app>=<repo>@<digest>` no overlay `<DEPLOY_OVERLAY_DIR>/<ambiente>`.
3. **Commit e push** na branch do deploy (até 3 tentativas, com `pull --rebase`). Se o overlay já aponta para esse digest, não faz commit.
4. **Argo CD**: baixa o CLI do próprio servidor, faz `app get --refresh` e `app wait --sync --health` (login com o `id_token` do job, só leitura; sem token guardado).
5. **Confere** que a revisão sincronizada contém o commit do job.

Nos manifests do repo de deploy, a imagem é só o nome da app (`image: api`) e o Deployment tem o mesmo nome. **Voltar versão** = reverter o commit no repo de deploy (o Argo aplica). O job não faz rollout nem rollback por `kubectl`. **Banco é só pra frente** (migrations expand/contract).

Pré-requisitos fora do template: o job token do projeto precisa de escrita no repo de deploy (allowlist + permissão adicional no projeto `deploy`), e a NetworkPolicy do runner precisa liberar o `argocd-server`.

### Promoção e rollback

Não há build: o digest sai do histórico do repositório de deploy, que registra o que já rodou.

- **`promocao`**: copia para o ambiente o digest que está no qa. `ARTEFATO_SHA` (opcional) escolhe um commit que o qa já recebeu.
- **`rollback`**: volta para o conjunto de imagens anterior do ambiente (padrão `production`; para o qa, `PIPELINE_ENV=qa`). `ROLLBACK_SHA` (opcional) escolhe qual. Dois rollbacks em pipelines diferentes alternam entre as duas últimas versões.

Nos repositórios da própria Esteira: **New pipeline** → `PIPELINE_PROCESS`.

**Nomes por convenção** (nenhuma variável): o domínio é o grupo do GitLab e a app é o nome do projeto sem o prefixo `<domínio>-`. Disso saem a Application `<domínio>-<app>-<ambiente>` e a pasta `apps/<domínio>/<app>/overlays`. Projeto que foge do padrão declara só `APP_NAME`.

## Retry

| Camada | O que repete | Onde |
|---|---|---|
| Imagem do Pod | download que falhou, até 3 vezes ([pull policy](https://docs.gitlab.com/runner/executors/kubernetes/#set-a-pull-policy)) | `pull_policy` no config dos runners (repo `deploy`) |
| Etapas do job | clone, artifacts e cache, até 3 vezes ([stages attempts](https://docs.gitlab.com/ci/runners/configure_runners/#job-stages-attempts)) | variáveis `*_ATTEMPTS` no `ci-template.yml` |
| Job inteiro | até 2 vezes, só falha de runner, rede ou API ([retry](https://docs.gitlab.com/ci/yaml/#retry)) | `default:retry` nos pipelines |

Erro de script, teste ou gate **não** repete. O `default` não passa para pipeline filho, por isso o bloco aparece em cada um. Deploy repetido depois do commit não recalcula a imagem (senão o rollback se desfaria): só espera o Argo.

## Segurança

| Ferramenta | Job | Quando | Cobre |
|---|---|---|---|
| Trivy (fs) | `security-trivy-fs` | `mr`, `main`; `fluxo` na gerenciada | SCA — NuGet/npm |
| Opengrep | `security-opengrep` | `mr`, `main`; `fluxo` na gerenciada | SAST (regras do pacote + `.opengrep/` do projeto) |
| Checkov | `security-checkov` | `mr`, `main`; `fluxo` na gerenciada | IaC: Dockerfiles (no `fluxo`, também os gerados pelo template) e os manifestos do `deploy-apps` montados com kustomize (no `fluxo`; na Esteira, na `main`) |
| BetterLeaks | `security-betterleaks` | `mr`, `main`; `fluxo` na gerenciada | Segredos no histórico do git da branch; valor antigo que não é segredo vai no `.betterleaksignore` |
| Trivy (image) | `security-trivy-image` | `fluxo` | CVEs da imagem, por digest |
| ZAP | `dast-zap` + `dast-gate` | depois do deploy, no pipeline por Destino | DAST no qa (ativo no `completo`, passivo no `superficial`), no hml e na liberação em produção (passivo) |

**Gate** (`security-gate`, imagem `tools/security-scanner`, comando `aggregate`): achado em `SECURITY_FAIL_ON` **só avisa na `mr`** (job laranja), **bloqueia no `fluxo`** (salvo Exceção aprovada na Esteira; o Atalho não pula o gate). Na `main`, **avisa nas aplicações gerenciadas pela Esteira** e bloqueia só com `ESTEIRA_FALLBACK=true`: barrar a `main` impedia a Entrega de abrir, e é dentro dela que a falha pode receber Exceção. Relatório consolidado JSON + PDF como artifact; cada achado leva arquivo, linha e, quando a ferramenta informa, o trecho do código (`snippet`), omitido onde possa haver segredo. O DAST roda depois do deploy: não impede aquele deploy, deixa a pipeline vermelha antes da próxima promoção; **em produção só alerta** (job laranja).

**Aplicação gerenciada pela Esteira** (há Entrega): no `fluxo` e na `promocao` o `security-gate` só consolida, e quem decide é o `esteira-gate`, pela Política de segurança da Aplicação no Ambiente. Depois do deploy, o smoke (e o DAST) vai para a Esteira pelo `resultado`. Falso positivo vira Exceção na Esteira; `SECURITY_FAIL_ON` e `.security-ignore` valem só no CI (`mr`, `main`) e no fallback. Por padrão a Política não aceita Crítica nem Alta em QA, HML e produção (só o admin da Esteira muda, e fica na auditoria): o que a `main` só avisou barra na Entrega. Os quatro scans de código rodam de novo no `fluxo`, para o gate decidir com eles e os achados aparecerem na Entrega. A promoção escaneia a imagem de novo. Falha de rede ou resposta diferente de 200 reprova o job.

- **Falso positivo**: `.security-ignore` na raiz do projeto ([exemplo](examples/.security-ignore)) — `ruleId` ou `ferramenta:ruleId`, sempre com motivo. Continua no relatório, não conta pro bloqueio. No Opengrep o ruleId vem com o caminho (`opt.opengrep-rules.csharp.lang.security.sqli.csharp-sqli`) — copie do log do gate.
- **Checkov sem API key não informa severidade**: os achados entram como `UNKNOWN` e não bloqueiam — são informativos.
- **Severidade normalizada**: `ERROR` do Opengrep conta como HIGH; segredo do BetterLeaks é sempre HIGH.
- **Imagem do ZAP**: `zaproxy/zap-stable:2.17.0`, fixada por versão e digest (`ZAP_IMAGE`).

### Publicar só com a `main` verde

O CI da `mr`, com o gate limpo, grava `ci-aprovado-arvore/<árvore do Git>`. No merge, se o conteúdo da `main` for exatamente esse (a `main` não andou desde que a branch saiu), a `main` não repete build, testes e scans: roda só o `registrar-ci-aprovado`. Se o conteúdo for outro, ou o gate do MR tiver avisado algo, a `main` roda o CI completo. A aprovação passa a vir da pipeline da branch; o scan da imagem no `fluxo` continua.

Na `main`, o último job (`registrar-ci-aprovado`) grava o pacote genérico `ci-aprovado/<sha>` no registry de pacotes do projeto. O `fluxo` procura o pacote do SHA e reprova se não existir ([pacotes com job token](https://docs.gitlab.com/user/packages/generic_packages/)). Não há configuração por projeto. Protege o processo, não um desenvolvedor mal-intencionado, que consegue gravar o pacote. Com `SKIP_SECURITY=true` a marca não é gravada.

Scan local, fora da esteira (mesmas ferramentas e versões, via Docker), a partir da raiz deste repo:

```
dotnet run --project tools/security-scanner/src/SecurityScanner.Cli -- scan --target-path C:\caminho\projeto --export json,pdf
```

### App gerenciado: nada publica fora da Esteira

O template recusa disparo manual, mas `ESTEIRA_FALLBACK` é uma variável e
[variável de pipeline vence a do arquivo](https://docs.gitlab.com/ci/variables/#cicd-variable-precedence), inclusive as
predefinidas: checagem dentro do template não basta. Quem fecha é o GitLab, em todo app gerenciado:

1. **Developer sem escrita no `deploy-apps`.** O [job token tem as permissões de quem disparou](https://docs.gitlab.com/ci/jobs/ci_job_token/):
   mesmo editando o `.gitlab-ci.yml` numa branch, não publica. É a trava principal.
2. **[Papel mínimo para usar variáveis de pipeline](https://docs.gitlab.com/ci/variables/#restrict-pipeline-variables) =
   `Maintainer`** (o bot é `Maintainer`). A conferir com o bot: se vale também para o disparo por trigger token.

O Owner continua conseguindo (ADR-0021 da Esteira). Os repositórios da própria Esteira são a exceção e usam o fallback.

## Gate de code review (opt-in)

Com `REVIEW_GATE_ENABLED: "true"` no projeto, push em `feature/*` e `hotfix/*` roda o stage `review`: `verify-code-review` exige `.code-review-ok.json` na raiz com `"commit"` igual ao sha do push, ou ao pai dele quando o push só adiciona a prova (prova do `/code-review` local — nenhuma IA roda no CI) e, se bater, `abrir-mr` abre a MR `feature/* → main`. Se a Esteira fechou a MR pela reprovação, `abrir-mr` **reabre a mesma** (a branch nunca é apagada ao fechar). Precisa de `GITLAB_TOKEN` (project access token, escopo `api`, mascarado) — o `CI_JOB_TOKEN` não cria MR.

## Fechar a fatia no merge (opt-in)

Com `FECHAR_FATIA_ENABLED: "true"`, o push na `main` (o merge de uma MR, feito pelo bot) roda o job `fechar-fatia` (`review/fechar-fatia.yml`, nenhuma IA): acha o código da fatia na MR mergeada (branch `feature/b2-…` ou título `B2 — …`), espera todas as MRs da fatia nos repositórios de `SLICE_REPOS` estarem mergeadas (numa Fatia `api + frontend`, a última) e então comenta na issue-mãe, fecha as filhas e a mãe e tira o label `em-execucao`. Variáveis do projeto: `WORKSPACE_PROJECT` (caminho do projeto das issues) e `SLICE_REPOS` (repositórios de código, separados por espaço). O `GITLAB_TOKEN` precisa enxergar **todos** esses projetos — use um *group access token* (escopo `api`, Developer) mascarado no grupo. O job é `allow_failure`: se falhar, o `/implement-task` seguinte fecha a fatia. A destruição do preview é do processo `preview-destroy`, disparado pela Esteira no merge ou no fechamento da MR.

## Flags, rótulo e preview

Nada fora do Argo CD mexe no cluster: o CI só escreve no Git.

- **Flags** (`flag`, `liberacao` e o que vier no `fluxo`/`promocao`): o estado completo do ambiente (`FLAGS_ESTADO`, vindo da Esteira; nos repositórios dela, `FEATURE_FLAGS`) vira `features.env` no overlay, lido pelo `configMapGenerator` `<app>-features`. O nome do ConfigMap leva o hash do conteúdo, então mudar um flag troca os Pods. A base da app só referencia `<app>-features` (`optional: true`). `rollback` não mexe em flag. `FLAG_READ_ONLY=true` publica `flags-real.json` com o que está no Git.
- **Rótulo** ([deploy/rotulo.yml](deploy/rotulo.yml)): `:X.Y.Z` no mesmo digest de `:SHA`, sem rebuild (`crane tag`), e a tag git com a release (job token). Sai na própria pipeline de produção, quando ela recebe `PIPELINE_VERSION` (a Esteira envia; na mão, `promocao` com a variável). Se falhar, a produção não fica vermelha e o processo `rotulo` refaz. Versão usada não muda de imagem.
- **Preview** ([deploy/preview.yml](deploy/preview.yml)): só o front, sem API nem banco. O projeto declara `PREVIEW_BUILD_COMMAND` (default `build:preview`). O repo de deploy precisa do overlay `qa` (o Ingress é copiado dele); a plataforma precisa do ApplicationSet de previews e do namespace `app-preview`.
- **Nome da pipeline**: `Pipeline — <o que foi pedido> <branch>`. A Esteira manda o texto em `PIPELINE_TITULO` (ex.: "Promover para HML — B8, B9"); num push, sai a branch.

## Fora desta versão

| O que | Por que |
|---|---|
| Rollout/rollback por `kubectl` | O Argo faz o rollout; o job espera `Synced` e `Healthy` |
| Imagem efêmera na `main` (health check) | Subia o container com `docker run`; o smoke no qa cobre |
| `hml` | Ainda não existe overlay de `hml` no repo de deploy |

## Setup único

1. **Runners no cluster** (executor Kubernetes, sem `privileged`, instalados pelo Argo CD): `k8s-linux` (runner geral) e `k8s-build` (só o build de imagem, com a exceção de segurança do BuildKit rootless), ambos criados no grupo, sem "run untagged jobs". Os Pods de job rodam no namespace `gitlab-build`, no nó de CI.
2. **Repositório de deploy** (`DEPLOY_REPO`): no projeto `deploy-apps`, em Settings → CI/CD → Job token permissions, colocar o projeto consumidor na allowlist e ligar as duas permissões adicionais de escrita; o job token tem as mesmas permissões de quem iniciou o pipeline (precisa poder dar push na branch do deploy).
3. **Argo CD**: o conector `gitlab-ci` no `dex.config`, uma linha no `argocd-rbac-cm` com o grupo do GitLab (o do domínio) (`applications, get` só do projeto Argo dele) e `ARGOCD_SERVER`. Nada para renovar.
4. **Pull de imagem no cluster**: o repo de deploy tem o Secret `gitlab-registry` por namespace (deploy token do projeto com `read_registry`, selado com Sealed Secrets). O CI não toca no cluster.
5. **Secret do banco** por namespace, fora do Git do template (criado/selado no repo de deploy): a app lê a connection string dele.
6. **Acesso às imagens do template** (`security-scanner`, `opengrep`): em template-ci → Settings → CI/CD → Job token permissions, liberar os projetos consumidores (ou o namespace inteiro) — ou deixar o projeto template-ci público.
7. **Bot da Esteira**: token com escopo para disparar pipelines (trigger), criar e apagar a tag `fluxo/<id>`, e comentar, fechar, reabrir e mergear MR. `main` protegida com merge só do bot (menos nos repositórios da própria Esteira).

## Publicar uma versão do template

1. Trocar a versão em **todas** as referências: `ref: vX.Y.Z` nos `include`, `TEMPLATE_VERSAO` no `ci-execucao.yml` e o default de `SECURITY_SCANNER_IMAGE`/`OPENGREP_IMAGE` (`grep -rn "v1.0.0" --include=*.yml .`).
2. Commit em `main`, tag `vX.Y.Z` (o template mantém o "v"; o "sem v" é das versões das **aplicações**), push da tag.
3. O pipeline do próprio repo (`.gitlab-ci.yml`) confere que as referências batem com a tag e publica `security-scanner` e `opengrep` no registry.
4. Projetos atualizam o `ref` quando decidirem. A `v1.0.0` só existe depois de a tag ser criada.

## Estrutura

```
ci-template.yml / ci-execucao.yml   pai e filho
common/        controlar-pipeline (decide o processo, autoriza com a Esteira e valida a tecnologia), rules, nginx (padrão do front em seções)
review/        gate de code review em feature/* e hotfix/* e fechamento da fatia no merge na main (opt-in)
build/ test/   .NET e Angular
image/         build da imagem com BuildKit rootless (modos `fluxo` e `preview`)
security/      trivy, opengrep, checkov, betterleaks, gate, zap (ativo e passivo)
deploy/        kubernetes (GitOps: digest no repo de deploy + espera do Argo), destinos (deploy por Destino), preview (GitOps) e rotulo
verify/        smoke-test (só leitura)
tools/         security-scanner (CLI .NET: scan local + aggregate/gate) e opengrep (imagem)
examples/      consumo .NET, Angular e monorepo, nginx, kustomize, .security-ignore
docs/          pipeline trunk-based, contrato v2 com a Esteira e o pipeline do próprio template
```

## Pendências

1. **Servidor do contrato v2** na `esteira-api`: o template já implementa o cliente (`esteira-abrir`), falta o endpoint (specs `E*` da Esteira). Enquanto isso, os repositórios da própria Esteira usam `ESTEIRA_FALLBACK=true`.
3. **Primeiro teste ponta a ponta no GitLab real**: o build (BuildKit no runner `k8s-build`), o digest, o commit no repo de deploy e a espera do Argo foram provados numa pipeline de teste do `esteira-api`. O encadeamento completo do template (trigger, ref `fluxo/<id>`, dotenv entre jobs, `id_token`, variáveis com escopo de ambiente, pipeline por Destino) ainda não rodou no gitlab.com com esta versão.
4. **Scan autenticado do ZAP**: existe (variáveis `ZAP_*`), sem MFA e só para login por tela com cookie de sessão.
5. **Smoke e ZAP no `production`**: o `promocao` faz smoke; o DAST passivo roda na `liberacao`.
6. **Jobs como UID 1000**: build, testes, Trivy, Opengrep, Checkov, BetterLeaks, gate e ZAP agora rodam sem root, com seccomp padrão, `drop ALL` e rede só na 443. Os que só trocaram `apk add` por uma imagem com as ferramentas estão validados; os demais ainda precisam rodar no runner real para confirmar que não dependem de root.
7. **Flags, rótulo e preview**: testados só fora do GitLab (`tools/tests/`); falta rodar no pipeline real.
