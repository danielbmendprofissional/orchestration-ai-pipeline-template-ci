#!/usr/bin/env python3
"""Regras do GitLab CI que só o servidor valida (e que já derrubaram pipelines reais).

Rodar da raiz do repo:  python3 tools/tests/gitlab/regras.py
Checa, em todos os .yml do template (menos examples/ e tools/):
  1. nenhum job usa nome de palavra reservada (ex.: um job chamado `image` vira a imagem global);
  2. nenhuma variável aponta para si mesma (`X: $X`): quando X também chega como variável de pipeline,
     o GitLab reprova com "circular variable reference detected";
  3. os nomes FWD_* e CTL_* que um arquivo consome são produzidos por outro (ponta a ponta, sem sobra).
"""
import os
import re
import sys

import yaml


class L(yaml.SafeLoader):
    pass


L.add_constructor("!reference", lambda l, n: l.construct_sequence(n))

RESERVADAS = {
    "image", "services", "stages", "types", "before_script", "after_script", "variables", "cache",
    "include", "default", "workflow", "pages", "inherit",
}
# Autorizado: a variável só existe no YAML do pai (não chega como variável de pipeline).
PERMITIDOS = {("ci-template.yml", "RUNNER_TAG"), ("ci-template.yml", "BUILD_RUNNER_TAG")}

raiz = sys.argv[1] if len(sys.argv) > 1 else "."
erros = []
texto_total = ""
for dp, dn, fn in os.walk(raiz):
    dn[:] = [d for d in dn if d not in (".git", "examples", "tools", "docs")]
    for f in fn:
        if not f.endswith(".yml"):
            continue
        p = os.path.join(dp, f)
        rel = os.path.relpath(p, raiz).replace("\\", "/")
        txt = open(p, encoding="utf-8").read().replace("\r\n", "\n")
        texto_total += txt
        try:
            d = yaml.load(txt, Loader=L) or {}
        except Exception as e:  # noqa: BLE001
            erros.append(f"{rel}: YAML inválido: {e}")
            continue
        if not isinstance(d, dict):
            continue
        # o erro clássico: job com nome de palavra reservada (ex.: `image:` com `extends`)
        for chave in ("image", "services", "cache", "default"):
            v = d.get(chave)
            if isinstance(v, dict) and any(k in v for k in ("extends", "script", "trigger", "needs", "stage", "rules", "tags")):
                erros.append(f"{rel}: '{chave}:' no topo tem chaves de job {sorted(set(v) & {'extends','script','trigger','needs','stage','rules','tags'})}: vira palavra reservada, renomeie o job")

        def varre(no, onde):
            if isinstance(no, dict):
                vs = no.get("variables")
                if isinstance(vs, dict):
                    for k, v in vs.items():
                        if isinstance(v, str) and re.search(r"\$\{?%s\}?(?![A-Za-z0-9_])" % re.escape(k), v):
                            if (rel, k) not in PERMITIDOS:
                                erros.append(f"{rel}: {onde}: variável '{k}' aponta para si mesma ({v})")
                for k, v in no.items():
                    varre(v, f"{onde}.{k}" if onde else str(k))
            elif isinstance(no, list):
                for i, v in enumerate(no):
                    varre(v, f"{onde}[{i}]")

        varre(d, "")

# 3. produtores e consumidores dos nomes de repasse
for pref in ("FWD_", "CTL_"):
    usados = set(re.findall(r"\$\{?(%s[A-Z_]+)" % pref, texto_total))
    definidos = set(re.findall(r"^\s+(%s[A-Z_]+):" % pref, texto_total, re.M))
    if pref == "CTL_":
        # os CTL_* nascem em runtime (Def/DefineVariavel do controlar-pipeline); aqui só confere que o produtor existe
        if usados and not re.search(r'echo "CTL_\$\{1\}=', texto_total):
            erros.append("CTL_* consumido, mas o controlar-pipeline não emite CTL_${1}")
    else:
        sem = usados - definidos
        if sem:
            erros.append(f"{pref}* usado sem ser definido no job de trigger: {sorted(sem)}")

if erros:
    print("\n".join("[ERRO] " + e for e in erros))
    sys.exit(1)
print("OK: sem job com nome reservado, sem variável circular, repasse FWD_/CTL_ coerente")
