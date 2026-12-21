# Changelog

## Unreleased

- Add Stage 4 workbench reliability and full graphical editor: auto-save and reload recovery, JSON project import, version history comparison and rollback, undo/redo/clipboard/delete shortcuts, stale-download clearing after failed exports, live queue progress/timer, pause/cancel/retry, Office subprocess timeouts, custom output filenames, and workspace disk stats/cleanup.
- Add Stage 5 scientific diagram support and multi-dimensional quality evaluation: recognize and render hexagons, trapezoids, I/O parallelograms, cylinders, predefined processes, multi-level nested dashed containers, crossing line jumps (`jump: true`), feedback loops, control blocks (PID/integrator/summing junction) and LaTeX/scientific symbols (`latex` + `User.RebuildLatex`, with optional `rapid-latex-ocr`); add image-based arrow polarity checking and 6-dimension semantic evaluation (shape, text, connections, arrow direction, layout, style).
- Add a loopback-only Chinese workbench with drag-and-drop queues, node editing, undo, source comparison, Office previews, one-round refinement and batch ZIP downloads. Launch with Studio.cmd.

- Detect dotted junctions, normalize faint and dark diagrams, retry tiny schematics and match OCR labels to shape interiors.
- Add local visual scoring, ranked node errors and a score regression check during visual correction.

- Preserve mixed text formatting, alignment, margins, dash styles and distinct triangle and stealth arrowheads in PPTX.
- Add a rectangle container override for routing. Only infer containers from unfilled enclosing frames.

- Mark Visio nodes as placeable obstacles (`ObjType=1`) while keeping enclosing container frames and text-only nodes non-blocking (`ObjType=0`) for reliable automatic obstacle avoidance.
- Preserve Visio obstacle-avoidance detours and explicit `via` bends in PPTX export by mapping 2-to-5-segment orthogonal routes onto glued OOXML `bentConnector2..5` presets with computed bend adjustments, using connected segments with fixed bend junctions for longer or non-orthogonal attached routes.
- Export editable PowerPoint native shapes, text, glued elbow connectors, and freeforms instead of a flattened SVG picture.
- Allow self-loop edges and create a default route around their node when no route is supplied.
- Support fit, strict and stretch aspect-ratio modes during visual correction, with fit as the default.
- Add an optional multimodal image-review report and a local checklist for OCR, connectors, arrows, and traced contours.
- Add an explicit automatic routing mode that delegates connector rerouting and obstacle avoidance to Visio.
- Normalize detection scale, filter lettering and test PID connections and arrow directions across sizes and JPEG qualities.
- Detect ellipses, diamonds, solid fills, diagonal links and regular dashed connectors. Trace small symbols near open wire ends and render editable diamonds in Visio.
- Verify edits per node, preserve rectangular containment and report accepted and rejected changes with render errors.
- Parse block diagrams into JSON with OpenCV and optional Windows OCR, with an option to render directly to Visio and PNG.
- Support dashed frames, rounded corners, polylines, arrowheads at either end and glued routes with explicit bends.
- Replace the public example with the PID reference, automatic preview, reviewed JSON, preview and editable VSDX. Keep the earlier flowchart as a test fixture.

- Add a versioned JSON diagram format and schema validation for native Visio rendering.
- Add bounded, render-verified visual correction for node positions, rectangle sizes and solid fills.
- Add multi-page package inspection, selected-page export and safer staged replacement with optional backups.
- Add integration and unit tests for the existing PowerShell helpers and new JSON/correction workflow.
- Document setup, JSON format, correction limits, tests and the PID example in Chinese and English.

## Upstream

The initial history is from [ayuanyuan666-cpu/visio-image-rebuilder](https://github.com/ayuanyuan666-cpu/visio-image-rebuilder).
