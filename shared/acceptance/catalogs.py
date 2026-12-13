"""Check generated macOS and Windows catalogs against their platform-specific sources on macOS."""
import json
from pathlib import Path
import runpy
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]


def main() -> int:
    mac = runpy.run_path(str(ROOT / "shared/tools/generate-lproj.py"))
    win = runpy.run_path(str(ROOT / "windows/scripts/generate-win-assets.py"))
    languages = mac["LANGS"]
    translated = [lang for lang in languages if lang != "zh-Hans"]
    specs = mac["extract_format_types"]
    mac_source = mac["TRANSLATIONS"]
    win_source = {**mac_source, **win["WINDOWS_EXTRA_TRANSLATIONS"]}
    win["verify_windows_localization"](win_source)
    failed = False
    for language in languages:
        strings = mac["OUT_DIR"] / (language + ".lproj") / "Localizable.strings"
        tables = [
            ("mac", mac_source, json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", strings]))),
            ("win", win_source, json.loads((win["L10N_OUT"] / (language + ".json")).read_text(encoding="utf-8"))),
        ]
        for platform, source, table in tables:
            errors = list(source.keys() ^ table.keys())
            for key, values in source.items():
                expected = key if language == "zh-Hans" else values[translated.index(language)]
                value = table.get(key, "")
                if value != expected or not value.strip() or specs(value) != specs(key):
                    errors.append(key)
            print("FAIL" if errors else "PASS", platform, language, len(table), "keys", errors)
            failed |= bool(errors)

    # Also verify ShellExt LocalizedMenuStrings.hpp matches all SHELL_MENU_KEYS across 8 languages
    hpp_path = win["SHELLEXT_DIR"] / "LocalizedMenuStrings.hpp"
    hpp_text = hpp_path.read_text(encoding="utf-8")
    hpp_errors = []
    lang_idx = {"en": 0, "zh-Hant": 1, "ja": 2, "ko": 3, "de": 4, "fr": 5, "es": 6}
    for language in languages:
        for _, zh_key in win["SHELL_MENU_KEYS"]:
            expected = zh_key if language == "zh-Hans" else win_source[zh_key][lang_idx[language]]
            escaped = f'L"{win["cpp_escape_wide"](expected)}"'
            if escaped not in hpp_text:
                hpp_errors.append(f"{language}:{zh_key}")
    print("FAIL" if hpp_errors else "PASS", "shellext", "all", len(win["SHELL_MENU_KEYS"]) * len(languages), "entries", hpp_errors)
    failed |= bool(hpp_errors)
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
