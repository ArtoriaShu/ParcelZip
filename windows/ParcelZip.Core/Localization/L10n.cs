using System.Collections.Concurrent;
using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace ParcelZip.Core.Localization;

public enum AppLanguage
{
    System,
    En,
    ZhHans,
    ZhHant,
    Ja,
    Ko,
    De,
    Fr,
    Es
}

public static class AppLanguageHelper
{
    public static readonly AppLanguage[] All = Enum.GetValues<AppLanguage>();

    public static string ToCode(this AppLanguage language) => language switch
    {
        AppLanguage.System => "system",
        AppLanguage.En => "en",
        AppLanguage.ZhHans => "zh-Hans",
        AppLanguage.ZhHant => "zh-Hant",
        AppLanguage.Ja => "ja",
        AppLanguage.Ko => "ko",
        AppLanguage.De => "de",
        AppLanguage.Fr => "fr",
        AppLanguage.Es => "es",
        _ => "system"
    };

    public static AppLanguage Parse(string? raw) => raw?.Trim() switch
    {
        "en" => AppLanguage.En,
        "zh-Hans" => AppLanguage.ZhHans,
        "zh-Hant" => AppLanguage.ZhHant,
        "ja" => AppLanguage.Ja,
        "ko" => AppLanguage.Ko,
        "de" => AppLanguage.De,
        "fr" => AppLanguage.Fr,
        "es" => AppLanguage.Es,
        _ => AppLanguage.System
    };

    public static string DisplayName(this AppLanguage language) => language switch
    {
        AppLanguage.System => L10n.S("跟随系统"),
        AppLanguage.En => "English",
        AppLanguage.ZhHans => "简体中文",
        AppLanguage.ZhHant => "繁體中文",
        AppLanguage.Ja => "日本語",
        AppLanguage.Ko => "한국어",
        AppLanguage.De => "Deutsch",
        AppLanguage.Fr => "Français",
        AppLanguage.Es => "Español",
        _ => "English"
    };
}

public static partial class L10n
{
    private static readonly object SyncLock = new();
    private static AppLanguage _currentLanguage = AppLanguage.System;
    private static readonly ConcurrentDictionary<string, Dictionary<string, string>> CatalogCache = new(StringComparer.OrdinalIgnoreCase);

    public static event Action? LanguageChanged;

    public static AppLanguage CurrentLanguage
    {
        get { lock (SyncLock) return _currentLanguage; }
    }

    public static void SetLanguage(AppLanguage language)
    {
        bool changed;
        lock (SyncLock)
        {
            changed = _currentLanguage != language;
            _currentLanguage = language;
        }
        if (changed)
        {
            LanguageChanged?.Invoke();
        }
    }

    public static string ResolvedLanguageCode(AppLanguage? preference = null)
    {
        var lang = preference ?? CurrentLanguage;
        if (lang != AppLanguage.System)
        {
            return lang.ToCode();
        }

        var cultureName = CultureInfo.CurrentUICulture.Name.ToLowerInvariant();
        if (cultureName.StartsWith("zh-hant") || cultureName.StartsWith("zh-tw") ||
            cultureName.StartsWith("zh-hk") || cultureName.StartsWith("zh-mo"))
        {
            return "zh-Hant";
        }
        if (cultureName.StartsWith("zh")) return "zh-Hans";
        if (cultureName.StartsWith("ja")) return "ja";
        if (cultureName.StartsWith("ko")) return "ko";
        if (cultureName.StartsWith("de")) return "de";
        if (cultureName.StartsWith("fr")) return "fr";
        if (cultureName.StartsWith("es")) return "es";
        if (cultureName.StartsWith("en")) return "en";
        return "en";
    }

    public static CultureInfo CurrentCulture
    {
        get
        {
            try
            {
                return CultureInfo.GetCultureInfo(ResolvedLanguageCode());
            }
            catch
            {
                return CultureInfo.InvariantCulture;
            }
        }
    }

    public static string S(string key)
    {
        var code = ResolvedLanguageCode();
        if (TryGetCatalog(code, out var dict) && dict.TryGetValue(key, out var translated))
        {
            return translated;
        }
        if (!string.Equals(code, "en", StringComparison.OrdinalIgnoreCase) &&
            TryGetCatalog("en", out var enDict) && enDict.TryGetValue(key, out var enVal))
        {
            return enVal;
        }
        return key;
    }

    public static Dictionary<string, string> GetCurrentCatalog()
    {
        var code = ResolvedLanguageCode();
        var merged = new Dictionary<string, string>(StringComparer.Ordinal);
        if (TryGetCatalog("en", out var enDict))
        {
            foreach (var kv in enDict) merged[kv.Key] = kv.Value;
        }
        if (TryGetCatalog(code, out var dict))
        {
            foreach (var kv in dict) merged[kv.Key] = kv.Value;
        }
        return merged;
    }

    /// <summary>
    /// Formats printf-style strings (%@, %d, %llu, %.2f, etc.) matching macOS Localizable.strings catalogs.
    /// </summary>
    public static string F(string key, params object?[] args)
    {
        var template = S(key);
        return FormatPrintf(template, CurrentCulture, args);
    }

    [GeneratedRegex(@"%(?:(?<pos>\d+)\$)?(?<flags>[-+ #0]*)(?<width>\d+)?(?:\.(?<prec>\d+))?(?:ll|l|h)?(?<spec>[@duifxXs%])")]
    private static partial Regex PrintfTokenRegex();

    public static string FormatPrintf(string template, CultureInfo culture, params object?[] args)
    {
        int nextIndex = 0;
        return PrintfTokenRegex().Replace(template, match =>
        {
            var spec = match.Groups["spec"].Value;
            if (spec == "%") return "%";

            int idx = match.Groups["pos"].Success
                ? int.Parse(match.Groups["pos"].Value, CultureInfo.InvariantCulture) - 1
                : nextIndex++;

            if (idx < 0 || idx >= args.Length) return match.Value;
            var arg = args[idx];

            return spec switch
            {
                "@" or "s" => Convert.ToString(arg, culture) ?? string.Empty,
                "d" or "i" => Convert.ToInt64(arg, CultureInfo.InvariantCulture).ToString(culture),
                "u" => Convert.ToUInt64(arg, CultureInfo.InvariantCulture).ToString(culture),
                "x" => Convert.ToUInt64(arg, CultureInfo.InvariantCulture).ToString("x", CultureInfo.InvariantCulture),
                "X" => Convert.ToUInt64(arg, CultureInfo.InvariantCulture).ToString("X", CultureInfo.InvariantCulture),
                "f" => FormatFloat(arg, match.Groups["prec"].Value, culture),
                _ => Convert.ToString(arg, culture) ?? string.Empty
            };
        });
    }

    private static string FormatFloat(object? arg, string precision, CultureInfo culture)
    {
        var value = Convert.ToDouble(arg, CultureInfo.InvariantCulture);
        int digits = int.TryParse(precision, out var p) ? p : 6;
        return value.ToString($"F{digits}", culture);
    }

    private static bool TryGetCatalog(string code, out Dictionary<string, string> dict)
    {
        dict = CatalogCache.GetOrAdd(code, LoadCatalog);
        return dict.Count > 0;
    }

    private static Dictionary<string, string> LoadCatalog(string code)
    {
        var candidates = new[]
        {
            Path.Combine(AppContext.BaseDirectory, "Assets", "Localization", $"{code}.json"),
            Path.Combine(AppContext.BaseDirectory, "Localization", $"{code}.json"),
            Path.Combine(Environment.CurrentDirectory, "Assets", "Localization", $"{code}.json"),
        };

        foreach (var path in candidates)
        {
            if (!File.Exists(path)) continue;
            try
            {
                var json = File.ReadAllText(path, Encoding.UTF8);
                return JsonSerializer.Deserialize<Dictionary<string, string>>(json) ?? new();
            }
            catch
            {
                // Try next candidate
            }
        }
        return new Dictionary<string, string>();
    }
}
