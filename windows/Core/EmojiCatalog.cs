using System.Reflection;

namespace SpellCheck.Core;

public sealed record EmojiEntry(string Symbol, string Name, string Keywords, string Group);

public static class EmojiCatalog
{
    private static readonly Lazy<IReadOnlyList<EmojiEntry>> Entries = new(Load);
    public static IReadOnlyList<EmojiEntry> All => Entries.Value;

    public static IReadOnlyList<EmojiEntry> Search(string query)
    {
        var words = query.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        return All.Where(e => words.All(w =>
            e.Name.Contains(w, StringComparison.OrdinalIgnoreCase) || e.Keywords.Contains(w, StringComparison.OrdinalIgnoreCase))).ToList();
    }

    /// <summary>Reads the Mac app's catalog file: "@Group" lines, then "emoji TAB name TAB keywords".</summary>
    private static List<EmojiEntry> Load()
    {
        using var reader = new StreamReader(Assembly.GetExecutingAssembly().GetManifestResourceStream("Emoji.txt")!);
        var result = new List<EmojiEntry>();
        var group = "";
        while (reader.ReadLine() is { } line)
        {
            if (line.StartsWith('@')) { group = line[1..]; continue; }
            var fields = line.Split('\t');
            if (group.Length > 0 && fields.Length >= 3) result.Add(new EmojiEntry(fields[0], fields[1], fields[2], group));
        }
        return result;
    }
}
