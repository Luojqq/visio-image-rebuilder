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

    $scratch = Join-Path ([IO.Path]::GetTempPath()) ("visio-export-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $scratch | Out-Null
    $svgPath = Join-Path $scratch 'page.svg'

    $powerPoint = $null
    $presentation = $null
    try {
        $Page.Export($svgPath)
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

        # 12 = ppLayoutBlank, 24 = ppSaveAsOpenXMLPresentation.
        $slide = $presentation.Slides.Add(1, 12)
        $slide.Shapes.AddPicture($svgPath, $false, $true, 0, 0, $pageWidthPt, $pageHeightPt) | Out-Null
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
        if ([IO.File]::Exists($svgPath)) { [IO.File]::Delete($svgPath) }
        [IO.Directory]::Delete($scratch)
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
