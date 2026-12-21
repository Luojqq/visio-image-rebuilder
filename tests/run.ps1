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
            $node.CellsU('Char.Font').FormulaU = 'FONT("Arial")'
            $node.CellsU('Char.Style').FormulaU = '7'
            $chars = $node.Characters
            $chars.Begin = 4
            $chars.End = 8
            $chars.CharProps(2) = 0
            $node.CellsU('Char.Font[2]').FormulaU = 'FONT("Calibri")'
            $node.CellsU('Para.HorzAlign').FormulaU = '2'
            $node.CellsU('VerticalAlign').FormulaU = '0'
            $node.CellsU('LeftMargin').FormulaU = '3 pt'
            $node.CellsU('LinePattern').FormulaU = '4'
            $node.CellsU('LineWeight').FormulaU = '1.5 pt'
            $pathShape = $page.DrawPolyline([double[]]@(1,1,2,1.5,3,1,4,1.5),0)
            $pathShape.NameU = 'path_1'
            $pathShape.CellsU('FillPattern').FormulaU = '0'
            Export-VisioPptx $page "$dir/test.pptx"
        } finally { $d.Saved = $true; $d.Close(); $v.Quit() }
        $app = New-Object -ComObject PowerPoint.Application
        $deck = $app.Presentations.Open("$dir/test.pptx",0,0,0)
        try {
            $node = $deck.Slides.Item(1).Shapes.Item(1)
            $frame = $node.TextFrame
            $font = $frame.TextRange.Characters(1,4).Font
            $other = $frame.TextRange.Characters(5,4).Font
            Assert-Result ($other.Name -eq 'Calibri' -and $other.Bold -eq 0) 'Lost mixed character formatting'
            Assert-Result ($font.Name -eq 'Arial' -and $font.Bold -eq -1 -and $font.Italic -eq -1 -and $font.Underline -eq -1) 'Lost font or emphasis'
            Assert-Result ($frame.TextRange.ParagraphFormat.Alignment -eq 3 -and $frame.VerticalAnchor -eq 1 -and [math]::Abs($frame.MarginLeft - 3) -lt 0.01) 'Lost text alignment or margins'
            Assert-Result ($node.Line.DashStyle -eq 5 -and [math]::Abs($node.Line.Weight - 1.5) -lt 0.01) 'Lost dash or weight'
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

        if ($PSVersionTable.PSVersion.Major -ge 7) {
            # Verify manual bends, 5-segment detours, obstacle avoidance, aligned U-bend
            # and >5-segment chained connectors in PPTX export.
            $complexJson = Join-Path $dir 'complex.json'
            @{
                version = 1
                canvas = @{ width = 880; height = 560; dpi = 96 }
                nodes = @(
                    @{ id = 'z1'; type = 'rectangle'; bounds = @(40, 60, 100, 60); text = 'Z1' }
                    @{ id = 'z2'; type = 'rectangle'; bounds = @(360, 140, 100, 60); text = 'Z2' }
                    @{ id = 'd1'; type = 'rectangle'; bounds = @(40, 240, 100, 60); text = 'D1' }
                    @{ id = 'd2'; type = 'rectangle'; bounds = @(360, 320, 100, 60); text = 'D2' }
                    @{ id = 'a1'; type = 'rectangle'; bounds = @(40, 420, 100, 60); text = 'A1' }
                    @{ id = 'block'; type = 'rectangle'; bounds = @(200, 400, 100, 100); text = 'BLK' }
                    @{ id = 'a2'; type = 'rectangle'; bounds = @(360, 420, 100, 60); text = 'A2' }
                    @{ id = 'u1'; type = 'rectangle'; bounds = @(540, 60, 100, 60); text = 'U1' }
                    @{ id = 'u2'; type = 'rectangle'; bounds = @(700, 60, 100, 60); text = 'U2' }
                    @{ id = 'm1'; type = 'rectangle'; bounds = @(540, 240, 100, 60); text = 'M1' }
                    @{ id = 'm2'; type = 'rectangle'; bounds = @(700, 420, 100, 60); text = 'M2' }
                )
                edges = @(
                    @{ from = 'z1'; to = 'z2'; fromAnchor = @(1, 0.5); toAnchor = @(0, 0.5); via = @(@(190, 90), @(190, 170)) }
                    @{ from = 'd1'; to = 'd2'; fromAnchor = @(1, 0.5); toAnchor = @(0, 0.5); via = @(@(190, 270), @(190, 210), @(310, 210), @(310, 350)) }
                    @{ from = 'a1'; to = 'a2'; routing = 'automatic' }
                    @{ from = 'u1'; to = 'u2'; fromAnchor = @(0.5, 1); toAnchor = @(0.5, 1); via = @(@(590, 160), @(750, 160)) }
                    @{ from = 'm1'; to = 'm2'; beginArrow = 4; arrow = 5; dash = 3; fromAnchor = @(1, 0.5); toAnchor = @(0, 0.5); via = @(@(670, 270), @(670, 320), @(590, 320), @(590, 370), @(670, 370), @(670, 450)) }
                )
            } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $complexJson -Encoding utf8
            $complexVsdx = Join-Path $dir 'complex.vsdx'
            $complexPptx = Join-Path $dir 'complex.pptx'
            & $draw -DiagramPath $complexJson -VsdxPath $complexVsdx -ExportFormats pptx -OutputDir $dir -OutputBaseName complex | Out-Null

            $zip = [IO.Compression.ZipFile]::OpenRead($complexPptx)
            try {
                $reader = [IO.StreamReader]::new($zip.GetEntry('ppt/slides/slide1.xml').Open())
                try { [xml]$cXml = $reader.ReadToEnd() } finally { $reader.Dispose() }
                $cNs = [Xml.XmlNamespaceManager]::new($cXml.NameTable)
                $cNs.AddNamespace('p', 'http://schemas.openxmlformats.org/presentationml/2006/main')
                $cNs.AddNamespace('a', 'http://schemas.openxmlformats.org/drawingml/2006/main')
                $cxns = $cXml.SelectNodes('//p:cxnSp', $cNs)
                Assert-Result ($cxns.Count -eq 11) "Expected 4 elbows and 7 glued segments, found $($cxns.Count)"
                $b5 = $cXml.SelectNodes('//p:cxnSp[.//a:prstGeom[@prst="bentConnector5"]]', $cNs)
                Assert-Result ($b5.Count -ge 1) 'Expected upgraded bentConnector5 for 5-segment manual detour'
                Assert-Result ($b5.Item(0).SelectNodes('.//a:avLst/a:gd', $cNs).Count -eq 3) 'Expected 3 bend adjustments on bentConnector5'
                $b4 = $cXml.SelectNodes('//p:cxnSp[.//a:prstGeom[@prst="bentConnector4"]]', $cNs)
                Assert-Result ($b4.Count -ge 1 -and $b4.Item(0).SelectNodes('.//a:avLst/a:gd', $cNs).Count -eq 2) 'Expected bentConnector4 with 2 adjustments for obstacle avoidance detour'
                $z3 = $cXml.SelectNodes('//p:cxnSp[.//a:prstGeom[@prst="bentConnector3"]]', $cNs)
                Assert-Result ($z3.Count -ge 2) "Expected 2 bentConnector3 routes (Z3 and U3), found $($z3.Count)"
                $z3Adj = $z3.Item(0).SelectSingleNode('.//a:avLst/a:gd[@name="adj1"]', $cNs)
                Assert-Result ($null -ne $z3Adj -and $z3Adj.GetAttribute('fmla') -ne 'val 50000') 'Expected off-center adj1 on manual Z-bend'
                foreach ($cxn in $cxns) {
                    Assert-Result ($cxn.SelectNodes('.//a:stCxn', $cNs).Count -eq 1 -and $cxn.SelectNodes('.//a:endCxn', $cNs).Count -eq 1) 'Missing glue on complex connector'
                }
            } finally { $zip.Dispose() }

            $deck = $app.Presentations.Open($complexPptx, 0, 0, 0)
            try {
                $b5Shape = $null
                $b4Shape = $null
                $parts = @{}
                foreach ($sh in $deck.Slides.Item(1).Shapes) {
                    if ($sh.Connector -eq -1 -and $sh.Adjustments.Count -eq 3) { $b5Shape = $sh }
                    if ($sh.Connector -eq -1 -and $sh.Adjustments.Count -eq 2) { $b4Shape = $sh }
                    if ($sh.Name -match '^Route_\d+_(\d+)$') { $parts[[int]$Matches[1]] = $sh }
                }
                Assert-Result ($null -ne $b5Shape) 'PowerPoint did not preserve bentConnector5 with 3 adjustments'
                Assert-Result ($null -ne $b4Shape) 'PowerPoint did not preserve bentConnector4 with 2 adjustments'
                Assert-Result ($parts.Count -eq 7) 'Expected seven editable segments'
                for ($i = 1; $i -le 7; $i++) {
                    $part = $parts[$i]
                    if ($i -gt 1) {
                        Assert-Result ($parts[$i-1].ConnectorFormat.EndConnectedShape.Id -eq $part.ConnectorFormat.BeginConnectedShape.Id) 'Disconnected bend'
                    }
                    Assert-Result ($part.Line.DashStyle -eq 3) 'Lost dotted pattern'
                    Assert-Result ($part.Line.BeginArrowheadStyle -eq $(if ($i -eq 1) { 2 } else { 1 })) 'Unexpected start arrow'
                    Assert-Result ($part.Line.EndArrowheadStyle -eq $(if ($i -eq 7) { 4 } else { 1 })) 'Unexpected end arrow'
                }
                $tail = $parts[7]
                $tailName = $tail.Name
                $oldWidth = $tail.Width
                $m2 = $tail.ConnectorFormat.EndConnectedShape
                $m2Id = $m2.Id
                $m2.Left += 20
                $d1Id = $b5Shape.ConnectorFormat.BeginConnectedShape.Id
                $d2Id = $b5Shape.ConnectorFormat.EndConnectedShape.Id
                $b5Shape.ConnectorFormat.EndConnectedShape.Top += 40
                $deck.SaveAs("$dir/complex-moved.pptx", 24)
            } finally { $deck.Saved = -1; $deck.Close() }
            $deck = $app.Presentations.Open("$dir/complex-moved.pptx", -1, 0, 0)
            try {
                $tail = $deck.Slides.Item(1).Shapes.Item($tailName)
                Assert-Result ($tail.ConnectorFormat.EndConnectedShape.Id -eq $m2Id -and [math]::Abs($tail.Width - $oldWidth) -gt 10) 'Maze endpoint did not follow move'
                $b5Reopen = $null
                foreach ($sh in $deck.Slides.Item(1).Shapes) {
                    if ($sh.Connector -eq -1 -and $sh.ConnectorFormat.BeginConnectedShape.Id -eq $d1Id -and $sh.ConnectorFormat.EndConnectedShape.Id -eq $d2Id) {
                        $b5Reopen = $sh
                    }
                }
                Assert-Result ($null -ne $b5Reopen) '5-segment connector lost glue after move and reopen'
                Write-Output 'PASS: PowerPoint preserves manual bends, bentConnector5 detours, obstacle avoidance and chained segments'
            } finally { $deck.Close() }
        }

        $pidVsdx = Join-Path (Split-Path -Parent $PSScriptRoot) 'examples/pid.vsdx'
        if (Test-Path -LiteralPath $pidVsdx) {
            Export-VisioDocumentFormats -VsdxPath $pidVsdx -Formats @('pptx') -OutputDir $dir -OutputBaseName 'pid' | Out-Null
            $pidPptx = Join-Path $dir 'pid.pptx'
            $zip = [IO.Compression.ZipFile]::OpenRead($pidPptx)
            try {
                $reader = [IO.StreamReader]::new($zip.GetEntry('ppt/slides/slide1.xml').Open())
                try { [xml]$pXml = $reader.ReadToEnd() } finally { $reader.Dispose() }
                $pNs = [Xml.XmlNamespaceManager]::new($pXml.NameTable)
                $pNs.AddNamespace('p', 'http://schemas.openxmlformats.org/presentationml/2006/main')
                $pNs.AddNamespace('a', 'http://schemas.openxmlformats.org/drawingml/2006/main')
                $pidCxns = $pXml.SelectNodes('//p:cxnSp', $pNs)
                Assert-Result ($pidCxns.Count -eq 19) "Expected 19 glued connectors in PID PPTX, found $($pidCxns.Count)"
                foreach ($cxn in $pidCxns) {
                    Assert-Result ($cxn.SelectNodes('.//a:stCxn', $pNs).Count -eq 1 -and $cxn.SelectNodes('.//a:endCxn', $pNs).Count -eq 1) 'PID PPTX connector lost attachment'
                }
                $pidB4 = $pXml.SelectNodes('//p:cxnSp[.//a:prstGeom[@prst="bentConnector4"]]', $pNs)
                Assert-Result ($pidB4.Count -ge 1 -and $pidB4.Item(0).SelectNodes('.//a:avLst/a:gd', $pNs).Count -eq 2) 'Expected PID edge_4 to preserve bentConnector4 with 2 bend adjustments'
                Write-Output 'PASS: PID PPTX keeps all 19 glued connectors and preserves multi-segment bend presets'
            } finally { $zip.Dispose() }
        }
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
