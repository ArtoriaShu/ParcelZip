using System.Globalization;
using System.IO.Compression;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;
using System.Xml;
using System.Xml.Linq;

namespace ParcelZip.Core.Services;

public sealed record OfficePreviewResult(
    string RenderedHtml,
    string PlainText,
    string FormatSummary,
    bool Supported);

/// <summary>
/// Pure .NET, zero-dependency preview renderer for Office (DOCX, XLSX, PPTX),
/// OpenDocument (ODT, ODS, ODP), and Rich Text Format (RTF) documents.
/// Strictly HTML-escaped and bounded against XML/ZIP bombs.
/// </summary>
public static class OfficeDocumentPreviewer
{
    private const long MaxXmlEntryBytes = 10L * 1024 * 1024;
    private const int MaxSpreadsheetRows = 300;
    private const int MaxSpreadsheetCols = 40;
    private const int MaxSheets = 12;

    public static OfficePreviewResult RenderDocument(string filePath, string extension)
    {
        var ext = extension.TrimStart('.').ToLowerInvariant();
        try
        {
            return ext switch
            {
                "docx" => RenderDocx(filePath),
                "xlsx" => RenderXlsx(filePath),
                "pptx" => RenderPptx(filePath),
                "odt" => RenderOdt(filePath),
                "ods" => RenderOds(filePath),
                "odp" => RenderOdp(filePath),
                "rtf" => RenderRtf(filePath),
                _ => new OfficePreviewResult(string.Empty, string.Empty, string.Empty, false)
            };
        }
        catch
        {
            return new OfficePreviewResult(string.Empty, string.Empty, string.Empty, false);
        }
    }

    // =========================================================================
    // DOCX (Word)
    // =========================================================================

    private static OfficePreviewResult RenderDocx(string filePath)
    {
        using var zip = ZipFile.OpenRead(filePath);
        var docEntry = zip.GetEntry("word/document.xml");
        if (docEntry is null) return new OfficePreviewResult(string.Empty, string.Empty, string.Empty, false);

        var xdoc = LoadXmlSafe(docEntry);
        XNamespace w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main";
        var body = xdoc.Root?.Element(w + "body");
        if (body is null) return new OfficePreviewResult(string.Empty, string.Empty, string.Empty, false);

        var html = new StringBuilder();
        var plain = new StringBuilder();
        html.Append("<div class=\"office-doc\">");
        int blockCount = 0;

        foreach (var node in body.Elements())
        {
            if (++blockCount > 2500)
            {
                html.Append("<p class=\"office-muted\">… (Document truncated for preview)</p>");
                break;
            }
            if (node.Name == w + "p")
            {
                var pHtml = RenderWordParagraph(node, w, plain, out string? headingTag);
                if (!string.IsNullOrWhiteSpace(pHtml))
                {
                    var tag = headingTag ?? "p";
                    html.Append('<').Append(tag).Append('>').Append(pHtml).Append("</").Append(tag).Append('>');
                }
            }
            else if (node.Name == w + "tbl")
            {
                html.Append("<div class=\"office-table-wrap\"><table class=\"office-table\">");
                int rowIdx = 0;
                foreach (var tr in node.Elements(w + "tr").Take(200))
                {
                    html.Append("<tr>");
                    string cellTag = rowIdx == 0 ? "th" : "td";
                    foreach (var tc in tr.Elements(w + "tc").Take(30))
                    {
                        var cellBuf = new StringBuilder();
                        foreach (var cp in tc.Elements(w + "p"))
                        {
                            var ch = RenderWordParagraph(cp, w, plain, out _);
                            if (cellBuf.Length > 0 && ch.Length > 0) cellBuf.Append("<br/>");
                            cellBuf.Append(ch);
                        }
                        html.Append('<').Append(cellTag).Append('>').Append(cellBuf).Append("</").Append(cellTag).Append('>');
                    }
                    html.Append("</tr>");
                    rowIdx++;
                }
                html.Append("</table></div>");
            }
        }

        html.Append("</div>");
        return new OfficePreviewResult(html.ToString(), plain.ToString(), "Word (DOCX)", true);
    }

    private static string RenderWordParagraph(XElement p, XNamespace w, StringBuilder plain, out string? headingTag)
    {
        headingTag = null;
        var pPr = p.Element(w + "pPr");
        var styleVal = pPr?.Element(w + "pStyle")?.Attribute(w + "val")?.Value;
        if (!string.IsNullOrEmpty(styleVal))
        {
            var lower = styleVal.ToLowerInvariant();
            if (lower.StartsWith("heading1") || lower == "title" || lower == "1") headingTag = "h1";
            else if (lower.StartsWith("heading2") || lower == "subtitle" || lower == "2") headingTag = "h2";
            else if (lower.StartsWith("heading3") || lower == "3") headingTag = "h3";
            else if (lower.StartsWith("heading")) headingTag = "h4";
        }

        bool isListItem = pPr?.Element(w + "numPr") is not null;
        var sb = new StringBuilder();
        if (isListItem) sb.Append("• ");

        foreach (var child in p.Elements())
        {
            if (child.Name == w + "r")
            {
                AppendWordRun(child, w, sb, plain);
            }
            else if (child.Name == w + "hyperlink")
            {
                foreach (var hr in child.Elements(w + "r")) AppendWordRun(hr, w, sb, plain);
            }
        }
        if (plain.Length > 0 && sb.Length > 0) plain.AppendLine();
        return sb.ToString();
    }

    private static void AppendWordRun(XElement r, XNamespace w, StringBuilder sb, StringBuilder plain)
    {
        var rPr = r.Element(w + "rPr");
        bool bold = rPr?.Element(w + "b") is { } bEl && bEl.Attribute(w + "val")?.Value != "0";
        bool italic = rPr?.Element(w + "i") is { } iEl && iEl.Attribute(w + "val")?.Value != "0";

        var runText = new StringBuilder();
        foreach (var part in r.Elements())
        {
            if (part.Name == w + "t") runText.Append(part.Value);
            else if (part.Name == w + "tab") runText.Append("    ");
            else if (part.Name == w + "br") runText.Append('\n');
        }
        if (runText.Length == 0) return;

        var raw = runText.ToString();
        plain.Append(raw);
        var encoded = WebUtility.HtmlEncode(raw).Replace("\n", "<br/>");
        if (bold) encoded = $"<strong>{encoded}</strong>";
        if (italic) encoded = $"<em>{encoded}</em>";
        sb.Append(encoded);
    }

    // =========================================================================
    // XLSX (Excel)
    // =========================================================================

    private static OfficePreviewResult RenderXlsx(string filePath)
    {
        using var zip = ZipFile.OpenRead(filePath);
        XNamespace ss = "http://schemas.openxmlformats.org/spreadsheetml/2006/main";
        XNamespace rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";

        // 1. Shared strings table
        var sharedStrings = new List<string>();
        var sstEntry = zip.GetEntry("xl/sharedStrings.xml");
        if (sstEntry is not null)
        {
            var sstDoc = LoadXmlSafe(sstEntry);
            foreach (var si in sstDoc.Descendants(ss + "si"))
            {
                var sb = new StringBuilder();
                foreach (var t in si.Descendants(ss + "t")) sb.Append(t.Value);
                sharedStrings.Add(sb.ToString());
            }
        }

        // 2. Workbook sheets & relationships
        var sheetList = new List<(string Name, string EntryPath)>();
        var wbEntry = zip.GetEntry("xl/workbook.xml");
        var relsEntry = zip.GetEntry("xl/_rels/workbook.xml.rels");
        var relMap = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

        if (relsEntry is not null)
        {
            var relsDoc = LoadXmlSafe(relsEntry);
            foreach (var r in relsDoc.Descendants().Where(e => e.Name.LocalName == "Relationship"))
            {
                var id = r.Attribute("Id")?.Value;
                var target = r.Attribute("Target")?.Value;
                if (!string.IsNullOrEmpty(id) && !string.IsNullOrEmpty(target))
                {
                    var norm = target.TrimStart('/');
                    if (!norm.StartsWith("xl/", StringComparison.OrdinalIgnoreCase)) norm = "xl/" + norm;
                    relMap[id] = norm;
                }
            }
        }

        if (wbEntry is not null)
        {
            var wbDoc = LoadXmlSafe(wbEntry);
            foreach (var sh in wbDoc.Descendants(ss + "sheet").Take(MaxSheets))
            {
                var name = sh.Attribute("name")?.Value ?? "Sheet";
                var rId = sh.Attribute(rel + "id")?.Value;
                if (!string.IsNullOrEmpty(rId) && relMap.TryGetValue(rId, out var path))
                {
                    sheetList.Add((name, path));
                }
            }
        }

        if (sheetList.Count == 0)
        {
            foreach (var entry in zip.Entries
                .Where(e => e.FullName.StartsWith("xl/worksheets/sheet", StringComparison.OrdinalIgnoreCase) && e.FullName.EndsWith(".xml", StringComparison.OrdinalIgnoreCase))
                .OrderBy(e => e.FullName, StringComparer.OrdinalIgnoreCase)
                .Take(MaxSheets))
            {
                sheetList.Add((Path.GetFileNameWithoutExtension(entry.Name), entry.FullName));
            }
        }

        sheetList = sheetList.Where(s => zip.GetEntry(s.EntryPath) is not null).ToList();
        if (sheetList.Count == 0) return new OfficePreviewResult(string.Empty, string.Empty, string.Empty, false);

        var html = new StringBuilder();
        var plain = new StringBuilder();
        html.Append("<div class=\"office-sheets\">");

        if (sheetList.Count > 1)
        {
            html.Append("<div class=\"sheet-tabs\">");
            for (int i = 0; i < sheetList.Count; i++)
            {
                html.Append($"<button type=\"button\" class=\"sheet-tab{(i == 0 ? " active" : "")}\" data-sheet-idx=\"{i}\">{WebUtility.HtmlEncode(sheetList[i].Name)}</button>");
            }
            html.Append("</div>");
        }

        for (int sIdx = 0; sIdx < sheetList.Count; sIdx++)
        {
            var (sheetName, entryPath) = sheetList[sIdx];
            var entry = zip.GetEntry(entryPath);
            if (entry is null) continue;

            if (plain.Length > 0) plain.AppendLine();
            plain.AppendLine($"=== {sheetName} ===");

            var sheetDoc = LoadXmlSafe(entry);
            var rowsData = new List<List<string>>();
            int maxCols = 0;

            foreach (var row in sheetDoc.Descendants(ss + "row").Take(MaxSpreadsheetRows))
            {
                var cells = new List<string>();
                foreach (var c in row.Elements(ss + "c"))
                {
                    int colIdx = ParseExcelColumnIndex(c.Attribute("r")?.Value);
                    if (colIdx < 0) colIdx = cells.Count;
                    if (colIdx >= MaxSpreadsheetCols) continue;
                    while (cells.Count < colIdx) cells.Add(string.Empty);

                    string val = ReadExcelCellValue(c, ss, sharedStrings);
                    cells.Add(val);
                }
                if (cells.Count > maxCols) maxCols = cells.Count;
                rowsData.Add(cells);
            }

            html.Append($"<div class=\"sheet-panel{(sIdx == 0 ? "" : " hidden")}\" data-sheet-panel=\"{sIdx}\">");
            if (rowsData.Count == 0)
            {
                html.Append("<div class=\"office-muted\">(Empty Sheet)</div>");
            }
            else
            {
                html.Append("<div class=\"office-table-wrap\"><table class=\"office-table spreadsheet-table\">");
                for (int r = 0; r < rowsData.Count; r++)
                {
                    html.Append("<tr>");
                    html.Append($"<td class=\"sheet-row-num\">{r + 1}</td>");
                    string tag = r == 0 ? "th" : "td";
                    var rowCells = rowsData[r];
                    for (int col = 0; col < maxCols; col++)
                    {
                        var val = col < rowCells.Count ? rowCells[col] : string.Empty;
                        html.Append('<').Append(tag).Append('>').Append(WebUtility.HtmlEncode(val)).Append("</").Append(tag).Append('>');
                        if (col > 0) plain.Append('\t');
                        plain.Append(val);
                    }
                    plain.AppendLine();
                    html.Append("</tr>");
                }
                html.Append("</table></div>");
            }
            html.Append("</div>");
        }

        html.Append("</div>");
        return new OfficePreviewResult(html.ToString(), plain.ToString(), $"Excel (XLSX · {sheetList.Count} sheets)", true);
    }

    private static string ReadExcelCellValue(XElement c, XNamespace ss, List<string> sharedStrings)
    {
        var type = c.Attribute("t")?.Value;
        if (type == "inlineStr")
        {
            var sb = new StringBuilder();
            foreach (var t in c.Descendants(ss + "t")) sb.Append(t.Value);
            return sb.ToString();
        }
        var v = c.Element(ss + "v")?.Value ?? string.Empty;
        if (type == "s" && int.TryParse(v, NumberStyles.Integer, CultureInfo.InvariantCulture, out int idx) &&
            idx >= 0 && idx < sharedStrings.Count)
        {
            return sharedStrings[idx];
        }
        if (type == "b") return v == "1" ? "TRUE" : "FALSE";
        return v;
    }

    private static int ParseExcelColumnIndex(string? cellRef)
    {
        if (string.IsNullOrEmpty(cellRef)) return -1;
        int col = 0;
        bool any = false;
        foreach (char ch in cellRef)
        {
            if (ch is >= 'A' and <= 'Z') { col = col * 26 + (ch - 'A' + 1); any = true; }
            else if (ch is >= 'a' and <= 'z') { col = col * 26 + (ch - 'a' + 1); any = true; }
            else break;
        }
        return any ? col - 1 : -1;
    }

    // =========================================================================
    // PPTX (PowerPoint)
    // =========================================================================

    private static OfficePreviewResult RenderPptx(string filePath)
    {
        using var zip = ZipFile.OpenRead(filePath);
        XNamespace a = "http://schemas.openxmlformats.org/drawingml/2006/main";

        var slides = zip.Entries
            .Where(e => Regex.IsMatch(e.FullName, @"^ppt/slides/slide\d+\.xml$", RegexOptions.IgnoreCase))
            .OrderBy(e => ExtractSlideNumber(e.FullName))
            .Take(100)
            .ToList();

        if (slides.Count == 0) return new OfficePreviewResult(string.Empty, string.Empty, string.Empty, false);

        var html = new StringBuilder();
        var plain = new StringBuilder();
        html.Append("<div class=\"office-slides\">");

        for (int i = 0; i < slides.Count; i++)
        {
            var xdoc = LoadXmlSafe(slides[i]);
            var lines = new List<string>();
            foreach (var p in xdoc.Descendants(a + "p"))
            {
                var sb = new StringBuilder();
                foreach (var t in p.Descendants(a + "t")) sb.Append(t.Value);
                var line = sb.ToString().Trim();
                if (!string.IsNullOrEmpty(line)) lines.Add(line);
            }

            html.Append("<div class=\"slide-card\">");
            html.Append($"<div class=\"slide-badge\">Slide {i + 1} / {slides.Count}</div>");
            if (lines.Count == 0)
            {
                html.Append("<div class=\"office-muted\">(Visual / Empty Slide)</div>");
            }
            else
            {
                html.Append($"<h3 class=\"slide-title\">{WebUtility.HtmlEncode(lines[0])}</h3>");
                plain.AppendLine($"--- Slide {i + 1}: {lines[0]} ---");
                if (lines.Count > 1)
                {
                    html.Append("<ul class=\"slide-list\">");
                    for (int k = 1; k < lines.Count; k++)
                    {
                        html.Append($"<li>{WebUtility.HtmlEncode(lines[k])}</li>");
                        plain.AppendLine(lines[k]);
                    }
                    html.Append("</ul>");
                }
            }
            html.Append("</div>");
        }

        html.Append("</div>");
        return new OfficePreviewResult(html.ToString(), plain.ToString(), $"PowerPoint (PPTX · {slides.Count} slides)", true);
    }

    private static int ExtractSlideNumber(string path)
    {
        var m = Regex.Match(path, @"slide(\d+)\.xml$", RegexOptions.IgnoreCase);
        return m.Success && int.TryParse(m.Groups[1].Value, out int n) ? n : int.MaxValue;
    }

    // =========================================================================
    // OpenDocument (ODT / ODS / ODP)
    // =========================================================================

    private static OfficePreviewResult RenderOdt(string filePath)
    {
        using var zip = ZipFile.OpenRead(filePath);
        var entry = zip.GetEntry("content.xml");
        if (entry is null) return new OfficePreviewResult(string.Empty, string.Empty, string.Empty, false);
        var xdoc = LoadXmlSafe(entry);
        XNamespace text = "urn:oasis:names:tc:opendocument:xmlns:text:1.0";

        var html = new StringBuilder("<div class=\"office-doc\">");
        var plain = new StringBuilder();
        foreach (var el in xdoc.Descendants().Where(e => e.Name == text + "h" || e.Name == text + "p").Take(2500))
        {
            var val = el.Value.Trim();
            if (string.IsNullOrEmpty(val)) continue;
            plain.AppendLine(val);
            if (el.Name == text + "h")
                html.Append($"<h2>{WebUtility.HtmlEncode(val)}</h2>");
            else
                html.Append($"<p>{WebUtility.HtmlEncode(val)}</p>");
        }
        html.Append("</div>");
        return new OfficePreviewResult(html.ToString(), plain.ToString(), "OpenDocument Text (ODT)", true);
    }

    private static OfficePreviewResult RenderOds(string filePath)
    {
        using var zip = ZipFile.OpenRead(filePath);
        var entry = zip.GetEntry("content.xml");
        if (entry is null) return new OfficePreviewResult(string.Empty, string.Empty, string.Empty, false);
        var xdoc = LoadXmlSafe(entry);
        XNamespace table = "urn:oasis:names:tc:opendocument:xmlns:table:1.0";
        var sheets = xdoc.Descendants(table + "table").Take(MaxSheets).ToList();
        if (sheets.Count == 0) return new OfficePreviewResult(string.Empty, string.Empty, string.Empty, false);

        var html = new StringBuilder("<div class=\"office-sheets\">");
        var plain = new StringBuilder();
        if (sheets.Count > 1)
        {
            html.Append("<div class=\"sheet-tabs\">");
            for (int i = 0; i < sheets.Count; i++)
            {
                var name = sheets[i].Attribute(table + "name")?.Value ?? $"Sheet {i + 1}";
                html.Append($"<button type=\"button\" class=\"sheet-tab{(i == 0 ? " active" : "")}\" data-sheet-idx=\"{i}\">{WebUtility.HtmlEncode(name)}</button>");
            }
            html.Append("</div>");
        }
        for (int sIdx = 0; sIdx < sheets.Count; sIdx++)
        {
            html.Append($"<div class=\"sheet-panel{(sIdx == 0 ? "" : " hidden")}\" data-sheet-panel=\"{sIdx}\"><div class=\"office-table-wrap\"><table class=\"office-table spreadsheet-table\">");
            int rIdx = 0;
            foreach (var row in sheets[sIdx].Elements(table + "table-row").Take(MaxSpreadsheetRows))
            {
                html.Append($"<tr><td class=\"sheet-row-num\">{rIdx + 1}</td>");
                string tag = rIdx == 0 ? "th" : "td";
                int col = 0;
                foreach (var cell in row.Elements(table + "table-cell"))
                {
                    int rep = int.TryParse(cell.Attribute(table + "number-columns-repeated")?.Value, out int n) ? Math.Min(n, MaxSpreadsheetCols - col) : 1;
                    var val = cell.Value.Trim();
                    if (string.IsNullOrEmpty(val) && rep > 8) break;
                    for (int k = 0; k < rep && col < MaxSpreadsheetCols; k++, col++)
                    {
                        html.Append('<').Append(tag).Append('>').Append(WebUtility.HtmlEncode(val)).Append("</").Append(tag).Append('>');
                        if (col > 0) plain.Append('\t');
                        plain.Append(val);
                    }
                }
                plain.AppendLine();
                html.Append("</tr>");
                rIdx++;
            }
            html.Append("</table></div></div>");
        }
        html.Append("</div>");
        return new OfficePreviewResult(html.ToString(), plain.ToString(), "OpenDocument Spreadsheet (ODS)", true);
    }

    private static OfficePreviewResult RenderOdp(string filePath)
    {
        using var zip = ZipFile.OpenRead(filePath);
        var entry = zip.GetEntry("content.xml");
        if (entry is null) return new OfficePreviewResult(string.Empty, string.Empty, string.Empty, false);
        var xdoc = LoadXmlSafe(entry);
        XNamespace draw = "urn:oasis:names:tc:opendocument:xmlns:drawing:1.0";
        XNamespace text = "urn:oasis:names:tc:opendocument:xmlns:text:1.0";
        var pages = xdoc.Descendants(draw + "page").Take(100).ToList();
        if (pages.Count == 0) return new OfficePreviewResult(string.Empty, string.Empty, string.Empty, false);

        var html = new StringBuilder("<div class=\"office-slides\">");
        var plain = new StringBuilder();
        for (int i = 0; i < pages.Count; i++)
        {
            var lines = pages[i].Descendants(text + "p").Select(p => p.Value.Trim()).Where(s => s.Length > 0).ToList();
            html.Append($"<div class=\"slide-card\"><div class=\"slide-badge\">Slide {i + 1} / {pages.Count}</div>");
            if (lines.Count > 0)
            {
                html.Append($"<h3 class=\"slide-title\">{WebUtility.HtmlEncode(lines[0])}</h3>");
                plain.AppendLine($"--- Slide {i + 1}: {lines[0]} ---");
                if (lines.Count > 1)
                {
                    html.Append("<ul class=\"slide-list\">");
                    for (int k = 1; k < lines.Count; k++)
                    {
                        html.Append($"<li>{WebUtility.HtmlEncode(lines[k])}</li>");
                        plain.AppendLine(lines[k]);
                    }
                    html.Append("</ul>");
                }
            }
            html.Append("</div>");
        }
        html.Append("</div>");
        return new OfficePreviewResult(html.ToString(), plain.ToString(), "OpenDocument Presentation (ODP)", true);
    }

    // =========================================================================
    // RTF (Rich Text Format)
    // =========================================================================

    private static OfficePreviewResult RenderRtf(string filePath)
    {
        const int MaxRtfBytes = 2 * 1024 * 1024;
        string raw;
        using (var fs = File.OpenRead(filePath))
        {
            int toRead = (int)Math.Min(fs.Length, MaxRtfBytes);
            var buf = new byte[toRead];
            int offset = 0;
            while (offset < toRead)
            {
                int r = fs.Read(buf, offset, toRead - offset);
                if (r <= 0) break;
                offset += r;
            }
            raw = Encoding.Latin1.GetString(buf, 0, offset);
        }
        if (!raw.TrimStart().StartsWith("{\\rtf", StringComparison.OrdinalIgnoreCase))
            return new OfficePreviewResult(string.Empty, string.Empty, string.Empty, false);

        Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
        int codePage = 1252;
        var cpMatch = Regex.Match(raw.AsSpan(0, Math.Min(raw.Length, 512)).ToString(), @"\\ansicpg(\d+)");
        if (cpMatch.Success && int.TryParse(cpMatch.Groups[1].Value, out int parsedCp)) codePage = parsedCp;
        Encoding enc;
        try { enc = Encoding.GetEncoding(codePage); } catch { enc = Encoding.UTF8; }

        var skipDestinations = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "fonttbl", "colortbl", "stylesheet", "info", "pict", "object", "header", "footer",
            "headerl", "headerr", "headerf", "footerl", "footerr", "footerf", "listtable",
            "listoverridetable", "revtbl", "rsidtbl", "generator", "xmlnstbl", "datastore", "themedata", "colorschememapping"
        };

        var plain = new StringBuilder();
        var stack = new Stack<(bool Skip, int Uc)>();
        bool skipping = false;
        int uc = 1;
        var hexBuf = new List<byte>();

        void FlushHex()
        {
            if (hexBuf.Count == 0) return;
            if (!skipping) plain.Append(enc.GetString(hexBuf.ToArray()));
            hexBuf.Clear();
        }

        int i = 0;
        int len = Math.Min(raw.Length, 2 * 1024 * 1024);
        while (i < len)
        {
            char ch = raw[i];
            if (ch == '{')
            {
                FlushHex();
                stack.Push((skipping, uc));
                i++;
            }
            else if (ch == '}')
            {
                FlushHex();
                if (stack.Count > 0) (skipping, uc) = stack.Pop();
                i++;
            }
            else if (ch == '\\')
            {
                i++;
                if (i >= len) break;
                char next = raw[i];
                if (next == '\'')
                {
                    if (i + 2 < len && byte.TryParse(raw.AsSpan(i + 1, 2), NumberStyles.HexNumber, CultureInfo.InvariantCulture, out byte hb))
                    {
                        hexBuf.Add(hb);
                        i += 3;
                        continue;
                    }
                    i++;
                }
                else
                {
                    FlushHex();
                    if (next is '\\' or '{' or '}')
                    {
                        if (!skipping) plain.Append(next);
                        i++;
                    }
                    else if (next == '*')
                    {
                        skipping = true;
                        i++;
                    }
                    else if (next == '~')
                    {
                        if (!skipping) plain.Append(' ');
                        i++;
                    }
                    else if (next is '\r' or '\n')
                    {
                        if (!skipping) plain.AppendLine();
                        i++;
                    }
                    else if (char.IsLetter(next))
                    {
                        int start = i;
                        while (i < len && char.IsLetter(raw[i])) i++;
                        string word = raw[start..i];
                        bool neg = false;
                        if (i < len && raw[i] == '-') { neg = true; i++; }
                        int numStart = i;
                        while (i < len && char.IsDigit(raw[i])) i++;
                        int? param = i > numStart && int.TryParse(raw[numStart..i], out int pn) ? (neg ? -pn : pn) : null;
                        if (i < len && raw[i] == ' ') i++;

                        if (skipDestinations.Contains(word))
                        {
                            skipping = true;
                        }
                        else if (!skipping)
                        {
                            if (word is "par" or "line") plain.AppendLine();
                            else if (word == "tab") plain.Append('\t');
                            else if (word == "uc" && param.HasValue) uc = Math.Max(0, param.Value);
                            else if (word == "u" && param.HasValue)
                            {
                                int code = param.Value < 0 ? param.Value + 65536 : param.Value;
                                if (code is >= 0 and <= 0xFFFF) plain.Append((char)code);
                                // Skip replacement fallback bytes/chars safely without crossing group braces or counting newlines
                                int toSkip = uc;
                                while (toSkip > 0 && i < len)
                                {
                                    char sc = raw[i];
                                    if (sc is '{' or '}') break;
                                    if (sc is '\r' or '\n') { i++; continue; }
                                    if (sc == '\\')
                                    {
                                        if (i + 3 < len && raw[i + 1] == '\'') i += 4;
                                        else if (i + 1 < len && raw[i + 1] is '\\' or '{' or '}' or '~') i += 2;
                                        else break;
                                    }
                                    else
                                    {
                                        i++;
                                    }
                                    toSkip--;
                                }
                            }
                        }
                    }
                    else
                    {
                        i++;
                    }
                }
            }
            else if (ch is '\r' or '\n')
            {
                i++;
            }
            else
            {
                FlushHex();
                if (!skipping) plain.Append(ch);
                i++;
            }
        }
        FlushHex();

        var text = plain.ToString().Trim();
        var paragraphs = text.Split(["\r\n", "\n"], StringSplitOptions.None);
        var html = new StringBuilder("<div class=\"office-doc\">");
        foreach (var para in paragraphs)
        {
            if (string.IsNullOrWhiteSpace(para)) continue;
            html.Append($"<p>{WebUtility.HtmlEncode(para)}</p>");
        }
        html.Append("</div>");
        return new OfficePreviewResult(html.ToString(), text, "Rich Text (RTF)", true);
    }

    // =========================================================================
    // Helpers
    // =========================================================================

    private static XDocument LoadXmlSafe(ZipArchiveEntry entry)
    {
        if (entry.Length > MaxXmlEntryBytes)
            throw new InvalidOperationException("XML entry exceeds preview safety limit.");
        using var stream = entry.Open();
        using var ms = new MemoryStream();
        var buf = new byte[16384];
        long total = 0;
        int read;
        while ((read = stream.Read(buf, 0, buf.Length)) > 0)
        {
            total += read;
            if (total > MaxXmlEntryBytes) throw new InvalidOperationException("XML entry exceeds preview safety limit.");
            ms.Write(buf, 0, read);
        }
        ms.Position = 0;
        var settings = new XmlReaderSettings
        {
            DtdProcessing = DtdProcessing.Prohibit,
            XmlResolver = null,
            MaxCharactersInDocument = MaxXmlEntryBytes
        };
        using var reader = XmlReader.Create(ms, settings);
        return XDocument.Load(reader, LoadOptions.None);
    }
}
