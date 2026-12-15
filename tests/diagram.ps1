#requires -Version 7.5
param([switch]$WithVisio)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'scripts/visio_diagram.ps1')
. (Join-Path $root 'scripts/visio_package.ps1')
$example = Join-Path $root 'examples/flow.json'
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
    Assert-InvalidDiagram { param($d) $d.edges[0].from = 'model' } 'Self-loop'
    Assert-InvalidDiagram { param($d) $d.nodes[1].bounds[2] = 0 } 'bounds'
    Assert-InvalidDiagram { param($d) $d.nodes[1].bounds[0] = 900 } 'bounds'
    Assert-InvalidDiagram { param($d) $d.nodes[1].fill = 'invalid' } '.*'
    Assert-InvalidDiagram { param($d) $d.nodes[1].type = 'unknown' } '.*'
    Write-Output 'PASS: schema, bounds, unique ids and edge validation'
    if (!$WithVisio) { return }

    $ref = Join-Path $dir 'reference.png'
    & (Join-Path $root 'scripts/visio_rebuild_scaffold.ps1') -DiagramPath $example `
        -VsdxPath (Join-Path $dir 'reference.vsdx') -PreviewPath $ref
    $output = Join-Path $dir 'result'
    & python (Join-Path $root 'scripts/visual_correct.py') (Join-Path $root 'examples/shifted.json') $ref $output
    if ($LASTEXITCODE) { throw 'Correction failed.' }
    $report = Get-Content (Join-Path $output 'report.json') -Raw | ConvertFrom-Json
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
} finally {
    $resolved = (Resolve-Path -LiteralPath $dir).ProviderPath
    if ($resolved -eq $dir -and (Split-Path -Parent $resolved) -eq [IO.Path]::GetTempPath().TrimEnd('\')) {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
