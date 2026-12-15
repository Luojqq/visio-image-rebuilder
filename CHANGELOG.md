# Changelog

## Unreleased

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
