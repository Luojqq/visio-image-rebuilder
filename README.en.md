# Visio Image Rebuilder

[简体中文](README.md) | English

This fork of [ayuanyuan666-cpu/visio-image-rebuilder](https://github.com/ayuanyuan666-cpu/visio-image-rebuilder) adds local image parsing, JSON rendering, visual correction and safer file handling. See the [change log](CHANGELOG.md).

Codex skill for rebuilding reference images, screenshots, and existing diagrams into editable Microsoft Visio `.vsdx` files.

This skill is especially tuned for Chinese technical-bid flowcharts: repeated supervision, procurement, schedule, QA/QC, change-management, and similar engineering workflow diagrams.

## Local browser workbench

Install dependencies with `python -m pip install -r requirements.txt` on Windows. Double-click `Studio.cmd` or run `python scripts/studio_server.py`. Select an installed OCR language or geometry only, then drop PNG, JPEG, WebP, BMP or existing diagram JSON files. Edits auto-save to the local workspace and restore automatically after page refresh, with version history comparison and rollback.

The built-in graphical editor supports adding/deleting nodes (rectangles, ellipses, diamonds, trapezoids, hexagons, cylinders, predefined processes, I/O parallelograms, PID controllers, integrators, summing junctions and dashed containers), snap-to-align dragging, handle resizing, multi-select grouping, alignment/distribution, copy/paste, undo/redo, LaTeX & scientific symbol entry, and full edge editing (create, relink, reverse arrows, drag bend handles, line jumps).

Export one image or the full queue to VSDX, PNG and JSON, optionally adding PPTX, PDF and SVG. Batch jobs feature live progress and elapsed timers, pause/cancel controls, Office subprocess timeout guards, custom output filenames, failed-job retry, workspace disk usage statistics & safe cleanup, and automatic clearing of stale downloads after failed exports. Review the actual render, visual score, arrow-direction consistency check, or upload a ground-truth JSON for 6-dimension semantic evaluation. Rendering needs desktop Visio and PowerShell 7.5+, plus PowerPoint for PPTX.

The server listens on loopback only. Files persist in `outputs/studio/` when removed from the queue. Close the launch window to stop the service. For the optional browser test, install Playwright and its Chromium browser and run `python tests/studio_browser.py`.

## Example · PID digital twin control system

[Download the editable Visio file](examples/pid.vsdx) · [Reviewed JSON](examples/pid.json) · [Source image](examples/pid-source.png)

| Original | Automatic draft | Reviewed drawing |
| --- | --- | --- |
| ![PID reference](examples/pid-source.png) | ![Visio output from the image parser](docs/images/pid-auto.png) | ![Visio output from the reviewed JSON](docs/images/pid-reviewed.png) |

The parser detected 39 boxes, including 5 dashed frames and 23 rounded rectangles, 19 connections and one dashed divider. It recovered both 5G labels and traced the antenna as editable contours. The reviewed version redraws the antenna, adjusts typography and corrects the source spelling `paremeters` to `parameters`. Its 94 native shapes include 46 shapes with editable text and 19 connectors glued at both ends.

At nine square sizes from 506 to 3036 pixels and four JPEG quality settings, the parser recovered 39 boxes and 19 connections, including five bidirectional arrows. Endpoints and arrow directions matched the reviewed model. These tests check geometry, not OCR accuracy.

## What It Does

- Rebuilds diagrams as native editable Visio shapes, text, and connectors.
- Avoids using a full-page embedded screenshot as the final output.
- Supports full figure reconstruction, style transfer, package inspection, and optional export to PNG/SVG/PDF/PPTX.
- Provides PowerShell/Visio COM helpers for repeatable native-shape drawing.
- Supports self-loop connectors with an automatically generated loop around the node.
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

### Start from an image

Run these commands from the project root. Use a new directory for each run.

```powershell
python -m pip install -r requirements.txt
python scripts/image_to_diagram.py examples/pid-source.png outputs/pid-auto --render
```

The parser writes `diagram.json`. With `--render`, desktop Visio and PowerShell 7.5+ also produce `diagram.vsdx` and `diagram.png`. Local Windows OCR defaults to `en-US`. Select an installed language with `--language zh-CN` or use `--no-ocr` for geometry only. Omit `--render` to generate JSON without Visio.

The parser enhances faint lines, converts dark pages to light backgrounds and retries tiny images at double scale when no blocks survive. A solid dot can join crossing wires. Label assignment checks overlap and node shape. Review junctions, spelling and equations manually. The parser keeps common operators and Unicode scientific notation returned by OCR.

### Compare a reference and a reconstruction (multi-dimensional evaluation)

```powershell
python scripts/visual_score.py examples/pid-source.png docs/images/pid-auto.png --model outputs/pid-auto/diagram.json
python scripts/visual_score.py --model outputs/pid-auto/diagram.json --ref-model examples/pid.json
```

This command runs without Visio. Visual similarity uses `100 * (0.7 * edge F1 + 0.3 * (1 - RGB MAE / 255))`. Passing `--model` also runs image-based arrow polarity verification against the source image to flag reversed arrowheads. Passing `--model` and `--ref-model` computes a 6-dimension weighted semantic evaluation: shape accuracy (20%), text accuracy (20%), connection topology (25%), arrow direction accuracy (15%), layout fidelity (10%), and color/style fidelity (10%).

Each run also writes `review.json`, a checklist of labels, connections, arrow directions, traced contours, scientific/control elements (PID, integrators, summing junctions, LaTeX formulas) and detected feedback loops whose semantics still need human verification. It does not provide OCR confidence or semantic recognition.

To request an optional multimodal review, set `OPENAI_API_KEY` and add `--vision-review` to the parser command. The default model is `gpt-4o-mini`. Choose another with `--vision-model`, or set `OPENAI_BASE_URL` for a compatible API. This uploads the source image. Suggestions go to `review.json` and never overwrite the diagram model automatically.

Use light backgrounds with dark borders. The parser adjusts detection scale using glyph heights, suppresses aligned lettering and maps coordinates back to source pixels. It detects rectangles, rounded boxes, ellipses, diamonds, hexagons, trapezoids, I/O parallelograms, cylinders, predefined processes, multi-level nested dashed containers and solid fills. It handles orthogonal routes, crossing line jumps (`jump: true`), straight diagonal links between nodes and regular horizontal or vertical dashes, preserves Greek letters/subscripts/operators with canonical `latex` metadata (and optional `--formula-ocr` via `rapid-latex-ocr`), and traces small symbols near open wire ends. Check labels, junctions, arrow directions and icons before delivery.

### Render the reviewed JSON

Edit [pid.json](examples/pid.json) to change labels, geometry and links. Rendering the reviewed file requires desktop Visio and PowerShell 7.5+ and works without Python.

```powershell
pwsh -NoProfile -File scripts/visio_rebuild_scaffold.ps1 `
  -DiagramPath examples/pid.json -VsdxPath outputs/pid.vsdx -ExportFormats png
```

Omit `-ExportFormats png` for a VSDX alone. JSON-mode PNG export includes the reference canvas margins. The temporary frame used for export is absent from the saved document.

The [schema](scripts/diagram.schema.json) defines version 1. Use UTF-8 with literal Unicode labels. `canvas.width` and `canvas.height` are the reference dimensions. Each `bounds` array contains `[left, top, width, height]` in canvas units, measured from the top left. Each node has a unique `id` and a `type` of `rectangle`, `ellipse`, `diamond`, `hexagon`, `trapezoid`, `io`, `cylinder`, `process` or `text`. Optional node properties include `latex` (stored in JSON and Visio `User.RebuildLatex`) and `groupId`. Optional edge property `jump: true` enables Visio line jumps at crossings. `text` nodes have no visible border or fill. Node order determines drawing order. `fill` and `stroke` accept `#RRGGBB` or `none`. `fontSize` and `linePt` use points. Each edge connects `from` and `to` node IDs with dynamic glue. Use the same ID for `from` and `to` for a self-loop. `arrow` accepts 0, 4 or 5. `locked` excludes a node from correction while leaving it editable in Visio.

- `canvas.dpi` sets the page dimensions in inches when both page overrides are omitted. The parser assumes 96 dpi.
- `roundPx` sets a rectangle's corner radius. Use `dash` for the Visio line pattern (1 solid, 2 dashed), and `beginArrow` and `arrow` for the two ends.
- Set `"container": true` on a rectangle to allow routing through it, or use `false` to disable container inference. Only unfilled rectangles enclosing a smaller non-text node are inferred as containers. Set the flag explicitly on existing filled frames.
- Ordinary edges use Visio routing. Solid/bordered nodes (rectangles, ellipses, diamonds) are marked as placeable obstacles while enclosing container frames and text-only nodes stay non-blocking (`ObjType=0`). Set `routing: "automatic"` to let Visio recompute routes as nodes move and avoid shapes. For an explicit fixed route, specify `fromAnchor` and `toAnchor` as fractions of the node bounds from the top left, and `via` as an ordered list of bend points on the canvas. An omitted anchor on an explicit route defaults to the center. Aligned adjacent bends follow the endpoints. Fixed interior bends do not automatically avoid obstacles. Self-loops without a route receive a default loop above or below the node.
- Use `paths[].points` for standalone polylines such as dividers and icons. These take at least two canvas points and have no glue.

### Refine the automatic draft

```powershell
python scripts/visual_correct.py outputs/pid-auto/diagram.json examples/pid-source.png outputs/refined
```

For a real diagram, replace the first two arguments with your initial JSON and a matching PNG or JPEG. Use a fresh directory for the third argument. The script leaves both inputs unchanged. The result contains `diagram.json`, `diagram.vsdx`, `before.png`, `diagram.png`, a 4x amplified grayscale residual `difference.png` and `report.json`. The report lists proposed edits, acceptance, review IDs, stopping reason and mean absolute RGB error on the 0 to 255 scale. Lower values indicate closer pixel agreement. Check text and connectivity separately.

The script compares images at the preview aspect ratio using the reference long side capped at 2048 pixels. By default, `--aspect-mode fit` scales the image proportionally and pads the remaining area white. Use `--aspect-mode strict` to enforce the former 1.5% ratio limit, or `--aspect-mode stretch` to resize without preserving proportions. The default search radius is 32 comparison pixels (`--radius 1..128`). It uses local edges for translation, long straight sides for rectangle resizing and uniform interior pixels for solid fills. Use `--keep-colors` to preserve the chosen palette. Rectangular containers stay fixed while children may move within them without colliding. The default limit is three rounds (`--rounds 1..10`). The tool leaves text content and edge definitions unchanged.

The script checks each node locally, renders overlapping comparison regions separately and retries without edits that fail to improve their region. A fresh Visio render must also reduce overall error. Each round reports `accepted_ids`, `rejected_ids` and `trials` with global error and local changes.

On this PID image, edits to 16 nodes reduced mean absolute RGB error from 11.52 to 10.90 on a 0–255 scale (about 5.4%). See the [automatically refined preview](docs/images/pid-refined.png). The reviewed preview above comes from manual edits to the JSON.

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
- Python with NumPy and Pillow for correction. Image parsing also uses OpenCV and optionally Windows OCR.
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

`visio_page_tools.ps1 -VsdxPath example.vsdx -InspectPackage` reports all pages in document order. `-PageIndex 2` limits the report to page 2. Exports use one selected page (default 1), including PDF. Existing export files at the requested destinations are replaced individually. Use a fresh output directory to keep older exports.

PPTX uses editable PowerPoint shapes, text, connectors and freeforms. Attached endpoints follow exported nodes. Two- to five-segment orthogonal routes—including Visio obstacle-avoidance detours and explicit `via` bends—map onto native OOXML `bentConnector2..5` presets and bend adjustments while keeping live glue. Longer, diagonal or unmappable attached detours use straight connectors joined at tiny transparent rectangles. Endpoints follow moved nodes while interior bends stay fixed, so the outer segments may become diagonal. Unattached polylines remain independent freeforms.

Text export preserves mixed fonts, size, emphasis, paragraph alignment, vertical alignment and margins. Line weights use points. Compound dashes use the closest Office preset. JSON arrows 4 and 5 map to triangle and stealth heads.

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
