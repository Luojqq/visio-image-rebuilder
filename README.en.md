# Visio Image Rebuilder

[简体中文](README.md) | English

This fork of [ayuanyuan666-cpu/visio-image-rebuilder](https://github.com/ayuanyuan666-cpu/visio-image-rebuilder) adds JSON rendering, visual correction and safer file handling. See the [change log](CHANGELOG.md).

Codex skill for rebuilding reference images, screenshots, and existing diagrams into editable Microsoft Visio `.vsdx` files.

This skill is especially tuned for Chinese technical-bid flowcharts: repeated supervision, procurement, schedule, QA/QC, change-management, and similar engineering workflow diagrams.

## What It Does

- Rebuilds diagrams as native editable Visio shapes, text, and connectors.
- Avoids using a full-page embedded screenshot as the final output.
- Supports full figure reconstruction, style transfer, package inspection, and optional export to PNG/SVG/PDF/PPTX.
- Provides PowerShell/Visio COM helpers for repeatable native-shape drawing.
- Renders a versioned JSON diagram and optionally refines it against a reference image using Visio previews.
- Handles Chinese labels safely by using Unicode escapes in generated PowerShell scripts.

## Default Chinese Technical-Bid Mode

For Chinese technical-bid flowcharts, the default output is exactly one final `.vsdx` file.

Default style:

- Font: SimSun/宋体, 12 pt, not bold.
- Process boxes: straight-corner rectangles.
- Box fill: `RGB(198,216,240)`.
- Box border: `RGB(0,176,240)`, 1 pt.
- Connectors: `RGB(0,170,240)`, 1 pt.
- Arrowhead: Visio end arrow type `5` / `05`, medium size `2`.
- Page size: not larger than `165mm x 235mm` (`6.49in x 9.25in`), portrait or landscape.
- No backup file, preview image, SVG, PDF, or PPTX is created unless explicitly requested.
- Batch work uses simple sequential names such as `1.vsdx`, `2.vsdx`, `3.vsdx`, choosing the next unused number.

If the screenshot style conflicts with this default profile, the agent should ask whether to use the default technical-bid settings or reproduce the original image style.

## JSON diagrams and visual correction

The agent or author supplies the initial JSON after reading the reference. Edit [flow.json](examples/flow.json) to change labels, geometry and links without modifying PowerShell. Run commands from the project root with desktop Visio and PowerShell 7.5 or later. JSON rendering alone needs no Python.

```powershell
pwsh -NoProfile -File scripts/visio_rebuild_scaffold.ps1 `
  -DiagramPath examples/flow.json -VsdxPath outputs/flow.vsdx -ExportFormats png
```

Omit `-ExportFormats png` for a VSDX alone. JSON-mode PNG export includes the reference canvas margins. The temporary frame used for export is absent from the saved document.

The [schema](scripts/diagram.schema.json) defines version 1. Use UTF-8 with literal Unicode labels. `canvas.width` and `canvas.height` are the reference dimensions. Each `bounds` array contains `[left, top, width, height]` in canvas units, measured from the top left. Each node has a unique `id` and a `type` of `rectangle`, `ellipse` or `text`. `text` nodes have no visible border or fill. Node order determines drawing order. `fill` and `stroke` accept `#RRGGBB` or `none`. `fontSize` and `linePt` use points. Each edge connects `from` and `to` node IDs with dynamic glue. `arrow` accepts 0, 4 or 5. `locked` excludes a node from correction while leaving it editable in Visio.

### Reproduce the correction example

| Initial Visio render | After one accepted round |
| --- | --- |
| ![Offset input and incorrect model box](docs/images/before.png) | ![Aligned input and corrected blue model box](docs/images/diagram.png) |

In this controlled example, both previews and the reference came from the same Visio installation. Mean absolute RGB error fell from 3.20243 to 0 on a 900 × 500 comparison grid. Other images, fonts and renderers can yield different results.

Install the optional Python dependencies and use the PNG generated above. The [shifted example](examples/shifted.json) contains an offset ellipse and a misplaced rectangle with incorrect size and fill.

```powershell
python -m pip install -r requirements.txt
python scripts/visual_correct.py examples/shifted.json outputs/flow.png outputs/refined
```

For a real diagram, replace the first two arguments with your initial JSON and a matching PNG or JPEG. Use a fresh directory for the third argument. The script leaves both inputs unchanged. The result contains `diagram.json`, `diagram.vsdx`, `before.png`, `diagram.png`, a 4x amplified grayscale residual `difference.png` and `report.json`. The report lists proposed edits, acceptance, review IDs, stopping reason and mean absolute RGB error on the 0 to 255 scale. Lower values indicate closer pixel agreement. Check text and connectivity separately.

The script compares images on the JSON canvas with the long side capped at 2048 pixels. It rejects aspect ratios differing by more than 1.5%. The default search radius is 32 comparison pixels (`--radius 1..128`). It uses local edges for translation, long straight sides for rectangle resizing and uniform interior pixels for solid fills. Use `--keep-colors` to preserve the chosen palette. The script skips ambiguous matches, overlaps and very small nodes. It accepts a round only when a fresh render improves the overall error without worsening any changed node's comparison region. The default limit is three rounds (`--rounds 1..10`). The tool leaves text content and edge definitions unchanged. Cropped references, nested diagrams, missing shapes and OCR errors need manual or agent review.

### Verify the workflow

```powershell
python -m unittest discover -s tests -v
pwsh -NoProfile -File tests/diagram.ps1 -WithVisio
```

Omit `-WithVisio` to test the JSON schema and diagram constraints without Office.

## Requirements

- Windows.
- Desktop Microsoft Visio for drawing and export.
- PowerShell 7.5+ (`pwsh`) for JSON rendering and correction.
- Python with NumPy and Pillow for correction and its integration test.
- Microsoft PowerPoint, only when PPTX export is requested.
- Optional agent environment for interpreting screenshots.

The scaffold uses `-ScaleMode Fit` by default. It keeps the reference aspect ratio and centers the drawing on the page. Use `-ScaleMode Stretch` only when the reference is intentionally stretched.

Most rebuild work uses Visio COM automation, so the practical target environment is Windows with Microsoft Visio installed.

## Install

Clone this repository into your Codex skills directory:

```powershell
git clone https://github.com/Luojqq/visio-image-rebuilder.git "$env:USERPROFILE\.codex\skills\visio-image-rebuilder"
Set-Location "$env:USERPROFILE\.codex\skills\visio-image-rebuilder"
```

Restart Codex or open a new session so the skill is rediscovered.

## Typical Usage

```text
使用 visio-image-rebuilder，把这张截图重建成可编辑 Visio 流程图，只需要最终 .vsdx。
```

```text
继续画这张，按默认技术标设置，输出 1 个 .vsdx，不要预览图。
```

```text
这个 .vsdx 按参考图改配色和布局，保留可编辑形状，并导出 PDF。
```

## Script Notes

`scripts/visio_rebuild_scaffold.ps1` is the primary starting point for custom rebuild scripts. It defaults to:

- `PageW = 9.25`
- `PageH = 6.49`
- VSDX-only output unless `-PreviewPath` or `-ExportFormats` is provided.
- No backup unless `-CreateBackup` is provided.

Without `-DiagramPath` the scaffold draws a three-step example. For custom shapes outside the schema, copy the entire `scripts` directory and replace `Draw-ReferenceFigure` in that copy. `RefW` and `RefH` describe the custom script's coordinate system.

```powershell
powershell -ExecutionPolicy Bypass -File scripts\visio_rebuild_scaffold.ps1 `
  -VsdxPath "C:\path\outputs\1.vsdx" `
  -RefW 640 `
  -RefH 400
```

The command refuses to overwrite an existing file. Add `-Overwrite` when replacing a target, and add `-CreateBackup` when the previous file must be retained. Rebuilds are staged in a temporary VSDX and replace the target only after package validation succeeds.

`-Overwrite` clears and redraws only the selected page (default 1). Use a separate editing script for local edits. Connectors created with `Connect-VisioShapes` stay glued when shapes move.

`visio_page_tools.ps1 -VsdxPath example.vsdx -InspectPackage` reports all pages in document order. `-PageIndex 2` limits the report to page 2. Exports use one selected page (default 1), including PDF. PPTX contains a single SVG picture. Existing export files at the requested destinations are replaced individually. Use a fresh output directory to keep older exports.

Run the integration checks with PowerShell 7. Add `-WithPowerPoint` to exercise PPTX export. Omit both switches for parameter tests without Office.

```powershell
pwsh -NoProfile -File tests\run.ps1 -WithVisio
```

Multi-format export is opt-in:

```powershell
powershell -ExecutionPolicy Bypass -File scripts\visio_rebuild_scaffold.ps1 `
  -VsdxPath "C:\path\outputs\figure.vsdx" `
  -PreviewPath "C:\path\outputs\figure.png" `
  -ExportFormats svg,pdf,pptx `
  -OutputDir "C:\path\outputs"
```

## Acceptance Criteria

- The final `.vsdx` uses native editable Visio shapes, text, and connectors.
- No full-page reference image remains in `visio/media`.
- Main hierarchy, labels, and connector topology match the reference.
- The reference aspect ratio is preserved unless stretch mode is explicitly selected.
- Dynamic connectors remain attached when shapes move.
- Chinese labels are preserved accurately.
- Fast technical-bid flowchart output creates only the final `.vsdx` unless more formats are requested.
