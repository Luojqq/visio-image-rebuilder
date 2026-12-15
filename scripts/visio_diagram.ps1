# JSON mode runs under PowerShell 7.5+ (Test-Json and literal date strings).
function Read-VisioDiagram([string]$Path) {
    $json = Get-Content -LiteralPath $Path -Raw -Encoding utf8 -ErrorAction Stop
    $schema = Join-Path $PSScriptRoot 'diagram.schema.json'
    if (!(Test-Json -Json $json -SchemaFile $schema -ErrorAction Stop)) { throw 'Invalid diagram JSON.' }
    $diagram = ConvertFrom-Json -InputObject $json -DateKind String -NoEnumerate
    $ids = @{}
    foreach ($node in $diagram.nodes) {
        if ($ids.ContainsKey($node.id)) { throw "Duplicate node id '$($node.id)'." }
        $ids[$node.id] = $node.id
        $x, $y, $w, $h = $node.bounds
        if ($w -le 0 -or $h -le 0 -or $x + $w -gt $diagram.canvas.width -or $y + $h -gt $diagram.canvas.height) {
            throw "Invalid or out-of-canvas bounds for '$($node.id)'."
        }
        if ($node.type -eq 'text' -and [string]::IsNullOrWhiteSpace($node.text)) { throw "Missing text for '$($node.id)'." }
    }
    foreach ($edge in $diagram.edges) {
        foreach ($endpoint in $edge.from,$edge.to) {
            if ($ids[$endpoint] -cne $endpoint) { throw "Unknown edge endpoint '$endpoint'." }
        }
        if ($edge.from -eq $edge.to) { throw "Self-loop on '$($edge.from)' is unsupported." }
    }
    return $diagram
}

function ConvertTo-VisioColor([string]$Hex) {
    if ($Hex -eq 'none') { return 'none' }
    $rgb = [Convert]::ToInt32($Hex.Substring(1), 16)
    return RGBF ($rgb -shr 16) (($rgb -shr 8) -band 255) ($rgb -band 255)
}

function Draw-VisioDiagram($Diagram) {
    $shapes = @{}
    foreach ($node in $Diagram.nodes) {
        $x, $y, $w, $h = $node.bounds
        $fill = ConvertTo-VisioColor ($node.fill ?? '#C6D8F0')
        $line = ConvertTo-VisioColor ($node.stroke ?? '#00B0F0')
        $weight = $node.linePt ?? 1
        switch ($node.type) {
            'rectangle' { $shape = RectTL $x $y $w $h -fill $fill -line $line -linePt $weight -roundPx 0 }
            'ellipse' { $shape = OvalTL $x $y $w $h -fill $fill -line $line -linePt $weight }
            'text' { $shape = RectTL $x $y $w $h -line 'none' -roundPx 0 }
        }
        $shape.NameU = 'node_' + $node.id
        if ($node.text) {
            $font = 'FONT("{0}")' -f ($node.font ?? 'SimSun')
            $color = ConvertTo-VisioColor ($node.textColor ?? '#111111')
            Set-Text $shape $node.text ($node.fontSize ?? 12) $color ([bool]$node.bold) -fontFormula $font
            Set-Cell $shape 'Char.AsianFont' $font
        }
        $shapes[$node.id] = $shape
    }
    foreach ($edge in $Diagram.edges) {
        $color = ConvertTo-VisioColor ($edge.stroke ?? '#00AAF0')
        Connect-VisioShapes $shapes[$edge.from] $shapes[$edge.to] $color ($edge.linePt ?? 1) ($edge.arrow ?? 5) | Out-Null
    }
}
