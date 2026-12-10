#!/usr/bin/env python3
"""Draw the README feature diagrams (zh + en).

    python3 docs/tools/make_images.py

Writes docs/images/{nested-unpack,polyglot-repair,context-menus}-{en,zh}.svg. Icons, colours and
fonts come from site/tools/make_workspace.py, so the diagrams match the website's window
illustration (which the README uses as its hero image). Menu labels follow the strings in
macos/ParcelZipFinderSync/FinderSync.swift.
"""
import html
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "site" / "tools"))
import make_workspace as ws  # noqa: E402

OUT = ROOT / "docs" / "images"
FONT, INK, MUT, FAINT, LINE, BG2, BLUE, BLUE_T = ws.FONT, ws.INK, ws.MUT, ws.FAINT, ws.LINE, ws.BG2, ws.BLUE, ws.BLUE_T
ORANGE, ORANGE_T, ORANGE_L, ORANGE_D = "#C2410C", "#FFEDD5", "#FDBA74", "#9A3412"
GREEN, GREEN_T, GREEN_L = "#15803D", "#DCFCE7", "#86EFAC"
W = 1080

ws.ICONS.update({
    "check.circle": '<circle cx="12" cy="12" r="8.5"/><path d="m8.3 12.3 2.5 2.5 5-5.2"/>',
    "eye": '<path d="M2.8 12S6.2 5.8 12 5.8 21.2 12 21.2 12 17.8 18.2 12 18.2 2.8 12 2.8 12z"/><circle cx="12" cy="12" r="2.8"/>',
})


def icon(name, x, y, size=16, color=INK, width=1.7, fill="none"):
    return ws.icon(name, x, y, size, color, width, fill)


def t(x, y, s, size=12, color=INK, weight=400, anchor="start", mono=False):
    return ws.t(x, y, html.escape(s, quote=False), size, color, weight, anchor, mono)


def width_of(s, size):
    """Rough text width: CJK glyphs are square, Latin (semibold) averages ~0.6 em."""
    return sum(size if ord(c) > 0x2E80 else size * 0.6 for c in s)


def frame(h, title, sub):
    return [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {h}" width="{W}" height="{h}">',
            '<defs><filter id="sh" x="-10%" y="-10%" width="120%" height="130%"><feDropShadow dx="0" dy="6" stdDeviation="8" flood-color="#0F172A" flood-opacity=".12"/></filter></defs>',
            f'<rect x=".5" y=".5" width="{W - 1}" height="{h - 1}" rx="16" fill="#F7F8FA" stroke="{LINE}"/>',
            t(32, 48, title, 20, INK, 700), t(32, 74, sub, 13, MUT)]


def pill(x, y, label, fill, color, size=11):
    w = width_of(label, size) + 20
    return f'<rect x="{x}" y="{y}" width="{w:.0f}" height="20" rx="10" fill="{fill}"/>' + t(x + 10, y + 14, label, size, color, 600)


# --------------------------------------------------------------------------- nested unpack
NESTED = {
    "en": dict(title="Archives inside archives, unwrapped in one click",
               sub="Step into any layer to browse it, or extract every layer straight to the innermost files. Intermediate archives are cleaned up.",
               layer="Layer {}", result="Result",
               cards=[("film", "Demo_Pack.mp4", "MP4 video · hidden ZIP64"), ("box", "payload.zip", "ZIP · AES-256"),
                      ("box", "inner.7z", "7z · LZMA2"), ("folder", "Demo_Pack", "412 files · nothing left over")],
               browse="Browse layer by layer", orr="or", button="Extract All Nested Layers"),
    "zh": dict(title="压缩包套压缩包，一键解到最里层",
               sub="可以逐层进入浏览，也可以把所有层级一次解压到底，直接得到最里层的文件，中间压缩包自动清理。",
               layer="第 {} 层", result="结果",
               cards=[("film", "Demo_Pack.mp4", "MP4 视频 · 藏有 ZIP64"), ("box", "payload.zip", "ZIP · AES-256"),
                      ("box", "inner.7z", "7z · LZMA2"), ("folder", "Demo_Pack", "412 个文件 · 不留中间文件")],
               browse="逐层浏览", orr="或", button="逐层解压全部内容"),
}


def nested(lang):
    L = NESTED[lang]
    h = 316
    o = frame(h, L["title"], L["sub"])
    cw, gap, y, ch = 224, 40, 100, 112
    styles = [("#FFF7ED", ORANGE_L, ORANGE_T, ORANGE, ORANGE, ORANGE), ("#FFFFFF", LINE, "#EAF1FE", BLUE, BLUE, MUT),
              ("#FFFFFF", LINE, "#EAF1FE", BLUE, BLUE, MUT), ("#F0FDF4", GREEN_L, GREEN_T, GREEN, GREEN, GREEN)]
    for i, (ic, name, detail) in enumerate(L["cards"]):
        x = 32 + i * (cw + gap)
        fill, stroke, tag_fill, tag_ink, ic_ink, det_ink = styles[i]
        o.append(f'<rect x="{x + .5}" y="{y + .5}" width="{cw}" height="{ch}" rx="12" fill="{fill}" stroke="{stroke}" stroke-width="1.2"/>')
        o.append(pill(x + 16, y + 16, L["result"] if i == 3 else L["layer"].format(i + 1), tag_fill, tag_ink))
        if i == 3:
            o.append(icon("check.circle", x + cw - 36, y + 14, 22, GREEN, 1.9, GREEN_T))
        o.append(icon(ic, x + 16, y + 48, 20, ic_ink, 1.8, "#DCFCE7" if i == 3 else "none"))
        o.append(t(x + 46, y + 64, name, 15, INK, 650))
        o.append(t(x + 16, y + 94, detail, 12, det_ink, 500))
        if i < 3:
            ax = x + cw + 8
            col = ORANGE_L if i == 0 else "#93A3B8"
            o.append(f'<path d="M{ax} {y + 56}h{gap - 18}" stroke="{col}" stroke-width="2" stroke-linecap="round"/>'
                     f'<path d="m{ax + gap - 22} {y + 51} 6 5-6 5" fill="none" stroke="{col}" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>')
    # bottom bar: breadcrumb like the app, then the one-click action
    by = 232
    o.append(f'<rect x="32.5" y="{by + .5}" width="1015" height="52" rx="12" fill="#FFFFFF" stroke="{LINE}"/>')
    o.append(t(52, by + 31, L["browse"], 12.5, MUT, 500))
    x = 52 + width_of(L["browse"], 12.5) + 16
    w = width_of("Demo_Pack.mp4", 11.5) + 38
    o.append(f'<rect x="{x}" y="{by + 15}" width="{w:.0f}" height="22" rx="11" fill="{ORANGE_T}"/>')
    o.append(icon("film", x + 8, by + 19, 14, ORANGE))
    o.append(t(x + 28, by + 30.5, "Demo_Pack.mp4", 11.5, ORANGE, 600))
    x += w + 8
    o.append(icon("chev.right", x, by + 20, 12, FAINT, 2))
    x += 18
    w = width_of("payload.zip", 11.5) + 22
    o.append(f'<rect x="{x}" y="{by + 15}" width="{w:.0f}" height="22" rx="11" fill="#EEF0F3"/>' + t(x + 11, by + 30.5, "payload.zip", 11.5, INK, 600))
    x += w + 8
    o.append(icon("chev.right", x, by + 20, 12, FAINT, 2))
    x += 18
    w = width_of("inner.7z", 11.5) + 22
    o.append(f'<rect x="{x}" y="{by + 15}" width="{w:.0f}" height="22" rx="11" fill="#1F2328"/>' + t(x + 11, by + 30.5, "inner.7z", 11.5, "#FFFFFF", 600))
    bw = width_of(L["button"], 12.5) + 52
    bx = 1032 - bw
    o.append(t(bx - 14, by + 31, L["orr"], 12.5, FAINT, 500, "end"))
    o.append(f'<rect x="{bx:.0f}" y="{by + 12}" width="{bw:.0f}" height="28" rx="14" fill="{BLUE}"/>')
    o.append(icon("arrow.down.circle", bx + 14, by + 18, 16, "#FFFFFF", 1.8))
    o.append(t(bx + 38, by + 30.5, L["button"], 12.5, "#FFFFFF", 600))
    o.append('</svg>')
    return "\n".join(o) + "\n"


# --------------------------------------------------------------------------- disguised archives
POLY = {
    "en": dict(title="Disguised archives open without renaming",
               sub="ParcelZip checks the end of a file for a hidden archive, so .mp4, .jpg and extensionless files open as they are.",
               file="Demo_Pack.mp4", size="1.68 GB",
               video=("MP4 video data", "Left untouched"), hidden=("Hidden ZIP64 archive", "781 MB · 412 files"),
               tail="Found from the end of the file, usually under 1 ms",
               cards=[("eye", BLUE, "#EAF1FE", "Open directly", ("Browse, preview and extract the hidden", "files. No renaming, no copy first.")),
                      ("wrench", ORANGE, ORANGE_T, "Strip & Repair", ("Removes the video data and fixes offsets,", "leaving a clean .zip any tool can open.")),
                      ("shield", GREEN, GREEN_T, "Test Integrity", ("Checks the CRC of every file, so you", "know the hidden archive is complete."))],
               foot="Also finds ZIP, 7z and RAR behind .jpg, .png, .gif or files with no extension. Office files such as .docx are never mistaken for archives."),
    "zh": dict(title="伪装的压缩包，不改后缀直接打开",
               sub="ParcelZip 会检查文件末尾是否藏着压缩包，.mp4、.jpg 和没有后缀的文件都能原样打开。",
               file="Demo_Pack.mp4", size="1.68 GB",
               video=("MP4 视频数据", "原样保留"), hidden=("隐藏的 ZIP64 压缩包", "781 MB · 412 个文件"),
               tail="从文件末尾定位，通常不到 1 毫秒",
               cards=[("eye", BLUE, "#EAF1FE", "直接打开", ("直接浏览、预览、解压里面的文件，", "不用改后缀，也不用先复制一份。")),
                      ("wrench", ORANGE, ORANGE_T, "剥离修复", ("去掉前面的视频数据并校正偏移，", "得到任何工具都能打开的干净 .zip。")),
                      ("shield", GREEN, GREEN_T, "测试完整性", ("逐个校验文件 CRC，", "确认隐藏的压缩包完整无损。"))],
               foot="同样能识别藏在 .jpg、.png、.gif 或无后缀文件里的 ZIP、7z、RAR；.docx 等 Office 文档不会被误判为压缩包。"),
}


def polyglot(lang):
    L = POLY[lang]
    h = 404
    o = frame(h, L["title"], L["sub"])
    o.append(icon("film", 32, 99, 16, ORANGE))
    o.append(f'<text x="54" y="112" font-size="13" font-family="{FONT}"><tspan font-weight="650" fill="{INK}">{L["file"]}</tspan>'
             f'<tspan dx="8" fill="{MUT}">· {L["size"]}</tspan></text>')
    y, bh = 124, 60
    vw = 520
    o.append(f'<rect x="32.5" y="{y + .5}" width="{vw}" height="{bh}" rx="10" fill="{ORANGE_T}" stroke="{ORANGE_L}" stroke-width="1.2"/>')
    o.append(t(32 + vw / 2, y + 27, L["video"][0], 14, ORANGE_D, 650, "middle"))
    o.append(t(32 + vw / 2, y + 46, L["video"][1], 12, ORANGE, 500, "middle"))
    hx, hw, tw = 32 + vw + 8, 1016 - vw - 8, 64
    o.append(f'<rect x="{hx + .5}" y="{y + .5}" width="{hw}" height="{bh}" rx="10" fill="{BLUE_T}" stroke="#93B4F5" stroke-width="1.2"/>')
    o.append(f'<path d="M{hx + hw - tw} {y + 1}h{tw - 10}a10 10 0 0 1 10 10v{bh - 20}a10 10 0 0 1-10 10h-{tw - 10}z" fill="#BFD3FA"/>')
    o.append(f'<path d="M{hx + hw - tw + .5} {y + 1}v{bh}" stroke="#93B4F5"/>')
    o.append(t(hx + (hw - tw) / 2, y + 27, L["hidden"][0], 14, "#1E40AF", 650, "middle"))
    o.append(t(hx + (hw - tw) / 2, y + 46, L["hidden"][1], 12, BLUE, 500, "middle"))
    o.append(t(hx + hw - tw / 2, y + 35, "EOCD", 11, "#1E40AF", 600, "middle", True))
    # pointer from the tail block to its caption
    px = hx + hw - tw / 2
    o.append(f'<path d="M{px} {y + bh + 5}v10" stroke="{GREEN}" stroke-width="1.8" stroke-linecap="round"/>'
             f'<path d="m{px - 4} {y + bh + 10} 4-5 4 5" fill="none" stroke="{GREEN}" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/>')
    o.append(t(hx + hw, y + bh + 32, L["tail"], 12, GREEN, 600, "end"))
    cy, chh, gap = 236, 124, 20
    cw = (1016 - 2 * gap) / 3
    for i, (ic, ink, tint, title, lines) in enumerate(L["cards"]):
        x = 32 + i * (cw + gap)
        o.append(f'<rect x="{x + .5:.1f}" y="{cy + .5}" width="{cw:.1f}" height="{chh}" rx="12" fill="#FFFFFF" stroke="{LINE}"/>')
        o.append(f'<circle cx="{x + 36:.1f}" cy="{cy + 36}" r="18" fill="{tint}"/>')
        o.append(icon(ic, x + 26, cy + 26, 20, ink, 1.8))
        o.append(t(x + 66, cy + 41, title, 15, INK, 650))
        for j, line in enumerate(lines):
            o.append(t(x + 20, cy + 80 + j * 21, line, 12.5, MUT))
    o.append(t(32, 386, L["foot"], 12, MUT))
    o.append('</svg>')
    return "\n".join(o) + "\n"


# --------------------------------------------------------------------------- context menus
MENUS = {
    "en": dict(title="Right-click menus in Finder and Explorer",
               sub="Two layouts, switchable in Settings; Windows 11 Explorer offers the same. Disguised videos and images get hidden-archive actions.",
               native=("Open", "Quick Look", "Copy"), rc="Right-click",
               left=dict(name="Group under one submenu", tag="Recommended", file=("box", "photos.zip"),
                         main=["ParcelZip"],
                         sub=["Open in ParcelZip", "*Smart Extract Here", "Extract Here", "Extract to Named Folder", "Extract To…",
                              "Test Integrity", "Repair Archive"]),
               right=dict(name="Show common actions at the top level", tag=None, file=("film", "Demo_Pack.mp4"),
                          main=["Open in ParcelZip", "!Smart Extract (Hidden Archive)", "More ParcelZip Actions"],
                          sub=["Remove Prepended Data & Repair…", "Test Hidden Archive Integrity", "-", "Compress to .zip",
                               "Compress to .7z", "Pack Uncompressed (.zip Store)", "Add to Archive…"])),
    "zh": dict(title="访达与资源管理器右键菜单",
               sub="两种布局，可在设置中切换，Windows 11 资源管理器同样支持；伪装成视频、图片的压缩包会显示专属操作。",
               native=("打开", "快速查看", "拷贝"), rc="右键点按",
               left=dict(name="收进一个子菜单", tag="推荐", file=("box", "photos.zip"),
                         main=["ParcelZip"],
                         sub=["用 ParcelZip 打开", "*智能解压到此处", "解压到当前文件夹", "解压到同名文件夹", "解压到…", "测试完整性", "修复压缩包"]),
               right=dict(name="在顶层显示常用操作", tag=None, file=("film", "Demo_Pack.mp4"),
                          main=["用 ParcelZip 打开", "!智能解压（隐藏压缩包）", "更多 ParcelZip 操作"],
                          sub=["移除前置数据并修复…", "测试隐藏包完整性", "-", "压缩为 .zip", "压缩为 .7z", "无损仅存储打包 (.zip)", "添加到压缩包…"])),
}
ROW, PAD, SEP = 24, 6, 9


def menu_height(items):
    return PAD * 2 + sum(SEP if s == "-" else ROW for s in items)


def menu(x, y, w, items, parent_label=None):
    """Draw a Finder-style menu. '*' = hover row, '!' = hidden-archive row, '-' = separator.
    The row matching parent_label is the open submenu. Returns the y of that row."""
    o = [f'<rect x="{x}" y="{y}" width="{w}" height="{menu_height(items)}" rx="10" fill="#FFFFFF" stroke="#D9DDE3" filter="url(#sh)"/>']
    cy, parent_y = y + PAD, None
    for s in items:
        if s == "-":
            o.append(f'<path d="M{x + 12} {cy + SEP / 2 + .5}h{w - 24}" stroke="{LINE}"/>')
            cy += SEP
            continue
        kind, label = (s[0], s[1:]) if s[0] in "*!" else ("", s)
        ink = INK
        if label == parent_label:
            parent_y = cy
            o.append(f'<rect x="{x + 5}" y="{cy}" width="{w - 10}" height="{ROW}" rx="6" fill="{BLUE}"/>')
            o.append(icon("box", x + 14, cy + 5, 14, "#FFFFFF", 1.7))
            o.append(t(x + 36, cy + 16.5, label, 12.5, "#FFFFFF", 600))
            o.append(icon("chev.right", x + w - 24, cy + 6, 12, "#FFFFFF", 2))
            cy += ROW
            continue
        if kind == "*":
            o.append(f'<rect x="{x + 5}" y="{cy}" width="{w - 10}" height="{ROW}" rx="6" fill="#EAF1FE"/>')
            ink = BLUE
        elif kind == "!":
            o.append(f'<rect x="{x + 5}" y="{cy}" width="{w - 10}" height="{ROW}" rx="6" fill="{ORANGE_T}"/>')
            ink = ORANGE
        o.append(t(x + 14, cy + 16.5, label, 12.5, ink, 600 if kind else 400))
        cy += ROW
    return "\n".join(o), parent_y


def menus(lang):
    L = MENUS[lang]
    h = 452
    o = frame(h, L["title"], L["sub"])
    for col, x0, mw, sw in (("left", 32, 196, 236), ("right", 556, 238, 252)):
        C = L[col]
        o.append(t(x0, 114, C["name"], 13.5, INK, 650))
        if C["tag"]:
            o.append(pill(x0 + width_of(C["name"], 13.5) + 10, 100, C["tag"], "#EAF1FE", BLUE))
        o.append(t(x0, 140, L["rc"], 12, MUT))
        fx = x0 + width_of(L["rc"], 12) + 8
        o.append(icon(C["file"][0], fx, 128, 15, ORANGE if C["file"][0] == "film" else BLUE))
        o.append(t(fx + 20, 140, C["file"][1], 12, INK, 600))
        parent = C["main"][-1]
        items = [L["native"][0], L["native"][1], "-", *C["main"], "-", L["native"][2]]
        svg, py = menu(x0, 156, mw, items, parent)
        o.append(svg)
        sub_svg, _ = menu(x0 + mw - 8, py - PAD, sw, C["sub"])
        o.append(sub_svg)
    o.append('</svg>')
    return "\n".join(o) + "\n"


if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    for lang in ("en", "zh"):
        for name, fn in (("nested-unpack", nested), ("polyglot-repair", polyglot), ("context-menus", menus)):
            path = OUT / f"{name}-{lang}.svg"
            path.write_text(fn(lang), encoding="utf-8")
            print(f"wrote {path.relative_to(ROOT)}")
