param(
    [Parameter(Mandatory=$true)]
    [string]$VsdxPath,

    [string]$PreviewPath,

    [string[]]$ExportFormats,

    [string]$OutputDir,
    [string]$OutputBaseName,
    [int]$PageIndex = 1,

    [switch]$Backup,
    [switch]$ExportPreview,
    [switch]$InspectPackage,
    [switch]$CloseOpenDocument
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'visio_export_formats.ps1')

. (Join-Path $PSScriptRoot 'visio_package.ps1')

function Close-VisioDocument([string]$path) {
    try { $visio = [Runtime.InteropServices.Marshal]::GetActiveObject('Visio.Application') }
    catch [Runtime.InteropServices.COMException] {
        if ($_.Exception.HResult -eq -2147221021) { return } # MK_E_UNAVAILABLE
        throw
    }
    foreach ($doc in $visio.Documents) {
        if ($doc.FullName -eq $path) {
            if (!$doc.Saved) { throw "Save unsaved edits before closing $path." }
            $doc.Close()
            Write-Output "Closed open Visio document: $path"
            return
        }
    }
}

function Backup-Vsdx([string]$path) {
    $dir = Split-Path -Parent $path
    $stem = [IO.Path]::GetFileNameWithoutExtension($path)
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fffffff'
    $backupPath = Join-Path $dir "$stem.backup-$stamp.vsdx"
    [IO.File]::Copy($path, $backupPath)
    Write-Output "Backup: $backupPath"
}

function Inspect-VsdxPackage([string]$path, [int]$index) {
    foreach ($report in (Get-VisioPageReport $path $index)) {
        Write-Output "Page $($report.Index) ($($report.Name))"
        Write-Output "Shape count: $($report.ShapeCount)"
        Write-Output "Bound connectors: $($report.BoundConnectors), partial: $($report.PartialConnectors)"
        Write-Output "Labels ($($report.Labels.Count)): $(($report.Labels | Select-Object -First 5) -join ' | ')"
    }
    $zip = [IO.Compression.ZipFile]::OpenRead($path)
    try {
        $media = @($zip.Entries | Where-Object { $_.FullName -like 'visio/media/*' } | Sort-Object FullName)
        if (!$media.Count) { Write-Output 'Media entries: none' }
        foreach ($m in $media) { Write-Output ("Media: {0} ({1} bytes)" -f $m.FullName, $m.Length) }
        $largeMedia = @($media | Where-Object { $_.Length -gt 1000000 -or $_.FullName -match '\.(png|jpg|jpeg|gif|bmp|tiff?)$' })
        Write-Output "Large or raster media entries: $($largeMedia.Count)"
    } finally { $zip.Dispose() }
}

$VsdxPath = (Get-Item -LiteralPath $VsdxPath).FullName
if ($PageIndex -lt 1) { throw 'PageIndex starts at 1.' }
if ($ExportPreview) { $ExportFormats = @('png') + $ExportFormats }
$formats = @(Normalize-VisioExportFormats $ExportFormats $PreviewPath)
if ($CloseOpenDocument) { Close-VisioDocument $VsdxPath }
if ($Backup) { Backup-Vsdx $VsdxPath }
if ($InspectPackage) {
    $index = if ($PSBoundParameters.ContainsKey('PageIndex')) { $PageIndex } else { 0 }
    Inspect-VsdxPackage $VsdxPath $index
}
if ($formats.Count) {
    Export-VisioDocumentFormats -VsdxPath $VsdxPath -Formats $formats -OutputDir $OutputDir `
        -OutputBaseName $OutputBaseName -PageIndex $PageIndex -PreviewPath $PreviewPath
}
