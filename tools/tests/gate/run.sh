#!/bin/sh
# Testa o gate de segurança (tools/security-scanner, comando `aggregate`): o que bloqueia e o que libera.
# Precisa do SDK do .NET 10. Sem ele, roda na imagem do SDK via docker.
# Uso (raiz do repositório): sh tools/tests/gate/run.sh
set -eu
RAIZ=$(cd "$(dirname "$0")/../../.." && pwd)
if ! command -v dotnet >/dev/null 2>&1 || ! dotnet --list-runtimes | grep -q '^Microsoft.NETCore.App 10\.'; then
  if command -v cygpath >/dev/null 2>&1; then R=$(cygpath -w "$RAIZ"); else R="$RAIZ"; fi
  MSYS_NO_PATHCONV=1 exec docker run --rm -v "$R:/r:ro" mcr.microsoft.com/dotnet/sdk:10.0 sh /r/tools/tests/gate/run.sh
fi
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
# cópia: não suja o repositório com bin/ e obj/
cp -r "$RAIZ/tools/security-scanner/src/SecurityScanner.Cli" "$TMP/cli"
rm -rf "$TMP/cli/bin" "$TMP/cli/obj"
dotnet build "$TMP/cli" -c Release -o "$TMP/out" > "$TMP/build.log" 2>&1 || { cat "$TMP/build.log"; exit 1; }

FALHAS=0
caso() { rm -rf "$TMP/c"; mkdir -p "$TMP/c"; }
trivy() { printf '{"Results":[{"Target":"app","Vulnerabilities":[{"VulnerabilityID":"%s","PkgName":"p","Severity":"%s"}]}]}' "$1" "$2" > "$TMP/c/trivy-fs.json"; }
espera() { # descrição código [argumentos extras]
  d="$1"; e="$2"; shift 2
  c=0; dotnet "$TMP/out/SecurityScanner.Cli.dll" aggregate --input "$TMP/c" --output "$TMP/c/out" --export json "$@" > "$TMP/saida.txt" 2>&1 || c=$?
  if [ "$c" = "$e" ]; then echo "ok   $d"; else echo "FALHOU $d: esperava $e, saiu $c"; tail -5 "$TMP/saida.txt"; FALHAS=$((FALHAS + 1)); fi
}
caso; trivy CVE-1 CRITICAL; espera "crítico bloqueia" 2
espera "em MR só avisa" 3 --warn-only
echo 'CVE-1 # aceito' > "$TMP/ignora"; espera "exceção libera" 0 --ignore-file "$TMP/ignora"
echo 'trivy:CVE-1' > "$TMP/ignora"; espera "exceção por ferramenta libera" 0 --ignore-file "$TMP/ignora"
echo 'checkov:CVE-1' > "$TMP/ignora"; espera "exceção de outra ferramenta não libera" 2 --ignore-file "$TMP/ignora"
caso; trivy CVE-2 MEDIUM; espera "médio não bloqueia" 0
espera "médio bloqueia se pedirem" 2 --fail-on MEDIUM
caso; echo '[{"RuleID":"generic-api-key","File":"a","StartLine":1}]' > "$TMP/c/betterleaks.json"; espera "segredo bloqueia" 2
caso; echo 'nao e json' > "$TMP/c/trivy-fs.json"; espera "relatório ilegível bloqueia" 2
caso; espera "sem relatório não aprova" 1
[ "$FALHAS" -eq 0 ] || exit 1
