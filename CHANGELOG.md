# Changelog

## Unreleased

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
