param([string]$Path)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'visio_diagram.ps1')
Read-VisioDiagram $Path | Out-Null
