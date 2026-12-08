using System.IO.Compression;
using System.Text;
using ParcelZip.Core.Services;
using Xunit;

namespace ParcelZip.Tests;

public sealed class OfficeDocumentPreviewerTests : IDisposable
{
    private readonly string _workDir;

    public OfficeDocumentPreviewerTests()
    {
        _workDir = Path.Combine(Path.GetTempPath(), "ParcelZip_OfficePreviewTests_" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(_workDir);
    }

    public void Dispose()
    {
        try { if (Directory.Exists(_workDir)) Directory.Delete(_workDir, recursive: true); } catch { }
    }

    [Fact]
    public void Xlsx_RendersWorksheetNamesAndFirstSheetOnly_AndLoadsOtherTabsOnDemand()
    {
        var xlsxPath = Path.Combine(_workDir, "multi-sheet.xlsx");
        using (var zip = ZipFile.Open(xlsxPath, ZipArchiveMode.Create))
        {
            WriteZipEntry(zip, "xl/_rels/workbook.xml.rels", """
                <?xml version="1.0" encoding="UTF-8"?>
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
                  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="/xl/worksheets/sheet2.xml"/>
                  <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="./worksheets/sheet3.xml"/>
                </Relationships>
                """);
            WriteZipEntry(zip, "xl/workbook.xml", """
                <?xml version="1.0" encoding="UTF-8"?>
                <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
                  <sheets>
                    <sheet name="Summary &lt;Q1&gt;" sheetId="1" r:id="rId1"/>
                    <sheet name="Details" sheetId="2" r:id="rId2"/>
                    <sheet name="EmptyTab" sheetId="3" r:id="rId3"/>
                  </sheets>
                </workbook>
                """);
            WriteZipEntry(zip, "xl/sharedStrings.xml", """
                <?xml version="1.0" encoding="UTF-8"?>
                <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="3" uniqueCount="3">
                  <si><t>FirstSheetShared</t></si>
                  <si><r><t xml:space="preserve">Second </t></r><r><t>SheetShared</t></r><rPh sb="0" eb="1"><t>PHONETIC</t></rPh></si>
                  <si><t>UnusedTrailingString</t></si>
                </sst>
                """);
            WriteZipEntry(zip, "xl/worksheets/sheet1.xml", """
                <?xml version="1.0" encoding="UTF-8"?>
                <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
                  <sheetData>
                    <row r="1">
                      <c r="A1" t="s"><v>0</v></c>
                      <c r="B1"><v>100</v></c>
                    </row>
                    <row r="2">
                      <c r="A2" t="inlineStr"><is><t>&lt;script&gt;alert(1)&lt;/script&gt;</t></is></c>
                      <c r="B2" t="b"><v>1</v></c>
                    </row>
                  </sheetData>
                </worksheet>
                """);
            WriteZipEntry(zip, "xl/worksheets/sheet2.xml", """
                <?xml version="1.0" encoding="UTF-8"?>
                <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
                  <sheetData>
                    <row r="1">
                      <c r="A1" t="s"><v>1</v></c>
                      <c r="C1" t="str"><f>A1</f><v>FormulaCachedVal</v></c>
                      <c r="D1" t="b"><v>0</v></c>
                    </row>
                  </sheetData>
                </worksheet>
                """);
            WriteZipEntry(zip, "xl/worksheets/sheet3.xml", """
                <?xml version="1.0" encoding="UTF-8"?>
                <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
                  <sheetData/>
                </worksheet>
                """);
        }

        var initial = OfficeDocumentPreviewer.RenderDocument(xlsxPath, "xlsx");
        Assert.True(initial.Supported);
        Assert.True(initial.LazySheets);
        Assert.Equal(["Summary <Q1>", "Details", "EmptyTab"], initial.SheetNames);
        Assert.Equal("Excel (XLSX · 3 sheets)", initial.FormatSummary);

        // Tabs and first worksheet are rendered; other worksheets are NOT eagerly rendered.
        Assert.Contains("data-lazy-sheets=\"1\"", initial.RenderedHtml);
        Assert.Contains("Summary &lt;Q1&gt;", initial.RenderedHtml);
        Assert.Contains("Details", initial.RenderedHtml);
        Assert.Contains("EmptyTab", initial.RenderedHtml);
        Assert.Contains("FirstSheetShared", initial.RenderedHtml);
        Assert.Contains("&lt;script&gt;alert(1)&lt;/script&gt;", initial.RenderedHtml);
        Assert.DoesNotContain("<script>", initial.RenderedHtml);
        Assert.Contains("TRUE", initial.RenderedHtml);
        Assert.DoesNotContain("Second SheetShared", initial.RenderedHtml);
        Assert.DoesNotContain("FormulaCachedVal", initial.RenderedHtml);
        Assert.Contains("FirstSheetShared", initial.PlainText);
        Assert.DoesNotContain("FormulaCachedVal", initial.PlainText);

        // On-demand load of second sheet
        var sheet2 = OfficeDocumentPreviewer.RenderXlsxSheet(xlsxPath, 1);
        Assert.True(sheet2.Supported);
        Assert.Equal(1, sheet2.SheetIndex);
        Assert.Equal("Details", sheet2.SheetName);
        Assert.Contains("Second SheetShared", sheet2.PanelInnerHtml);
        Assert.DoesNotContain("PHONETIC", sheet2.PanelInnerHtml);
        Assert.Contains("FormulaCachedVal", sheet2.PanelInnerHtml);
        Assert.Contains("FALSE", sheet2.PanelInnerHtml);
        Assert.Contains("=== Details ===", sheet2.PlainText);
        Assert.Contains("Second SheetShared\t\tFormulaCachedVal\tFALSE", sheet2.PlainText);

        // On-demand load of empty third sheet
        var sheet3 = OfficeDocumentPreviewer.RenderXlsxSheet(xlsxPath, 2);
        Assert.True(sheet3.Supported);
        Assert.Equal("EmptyTab", sheet3.SheetName);
        Assert.Contains("(Empty Sheet)", sheet3.PanelInnerHtml);
        Assert.Contains("=== EmptyTab ===", sheet3.PlainText);

        // Out-of-range indices rejected cleanly
        Assert.False(OfficeDocumentPreviewer.RenderXlsxSheet(xlsxPath, -1).Supported);
        Assert.False(OfficeDocumentPreviewer.RenderXlsxSheet(xlsxPath, 3).Supported);
    }

    [Fact]
    public void Xlsx_StreamingEnforcesRowAndColumnBounds_AndStopsEarlyOnLargeWorksheet()
    {
        var xlsxPath = Path.Combine(_workDir, "large-bounded.xlsx");
        using (var zip = ZipFile.Open(xlsxPath, ZipArchiveMode.Create))
        {
            WriteZipEntry(zip, "xl/sharedStrings.xml", """
                <?xml version="1.0" encoding="UTF-8"?>
                <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
                  <si><t>InBoundsShared</t></si>
                  <si><t>OutOfBoundsShared</t></si>
                </sst>
                """);

            // Create a worksheet whose total uncompressed XML exceeds 10 MB,
            // with the first 300 rows fitting well under 10 MB so streaming stops early.
            var entry = zip.CreateEntry("xl/worksheets/sheet1.xml", CompressionLevel.Fastest);
            using var sw = new StreamWriter(entry.Open(), Encoding.UTF8);
            sw.Write("""<?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>""");

            // Row 1: test column 1 (A), column 40 (AN, index 39 - last allowed), column 41 (AO, index 40 - dropped),
            // and an extreme overflow column reference (AAAAAAAAAA1 - dropped safely).
            sw.Write("""<row r="1">""");
            sw.Write("""<c r="A1" t="s"><v>0</v></c>""");
            sw.Write("""<c r="AN1" t="inlineStr"><is><t>Col40Allowed</t></is></c>""");
            sw.Write("""<c r="AO1" t="inlineStr"><is><t>Col41Dropped</t></is></c>""");
            sw.Write("""<c r="AAAAAAAAAA1" t="inlineStr"><is><t>OverflowColDropped</t></is></c>""");
            sw.Write("</row>");

            for (int r = 2; r <= 300; r++)
            {
                sw.Write($"<row r=\"{r}\"><c r=\"A{r}\" t=\"inlineStr\"><is><t>Row{r}Marker</t></is></c></row>");
            }

            // Write > 11 MB of rows after row 300; streaming parser must stop at row 300 without decompressing them.
            string bigPayload = new string('X', 2048);
            for (int r = 301; r <= 6000; r++)
            {
                sw.Write($"<row r=\"{r}\"><c r=\"A{r}\" t=\"s\"><v>1</v></c><c r=\"B{r}\" t=\"inlineStr\"><is><t>{bigPayload}</t></is></c></row>");
            }

            sw.Write("</sheetData></worksheet>");
        }

        var res = OfficeDocumentPreviewer.RenderDocument(xlsxPath, "xlsx");
        Assert.True(res.Supported);
        Assert.Contains("InBoundsShared", res.RenderedHtml);
        Assert.Contains("Col40Allowed", res.RenderedHtml);
        Assert.Contains("Row300Marker", res.RenderedHtml);
        Assert.DoesNotContain("Col41Dropped", res.RenderedHtml);
        Assert.DoesNotContain("OverflowColDropped", res.RenderedHtml);
        Assert.DoesNotContain("OutOfBoundsShared", res.RenderedHtml);
        Assert.DoesNotContain("Row301Marker", res.RenderedHtml);
    }

    [Fact]
    public void Xlsx_EnforcesXmlHardening_AgainstDtdAndOversizedPrefix()
    {
        // 1. Sheet 1 valid, Sheet 2 contains DTD -> initial load succeeds (lazy), loading Sheet 2 fails safely.
        var dtdSecondSheetPath = Path.Combine(_workDir, "dtd-sheet2.xlsx");
        using (var zip = ZipFile.Open(dtdSecondSheetPath, ZipArchiveMode.Create))
        {
            WriteZipEntry(zip, "xl/_rels/workbook.xml.rels", """
                <?xml version="1.0" encoding="UTF-8"?>
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
                  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet2.xml"/>
                </Relationships>
                """);
            WriteZipEntry(zip, "xl/workbook.xml", """
                <?xml version="1.0" encoding="UTF-8"?>
                <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
                  <sheets>
                    <sheet name="SafeSheet" sheetId="1" r:id="rId1"/>
                    <sheet name="EvilSheet" sheetId="2" r:id="rId2"/>
                  </sheets>
                </workbook>
                """);
            WriteZipEntry(zip, "xl/worksheets/sheet1.xml", """
                <?xml version="1.0" encoding="UTF-8"?>
                <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1"><c r="A1"><v>7</v></c></row></sheetData></worksheet>
                """);
            WriteZipEntry(zip, "xl/worksheets/sheet2.xml", """
                <?xml version="1.0" encoding="UTF-8"?>
                <!DOCTYPE worksheet [<!ENTITY boom "evil">]>
                <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>&boom;</t></is></c></row></sheetData></worksheet>
                """);
        }

        var safeInitial = OfficeDocumentPreviewer.RenderDocument(dtdSecondSheetPath, "xlsx");
        Assert.True(safeInitial.Supported);
        Assert.Contains("7", safeInitial.RenderedHtml);
        Assert.False(OfficeDocumentPreviewer.RenderXlsxSheet(dtdSecondSheetPath, 1).Supported);

        // 2. Oversized XML prefix (> 10 MB before first row ends) must be rejected by BoundedReadStream.
        var bombPath = Path.Combine(_workDir, "prefix-bomb.xlsx");
        using (var zip = ZipFile.Open(bombPath, ZipArchiveMode.Create))
        {
            var entry = zip.CreateEntry("xl/worksheets/sheet1.xml", CompressionLevel.Fastest);
            using var sw = new StreamWriter(entry.Open(), Encoding.UTF8);
            sw.Write("""<?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>""");
            string chunk = new string('A', 65536);
            for (int i = 0; i < 170; i++) // > 11 MB inside a single cell before row 1 closes
            {
                sw.Write(chunk);
            }
            sw.Write("</t></is></c></row></sheetData></worksheet>");
        }

        var bombRes = OfficeDocumentPreviewer.RenderDocument(bombPath, "xlsx");
        Assert.False(bombRes.Supported);

        // 3. Shared-string amplification bomb (1 huge shared string referenced across 300x40 cells)
        //    must stay strictly bounded in output size without OOM.
        var ampPath = Path.Combine(_workDir, "sst-amplification.xlsx");
        using (var zip = ZipFile.Open(ampPath, ZipArchiveMode.Create))
        {
            WriteZipEntry(zip, "xl/_rels/workbook.xml.rels", """
                <?xml version="1.0" encoding="UTF-8"?>
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
                </Relationships>
                """);
            WriteZipEntry(zip, "xl/workbook.xml", """
                <?xml version="1.0" encoding="UTF-8"?>
                <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
                  <sheets><sheet name="Amp" sheetId="1" r:id="rId1"/></sheets>
                </workbook>
                """);
            var bigString = new string('X', 200_000);
            WriteZipEntry(zip, "xl/sharedStrings.xml",
                $"<?xml version=\"1.0\" encoding=\"UTF-8\"?><sst xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><si><t>{bigString}</t></si></sst>");

            var sheetSb = new StringBuilder();
            sheetSb.Append("<?xml version=\"1.0\" encoding=\"UTF-8\"?><worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>");
            for (int r = 1; r <= 300; r++)
            {
                sheetSb.Append($"<row r=\"{r}\">");
                for (int c = 0; c < 40; c++)
                {
                    sheetSb.Append("<c t=\"s\"><v>0</v></c>");
                }
                sheetSb.Append("</row>");
            }
            sheetSb.Append("</sheetData></worksheet>");
            WriteZipEntry(zip, "xl/worksheets/sheet1.xml", sheetSb.ToString());
        }

        var ampRes = OfficeDocumentPreviewer.RenderDocument(ampPath, "xlsx");
        Assert.True(ampRes.Supported);
        Assert.True(ampRes.RenderedHtml.Length < 4 * 1024 * 1024);
        Assert.True(ampRes.PlainText.Length < 4 * 1024 * 1024);
    }

    [Fact]
    public void NonXlsxFormats_KeepExistingBehavior()
    {
        var odsPath = Path.Combine(_workDir, "multi.ods");
        using (var zip = ZipFile.Open(odsPath, ZipArchiveMode.Create))
        {
            WriteZipEntry(zip, "content.xml", """
                <?xml version="1.0" encoding="UTF-8"?>
                <office:document-content
                  xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0"
                  xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0"
                  xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0">
                  <office:body>
                    <office:spreadsheet>
                      <table:table table:name="OdsOne"><table:table-row><table:table-cell><text:p>Alpha</text:p></table:table-cell></table:table-row></table:table>
                      <table:table table:name="OdsTwo"><table:table-row><table:table-cell><text:p>Beta</text:p></table:table-cell></table:table-row></table:table>
                    </office:spreadsheet>
                  </office:body>
                </office:document-content>
                """);
        }

        var odsRes = OfficeDocumentPreviewer.RenderDocument(odsPath, "ods");
        Assert.True(odsRes.Supported);
        Assert.False(odsRes.LazySheets);
        Assert.Contains("Alpha", odsRes.RenderedHtml);
        Assert.Contains("Beta", odsRes.RenderedHtml);
    }

    private static void WriteZipEntry(ZipArchive zip, string path, string content)
    {
        var entry = zip.CreateEntry(path, CompressionLevel.Fastest);
        using var sw = new StreamWriter(entry.Open(), Encoding.UTF8);
        sw.Write(content);
    }
}
