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
    bool Supported,
    IReadOnlyList<string>? SheetNames = null,
    bool LazySheets = false);

public sealed record OfficeSheetPreviewResult(
    int SheetIndex,
    string SheetName,
    string PanelInnerHtml,
    string PlainText,
    bool Supported);

/// <summary>
/// Pure .NET, zero-dependency preview renderer for Office (DOCX, XLSX, PPTX),
/// OpenDocument (ODT, ODS, ODP), and Rich Text Format (RTF) documents.
/// Strictly HTML-escaped and bounded against XML/ZIP bombs.
/// </summary>
public static class OfficeDocumentPreviewer
{
    private const long MaxXmlEntryBytes = 10L * 1024 * 1024;
    private const long MaxSharedStringsXmlBytes = 50L * 1024 * 1024;
    private const long MaxPptxTotalXmlBytes = 32L * 1024 * 1024;
    private const int MaxCellChars = 4096;
    private const int MaxOutputChars = 2 * 1024 * 1024;
    private const int MaxSpreadsheetRows = 300;
    private const int MaxSpreadsheetCols = 40;
    private const int MaxSheets = 12;

    private static ZipArchive OpenZipShared(string filePath)
    {
        var fs = new FileStream(
            WindowsPathSanitizer.ToLongPath(filePath),
            FileMode.Open,
            FileAccess.Read,
            FileShare.ReadWrite | FileShare.Delete);
        try
        {
            return new ZipArchive(fs, ZipArchiveMode.Read, leaveOpen: false);
        }
        catch
        {
            fs.Dispose();
            throw;
        }
    }

    private static string TruncateCellText(string value) =>
        value.Length <= MaxCellChars ? value : value[..MaxCellChars] + "…";

    private static bool IsWordToggleEnabled(XElement? element, XNamespace w)
    {
        if (element is null) return false;
        var val = element.Attribute(w + "val")?.Value;
        return !string.Equals(val, "0", StringComparison.OrdinalIgnoreCase)
            && !string.Equals(val, "false", StringComparison.OrdinalIgnoreCase)
            && !string.Equals(val, "off", StringComparison.OrdinalIgnoreCase);
    }

    private const string SpreadsheetNs = "http://schemas.openxmlformats.org/spreadsheetml/2006/main";
    private const string StrictSpreadsheetNs = "http://purl.oclc.org/ooxml/spreadsheetml/main";
    private const string RelationshipsNs = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
    private const string StrictRelationshipsNs = "http://purl.oclc.org/ooxml/officeDocument/relationships";

    public static OfficePreviewResult RenderDocument(string filePath, string extension)
    {
        var ext = extension.TrimStart('.').ToLowerInvariant();
        try
        {
            return ext switch
            {
                "docx" or "docm" or "dotx" or "dotm" => RenderDocx(filePath),
                "xlsx" or "xlsm" or "xltx" or "xltm" => RenderXlsx(filePath),
                "pptx" or "pptm" or "ppsx" or "ppsm" or "potx" or "potm" => RenderPptx(filePath),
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

    /// <summary>
    /// Pages, Numbers and Keynote documents carry a rendered picture of their first page. Writes it next to the
    /// document and returns its path, or null when the document has none.
    /// </summary>
    public static string? TryExtractIWorkPreview(string filePath)
    {
        var output = filePath + ".preview.jpg";
        if (File.Exists(output)) return output;
        string? temp = null;
        try
        {
            using var zip = OpenZipShared(filePath);
            var picture = zip.GetEntry("preview.jpg") ?? zip.GetEntry("QuickLook/Thumbnail.jpg") ?? zip.GetEntry("preview-web.jpg");
            if (picture is null || picture.Length is < 4 or > 64 * 1024 * 1024) return null;
            var bytes = new byte[picture.Length];
            using (var stream = picture.Open()) stream.ReadExactly(bytes);
            if (bytes[0] != 0xFF || bytes[1] != 0xD8 || bytes[2] != 0xFF) return null;
            temp = $"{output}.tmp.{Guid.NewGuid():N}";
            File.WriteAllBytes(temp, bytes);
            File.Move(temp, output, overwrite: true);
            PreviewCacheManager.Shared.NoteDerivedFileWritten(output);
            return output;
        }
        catch (Exception ex) when (ex is IOException or InvalidDataException or UnauthorizedAccessException)
        {
            return null;
        }
        finally
        {
            if (temp is not null) WindowsPathSanitizer.SafeDeleteFile(temp, maxRetries: 1);
        }
    }

    public static OfficeSheetPreviewResult RenderXlsxSheet(string filePath, int sheetIndex)
    {
        if (sheetIndex < 0)
            return new OfficeSheetPreviewResult(sheetIndex, string.Empty, string.Empty, string.Empty, false);

        try
        {
            using var zip = OpenZipShared(filePath);
            var (sheetList, _) = ResolveXlsxSheets(zip);
            if (sheetIndex >= sheetList.Count)
                return new OfficeSheetPreviewResult(sheetIndex, string.Empty, string.Empty, string.Empty, false);

            var (sheetName, entryPath) = sheetList[sheetIndex];
            var (panelInnerHtml, plainText) = RenderXlsxSheetCore(zip, sheetName, entryPath);
            return new OfficeSheetPreviewResult(sheetIndex, sheetName, panelInnerHtml, plainText, true);
        }
        catch
        {
            return new OfficeSheetPreviewResult(sheetIndex, string.Empty, string.Empty, string.Empty, false);
        }
    }

    // =========================================================================
    // DOCX (Word)
    // =========================================================================

    private static OfficePreviewResult RenderDocx(string filePath)
    {
        using var zip = OpenZipShared(filePath);
        var docEntry = FindZipEntry(zip, "word/document.xml");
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
            if (++blockCount > 2500 || html.Length >= MaxOutputChars || plain.Length >= MaxOutputChars)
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
                    if (html.Length >= MaxOutputChars || plain.Length >= MaxOutputChars) break;
                    html.Append("<tr>");
                    string cellTag = rowIdx == 0 ? "th" : "td";
                    foreach (var tc in tr.Elements(w + "tc").Take(30))
                    {
                        var cellBuf = new StringBuilder();
                        foreach (var cp in tc.Elements(w + "p").Take(50))
                        {
                            var ch = RenderWordParagraph(cp, w, plain, out _);
                            if (cellBuf.Length > 0 && ch.Length > 0) cellBuf.Append("<br/>");
                            cellBuf.Append(ch);
                            if (cellBuf.Length >= MaxCellChars * 2) break;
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
        bool bold = IsWordToggleEnabled(rPr?.Element(w + "b"), w);
        bool italic = IsWordToggleEnabled(rPr?.Element(w + "i"), w);

        var runText = new StringBuilder();
        foreach (var part in r.Elements())
        {
            if (part.Name == w + "t") runText.Append(part.Value);
            else if (part.Name == w + "tab") runText.Append("    ");
            else if (part.Name == w + "br") runText.Append('\n');
            if (runText.Length >= MaxCellChars * 4) break;
        }
        if (runText.Length == 0) return;

        var raw = runText.ToString();
        if (plain.Length < MaxOutputChars) plain.Append(raw);
        var encoded = WebUtility.HtmlEncode(raw).Replace("\n", "<br/>");
        if (bold) encoded = $"<strong>{encoded}</strong>";
        if (italic) encoded = $"<em>{encoded}</em>";
        sb.Append(encoded);
    }

    // =========================================================================
    // XLSX (Excel)
    // =========================================================================

    private readonly record struct RawXlsxCell(string Value, int SharedStringIndex)
    {
        public static RawXlsxCell Literal(string value) => new(value, -1);
        public static RawXlsxCell SharedString(int index, string rawFallback) => new(rawFallback, index);
    }

    private static OfficePreviewResult RenderXlsx(string filePath)
    {
        using var zip = OpenZipShared(filePath);
        var (sheetList, totalSheetCount) = ResolveXlsxSheets(zip);
        if (sheetList.Count == 0)
            return new OfficePreviewResult(string.Empty, string.Empty, string.Empty, false);

        var (firstSheetName, firstEntryPath) = sheetList[0];
        var (firstPanelInnerHtml, firstPlainText) = RenderXlsxSheetCore(zip, firstSheetName, firstEntryPath);

        bool lazySheets = sheetList.Count > 1;
        var html = new StringBuilder();
        html.Append(lazySheets ? "<div class=\"office-sheets\" data-lazy-sheets=\"1\">" : "<div class=\"office-sheets\">");

        if (sheetList.Count > 1)
        {
            html.Append("<div class=\"sheet-tabs\">");
            for (int i = 0; i < sheetList.Count; i++)
            {
                html.Append($"<button type=\"button\" class=\"sheet-tab{(i == 0 ? " active" : "")}\" data-sheet-idx=\"{i}\" data-sheet-loaded=\"{(i == 0 ? "1" : "0")}\">{WebUtility.HtmlEncode(sheetList[i].Name)}</button>");
            }
            html.Append("</div>");
        }

        html.Append("<div class=\"sheet-panel\" data-sheet-panel=\"0\" data-sheet-loaded=\"1\">");
        html.Append(firstPanelInnerHtml);
        html.Append("</div>");

        for (int i = 1; i < sheetList.Count; i++)
        {
            html.Append($"<div class=\"sheet-panel hidden\" data-sheet-panel=\"{i}\" data-sheet-loaded=\"0\"></div>");
        }

        html.Append("</div>");
        var sheetNames = sheetList.Select(s => s.Name).ToArray();
        return new OfficePreviewResult(
            html.ToString(),
            firstPlainText,
            $"Excel (XLSX · {totalSheetCount} sheets)",
            true,
            sheetNames,
            lazySheets);
    }

    private static (List<(string Name, string EntryPath)> Sheets, int TotalCount) ResolveXlsxSheets(ZipArchive zip)
    {
        var sheetList = new List<(string Name, string EntryPath)>();
        int totalCount = 0;
        var relMap = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

        var relsEntry = FindZipEntry(zip, "xl/_rels/workbook.xml.rels");
        if (relsEntry is not null)
        {
            using var relsReader = CreateSafeXmlReader(relsEntry);
            while (relsReader.Read())
            {
                if (relsReader.NodeType == XmlNodeType.Element && relsReader.LocalName == "Relationship")
                {
                    if (string.Equals(relsReader.GetAttribute("TargetMode"), "External", StringComparison.OrdinalIgnoreCase))
                        continue;

                    var id = relsReader.GetAttribute("Id");
                    var target = relsReader.GetAttribute("Target");
                    if (!string.IsNullOrEmpty(id) && !string.IsNullOrEmpty(target))
                    {
                        relMap[id] = NormalizeWorkbookTarget(target);
                    }
                }
            }
        }

        var wbEntry = FindZipEntry(zip, "xl/workbook.xml");
        if (wbEntry is not null)
        {
            using var wbReader = CreateSafeXmlReader(wbEntry);
            while (wbReader.Read())
            {
                if (wbReader.NodeType == XmlNodeType.Element &&
                    wbReader.LocalName == "sheet" &&
                    IsSpreadsheetNamespace(wbReader.NamespaceURI))
                {
                    var name = wbReader.GetAttribute("name") ?? "Sheet";
                    var rId = wbReader.GetAttribute("id", RelationshipsNs)
                        ?? wbReader.GetAttribute("id", StrictRelationshipsNs);
                    if (!string.IsNullOrEmpty(rId) && relMap.TryGetValue(rId, out var path))
                    {
                        var targetEntry = FindZipEntry(zip, path);
                        if (targetEntry is not null)
                        {
                            totalCount++;
                            if (sheetList.Count < MaxSheets)
                            {
                                sheetList.Add((name, targetEntry.FullName));
                            }
                        }
                    }
                }
            }
        }

        if (sheetList.Count == 0)
        {
            var fallback = zip.Entries
                .Where(e => e.FullName.StartsWith("xl/worksheets/sheet", StringComparison.OrdinalIgnoreCase) && e.FullName.EndsWith(".xml", StringComparison.OrdinalIgnoreCase))
                .OrderBy(e => e.FullName, StringComparer.OrdinalIgnoreCase)
                .ToList();
            totalCount = fallback.Count;
            foreach (var entry in fallback.Take(MaxSheets))
            {
                sheetList.Add((Path.GetFileNameWithoutExtension(entry.Name), entry.FullName));
            }
        }

        return (sheetList, Math.Max(totalCount, sheetList.Count));
    }

    private static (string PanelInnerHtml, string PlainText) RenderXlsxSheetCore(
        ZipArchive zip,
        string sheetName,
        string entryPath)
    {
        var entry = FindZipEntry(zip, entryPath)
            ?? throw new InvalidOperationException("Worksheet entry not found.");

        var (rowsData, maxCols, neededSharedStrings, maxSharedStringIndex) = ParseXlsxWorksheetStreaming(entry);
        var sharedStrings = LoadNeededSharedStrings(zip, neededSharedStrings, maxSharedStringIndex);

        var panelHtml = new StringBuilder();
        var plain = new StringBuilder();
        plain.AppendLine($"=== {sheetName} ===");

        if (rowsData.Count == 0)
        {
            panelHtml.Append("<div class=\"office-muted\">(Empty Sheet)</div>");
        }
        else
        {
            panelHtml.Append("<div class=\"office-table-wrap\"><table class=\"office-table spreadsheet-table\">");
            bool truncated = false;
            for (int r = 0; r < rowsData.Count; r++)
            {
                if (panelHtml.Length >= MaxOutputChars || plain.Length >= MaxOutputChars)
                {
                    truncated = true;
                    break;
                }
                panelHtml.Append("<tr>");
                panelHtml.Append($"<td class=\"sheet-row-num\">{r + 1}</td>");
                string tag = r == 0 ? "th" : "td";
                var rowCells = rowsData[r];
                for (int col = 0; col < maxCols; col++)
                {
                    string val = string.Empty;
                    if (col < rowCells.Count)
                    {
                        var cell = rowCells[col];
                        val = cell.SharedStringIndex >= 0 && sharedStrings.TryGetValue(cell.SharedStringIndex, out var resolved)
                            ? resolved
                            : cell.Value;
                        val = TruncateCellText(val);
                    }
                    panelHtml.Append('<').Append(tag).Append('>').Append(WebUtility.HtmlEncode(val)).Append("</").Append(tag).Append('>');
                    if (plain.Length < MaxOutputChars)
                    {
                        if (col > 0) plain.Append('\t');
                        plain.Append(val);
                    }
                }
                if (plain.Length < MaxOutputChars) plain.AppendLine();
                panelHtml.Append("</tr>");
            }
            panelHtml.Append("</table></div>");
            if (truncated)
            {
                panelHtml.Append("<p class=\"office-muted\">… (Sheet truncated for preview)</p>");
            }
        }

        return (panelHtml.ToString(), plain.ToString());
    }

    private static (List<List<RawXlsxCell>> Rows, int MaxCols, HashSet<int> NeededSharedStrings, int MaxSharedStringIndex)
        ParseXlsxWorksheetStreaming(ZipArchiveEntry sheetEntry)
    {
        var rows = new List<List<RawXlsxCell>>();
        var neededSharedStrings = new HashSet<int>();
        int maxSharedStringIndex = -1;
        int maxCols = 0;

        using var reader = CreateSafeXmlReader(sheetEntry);
        int sheetDataDepth = -1;

        while (reader.Read())
        {
            if (reader.NodeType == XmlNodeType.Element && IsSpreadsheetNamespace(reader.NamespaceURI))
            {
                if (reader.LocalName == "sheetData")
                {
                    if (reader.IsEmptyElement) break;
                    sheetDataDepth = reader.Depth;
                }
                else if (reader.LocalName == "row")
                {
                    if (rows.Count >= MaxSpreadsheetRows) break;

                    var cells = ReadXlsxRow(reader, neededSharedStrings, ref maxSharedStringIndex);
                    if (cells.Count > maxCols) maxCols = cells.Count;
                    rows.Add(cells);

                    if (rows.Count >= MaxSpreadsheetRows) break;
                }
            }
            else if (reader.NodeType == XmlNodeType.EndElement && sheetDataDepth >= 0 && reader.Depth == sheetDataDepth)
            {
                break;
            }
        }

        return (rows, maxCols, neededSharedStrings, maxSharedStringIndex);
    }

    private static List<RawXlsxCell> ReadXlsxRow(
        XmlReader reader,
        HashSet<int> neededSharedStrings,
        ref int maxSharedStringIndex)
    {
        var cells = new List<RawXlsxCell>();
        if (reader.IsEmptyElement) return cells;

        int rowDepth = reader.Depth;
        while (reader.Read())
        {
            if (reader.NodeType == XmlNodeType.EndElement && reader.Depth == rowDepth)
                break;

            if (reader.NodeType == XmlNodeType.Element &&
                reader.Depth == rowDepth + 1 &&
                reader.LocalName == "c" &&
                IsSpreadsheetNamespace(reader.NamespaceURI))
            {
                string? cellRef = reader.GetAttribute("r");
                string? cellType = reader.GetAttribute("t");

                int colIdx = ParseExcelColumnIndex(cellRef);
                if (colIdx < 0) colIdx = cells.Count;

                if (colIdx >= MaxSpreadsheetCols)
                {
                    SkipCurrentElementContent(reader);
                    continue;
                }

                RawXlsxCell cellVal = ReadXlsxCell(reader, cellType, neededSharedStrings, ref maxSharedStringIndex);

                while (cells.Count < colIdx)
                    cells.Add(RawXlsxCell.Literal(string.Empty));

                if (colIdx < cells.Count)
                    cells[colIdx] = cellVal;
                else
                    cells.Add(cellVal);
            }
        }

        return cells;
    }

    private static RawXlsxCell ReadXlsxCell(
        XmlReader reader,
        string? cellType,
        HashSet<int> neededSharedStrings,
        ref int maxSharedStringIndex)
    {
        if (reader.IsEmptyElement)
            return RawXlsxCell.Literal(string.Empty);

        int cellDepth = reader.Depth;
        if (cellType == "inlineStr")
        {
            var sb = new StringBuilder();
            while (reader.Read())
            {
                if (reader.NodeType == XmlNodeType.EndElement && reader.Depth == cellDepth)
                    break;

                if (reader.NodeType == XmlNodeType.Element && IsSpreadsheetNamespace(reader.NamespaceURI))
                {
                    if (reader.LocalName == "rPh")
                    {
                        SkipCurrentElementContent(reader);
                    }
                    else if (reader.LocalName == "t")
                    {
                        AppendElementText(reader, sb, MaxCellChars + 1);
                    }
                }
            }
            return RawXlsxCell.Literal(TruncateCellText(sb.ToString()));
        }

        string? vText = null;
        while (reader.Read())
        {
            if (reader.NodeType == XmlNodeType.EndElement && reader.Depth == cellDepth)
                break;

            if (reader.NodeType == XmlNodeType.Element && reader.Depth == cellDepth + 1)
            {
                if (reader.LocalName == "v" && IsSpreadsheetNamespace(reader.NamespaceURI))
                {
                    var sb = new StringBuilder();
                    AppendElementText(reader, sb, MaxCellChars + 1);
                    vText = TruncateCellText(sb.ToString());
                }
                else
                {
                    SkipCurrentElementContent(reader);
                }
            }
        }

        var v = vText ?? string.Empty;
        if (cellType == "s" &&
            int.TryParse(v, NumberStyles.Integer, CultureInfo.InvariantCulture, out int idx) &&
            idx >= 0)
        {
            neededSharedStrings.Add(idx);
            if (idx > maxSharedStringIndex) maxSharedStringIndex = idx;
            return RawXlsxCell.SharedString(idx, v);
        }

        if (cellType == "b")
            return RawXlsxCell.Literal(v == "1" ? "TRUE" : "FALSE");

        return RawXlsxCell.Literal(v);
    }

    private static Dictionary<int, string> LoadNeededSharedStrings(
        ZipArchive zip,
        HashSet<int> neededIndices,
        int maxNeededIndex)
    {
        var result = new Dictionary<int, string>(neededIndices.Count);
        if (neededIndices.Count == 0 || maxNeededIndex < 0)
            return result;

        var sstEntry = FindZipEntry(zip, "xl/sharedStrings.xml");
        if (sstEntry is null)
            return result;

        try
        {
            using var reader = CreateSafeXmlReader(sstEntry, MaxSharedStringsXmlBytes);
            int siIndex = -1;

            while (reader.Read())
            {
                if (reader.NodeType == XmlNodeType.Element &&
                    reader.LocalName == "si" &&
                    IsSpreadsheetNamespace(reader.NamespaceURI))
                {
                    siIndex++;
                    if (siIndex > maxNeededIndex)
                        break;

                    if (!neededIndices.Contains(siIndex))
                    {
                        SkipCurrentElementContent(reader);
                        continue;
                    }

                    result[siIndex] = ReadSharedStringItem(reader);
                    if (result.Count == neededIndices.Count)
                        break;
                }
            }
        }
        catch (InvalidOperationException)
        {
            // Gracefully return already-resolved shared strings if sharedStrings.xml exceeds streaming budget.
        }

        return result;
    }

    private static string ReadSharedStringItem(XmlReader reader)
    {
        if (reader.IsEmptyElement) return string.Empty;
        int siDepth = reader.Depth;
        var sb = new StringBuilder();
        while (reader.Read())
        {
            if (reader.NodeType == XmlNodeType.EndElement && reader.Depth == siDepth)
                break;

            if (reader.NodeType == XmlNodeType.Element && IsSpreadsheetNamespace(reader.NamespaceURI))
            {
                if (reader.LocalName == "rPh")
                {
                    SkipCurrentElementContent(reader);
                }
                else if (reader.LocalName == "t")
                {
                    AppendElementText(reader, sb, MaxCellChars + 1);
                }
            }
        }
        return TruncateCellText(sb.ToString());
    }

    private static void AppendElementText(XmlReader reader, StringBuilder sb, int maxChars = int.MaxValue)
    {
        if (reader.IsEmptyElement) return;
        int targetDepth = reader.Depth;
        while (reader.Read())
        {
            if (reader.NodeType == XmlNodeType.EndElement && reader.Depth == targetDepth)
                break;

            if (sb.Length < maxChars &&
                reader.NodeType is XmlNodeType.Text or XmlNodeType.CDATA or XmlNodeType.SignificantWhitespace or XmlNodeType.Whitespace)
            {
                var chunk = reader.Value;
                int remain = maxChars - sb.Length;
                if (chunk.Length <= remain) sb.Append(chunk);
                else sb.Append(chunk, 0, remain);
            }
        }
    }

    private static void SkipCurrentElementContent(XmlReader reader)
    {
        if (reader.IsEmptyElement) return;
        int targetDepth = reader.Depth;
        while (reader.Read())
        {
            if (reader.NodeType == XmlNodeType.EndElement && reader.Depth == targetDepth)
                break;
        }
    }

    private static bool IsSpreadsheetNamespace(string ns) =>
        string.Equals(ns, SpreadsheetNs, StringComparison.Ordinal) ||
        string.Equals(ns, StrictSpreadsheetNs, StringComparison.Ordinal);

    private static string NormalizeWorkbookTarget(string target)
    {
        var raw = target.Replace('\\', '/').Trim();
        bool rooted = raw.StartsWith('/');
        var parts = (rooted ? raw.TrimStart('/') : "xl/" + raw).Split('/', StringSplitOptions.RemoveEmptyEntries);
        var stack = new List<string>(parts.Length);
        foreach (var part in parts)
        {
            if (part == ".") continue;
            if (part == "..")
            {
                if (stack.Count > 0) stack.RemoveAt(stack.Count - 1);
                continue;
            }
            stack.Add(part);
        }
        return string.Join('/', stack);
    }

    private static ZipArchiveEntry? FindZipEntry(ZipArchive zip, string path)
    {
        var exact = zip.GetEntry(path);
        if (exact is not null) return exact;
        foreach (var e in zip.Entries)
        {
            if (string.Equals(e.FullName, path, StringComparison.OrdinalIgnoreCase))
                return e;
        }
        return null;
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
            if (col > MaxSpreadsheetCols) return MaxSpreadsheetCols;
        }
        return any ? col - 1 : -1;
    }

    // =========================================================================
    // PPTX (PowerPoint)
    // =========================================================================

    private static OfficePreviewResult RenderPptx(string filePath)
    {
        using var zip = OpenZipShared(filePath);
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
        long totalXmlBytes = 0;

        for (int i = 0; i < slides.Count; i++)
        {
            if (totalXmlBytes >= MaxPptxTotalXmlBytes || html.Length >= MaxOutputChars || plain.Length >= MaxOutputChars)
            {
                html.Append("<div class=\"office-muted\">… (Presentation truncated for preview)</div>");
                break;
            }
            var (xdoc, bytesRead) = LoadXmlSafeWithSize(slides[i], Math.Min(MaxXmlEntryBytes, MaxPptxTotalXmlBytes - totalXmlBytes));
            totalXmlBytes += bytesRead;
            var lines = new List<string>();
            foreach (var p in xdoc.Descendants(a + "p"))
            {
                var sb = new StringBuilder();
                foreach (var t in p.Descendants(a + "t"))
                {
                    sb.Append(t.Value);
                    if (sb.Length >= MaxCellChars) break;
                }
                var line = TruncateCellText(sb.ToString().Trim());
                if (!string.IsNullOrEmpty(line)) lines.Add(line);
                if (lines.Count >= 200) break;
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
        using var zip = OpenZipShared(filePath);
        var entry = FindZipEntry(zip, "content.xml");
        if (entry is null) return new OfficePreviewResult(string.Empty, string.Empty, string.Empty, false);
        var xdoc = LoadXmlSafe(entry);
        XNamespace text = "urn:oasis:names:tc:opendocument:xmlns:text:1.0";

        var html = new StringBuilder("<div class=\"office-doc\">");
        var plain = new StringBuilder();
        foreach (var el in xdoc.Descendants().Where(e => e.Name == text + "h" || e.Name == text + "p").Take(2500))
        {
            if (html.Length >= MaxOutputChars || plain.Length >= MaxOutputChars)
            {
                html.Append("<p class=\"office-muted\">… (Document truncated for preview)</p>");
                break;
            }
            var val = TruncateCellText(el.Value.Trim());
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
        using var zip = OpenZipShared(filePath);
        var entry = FindZipEntry(zip, "content.xml");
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
                if (html.Length >= MaxOutputChars || plain.Length >= MaxOutputChars) break;
                html.Append($"<tr><td class=\"sheet-row-num\">{rIdx + 1}</td>");
                string tag = rIdx == 0 ? "th" : "td";
                int col = 0;
                foreach (var cell in row.Elements(table + "table-cell"))
                {
                    if (col >= MaxSpreadsheetCols) break;
                    int rep = int.TryParse(cell.Attribute(table + "number-columns-repeated")?.Value, out int n) ? Math.Min(n, MaxSpreadsheetCols - col) : 1;
                    var val = TruncateCellText(cell.Value.Trim());
                    if (string.IsNullOrEmpty(val) && rep > 8) break;
                    for (int k = 0; k < rep && col < MaxSpreadsheetCols; k++, col++)
                    {
                        html.Append('<').Append(tag).Append('>').Append(WebUtility.HtmlEncode(val)).Append("</").Append(tag).Append('>');
                        if (plain.Length < MaxOutputChars)
                        {
                            if (col > 0) plain.Append('\t');
                            plain.Append(val);
                        }
                    }
                }
                if (plain.Length < MaxOutputChars) plain.AppendLine();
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
        using var zip = OpenZipShared(filePath);
        var entry = FindZipEntry(zip, "content.xml");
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
            if (html.Length >= MaxOutputChars || plain.Length >= MaxOutputChars)
            {
                html.Append("<div class=\"office-muted\">… (Presentation truncated for preview)</div>");
                break;
            }
            var lines = pages[i].Descendants(text + "p")
                .Select(p => TruncateCellText(p.Value.Trim()))
                .Where(s => s.Length > 0)
                .Take(200)
                .ToList();
            html.Append($"<div class=\"slide-card\"><div class=\"slide-badge\">Slide {i + 1} / {pages.Count}</div>");
            if (lines.Count > 0)
            {
                html.Append($"<h3 class=\"slide-title\">{WebUtility.HtmlEncode(lines[0])}</h3>");
                if (plain.Length < MaxOutputChars) plain.AppendLine($"--- Slide {i + 1}: {lines[0]} ---");
                if (lines.Count > 1)
                {
                    html.Append("<ul class=\"slide-list\">");
                    for (int k = 1; k < lines.Count; k++)
                    {
                        if (html.Length >= MaxOutputChars) break;
                        html.Append($"<li>{WebUtility.HtmlEncode(lines[k])}</li>");
                        if (plain.Length < MaxOutputChars) plain.AppendLine(lines[k]);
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
        using (var fs = new FileStream(WindowsPathSanitizer.ToLongPath(filePath), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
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

    private static XDocument LoadXmlSafe(ZipArchiveEntry entry) =>
        LoadXmlSafeWithSize(entry, MaxXmlEntryBytes).Document;

    private static (XDocument Document, long BytesRead) LoadXmlSafeWithSize(ZipArchiveEntry entry, long maxBytes)
    {
        if (maxBytes <= 0 || entry.Length > maxBytes)
            throw new InvalidOperationException("XML entry exceeds preview safety limit.");
        using var stream = entry.Open();
        using var ms = new MemoryStream();
        var buf = new byte[16384];
        long total = 0;
        int read;
        while ((read = stream.Read(buf, 0, buf.Length)) > 0)
        {
            total += read;
            if (total > maxBytes) throw new InvalidOperationException("XML entry exceeds preview safety limit.");
            ms.Write(buf, 0, read);
        }
        ms.Position = 0;
        var settings = new XmlReaderSettings
        {
            DtdProcessing = DtdProcessing.Prohibit,
            XmlResolver = null,
            MaxCharactersInDocument = maxBytes
        };
        using var reader = XmlReader.Create(ms, settings);
        return (XDocument.Load(reader, LoadOptions.None), total);
    }

    private static XmlReader CreateSafeXmlReader(ZipArchiveEntry entry, long maxBytes = MaxXmlEntryBytes)
    {
        var boundedStream = new BoundedReadStream(entry.Open(), maxBytes);
        var settings = new XmlReaderSettings
        {
            DtdProcessing = DtdProcessing.Prohibit,
            XmlResolver = null,
            MaxCharactersInDocument = maxBytes,
            MaxCharactersFromEntities = 1024,
            IgnoreComments = true,
            IgnoreProcessingInstructions = true,
            CloseInput = true
        };
        try
        {
            return XmlReader.Create(boundedStream, settings);
        }
        catch
        {
            boundedStream.Dispose();
            throw;
        }
    }

    private sealed class BoundedReadStream(Stream inner, long maxBytes) : Stream
    {
        private long _bytesRead;

        public override bool CanRead => inner.CanRead;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => _bytesRead; set => throw new NotSupportedException(); }

        public override int Read(byte[] buffer, int offset, int count)
        {
            if (count == 0) return 0;
            long remaining = maxBytes - _bytesRead;
            if (remaining < 0)
                throw new InvalidOperationException("XML entry exceeds preview safety limit.");

            int toRead = (int)Math.Min(count, remaining + 1);
            int read = inner.Read(buffer, offset, toRead);
            if (read > 0)
            {
                _bytesRead += read;
                if (_bytesRead > maxBytes)
                    throw new InvalidOperationException("XML entry exceeds preview safety limit.");
            }
            return read;
        }

        public override int Read(Span<byte> buffer)
        {
            if (buffer.Length == 0) return 0;
            long remaining = maxBytes - _bytesRead;
            if (remaining < 0)
                throw new InvalidOperationException("XML entry exceeds preview safety limit.");

            int toRead = (int)Math.Min(buffer.Length, remaining + 1);
            int read = inner.Read(buffer[..toRead]);
            if (read > 0)
            {
                _bytesRead += read;
                if (_bytesRead > maxBytes)
                    throw new InvalidOperationException("XML entry exceeds preview safety limit.");
            }
            return read;
        }

        public override int ReadByte()
        {
            if (_bytesRead >= maxBytes)
            {
                int probe = inner.ReadByte();
                if (probe >= 0)
                    throw new InvalidOperationException("XML entry exceeds preview safety limit.");
                return -1;
            }
            int b = inner.ReadByte();
            if (b >= 0) _bytesRead++;
            return b;
        }

        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();

        protected override void Dispose(bool disposing)
        {
            if (disposing) inner.Dispose();
            base.Dispose(disposing);
        }
    }
}
