using System.Text.Json;
using ParcelZip.Core.Localization;

namespace ParcelZip.App;

internal sealed record StableRelease(string Current, string Tag, bool Newer, List<string> Names, List<string> Links)
{
    internal static StableRelease Match(JsonElement data, Version current)
    {
        var tag = data.GetProperty("tag_name").GetString();
        if (data.GetProperty("draft").GetBoolean() || data.GetProperty("prerelease").GetBoolean() ||
            tag == null || !tag.StartsWith('v') || !Version.TryParse(tag[1..], out var version) ||
            version.Build < 0 || version.Revision >= 0 || tag != "v" + version)
            throw new InvalidDataException();
        var newer = version > new Version(current.ToString(3));
        const string root = "https://github.com/ArtoriaShu/ParcelZip/releases/";
        var assets = data.GetProperty("assets").EnumerateArray().Select(a => a.GetProperty("name").GetString()).ToHashSet();
        var links = new List<string>();
        links.Add(root + "tag/" + tag);
        var names = new List<string> { L10n.S("发布说明") };
        if (newer)
        {
            foreach (var suffix in new[] { "setup.exe", "portable.zip", "lightweight.zip" })
            {
                string file = $"ParcelZip-{version}-windows-x64-{suffix}";
                if (!assets.Contains(file)) continue;
                links.Add(root + "download/" + tag + "/" + file);
                names.Add(file);
            }
        }
        return new StableRelease(current.ToString(3), tag, newer, names, links);
    }
}
