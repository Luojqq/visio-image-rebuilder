# Visio Image Rebuilder

[简体中文](README.md) | [English](README.en.md)

把参考图片和流程图重建为可编辑的 Microsoft Visio `.vsdx` 文件。本 Fork 在原项目基础上增加 JSON 图表中间表示、自动视觉纠错、多页导出与更稳妥的文件写入流程。

原作者项目：[ayuanyuan666-cpu/visio-image-rebuilder](https://github.com/ayuanyuan666-cpu/visio-image-rebuilder)。此仓库保留原项目历史；改进记录见 [CHANGELOG.md](CHANGELOG.md)。

## 功能

- 用 Visio 原生形状、文本和动态连接线重建图表，保持 `.vsdx` 可编辑。
- 通过 JSON 描述画布、形状和连接线；先校验数据，再调用 Visio 绘制。
- 对已有 JSON 和参考图执行有限的自动位置、矩形尺寸及纯色填充纠错。
- 检查多页文档，按指定页面导出 PNG、SVG、PDF 和 PPTX。
- 覆盖现有文件时先写入临时文件并校验；可选创建备份。

## 环境

- Windows 桌面版 Microsoft Visio：绘制、渲染及格式导出需要。
- PowerShell 7.5 或更新版本：JSON 图表模式需要。
- Python 和依赖包：自动视觉纠错需要。
- Microsoft PowerPoint：仅在导出 PPTX 时需要。

## 快速开始

在 PowerShell 中克隆仓库。已经下载的用户可直接进入仓库根目录。

```powershell
git clone https://github.com/Luojqq/visio-image-rebuilder.git
Set-Location visio-image-rebuilder
```

生成可编辑的 Visio 文件和 PNG 预览（不需要 Python）：

```powershell
pwsh -NoProfile -File scripts/visio_rebuild_scaffold.ps1 `
  -DiagramPath examples/flow.json `
  -VsdxPath outputs/flow.vsdx `
  -ExportFormats png
```

生成的 `outputs/flow.vsdx` 可以直接用 Visio 编辑，`outputs/flow.png` 用于下一步纠错。如果只需要 `.vsdx`，去掉 `-ExportFormats png`。默认等比例缩放并居中。

**重复运行时请换用新文件名。** 如果确实要重画已有文档，`-Overwrite -CreateBackup` 会备份原文件并清空重画指定页（默认为第一页）。导出的图片等同名文件会单独覆盖，建议使用新的导出目录。

## 用 JSON 描述图表

复制 [flow.json](examples/flow.json) 后，可以直接修改文字、位置和颜色，无需改动绘图脚本。例如，下面的最小图表包含两个节点和一条随节点移动的动态连接线：

```json
{
  "version": 1,
  "canvas": {"width": 600, "height": 200},
  "nodes": [
    {"id": "input", "type": "ellipse", "bounds": [40, 60, 160, 80], "text": "输入"},
    {"id": "model", "type": "rectangle", "bounds": [350, 60, 200, 80], "text": "模型分析", "fill": "#DCEBFA"}
  ],
  "edges": [{"from": "input", "to": "model"}]
}
```

- 使用 UTF-8，`canvas` 对应完整参考图。`bounds` 从左上角起算，依次为 `[左, 上, 宽, 高]`。宽高必须为正，形状不能超出画布。
- `type` 支持 `rectangle`、`ellipse`、`text`。`fontSize` 和 `linePt` 的单位是磅。设为 `locked: true` 的节点会跳过纠错，在 Visio 中仍可编辑。
- 节点 ID 不可重复，连线端点需与 ID 大小写一致，暂不支持自环。完整字段见 [JSON Schema](scripts/diagram.schema.json)。

## 自动视觉纠错

纠错需要初始 JSON 和同一张图表对应的参考 PNG/JPEG。JSON 应先由使用者或 AI 根据参考图创建；纠错程序本身不做 OCR，也不会推断缺失节点或更改连线语义。

```powershell
python -m pip install -r requirements.txt
python scripts/visual_correct.py `
  examples/shifted.json `
  outputs/flow.png `
  outputs/refined
```

输出目录必须尚不存在。源 JSON 和参考图不会被覆盖。结果包括修正后的 `diagram.json`、可编辑 `diagram.vsdx`、`before.png`、`diagram.png`、差异图 `difference.png` 和 `report.json`。算法只尝试局部平移、矩形大小调整和均匀纯色填充，并在重新渲染后确认误差下降才接受修改。遮挡、重叠、小形状和不确定匹配会跳过或列入人工复核。

示例用 [shifted.json](examples/shifted.json) 故意移动输入椭圆，并改变“模型分析”矩形的尺寸、位置和填充色。纠错结果如下：

| 修正前 | 修正后 |
| --- | --- |
| ![错位的椭圆和矩形](docs/images/before.png) | ![位置及颜色修正后的流程图](docs/images/diagram.png) |

此受控样例在 900 × 500 比较网格上的 RGB 平均绝对误差从 `3.20243` 降到 `0`；参考图和预览均由同一 Visio 安装渲染。该数值只描述此样例，不能代表其他图片的识别或纠错表现。即使像素误差为零，也应检查文字内容、连接关系和 `.vsdx` 中的可编辑形状。

### 常见问题

- **比例不匹配**：检查参考图是否被裁剪或添加了留白。参考图与比较画布的宽高比偏差超过 1.5% 时，程序会停止。
- **不想改变配色**：在纠错命令末尾添加 `--keep-colors`。
- **节点仍然错位**：查看 `report.json` 中每轮的 `review` 和 `accepted`，对照 `difference.png` 检查残差。默认最多 3 轮，搜索半径 32 个比较像素（比较图长边最多 2048 像素）。可用 `--rounds 5 --radius 48` 调整；偏移很大时先修改初始 JSON。

## 多页检查和导出

检查文档页面和形状：

```powershell
pwsh -NoProfile -File scripts/visio_page_tools.ps1 `
  -VsdxPath outputs/flow.vsdx `
  -InspectPackage
```

用 `-PageIndex 2` 选择第二页。导出格式以逗号分隔，例如 `-ExportFormats png,svg,pdf`。PPTX 使用嵌入 SVG 的单张图片，并非原生 PowerPoint 形状。

## 测试

```powershell
python -m unittest discover -s tests -v
pwsh -NoProfile -File tests/run.ps1
pwsh -NoProfile -File tests/diagram.ps1
```

有 Visio 时运行 `tests/run.ps1 -WithVisio` 和 `tests/diagram.ps1 -WithVisio`，会额外执行 Visio 渲染、纠错和文档检查。PPTX 集成测试使用 `tests/run.ps1 -WithVisio -WithPowerPoint`。

## 安装为 Codex Skill

```powershell
git clone https://github.com/Luojqq/visio-image-rebuilder.git `
  "$env:USERPROFILE\.codex\skills\visio-image-rebuilder"
```

开启新会话后，附上参考图并描述交付要求，例如：“使用 visio-image-rebuilder 重建这张流程图。保留中文标签和动态连接线，只输出可编辑的 .vsdx。” 默认技术标样式和自定义绘图说明见 [SKILL.md](SKILL.md)。

## 限制

- 绘图、预览和纠错依赖 Windows 与桌面版 Visio COM 自动化。
- 自动纠错只处理既有节点的有限几何和纯色属性，不识别图片中的文字或新形状，不调整连接关系。
- 裁剪不一致、比例差异、遮挡和复杂渐变需要人工处理。
- PPTX 导出为 SVG 图片；Visio 文件保留原生可编辑图形。
