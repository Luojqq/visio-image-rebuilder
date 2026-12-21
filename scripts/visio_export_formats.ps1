$script:VisioExportSupportedFormats = @('png', 'svg', 'pdf', 'pptx')

function Normalize-VisioExportFormats {
    param([string[]]$Formats, [string]$PreviewPath)

    $normalized = New-Object System.Collections.Generic.List[string]
    if ($PreviewPath) {
        if ([IO.Path]::GetExtension($PreviewPath) -ne '.png') { throw 'PreviewPath must end in .png.' }
        $normalized.Add('png')
    }
    foreach ($formatGroup in $Formats) {
        if (-not $formatGroup) { continue }
        foreach ($format in ($formatGroup -split ',')) {
            if (-not $format) { continue }
            $name = $format.Trim().TrimStart('.').ToLowerInvariant()
            if ($script:VisioExportSupportedFormats -notcontains $name) {
                throw "Unsupported export format '$format'. Supported formats: $($script:VisioExportSupportedFormats -join ', ')"
            }
            if (-not $normalized.Contains($name)) {
                $normalized.Add($name)
            }
        }
    }
    return @($normalized)
}

function Resolve-VisioExportPath {
    param(
        [Parameter(Mandatory=$true)]
        [string]$SourcePath,

        [Parameter(Mandatory=$true)]
        [string]$Format,

        [string]$OutputDir,
        [string]$OutputBaseName,
        [string]$PreviewPath
    )

    if ($Format -eq 'png' -and $PreviewPath) {
        return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($PreviewPath)
    }

    if (-not $OutputDir) {
        $OutputDir = Split-Path -Parent $SourcePath
    }
    if (-not $OutputBaseName) {
        $OutputBaseName = [IO.Path]::GetFileNameWithoutExtension($SourcePath)
    }
    if ($OutputBaseName.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0) {
        throw 'OutputBaseName must be a file name without a directory.'
    }
    $dir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDir)
    return [IO.Path]::Combine($dir, "$OutputBaseName.$Format")
}

function Export-VisioPdf {
    param(
        [Parameter(Mandatory=$true)]
        $Document,

        [Parameter(Mandatory=$true)]
        [string]$OutPath,
        [int]$PageIndex = 1
    )

    $dir = Split-Path -Parent $OutPath
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }

    try {
        # PDF, print quality, visPrintFromTo, first and last page.
        $Document.ExportAsFixedFormat(1, $OutPath, 1, 1, $PageIndex, $PageIndex)
    } catch {
        throw "PDF export failed: $($_.Exception.Message)"
    }
}

function ConvertTo-PowerPointColor($Shape, [string]$CellName, [int]$Fallback = 0) {
    try {
        $formula = $Shape.CellsU($CellName).FormulaU
        if ($formula -match '^RGB\((\d+),(\d+),(\d+)\)$') {
            return [System.Drawing.ColorTranslator]::ToOle([Drawing.Color]::FromArgb(
                [int]$Matches[1], [int]$Matches[2], [int]$Matches[3]))
        }
    } catch { }
    return $Fallback
}

function Test-VisioFreeform($Shape) {
    if ($Shape.CellExistsU('User.RebuildKind',0)) { return $false }
    if ($Shape.NameU -like 'path_*') { return $true }
    # Older generated paths have default Visio names.
    if ($Shape.OneD -or $Shape.RowCount(10) -lt 3 -or $Shape.Text) { return $false }
    return ($Shape.CellsU('FillPattern').ResultIU -eq 0 -and
        $Shape.CellsSRC(10, 2, 2).FormulaU -match '^POLYLINE\(' -and
        $Shape.CellsSRC(10, 2, 2).FormulaU.Split(',').Count -ne 8)
}

function Get-PptConnectionSite($Node, [double]$X, [double]$Y) {
    # PowerPoint numbers connection sites counterclockwise from the top (1 = top).
    $dx = ($X - $Node.Left) / $Node.Width - 0.5
    $dy = ($Y - $Node.Top) / $Node.Height - 0.5
    $count = [int]$Node.ConnectionSiteCount
    $angle = [Math]::Atan2(-$dx, -$dy)
    $index = [int][Math]::Round($angle * $count / (2 * [Math]::PI))
    return 1 + (($index + $count) % $count)
}

function Get-PptSiteDirection($Node, [int]$Site) {
    $count = [int]$Node.ConnectionSiteCount
    if ($count -eq 8) {
        switch ($Site) {
            1 { return 'U' }
            3 { return 'L' }
            5 { return 'D' }
            7 { return 'R' }
            default { return '' }
        }
    }
    switch ($Site) {
        1 { return 'U' }
        2 { return 'L' }
        3 { return 'D' }
        4 { return 'R' }
        default { return '' }
    }
}

function Get-VisioConnectorPoints($Shape, [double]$PageHeightPt) {
    $raw = [Collections.Generic.List[double[]]]::new()
    $rowCount = $Shape.RowCount(10)
    for ($row = 1; $row -lt $rowCount; $row++) {
        $lx = [double]$Shape.CellsSRC(10, $row, 0).ResultIU
        $ly = [double]$Shape.CellsSRC(10, $row, 1).ResultIU
        $px = 0.0
        $py = 0.0
        $Shape.XYToPage($lx, $ly, [ref]$px, [ref]$py)
        $pt = [double[]]@(($px * 72.0), ($PageHeightPt - $py * 72.0))
        if ($raw.Count -eq 0 -or
            [Math]::Abs($pt[0] - $raw[$raw.Count - 1][0]) -gt 0.25 -or
            [Math]::Abs($pt[1] - $raw[$raw.Count - 1][1]) -gt 0.25) {
            $raw.Add($pt)
        }
    }
    if ($raw.Count -le 2) { return $raw }
    $clean = [Collections.Generic.List[double[]]]::new()
    $clean.Add($raw[0])
    for ($i = 1; $i -lt $raw.Count - 1; $i++) {
        $prev = $clean[$clean.Count - 1]
        $curr = $raw[$i]
        $next = $raw[$i + 1]
        $colH = ([Math]::Abs($prev[1] - $curr[1]) -le 0.5) -and ([Math]::Abs($curr[1] - $next[1]) -le 0.5)
        $colV = ([Math]::Abs($prev[0] - $curr[0]) -le 0.5) -and ([Math]::Abs($curr[0] - $next[0]) -le 0.5)
        if ($colH -or $colV) { continue }
        $clean.Add($curr)
    }
    $clean.Add($raw[$raw.Count - 1])
    return $clean
}

function Get-PptOrthogonalRoute($Points) {
    if ($Points.Count -lt 2) { return $null }
    $orientations = [Collections.Generic.List[string]]::new()
    $coords = [Collections.Generic.List[double]]::new()
    for ($i = 0; $i -lt $Points.Count - 1; $i++) {
        $dx = $Points[$i + 1][0] - $Points[$i][0]
        $dy = $Points[$i + 1][1] - $Points[$i][1]
        if ([Math]::Abs($dy) -le 0.5 -and [Math]::Abs($dx) -gt 0.5) {
            $orientations.Add('H')
            $coords.Add(($Points[$i][1] + $Points[$i + 1][1]) / 2.0)
        } elseif ([Math]::Abs($dx) -le 0.5 -and [Math]::Abs($dy) -gt 0.5) {
            $orientations.Add('V')
            $coords.Add(($Points[$i][0] + $Points[$i + 1][0]) / 2.0)
        } else {
            return $null
        }
    }
    if ($orientations.Count -lt 1) { return $null }
    return @{
        Points = $Points
        Orientations = $orientations
        Coords = $coords
    }
}

function Test-PptPresetMatchesRoute($Connector, $PresetSpec, $Orients, $Coords) {
    if ($null -eq $PresetSpec -or $null -eq $Orients -or $null -eq $Coords) { return $false }
    $nSegs = [int]$PresetSpec.Preset.Substring('bentConnector'.Length)
    if ($nSegs -ne $Orients.Count) { return $false }
    $adjs = $PresetSpec.Adj
    $w = [double]$Connector.Width
    $h = [double]$Connector.Height
    $cx = [double]$Connector.Left + $w / 2.0
    $cy = [double]$Connector.Top + $h / 2.0
    $rot = ([int][Math]::Round([double]$Connector.Rotation)) % 360
    if ($rot -lt 0) { $rot += 360 }
    if (($rot % 90) -ne 0) { return $false }
    $rad = $rot * [Math]::PI / 180.0
    $cosR = [Math]::Cos($rad)
    $sinR = [Math]::Sin($rad)
    $sx = if ($Connector.HorizontalFlip -eq -1) { -1.0 } else { 1.0 }
    $sy = if ($Connector.VerticalFlip -eq -1) { -1.0 } else { 1.0 }

    # Reconstruct local vertices of bentConnector2..5 in [0..w] x [0..h].
    $local = [Collections.Generic.List[double[]]]::new()
    $local.Add([double[]]@(0.0, 0.0))
    switch ($nSegs) {
        2 {
            $local.Add([double[]]@($w, 0.0))
        }
        3 {
            $x1 = $adjs[0] * $w
            $local.Add([double[]]@($x1, 0.0))
            $local.Add([double[]]@($x1, $h))
        }
        4 {
            $x1 = $adjs[0] * $w
            $y1 = $adjs[1] * $h
            $local.Add([double[]]@($x1, 0.0))
            $local.Add([double[]]@($x1, $y1))
            $local.Add([double[]]@($w, $y1))
        }
        5 {
            $x1 = $adjs[0] * $w
            $y1 = $adjs[1] * $h
            $x2 = $adjs[2] * $w
            $local.Add([double[]]@($x1, 0.0))
            $local.Add([double[]]@($x1, $y1))
            $local.Add([double[]]@($x2, $y1))
            $local.Add([double[]]@($x2, $h))
        }
        default { return $false }
    }
    $local.Add([double[]]@($w, $h))

    # Map local vertices back to page coordinates and verify each segment's axis
    # and every interior bend line matches the Visio route.
    $pagePts = [Collections.Generic.List[double[]]]::new()
    foreach ($pt in $local) {
        $rx = $sx * ($pt[0] - $w / 2.0)
        $ry = $sy * ($pt[1] - $h / 2.0)
        $px = $cx + $rx * $cosR - $ry * $sinR
        $py = $cy + $rx * $sinR + $ry * $cosR
        $pagePts.Add([double[]]@($px, $py))
    }

    for ($k = 0; $k -lt $nSegs; $k++) {
        $a = $pagePts[$k]
        $b = $pagePts[$k + 1]
        if ($Orients[$k] -eq 'H') {
            if ([Math]::Abs($a[1] - $b[1]) -gt 1.0) { return $false }
            if ($k -ge 1 -and $k -le $nSegs - 2) {
                if ([Math]::Abs($a[1] - $Coords[$k]) -gt 1.0) { return $false }
            }
        } else {
            if ([Math]::Abs($a[0] - $b[0]) -gt 1.0) { return $false }
            if ($k -ge 1 -and $k -le $nSegs - 2) {
                if ([Math]::Abs($a[0] - $Coords[$k]) -gt 1.0) { return $false }
            }
        }
    }
    return $true
}

function Get-PptDirectionSite($Node, [string]$Direction) {
    $count = [int]$Node.ConnectionSiteCount
    if ($count -eq 8) {
        switch ($Direction) {
            'U' { return 1 }
            'L' { return 3 }
            'D' { return 5 }
            'R' { return 7 }
        }
    }
    switch ($Direction) {
        'U' { return 1 }
        'L' { return 2 }
        'D' { return 3 }
        'R' { return 4 }
    }
    return 0
}

function Resolve-PptRouteSite($Node, [double]$X, [double]$Y, [double]$NextX, [double]$NextY) {
    $dx = ($X - $Node.Left) / $Node.Width - 0.5
    $dy = ($Y - $Node.Top) / $Node.Height - 0.5
    $stepX = $NextX - $X
    $stepY = $NextY - $Y
    # When an endpoint is glued near the center (e.g., a tiny tap node) or right on a
    # box corner, pick the connection site facing the outgoing or incoming leg direction.
    $nearCenter = ([Math]::Abs($dx) -lt 0.25 -and [Math]::Abs($dy) -lt 0.25)
    $nearCorner = ([Math]::Abs([Math]::Abs($dx) - [Math]::Abs($dy)) -lt 0.05 -and
        ([Math]::Abs($dx) -gt 0.4 -or [Math]::Abs($dy) -gt 0.4))
    if (($nearCenter -or $nearCorner) -and
        ([Math]::Abs($stepX) -gt 0.5 -or [Math]::Abs($stepY) -gt 0.5)) {
        if ([Math]::Abs($stepX) -ge [Math]::Abs($stepY)) {
            $dir = if ($stepX -ge 0) { 'R' } else { 'L' }
        } else {
            $dir = if ($stepY -ge 0) { 'D' } else { 'U' }
        }
        $site = Get-PptDirectionSite $Node $dir
        if ($site -gt 0) { return $site }
    }
    $site = Get-PptConnectionSite $Node $X $Y
    # For 8-site ovals with orthogonal legs, snap diagonal sites to the nearest cardinal exit.
    if ([int]$Node.ConnectionSiteCount -eq 8 -and ($site % 2) -eq 0 -and
        ([Math]::Abs($stepX) -le 0.5 -or [Math]::Abs($stepY) -le 0.5)) {
        if ([Math]::Abs($stepX) -ge [Math]::Abs($stepY)) {
            $dir = if ($stepX -ge 0) { 'R' } else { 'L' }
        } else {
            $dir = if ($stepY -ge 0) { 'D' } else { 'U' }
        }
        $cardinal = Get-PptDirectionSite $Node $dir
        if ($cardinal -gt 0) { return $cardinal }
    }
    return $site
}

function ConvertTo-PptConnectorPreset($Connector, $Route, [string]$BeginDir, [string]$EndDir) {
    # Map an orthogonal Visio polyline (2..5 segments) onto OOXML bentConnector2..5
    # adjustment handles in the connector's local coordinate frame.
    if ($null -eq $Route) { return $null }
    $segCount = $Route.Orientations.Count
    if ($segCount -lt 1 -or $segCount -gt 5) { return $null }
    $firstIsH = ($Route.Orientations[0] -eq 'H')
    $lastIsH = ($Route.Orientations[$segCount - 1] -eq 'H')
    $beginIsH = ($BeginDir -eq 'L' -or $BeginDir -eq 'R')
    $beginIsV = ($BeginDir -eq 'U' -or $BeginDir -eq 'D')
    $endIsH = ($EndDir -eq 'L' -or $EndDir -eq 'R')
    $endIsV = ($EndDir -eq 'U' -or $EndDir -eq 'D')

    # Local frame of bentConnector2..5 always begins along local +X (rotation 0/180 => horizontal,
    # rotation 90/270 => vertical). Check that PowerPoint's frame matches the first leg axis.
    $rot = ([int][Math]::Round([double]$Connector.Rotation)) % 360
    if ($rot -lt 0) { $rot += 360 }
    if (($rot % 90) -ne 0) { return $null }
    $localStartIsH = ($rot -eq 0 -or $rot -eq 180)
    $startX = $Route.Points[0][0]
    $startY = $Route.Points[0][1]
    $endX = $Route.Points[$Route.Points.Count - 1][0]
    $endY = $Route.Points[$Route.Points.Count - 1][1]

    # Single straight orthogonal segment when both ends are already aligned.
    if ($segCount -eq 1) {
        if ($firstIsH -ne $localStartIsH) { return $null }
        if ($Connector.Adjustments.Count -eq 1) {
            return @{ Preset = 'bentConnector3'; Adj = @(0.5) }
        }
        return $null
    }

    # Build the list of interior bend positions along the alternating local X / Y axes.
    # If the Visio path starts/ends perpendicular to the connector site exit (e.g. a corner
    # tap where the first leg is already perpendicular), prepend/append a zero-length stub
    # so the preset parity matches PowerPoint's site exit direction.
    $orients = [Collections.Generic.List[string]]::new()
    $coords = [Collections.Generic.List[double]]::new()
    if ($firstIsH -ne $localStartIsH) {
        if (($localStartIsH -and $beginIsH) -or (!$localStartIsH -and $beginIsV)) {
            $orients.Add($(if ($localStartIsH) { 'H' } else { 'V' }))
            $coords.Add($(if ($localStartIsH) { $startY } else { $startX }))
        } else {
            return $null
        }
    }
    for ($i = 0; $i -lt $segCount; $i++) {
        $orients.Add($Route.Orientations[$i])
        $coords.Add($Route.Coords[$i])
    }
    $wantEndH = $endIsH
    $wantEndV = $endIsV
    $tailIsH = ($orients[$orients.Count - 1] -eq 'H')
    if (($wantEndH -and !$tailIsH) -or ($wantEndV -and $tailIsH)) {
        $orients.Add($(if ($wantEndH) { 'H' } else { 'V' }))
        $coords.Add($(if ($wantEndH) { $endY } else { $endX }))
    }

    $totalSegs = $orients.Count
    if ($totalSegs -lt 2 -or $totalSegs -gt 5) { return $null }
    # Verify strict H/V alternation.
    for ($i = 1; $i -lt $totalSegs; $i++) {
        if ($orients[$i] -eq $orients[$i - 1]) { return $null }
    }

    $w = [double]$Connector.Width
    $h = [double]$Connector.Height
    $cx = [double]$Connector.Left + $w / 2.0
    $cy = [double]$Connector.Top + $h / 2.0
    $flipH = ($Connector.HorizontalFlip -eq -1)
    $flipV = ($Connector.VerticalFlip -eq -1)
    $sx = if ($flipH) { -1.0 } else { 1.0 }
    $sy = if ($flipV) { -1.0 } else { 1.0 }

    # Compute local (u, v) in [0, 1] fractions from page (px, py) by inverting PowerPoint's
    # transform: page = center + R(rot) * S(flipH, flipV) * (local - (w/2, h/2)).
    $rad = $rot * [Math]::PI / 180.0
    $cosR = [Math]::Cos($rad)
    $sinR = [Math]::Sin($rad)

    $adjs = [Collections.Generic.List[double]]::new()
    # Segment k (1-based: 1..totalSegs-2) corresponds to interior bend k:
    #   odd  k (1, 3): perpendicular to local X => constant local u = lx / w
    #   even k (2):    perpendicular to local Y => constant local v = ly / h
    for ($k = 1; $k -le $totalSegs - 2; $k++) {
        $isHorizSeg = ($orients[$k] -eq 'H')
        if ($isHorizSeg) {
            # Horizontal segment at page Y = $coords[$k]; pick page X = $cx (arbitrary along segment)
            $dxp = 0.0
            $dyp = $coords[$k] - $cy
        } else {
            # Vertical segment at page X = $coords[$k]; pick page Y = $cy
            $dxp = $coords[$k] - $cx
            $dyp = 0.0
        }
        # Inverse rotation: R(-rot) * (dxp, dyp)
        $rx = $dxp * $cosR + $dyp * $sinR
        $ry = -$dxp * $sinR + $dyp * $cosR
        # Inverse flip
        $lx = $sx * $rx + $w / 2.0
        $ly = $sy * $ry + $h / 2.0
        if (($k % 2) -eq 1) {
            if ($w -lt 1e-4) { return $null }
            $val = $lx / $w
        } else {
            if ($h -lt 1e-4) { return $null }
            $val = $ly / $h
        }
        # Guard against extreme OOXML values (32-bit signed integer when scaled by 100000).
        if ([double]::IsNaN($val) -or [double]::IsInfinity($val) -or [Math]::Abs($val) -gt 20000.0) {
            return $null
        }
        $adjs.Add($val)
    }

    $spec = @{
        Preset = "bentConnector$totalSegs"
        Adj = @($adjs)
    }
    if (!(Test-PptPresetMatchesRoute $Connector $spec $orients $coords)) { return $null }
    return $spec
}

function Update-PptxConnectorPresets([string]$PptxPath, [hashtable]$Overrides) {
    if (!$Overrides -or $Overrides.Count -eq 0) { return }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::Open($PptxPath, [IO.Compression.ZipArchiveMode]::Update)
    try {
        $entry = $zip.GetEntry('ppt/slides/slide1.xml')
        if ($null -eq $entry) { return }
        $reader = [IO.StreamReader]::new($entry.Open())
        try {
            $raw = $reader.ReadToEnd()
        } finally {
            $reader.Dispose()
        }
        [xml]$xml = $raw
        $ns = [Xml.XmlNamespaceManager]::new($xml.NameTable)
        $ns.AddNamespace('p', 'http://schemas.openxmlformats.org/presentationml/2006/main')
        $ns.AddNamespace('a', 'http://schemas.openxmlformats.org/drawingml/2006/main')
        $aNs = 'http://schemas.openxmlformats.org/drawingml/2006/main'
        $modified = $false

        foreach ($cxn in $xml.SelectNodes('//p:cxnSp', $ns)) {
            $cNvPr = $cxn.SelectSingleNode('p:nvCxnSpPr/p:cNvPr', $ns)
            if ($null -eq $cNvPr) { continue }
            $idKey = [string]$cNvPr.GetAttribute('id')
            if (!$Overrides.ContainsKey($idKey)) { continue }
            $spec = $Overrides[$idKey]
            $prstGeom = $cxn.SelectSingleNode('p:spPr/a:prstGeom', $ns)
            if ($null -eq $prstGeom) { continue }
            $prstGeom.SetAttribute('prst', $spec.Preset)
            $avLst = $prstGeom.SelectSingleNode('a:avLst', $ns)
            if ($null -eq $avLst) {
                $avLst = $xml.CreateElement('a', 'avLst', $aNs)
                $prstGeom.AppendChild($avLst) | Out-Null
            } else {
                $avLst.RemoveAll()
            }
            for ($i = 0; $i -lt $spec.Adj.Count; $i++) {
                $gd = $xml.CreateElement('a', 'gd', $aNs)
                $gd.SetAttribute('name', "adj$($i + 1)")
                $intVal = [int64][Math]::Round($spec.Adj[$i] * 100000.0)
                $gd.SetAttribute('fmla', "val $intVal")
                $avLst.AppendChild($gd) | Out-Null
            }
            $modified = $true
        }

        if ($modified) {
            $entry.Delete()
            $newEntry = $zip.CreateEntry('ppt/slides/slide1.xml')
            $writer = [IO.StreamWriter]::new($newEntry.Open(), [Text.UTF8Encoding]::new($false))
            try {
                $xml.Save($writer)
            } finally {
                $writer.Dispose()
            }
        }
    } finally {
        $zip.Dispose()
    }
}

function Set-PptLine($Target, $Source, [bool]$Arrows = $false, [bool]$First = $true, [bool]$Last = $true) {
    $line = $Target.Line
    $pattern = [int]$Source.CellsU('LinePattern').ResultIU
    if (!$pattern) { $line.Visible = 0; return }
    $line.Visible = -1
    $line.ForeColor.RGB = ConvertTo-PowerPointColor $Source 'LineColor' 0
    $line.Weight = [Math]::Max(0.01, [double]$Source.CellsU('LineWeight').ResultIU * 72.0)
    # Nearest MsoLineDashStyle for Visio patterns. Compound patterns are approximate.
    $dash = @(0,1,4,3,5,6,5,8,9,4,3,5,6,5,8,9,7,3,8,9,8,8,9,2)
    if ($pattern -lt $dash.Count) { $line.DashStyle = $dash[$pattern] }
    if (!$Arrows) { return }
    foreach ($side in 'Begin','End') {
        $enabled = if ($side -eq 'Begin') { $First } else { $Last }
        $id = if ($enabled) { [int]$Source.CellsU($side + 'Arrow').ResultIU } else { 0 }
        $style = switch ($id) { 0 { 1 } 1 { 3 } 5 { 4 } default { 2 } }
        $line.($side + 'ArrowheadStyle') = $style
        if ($id) {
            $size = [int]$Source.CellsU($side + 'ArrowSize').ResultIU
            $scale = if ($size -lt 2) { 1 } elseif ($size -gt 3) { 3 } else { 2 }
            $line.($side + 'ArrowheadLength') = $scale
            $line.($side + 'ArrowheadWidth') = $scale
        }
    }
}

function Set-PptText($Target, $Source) {
    $frame = $Target.TextFrame
    $frame.AutoSize = 0
    $frame.WordWrap = -1
    foreach ($side in 'Left','Right','Top','Bottom') {
        $frame.('Margin' + $side) = [double]$Source.CellsU($side + 'Margin').ResultIU * 72
    }
    $frame.VerticalAnchor = @(1,3,4)[[int]$Source.CellsU('VerticalAlign').ResultIU]
    $range = $frame.TextRange
    $range.Text = $Source.Text
    # RunEnd uses zero-based Visio offsets. PowerPoint Characters starts at 1.
    $chars = $Source.Characters
    foreach ($kind in 1,2) {
        $offset = 0
        while ($offset -lt $range.Length) {
            $chars.Begin = $offset
            $chars.End = $offset + 1
            $end = [Math]::Min([int]$range.Length, [int]$chars.RunEnd($kind))
            if ($end -le $offset) { break }
            $run = $range.Characters(($offset + 1), ($end - $offset))
            if ($kind -eq 1) {
                Set-PptRunFont $run.Font $Source ($chars.CharPropsRow(0) + 1)
            } else {
                $row = $chars.ParaPropsRow(0) + 1
                $align = [int]$Source.CellsU("Para.HorzAlign[$row]").ResultIU
                $run.ParagraphFormat.Alignment = [Math]::Min(4, $align + 1)
            }
            $offset = $end
        }
    }
}

function Set-PptRunFont($Font, $Source, $Row) {
    $style = [int]$Source.CellsU("Char.Style[$Row]").ResultIU
    $font.Bold = -[int][bool]($style -band 1)
    $font.Italic = -[int][bool]($style -band 2)
    $font.Underline = -[int][bool]($style -band 4)
    $size = [double]$Source.CellsU("Char.Size[$Row]").ResultIU * 72
    if ($size -gt 0 -and $size -lt 512) { $font.Size = $size }
    $font.Color.RGB = ConvertTo-PowerPointColor $Source "Char.Color[$Row]" 0
    $cell = $Source.CellsU("Char.Font[$Row]")
    if ($cell.FormulaU -match '"([^"]+)"') { $name = $Matches[1] }
    else { $name = $Source.Document.Fonts.ItemFromID([int]$cell.ResultIU).Name }
    if ($name) { $font.Name = $name; $font.NameFarEast = $name }
}

# A native elbow cannot encode arbitrary bends. Keep the intermediate sites
# fixed while the two outer segments follow their respective diagram nodes.
function Add-PptSegmentRoute($Slide, $Points, $Source, $Ends, $BeginSite, $EndSite) {
    $previous = $Ends.Begin
    $site = $BeginSite
    for ($i = 1; $i -lt $Points.Count; $i++) {
        $a = $Points[$i - 1]
        $b = $Points[$i]
        $last = $i -eq $Points.Count - 1
        $next = $Ends.End
        $nextSite = $EndSite
        if (!$last) {
            $next = $Slide.Shapes.AddShape(1, ($b[0] - 0.01), ($b[1] - 0.01), 0.02, 0.02)
            $next.Name = "Bend_$($Source.ID)_$i"
            $next.Fill.Visible = 0
            $next.Line.Visible = 0
            $nextSite = 1
        }
        $part = $Slide.Shapes.AddConnector(1, $a[0], $a[1], $b[0], $b[1])
        $part.Name = "Route_$($Source.ID)_$i"
        if ($previous) { $part.ConnectorFormat.BeginConnect($previous, $site) }
        if ($next) { $part.ConnectorFormat.EndConnect($next, $nextSite) }
        Set-PptLine $part $Source $true ($i -eq 1) $last
        $previous = $next
        $site = 1
    }
}

function Add-PptFreeformPolyline($Slide, $Points, $SourceShape) {
    if ($Points.Count -lt 2) { return $null }
    $builder = $Slide.Shapes.BuildFreeform(0, $Points[0][0], $Points[0][1])
    for ($i = 1; $i -lt $Points.Count; $i++) {
        $builder.AddNodes(0, 0, $Points[$i][0], $Points[$i][1])
    }
    $pathShape = $builder.ConvertToShape()
    $pathShape.Fill.Visible = 0
    Set-PptLine $pathShape $SourceShape $true
    return $pathShape
}

function Export-VisioPptx {
    param(
        [Parameter(Mandatory=$true)]
        $Page,

        [Parameter(Mandatory=$true)]
        [string]$OutPath
    )

    $dir = Split-Path -Parent $OutPath
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }

    $powerPoint = $null
    $presentation = $null
    try {
        $pageWidthPt = [double]$Page.PageSheet.CellsU('PageWidth').ResultIU * 72.0
        $pageHeightPt = [double]$Page.PageSheet.CellsU('PageHeight').ResultIU * 72.0

        try {
            $powerPoint = New-Object -ComObject PowerPoint.Application
        } catch {
            throw "PowerPoint COM is required for PPTX export: $($_.Exception.Message)"
        }

        $presentation = $powerPoint.Presentations.Add(0)
        $presentation.PageSetup.SlideWidth = $pageWidthPt
        $presentation.PageSetup.SlideHeight = $pageHeightPt

        # PowerPoint rectangle, round rectangle, diamond, ellipse, text box.
        $msoRectangle, $msoRoundRect, $msoDiamond, $msoOval, $msoTextBox = 1, 5, 4, 9, 17
        # 12 = ppLayoutBlank, 24 = ppSaveAsOpenXMLPresentation.
        $slide = $presentation.Slides.Add(1, 12)
        $nodes = @{}
        $presetOverrides = @{}

        foreach ($source in $Page.Shapes) {
            if ($source.OneD -or (Test-VisioFreeform $source)) { continue }
            $width = [double]$source.CellsU('Width').ResultIU * 72.0
            $height = [double]$source.CellsU('Height').ResultIU * 72.0
            if ($width -le 0 -or $height -le 0) { continue }
            $left = ([double]$source.CellsU('PinX').ResultIU - [double]$source.CellsU('Width').ResultIU / 2) * 72.0
            $top = $pageHeightPt - ([double]$source.CellsU('PinY').ResultIU + [double]$source.CellsU('Height').ResultIU / 2) * 72.0
            $rowCount = $source.RowCount(10)
            $rounding = 0.0
            try { $rounding = [double]$source.CellsU('Rounding').ResultIU } catch { }
            if ($source.CellExistsU('User.RebuildKind',0)) {
                $types = @{ trapezoid=3; hexagon=10; io=2; cylinder=13; process=65 }
                $kind = $types[$source.CellsU('User.RebuildKind').ResultStrU(0)]
                if (!$kind) { $kind = 1 }
            }
            elseif ($rowCount -eq 2) { $kind = $msoOval }
            elseif ($rowCount -eq 3) { $kind = $msoDiamond }
            elseif ($rounding -gt 0) { $kind = $msoRoundRect }
            else { $kind = $msoRectangle }

            $target = $slide.Shapes.AddShape($kind, $left, $top, $width, $height)
            $nodes[[int]$source.ID] = $target
            $fillPattern = [double]$source.CellsU('FillPattern').ResultIU
            if ($fillPattern -eq 0) { $target.Fill.Visible = 0 }
            else {
                $target.Fill.Solid()
                $target.Fill.ForeColor.RGB = ConvertTo-PowerPointColor $source 'FillForegnd' 16777215
            }
            Set-PptLine $target $source
            if (![string]::IsNullOrEmpty($source.Text)) { Set-PptText $target $source }
        }

        foreach ($source in $Page.Shapes) {
            if (!$source.OneD -or (Test-VisioFreeform $source)) { continue }
            $routePoints = Get-VisioConnectorPoints $source $pageHeightPt
            $x1 = ([double]$source.CellsU('BeginX').ResultIU) * 72.0
            $y1 = $pageHeightPt - ([double]$source.CellsU('BeginY').ResultIU) * 72.0
            $x2 = ([double]$source.CellsU('EndX').ResultIU) * 72.0
            $y2 = $pageHeightPt - ([double]$source.CellsU('EndY').ResultIU) * 72.0
            $nextBeginX = if ($routePoints.Count -ge 2) { $routePoints[1][0] } else { $x2 }
            $nextBeginY = if ($routePoints.Count -ge 2) { $routePoints[1][1] } else { $y2 }
            $prevEndX = if ($routePoints.Count -ge 2) { $routePoints[$routePoints.Count - 2][0] } else { $x1 }
            $prevEndY = if ($routePoints.Count -ge 2) { $routePoints[$routePoints.Count - 2][1] } else { $y1 }

            $beginSite = $endSite = 0
            $ends = @{}
            $automatic = $true
            foreach ($link in $source.Connects) {
                $node = $nodes[[int]$link.ToSheet.ID]
                if (!$node -or $node.ConnectionSiteCount -lt 1) { continue }
                # visBegin / visEnd identify endpoints independently of cell localization.
                if ($link.FromPart -eq 9) {
                    $ends.Begin = $node
                    $beginSite = Resolve-PptRouteSite $node $x1 $y1 $nextBeginX $nextBeginY
                } elseif ($link.FromPart -eq 12) {
                    $ends.End = $node
                    $endSite = Resolve-PptRouteSite $node $x2 $y2 $prevEndX $prevEndY
                } else { continue }
                if ($link.ToCell.Name -ne 'PinX') { $automatic = $false }
            }

            $orthRoute = Get-PptOrthogonalRoute $routePoints
            if (!$ends.Count) {
                if ($routePoints.Count -gt 2) {
                    Add-PptFreeformPolyline $slide $routePoints $source | Out-Null
                    continue
                }
                $connector = $slide.Shapes.AddLine($x1, $y1, $x2, $y2)
            } else {
                if ($routePoints.Count -gt 2 -and ($null -eq $orthRoute -or $orthRoute.Orientations.Count -gt 5)) {
                    Add-PptSegmentRoute $slide $routePoints $source $ends $beginSite $endSite
                    continue
                }

                # msoConnectorElbow keeps bends editable when a node moves.
                $connector = $slide.Shapes.AddConnector(2, $x1, $y1, $x2, $y2)
                $binding = $connector.ConnectorFormat
                if ($ends.Begin) { $binding.BeginConnect($ends.Begin, $beginSite) }
                if ($ends.End) { $binding.EndConnect($ends.End, $endSite) }
                $isSelfLoop = ($ends.Count -eq 2 -and $ends.Begin.Id -eq $ends.End.Id)
                if ($ends.Count -eq 2) {
                    if ($isSelfLoop) {
                        if ($beginSite -eq $endSite) {
                            $endSite = 1 + $beginSite % $ends.End.ConnectionSiteCount
                            $binding.EndConnect($ends.End, $endSite)
                        }
                    } elseif ($automatic -and $routePoints.Count -le 2) {
                        $connector.RerouteConnections()
                    }
                }

                if ($orthRoute -and $orthRoute.Orientations.Count -ge 2) {
                    $beginDir = if ($ends.Begin) { Get-PptSiteDirection $ends.Begin $beginSite } else { '' }
                    $endDir = if ($ends.End) { Get-PptSiteDirection $ends.End $endSite } else { '' }
                    $presetSpec = $null
                    if (!$isSelfLoop) {
                        $presetSpec = ConvertTo-PptConnectorPreset $connector $orthRoute $beginDir $endDir
                    }
                    if ($presetSpec) {
                        $expectedAdj = $presetSpec.Adj.Count
                        if ($connector.Adjustments.Count -eq $expectedAdj) {
                            for ($a = 0; $a -lt $expectedAdj; $a++) {
                                $connector.Adjustments.Item($a + 1) = $presetSpec.Adj[$a]
                            }
                        } else {
                            # Upgrade/switch OOXML preset (e.g. bentConnector3 -> bentConnector5)
                            # after save so exact Visio detour bends are preserved with live glue.
                            $presetOverrides[[string]$connector.Id] = $presetSpec
                        }
                    } elseif ($isSelfLoop) {
                        # Keep self-loop routing cleanly outside the node; choose an adjacent
                        # side on the side of the Visio loop rather than cutting through the box.
                        $nodeCx = $ends.Begin.Left + $ends.Begin.Width / 2.0
                        $nodeCy = $ends.Begin.Top + $ends.Begin.Height / 2.0
                        $loopMid = $routePoints[[int][Math]::Floor($routePoints.Count / 2)]
                        $preferAlt = switch ($beginDir) {
                            'U' { if ($loopMid[0] -ge $nodeCx) { 'R' } else { 'L' } }
                            'D' { if ($loopMid[0] -ge $nodeCx) { 'R' } else { 'L' } }
                            'L' { if ($loopMid[1] -ge $nodeCy) { 'D' } else { 'U' } }
                            'R' { if ($loopMid[1] -ge $nodeCy) { 'D' } else { 'U' } }
                            default { '' }
                        }
                        $altSite = Get-PptDirectionSite $ends.End $preferAlt
                        if ($altSite -gt 0 -and $altSite -ne $beginSite -and $altSite -ne $endSite) {
                            $endSite = $altSite
                            $binding.EndConnect($ends.End, $endSite)
                        }
                    } elseif ($orthRoute.Orientations.Count -ge 4 -or
                        ($orthRoute.Orientations.Count -eq 3 -and $beginDir -and $beginDir -eq $endDir)) {
                        $connector.Delete()
                        Add-PptSegmentRoute $slide $routePoints $source $ends $beginSite $endSite
                        continue
                    }
                }
            }
            Set-PptLine $connector $source $true
        }

        # Preserve polyline geometry as editable PowerPoint freeforms.
        foreach ($source in $Page.Shapes) {
            if (!(Test-VisioFreeform $source)) { continue }
            $widthIn = [double]$source.CellsU('Width').ResultIU
            $heightIn = [double]$source.CellsU('Height').ResultIU
            $originX = [double]$source.CellsU('PinX').ResultIU - $widthIn / 2
            $originY = [double]$source.CellsU('PinY').ResultIU - $heightIn / 2
            $points = [Collections.Generic.List[double[]]]::new()
            # Geometry row zero holds flags. PolylineTo stores intermediate points in A.
            for ($row = 1; $row -lt $source.RowCount(10); $row++) {
                if ($source.CellsSRC(10, $row, 2).FormulaU -match '^POLYLINE\(([^)]+)\)$') {
                    $values = $Matches[1].Split(',')
                    $sx = if ([int]$values[0] -eq 0) { $widthIn } else { 1.0 }
                    $sy = if ([int]$values[1] -eq 0) { $heightIn } else { 1.0 }
                    for ($i = 2; $i + 1 -lt $values.Count; $i += 2) {
                        $points.Add([double[]]@((($originX + [double]$values[$i] * $sx) * 72.0),
                            ($pageHeightPt - ($originY + [double]$values[$i+1] * $sy) * 72.0)))
                    }
                }
                $x = $source.CellsSRC(10, $row, 0).ResultIU
                $y = $source.CellsSRC(10, $row, 1).ResultIU
                $points.Add([double[]]@((($originX + $x) * 72.0), ($pageHeightPt - ($originY + $y) * 72.0)))
            }
            if ($points.Count -lt 2) { continue }
            Add-PptFreeformPolyline $slide $points $source | Out-Null
        }

        $presentation.SaveAs($OutPath, 24)
        $presentation.Saved = -1
        $presentation.Close()
        $presentation = $null
        if ($presetOverrides.Count -gt 0) {
            Update-PptxConnectorPresets $OutPath $presetOverrides
        }
    } catch {
        throw "PPTX export failed: $($_.Exception.Message)"
    } finally {
        if ($presentation -ne $null) {
            try {
                $presentation.Saved = -1
                $presentation.Close()
            } catch { Write-Warning $_.Exception.Message }
        }
        # PowerPoint may share the user's application instance. Close only our deck.
    }
}

function Export-VisioPageFormats {
    param(
        [Parameter(Mandatory=$true)]
        $Document,

        [Parameter(Mandatory=$true)]
        $Page,

        [Parameter(Mandatory=$true)]
        [string]$SourcePath,

        [string[]]$Formats = @('png'),
        [string]$OutputDir,
        [string]$OutputBaseName,
        [string]$PreviewPath
    )

    $formatsToExport = Normalize-VisioExportFormats $Formats $PreviewPath
    foreach ($format in $formatsToExport) {
        $outPath = Resolve-VisioExportPath -SourcePath $SourcePath -Format $format -OutputDir $OutputDir -OutputBaseName $OutputBaseName -PreviewPath $PreviewPath
        $dir = [IO.Path]::GetDirectoryName($outPath)
        [IO.Directory]::CreateDirectory($dir) | Out-Null
        $temp = Join-Path $dir ("export-" + [guid]::NewGuid().ToString('N') + ".$format")
        try {
            switch ($format) {
                'png' { $Page.Export($temp) }
                'svg' { $Page.Export($temp) }
                'pdf' { Export-VisioPdf -Document $Document -OutPath $temp -PageIndex $Page.Index }
                'pptx' { Export-VisioPptx -Page $Page -OutPath $temp }
            }
            $bytes = (Get-Item -LiteralPath $temp -ErrorAction Stop).Length
            if (!$bytes) { throw "Empty $format export for $outPath" }
            if ([IO.File]::Exists($outPath)) { [IO.File]::Replace($temp, $outPath, [NullString]::Value) }
            else { [IO.File]::Move($temp, $outPath) }
        } finally {
            if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
        }
        Write-Output ("{0}: {1} ({2} bytes)" -f $format.ToUpperInvariant(), $outPath, $bytes)
    }
}

function Export-VisioDocumentFormats {
    param(
        [Parameter(Mandatory=$true)]
        [string]$VsdxPath,

        [string[]]$Formats = @('png'),
        [string]$OutputDir,
        [string]$OutputBaseName,
        [int]$PageIndex = 1,
        [string]$PreviewPath,
        [switch]$Visible
    )

    $visio = $null
    $doc = $null
    try {
        $visio = New-Object -ComObject Visio.InvisibleApp
        if ($Visible) { $visio.Visible = $true }
        $doc = $visio.Documents.OpenEx($VsdxPath, 2) # visOpenRO
        if ($PageIndex -lt 1 -or $PageIndex -gt $doc.Pages.Count) { throw "Page $PageIndex does not exist." }
        $page = $doc.Pages.Item($PageIndex)
        Export-VisioPageFormats -Document $doc -Page $page -SourcePath $VsdxPath -Formats $Formats -OutputDir $OutputDir -OutputBaseName $OutputBaseName -PreviewPath $PreviewPath
    } finally {
        try { if ($doc) { $doc.Close() } }
        finally { if ($visio) { $visio.Quit() } }
    }
}
