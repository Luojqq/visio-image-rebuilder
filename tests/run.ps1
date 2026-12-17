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
    if ($WithPowerPoint) {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $pptx = [IO.Compression.ZipFile]::OpenRead((Join-Path $dir 'drawing.pptx'))
        try {
            $entry = $pptx.GetEntry('ppt/slides/slide1.xml')
            Assert-Result ($null -ne $entry) 'PPTX slide XML missing'
            $reader = [IO.StreamReader]::new($entry.Open())
            try { [xml]$slideXml = $reader.ReadToEnd() } finally { $reader.Dispose() }
            $ns = [Xml.XmlNamespaceManager]::new($slideXml.NameTable)
            $ns.AddNamespace('p', 'http://schemas.openxmlformats.org/presentationml/2006/main')
            $ns.AddNamespace('a', 'http://schemas.openxmlformats.org/drawingml/2006/main')
            $nativeShapeCount = $slideXml.SelectNodes('//*[local-name()="sp" and namespace-uri()="http://schemas.openxmlformats.org/presentationml/2006/main"]').Count
            Assert-Result ($nativeShapeCount -eq 3 -and $slideXml.SelectNodes("//p:cxnSp", $ns).Count -eq 2) "Expected 3 editable shapes and 2 lines (found $nativeShapeCount)"
            Assert-Result ($slideXml.SelectNodes('//*[local-name()="pic" and namespace-uri()="http://schemas.openxmlformats.org/presentationml/2006/main"]').Count -eq 0) 'PPTX contains a flattened picture'
            Assert-Result ($slideXml.SelectNodes('//a:t[text()="提交申请"]', $ns).Count -gt 0) 'Editable PPTX text missing'
            foreach ($wire in $slideXml.SelectNodes('//p:cxnSp', $ns)) {
                Assert-Result ($wire.SelectNodes('.//a:stCxn', $ns).Count -eq 1) 'Missing start attachment'
                Assert-Result ($wire.SelectNodes('.//a:endCxn', $ns).Count -eq 1) 'Missing end attachment'
            }
        } finally { $pptx.Dispose() }
        $ppt = New-Object -ComObject PowerPoint.Application
        $deck = $ppt.Presentations.Open("$dir/drawing.pptx",0,0,0)
        try {
            $wire = $deck.Slides.Item(1).Shapes.Item(4)
            $binding = $wire.ConnectorFormat
            $startId = $binding.BeginConnectedShape.Id
            $endId = $binding.EndConnectedShape.Id
            # Rotated connectors can store horizontal displacement as Height.
            $oldSpan = [Math]::Sqrt($wire.Width * $wire.Width + $wire.Height * $wire.Height)
            $startNode = $binding.BeginConnectedShape
            $oldLeft = $startNode.Left
            $startNode.Left = $oldLeft + 90
            $deck.SaveAs("$dir/moved.pptx",24)
        } finally { $deck.Saved = -1; $deck.Close() }
        $deck = $ppt.Presentations.Open("$dir/moved.pptx",-1,0,0)
        try {
            $binding = $deck.Slides.Item(1).Shapes.Item(4).ConnectorFormat
            $wire = $deck.Slides.Item(1).Shapes.Item(4)
            $newSpan = [Math]::Sqrt($wire.Width * $wire.Width + $wire.Height * $wire.Height)
            Write-Output "Connector span $oldSpan -> $newSpan"
            Assert-Result ([Math]::Abs($newSpan - $oldSpan) -gt 1) 'Connector did not follow move'
            Assert-Result ($binding.Type -eq 2) 'Expected elbow routing'
            Assert-Result ($binding.BeginConnectedShape.Id -eq $startId -and $binding.EndConnectedShape.Id -eq $endId) 'Connection changed on reopen'
            'PASS: PowerPoint connector follows move and survives reopening'
        } finally { $deck.Close() }
        # Confirm that edits persist independently of the freeform.
        $v = New-Object -ComObject Visio.InvisibleApp
        $d = $v.Documents.Add('')
        try {
            $page = $d.Pages.Item(1)
            $node = $page.DrawRectangle(1,2,3,3)
            $node.Text = 'Editable'
            $pathShape = $page.DrawPolyline([double[]]@(1,1,2,1.5,3,1,4,1.5),0)
            $pathShape.NameU = 'path_1'
            $pathShape.CellsU('FillPattern').FormulaU = '0'
            Export-VisioPptx $page "$dir/test.pptx"
        } finally { $d.Saved = $true; $d.Close(); $v.Quit() }
        $app = New-Object -ComObject PowerPoint.Application
        $deck = $app.Presentations.Open("$dir/test.pptx",0,0,0)
        try {
            $node = $deck.Slides.Item(1).Shapes.Item(1)
            $node.TextFrame.TextRange.Text = 'Changed'
            $node.Left = 110
            $deck.SaveAs("$dir/edited.pptx",24)
        } finally { $deck.Saved = -1; $deck.Close() }
        $deck = $app.Presentations.Open("$dir/edited.pptx",-1,0,0)
        try {
            $objects = $deck.Slides.Item(1).Shapes
            $node = $objects.Item(1)
            Assert-Result ($objects.Item(2).Nodes.Count -eq 4) 'Lost freeform bends'
            Assert-Result ($node.TextFrame.TextRange.Text -eq 'Changed') 'Text edit lost'
            Assert-Result ([math]::Abs($node.Left - 110) -lt 0.1) 'Position edit lost'
            'PASS: edit and reopen PowerPoint shapes and freeform'
        } finally { $deck.Close() }
    }
    if (Get-Command pdftotext -ErrorAction SilentlyContinue) {
        $text = & pdftotext -enc UTF-8 (Join-Path $dir 'drawing.pdf') -
        Assert-Result ($LASTEXITCODE -eq 0 -and $text -and !($text -match 'KEEP-FIRST')) 'PDF included the wrong page'
    }
    Assert-Result (!(Get-ChildItem -LiteralPath $dir -Filter 'rebuild-*')) 'Leftover staged file'
    Write-Output 'PASS: page order, backup integrity, selected page rebuild, inspection and exports'
} finally {
    if ([IO.Directory]::Exists($dir) -and !$env:KEEP_VISIO_TEST_OUTPUT) {
        $resolved = (Resolve-Path -LiteralPath $dir).ProviderPath
        if ($resolved -eq [IO.Path]::GetFullPath($dir) -and (Split-Path -Leaf $resolved) -match '^visio-test-[0-9a-f]{32}$') {
            Remove-Item -LiteralPath $resolved -Recurse -Force
        }
    }
}
