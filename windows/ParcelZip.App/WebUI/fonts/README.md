# Bundled UI fonts

Both fonts are licensed under the SIL Open Font License 1.1 (see the OFL-*.txt files next to them).

| File | Source | Subset |
| --- | --- | --- |
| `NotoSansSC-ParcelZip.woff2` | Noto Sans SC variable (google/fonts `ofl/notosanssc/NotoSansSC[wght].ttf`) | wght 400–700; GB2312, Big5 level 1, kana, CJK punctuation and every character in the shipped UI catalogs |
| `Inter-ParcelZip.woff2` | Inter variable (google/fonts `ofl/inter/Inter[opsz,wght].ttf`) | wght 400–700, opsz 14; Latin, Latin-1, Latin Extended-A, punctuation, arrows |

Characters outside the subset fall back to the Windows system fonts. Rebuild with fontTools:
`fonttools varLib.instancer <src> wght=400:700 -o tmp.ttf` then `pyftsubset tmp.ttf --text-file=<chars> --layout-features='*' --flavor=woff2`.
After adding UI strings with characters outside GB2312 / Big5 level 1, regenerate the Noto subset so they keep the bundled face.
