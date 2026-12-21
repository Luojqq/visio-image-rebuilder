# Visio Image Rebuilder

[简体中文](README.md) | [English](README.en.md)

把截图、论文架构图和流程图重建为可编辑的 Microsoft Visio `.vsdx`。可以从图片自动生成 JSON 初稿，也可以直接修改校对好的 JSON 并重新绘制。

原作者项目：[ayuanyuan666-cpu/visio-image-rebuilder](https://github.com/ayuanyuan666-cpu/visio-image-rebuilder)。此仓库保留原项目历史；改进记录见 [CHANGELOG.md](CHANGELOG.md)。

## 本地图纸工作台

在 Windows 项目目录执行 `python -m pip install -r requirements.txt`，然后双击 `Studio.cmd`，或运行 `python scripts/studio_server.py`。启动窗口会显示本机地址并打开浏览器。仅识别和编辑草图可不装 Office。实际渲染、自动纠错和文件导出需要桌面版 Visio 与 PowerShell 7.5+，PPTX 还需要桌面版 PowerPoint。

1. 先选择已安装的 OCR 语言或“仅图形”。拖入一张或多张 PNG、JPEG、WebP、BMP，或直接打开已有项目 JSON，也可载入 PID 示例。所有编辑会自动保存，刷新页面后可自动恢复工作区。
2. 支持完整图形编辑：新增/删除节点（含矩形、椭圆、菱形、梯形、六边形、圆柱、预定义过程、输入输出、PID 控制器、积分器、求和节点、虚线分组框）、拖动智能吸附与控制点缩放、多选组合/拆组、对齐与等距分布、复制粘贴（Ctrl+C/V/D）、撤销重做（Ctrl+Z/Y）、公式 LaTeX 与快捷科研符号输入，以及连接线新增、重连、反向、拖动折点和交叉跳线。
3. “导出当前图”或“批量导出”默认生成 VSDX、PNG 和 JSON，可勾选 PPTX、PDF、SVG。支持实时进度条与耗时、队列暂停/取消、失败单任务重试、Office 超时保护、自定义输出文件名、历史版本对比回滚、工作区磁盘占用统计与安全清理。导出失败会自动清空过期下载链接，避免误用旧版本。
4. 导出后可查看 Visio 实际渲染、视觉评分与箭头方向一致性检查，也可载入标注基准 JSON 执行六维质量评价（图形 20%、文字 20%、连接 25%、箭头方向 15%、布局 10%、样式 10%）。“自动纠错一轮”针对当前图片生成独立修订版。

服务只监听 `127.0.0.1`，不调用在线识别。原图、草稿快照和每次导出保存在 `outputs/studio/` 下的独立目录。移出队列不会删除原文件。关闭启动窗口可停止服务。

浏览器回归测试另需 `python -m pip install playwright` 和 `python -m playwright install chromium`，然后运行 `python tests/studio_browser.py`。

## 案例 · PID 数字孪生控制系统

[下载可编辑 Visio 文件](examples/pid.vsdx) · [查看校对版 JSON](examples/pid.json) · [查看原图](examples/pid-source.png)

| 参考原图 | 自动识别初稿 | 人工校对版 |
| --- | --- | --- |
| ![PID 系统原图](examples/pid-source.png) | ![从 PNG 自动生成的 Visio 预览](docs/images/pid-auto.png) | ![校对后的 Visio 预览](docs/images/pid-reviewed.png) |

本次自动解析从 1012 × 1012 的原图中提取出 39 个框（含 5 个虚线分区、23 个圆角框）、19 条连线和 1 条虚线分隔线。两处 5G 文字都已识别，天线描成了可编辑的独立轮廓，仍需核对细节。

在同一张图的 9 种尺寸（边长 506 至 3036 像素）和 4 种 JPEG 压缩质量下，均检出 39 个框、19 条连线和 5 条双向箭头，连接关系和箭头方向与校对版一致。这组测试只核对几何结构，不代表 OCR 准确率。

校对版补绘了天线，调整了排版，并将原图的 `paremeters` 更正为 `parameters`。文件包含 94 个原生形状，其中有 46 个带文字的形状和 19 条两端已连接的线。移动交换机时，连线端点和相邻拐点会跟随移动。

## 功能

- 用 Visio 原生形状、文本和动态连接线重建图表，保持 `.vsdx` 可编辑。
- 用 JSON 设置虚线、圆角、双向箭头和任意折线路径，绘制前自动校验。
- 支持同一节点上的自环连接，并自动在节点上方或下方生成回路。
- 对已有 JSON 和参考图执行有限的自动位置、矩形尺寸及纯色填充纠错。
- 检查多页文档，按指定页面导出 PNG、SVG、PDF 和 PPTX。
- 覆盖现有文件时先写入临时文件并校验；可选创建备份。

## 环境

- Windows 桌面版 Microsoft Visio：绘制、渲染及格式导出需要。
- PowerShell 7.5 或更新版本：JSON 图表模式需要。
- 图片解析和视觉纠错需要 Python 及 `requirements.txt` 中的依赖。文字识别使用本机 Windows OCR 和相应语言包。
- Microsoft PowerPoint：仅在导出 PPTX 时需要。

## 快速开始

在 PowerShell 中克隆仓库。已经下载的用户可直接进入仓库根目录。

```powershell
git clone https://github.com/Luojqq/visio-image-rebuilder.git
Set-Location visio-image-rebuilder
```

### 从图片自动生成初稿

```powershell
python -m pip install -r requirements.txt
python scripts/image_to_diagram.py examples/pid-source.png outputs/pid-auto --render
```

使用全新的输出目录。程序在本机生成 `diagram.json`，加上 `--render` 会同时生成 `diagram.vsdx` 和 `diagram.png`。默认识别英文（`en-US`）。简体中文图片可加 `--language zh-CN`。使用 `--no-ocr` 仅提取几何结构，省略 `--render` 可在没有 Visio 的环境生成 JSON。

解析器会尝试增强浅色线条、反转深色底图，并在小图未找到节点时放大重试。深色图会转换为浅底样式。交叉处有明显实心圆点时会生成共享节点。文字归属会检查重叠面积和图形轮廓，可保留 OCR 返回的希腊字母、上下标字符和常见运算符。复杂公式、交叉点和文字拼写仍需人工检查。

### 比较原图与重建图（含多维质量评价）

```powershell
python scripts/visual_score.py examples/pid-source.png docs/images/pid-auto.png --model outputs/pid-auto/diagram.json
python scripts/visual_score.py --model outputs/pid-auto/diagram.json --ref-model examples/pid.json
```

该命令无需 Visio。视觉评分为 `100 × (0.7 × 边缘 F1 + 0.3 × (1 − RGB MAE / 255))`；传入 `--model` 时还会基于源图端点像素特征核查箭头方向一致性，识别视觉高分但箭头反向的问题。传入 `--model` 与 `--ref-model` 时按六维加权指标评测：图形识别（20%）、文字识别（20%）、连接关系（25%）、箭头方向（15%）、布局还原（10%）和颜色样式（10%）。

纠错报告 `report.json` 包含 `initial_quality`、`final_quality` 和 `score_change`。按 `final_quality.regions` 的顺序检查局部误差最大的节点。若修改降低综合分，即使平均颜色误差减小也会被拒绝。

每次解析还会生成 `review.json` 校对清单，列出待核对的文字、连线与箭头、描摹路径，以及识别出的科研控制元件（PID、积分器、求和节点、LaTeX 公式）和反馈回路。该清单能帮助人工复核，但不代表 OCR 置信度或语义识别结果。

解析器适合浅底、深色边框的框图。它按字形大小调整检测分辨率，过滤成行的文字笔画，再将坐标还原到原图。支持矩形、圆角矩形、椭圆、菱形、六边形（`hexagon`）、梯形（`trapezoid`）、输入输出平行四边形（`io`）、圆柱体（`cylinder`）、预定义过程（`process`）、多层嵌套虚线分组框（`container`）和纯色填充。除横竖折线外，还能识别两端靠近节点的直斜线、规则横竖虚线、交叉线与跳线（`jump`）。文字识别保留希腊字母、上下标及常见运算符并自动提取规范 `latex` 字段（可选 `--formula-ocr` 调用本机 `rapid-latex-ocr`）。部分开放线端附近的小图标可描成独立路径，但不能识别图标含义。请核对文字、箭头方向、分支和图标，尤其是线条相交或原图模糊的区域。加 `--vision-review` 可调用多模态模型辅助审查，源图会上传到配置的服务，结果写入 `review.json`，不会自动覆盖图表 JSON。

配置 `OPENAI_API_KEY` 后显式运行 `python scripts/image_to_diagram.py source.png outputs/draft --vision-review`。默认使用 `gpt-4o-mini`，可用 `--vision-model` 修改模型，或用 `OPENAI_BASE_URL` 设置兼容接口。在线审查会上传原图。模型输出是复核建议，仍需人工确认。

### 用校对版 JSON 重绘

已安装 Visio 和 PowerShell 7.5+ 即可运行这一步，无需 Python。

```powershell
pwsh -NoProfile -File scripts/visio_rebuild_scaffold.ps1 `
  -DiagramPath examples/pid.json `
  -VsdxPath outputs/pid.vsdx `
  -ExportFormats png
```

生成的 `outputs/pid.vsdx` 可以直接用 Visio 编辑，`outputs/pid.png` 用于预览。如果只需要 `.vsdx`，去掉 `-ExportFormats png`。默认等比例缩放并居中。

**重复运行时请换用新文件名。** 如果确实要重画已有文档，`-Overwrite -CreateBackup` 会备份原文件并清空重画指定页（默认为第一页）。导出的图片等同名文件会单独覆盖，建议使用新的导出目录。

## 用 JSON 描述图表

复制 [pid.json](examples/pid.json) 后，可以直接修改文字、位置和颜色，无需改动绘图脚本。例如，下面的最小图表包含两个节点和一条随节点移动的动态连接线：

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
- `type` 支持 `rectangle`、`ellipse`、`diamond`（菱形）、`hexagon`（六边形）、`trapezoid`（梯形）、`io`（平行四边形）、`cylinder`（圆柱）、`process`（预定义过程）、`text`。节点可选 `latex`（保存公式并在 Visio 写入 `User.RebuildLatex`）和 `groupId`（组合标识），连线可选 `jump: true`（交叉跳线）。`fontSize` 和 `linePt` 的单位是磅。设为 `locked: true` 的节点会跳过纠错，在 Visio 中仍可编辑。
- 节点 ID 不可重复，连线端点需与 ID 大小写一致。`from` 与 `to` 可指向同一节点以创建自环，也可用 `via` 自定义回路。完整字段见 [JSON Schema](scripts/diagram.schema.json)。
- `canvas.dpi` 用于将画布尺寸换算成英寸，未指定纸张宽高时生效。图片解析器默认使用 96。
- 矩形用 `roundPx` 指定圆角半径。边框、连线和路径用 `dash` 选择 Visio 线型，1 为实线，2 为虚线。`beginArrow` 和 `arrow` 分别设置起点、终点箭头，0 表示无箭头。
- 矩形可设置 `"container": true` 让 Visio 连线穿过，或设置 `false` 禁止自动识别为容器。省略时仅将包住较小非文本节点的无填充矩形识别为容器。已有的填色容器需显式设置为 `true`。
- 普通 `edges` 由 Visio 自动布线。常规形状（矩形、椭圆、菱形）会标记为可避障节点，包裹子节点的矩形容器与纯文本节点不作为障碍；设置 `routing: "automatic"` 可让 Visio 按移动的节点重新计算路线并绕开图形。要指定固定走线，可用 `fromAnchor`、`toAnchor` 设置节点内的相对坐标（左上角为 `[0,0]`，右侧中点为 `[1,0.5]`），用 `via` 按顺序列出画布上的拐点。指定走线后，未指定的锚点默认在节点中心。固定中间拐点不自动避障。自环未指定路线时，会在节点上方或下方生成默认回路。
- 独立图标和分隔线用 `paths[].points` 指定至少两个画布坐标点。独立路径不会跟随节点。

## 自动视觉纠错

用图片解析生成的自动初稿和原图运行纠错。若尚未安装依赖，请先执行 `python -m pip install -r requirements.txt`。

```powershell
python scripts/visual_correct.py outputs/pid-auto/diagram.json examples/pid-source.png outputs/refined
```

请使用新目录。程序保留输入文件，输出修正后的 `diagram.json`、`diagram.vsdx`、`before.png`、`diagram.png`、差异图 `difference.png` 和 `report.json`。程序尝试局部平移、矩形尺寸和纯色填充调整。矩形容器保持原位，内部节点可在不越界、不碰撞的前提下调整。文字内容、连线关系和缺失图标需要单独校对。

程序按节点检查修改前后区域，分开渲染有重叠的比较区域，剔除局部无改善的修改，再用 Visio 验证保留的修改能否降低整图误差。`report.json` 的 `accepted_ids`、`rejected_ids` 分别列出每轮接受和拒绝的节点，`trials` 记录各次渲染的整图误差和局部变化。

参考图片比例不同时，默认 `--aspect-mode fit` 会等比例缩放并在空白处补白。可用 `--aspect-mode strict` 保留 1.5% 的旧比例校验，或用 `--aspect-mode stretch` 强制拉伸。图片有裁剪或留白差异时仍需人工确认对齐。

本次 PID 测试保留了 16 个节点的调整，RGB 平均绝对误差从 11.52 降到 10.90（0–255），降低约 5.4%。[查看自动纠错预览](docs/images/pid-refined.png)。上方的校对版由人工调整 JSON 后重新生成。

### 常见问题

- **比例不匹配**：默认会等比例适配并补白。使用 `--aspect-mode strict` 时，参考图与比较画布宽高比偏差超过 1.5% 会停止。裁剪差异仍需人工检查。
- **不想改变配色**：在纠错命令末尾添加 `--keep-colors`。
- **节点仍然错位**：查看 `report.json` 中每轮的 `review` 和 `accepted`，对照 `difference.png` 检查残差。默认最多 3 轮，搜索半径 32 个比较像素（比较图长边最多 2048 像素）。可用 `--rounds 5 --radius 48` 调整；偏移很大时先修改初始 JSON。

## 多页检查和导出

检查文档页面和形状：

```powershell
pwsh -NoProfile -File scripts/visio_page_tools.ps1 `
  -VsdxPath outputs/pid.vsdx `
  -InspectPackage
```

用 `-PageIndex 2` 选择第二页。导出格式以逗号分隔，例如 `-ExportFormats png,svg,pdf`。PPTX 使用可编辑的 PowerPoint 原生形状、文字、连接符和自由曲线。

PPTX 保留分段字体、字号、粗体、斜体、下划线、段落对齐、垂直对齐与文本边距。线宽以磅换算，复合虚线采用接近的 Office 线型。JSON 箭头 4 和 5 分别映射为三角和凹尾箭头。

可表达的 2 至 5 段正交连线使用单个原生折线连接符。超过 5 段、带斜向折点或无法用单个预设还原的复杂连线会拆成多条直线连接符，通过透明小矩形连接各折点。移动节点时，已粘附的端点跟随节点，中间折点保持原位，首尾段可能变斜。未粘附的折线仍为独立自由曲线。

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

