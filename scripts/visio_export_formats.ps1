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
    if ($Shape.NameU -like 'path_*') { return $true }
    # Older generated paths have default Visio names.
    if ($Shape.OneD -or $Shape.RowCount(10) -lt 3 -or $Shape.Text) { return $false }
    return ($Shape.CellsU('FillPattern').ResultIU -eq 0 -and
        $Shape.CellsSRC(10, 2, 2).FormulaU -match '^POLYLINE\(' -and
        $Shape.CellsSRC(10, 2, 2).FormulaU.Split(',').Count -ne 8)
}

function Get-PptConnectionSite($Node, [double]$X, [double]$Y) {
    # PowerPoint numbers these shapes counterclockwise from the top.
    $dx = ($X - $Node.Left) / $Node.Width - 0.5
    $dy = ($Y - $Node.Top) / $Node.Height - 0.5
    $count = [int]$Node.ConnectionSiteCount
    $angle = [Math]::Atan2(-$dx, -$dy)
    $index = [int][Math]::Round($angle * $count / (2 * [Math]::PI))
    return 1 + (($index + $count) % $count)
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
        $msoArrowheadNone, $msoArrowheadTriangle = 1, 2

        # 12 = ppLayoutBlank, 24 = ppSaveAsOpenXMLPresentation.
        $slide = $presentation.Slides.Add(1, 12)
        $nodes = @{}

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
            if ($rowCount -eq 2) { $kind = $msoOval }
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
            $linePattern = [double]$source.CellsU('LinePattern').ResultIU
            if ($linePattern -eq 0) { $target.Line.Visible = 0 }
            else {
                $target.Line.ForeColor.RGB = ConvertTo-PowerPointColor $source 'LineColor' 0
                $target.Line.Weight = [Math]::Max(0.25, [double]$source.CellsU('LineWeight').ResultIU * 72.0)
                if ($linePattern -eq 2) { $target.Line.DashStyle = 4 }
            }

            if (![string]::IsNullOrEmpty($source.Text)) {
                $target.TextFrame.TextRange.Text = $source.Text
                try {
                    $fontSize = [double]$source.CellsU('Char.Size').ResultIU * 72.0
                    if ($fontSize -gt 0 -and $fontSize -lt 512) { $target.TextFrame.TextRange.Font.Size = $fontSize }
                    $fontColor = ConvertTo-PowerPointColor $source 'Char.Color' 0
                    $target.TextFrame.TextRange.Font.Color.RGB = $fontColor
                    $fontName = $source.CellsU('Char.Font').FormulaU
                    if ($fontName -match '"([^"]+)"') { $target.TextFrame.TextRange.Font.Name = $Matches[1] }
                } catch { }
                $target.TextFrame.VerticalAnchor = 3
                $target.TextFrame.WordWrap = -1
            }
        }

        foreach ($source in $Page.Shapes) {
            if (!$source.OneD -or (Test-VisioFreeform $source)) { continue }
            $x1 = ([double]$source.CellsU('BeginX').ResultIU) * 72.0
            $y1 = $pageHeightPt - ([double]$source.CellsU('BeginY').ResultIU) * 72.0
            $x2 = ([double]$source.CellsU('EndX').ResultIU) * 72.0
            $y2 = $pageHeightPt - ([double]$source.CellsU('EndY').ResultIU) * 72.0
            $ends = @{}
            $automatic = $true
            foreach ($link in $source.Connects) {
                $node = $nodes[[int]$link.ToSheet.ID]
                if (!$node -or $node.ConnectionSiteCount -lt 1) { continue }
                # visBegin / visEnd identify endpoints independently of cell localization.
                if ($link.FromPart -eq 9) {
                    $ends.Begin = $node
                    $beginSite = Get-PptConnectionSite $node $x1 $y1
                } elseif ($link.FromPart -eq 12) {
                    $ends.End = $node
                    $endSite = Get-PptConnectionSite $node $x2 $y2
                } else { continue }
                if ($link.ToCell.Name -ne 'PinX') { $automatic = $false }
            }
            if (!$ends.Count) {
                $connector = $slide.Shapes.AddLine($x1, $y1, $x2, $y2)
            } else {
                # msoConnectorElbow keeps bends editable when a node moves.
                $connector = $slide.Shapes.AddConnector(2, $x1, $y1, $x2, $y2)
                $binding = $connector.ConnectorFormat
                if ($ends.Begin) { $binding.BeginConnect($ends.Begin, $beginSite) }
                if ($ends.End) { $binding.EndConnect($ends.End, $endSite) }
                if ($ends.Count -eq 2) {
                    if ($ends.Begin.Id -eq $ends.End.Id) {
                        if ($beginSite -eq $endSite) {
                            $binding.EndConnect($ends.End, (1 + $beginSite % $ends.End.ConnectionSiteCount))
                        }
                    } elseif ($automatic) {
                        $connector.RerouteConnections()
                    }
                }
            }
            $connector.Line.ForeColor.RGB = ConvertTo-PowerPointColor $source 'LineColor' 0
            $connector.Line.Weight = [Math]::Max(0.25, [double]$source.CellsU('LineWeight').ResultIU * 72.0)
            if ([double]$source.CellsU('LinePattern').ResultIU -eq 2) { $connector.Line.DashStyle = 4 }
            if ([double]$source.CellsU('BeginArrow').ResultIU -gt 0) { $connector.Line.BeginArrowheadStyle = $msoArrowheadTriangle }
            if ([double]$source.CellsU('EndArrow').ResultIU -gt 0) { $connector.Line.EndArrowheadStyle = $msoArrowheadTriangle }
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
            $builder = $slide.Shapes.BuildFreeform(0, $points[0][0], $points[0][1])
            for ($i = 1; $i -lt $points.Count; $i++) { $builder.AddNodes(0, 0, $points[$i][0], $points[$i][1]) }
            $pathShape = $builder.ConvertToShape()
            $pathShape.Fill.Visible = 0
            $pathShape.Line.ForeColor.RGB = ConvertTo-PowerPointColor $source 'LineColor' 0
            $pathShape.Line.Weight = [Math]::Max(0.25, [double]$source.CellsU('LineWeight').ResultIU * 72.0)
        }

        $presentation.SaveAs($OutPath, 24)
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
