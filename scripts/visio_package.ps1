function Read-VisioXmlPart($Archive, [string]$Name) {
    $entry = $Archive.GetEntry($Name)
    if (!$entry) { throw "Missing Visio part '$Name'." }
    $stream = $entry.Open()
    try {
        $xml = [xml]::new()
        $xml.XmlResolver = $null
        $xml.Load($stream)
        return $xml
    } finally { $stream.Dispose() }
}

function Get-VisioPageReport([string]$Path, [int]$PageIndex = 0) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($Path)
    try {
        $manifest = Read-VisioXmlPart $zip 'visio/pages/pages.xml'
        $rels = Read-VisioXmlPart $zip 'visio/pages/_rels/pages.xml.rels'
        $parts = @{}
        foreach ($rel in $rels.DocumentElement.Relationship) {
            $parts[$rel.Id] = $rel.Target
        }
        $ns = [Xml.XmlNamespaceManager]::new($manifest.NameTable)
        $ns.AddNamespace('v', 'http://schemas.microsoft.com/office/visio/2012/main')
        $pages = $manifest.SelectNodes('/v:Pages/v:Page', $ns)
        if (!$pages.Count -or $PageIndex -lt 0 -or $PageIndex -gt $pages.Count) {
            throw "Invalid page selection $PageIndex ($($pages.Count) pages)."
        }
        # Visio can reorder pages without renaming their package parts.
        for ($i = 1; $i -le $pages.Count; $i++) {
            if ($PageIndex -and $PageIndex -ne $i) { continue }
            $page = $pages[$i - 1]
            $id = $page.Rel.GetAttribute('id','http://schemas.openxmlformats.org/officeDocument/2006/relationships')
            if (!$parts[$id]) { throw "Missing relationship for page $i." }
            $uri = [uri]::new([uri]'file:///visio/pages/pages.xml', $parts[$id])
            $xml = Read-VisioXmlPart $zip ($uri.AbsolutePath.TrimStart('/'))
            $labels = @($xml.SelectNodes('//v:Shape/v:Text', $ns) | ForEach-Object { $_.InnerText.Trim() } | Where-Object { $_ })
            $edges = @{}
            foreach ($link in $xml.SelectNodes('//v:Connect', $ns)) {
                if ($link.FromCell -in 'BeginX','EndX') {
                    $key = $link.FromSheet
                    if (!$edges[$key]) { $edges[$key] = @{} }
                    $edges[$key][$link.FromCell] = $link.ToSheet
                }
            }
            [pscustomobject]@{
                Index = $i
                Name = $page.GetAttribute('Name')
                ShapeCount = $xml.SelectNodes('//v:Shape', $ns).Count
                Labels = $labels
                BoundConnectors = @($edges.Values | Where-Object { $_.Count -eq 2 }).Count
                PartialConnectors = @($edges.Values | Where-Object { $_.Count -eq 1 }).Count
            }
        }
    } finally { $zip.Dispose() }
}
