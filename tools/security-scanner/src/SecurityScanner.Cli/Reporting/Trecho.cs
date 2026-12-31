using System.Text.RegularExpressions;

namespace SecurityScanner.Cli.Reporting;

/// <summary>
/// Trecho de código de um achado. O relatório é lido por quem vê a Entrega: trecho que possa
/// conter segredo nunca sai daqui.
/// </summary>
public static partial class Trecho
{
    public const string Omitido = "[trecho omitido: pode conter segredo]";
    private const int MaxLinhas = 10;
    private const int MaxCaracteres = 600;

    public static string? Cortar(string? texto)
    {
        if (string.IsNullOrWhiteSpace(texto) || texto.Trim() == "requires login")
            return null;

        var linhas = texto.Replace("\r", "").TrimEnd('\n').Split('\n');
        var corte = string.Join('\n', linhas.Take(MaxLinhas));
        if (corte.Length > MaxCaracteres)
            corte = corte[..MaxCaracteres];
        return corte;
    }

    /// <summary>
    /// Omite o trecho (a) de regra de segredo, (b) de texto com cara de credencial e (c) de linha onde
    /// alguma ferramenta achou um segredo.
    /// </summary>
    public static IReadOnlyList<Finding> Proteger(IReadOnlyList<Finding> achados)
    {
        var segredos = achados
            .Where(f => f.Line is not null && f.FilePath is not null && EhDeSegredo(f))
            .Select(f => (Caminho: Normalizar(f.FilePath!), Linha: f.Line!.Value))
            .ToList();

        return achados.Select(f =>
        {
            if (f.Snippet is null)
                return f;

            var linhas = f.Snippet.Count(c => c == '\n');
            var cobreSegredo = f.FilePath is not null && f.Line is { } inicio && segredos.Any(s =>
                s.Linha >= inicio && s.Linha <= inicio + linhas && MesmoArquivo(s.Caminho, Normalizar(f.FilePath)));

            return cobreSegredo || EhDeSegredo(f) || PareceCredencial().IsMatch(f.Snippet)
                ? f with { Snippet = Omitido }
                : f;
        }).ToList();
    }

    private static bool EhDeSegredo(Finding f) =>
        f.Tool == "betterleaks" || (f.RuleId is not null && RegraDeSegredo().IsMatch(f.RuleId));

    private static string Normalizar(string caminho)
    {
        var c = caminho.Replace('\\', '/');
        if (c.StartsWith("/src/", StringComparison.Ordinal))
            c = c[5..];
        return c.TrimStart('.', '/');
    }

    private static bool MesmoArquivo(string a, string b) =>
        a == b || a.EndsWith("/" + b, StringComparison.Ordinal) || b.EndsWith("/" + a, StringComparison.Ordinal);

    [GeneratedRegex("secret|password|passwd|credential|token|api[-_.]?key|private[-_.]?key|CKV_SECRET", RegexOptions.IgnoreCase)]
    private static partial Regex RegraDeSegredo();

    [GeneratedRegex("""
        (password|passwd|pwd|senha|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|authorization)[\w-]*["']?\s*[:=]\s*["']?[^\s"'()<>{}$]{4,}
        |bearer\s+[A-Za-z0-9._-]{12,}
        |-----BEGIN[A-Z ]*PRIVATE\sKEY
        |://[^/\s:@"']+:[^/\s@"']+@
        |AKIA[0-9A-Z]{16}
        """, RegexOptions.IgnoreCase | RegexOptions.IgnorePatternWhitespace)]
    private static partial Regex PareceCredencial();
}
