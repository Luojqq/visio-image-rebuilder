#requires -Version 7.5
param([switch]$WithVisio)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'scripts/visio_diagram.ps1')
. (Join-Path $root 'scripts/visio_package.ps1')
$example = Join-Path $root 'tests/fixtures/flow.json'
$dir = [IO.Directory]::CreateTempSubdirectory('diagram-test-').FullName

function Assert-InvalidDiagram([scriptblock]$Mutation, [string]$Pattern) {
    $data = Read-VisioDiagram $example
    & $Mutation $data
    $file = Join-Path $dir 'invalid.json'
    $data | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $file -Encoding utf8
    try { Read-VisioDiagram $file | Out-Null } catch {
        if ($_.Exception.Message -match $Pattern) { return }
        throw
    }
    throw "Expected validation failure for $Mutation"
}

try {
    Assert-InvalidDiagram { param($d) $d.nodes[1].id = 'TITLE' } 'Duplicate'
    Assert-InvalidDiagram { param($d) $d.edges[0].from = 'absent' } 'Unknown edge'
    Assert-InvalidDiagram { param($d) $d.nodes[1].bounds[2] = 0 } 'bounds'
    Assert-InvalidDiagram { param($d) $d.nodes[1].bounds[0] = 900 } 'bounds'
    Assert-InvalidDiagram { param($d) $d.nodes[1].fill = 'invalid' } '.*'
    Assert-InvalidDiagram { param($d) $d.nodes[1].type = 'unknown' } '.*'
    Assert-InvalidDiagram { param($d) $d.nodes[1] | Add-Member roundPx 500 } 'radius'
    Assert-InvalidDiagram { param($d) $d.edges[0] | Add-Member fromAnchor @(1.1,0) } '.*'
    Assert-InvalidDiagram { param($d) $d.edges[0] | Add-Member via @(, @(901,50)) } 'outside canvas'
    Assert-InvalidDiagram { param($d) $d | Add-Member paths @(@{points=@(@(0,0),@(901,50))}) } 'outside canvas'
    $pidModel = Join-Path $root 'examples/pid.json'
    $reviewed = Read-VisioDiagram $pidModel
    $selfLoop = Get-Content -LiteralPath $example -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable
    $selfLoop.edges[0].to = $selfLoop.edges[0].from
    $selfPath = Join-Path $dir 'self-loop.json'
    $selfLoop | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $selfPath -Encoding utf8
    Read-VisioDiagram $selfPath | Out-Null
    Write-Output 'PASS: schema, bounds, unique ids and edge validation'
    if (!$WithVisio) { return }

    $ref = Join-Path $dir 'reference.png'
    & (Join-Path $root 'scripts/visio_rebuild_scaffold.ps1') -DiagramPath $example `
        -VsdxPath (Join-Path $dir 'reference.vsdx') -PreviewPath $ref
    $output = Join-Path $dir 'result'
    & python (Join-Path $root 'scripts/visual_correct.py') (Join-Path $root 'tests/fixtures/shifted.json') $ref $output
    if ($LASTEXITCODE) { throw 'Correction failed.' }
    $report = Get-Content (Join-Path $output 'report.json') -Raw | ConvertFrom-Json
    if ($report.score_change -le 0 -or !$report.final_quality.regions.Count) { throw 'Missing visual score improvement or node diagnostics.' }
    if ($report.final_mae -ge $report.initial_mae) { throw 'No visual improvement.' }
    $diagram = Read-VisioDiagram (Join-Path $output 'diagram.json')
    $expected = Read-VisioDiagram $example
    if ($diagram.nodes[2].fill -ne $expected.nodes[2].fill) { throw 'Fill correction failed.' }
    foreach ($i in 1,2) {
        foreach ($k in 0..3) {
            if ([Math]::Abs($diagram.nodes[$i].bounds[$k] - $expected.nodes[$i].bounds[$k]) -gt 2) {
                throw "Incorrect bounds for node $i"
            }
        }
    }
    $saved = Get-VisioPageReport (Join-Path $output 'diagram.vsdx')
    if ($saved.ShapeCount -ne 6 -or $saved.BoundConnectors -ne 2 -or $saved.Labels -notcontains $expected.nodes[2].text) {
        throw 'Unexpected saved shapes, labels or connections.'
    }
    Write-Output 'PASS: JSON render, correction and saved package'

    $mixed = Join-Path $dir 'mixed.vsdx'
    $mixedPreview = Join-Path $dir 'mixed.png'
    & (Join-Path $root 'scripts/visio_rebuild_scaffold.ps1') `
        -DiagramPath (Join-Path $root 'tests/fixtures/mixed.json') -VsdxPath $mixed -PreviewPath $mixedPreview
    $stats = Get-VisioPageReport $mixed
    if ($stats.ShapeCount -ne 3 -or $stats.BoundConnectors -ne 1) { throw 'Mixed shapes or glue lost.' }
    $bitmap = [System.Drawing.Bitmap]::new($mixedPreview)
    try {
        foreach ($pixel in @(@(.2,.5,'DCEBFA'), @(.8,.5,'FFE899'), @(.7,.35,'FFFFFF'), @(.7,.5,'FFE899'))) {
            $color = $bitmap.GetPixel($bitmap.Width*$pixel[0], $bitmap.Height*$pixel[1])
            if ($color.Name.Substring(2) -ne $pixel[2]) { throw "Unexpected fill at $pixel`: $color" }
        }
    } finally { $bitmap.Dispose() }

    $loopVsdx = Join-Path $dir 'self-loop.vsdx'
    & (Join-Path $root 'scripts/visio_rebuild_scaffold.ps1') -DiagramPath $selfPath -VsdxPath $loopVsdx
    $loopStats = Get-VisioPageReport $loopVsdx
    if ($loopStats.BoundConnectors -ne 2) { throw 'Self-loop endpoints were not both glued.' }
    Write-Output 'PASS: self-loop renders with both ends glued to its node'

    $avoidJson = Join-Path $dir 'avoid.json'
    @{
        version = 1
        canvas = @{ width = 800; height = 300; dpi = 96 }
        nodes = @(
            @{ id = 'container'; type = 'rectangle'; bounds = @(20, 20, 760, 260); fill = 'none'; dash = 2 }
            @{ id = 'a'; type = 'rectangle'; bounds = @(60, 110, 120, 80); text = 'A' }
            @{ id = 'forced'; type = 'rectangle'; bounds = @(50, 40, 90, 40); container = $true }
            @{ id = 'solid'; type = 'rectangle'; bounds = @(500, 40, 90, 40) }
            @{ id = 'icon'; type = 'ellipse'; bounds = @(505, 45, 20, 20) }
            @{ id = 'obstacle'; type = 'rectangle'; bounds = @(340, 90, 120, 120); text = 'Block' }
            @{ id = 'c'; type = 'rectangle'; bounds = @(620, 110, 120, 80); text = 'C' }
        )
        edges = @(
            @{ from = 'a'; to = 'c'; routing = 'automatic' }
        )
    } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $avoidJson -Encoding utf8
    $avoidVsdx = Join-Path $dir 'avoid.vsdx'
    & (Join-Path $root 'scripts/visio_rebuild_scaffold.ps1') -DiagramPath $avoidJson -VsdxPath $avoidVsdx

    $drawing = Join-Path $dir 'pid.vsdx'
    & (Join-Path $root 'scripts/visio_rebuild_scaffold.ps1') -DiagramPath $pidModel -VsdxPath $drawing
    $stats = Get-VisioPageReport $drawing
    if ($stats.BoundConnectors -ne 19 -or $stats.PartialConnectors -or $stats.Labels.Count -ne 46) {
        throw 'PID labels or glued edges missing.'
    }
    $app = New-Object -ComObject Visio.InvisibleApp
    $doc = $null
    try {
        $doc = $app.Documents.Open($mixed)
        $shapes = $doc.Pages.Item(1).Shapes
        $diamond = $shapes.ItemU('node_choice')
        if ($diamond.CellsU('FillPattern').ResultIU -ne 1 -or
            $shapes.ItemU('edge_1').CellsU('LinePattern').ResultIU -ne 2) {
            throw 'Diamond geometry, fill or dashed line lost.'
        }
        $doc.Close()
        $doc = $null
        Write-Output 'PASS: native diamond, solid fill and glued dashed connector'
        $doc = $app.Documents.Open($avoidVsdx)
        $shapes = $doc.Pages.Item(1).Shapes
        if ($shapes.ItemU('node_container').CellsU('ObjType').ResultIU -ne 0 -or
            $shapes.ItemU('node_forced').CellsU('ObjType').ResultIU -ne 0 -or
            $shapes.ItemU('node_solid').CellsU('ObjType').ResultIU -ne 1 -or
            $shapes.ItemU('node_obstacle').CellsU('ObjType').ResultIU -ne 1 -or
            $shapes.ItemU('edge_1').RowCount(10) -le 3) {
            throw 'Visio obstacle avoidance or container ObjType configuration failed.'
        }
        $doc.Close()
        $doc = $null
        Write-Output 'PASS: Visio container ObjType=0 and automatic obstacle avoidance around node'
        $doc = $app.Documents.Open($drawing)
        $shapes = $doc.Pages.Item(1).Shapes
        $target = $shapes.ItemU('node_switch')
        $route = $shapes.ItemU('edge_4')
        if ($route.RowCount(10) -ne 6 -or $shapes.ItemU('node_cloud').CellsU('LinePattern').ResultIU -ne 2 -or
            $shapes.ItemU('node_twin').CellsU('Rounding').ResultIU -le 0 -or
            $shapes.ItemU('edge_1').CellsU('BeginArrow').ResultIU -ne 4) { throw 'PID styles or route lost.' }
        $start = $route.CellsU('BeginX').ResultIU
        $end = $route.CellsU('EndY').ResultIU
        $target.CellsU('PinY').ResultIU += 0.15
        $x = $route.CellsU('Geometry1.X4').ResultIU
        $y = $route.CellsU('Geometry1.Y4').ResultIU
        $route.XYToPage($x, $y, [ref]$x, [ref]$y)
        if ([Math]::Abs($route.CellsU('BeginX').ResultIU - $start) -gt 0.0001 -or
            [Math]::Abs($route.CellsU('EndY').ResultIU - $end - 0.15) -gt 0.0001 -or
            [Math]::Abs($y - $end - 0.15) -gt 0.0001 -or [Math]::Abs($x - 889.1 / $reviewed.canvas.dpi) -gt 0.0001) {
            throw 'Moving switch broke the connection or its last bend.'
        }
        Write-Output 'PASS: PID styles, 19 bound connectors and an attached bend after moving the switch'
        $doc.Close()
        $doc = $null

        $sciVsdx = Join-Path $dir 'science.vsdx'
        $sciPptx = Join-Path $dir 'science.pptx'
        & (Join-Path $root 'scripts/visio_rebuild_scaffold.ps1') `
            -DiagramPath (Join-Path $root 'tests/fixtures/science.json') `
            -VsdxPath $sciVsdx -ExportFormats png,pptx
        $doc = $app.Documents.Open($sciVsdx)
        $shapes = $doc.Pages.Item(1).Shapes
        if ($shapes.ItemU('node_node0').CellsU('User.RebuildKind').ResultStrU(0) -ne 'hexagon' -or
            $shapes.ItemU('node_node3').CellsU('User.RebuildKind').ResultStrU(0) -ne 'cylinder' -or
            !$shapes.ItemU('node_node3').SectionExists(11, 0) -or
            !$shapes.ItemU('node_node4').SectionExists(11, 0) -or
            $shapes.ItemU('edge_1').CellsU('ConLineJumpCode').ResultIU -ne 2 -or
            $shapes.ItemU('node_node5').CellsU('User.RebuildLatex').ResultStrU(0) -ne '\frac{1}{s}') {
            throw 'Scientific shapes, cylinder/process geometry, line jump or latex metadata lost.'
        }
        $doc.Close()
        $doc = $null
        if (!(Test-Path -LiteralPath $sciPptx)) { throw 'Missing scientific shapes PPTX.' }
        Write-Output 'PASS: scientific shapes (hexagon/trapezoid/io/cylinder/process), line jumps, latex metadata and PPTX export'
    } finally {
        if ($doc) { $doc.Saved = $true; $doc.Close() }
        $app.Quit()
    }
} finally {
    $resolved = (Resolve-Path -LiteralPath $dir).ProviderPath
    if ($resolved -eq $dir -and (Split-Path -Parent $resolved) -eq [IO.Path]::GetTempPath().TrimEnd('\')) {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
