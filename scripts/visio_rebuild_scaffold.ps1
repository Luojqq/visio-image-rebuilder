param(
    [Parameter(Mandatory=$true)]
    [string]$VsdxPath,

    [double]$PageW = 9.25,
    [double]$PageH = 6.49,
    [double]$RefW = 1448.0,
    [double]$RefH = 1086.0,

    [string]$PreviewPath,

    [string[]]$ExportFormats,

    [string]$OutputDir,
    [string]$OutputBaseName,

    [switch]$CreateBackup,
    [switch]$Overwrite,
    [ValidateRange(1,2147483647)][int]$PageIndex = 1,
    [ValidateSet('Fit','Stretch')][string]$ScaleMode = 'Fit',
    [string]$DiagramPath
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'visio_export_formats.ps1')
. (Join-Path $PSScriptRoot 'visio_package.ps1')

$diagram = $null
if ($DiagramPath) {
    if ($PSVersionTable.PSVersion -lt [version]'7.5') { throw 'Use pwsh 7.5+ for -DiagramPath.' }
    if ($PSBoundParameters.ContainsKey('RefW') -or $PSBoundParameters.ContainsKey('RefH')) {
        throw 'Use canvas.width and canvas.height in JSON instead of RefW and RefH.'
    }
    . (Join-Path $PSScriptRoot 'visio_diagram.ps1')
    $diagram = Read-VisioDiagram $DiagramPath
    $RefW = $diagram.canvas.width
    $RefH = $diagram.canvas.height
    if (!$PSBoundParameters.ContainsKey('PageW') -and !$PSBoundParameters.ContainsKey('PageH') -and $diagram.canvas.dpi) {
        $PageW = $RefW / $diagram.canvas.dpi
        $PageH = $RefH / $diagram.canvas.dpi
    }
}

foreach ($value in $PageW,$PageH,$RefW,$RefH) {
    if (-not ($value -gt 0) -or [double]::IsInfinity($value)) {
        throw 'Page and reference dimensions must be finite and positive.'
    }
}
$scaleX = $PageW / $RefW
$scaleY = $PageH / $RefH
if ($ScaleMode -eq 'Fit') {
    $scaleX = $scaleY = [Math]::Min($scaleX, $scaleY)
}
$offsetX = ($PageW - $RefW * $scaleX) / 2
$offsetY = ($PageH - $RefH * $scaleY) / 2
function VX([double]$x) { $script:offsetX + $x * $script:scaleX }
function VY([double]$y) { $script:PageH - $script:offsetY - $y * $script:scaleY }
function Assert-CanvasBounds([double]$x, [double]$y, [double]$w = 0, [double]$h = 0) {
    if (-not ($x -ge 0 -and $y -ge 0 -and $w -ge 0 -and $h -ge 0 -and
        $x + $w -le $script:RefW + 1e-8 -and $y + $h -le $script:RefH + 1e-8)) {
        throw "Geometry ($x, $y, $w, $h) outside reference bounds ($script:RefW x $script:RefH)."
    }
}
function RGBF([int]$r, [int]$g, [int]$b) { "RGB($r,$g,$b)" }
function UE([string]$text) {
    return [regex]::Replace($text, '\\u([0-9A-Fa-f]{4})', {
        param($m)
        return [string]([char][Convert]::ToInt32($m.Groups[1].Value, 16))
    })
}

$C = @{
    Blue = RGBF 31 95 184
    Purple = RGBF 122 88 166
    Green = RGBF 90 132 64
    Teal = RGBF 20 132 150
    Orange = RGBF 231 116 26
    Black = RGBF 17 17 17
    Gray = RGBF 95 95 95
    White = RGBF 255 255 255
    BlueSoft = RGBF 243 248 255
    PurpleSoft = RGBF 251 248 255
    GreenSoft = RGBF 246 251 241
    OrangeSoft = RGBF 255 248 239
    TechBidBoxFill = RGBF 198 216 240
    TechBidBoxLine = RGBF 0 176 240
    TechBidArrow = RGBF 0 170 240
}

function Set-Cell($shape, [string]$cell, [string]$formula) {
    try { $shape.CellsU($cell).FormulaU = $formula } catch {
        throw "Shape $($shape.ID), cell $cell, formula '$formula': $($_.Exception.Message)"
    }
}

function Style-Shape($shape, [string]$fill, [string]$line, [double]$linePt = 0.8, [int]$dash = 1, [double]$roundPx = 0) {
    if ($fill -eq 'none') {
        Set-Cell $shape 'FillPattern' '0'
    } else {
        Set-Cell $shape 'FillPattern' '1'
        Set-Cell $shape 'FillForegnd' $fill
    }
    if ($line -eq 'none') {
        Set-Cell $shape 'LinePattern' '0'
    } else {
        Set-Cell $shape 'LinePattern' ([string]$dash)
        Set-Cell $shape 'LineColor' $line
        Set-Cell $shape 'LineWeight' "$linePt pt"
    }
    if ($roundPx -gt 0) {
        Set-Cell $shape 'Rounding' "$($roundPx * $script:scaleX) in"
    }
}

function Set-Text($shape, [string]$text, [double]$size = 10, [string]$color = $C.Black, [bool]$bold = $false, [bool]$italic = $false, [int]$align = 1, [string]$fontFormula = '0') {
    $shape.Text = $text
    Set-Cell $shape 'Char.Font' $fontFormula
    Set-Cell $shape 'Char.Size' "$size pt"
    Set-Cell $shape 'Char.Color' $color
    $style = 0
    if ($bold) { $style += 1 }
    if ($italic) { $style += 2 }
    Set-Cell $shape 'Char.Style' ([string]$style)
    Set-Cell $shape 'Para.HorzAlign' ([string]$align)
    Set-Cell $shape 'VerticalAlign' '1'
    foreach ($m in 'LeftMargin','RightMargin','TopMargin','BottomMargin') {
        Set-Cell $shape $m '1 pt'
    }
}

function Set-CjkText($shape, [string]$text, [double]$size = 12, [string]$color = $C.Black, [int]$align = 1) {
    Set-Text $shape $text $size $color $false $false $align 'FONT("SimSun")'
    Set-Cell $shape 'Char.AsianFont' 'FONT("SimSun")'
}

function RectTL([double]$x, [double]$y, [double]$w, [double]$h, [string]$text = '', [string]$fill = 'none', [string]$line = $C.Black, [double]$size = 10, [bool]$bold = $false, [double]$linePt = 0.8, [int]$dash = 1, [double]$roundPx = 6) {
    Assert-CanvasBounds $x $y $w $h
    $s = $script:Page.DrawRectangle((VX $x), (VY ($y + $h)), (VX ($x + $w)), (VY $y))
    Style-Shape $s $fill $line $linePt $dash $roundPx
    if ($fill -ne 'none' -or $line -ne 'none') { Set-Cell $s 'ObjType' '1' }
    if ($text -ne '') { Set-Text $s $text $size $C.Black $bold }
    return $s
}

function TextTL([double]$x, [double]$y, [double]$w, [double]$h, [string]$text, [double]$size = 10, [string]$color = $C.Black, [bool]$bold = $false, [bool]$italic = $false, [int]$align = 1) {
    $s = RectTL $x $y $w $h '' 'none' 'none' $size $bold 0 1 0
    Set-Text $s $text $size $color $bold $italic $align
    return $s
}

function OvalTL([double]$x, [double]$y, [double]$w, [double]$h, [string]$text = '', [string]$fill = $C.White, [string]$line = $C.Black, [double]$size = 8, [bool]$bold = $false, [double]$linePt = 0.8) {
    Assert-CanvasBounds $x $y $w $h
    $s = $script:Page.DrawOval((VX $x), (VY ($y + $h)), (VX ($x + $w)), (VY $y))
    Style-Shape $s $fill $line $linePt 1 0
    if ($fill -ne 'none' -or $line -ne 'none') { Set-Cell $s 'ObjType' '1' }
    if ($text -ne '') { Set-Text $s $text $size $C.Black $bold }
    return $s
}

function LineTL([double]$x1, [double]$y1, [double]$x2, [double]$y2, [string]$color = $C.Black, [double]$linePt = 0.8, [bool]$arrowEnd = $false, [bool]$arrowBegin = $false, [int]$dash = 1) {
    Assert-CanvasBounds $x1 $y1
    Assert-CanvasBounds $x2 $y2
    $s = $script:Page.DrawLine((VX $x1), (VY $y1), (VX $x2), (VY $y2))
    Set-Cell $s 'LineColor' $color
    Set-Cell $s 'LineWeight' "$linePt pt"
    Set-Cell $s 'LinePattern' ([string]$dash)
    if ($arrowEnd) { Set-Cell $s 'EndArrow' '4' }
    if ($arrowBegin) { Set-Cell $s 'BeginArrow' '4' }
    return $s
}

function Connect-VisioShapes($From, $To, [string]$Color = $C.TechBidArrow, [double]$LinePt = 1, [int]$Arrow = 5) {
    $edge = $script:Page.Drop($script:Page.Application.ConnectorToolDataObject, 0, 0)
    $edge.CellsU('BeginX').GlueTo($From.CellsU('PinX'))
    $edge.CellsU('EndX').GlueTo($To.CellsU('PinX'))
    Set-Cell $edge 'LineColor' $Color
    Set-Cell $edge 'LineWeight' "$LinePt pt"
    Set-Cell $edge 'EndArrow' "$Arrow"
    Set-Cell $edge 'EndArrowSize' '2'
    return $edge
}

function TechBidRectTL([double]$x, [double]$y, [double]$w, [double]$h, [string]$text = '', [double]$size = 12, [double]$roundPx = 0) {
    $s = RectTL $x $y $w $h '' $C.TechBidBoxFill $C.TechBidBoxLine $size $false 1.0 1 $roundPx
    if ($text -ne '') { Set-CjkText $s $text $size $C.Black 1 }
    return $s
}

function TechBidLineTL([double]$x1, [double]$y1, [double]$x2, [double]$y2, [bool]$arrowEnd = $false, [bool]$arrowBegin = $false) {
    $s = LineTL $x1 $y1 $x2 $y2 $C.TechBidArrow 1.0 $arrowEnd $arrowBegin 1
    if ($arrowEnd) {
        Set-Cell $s 'EndArrow' '5'
        Set-Cell $s 'EndArrowSize' '2'
    }
    if ($arrowBegin) {
        Set-Cell $s 'BeginArrow' '5'
        Set-Cell $s 'BeginArrowSize' '2'
    }
    return $s
}

function DotTL([double]$cx, [double]$cy, [double]$r, [string]$fill, [string]$line = $C.White) {
    return OvalTL ($cx - $r) ($cy - $r) (2 * $r) (2 * $r) '' $fill $line 6 $false 0.4
}

function Assert-RelBox([double]$u, [double]$v, [double]$uw, [double]$vh, [string]$label = 'relative box') {
    if ($u -lt 0 -or $v -lt 0 -or $uw -lt 0 -or $vh -lt 0 -or ($u + $uw) -gt 1 -or ($v + $vh) -gt 1) {
        throw "$label is outside calibrated panel bounds. Use 0-1 local coordinates or enlarge the parent panel."
    }
}

function Assert-RelPoint([double]$u, [double]$v, [string]$label = 'relative point') {
    if ($u -lt 0 -or $v -lt 0 -or $u -gt 1 -or $v -gt 1) {
        throw "$label is outside calibrated panel bounds. Use 0-1 local coordinates or enlarge the parent panel."
    }
}

function RX([double]$x0, [double]$w0, [double]$u) { $x0 + $w0 * $u }
function RY([double]$y0, [double]$h0, [double]$v) { $y0 + $h0 * $v }

function RectRel([double]$x0, [double]$y0, [double]$w0, [double]$h0, [double]$u, [double]$v, [double]$uw, [double]$vh, [string]$text = '', [string]$fill = 'none', [string]$line = $C.Black, [double]$size = 10, [bool]$bold = $false, [double]$linePt = 0.8, [int]$dash = 1, [double]$roundPx = 6) {
    Assert-RelBox $u $v $uw $vh $text
    return RectTL (RX $x0 $w0 $u) (RY $y0 $h0 $v) ($w0 * $uw) ($h0 * $vh) $text $fill $line $size $bold $linePt $dash $roundPx
}

function TextRel([double]$x0, [double]$y0, [double]$w0, [double]$h0, [double]$u, [double]$v, [double]$uw, [double]$vh, [string]$text, [double]$size = 10, [string]$color = $C.Black, [bool]$bold = $false, [bool]$italic = $false, [int]$align = 1) {
    Assert-RelBox $u $v $uw $vh $text
    return TextTL (RX $x0 $w0 $u) (RY $y0 $h0 $v) ($w0 * $uw) ($h0 * $vh) $text $size $color $bold $italic $align
}

function OvalRel([double]$x0, [double]$y0, [double]$w0, [double]$h0, [double]$u, [double]$v, [double]$uw, [double]$vh, [string]$text = '', [string]$fill = $C.White, [string]$line = $C.Black, [double]$size = 8, [bool]$bold = $false, [double]$linePt = 0.8) {
    Assert-RelBox $u $v $uw $vh $text
    return OvalTL (RX $x0 $w0 $u) (RY $y0 $h0 $v) ($w0 * $uw) ($h0 * $vh) $text $fill $line $size $bold $linePt
}

function LineRel([double]$x0, [double]$y0, [double]$w0, [double]$h0, [double]$u1, [double]$v1, [double]$u2, [double]$v2, [string]$color = $C.Black, [double]$linePt = 0.8, [bool]$arrowEnd = $false, [bool]$arrowBegin = $false, [int]$dash = 1) {
    Assert-RelPoint $u1 $v1 'line start'
    Assert-RelPoint $u2 $v2 'line end'
    return LineTL (RX $x0 $w0 $u1) (RY $y0 $h0 $v1) (RX $x0 $w0 $u2) (RY $y0 $h0 $v2) $color $linePt $arrowEnd $arrowBegin $dash
}

function Draw-ReferenceFigure {
    # Replace this example with the task-specific drawing code.
    $labels = @((UE '\u63d0\u4ea4\u7533\u8bf7'), (UE '\u8d44\u6599\u5ba1\u6838'), (UE '\u786e\u8ba4\u5f52\u6863'))
    $previous = $null
    for ($i = 0; $i -lt $labels.Count; $i++) {
        $node = TechBidRectTL ($RefW * 0.32) ($RefH * (0.08 + 0.36 * $i)) ($RefW * 0.36) ($RefH * 0.12) $labels[$i]
        if ($previous) { Connect-VisioShapes $previous $node | Out-Null }
        $previous = $node
    }
}

function Write-VisioDrawing([string]$Path, [bool]$Existing) {
    $app = New-Object -ComObject Visio.InvisibleApp
    $doc = $null
    try {
        if ($Existing) { $doc = $app.Documents.Open($Path) }
        else { $doc = $app.Documents.Add('') }
        if ($PageIndex -gt $doc.Pages.Count) { throw "Page $PageIndex does not exist." }
        $script:Page = $doc.Pages.Item($PageIndex)
        $script:Page.AutoSize = $false
        Set-Cell $script:Page.PageSheet 'PageWidth' "$PageW in"
        Set-Cell $script:Page.PageSheet 'PageHeight' "$PageH in"
        while ($script:Page.Shapes.Count -gt 0) {
            $before = $script:Page.Shapes.Count
            $script:Page.Shapes.Item(1).Delete() | Out-Null
            if ($before -eq $script:Page.Shapes.Count) { throw "Cannot clear page $PageIndex." }
        }
        if ($diagram) { Draw-VisioDiagram $diagram }
        else { Draw-ReferenceFigure }
        if (!$script:Page.Shapes.Count) { throw 'Drawing produced an empty page.' }
        if ($Existing) { $doc.Save() | Out-Null }
        else { $doc.SaveAs($Path) | Out-Null }
        if ($diagram -and $formats -contains 'png') {
            # Page.Export crops to drawing bounds. The temporary frame is never saved.
            $frame = RectTL 0 0 $RefW $RefH -fill 'none' -line $C.White -linePt 0.01 -roundPx 0
            try {
                Export-VisioPageFormats -Document $doc -Page $script:Page -SourcePath $VsdxPath `
                    -Formats png -OutputDir $OutputDir -OutputBaseName $OutputBaseName -PreviewPath $PreviewPath
            } finally { $frame.Delete() | Out-Null }
            $formats = @($formats | Where-Object { $_ -ne 'png' })
        }
        if ($formats.Count) {
            Export-VisioPageFormats -Document $doc -Page $script:Page -SourcePath $VsdxPath `
                -Formats $formats -OutputDir $OutputDir -OutputBaseName $OutputBaseName
        }
    } finally {
        try {
            if ($doc) {
                $doc.Saved = $true
                $doc.Close()
            }
        } finally { $app.Quit() }
    }
}

$VsdxPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($VsdxPath)
if ([IO.Path]::GetExtension($VsdxPath) -ne '.vsdx') { throw 'Expected a .vsdx target.' }
$existing = [IO.File]::Exists($VsdxPath)
if ($existing -and !$Overwrite) { throw "File exists. Choose a new path or specify -Overwrite: $VsdxPath" }
if (!$existing -and $PageIndex -ne 1) { throw 'New drawings start at page 1.' }
$formats = @(Normalize-VisioExportFormats $ExportFormats $PreviewPath)
$dir = [IO.Path]::GetDirectoryName($VsdxPath)
[IO.Directory]::CreateDirectory($dir) | Out-Null
$id = [guid]::NewGuid().ToString('N')
$stage = Join-Path $dir "rebuild-$id.vsdx"
try {
    if ($existing) {
        [IO.File]::Copy($VsdxPath, $stage)
        $originalHash = (Get-FileHash -LiteralPath $stage).Hash
    }
    Write-VisioDrawing $stage $existing
    $report = Get-VisioPageReport $stage $PageIndex
    if (!$report.ShapeCount) { throw 'Visio saved an empty page.' }
    if ($diagram -and ($report.BoundConnectors -ne $diagram.edges.Count -or
        $report.ShapeCount -ne ($diagram.nodes.Count + $diagram.edges.Count + $diagram.paths.Count))) {
        throw 'Saved shapes or bound connectors differ from the JSON diagram.'
    }
    if ($report.PartialConnectors) { Write-Warning "Page $PageIndex has partially bound connectors." }
    if ($existing) {
        if ((Get-FileHash -LiteralPath $VsdxPath).Hash -ne $originalHash) {
            throw 'Target changed during rebuild. Refusing to overwrite it.'
        }
        $backup = [NullString]::Value
        if ($CreateBackup) {
            $stem = [IO.Path]::GetFileNameWithoutExtension($VsdxPath)
            $backup = Join-Path $dir "$stem.backup-$id.vsdx"
        }
        [IO.File]::Replace($stage, $VsdxPath, $backup)
        if ($CreateBackup) { Write-Output "Backup: $backup" }
    } else {
        [IO.File]::Move($stage, $VsdxPath)
    }
    Write-Output "Saved: $VsdxPath"
} finally {
    if ([IO.File]::Exists($stage)) { [IO.File]::Delete($stage) }
}
