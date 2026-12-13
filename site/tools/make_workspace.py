#!/usr/bin/env python3
"""Draw the ParcelZip main-window illustration used on the website (zh + en).

    python3 site/tools/make_workspace.py

Writes site/src/assets/workspace-zh.svg and workspace-en.svg. Every icon is a vector path in one
stroke style (no emoji or symbol glyphs), so the picture renders the same on every system.
The layout follows the macOS 1.3.9 window: grouped toolbar, folder tree, file list, preview pane.
"""
import pathlib

OUT = pathlib.Path(__file__).resolve().parent.parent / "src" / "assets"
W, H = 1120, 680
FONT = "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'PingFang SC', 'Hiragino Sans GB', 'Microsoft YaHei', 'Segoe UI', sans-serif"
MONO = "ui-monospace, 'SF Mono', Menlo, Consolas, monospace"
INK, MUT, FAINT, LINE, BG2 = "#1F2328", "#6B7280", "#9CA3AF", "#E5E7EB", "#F4F5F7"
BLUE, BLUE_T = "#2563EB", "#DCE7FB"

TEXT = {
    "zh": dict(sub="ZIP64 · 2.46 GB", extract="解压", root="Demo_Pack.mp4", f1="精选原图", f2="RAW 底片", f3="说明文档",
               chips=("ZIP", "ZIP64"), size="包体积 2.46 GB", filter="筛选文件名", cols=("名称", "原始大小", "压缩后", "方式"),
               pv="快速预览", openapp="用默认应用打开", info=(("分辨率", "3,840 × 2,560 像素"), ("原始大小", "18.4 MB"), ("压缩后", "18.1 MB (98%)"), ("方式", "AES-256 Deflate"), ("CRC32", "A64047C3")),
               banner="检测到伪装 ZIP（MP4 视频）· 偏移 1.45 MB", fix="剥离修复", count="共 128 个文件 · 2.48 GB  ·  已选 1 项（18.4 MB）"),
    "en": dict(sub="ZIP64 · 2.46 GB", extract="Extract", root="Demo_Pack.mp4", f1="photos", f2="raw_shots", f3="docs",
               chips=("ZIP", "ZIP64"), size="Archive 2.46 GB", filter="Filter files", cols=("Name", "Original", "Packed", "Method"),
               pv="Quick Look", openapp="Open with Default App", info=(("Resolution", "3,840 × 2,560 px"), ("Original", "18.4 MB"), ("Packed", "18.1 MB (98%)"), ("Method", "AES-256 Deflate"), ("CRC32", "A64047C3")),
               banner="Disguised ZIP found (MP4 video) · offset 1.45 MB", fix="Strip", count="128 files · 2.48 GB  ·  1 selected (18.4 MB)"),
}

# 24-unit icon paths, drawn with a round stroke
ICONS = {
    "sidebar.left": '<rect x="3" y="5" width="18" height="14" rx="3"/><path d="M9 5v14"/>',
    "sidebar.right": '<rect x="3" y="5" width="18" height="14" rx="3"/><path d="M15 5v14"/>',
    "folder": '<path d="M3 7.5a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/>',
    "folder.plus": '<path d="M3 7.5a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/><path d="M12 10.5v6M9 13.5h6"/>',
    "arrow.down.circle": '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5v8.5M8.5 12.5 12 16l3.5-3.5"/>',
    "shield": '<path d="M12 3.2 19 6v5.2c0 4.4-2.9 7.9-7 9.6-4.1-1.7-7-5.2-7-9.6V6z"/><path d="m8.8 12.2 2.2 2.2 4.3-4.4"/>',
    "wrench": '<path d="M14.6 4.2a4.6 4.6 0 0 0-5.5 6L3.8 15.5a1.9 1.9 0 0 0 2.7 2.7l5.3-5.3a4.6 4.6 0 0 0 6-5.5l-2.6 2.6-2.4-.3-.3-2.4z"/>',
    "doc.plus": '<path d="M6.5 3h7l4.5 4.5V21h-11.5z"/><path d="M13.5 3v4.5H18M12 11v6M9 14h6"/>',
    "trash": '<path d="M4.5 7h15M9.5 7V4.5h5V7M6.5 7l1 13h9l1-13M10.2 11v5.5M13.8 11v5.5"/>',
    "book": '<path d="M6.5 3.5H18v14H7a2 2 0 0 0-2 2V5a1.5 1.5 0 0 1 1.5-1.5zM5 19.5a2 2 0 0 0 2 2h11v-4"/><path d="M9.5 12l2.5-5.5 2.5 5.5M10.4 10.2h3.2"/>',
    "chev.down": '<path d="m7.5 10 4.5 4.5 4.5-4.5"/>',
    "chev.right": '<path d="m10 7.5 4.5 4.5-4.5 4.5"/>',
    "chev.left": '<path d="M14 7.5 9.5 12l4.5 4.5"/>',
    "search": '<circle cx="11" cy="11" r="6"/><path d="m15.5 15.5 4 4"/>',
    "lock": '<rect x="6" y="11" width="12" height="9" rx="2"/><path d="M8.5 11V8.5a3.5 3.5 0 0 1 7 0V11"/>',
    "more": '<circle cx="12" cy="12" r="8.5"/>',
    "film": '<rect x="3.5" y="6" width="17" height="12" rx="2.5"/><path d="M8 6v12M16 6v12M3.5 10h4.5M3.5 14h4.5M16 10h4.5M16 14h4.5"/>',
    "box": '<path d="M3.5 4.5h17v4h-17zM5 8.5h14V19a1.5 1.5 0 0 1-1.5 1.5h-11A1.5 1.5 0 0 1 5 19zM10 12h4"/>',
    "doc": '<path d="M6.5 3h7l4.5 4.5V21h-11.5z"/><path d="M13.5 3v4.5H18M9 12.5h6M9 16h6"/>',
    "photo": '<rect x="3.5" y="5" width="17" height="14" rx="2.5"/><path d="m3.5 16 5-5 4 4 3-3 5 5"/><circle cx="15.5" cy="9.3" r="1.4"/>',
    "open.app": '<rect x="3.5" y="5" width="13" height="13" rx="3"/><path d="M12 3.5h8.5V12M20.5 3.5 11 13"/>',
    "sparkle": '<path d="M12 3.5 13.7 9 19 10.5 13.7 12 12 17.5 10.3 12 5 10.5 10.3 9z"/>',
}


def icon(name, x, y, size=16, color=INK, width=1.7, fill="none"):
    s = size / 24
    extra = ""
    if name == "more":
        extra = "".join(f'<circle cx="{cx}" cy="12" r="1.25" fill="{color}" stroke="none"/>' for cx in (8, 12, 16))
    return (f'<g transform="translate({x} {y}) scale({s:.4f})" fill="{fill}" stroke="{color}" stroke-width="{width / s:.2f}" '
            f'stroke-linecap="round" stroke-linejoin="round">{ICONS[name]}{extra}</g>')


def t(x, y, s, size=12, color=INK, weight=400, anchor="start", mono=False):
    fam = MONO if mono else FONT
    a = f' text-anchor="{anchor}"' if anchor != "start" else ""
    return f'<text x="{x}" y="{y}" font-size="{size}" font-weight="{weight}" fill="{color}" font-family="{fam}"{a}>{s}</text>'


def capsule(x, w, fill="#FFFFFF", stroke="#DFE3E8"):
    return f'<rect x="{x}" y="12" width="{w}" height="28" rx="14" fill="{fill}" stroke="{stroke}"/>'


def draw(lang):
    L = TEXT[lang]
    o = []
    o.append(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}">')
    o.append('<defs><linearGradient id="sky" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#1E3A5F"/><stop offset=".6" stop-color="#3B82A6"/><stop offset="1" stop-color="#F6C794"/></linearGradient>'
             f'<clipPath id="win"><rect width="{W}" height="{H}" rx="12"/></clipPath><clipPath id="art"><rect x="780" y="104" width="320" height="213" rx="10"/></clipPath></defs>')
    o.append('<g clip-path="url(#win)">')
    o.append(f'<rect width="{W}" height="{H}" fill="#FFFFFF"/>')
    # ---- toolbar
    o.append(f'<rect width="{W}" height="52" fill="#F7F8FA"/><path d="M0 52.5H{W}" stroke="{LINE}"/>')
    for i, c in enumerate(("#FF5F57", "#FEBC2E", "#28C840")):
        o.append(f'<circle cx="{20 + i * 20}" cy="26" r="6" fill="{c}"/>')
    o.append(capsule(84, 104))
    for i, n in enumerate(("sidebar.left", "folder", "folder.plus")):
        o.append(icon(n, 96 + i * 32, 18, 16, "#3F4650"))
    o.append(t(206, 24, "Demo_Pack.mp4", 13, INK, 650))
    o.append(t(206, 40, L["sub"], 11, FAINT))
    o.append(capsule(728, 92, BLUE, BLUE))
    o.append(icon("arrow.down.circle", 742, 18, 16, "#FFFFFF", 1.8))
    o.append(t(764, 30.5, L["extract"], 12.5, "#FFFFFF", 600))
    o.append(capsule(828, 68))
    o.append(icon("shield", 840, 18, 16, "#3F4650"))
    o.append(icon("wrench", 870, 18, 16, "#3F4650"))
    o.append(capsule(904, 68))
    o.append(icon("doc.plus", 916, 18, 16, "#3F4650"))
    o.append(icon("trash", 946, 18, 16, "#3F4650"))
    o.append(capsule(980, 80))
    o.append(icon("book", 992, 18, 16, "#3F4650"))
    o.append(t(1013, 30.5, "GBK", 12, INK, 600))
    o.append(icon("chev.down", 1042, 21, 10, MUT, 1.8))
    o.append(capsule(1068, 36, "#EAF1FE", "#C9DBFB"))
    o.append(icon("sidebar.right", 1078, 18, 16, BLUE))
    # ---- sidebar
    o.append(f'<rect y="53" width="232" height="595" fill="{BG2}"/><path d="M232.5 53V648" stroke="{LINE}"/>')
    o.append(t(18, 78, "ARCHIVE" if lang == "en" else "压缩包", 10.5, FAINT, 600))
    rows = [(0, "box", L["root"], "128", False, "down"), (1, "folder", L["f1"], "96", True, "down"), (2, "folder", L["f2"], "24", False, None),
            (1, "folder", L["f3"], "8", False, "right"), (1, "box", "payload.zip", "23", False, "down"), (2, "box", "inner.7z", "17", False, "right")]
    for i, (ind, ic, name, n, sel, chev) in enumerate(rows):
        y = 88 + i * 30
        if sel:
            o.append(f'<rect x="8" y="{y}" width="216" height="26" rx="7" fill="{BLUE_T}"/>')
        x = 14 + ind * 16
        if chev:
            o.append(icon("chev." + chev, x, y + 8, 10, MUT, 2))
        o.append(icon(ic, x + 14, y + 5, 16, BLUE, 1.7, "#DCE7FB" if ic == "folder" and sel else "none"))
        o.append(t(x + 36, y + 17.5, name, 12.5, INK, 600 if sel else 400))
        rw = 22 + len(n) * 3
        rx = 218 - rw
        o.append(f'<rect x="{rx}" y="{y + 6}" width="{rw}" height="15" rx="7.5" fill="{"#C9DBFB" if sel else "#E6E8EC"}"/>')
        o.append(t(f"{rx + rw / 2:g}", y + 17, n, 10, "#41618F" if sel else MUT, 600, "middle"))
    o.append(f'<path d="M0 586.5H232" stroke="{LINE}"/>')
    cx = 16
    for c in L["chips"]:
        w = 14 + len(c) * 7
        o.append(f'<rect x="{cx}" y="600" width="{w}" height="18" rx="9" fill="{"#DCE7FB" if c == "ZIP" else "#E6E8EC"}"/>')
        o.append(t(cx + w / 2, 613, c, 10, "#41618F" if c == "ZIP" else MUT, 600, "middle"))
        cx += w + 6
    o.append(t(16, 636, L["size"], 11, MUT))
    # ---- file list
    o.append(f'<path d="M232 92.5H760" stroke="{LINE}"/>')
    o.append(icon("chev.left", 244, 64, 14, MUT, 2))
    pw = 142
    o.append(f'<rect x="266" y="60" width="{pw}" height="22" rx="11" fill="#FFEDD5"/>')
    o.append(icon("film", 274, 64, 14, "#C2410C", 1.7))
    o.append(t(294, 75.5, "Demo_Pack.mp4", 11.5, "#C2410C", 600))
    o.append(icon("chev.right", 414, 65, 12, FAINT, 2))
    o.append(t(432, 75.5, L["f1"], 12, INK, 600))
    o.append(f'<rect x="596" y="59" width="152" height="24" rx="8" fill="{BG2}" stroke="{LINE}"/>')
    o.append(icon("search", 604, 64, 14, FAINT, 1.8))
    o.append(t(624, 75.5, L["filter"], 11.5, FAINT))
    o.append(t(738, 75.5, "⌘F", 10.5, FAINT, 400, "end"))
    hx = (268, 560, 636, 660)
    o.append(t(hx[0], 110, L["cols"][0], 11, MUT, 600))
    o.append(t(hx[1], 110, L["cols"][1], 11, MUT, 600, "end"))
    o.append(t(hx[2], 110, L["cols"][2], 11, MUT, 600, "end"))
    o.append(t(hx[3], 110, L["cols"][3], 11, MUT, 600))
    o.append(f'<path d="M244 118.5H748" stroke="{LINE}"/>')
    files = [("folder", L["f2"], "—", "—", "Store", False), ("photo", "cover_preview.jpg", "2.4 MB", "2.3 MB", "AES-256", True),
             ("photo", "studio_frame_002.jpg", "18.4 MB", "18.1 MB", "AES-256", True), ("photo", "studio_frame_003.jpg", "21.6 MB", "21.3 MB", "AES-256", True),
             ("photo", "studio_frame_004.jpg", "19.2 MB", "18.9 MB", "AES-256", True), ("photo", "studio_frame_005.jpg", "24.8 MB", "24.5 MB", "AES-256", True),
             ("photo", "studio_frame_006.jpg", "20.3 MB", "20.0 MB", "AES-256", True), ("photo", "studio_frame_007.jpg", "17.9 MB", "17.6 MB", "AES-256", True),
             ("photo", "studio_frame_008.jpg", "22.4 MB", "22.1 MB", "AES-256", True), ("photo", "studio_frame_009.jpg", "18.8 MB", "18.5 MB", "AES-256", True),
             ("photo", "studio_frame_010.jpg", "23.1 MB", "22.8 MB", "AES-256", True), ("photo", "studio_frame_011.jpg", "19.6 MB", "19.3 MB", "AES-256", True),
             ("photo", "studio_frame_012.jpg", "21.0 MB", "20.7 MB", "AES-256", True),
             ("doc", "notes_metadata.md", "14 KB", "4 KB", "Deflate", False)]
    for i, (ic, name, a, b, m, lock) in enumerate(files):
        y = 124 + i * 30
        sel = i == 2
        fg, sub = ("#FFFFFF", "#DCE7FB") if sel else (INK, MUT)
        if sel:
            o.append(f'<rect x="244" y="{y}" width="504" height="28" rx="7" fill="{BLUE}"/>')
        o.append(icon(ic, 252, y + 6, 16, "#FFFFFF" if sel else (BLUE if ic == "folder" else "#7A8594"), 1.6, "none"))
        o.append(t(276, y + 18.5, name, 12.5, fg, 600 if sel else 400))
        if lock:
            o.append(icon("lock", 470, y + 8, 12, sub, 1.8))
        o.append(t(hx[1], y + 18.5, a, 12, fg, 400, "end"))
        o.append(t(hx[2], y + 18.5, b, 12, sub, 400, "end"))
        o.append(t(hx[3], y + 18.5, m, 12, sub))
    # ---- preview pane
    o.append(f'<path d="M760.5 53V648" stroke="{LINE}"/>')
    o.append(t(780, 77, L["pv"], 13, INK, 650))
    bx = 780 + (78 if lang == "en" else 62)
    o.append(f'<rect x="{bx}" y="63" width="54" height="19" rx="9.5" fill="#EAF1FE"/>')
    o.append(t(bx + 27, 76.5, "2 / 128", 10.5, BLUE, 600, "middle"))
    o.append(icon("more", 1080, 62, 20, MUT, 1.6))
    o.append('<g clip-path="url(#art)"><rect x="780" y="104" width="320" height="213" fill="url(#sky)"/>'
             '<circle cx="958" cy="176" r="34" fill="#F4EEE3"/>'
             '<path d="M780 268 846 206 904 250 968 188 1040 246 1100 212V317H780z" fill="#2B4A66" opacity=".85"/>'
             '<path d="M780 292 868 238 940 280 1010 240 1100 286V317H780z" fill="#0F1E33"/>'
             '<path d="M906 296h60M916 304h40" stroke="#E7B97B" stroke-width="2" stroke-linecap="round" opacity=".8"/></g>')
    o.append('<rect x="1002" y="290" width="90" height="19" rx="9.5" fill="#FFFFFF" opacity=".92"/>')
    o.append(t(1047, 303.5, "3,840 × 2,560", 10.5, INK, 600, "middle"))
    o.append(t(780, 348, "studio_frame_002.jpg", 13, INK, 650))
    for i, (k, v) in enumerate(L["info"]):
        y = 374 + i * 23
        o.append(t(780, y, k, 11.5, MUT))
        o.append(t(872, y, v, 11.5, INK, 500, "start", k == "CRC32"))
    o.append(f'<rect x="780" y="514" width="320" height="30" rx="8" fill="{BG2}" stroke="{LINE}"/>')
    o.append(f'<text x="948" y="533.5" font-size="12" font-weight="500" fill="{INK}" font-family="{FONT}" text-anchor="middle">{L["openapp"]}</text>')
    o.append(icon("open.app", 790, 521, 16, MUT))
    o.append(f'<path d="M772 574.5H1108" stroke="{LINE}"/>')
    for i in range(5):
        x = 782 + i * 64
        sel = i == 1
        o.append(f'<rect x="{x}" y="590" width="56" height="40" rx="6" fill="{["#3B5B7A", "#2E557B", "#6E8FA8", "#4C6E8C", "#8FA6B8"][i]}"/>')
        o.append(f'<path d="M{x} 618l14-10 12 8 10-7 20 13v8H{x}z" fill="#0F1E33" opacity=".55"/>')
        if sel:
            o.append(f'<rect x="{x - 2.5}" y="587.5" width="61" height="45" rx="8" fill="none" stroke="{BLUE}" stroke-width="2"/>')
    # ---- status bar
    o.append(f'<rect y="648" width="{W}" height="32" fill="#F7F8FA"/><path d="M0 648.5H{W}" stroke="{LINE}"/>')
    o.append(icon("sparkle", 14, 657, 15, "#C2410C", 1.6, "#FDBA74"))
    o.append(f'<text x="35" y="668.5" font-size="11" font-weight="500" fill="#9A3412" font-family="{FONT}">{L["banner"]}'
             f'<tspan dx="10" font-weight="650" fill="#C2410C" text-decoration="underline">{L["fix"]}</tspan></text>')
    o.append(t(W - 16, 668.5, L["count"], 11, MUT, 400, "end"))
    o.append('</g>')
    o.append(f'<rect x=".5" y=".5" width="{W - 1}" height="{H - 1}" rx="11.5" fill="none" stroke="#D5DAE1"/>')
    o.append('</svg>')
    return "\n".join(o) + "\n"


if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    for lang in TEXT:
        (OUT / f"workspace-{lang}.svg").write_text(draw(lang), encoding="utf-8")
        print(f"wrote {OUT / f'workspace-{lang}.svg'}")
