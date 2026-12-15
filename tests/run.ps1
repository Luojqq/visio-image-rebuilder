param([switch]$WithVisio, [switch]$WithPowerPoint)

$ErrorActionPreference = 'Stop'
$scripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts'
$draw = Join-Path $scripts 'visio_rebuild_scaffold.ps1'
$tools = Join-Path $scripts 'visio_page_tools.ps1'
. (Join-Path $scripts 'visio_export_formats.ps1')
. (Join-Path $scripts 'visio_package.ps1')

function Assert-Result($Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
}

function Assert-Throws([scriptblock]$Action, [string]$Pattern) {
    try { & $Action } catch {
        if ($_.Exception.Message -match $Pattern) { return }
        throw
    }
    throw "Expected error matching $Pattern"
}

$formats = Normalize-VisioExportFormats @('.PDF,png','SVG','pdf') 'preview.png'
Assert-Result (($formats -join ',') -eq 'png,pdf,svg') 'Format normalization failed'
Assert-Throws { & $draw -VsdxPath 'invalid.vsdx' -RefW 0 } 'dimensions'
Assert-Throws { & $draw -VsdxPath 'invalid.vsdx' -ExportFormats 'png,bad' } 'Unsupported'
Assert-Throws { & $draw -VsdxPath 'invalid.vsdx' -PreviewPath 'invalid.vsdx' } 'PreviewPath'
Assert-Throws { & $draw -VsdxPath 'invalid.txt' } 'target'
Write-Output 'PASS: parameter validation and format normalization'
if (!$WithVisio -and !$WithPowerPoint) { return }

$dir = Join-Path ([IO.Path]::GetTempPath()) ("visio-test-" + [guid]::NewGuid().ToString('N'))
$path = Join-Path $dir 'drawing.vsdx'
$preview = Join-Path $dir 'nested/preview.png'
try {
    & $draw -VsdxPath $path -RefW 640 -RefH 400
    Assert-Result (@(Get-ChildItem -LiteralPath $dir).Count -eq 1) 'Unexpected output'
    $report = Get-VisioPageReport $path
    Assert-Result ($report.ShapeCount -eq 5 -and $report.BoundConnectors -eq 2 -and !$report.PartialConnectors) 'Invalid diagram'
    $label = -join [char[]](0x63d0,0x4ea4,0x7533,0x8bf7)
    Assert-Result ($report.Labels[0] -eq $label) 'CJK text mismatch'
    $hash = (Get-FileHash -LiteralPath $path).Hash
    Assert-Throws { & $draw -VsdxPath $path } 'File exists'
    Assert-Throws { & $draw -VsdxPath $path -Overwrite -PageIndex 2 } 'does not exist'
    # An existing file cannot serve as an export directory. Fail after drawing.
    Assert-Throws { & $draw -VsdxPath $path -Overwrite -ExportFormats svg -OutputDir $path } 'CreateDirectory'
    Assert-Result ((Get-FileHash -LiteralPath $path).Hash -eq $hash) 'Original file changed'
    Write-Output 'PASS: single output, labels, overwrite protection and rollback'

    $app = New-Object -ComObject Visio.InvisibleApp
    $doc = $null
    try {
        $app.AlertResponse = 2
        Write-Output 'Opening test drawing'
        $doc = $app.Documents.OpenEx($path, 1) # visOpenCopy
        $page = $doc.Pages.Item(1)
        Write-Output 'Reading sample geometry'
        $node = $page.Shapes.Item(1)
        $edge = $page.Shapes.Item(3)
        $width = [double]$node.CellsU('Width').ResultIU
        $height = [double]$node.CellsU('Height').ResultIU
        $ratio = $width / $height
        Assert-Result ([Math]::Abs($ratio - 4.8) -lt 0.001) 'Aspect ratio changed'
        Assert-Result ([Math]::Abs($node.CellsU('PinX').ResultIU - 4.625) -lt 0.001) 'Node not centered'
        $before = [double]$edge.CellsU('BeginY').ResultIU
        Write-Output 'Moving the first node'
        $pinY = [double]$node.CellsU('PinY').ResultIU
        $node.CellsU('PinY').ResultIU = $pinY - 0.2
        Assert-Result ([Math]::Abs($edge.CellsU('BeginY').ResultIU - $before) -gt 0.1) 'Connector did not follow node'
        Write-Output 'Adding a second page'
        $other = $doc.Pages.Add()
        $other.DrawRectangle(1,1,5,2).Text = 'KEEP-FIRST'
        $other.Index = 1
        Write-Output 'Saving two-page fixture'
        $path = Join-Path $dir 'multipage.vsdx'
        $doc.SaveAs($path) | Out-Null
    } finally {
        try {
            if ($doc) {
                $doc.Saved = $true
                $doc.Close()
            }
        } finally { $app.Quit() }
    }
    Write-Output 'PASS: geometry and dynamic glue after reopening'
    $original = (Get-FileHash -LiteralPath $path).Hash
    $pages = @(Get-VisioPageReport $path)
    Assert-Result ($pages.Count -eq 2 -and $pages[0].Labels[0] -eq 'KEEP-FIRST') 'Page order mismatch'
    & $draw -VsdxPath $path -Overwrite -CreateBackup -PageIndex 2 -RefW 640 -RefH 400
    $backup = Get-ChildItem -LiteralPath $dir -Filter '*.backup-*.vsdx'
    Assert-Result ((Get-FileHash -LiteralPath $backup.FullName).Hash -eq $original) 'Backup does not match original'
    $pages = @(Get-VisioPageReport $path)
    Assert-Result ($pages[0].Labels[0] -eq 'KEEP-FIRST' -and $pages[1].BoundConnectors -eq 2) 'Wrong page rebuilt'
    $formats = @('svg','pdf')
    if ($WithPowerPoint) { $formats += 'pptx' }
    $result = & $tools -VsdxPath $path -PageIndex 2 -InspectPackage -PreviewPath $preview -ExportFormats $formats -OutputBaseName drawing
    Assert-Result ($result -contains 'Shape count: 5' -and !($result -match '^Page 1 |KEEP-FIRST')) 'Wrong page inspected'
    Assert-Result ((Get-Item -LiteralPath $preview).Length -gt 0) 'No preview'
    foreach ($format in $formats) {
        Assert-Result ((Get-Item -LiteralPath (Join-Path $dir "drawing.$format")).Length -gt 0) "Missing $format"
    }
    if (Get-Command pdftotext -ErrorAction SilentlyContinue) {
        $text = & pdftotext -enc UTF-8 (Join-Path $dir 'drawing.pdf') -
        Assert-Result ($LASTEXITCODE -eq 0 -and $text -and !($text -match 'KEEP-FIRST')) 'PDF included the wrong page'
    }
    Assert-Result (!(Get-ChildItem -LiteralPath $dir -Filter 'rebuild-*')) 'Leftover staged file'
    Write-Output 'PASS: page order, backup integrity, selected page rebuild, inspection and exports'
} finally {
    if ([IO.Directory]::Exists($dir)) {
        $resolved = (Resolve-Path -LiteralPath $dir).ProviderPath
        if ($resolved -eq [IO.Path]::GetFullPath($dir) -and (Split-Path -Leaf $resolved) -match '^visio-test-[0-9a-f]{32}$') {
            Remove-Item -LiteralPath $resolved -Recurse -Force
        }
    }
}
