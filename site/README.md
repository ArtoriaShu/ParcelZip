# ParcelZip website

The product site at <https://artoriashu.github.io/ParcelZip/>: one static page, prerendered in 8 languages, built with the Python standard library and deployed to GitHub Pages by `.github/workflows/site.yml`.

## Build locally

```bash
python3 site/build.py            # build from the snapshot in site/release.json
python3 site/build.py --fetch    # refresh the snapshot from the latest GitHub release, then build
python3 -m http.server -d site/dist 8000
```

The output goes to `site/dist/` (not committed). Set `GITHUB_TOKEN` or `GH_TOKEN` to avoid API rate limits when fetching.

## Static content and sharing

The build writes one page per language: English at the root and the others in their own folder (`zh-hans/`, `zh-hant/`, `ja/`, `ko/`, `de/`, `fr/`, `es/`). Each page has its text, headings, accessible labels, title and description filled in from its `src/i18n/*.json`. It carries only its own copy plus English as the fallback. Every page also gets `hreflang` alternates, a canonical URL and `SoftwareApplication` structured data. The build writes `sitemap.xml` too; submit it in Google Search Console. A project site under `/ParcelZip/` cannot serve `robots.txt`, because that file only works at the domain root.

Keep translatable elements empty in the template. Use `data-t` for text, `data-a` for accessible names and `data-h` only for trusted markup. The page title is `meta.title`, and the description is `hero.lede`.

On a first visit, the root page sends the visitor to the page in their browser's language. The language menu remembers the reader's choice and opens that language's page at the same place. `?lang=xx` still works on any page. The two Chinese pages show the Chinese app captures and film; every other language shows the English ones (`img` in each locale).

With JavaScript disabled, check that the main download link jumps to the four packages, the checksum disclosure opens and the product film has native controls. The canonical address and social card URLs use `SITE_URL` in `build.py`. Keep `src/assets/brand/og.png` at 1200 × 630 pixels and update its alternative text in `src/index.html` if the artwork changes.

## What updates itself

On every published release, and on every push that touches `site/`, the workflow runs `build.py --fetch` and deploys. That fills in, from the latest release:

- version number and release date
- download links, file sizes and SHA-256 checksums for the DMG and the three Windows packages

## What to update by hand for a new release

The release timeline is written content, so add each release yourself:

1. In `src/index.html`, append the version to `VER` (before `null`), its change types to `ITT` (before the last entry), and its date key to `ITD` (before `'prog'`).
2. In every `src/i18n/*.json`, insert the release into `it` before the trailing "Next" entry. Update the previous release's `a` (it is no longer the current one) and the "Next" entry's `b`.
3. If the release adds a capability to the feature map, add it to `F` in `src/index.html` and to `f` in every locale. Stations sit on their line in release order, so the line grows on its own. Add it to `CORE` only if it is a headline capability, and to `LINKS` only when it really drives a feature on another line.

If the latest release is newer than the timeline, the build still deploys current downloads, prints a warning, and hides the "What's new" badge until the timeline catches up.

## Layout

| Path | Contents |
| --- | --- |
| `src/index.html` | Page template: markup, styles and scripts |
| `src/i18n/*.json` | Copy for the 8 languages (`ui` strings, features, flow, architecture, releases) |
| `release.json` | Latest release snapshot used for offline builds |
| `build.py` | Fills the template and copies `src/assets/` into `dist/assets/` |
| `src/assets/` | App screenshots, film, brand assets and workspace illustrations |
