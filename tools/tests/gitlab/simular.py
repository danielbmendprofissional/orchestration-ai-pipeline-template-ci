#!/usr/bin/env python3
"""Simula, sem GitLab, a criação do pipeline: resolve include/extends/!reference, avalia `rules:` para
cada cenário e confere que todo `needs` de um job incluído aponta para um job que também está no pipeline
(o GitLab reprova com "'X' job needs 'Y' job, but 'Y' is not in any previous stage" / "...not in the pipeline").

Rodar da raiz do repo:  python3 tools/tests/gitlab/simular.py
Não substitui o GitLab (não conhece variáveis de projeto/grupo nem o servidor), só pega esta classe de erro.
"""
import os
import re
import sys

import yaml

RAIZ = sys.argv[1] if len(sys.argv) > 1 else "."


class Ref(list):
    pass


class L(yaml.SafeLoader):
    pass


L.add_constructor("!reference", lambda l, n: Ref(l.construct_sequence(n)))


def carrega(rel):
    txt = open(os.path.join(RAIZ, rel.lstrip("/")), encoding="utf-8").read().replace("\r\n", "\n")
    return yaml.load(txt, Loader=L) or {}


def junta(entrada):
    doc = carrega(entrada)
    jobs = {}
    for inc in doc.get("include") or []:
        fl = inc.get("file") if isinstance(inc, dict) else None
        for f in (fl if isinstance(fl, list) else [fl] if fl else []):
            for k, v in carrega(f).items():
                if k not in ("include", "variables", "stages", "workflow", "default"):
                    jobs[k] = v
    for k, v in doc.items():
        if k not in ("include", "variables", "stages", "workflow", "default"):
            jobs[k] = v
    return doc, jobs


def resolve(jobs, no):
    """Expande !reference (listas) recursivamente."""
    if isinstance(no, Ref):
        alvo = jobs[no[0]]
        for k in no[1:]:
            alvo = alvo[k]
        return resolve(jobs, alvo)
    if isinstance(no, list):
        out = []
        for i in no:
            r = resolve(jobs, i)
            if isinstance(i, Ref) and isinstance(r, list):
                out.extend(r)
            else:
                out.append(r)
        return out
    if isinstance(no, dict):
        return {k: resolve(jobs, v) for k, v in no.items()}
    return no


def com_extends(jobs, nome, vistos=()):
    j = jobs[nome]
    base = {}
    ext = j.get("extends") if isinstance(j, dict) else None
    for e in ([ext] if isinstance(ext, str) else ext or []):
        for k, v in com_extends(jobs, e, vistos + (nome,)).items():
            if isinstance(v, dict) and isinstance(base.get(k), dict):
                base[k] = {**base[k], **v}
            else:
                base[k] = v
    for k, v in j.items():
        if k == "extends":
            continue
        if isinstance(v, dict) and isinstance(base.get(k), dict):
            base[k] = {**base[k], **v}
        else:
            base[k] = v
    return base


class V(dict):
    def __missing__(self, k):
        return None


def avalia(expr, var):
    e = expr
    e = re.sub(r"(\$\w+)\s*=~\s*/((?:\\/|[^/])*)/", lambda m: f'M({m.group(1)},r"{m.group(2)}")', e)
    e = re.sub(r"(\$\w+)\s*!~\s*/((?:\\/|[^/])*)/", lambda m: f'(not M({m.group(1)},r"{m.group(2)}"))', e)
    e = re.sub(r"\$(\w+)", lambda m: f'V["{m.group(1)}"]', e)
    e = e.replace("&&", " and ").replace("||", " or ")
    e = re.sub(r"\bnull\b", "None", e)
    M = lambda s, p: s is not None and re.search(p, s) is not None  # noqa: E731
    return bool(eval(e, {"V": var, "M": M}))  # noqa: S307


def incluido(job, var):
    regras = job.get("rules")
    if regras is None:
        return True
    for r in regras:
        if "if" in r and not avalia(r["if"], var):
            continue
        return r.get("when", "on_success") != "never"
    return False


def cenario(entrada, nome, var, esperado_presente=(), esperado_ausente=()):
    doc, jobs = junta(entrada)
    var = V(var)
    erros = []
    inc = {}
    wf = resolve(jobs, (doc.get("workflow") or {}).get("rules"))
    if wf is not None and not incluido({"rules": wf}, var):
        jobs = {}  # o workflow:rules não cria pipeline nenhum
    for n in jobs:
        if n.startswith("."):
            continue
        j = resolve(jobs, com_extends(jobs, n))
        if incluido(j, var):
            inc[n] = j
    if entrada == "ci-execucao.yml" and inc:
        env_f, env_g = repasse({}, var, {"IMAGE_REFS": "api=r/api@sha256:" + "a" * 64})
        for n, j in inc.items():
            for t in j.get("tags") or []:
                v = expande(t, env_f)
                if not v or "$" in v:
                    erros.append(f"{n}: tag '{t}' expande para '{v}' (variável não chegou ao filho)")
        if not env_g["RUNNER_TAG"] or "$" in env_g["RUNNER_TAG"]:
            erros.append(f"pipeline de deploy gerado: RUNNER_TAG expande para '{env_g['RUNNER_TAG']}'")
        for nome in ("PIPELINE_PROCESS", "PIPELINE_ENV"):
            if var.get(nome) is not None and env_g[nome] != var[nome]:
                erros.append(f"pipeline de deploy gerado: {nome} chega como '{env_g[nome]}', esperado '{var[nome]}'")
    stages = doc.get("stages") or []
    for n, j in inc.items():
        if stages and j.get("stage") not in stages and j.get("stage") is not None:
            erros.append(f"{n}: stage '{j.get('stage')}' não existe")
        for need in j.get("needs") or []:
            if isinstance(need, dict) and "pipeline" in need:
                continue
            alvo = need if isinstance(need, str) else need.get("job")
            opcional = isinstance(need, dict) and need.get("optional")
            if alvo not in jobs:
                erros.append(f"{n}: needs '{alvo}', que não existe")
            elif alvo not in inc and not opcional:
                erros.append(f"{n}: needs '{alvo}', que não está neste pipeline (e não é optional)")
    for p in esperado_presente:
        if p not in inc:
            erros.append(f"esperava o job '{p}' no pipeline")
    for a in esperado_ausente:
        if a in inc:
            erros.append(f"o job '{a}' não deveria estar no pipeline")
    print(f"[{nome}] {len(inc)} jobs: {', '.join(sorted(inc))}")
    for e in erros:
        print(f"   [ERRO] {e}")
    return erros


def expande(valor, env, proprio=None, pilha=()):
    """Expansão como o GitLab: referência circular (direta ou pelo caminho) fica com o texto literal $X; nome indefinido vira vazio."""
    pilha = pilha + ((proprio,) if proprio else ())

    def um(m):
        nome = m.group(1)
        if nome in pilha:
            return m.group(0)
        return expande(str(env.get(nome, "")), env, nome, pilha)

    return re.sub(r"\$\{?(\w+)\}?", um, valor)


def repasse(pai_user, ctl, extras_filho):
    """Variáveis que chegam ao filho e ao pipeline de deploy gerado (pai -> filho -> gerado)."""
    pdoc, pjobs = junta("ci-template.yml")
    env_p = {**(pdoc.get("variables") or {}), **pai_user, **{"CTL_" + k: v for k, v in ctl.items()}}
    ponte = pjobs["disparar-execucao"].get("variables") or {}
    job_env = {**env_p, **ponte}
    filho_pl = {k: expande(v, job_env, k) for k, v in ponte.items()}
    cdoc, cjobs = junta("ci-execucao.yml")
    env_f = {**(cdoc.get("variables") or {}), **filho_pl}
    env_f = {k: expande(v, env_f, k) for k, v in env_f.items()}
    ponte2 = cjobs["deploy"].get("variables") or {}
    job_env2 = {**env_f, **extras_filho, **ponte2}
    gerado_pl = {k: expande(v, job_env2, k) for k, v in ponte2.items()}
    env_g = {**gerado_pl}
    for nome in ("RUNNER_TAG", "PIPELINE_PROCESS", "PIPELINE_ENV", "PIPELINE_TAG", "FLAGS_ESTADO", "IMAGE_REFS"):
        env_g[nome] = expande("$FWD_" + nome, env_g, nome)
    return env_f, env_g


COMUM = {"DOTNET_TESTS": "a.csproj", "SKIP_SECURITY": "false", "SKIP_DEPLOY": "false", "SKIP_REPORT": "false",
         "DEPLOY_KIND": "kubernetes", "ZAP_MODE": "none", "BUILD_DOTNET": "true", "BUILD_ANGULAR": "false"}
erros = []
# pipeline filho (ci-execucao.yml)
erros += cenario("ci-execucao.yml", "filho · mr", {**COMUM, "PIPELINE_PROCESS": "mr"},
                 ["build-dotnet", "test-dotnet", "security-gate"], ["build-image", "deploy", "dast-zap"])
erros += cenario("ci-execucao.yml", "filho · main", {**COMUM, "PIPELINE_PROCESS": "main"},
                 ["build-dotnet", "test-dotnet", "security-gate"], ["build-image", "deploy"])
erros += cenario("ci-execucao.yml", "filho · fluxo qa", {**COMUM, "PIPELINE_PROCESS": "fluxo", "PIPELINE_ENV": "qa", "ZAP_MODE": "active"},
                 ["build-dotnet", "build-image", "gerar-deploy", "deploy", "security-gate"], ["test-dotnet"])
erros += cenario("ci-execucao.yml", "filho · fluxo angular", {**COMUM, "PIPELINE_PROCESS": "fluxo", "PIPELINE_ENV": "qa",
                 "BUILD_DOTNET": "false", "BUILD_ANGULAR": "true"}, ["build-angular", "build-image", "deploy"], ["build-dotnet"])
erros += cenario("ci-execucao.yml", "filho · fluxo monorepo", {**COMUM, "PIPELINE_PROCESS": "fluxo", "PIPELINE_ENV": "qa",
                 "BUILD_ANGULAR": "true"}, ["build-dotnet", "build-angular", "build-image", "deploy"])
erros += cenario("ci-execucao.yml", "filho · fluxo sem segurança", {**COMUM, "PIPELINE_PROCESS": "fluxo", "PIPELINE_ENV": "qa",
                 "SKIP_SECURITY": "true"}, ["build-image", "deploy"], ["security-gate"])
erros += cenario("ci-execucao.yml", "filho · fluxo sem deploy", {**COMUM, "PIPELINE_PROCESS": "fluxo", "PIPELINE_ENV": "qa",
                 "SKIP_DEPLOY": "true"}, ["build-image"], ["deploy", "gerar-deploy"])
BASE = {**COMUM, "BUILD_DOTNET": "false", "BUILD_ANGULAR": "true"}
for proc in ("flag", "liberacao"):
    erros += cenario("ci-execucao.yml", "filho · " + proc, {**BASE, "PIPELINE_PROCESS": proc, "PIPELINE_ENV": "production"},
                     ["gerar-deploy", "deploy"], ["build-angular", "build-image", "security-gate", "preview"])
erros += cenario("ci-execucao.yml", "filho · rotulo", {**BASE, "PIPELINE_PROCESS": "rotulo"},
                 ["rotulo-imagem", "rotulo-versao"], ["build-image", "deploy"])
erros += cenario("ci-execucao.yml", "filho · preview", {**BASE, "PIPELINE_PROCESS": "preview"},
                 ["build-angular", "build-image", "preview"], ["deploy", "gerar-deploy", "security-gate"])
erros += cenario("ci-execucao.yml", "filho · preview-destroy", {**BASE, "PIPELINE_PROCESS": "preview-destroy"},
                 ["preview-destroy"], ["build-image", "deploy"])
erros += cenario("ci-execucao.yml", "filho · main com conteúdo já aprovado", {**COMUM, "PIPELINE_PROCESS": "main-aprovado"},
                 ["registrar-ci-aprovado"], ["build-dotnet", "test-dotnet", "security-gate", "build-image", "deploy"])
erros += cenario("ci-execucao.yml", "filho · mr registra o conteúdo", {**COMUM, "PIPELINE_PROCESS": "mr"},
                 ["security-gate", "registrar-ci-aprovado"], ["deploy"])
GERENCIADA = {**COMUM, "ENTREGA_ID": "e", "FLUXO_ID": "f", "BUILD_DOTNET": "false", "BUILD_ANGULAR": "true"}
erros += cenario("ci-execucao.yml", "filho · fluxo gerenciado", {**GERENCIADA, "PIPELINE_PROCESS": "fluxo", "PIPELINE_ENV": "qa"},
                 ["security-opengrep", "security-trivy-fs", "security-betterleaks", "security-checkov", "security-trivy-image", "security-gate", "esteira-gate", "deploy"], [])
erros += cenario("ci-execucao.yml", "filho · promoção gerenciada", {**GERENCIADA, "PIPELINE_PROCESS": "promocao", "PIPELINE_ENV": "production"},
                 ["security-trivy-image", "security-gate", "esteira-gate", "deploy"], ["build-image", "build-angular"])
erros += cenario("ci-execucao.yml", "filho · promoção em fallback", {**COMUM, "PIPELINE_PROCESS": "promocao", "PIPELINE_ENV": "production"},
                 ["deploy"], ["security-trivy-image", "esteira-gate"])
erros += cenario("ci-execucao.yml", "filho · rollback gerenciado", {**GERENCIADA, "PIPELINE_PROCESS": "rollback", "PIPELINE_ENV": "production"},
                 ["deploy"], ["security-trivy-image", "esteira-gate"])
# pipeline pai (ci-template.yml)
PAI = {"CI_DEFAULT_BRANCH": "main", "ESTEIRA_FALLBACK": "true"}
erros += cenario("ci-template.yml", "pai · push na main", {**PAI, "CI_PIPELINE_SOURCE": "push", "CI_COMMIT_BRANCH": "main"},
                 ["controlar-pipeline", "disparar-execucao"])
erros += cenario("ci-template.yml", "pai · push em feature/x", {**PAI, "CI_PIPELINE_SOURCE": "push", "CI_COMMIT_BRANCH": "feature/x"},
                 ["controlar-pipeline", "disparar-execucao"])
erros += cenario("ci-template.yml", "pai · web (Run pipeline) com fallback", {**PAI, "CI_PIPELINE_SOURCE": "web", "CI_COMMIT_BRANCH": "main"},
                 ["controlar-pipeline", "disparar-execucao"])
erros += cenario("ci-template.yml", "pai · web sem fallback", {**PAI, "ESTEIRA_FALLBACK": "false", "CI_PIPELINE_SOURCE": "web", "CI_COMMIT_BRANCH": "main"},
                 [], ["controlar-pipeline", "disparar-execucao"])
# as variáveis que o disparo repassa precisam ser definidas por algum script do pai (senão o filho pula jobs calado)
_, pj = junta("ci-template.yml")
script_pai = "\n".join(resolve(pj, pj["controlar-pipeline"].get("script") or pj[".controlar-pipeline"]["script"]))
for nome, valor in pj["disparar-execucao"]["variables"].items():
    if str(valor).startswith("$CTL_"):
        var = str(valor)[5:]
        if not re.search(r"\b(Def|DefineVariavel) " + var + r"\b", script_pai):
            print("ERRO: o controlar-pipeline não define " + var)
            erros.append(var)
print("\n" + ("FALHOU" if erros else "OK: todos os cenários criam um pipeline coerente"))
sys.exit(1 if erros else 0)
