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
        if ($null -ne $node.container -and $node.type -ne 'rectangle') { throw 'Only rectangles support container.' }
        if ($node.roundPx -and ($node.type -ne 'rectangle' -or 2 * $node.roundPx -gt [Math]::Min([double]$w, [double]$h))) {
            throw "Invalid corner radius for '$($node.id)'."
        }
    }
    foreach ($item in $diagram.edges + $diagram.paths) {
        foreach ($point in ($item.via ?? $item.points)) {
            if ($point[0] -gt $diagram.canvas.width -or $point[1] -gt $diagram.canvas.height) {
                throw 'Path point outside canvas.'
            }
        }
    }
    foreach ($edge in $diagram.edges) {
        foreach ($endpoint in $edge.from,$edge.to) {
            if ($ids[$endpoint] -cne $endpoint) { throw "Unknown edge endpoint '$endpoint'." }
        }
    }
    return $diagram
}

function ConvertTo-VisioColor([string]$Hex) {
    if ($Hex -eq 'none') { return 'none' }
    $rgb = [Convert]::ToInt32($Hex.Substring(1), 16)
    return RGBF ($rgb -shr 16) (($rgb -shr 8) -band 255) ($rgb -band 255)
}

function New-VisioRoute($Spec, $From, $To) {
    # GlueToPos uses bottom-left fractions. JSON uses top-left fractions.
    $a = $Spec.fromAnchor ?? @(0.5, 0.5)
    $b = $Spec.toAnchor ?? @(0.5, 0.5)
    $wire = $script:Page.DrawLine(0, 0, 1, 0)
    $wire.CellsU('BeginX').GlueToPos($From, $a[0], (1 - $a[1]))
    $wire.CellsU('EndX').GlueToPos($To, $b[0], (1 - $b[1]))
    # A single 1-D shape owns all bends. Rotate page coordinates back into
    # its local frame whenever either end moves. Keep adjacent legs aligned.
    $section = 10  # visSectionFirstComponent
    for ($i = 0; $i -lt $Spec.via.Count; $i++) {
        $x, $y = $Spec.via[$i]
        $px = VX $x
        $py = VY $y
        $fx = "$px in"
        $fy = "$py in"
        foreach ($end in 'Begin','End') {
            if (($end -eq 'Begin' -and $i -eq 0) -or ($end -eq 'End' -and $i -eq $Spec.via.Count - 1)) {
                if ([Math]::Abs($wire.CellsU($end+'X').ResultIU - $px) -lt 0.01 * $script:scaleX) { $fx = $end+'X' }
                if ([Math]::Abs($wire.CellsU($end+'Y').ResultIU - $py) -lt 0.01 * $script:scaleY) { $fy = $end+'Y' }
            }
        }
        $row = $i + 2
        $wire.AddRow($section, $row, 139) | Out-Null  # visTagLineTo
        $dx = "($fx-BeginX)"
        $dy = "($fy-BeginY)"
        Set-Cell $wire "Geometry1.X$row" "$dx*COS(Angle)+$dy*SIN(Angle)"
        Set-Cell $wire "Geometry1.Y$row" "$dy*COS(Angle)-$dx*SIN(Angle)"
    }
    return $wire
}

function Set-VisioLineStyle($Shape, $Spec, [int]$DefaultArrow) {
    Set-Cell $Shape 'LinePattern' ($Spec.dash ?? 1)
    Set-Cell $Shape 'LineColor' (ConvertTo-VisioColor ($Spec.stroke ?? '#00AAF0'))
    Set-Cell $Shape 'LineWeight' "$($Spec.linePt ?? 1) pt"
    Set-Cell $Shape 'BeginArrow' ($Spec.beginArrow ?? 0)
    Set-Cell $Shape 'EndArrow' ($Spec.arrow ?? $DefaultArrow)
    Set-Cell $Shape 'BeginArrowSize' '2'
    Set-Cell $Shape 'EndArrowSize' '2'
}

function Draw-VisioDiagram($Diagram) {
    $shapes = @{}
    $containerIds = @{}
    foreach ($outer in $Diagram.nodes) {
        if ($outer.type -ne 'rectangle') { continue }
        if ($null -ne $outer.container) {
            if ($outer.container) { $containerIds[$outer.id] = $true }
            continue
        }
        # Infer only transparent frames. Filled nodes can contain decorative icons.
        if ($outer.fill -ne 'none') { continue }
        $ox, $oy, $ow, $oh = $outer.bounds
        foreach ($inner in $Diagram.nodes) {
            if ($inner.id -ceq $outer.id -or $inner.type -eq 'text') { continue }
            $ix, $iy, $iw, $ih = $inner.bounds
            if (($iw -lt $ow -or $ih -lt $oh) -and $ix -ge $ox -and $iy -ge $oy -and ($ix + $iw) -le ($ox + $ow) -and ($iy + $ih) -le ($oy + $oh)) {
                $containerIds[$outer.id] = $true
                break
            }
        }
    }
    foreach ($node in $Diagram.nodes) {
        $x, $y, $w, $h = $node.bounds
        $fill = ConvertTo-VisioColor ($node.fill ?? '#C6D8F0')
        $line = ConvertTo-VisioColor ($node.stroke ?? '#00B0F0')
        $weight = $node.linePt ?? 1
        switch ($node.type) {
            'rectangle' { $shape = RectTL $x $y $w $h -fill $fill -line $line -linePt $weight -roundPx $node.roundPx -dash ($node.dash ?? 1) }
            { $_ -in 'hexagon','trapezoid','io','cylinder','process' } {
                $points = switch ($node.type) {
                    'hexagon' { 0,.5,.2,0,.8,0,1,.5,.8,1,.2,1,0,.5 }
                    'trapezoid' { 0,1,.2,0,.8,0,1,1,0,1 }
                    'io' { 0,1,.2,0,1,0,.8,1,0,1 }
                    'process' { 0,0,1,0,1,1,0,1,0,0 }
                    'cylinder' {
                        foreach ($i in 0..20) {
                            .5 - .5 * [Math]::Cos($i * [Math]::PI / 20)
                            .13 - .13 * [Math]::Sin($i * [Math]::PI / 20)
                        }
                        foreach ($i in 0..20) {
                            .5 + .5 * [Math]::Cos($i * [Math]::PI / 20)
                            .87 + .13 * [Math]::Sin($i * [Math]::PI / 20)
                        }
                        0,.13
                    }
                }
                $coords = [double[]]@(for ($i=0; $i -lt $points.Count; $i+=2) {
                    VX ($x + $w*$points[$i]); VY ($y + $h*$points[$i+1])
                })
                $shape = $script:Page.DrawPolyline($coords,0)
                Style-Shape $shape $fill $line $weight ($node.dash ?? 1)
                Set-Cell $shape 'ObjType' '1'
                if ($node.type -in 'cylinder','process') {
                    $section = $shape.AddSection(11)
                    $shape.AddRow($section, 0, 137) | Out-Null
                    $shape.CellsSRC($section,0,0).FormulaU = '1'
                    $shape.CellsSRC($section,0,1).FormulaU = '0'
                    $shape.CellsSRC($section,0,2).FormulaU = '0'
                    $segments = if ($node.type -eq 'process') { .12,1,.12,0,.88,1,.88,0 } else {
                        foreach ($i in 0..20) {
                            .5 - .5 * [Math]::Cos($i * [Math]::PI / 20)
                            .87 - .13 * [Math]::Sin($i * [Math]::PI / 20)
                        }
                    }
                    for ($i=0; $i -lt $segments.Count; $i+=2) {
                        $tag = if ($i -eq 0 -or ($node.type -eq 'process' -and $i -eq 4)) { 138 } else { 139 }
                        $row = $shape.AddRow($section, -2, $tag)
                        $shape.CellsSRC($section,$row,0).FormulaU = "Width*$($segments[$i])"
                        $shape.CellsSRC($section,$row,1).FormulaU = "Height*$($segments[$i+1])"
                    }
                }
                if (!$shape.SectionExists(242, 0)) { $shape.AddSection(242) | Out-Null }
                $shape.AddNamedRow(242,'RebuildKind',0) | Out-Null
                Set-Cell $shape 'User.RebuildKind' ('"' + $node.type + '"')
            }
            'diamond' {
                $mx = VX ($x + $w / 2)
                $my = VY ($y + $h / 2)
                $coords = [double[]]@($mx, (VY $y), (VX ($x+$w)), $my,
                    $mx, (VY ($y+$h)), (VX $x), $my, $mx, (VY $y))
                $shape = $script:Page.DrawPolyline($coords, 0)
                Style-Shape $shape $fill $line $weight ($node.dash ?? 1)
                if ($fill -ne 'none' -or $line -ne 'none') { Set-Cell $shape 'ObjType' '1' }
            }
            'ellipse' {
                $shape = OvalTL $x $y $w $h -fill $fill -line $line -linePt $weight
                if ($line -ne 'none' -and $node.dash) { Set-Cell $shape 'LinePattern' $node.dash }
            }
            'text' { $shape = RectTL $x $y $w $h -fill 'none' -line 'none' -roundPx 0 }
        }
        if ($containerIds.ContainsKey($node.id)) { Set-Cell $shape 'ObjType' '0' }
        $shape.NameU = 'node_' + $node.id
        if ($node.latex) {
            if (!$shape.SectionExists(242, 0)) { $shape.AddSection(242) | Out-Null }
            $shape.AddNamedRow(242, 'RebuildLatex', 0) | Out-Null
            Set-Cell $shape 'User.RebuildLatex' ('"' + ($node.latex -replace '"', '""') + '"')
        }
        $labelText = if ($node.text) { $node.text } elseif ($node.latex) { $node.latex } else { $null }
        if ($labelText) {
            $font = 'FONT("{0}")' -f ($node.font ?? 'SimSun')
            $color = ConvertTo-VisioColor ($node.textColor ?? '#111111')
            Set-Text $shape $labelText ($node.fontSize ?? 12) $color ([bool]$node.bold) -fontFormula $font
            Set-Cell $shape 'Char.AsianFont' $font
            if ($node.lineSpacingPt) { Set-Cell $shape 'Para.SpLine' "$($node.lineSpacingPt) pt" }
            if ($null -ne $node.marginPt) {
                foreach ($side in 'Left','Right','Top','Bottom') { Set-Cell $shape ($side+'Margin') "$($node.marginPt) pt" }
            }
        }
        $shapes[$node.id] = $shape
    }
    foreach ($path in $Diagram.paths) {
        $coords = [double[]]@(foreach ($p in $path.points) { VX $p[0]; VY $p[1] })
        $line = $script:Page.DrawPolyline($coords, 0)
        $line.NameU = "path_$($line.ID)"
        Set-Cell $line 'FillPattern' '0'
        Set-VisioLineStyle $line $path 0
    }
    $index = 0
    foreach ($edge in $Diagram.edges) {
        $routeSpec = $edge
        if ($edge.from -eq $edge.to -and !$edge.via.Count) {
            $node = $Diagram.nodes | Where-Object id -CEQ $edge.from | Select-Object -First 1
            $x, $y, $w, $h = $node.bounds
            $margin = [Math]::Max(12, [Math]::Min($w, $h) * 0.25)
            $routeSpec = $edge | Select-Object *
            if ($y -ge $margin) {
                $anchorY = 0
                $routeY = $y - $margin
            } else {
                $anchorY = 1
                $routeY = $y + $h + $margin
            }
            $leftRouteX = $x + $w * 0.25
            $rightRouteX = $x + $w * 0.75
            $viaPoints = @(@($leftRouteX, $routeY), @($rightRouteX, $routeY))
            $routeSpec | Add-Member -NotePropertyName fromAnchor -NotePropertyValue @(0.25, $anchorY) -Force
            $routeSpec | Add-Member -NotePropertyName toAnchor -NotePropertyValue @(0.75, $anchorY) -Force
            $routeSpec | Add-Member -NotePropertyName via -NotePropertyValue $viaPoints -Force
        }
        if ($edge.routing -eq 'automatic' -and $edge.from -ne $edge.to) {
            $wire = Connect-VisioShapes $shapes[$edge.from] $shapes[$edge.to]
        } elseif ($routeSpec.fromAnchor -or $routeSpec.toAnchor -or $routeSpec.via.Count) {
            $wire = New-VisioRoute $routeSpec $shapes[$edge.from] $shapes[$edge.to]
        } else {
            $wire = Connect-VisioShapes $shapes[$edge.from] $shapes[$edge.to]
        }
        $wire.NameU = 'edge_' + (++$index)
        Set-VisioLineStyle $wire $edge 5
        if ($edge.jump) {
            Set-Cell $wire 'ConLineJumpCode' '2'
            Set-Cell $wire 'ConLineJumpStyle' '1'
        }
    }
}
