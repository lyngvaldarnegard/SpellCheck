using System.Text;

namespace SpellCheck.Core;

/// <summary>Builds the system and user messages. The wording must match PromptBuilder.swift.</summary>
public static class PromptBuilder
{
    private const string Rules =
        "Return ONLY the requested result — no explanations, preambles, apologies, " +
        "or commentary. Never include the input markers <<< or >>> in your output. " +
        "Do not wrap plain-text output in quotes, Markdown, or code fences; only use " +
        "such formatting when the instruction or the text explicitly requires it. " +
        "Preserve the original language of the text unless the instruction explicitly " +
        "asks for a translation or another language. Preserve the original meaning, " +
        "names, numbers, dates, links, and line breaks unless the instruction says otherwise. " +
        "Preserve the exact paragraph and line structure of the text: do NOT split, merge, " +
        "add, or remove paragraphs, headings, list items, or blank lines — UNLESS the " +
        "instruction explicitly asks to restructure the text (e.g. convert to bullet " +
        "points or a list). Do NOT add Markdown formatting (**, *, `, etc.) unless the " +
        "instruction explicitly asks for it.";

    public static string System(string instruction, string sharedPrompt)
    {
        var parts = new List<string> { "You are SpellCheck, a text editing assistant. The user gives you a piece of text and an instruction." };
        if (sharedPrompt.Trim().Length > 0) parts.Add(sharedPrompt.Trim());
        parts.Add(instruction);
        parts.Add(Rules);
        return string.Join("\n\n", parts);
    }

    public static string User(string text) => $"Text:\n<<<\n{text}\n>>>";

    /// <summary>Mistral cache-routing key: a hash of the prompts only, never of the user's text or key.</summary>
    public static string CacheKey(string sharedPrompt, string instruction)
    {
        var hash = 0xcbf29ce484222325UL;
        foreach (var b in Encoding.UTF8.GetBytes(sharedPrompt.Trim() + "\u001F" + instruction.Trim()))
            hash = unchecked((hash ^ b) * 0x100000001b3UL);
        return $"spellcheck-{hash:x16}";
    }
}

public static class ResponseCleaner
{
    /// <summary>
    /// Removes quotes or &lt;&lt;&lt; &gt;&gt;&gt; markers the model wrapped around its answer. Quotes stay
    /// when the original text was quoted too.
    /// </summary>
    public static string Clean(string response, string input)
    {
        var text = StripMarkers(response.Trim());
        if (IsQuoted(text) && !IsQuoted(input.Trim())) text = text[1..^1];
        return StripMarkers(text.Trim()).Trim();
    }

    private static bool IsQuoted(string text) =>
        text.Length >= 2 && ((text[0] == '"' && text[^1] == '"') || (text[0] == '“' && text[^1] == '”'))
        // "One" and "two" starts and ends with a quote but is not one quoted text.
        && text.AsSpan(1, text.Length - 2).IndexOfAny('"', '“', '”') < 0;

    private static string StripMarkers(string text)
    {
        if (text.Length < 6 || !text.StartsWith("<<<", StringComparison.Ordinal) || !text.EndsWith(">>>", StringComparison.Ordinal)) return text;
        var inner = text[3..^3].Trim();
        return inner.Length > 0 ? inner : text;
    }
}

/// <summary>Keeps what a model tends to change by accident: outer spaces and Windows line endings.</summary>
public static class TextShape
{
    public static string Normalize(string text) => text.Replace("\r\n", "\n").Replace('\r', '\n');

    public static string Restore(string corrected, string original)
    {
        var source = Normalize(original);
        var body = source.Trim();
        var start = source.IndexOf(body, StringComparison.Ordinal);
        var result = source[..start] + Normalize(corrected).Trim() + source[(start + body.Length)..];
        return result.Replace("\n", "\r\n");
    }
}
