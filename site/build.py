#!/usr/bin/env python3
"""Build the ParcelZip website into site/dist/.

    python3 site/build.py            # build from the release snapshot in site/release.json
    python3 site/build.py --fetch    # refresh site/release.json from the latest GitHub release, then build

Only the Python standard library is used. Set GITHUB_TOKEN (or GH_TOKEN) to avoid API rate limits.
"""
import argparse
import datetime
import html as htmllib
import json
import os
import pathlib
import re
import shutil
import struct
import sys
import urllib.request

SITE = pathlib.Path(__file__).resolve().parent
REPO_ROOT = SITE.parent
SRC = SITE / "src"
DIST = SITE / "dist"
RELEASE_FILE = SITE / "release.json"
GITHUB_REPO = "ArtoriaShu/ParcelZip"
SITE_URL = "https://artoriashu.github.io/ParcelZip/"  # canonical address, used for og:url / og:image
LANGS = ["en", "zh-Hans", "zh-Hant", "ja", "ko", "de", "fr", "es"]
# Release asset suffix for each download the site links to.
KINDS = {
    "dmg": "-arm64.dmg",
    "setup": "-windows-x64-setup.exe",
    "portable": "-windows-x64-portable.zip",
    "lightweight": "-windows-x64-lightweight.zip",
}
# Folders under src/assets/ that the page uses: real app captures, the web encodes of the promo film,
# and the app icon (from macos/Resources/AppIcon.icns) for the first-launch guide.
ASSETS = ["shot", "film", "brand"]
IN_ACTIONS = os.environ.get("GITHUB_ACTIONS") == "true"


def warn(msg):
    print(f"::warning::{msg}" if IN_ACTIONS else f"warning: {msg}", file=sys.stderr)


def fail(msg):
    print(f"::error::{msg}" if IN_ACTIONS else f"error: {msg}", file=sys.stderr)
    sys.exit(1)


def api_get(url, accept="application/vnd.github+json"):
    req = urllib.request.Request(url, headers={"Accept": accept, "User-Agent": "parcelzip-site-build"})
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(req, timeout=30) as resp:
        return resp.read()


def fetch_latest_release():
    rel = json.loads(api_get(f"https://api.github.com/repos/{GITHUB_REPO}/releases/latest"))
    version = rel["tag_name"].removeprefix("v")
    by_name = {a["name"]: a for a in rel["assets"]}
    assets = {}
    for kind, suffix in KINDS.items():
        name = f"ParcelZip-{version}{suffix}"
        asset = by_name.get(name)
        if asset is None:
            fail(f"release {rel['tag_name']} has no asset named {name}")
        sha = (asset.get("digest") or "").removeprefix("sha256:")
        if not re.fullmatch(r"[0-9a-f]{64}", sha):
            # Older API responses have no digest; fall back to the published .sha256 file.
            side = by_name.get(f"{name}.sha256")
            if side is None:
                fail(f"no SHA-256 available for {name}")
            sha = api_get(side["url"], accept="application/octet-stream").decode().split()[0].lower()
        assets[kind] = {"name": name, "url": asset["browser_download_url"], "bytes": asset["size"], "sha256": sha}
    return {"version": version, "date": rel["published_at"][:10], "assets": assets}


def human_size(n):
    return f"{n / 1048576:.1f} MB"


def check_i18n(locales):
    base = locales["en"]
    for lang, data in locales.items():
        missing = sorted(set(base["ui"]) - set(data["ui"]))
        if missing:
            fail(f"{lang}.json is missing ui keys: {', '.join(missing)}")
        for section in ("it", "al"):
            if len(data.get(section, [])) != len(base[section]):
                fail(f"{lang}.json has {len(data.get(section, []))} '{section}' entries, en.json has {len(base[section])}")


def prefill(html, ui, release):
    """Write the English copy into the page markup, so crawlers, link previews and visitors without JavaScript
    see real headings, descriptions and download buttons. The page script still switches to the visitor's language."""
    date = datetime.date.fromisoformat(release["date"])
    date_text = f"{date:%B} {date.day}, {date.year}"

    def text(key):
        if key not in ui:
            fail(f"missing English text for {key}")
        return ui[key].replace("{rel}", release["version"]).replace("{date}", date_text)

    # Only translate markup. JavaScript templates use their own bindings.
    head, sep, tail = html.partition('<script>\nconst I18N=')
    if not sep:
        fail("cannot locate the language data script")
    head = re.sub(r'(<(\w+)\b[^<>]*\sdata-t="([^"]+)"[^<>]*>)(</\2>)',
                  lambda m: m.group(1) + htmllib.escape(text(m.group(3)), quote=False) + m.group(4), head)
    head = re.sub(r'(<(\w+)\b[^<>]*\sdata-h="([^"]+)"[^<>]*>)(</\2>)',
                  lambda m: m.group(1) + text(m.group(3)) + m.group(4), head)

    def label(m):
        tag, key = m.group(0), m.group(1)
        value = htmllib.escape(text(key), quote=True)
        if " aria-label=" in tag:
            return re.sub(r'aria-label="[^"]*"', lambda _: f'aria-label="{value}"', tag)
        return tag[:-1] + f' aria-label="{value}">'

    head = re.sub(r'<[^<>]*\sdata-a="([^"]+)"[^<>]*>', label, head)
    return head + sep + tail


def build(release):
    html = (SRC / "index.html").read_text(encoding="utf-8")
    locales = {lang: json.loads((SRC / "i18n" / f"{lang}.json").read_text(encoding="utf-8")) for lang in LANGS}
    check_i18n(locales)

    versions = re.search(r"const VER=\[(.*?)\];", html).group(1)
    timeline = [v.strip(" '") for v in versions.split(",") if v.strip() != "null"]
    if len(locales["en"]["it"]) != len(timeline) + 1:
        fail(f"the timeline lists {len(timeline)} releases but en.json has {len(locales['en']['it'])} 'it' entries (expected {len(timeline) + 1})")
    if timeline[-1] != release["version"]:
        warn(f"latest release is {release['version']} but the site timeline ends at {timeline[-1]}. "
             f"Downloads are up to date; add {release['version']} to VER/ITT/ITD in site/src/index.html and to 'it' in every site/src/i18n/*.json.")

    rel_js = {"v": release["version"], "date": release["date"],
              "a": {k: {"url": a["url"], "size": human_size(a["bytes"]), "name": a["name"]} for k, a in release["assets"].items()}}

    def asset_field(m):
        kind, field = m.group(1), m.group(2)
        a = release["assets"][kind]
        return human_size(a["bytes"]) if field == "size" else a[field]

    html = re.sub(r"\{\{A:(\w+):(\w+)\}\}", asset_field, html)
    html = html.replace("{{V}}", release["version"])
    html = html.replace("{{SITE}}", SITE_URL)
    html = html.replace("{{LANGS}}", json.dumps(LANGS))
    html = prefill(html, locales["en"]["ui"], release)
    html = html.replace("{{REL}}", json.dumps(rel_js, ensure_ascii=False, separators=(",", ":")).replace("</", "<\\/"))
    html = html.replace("{{I18N}}", json.dumps(locales, ensure_ascii=False, separators=(",", ":")).replace("</", "<\\/"))
    leftover = re.findall(r"\{\{[A-Z][^}]*\}\}", html)
    if leftover:
        fail(f"unfilled placeholders: {sorted(set(leftover))}")

    # The metadata must match the image served by Pages.
    with (SRC / "assets/brand/og.png").open("rb") as image:
        header = image.read(24)
    if (not header.startswith(b"\x89PNG\r\n\x1a\n") or header[12:16] != b"IHDR"
            or header[16:24] != struct.pack(">II", 1200, 630)):
        fail("assets/brand/og.png must be a 1200 × 630 PNG")

    if DIST.exists():
        shutil.rmtree(DIST)
    (DIST / "assets").mkdir(parents=True)
    (DIST / "index.html").write_text(html, encoding="utf-8")
    for name in ASSETS:
        shutil.copytree(SRC / "assets" / name, DIST / "assets" / name)
    print(f"built {DIST.relative_to(REPO_ROOT)}/index.html for ParcelZip {release['version']} ({release['date']}), {len(html) // 1024} KB")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--fetch", action="store_true", help="refresh release.json from the latest GitHub release first")
    args = parser.parse_args()
    if args.fetch:
        release = fetch_latest_release()
        RELEASE_FILE.write_text(json.dumps(release, indent=2) + "\n", encoding="utf-8")
        print(f"fetched release {release['version']} ({release['date']})")
    elif RELEASE_FILE.exists():
        release = json.loads(RELEASE_FILE.read_text(encoding="utf-8"))
    else:
        fail("site/release.json not found; run with --fetch")
    build(release)


if __name__ == "__main__":
    main()
