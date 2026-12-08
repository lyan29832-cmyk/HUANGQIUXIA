# 把扫描件里的横版页面转成竖版。PDF 只追加页面方向，不重压图像。
#Requires -Version 5.1

$script:PdfLatin1 = [System.Text.Encoding]::GetEncoding(28591)

function New-PdfCursor {
    param([int]$Index)
    return [pscustomobject]@{ I = [int]$Index }
}

function Skip-PdfSpace {
    param($Data, $Cursor)
    while ($Cursor.I -lt $Data.Length) {
        $c = $Data[$Cursor.I]
        if ($c -eq 0 -or $c -eq 9 -or $c -eq 10 -or $c -eq 12 -or $c -eq 13 -or $c -eq 32) {
            $Cursor.I++
            continue
        }
        if ($c -eq 37) {
            while ($Cursor.I -lt $Data.Length -and $Data[$Cursor.I] -ne 10 -and $Data[$Cursor.I] -ne 13) { $Cursor.I++ }
            continue
        }
        break
    }
}

function Read-PdfLine {
    param($Data, $Cursor)
    $start = [int]$Cursor.I
    while ($Cursor.I -lt $Data.Length -and $Data[$Cursor.I] -ne 10 -and $Data[$Cursor.I] -ne 13) { $Cursor.I++ }
    $text = $script:PdfLatin1.GetString($Data, $start, ($Cursor.I - $start))
    if ($Cursor.I -lt $Data.Length -and $Data[$Cursor.I] -eq 13) { $Cursor.I++ }
    if ($Cursor.I -lt $Data.Length -and $Data[$Cursor.I] -eq 10) { $Cursor.I++ }
    return $text
}

function Test-PdfKeyword {
    param($Data, $Cursor, [string]$Word)
    $len = $Word.Length
    if (($Cursor.I + $len) -gt $Data.Length) { return $false }
    $slice = $script:PdfLatin1.GetString($Data, $Cursor.I, $len)
    if ($slice -ne $Word) { return $false }
    $after = $Cursor.I + $len
    if ($after -lt $Data.Length) {
        $n = $Data[$after]
        $isDelim = ($n -eq 0 -or $n -eq 9 -or $n -eq 10 -or $n -eq 12 -or $n -eq 13 -or $n -eq 32 -or $n -eq 37 -or $n -eq 40 -or $n -eq 41 -or $n -eq 47 -or $n -eq 60 -or $n -eq 62 -or $n -eq 91 -or $n -eq 93)
        if (-not $isDelim) { return $false }
    }
    return $true
}

function Read-PdfNumber {
    param($Data, $Cursor)
    Skip-PdfSpace $Data $Cursor
    $start = [int]$Cursor.I
    if ($Cursor.I -lt $Data.Length -and ($Data[$Cursor.I] -eq 43 -or $Data[$Cursor.I] -eq 45)) { $Cursor.I++ }
    $sawDigit = $false
    $sawDot = $false
    while ($Cursor.I -lt $Data.Length) {
        $c = $Data[$Cursor.I]
        if ($c -ge 48 -and $c -le 57) { $sawDigit = $true; $Cursor.I++; continue }
        if ($c -eq 46 -and -not $sawDot) { $sawDot = $true; $Cursor.I++; continue }
        break
    }
    if (-not $sawDigit) { throw 'PDF 数字无效' }
    $text = $script:PdfLatin1.GetString($Data, $start, ($Cursor.I - $start))
    return [pscustomobject]@{ Kind = 'number'; Value = [double]$text }
}

function Read-PdfName {
    param($Data, $Cursor)
    Skip-PdfSpace $Data $Cursor
    if ($Data[$Cursor.I] -ne 47) { throw 'PDF 名称无效' }
    $Cursor.I++
    $chars = New-Object System.Collections.Generic.List[char]
    while ($Cursor.I -lt $Data.Length) {
        $c = $Data[$Cursor.I]
        $delim = ($c -eq 0 -or $c -eq 9 -or $c -eq 10 -or $c -eq 12 -or $c -eq 13 -or $c -eq 32 -or $c -eq 37 -or $c -eq 40 -or $c -eq 41 -or $c -eq 47 -or $c -eq 60 -or $c -eq 62 -or $c -eq 91 -or $c -eq 93)
        if ($delim) { break }
        if ($c -eq 35 -and ($Cursor.I + 2) -lt $Data.Length) {
            $hex = $script:PdfLatin1.GetString($Data, ($Cursor.I + 1), 2)
            $parsed = 0
            if ([int]::TryParse($hex, [System.Globalization.NumberStyles]::HexNumber, [cultureinfo]::InvariantCulture, [ref]$parsed)) {
                [void]$chars.Add([char]$parsed)
                $Cursor.I += 3
                continue
            }
        }
        [void]$chars.Add([char]$c)
        $Cursor.I++
    }
    return [pscustomobject]@{ Kind = 'name'; Value = -join $chars }
}

function Read-PdfLiteralString {
    param($Data, $Cursor)
    if ($Data[$Cursor.I] -ne 40) { throw 'PDF 字符串无效' }
    $Cursor.I++
    $depth = 1
    $chars = New-Object System.Collections.Generic.List[char]
    while ($Cursor.I -lt $Data.Length -and $depth -gt 0) {
        $c = $Data[$Cursor.I]
        if ($c -eq 92) {
            $Cursor.I++
            if ($Cursor.I -ge $Data.Length) { break }
            $e = $Data[$Cursor.I]
            $Cursor.I++
            switch ($e) {
                110 { [void]$chars.Add([char]10) }
                114 { [void]$chars.Add([char]13) }
                116 { [void]$chars.Add([char]9) }
                98 { [void]$chars.Add([char]8) }
                102 { [void]$chars.Add([char]12) }
                40 { [void]$chars.Add([char]40) }
                41 { [void]$chars.Add([char]41) }
                92 { [void]$chars.Add([char]92) }
                default { [void]$chars.Add([char]$e) }
            }
            continue
        }
        if ($c -eq 40) { $depth++ }
        elseif ($c -eq 41) {
            $depth--
            if ($depth -eq 0) { $Cursor.I++; break }
        }
        [void]$chars.Add([char]$c)
        $Cursor.I++
    }
    return [pscustomobject]@{ Kind = 'string'; Value = -join $chars }
}

function Read-PdfHexString {
    param($Data, $Cursor)
    if ($Data[$Cursor.I] -ne 60) { throw 'PDF 十六进制字符串无效' }
    $Cursor.I++
    $hex = New-Object System.Text.StringBuilder
    while ($Cursor.I -lt $Data.Length -and $Data[$Cursor.I] -ne 62) {
        $c = $Data[$Cursor.I]
        if (($c -ge 48 -and $c -le 57) -or ($c -ge 65 -and $c -le 70) -or ($c -ge 97 -and $c -le 102)) {
            [void]$hex.Append([char]$c)
        }
        $Cursor.I++
    }
    if ($Cursor.I -lt $Data.Length -and $Data[$Cursor.I] -eq 62) { $Cursor.I++ }
    return [pscustomobject]@{ Kind = 'string'; Value = $hex.ToString() }
}

function Read-PdfArray {
    param($Data, $Cursor)
    if ($Data[$Cursor.I] -ne 91) { throw 'PDF 数组无效' }
    $Cursor.I++
    $items = New-Object System.Collections.Generic.List[object]
    while ($true) {
        Skip-PdfSpace $Data $Cursor
        if ($Cursor.I -ge $Data.Length) { throw 'PDF 数组没有结束' }
        if ($Data[$Cursor.I] -eq 93) { $Cursor.I++; break }
        [void]$items.Add((Read-PdfValue $Data $Cursor))
    }
    return [pscustomobject]@{ Kind = 'array'; Items = $items }
}

function Read-PdfDict {
    param($Data, $Cursor)
    Skip-PdfSpace $Data $Cursor
    if ($Data[$Cursor.I] -ne 60 -or ($Cursor.I + 1) -ge $Data.Length -or $Data[$Cursor.I + 1] -ne 60) {
        throw 'PDF 字典无效'
    }
    $start = [int]$Cursor.I
    $Cursor.I += 2
    $map = @{}
    while ($true) {
        Skip-PdfSpace $Data $Cursor
        if ($Cursor.I + 1 -lt $Data.Length -and $Data[$Cursor.I] -eq 62 -and $Data[$Cursor.I + 1] -eq 62) {
            $Cursor.I += 2
            break
        }
        $name = Read-PdfName $Data $Cursor
        $value = Read-PdfValue $Data $Cursor
        $map[$name.Value] = $value
    }
    $end = [int]$Cursor.I
    return [pscustomobject]@{ Kind = 'dict'; Map = $map; Start = $start; End = $end }
}

function Read-PdfValue {
    param($Data, $Cursor)
    Skip-PdfSpace $Data $Cursor
    if ($Cursor.I -ge $Data.Length) { throw 'PDF 意外结束' }
    $c = $Data[$Cursor.I]
    if ($c -eq 47) { return Read-PdfName $Data $Cursor }
    if ($c -eq 40) { return Read-PdfLiteralString $Data $Cursor }
    if ($c -eq 91) { return Read-PdfArray $Data $Cursor }
    if ($c -eq 60) {
        if (($Cursor.I + 1) -lt $Data.Length -and $Data[$Cursor.I + 1] -eq 60) { return Read-PdfDict $Data $Cursor }
        return Read-PdfHexString $Data $Cursor
    }
    if ($c -eq 43 -or $c -eq 45 -or $c -eq 46 -or ($c -ge 48 -and $c -le 57)) {
        $number = Read-PdfNumber $Data $Cursor
        $mark = [int]$Cursor.I
        Skip-PdfSpace $Data $Cursor
        if ($Cursor.I -lt $Data.Length -and (($Data[$Cursor.I] -ge 48 -and $Data[$Cursor.I] -le 57) -or $Data[$Cursor.I] -eq 43 -or $Data[$Cursor.I] -eq 45)) {
            $second = Read-PdfNumber $Data $Cursor
            Skip-PdfSpace $Data $Cursor
            if (Test-PdfKeyword $Data $Cursor 'R') {
                $Cursor.I += 1
                return [pscustomobject]@{ Kind = 'ref'; Obj = [int]$number.Value; Gen = [int]$second.Value }
            }
        }
        $Cursor.I = $mark
        return $number
    }
    if (Test-PdfKeyword $Data $Cursor 'true') { $Cursor.I += 4; return [pscustomobject]@{ Kind = 'bool'; Value = $true } }
    if (Test-PdfKeyword $Data $Cursor 'false') { $Cursor.I += 5; return [pscustomobject]@{ Kind = 'bool'; Value = $false } }
    if (Test-PdfKeyword $Data $Cursor 'null') { $Cursor.I += 4; return [pscustomobject]@{ Kind = 'null'; Value = $null } }
    throw 'PDF 内容无法识别'
}

function Read-PdfStreamBytes {
    param($Data, $Cursor, $Dict)
    Skip-PdfSpace $Data $Cursor
    if (-not (Test-PdfKeyword $Data $Cursor 'stream')) { return $null }
    $Cursor.I += 6
    if ($Cursor.I -lt $Data.Length -and $Data[$Cursor.I] -eq 13) { $Cursor.I++ }
    if ($Cursor.I -lt $Data.Length -and $Data[$Cursor.I] -eq 10) { $Cursor.I++ }
    $lengthNode = $Dict.Map['Length']
    if ($null -eq $lengthNode -or $lengthNode.Kind -ne 'number') { throw 'PDF 流没有长度' }
    $length = [int]$lengthNode.Value
    if ($length -lt 0 -or ($Cursor.I + $length) -gt $Data.Length) { throw 'PDF 流长度无效' }
    $bytes = New-Object byte[] $length
    [System.Array]::Copy($Data, $Cursor.I, $bytes, 0, $length)
    $Cursor.I += $length
    Skip-PdfSpace $Data $Cursor
    if (-not (Test-PdfKeyword $Data $Cursor 'endstream')) { throw 'PDF 流没有结束' }
    $Cursor.I += 9
    return $bytes
}

function Expand-PdfFlate {
    param([byte[]]$InputBytes)
    $attempts = New-Object System.Collections.Generic.List[object]
    if ($InputBytes.Length -gt 2 -and $InputBytes[0] -eq 0x78) {
        [void]$attempts.Add([pscustomobject]@{ Start = 2; Count = $InputBytes.Length - 6 })
        [void]$attempts.Add([pscustomobject]@{ Start = 2; Count = $InputBytes.Length - 2 })
    }
    [void]$attempts.Add([pscustomobject]@{ Start = 0; Count = $InputBytes.Length })
    foreach ($attempt in $attempts) {
        if ($attempt.Count -le 0) { continue }
        $memory = $null
        $deflate = $null
        $output = $null
        try {
            $memory = New-Object System.IO.MemoryStream
            $memory.Write($InputBytes, $attempt.Start, $attempt.Count)
            $memory.Position = 0
            $deflate = New-Object System.IO.Compression.DeflateStream($memory, [System.IO.Compression.CompressionMode]::Decompress)
            $output = New-Object System.IO.MemoryStream
            $deflate.CopyTo($output)
            return $output.ToArray()
        }
        catch {}
        finally {
            if ($deflate) { $deflate.Dispose() }
            if ($output) { $output.Dispose() }
            if ($memory) { $memory.Dispose() }
        }
    }
    throw '无法解压 PDF'
}

function Undo-PngPredictor {
    param([byte[]]$Data, [int]$Columns, [int]$Predictor)
    if ($Predictor -lt 10 -or $Columns -le 0) { return $Data }
    $rowLength = $Columns + 1
    if ($rowLength -le 1 -or ($Data.Length % $rowLength) -ne 0) { return $Data }
    $rows = [int]($Data.Length / $rowLength)
    $plain = New-Object byte[] ($rows * $Columns)
    $up = New-Object byte[] $Columns
    for ($row = 0; $row -lt $rows; $row++) {
        $filter = $Data[$row * $rowLength]
        for ($col = 0; $col -lt $Columns; $col++) {
            $value = [int]$Data[($row * $rowLength) + 1 + $col]
            $left = 0
            if ($col -gt 0) { $left = [int]$plain[($row * $Columns) + $col - 1] }
            $above = [int]$up[$col]
            $upperLeft = 0
            if ($col -gt 0) { $upperLeft = [int]$up[$col - 1] }
            $decoded = $value
            if ($filter -eq 1) { $decoded = ($value + $left) -band 255 }
            elseif ($filter -eq 2) { $decoded = ($value + $above) -band 255 }
            elseif ($filter -eq 3) { $decoded = ($value + [int][Math]::Floor(($left + $above) / 2)) -band 255 }
            elseif ($filter -eq 4) {
                $estimate = $left + $above - $upperLeft
                $pa = [Math]::Abs($estimate - $left)
                $pb = [Math]::Abs($estimate - $above)
                $pc = [Math]::Abs($estimate - $upperLeft)
                $base = $upperLeft
                if ($pa -le $pb -and $pa -le $pc) { $base = $left }
                elseif ($pb -le $pc) { $base = $above }
                $decoded = ($value + $base) -band 255
            }
            $plain[($row * $Columns) + $col] = [byte]$decoded
        }
        [System.Array]::Copy($plain, ($row * $Columns), $up, 0, $Columns)
    }
    return $plain
}

function Decode-PdfStream {
    param($Dict, [byte[]]$Raw)
    $bytes = $Raw
    $filter = $null
    if ($Dict.Map.ContainsKey('Filter')) { $filter = $Dict.Map['Filter'] }
    $names = New-Object System.Collections.Generic.List[string]
    if ($filter -and $filter.Kind -eq 'name') { [void]$names.Add([string]$filter.Value) }
    elseif ($filter -and $filter.Kind -eq 'array') {
        foreach ($item in $filter.Items) {
            if ($item.Kind -eq 'name') { [void]$names.Add([string]$item.Value) }
        }
    }
    foreach ($name in $names) {
        if ($name -eq 'FlateDecode') { $bytes = Expand-PdfFlate $bytes }
        else { throw ('暂不能处理 PDF 的 ' + $name + ' 压缩') }
    }
    if ($Dict.Map.ContainsKey('DecodeParms') -and $Dict.Map['DecodeParms'].Kind -eq 'dict') {
        $parms = $Dict.Map['DecodeParms'].Map
        $predictor = 1
        $columns = 1
        if ($parms.ContainsKey('Predictor') -and $parms['Predictor'].Kind -eq 'number') { $predictor = [int]$parms['Predictor'].Value }
        if ($parms.ContainsKey('Columns') -and $parms['Columns'].Kind -eq 'number') { $columns = [int]$parms['Columns'].Value }
        if ($predictor -ge 10) { $bytes = Undo-PngPredictor $bytes $columns $predictor }
    }
    return $bytes
}

function Find-LastPdfMarker {
    param([byte[]]$Data, [string]$Marker)
    $needle = [System.Text.Encoding]::ASCII.GetBytes($Marker)
    $from = [Math]::Max(0, $Data.Length - 8192)
    for ($i = $Data.Length - $needle.Length; $i -ge $from; $i--) {
        $match = $true
        for ($j = 0; $j -lt $needle.Length; $j++) {
            if ($Data[$i + $j] -ne $needle[$j]) { $match = $false; break }
        }
        if ($match) { return $i }
    }
    return -1
}

function Get-PdfStartXref {
    param([byte[]]$Data)
    $at = Find-LastPdfMarker $Data 'startxref'
    if ($at -lt 0) { throw '这不是可转动的 PDF' }
    $cursor = New-PdfCursor ($at + 9)
    $number = Read-PdfNumber $Data $cursor
    return [int]$number.Value
}

function Read-ClassicXref {
    param($Data, $Cursor)
    $entries = @{}
    $line = Read-PdfLine $Data $Cursor
    if ($line.Trim() -ne 'xref') { throw 'PDF 交叉引用无效' }
    while ($true) {
        $mark = [int]$Cursor.I
        $line = Read-PdfLine $Data $Cursor
        $trim = $line.Trim()
        if ($trim -eq 'trailer' -or $trim.StartsWith('trailer')) {
            if ($trim -ne 'trailer') { $Cursor.I = $mark }
            break
        }
        if (-not $trim) { continue }
        $parts = $trim -split '\s+'
        if ($parts.Count -lt 2) { throw 'PDF 交叉引用分段无效' }
        $start = [int]$parts[0]
        $count = [int]$parts[1]
        for ($n = 0; $n -lt $count; $n++) {
            if (($Cursor.I + 20) -gt $Data.Length) { throw 'PDF 交叉引用不完整' }
            $row = [System.Text.Encoding]::ASCII.GetString($Data, $Cursor.I, 20)
            $Cursor.I += 20
            $entries[$start + $n] = [pscustomobject]@{
                Offset   = [int]$row.Substring(0, 10)
                Gen      = [int]$row.Substring(11, 5)
                Used     = ($row.Substring(17, 1) -eq 'n')
                InStream = $false
                StreamObj = 0
                Index    = 0
            }
        }
    }
    $trailer = Read-PdfDict $Data $Cursor
    return [pscustomobject]@{ Entries = $entries; Trailer = $trailer }
}

function Read-XrefStreamEntries {
    param([byte[]]$Bytes, $Dict)
    $widths = @(1, 3, 1)
    if ($Dict.Map.ContainsKey('W') -and $Dict.Map['W'].Kind -eq 'array') {
        $widths = @()
        foreach ($item in $Dict.Map['W'].Items) { $widths += [int]$item.Value }
    }
    $size = 0
    if ($Dict.Map.ContainsKey('Size')) { $size = [int]$Dict.Map['Size'].Value }
    $ranges = New-Object System.Collections.Generic.List[object]
    if ($Dict.Map.ContainsKey('Index') -and $Dict.Map['Index'].Kind -eq 'array') {
        $nums = @($Dict.Map['Index'].Items | ForEach-Object { [int]$_.Value })
        for ($i = 0; $i -lt $nums.Count; $i += 2) {
            [void]$ranges.Add([pscustomobject]@{ Start = $nums[$i]; Count = $nums[$i + 1] })
        }
    }
    else {
        [void]$ranges.Add([pscustomobject]@{ Start = 0; Count = $size })
    }
    $entries = @{}
    $pos = 0
    foreach ($range in $ranges) {
        for ($n = 0; $n -lt $range.Count; $n++) {
            $fields = @(0, 0, 0)
            for ($f = 0; $f -lt $widths.Count; $f++) {
                $width = [int]$widths[$f]
                $value = 0
                for ($b = 0; $b -lt $width; $b++) {
                    if ($pos -ge $Bytes.Length) { throw 'PDF 交叉引用流不完整' }
                    $value = ($value -shl 8) + [int]$Bytes[$pos]
                    $pos++
                }
                if ($width -eq 0) {
                    if ($f -eq 0) { $value = 1 }
                }
                $fields[$f] = $value
            }
            $type = [int]$fields[0]
            $obj = [int]($range.Start + $n)
            if ($type -eq 1) {
                $entries[$obj] = [pscustomobject]@{ Offset = [int]$fields[1]; Gen = [int]$fields[2]; Used = $true; InStream = $false; StreamObj = 0; Index = 0 }
            }
            elseif ($type -eq 2) {
                $entries[$obj] = [pscustomobject]@{ Offset = 0; Gen = 0; Used = $true; InStream = $true; StreamObj = [int]$fields[1]; Index = [int]$fields[2] }
            }
        }
    }
    return $entries
}

function Read-IndirectObject {
    param($Data, [int]$Offset)
    $cursor = New-PdfCursor $Offset
    $number = Read-PdfNumber $Data $cursor
    $generation = Read-PdfNumber $Data $cursor
    Skip-PdfSpace $Data $cursor
    if (-not (Test-PdfKeyword $Data $cursor 'obj')) { throw 'PDF 对象无效' }
    $cursor.I += 3
    $value = Read-PdfValue $Data $cursor
    $stream = $null
    if ($value.Kind -eq 'dict') { $stream = Read-PdfStreamBytes $Data $cursor $value }
    return [pscustomobject]@{
        Number = [int]$number.Value
        Gen    = [int]$generation.Value
        Value  = $value
        Stream = $stream
    }
}

function Get-PdfXrefMap {
    param([byte[]]$Data)
    $start = Get-PdfStartXref $Data
    $seen = @{}
    $map = @{}
    $trailer = $null
    while ($start -gt 0 -and -not $seen.ContainsKey([string]$start)) {
        $seen[[string]$start] = $true
        $cursor = New-PdfCursor $start
        Skip-PdfSpace $Data $cursor
        $section = $null
        if (Test-PdfKeyword $Data $cursor 'xref') {
            $section = Read-ClassicXref $Data $cursor
        }
        else {
            $obj = Read-IndirectObject $Data $start
            if ($obj.Value.Kind -ne 'dict' -or $null -eq $obj.Stream) { throw 'PDF 交叉引用无效' }
            $decoded = Decode-PdfStream $obj.Value $obj.Stream
            $entries = Read-XrefStreamEntries $decoded $obj.Value
            $section = [pscustomobject]@{ Entries = $entries; Trailer = $obj.Value }
        }
        if ($null -eq $trailer) { $trailer = $section.Trailer }
        foreach ($key in @($section.Entries.Keys)) {
            if (-not $map.ContainsKey([int]$key)) { $map[[int]$key] = $section.Entries[$key] }
        }
        $prev = 0
        if ($section.Trailer.Map.ContainsKey('Prev') -and $section.Trailer.Map['Prev'].Kind -eq 'number') {
            $prev = [int]$section.Trailer.Map['Prev'].Value
        }
        if ($prev -le 0) { break }
        $start = $prev
    }
    if ($null -eq $trailer) { throw 'PDF 没有目录' }
    return [pscustomobject]@{ Map = $map; Trailer = $trailer }
}

$script:PdfStreamCache = @{}

function Resolve-PdfObject {
    param($Data, $Map, $Node)
    if ($null -eq $Node) { return $null }
    if ($Node.Kind -ne 'ref') { return $Node }
    $key = [int]$Node.Obj
    if (-not $Map.ContainsKey($key)) { throw 'PDF 缺少对象' }
    $entry = $Map[$key]
    if (-not $entry.Used) { return $null }
    if ($entry.InStream) {
        $cacheKey = [string]$entry.StreamObj
        if (-not $script:PdfStreamCache.ContainsKey($cacheKey)) {
            $holder = Read-IndirectObject $Data $Map[[int]$entry.StreamObj].Offset
            $decoded = Decode-PdfStream $holder.Value $holder.Stream
            $script:PdfStreamCache[$cacheKey] = Split-PdfObjectStream $decoded $holder.Value
        }
        $pieces = $script:PdfStreamCache[$cacheKey]
        return $pieces[[int]$entry.Index]
    }
    $loaded = Read-IndirectObject $Data $entry.Offset
    return [pscustomobject]@{ Value = $loaded.Value; BodyStart = $loaded.Value.Start; BodyEnd = $loaded.Value.End; Gen = $loaded.Gen }
}

function Split-PdfObjectStream {
    param([byte[]]$Bytes, $Dict)
    $count = [int]$Dict.Map['N'].Value
    $first = [int]$Dict.Map['First'].Value
    $header = $script:PdfLatin1.GetString($Bytes, 0, $first)
    $nums = @($header.Trim() -split '\s+' | Where-Object { $_ })
    $pieces = New-Object object[] $count
    for ($n = 0; $n -lt $count; $n++) {
        $offset = $first + [int]$nums[($n * 2) + 1]
        $end = $Bytes.Length
        if ($n + 1 -lt $count) { $end = $first + [int]$nums[(($n + 1) * 2) + 1] }
        $slice = New-Object byte[] ($end - $offset)
        [System.Array]::Copy($Bytes, $offset, $slice, 0, $slice.Length)
        $cursor = New-PdfCursor 0
        $value = Read-PdfValue $slice $cursor
        $pieces[$n] = [pscustomobject]@{ Value = $value; BodyStart = 0; BodyEnd = $value.End; Gen = 0; Inline = $slice }
    }
    return $pieces
}

function Get-DictNode {
    param($DictNode, [string]$Name)
    if ($null -eq $DictNode -or $DictNode.Kind -ne 'dict') { return $null }
    if ($DictNode.Map.ContainsKey($Name)) { return $DictNode.Map[$Name] }
    return $null
}

function Get-PdfBox {
    param($Node)
    if ($null -eq $Node -or $Node.Kind -ne 'array' -or $Node.Items.Count -lt 4) { return $null }
    $x1 = [double]$Node.Items[0].Value
    $y1 = [double]$Node.Items[1].Value
    $x2 = [double]$Node.Items[2].Value
    $y2 = [double]$Node.Items[3].Value
    return [pscustomobject]@{ W = [Math]::Abs($x2 - $x1); H = [Math]::Abs($y2 - $y1) }
}

function Get-DisplayedPageSize {
    param([double]$Width, [double]$Height, [int]$Rotate)
    $turn = (($Rotate % 360) + 360) % 360
    if ($turn -eq 90 -or $turn -eq 270) {
        return [pscustomobject]@{ W = $Height; H = $Width }
    }
    return [pscustomobject]@{ W = $Width; H = $Height }
}

function Test-LandscapeSize {
    param([double]$Width, [double]$Height)
    return ($Width -gt ($Height + 1))
}

function Get-PdfPageRecords {
    param([byte[]]$Data)
    $script:PdfStreamCache = @{}
    $xref = Get-PdfXrefMap $Data
    if ($xref.Trailer.Map.ContainsKey('Encrypt')) { throw 'PDF 已加密，不能转动页面' }
    $rootRef = Get-DictNode $xref.Trailer 'Root'
    $rootResolved = Resolve-PdfObject $Data $xref.Map $rootRef
    $pagesRef = Get-DictNode $rootResolved.Value 'Pages'
    $records = New-Object System.Collections.Generic.List[object]
    Add-PdfPageNode $Data $xref.Map $pagesRef $null 0 $records
    return $records
}

function Add-PdfPageNode {
    param($Data, $Map, $Node, $Inherited, [int]$ObjectNumber, $Records)
    $resolved = Resolve-PdfObject $Data $Map $Node
    $dict = $resolved.Value
    if ($Node.Kind -eq 'ref') { $ObjectNumber = [int]$Node.Obj }
    $boxNode = Get-DictNode $dict 'MediaBox'
    $box = Get-PdfBox $boxNode
    if ($null -eq $box -and $Inherited) { $box = $Inherited.Box }
    $rotateNode = Get-DictNode $dict 'Rotate'
    $rotate = $null
    if ($rotateNode -and $rotateNode.Kind -eq 'number') { $rotate = [int]$rotateNode.Value }
    if ($null -eq $rotate -and $Inherited) { $rotate = [int]$Inherited.Rotate }
    if ($null -eq $rotate) { $rotate = 0 }
    $typeNode = Get-DictNode $dict 'Type'
    $typeName = ''
    if ($typeNode -and $typeNode.Kind -eq 'name') { $typeName = [string]$typeNode.Value }
    $kids = Get-DictNode $dict 'Kids'
    if ($typeName -eq 'Pages' -or ($null -ne $kids -and $typeName -ne 'Page')) {
        $passed = [pscustomobject]@{ Box = $box; Rotate = $rotate }
        if ($kids -and $kids.Kind -eq 'array') {
            foreach ($kid in $kids.Items) { Add-PdfPageNode $Data $Map $kid $passed 0 $Records }
        }
        return
    }
    if ($null -eq $box) { throw 'PDF 页面没有尺寸' }
    $shown = Get-DisplayedPageSize $box.W $box.H $rotate
    $body = $null
    if ($resolved.Inline) {
        $body = $resolved.Inline
    }
    elseif ($dict.Kind -eq 'dict') {
        $len = [int]$dict.End - [int]$dict.Start
        $body = New-Object byte[] $len
        [System.Array]::Copy($Data, [int]$dict.Start, $body, 0, $len)
    }
    [void]$Records.Add([pscustomobject]@{
        Index     = $Records.Count
        Object    = $ObjectNumber
        Gen       = [int]$resolved.Gen
        Width     = [double]$box.W
        Height    = [double]$box.H
        Rotate    = [int]$rotate
        Landscape = (Test-LandscapeSize $shown.W $shown.H)
        Body      = $body
    })
}

function Set-RotateInDictionary {
    param([byte[]]$Body, [int]$Rotate)
    $text = $script:PdfLatin1.GetString($Body)
    $chars = $text.ToCharArray()
    $depth = 0
    $i = 0
    $replaced = $false
    $insertAt = -1
    while ($i -lt $chars.Length) {
        $ch = $chars[$i]
        if ($ch -eq '(') {
            $i++
            $nest = 1
            while ($i -lt $chars.Length -and $nest -gt 0) {
                if ($chars[$i] -eq '\') { $i += 2; continue }
                if ($chars[$i] -eq '(') { $nest++ }
                elseif ($chars[$i] -eq ')') { $nest-- }
                $i++
            }
            continue
        }
        if ($ch -eq '<' -and ($i + 1) -lt $chars.Length -and $chars[$i + 1] -eq '<') {
            $depth++
            $i += 2
            continue
        }
        if ($ch -eq '>' -and ($i + 1) -lt $chars.Length -and $chars[$i + 1] -eq '>') {
            if ($depth -eq 1) { $insertAt = $i }
            $depth--
            $i += 2
            continue
        }
        if ($ch -eq '/' -and $depth -eq 1) {
            $name = '/Rotate'
            $ok = ($i + $name.Length) -le $chars.Length
            if ($ok) {
                for ($k = 0; $k -lt $name.Length; $k++) {
                    if ($chars[$i + $k] -ne $name[$k]) { $ok = $false; break }
                }
            }
            if ($ok) {
                $after = $i + $name.Length
                if ($after -lt $chars.Length) {
                    $n = $chars[$after]
                    $delim = ($n -eq ' ' -or $n -eq "`n" -or $n -eq "`r" -or $n -eq "`t" -or $n -eq '/')
                    if (-not $delim) { $ok = $false }
                }
            }
            if ($ok) {
                $j = $i + $name.Length
                while ($j -lt $chars.Length -and ($chars[$j] -eq ' ' -or $chars[$j] -eq "`n" -or $chars[$j] -eq "`r" -or $chars[$j] -eq "`t")) { $j++ }
                $numStart = $j
                if ($j -lt $chars.Length -and ($chars[$j] -eq '+' -or $chars[$j] -eq '-')) { $j++ }
                while ($j -lt $chars.Length -and [char]::IsDigit($chars[$j])) { $j++ }
                if ($j -gt $numStart) {
                    $text = $text.Substring(0, $numStart) + [string]$Rotate + $text.Substring($j)
                    $replaced = $true
                    break
                }
            }
        }
        $i++
    }
    if (-not $replaced) {
        if ($insertAt -lt 0) { throw 'PDF 页面字典无效' }
        $text = $text.Substring(0, $insertAt) + '/Rotate ' + [string]$Rotate + ' ' + $text.Substring($insertAt)
    }
    return $script:PdfLatin1.GetBytes($text)
}

function Add-AsciiBytes {
    param($Stream, [string]$Text)
    $bytes = [System.Text.Encoding]::ASCII.GetBytes($Text)
    $Stream.Write($bytes, 0, $bytes.Length)
}

function New-PdfWithRotations {
    param([byte[]]$Data, $Changes, $Trailer)
    if ($Changes.Count -eq 0) {
        return [pscustomobject]@{ Bytes = $Data; Count = 0 }
    }
    $memory = New-Object System.IO.MemoryStream
    $memory.Write($Data, 0, $Data.Length)
    if ($Data.Length -eq 0 -or $Data[$Data.Length - 1] -ne 10) { Add-AsciiBytes $memory "`n" }
    $positions = @{}
    foreach ($change in $Changes) {
        $positions[[int]$change.Object] = [int]$memory.Position
        Add-AsciiBytes $memory (([string]$change.Object) + ' ' + ([string]$change.Gen) + " obj`n")
        $memory.Write($change.Body, 0, $change.Body.Length)
        Add-AsciiBytes $memory "`nendobj`n"
    }
    $xrefAt = [int]$memory.Position
    Add-AsciiBytes $memory "xref`n"
    Add-AsciiBytes $memory "0 1`n"
    Add-AsciiBytes $memory "0000000000 65535 f `n"
    $ordered = @($Changes | Sort-Object { [int]$_.Object })
    $group = New-Object System.Collections.Generic.List[object]
    function Write-XrefGroup {
        param($Items)
        if ($Items.Count -eq 0) { return }
        $first = [int]$Items[0].Object
        Add-AsciiBytes $memory (($first.ToString()) + ' ' + ($Items.Count.ToString()) + "`n")
        foreach ($item in $Items) {
            $line = ('{0:D10} {1:D5} n ' -f [int]$positions[[int]$item.Object], [int]$item.Gen) + "`n"
            Add-AsciiBytes $memory $line
        }
    }
    foreach ($change in $ordered) {
        if ($group.Count -gt 0 -and ([int]$change.Object -ne ([int]$group[$group.Count - 1].Object + 1))) {
            Write-XrefGroup $group
            $group = New-Object System.Collections.Generic.List[object]
        }
        [void]$group.Add($change)
    }
    Write-XrefGroup $group
    $root = Get-DictNode $Trailer 'Root'
    $size = 0
    if ($Trailer.Map.ContainsKey('Size')) { $size = [int]$Trailer.Map['Size'].Value }
    foreach ($change in $Changes) { if (([int]$change.Object + 1) -gt $size) { $size = [int]$change.Object + 1 } }
    $prev = Get-PdfStartXref $Data
    Add-AsciiBytes $memory "trailer`n"
    Add-AsciiBytes $memory ("<< /Size $size /Root " + $root.Obj + ' ' + $root.Gen + " R /Prev $prev >>`n")
    Add-AsciiBytes $memory "startxref`n"
    Add-AsciiBytes $memory ($xrefAt.ToString() + "`n%%EOF`n")
    return [pscustomobject]@{ Bytes = $memory.ToArray(); Count = $Changes.Count }
}

function Get-PortraitDelta {
    param([int]$Rotate, [double]$Width, [double]$Height, [int]$Preferred)
    $shown = Get-DisplayedPageSize $Width $Height $Rotate
    if (-not (Test-LandscapeSize $shown.W $shown.H)) { return 0 }
    foreach ($delta in @($Preferred, 90, 270, 180)) {
        $next = (($Rotate + $delta) % 360 + 360) % 360
        $after = Get-DisplayedPageSize $Width $Height $next
        if (-not (Test-LandscapeSize $after.W $after.H)) { return (($delta % 360) + 360) % 360 }
    }
    return 90
}

function Update-PdfPortraitBytes {
    param([byte[]]$Data, [int]$Delta)
    $pages = @(Get-PdfPageRecords $Data)
    $xref = Get-PdfXrefMap $Data
    $changes = New-Object System.Collections.Generic.List[object]
    $notes = New-Object System.Collections.Generic.List[object]
    if ($Delta -eq 0) {
        return [pscustomobject]@{ Bytes = $Data; Notes = @() }
    }
    foreach ($page in $pages) {
        if (-not $page.Landscape) { continue }
        if ($null -eq $page.Body) { throw 'PDF 页面对象无法改写' }
        $applied = Get-PortraitDelta $page.Rotate $page.Width $page.Height $Delta
        if ($applied -eq 0) { continue }
        $target = (($page.Rotate + $applied) % 360 + 360) % 360
        $body = Set-RotateInDictionary $page.Body $target
        [void]$changes.Add([pscustomobject]@{
            Object = [int]$page.Object
            Gen    = [int]$page.Gen
            Body   = $body
        })
        [void]$notes.Add([pscustomobject]@{
            Kind       = 'pdf'
            Page       = [int]$page.Index
            Object     = [int]$page.Object
            FromRotate = [int]$page.Rotate
            ToRotate   = [int]$target
            Delta      = [int]$applied
        })
    }
    if ($changes.Count -eq 0) {
        return [pscustomobject]@{ Bytes = $Data; Notes = @() }
    }
    $updated = New-PdfWithRotations $Data $changes $xref.Trailer
    return [pscustomobject]@{ Bytes = $updated.Bytes; Notes = @($notes.ToArray()) }
}

function Set-PdfAbsoluteRotations {
    param([byte[]]$Data, $Notes)
    $pages = @(Get-PdfPageRecords $Data)
    $byObject = @{}
    foreach ($page in $pages) { $byObject[[int]$page.Object] = $page }
    $xref = Get-PdfXrefMap $Data
    $changes = New-Object System.Collections.Generic.List[object]
    foreach ($note in @($Notes)) {
        if ([string]$note.Kind -ne 'pdf') { continue }
        $obj = [int]$note.Object
        if (-not $byObject.ContainsKey($obj)) { continue }
        $page = $byObject[$obj]
        $target = [int]$note.FromRotate
        if ([int]$page.Rotate -eq $target) { continue }
        $body = Set-RotateInDictionary $page.Body $target
        [void]$changes.Add([pscustomobject]@{ Object = $obj; Gen = [int]$page.Gen; Body = $body })
    }
    if ($changes.Count -eq 0) { return $Data }
    return (New-PdfWithRotations $Data $changes $xref.Trailer).Bytes
}

function Get-JpegPixelSize {
    param([byte[]]$Data)
    if ($Data.Length -lt 4 -or $Data[0] -ne 0xFF -or $Data[1] -ne 0xD8) { return $null }
    $i = 2
    while (($i + 8) -lt $Data.Length) {
        if ($Data[$i] -ne 0xFF) { $i++; continue }
        while ($i -lt $Data.Length -and $Data[$i] -eq 0xFF) { $i++ }
        if ($i -ge $Data.Length) { break }
        $marker = $Data[$i]
        $i++
        if ($marker -eq 0xD9 -or $marker -eq 0xDA) { break }
        if ($marker -eq 0x01 -or ($marker -ge 0xD0 -and $marker -le 0xD7)) { continue }
        if (($i + 1) -ge $Data.Length) { break }
        $length = ([int]$Data[$i] -shl 8) + [int]$Data[$i + 1]
        $sof = (($marker -ge 0xC0 -and $marker -le 0xCF) -and $marker -ne 0xC4 -and $marker -ne 0xC8 -and $marker -ne 0xCC)
        if ($sof) {
            $height = ([int]$Data[$i + 3] -shl 8) + [int]$Data[$i + 4]
            $width = ([int]$Data[$i + 5] -shl 8) + [int]$Data[$i + 6]
            return [pscustomobject]@{ W = $width; H = $height }
        }
        if ($length -lt 2) { break }
        $i += $length
    }
    return $null
}

function Get-PngPixelSize {
    param([byte[]]$Data)
    if ($Data.Length -lt 24 -or $Data[0] -ne 137) { return $null }
    $width = ([int]$Data[16] -shl 24) -bor ([int]$Data[17] -shl 16) -bor ([int]$Data[18] -shl 8) -bor [int]$Data[19]
    $height = ([int]$Data[20] -shl 24) -bor ([int]$Data[21] -shl 16) -bor ([int]$Data[22] -shl 8) -bor [int]$Data[23]
    return [pscustomobject]@{ W = $width; H = $height }
}

function Read-TiffUInt16 {
    param([byte[]]$Data, [int]$Offset, [bool]$Little)
    if ($Little) { return [int]$Data[$Offset] + ([int]$Data[$Offset + 1] -shl 8) }
    return ([int]$Data[$Offset] -shl 8) + [int]$Data[$Offset + 1]
}

function Read-TiffUInt32 {
    param([byte[]]$Data, [int]$Offset, [bool]$Little)
    if ($Little) {
        return [int]$Data[$Offset] + ([int]$Data[$Offset + 1] -shl 8) + ([int]$Data[$Offset + 2] -shl 16) + ([int]$Data[$Offset + 3] -shl 24)
    }
    return ([int]$Data[$Offset] -shl 24) + ([int]$Data[$Offset + 1] -shl 16) + ([int]$Data[$Offset + 2] -shl 8) + [int]$Data[$Offset + 3]
}

function Get-TiffPageSizes {
    param([byte[]]$Data)
    if ($Data.Length -lt 8) { return @() }
    $little = ($Data[0] -eq 73 -and $Data[1] -eq 73)
    $big = ($Data[0] -eq 77 -and $Data[1] -eq 77)
    if (-not $little -and -not $big) { return @() }
    $ifd = Read-TiffUInt32 $Data 4 $little
    $pages = New-Object System.Collections.Generic.List[object]
    $guard = 0
    while ($ifd -gt 0 -and ($ifd + 2) -lt $Data.Length -and $guard -lt 1000) {
        $guard++
        $count = Read-TiffUInt16 $Data $ifd $little
        $width = 0
        $height = 0
        $orientation = 1
        for ($n = 0; $n -lt $count; $n++) {
            $entry = $ifd + 2 + ($n * 12)
            if (($entry + 12) -gt $Data.Length) { break }
            $tag = Read-TiffUInt16 $Data $entry $little
            $type = Read-TiffUInt16 $Data ($entry + 2) $little
            $value = 0
            if ($type -eq 3) { $value = Read-TiffUInt16 $Data ($entry + 8) $little }
            elseif ($type -eq 4) { $value = Read-TiffUInt32 $Data ($entry + 8) $little }
            if ($tag -eq 256) { $width = $value }
            elseif ($tag -eq 257) { $height = $value }
            elseif ($tag -eq 274) { $orientation = $value }
        }
        $shownW = $width
        $shownH = $height
        if ($orientation -ge 5 -and $orientation -le 8) {
            $shownW = $height
            $shownH = $width
        }
        [void]$pages.Add([pscustomobject]@{
            Index     = $pages.Count
            Landscape = (Test-LandscapeSize $shownW $shownH)
            Width     = $shownW
            Height    = $shownH
        })
        $nextAt = $ifd + 2 + ($count * 12)
        if (($nextAt + 4) -gt $Data.Length) { break }
        $ifd = Read-TiffUInt32 $Data $nextAt $little
    }
    return @($pages.ToArray())
}

function Get-DocumentPageInfo {
    param([string]$Path)
    $ext = [System.IO.Path]::GetExtension($Path).ToLowerInvariant()
    $data = [System.IO.File]::ReadAllBytes($Path)
    if ($ext -eq '.pdf') {
        $records = @(Get-PdfPageRecords $data)
        $list = New-Object System.Collections.Generic.List[object]
        foreach ($record in $records) {
            [void]$list.Add([pscustomobject]@{
                Index     = [int]$record.Index
                Landscape = [bool]$record.Landscape
                Width     = [double]$record.Width
                Height    = [double]$record.Height
                Rotate    = [int]$record.Rotate
            })
        }
        return @($list.ToArray())
    }
    if ($ext -eq '.jpg' -or $ext -eq '.jpeg') {
        $size = Get-JpegPixelSize $data
        if ($null -eq $size) { return @() }
        return @([pscustomobject]@{ Index = 0; Landscape = (Test-LandscapeSize $size.W $size.H); Width = $size.W; Height = $size.H; Rotate = 0 })
    }
    if ($ext -eq '.png') {
        $size = Get-PngPixelSize $data
        if ($null -eq $size) { return @() }
        return @([pscustomobject]@{ Index = 0; Landscape = (Test-LandscapeSize $size.W $size.H); Width = $size.W; Height = $size.H; Rotate = 0 })
    }
    if ($ext -eq '.tif' -or $ext -eq '.tiff') { return @(Get-TiffPageSizes $data) }
    if ($ext -eq '.bmp' -and $data.Length -gt 26) {
        $width = [Math]::Abs([BitConverter]::ToInt32($data, 18))
        $height = [Math]::Abs([BitConverter]::ToInt32($data, 22))
        return @([pscustomobject]@{ Index = 0; Landscape = (Test-LandscapeSize $width $height); Width = $width; Height = $height; Rotate = 0 })
    }
    return @()
}

function Get-LandscapePageCount {
    param([string]$Path)
    $count = 0
    foreach ($page in @(Get-DocumentPageInfo $Path)) {
        if ($page.Landscape) { $count++ }
    }
    return $count
}

function Select-TurnFromScores {
    param([int]$Score0, [int]$Score90, [int]$Score270)
    $best = $Score0
    $delta = 0
    if ($Score90 -gt $best) { $best = $Score90; $delta = 90 }
    if ($Score270 -gt $best) { $best = $Score270; $delta = 270 }
    if ($delta -eq 0) {
        if ($Score0 -ge 8) { return 0 }
        return 90
    }
    if ($Score0 -ge 8 -and ($Score0 + 4) -ge $best) { return 0 }
    return $delta
}

function Get-UprightTextScore {
    param($Words)
    $list = @($Words | Where-Object { $null -ne $_ })
    if ($list.Count -eq 0) { return 0 }
    $chars = 0
    $wide = 0
    foreach ($word in $list) {
        $text = [string]$word.Text
        if ($text) { $chars += $text.Length }
        if (([double]$word.W + 0.5) -ge [double]$word.H) { $wide++ }
    }
    $ordered = @($list | Sort-Object { [double]$_.Y })
    $current = -100000.0
    $inLine = 0
    $longLines = 0
    foreach ($word in $ordered) {
        $y = [double]$word.Y
        if ([Math]::Abs($y - $current) -le ([Math]::Max(8.0, [double]$word.H * 0.6))) { $inLine++ }
        else {
            if ($inLine -ge 2) { $longLines++ }
            $inLine = 1
            $current = $y
        }
    }
    if ($inLine -ge 2) { $longLines++ }
    return ($chars + $wide + (4 * $longLines))
}

function Get-InverseDelta {
    param([int]$Delta)
    $turn = (($Delta % 360) + 360) % 360
    if ($turn -eq 0) { return 0 }
    return (360 - $turn)
}

function Write-PdfBytesAtomic {
    param([string]$Path, [byte[]]$Bytes)
    $temp = $Path + '.turn.tmp'
    [System.IO.File]::WriteAllBytes($temp, $Bytes)
    try {
        [System.IO.File]::Replace($temp, $Path, $null)
    }
    catch {
        [System.IO.File]::Copy($temp, $Path, $true)
        Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
    }
}

function Set-PdfFilePortrait {
    param([string]$Path, [int]$Delta)
    $data = [System.IO.File]::ReadAllBytes($Path)
    $updated = Update-PdfPortraitBytes $data $Delta
    if (@($updated.Notes).Count -eq 0) { return @() }
    Write-PdfBytesAtomic $Path $updated.Bytes
    return @($updated.Notes)
}

function Restore-PdfFileRotations {
    param([string]$Path, $Notes)
    $data = [System.IO.File]::ReadAllBytes($Path)
    $bytes = Set-PdfAbsoluteRotations $data $Notes
    if ($bytes.Length -eq $data.Length) {
        $same = $true
        for ($i = 0; $i -lt $data.Length; $i++) {
            if ($data[$i] -ne $bytes[$i]) { $same = $false; break }
        }
        if ($same) { return }
    }
    Write-PdfBytesAtomic $Path $bytes
}

function Get-DrawingRotateFlip {
    param([int]$Delta)
    $turn = (($Delta % 360) + 360) % 360
    if ($turn -eq 90) { return [System.Drawing.RotateFlipType]::Rotate90FlipNone }
    if ($turn -eq 180) { return [System.Drawing.RotateFlipType]::Rotate180FlipNone }
    if ($turn -eq 270) { return [System.Drawing.RotateFlipType]::Rotate270FlipNone }
    return $null
}

function Save-JpegTurn {
    param($Image, [string]$Temp, [int]$Delta)
    $turn = (($Delta % 360) + 360) % 360
    $value = $null
    if ($turn -eq 90) { $value = [System.Drawing.Imaging.EncoderValue]::TransformRotate90 }
    elseif ($turn -eq 180) { $value = [System.Drawing.Imaging.EncoderValue]::TransformRotate180 }
    elseif ($turn -eq 270) { $value = [System.Drawing.Imaging.EncoderValue]::TransformRotate270 }
    else { return $false }
    $codec = $null
    foreach ($item in [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders()) {
        if ($item.MimeType -eq 'image/jpeg') { $codec = $item; break }
    }
    if ($null -eq $codec) { return $false }
    $encoder = [System.Drawing.Imaging.Encoder]::Transformation
    $parameter = New-Object System.Drawing.Imaging.EncoderParameter($encoder, [int]$value)
    $parameters = New-Object System.Drawing.Imaging.EncoderParameters(1)
    $parameters.Param[0] = $parameter
    $Image.Save($Temp, $codec, $parameters)
    return $true
}

function Set-RasterFilePortrait {
    param([string]$Path, [int]$Delta)
    if ($Delta -eq 0) { return @() }
    Add-Type -AssemblyName System.Drawing
    $ext = [System.IO.Path]::GetExtension($Path).ToLowerInvariant()
    $flip = Get-DrawingRotateFlip $Delta
    if ($null -eq $flip) { return @() }
    $stream = $null
    $image = $null
    try {
        $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        $image = [System.Drawing.Image]::FromStream($stream, $false, $false)
        $temp = $Path + '.turn.tmp'
        $notes = New-Object System.Collections.Generic.List[object]
        if ($ext -eq '.jpg' -or $ext -eq '.jpeg') {
            $size = Get-JpegPixelSize ([System.IO.File]::ReadAllBytes($Path))
            if ($null -eq $size -or -not (Test-LandscapeSize $size.W $size.H)) { return @() }
            if (-not (Save-JpegTurn $image $temp $Delta)) {
                $copy = New-Object System.Drawing.Bitmap $image
                $copy.RotateFlip($flip)
                $copy.Save($temp, [System.Drawing.Imaging.ImageFormat]::Jpeg)
                $copy.Dispose()
            }
            [void]$notes.Add([pscustomobject]@{ Kind = 'image'; Page = 0; Delta = $Delta })
        }
        elseif ($ext -eq '.png' -or $ext -eq '.bmp') {
            if (-not (Test-LandscapeSize $image.Width $image.Height)) { return @() }
            $copy = New-Object System.Drawing.Bitmap $image
            $copy.RotateFlip($flip)
            $format = [System.Drawing.Imaging.ImageFormat]::Png
            if ($ext -eq '.bmp') { $format = [System.Drawing.Imaging.ImageFormat]::Bmp }
            $copy.Save($temp, $format)
            $copy.Dispose()
            [void]$notes.Add([pscustomobject]@{ Kind = 'image'; Page = 0; Delta = $Delta })
        }
        elseif ($ext -eq '.tif' -or $ext -eq '.tiff') {
            $dimension = [System.Drawing.Imaging.FrameDimension]::Page
            $count = $image.GetFrameCount($dimension)
            $frames = New-Object System.Collections.Generic.List[object]
            for ($page = 0; $page -lt $count; $page++) {
                [void]$image.SelectActiveFrame($dimension, $page)
                $frame = New-Object System.Drawing.Bitmap $image
                if (Test-LandscapeSize $frame.Width $frame.Height) {
                    $frame.RotateFlip($flip)
                    [void]$notes.Add([pscustomobject]@{ Kind = 'image'; Page = $page; Delta = $Delta })
                }
                [void]$frames.Add($frame)
            }
            if ($notes.Count -eq 0) {
                foreach ($frame in $frames) { $frame.Dispose() }
                return @()
            }
            $codec = $null
            foreach ($item in [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders()) {
                if ($item.MimeType -eq 'image/tiff') { $codec = $item; break }
            }
            $compression = [System.Drawing.Imaging.Encoder]::Compression
            $saveFlag = [System.Drawing.Imaging.Encoder]::SaveFlag
            $first = $frames[0]
            $useCcitt = ($first.PixelFormat -eq [System.Drawing.Imaging.PixelFormat]::Format1bppIndexed)
            $compValue = [System.Drawing.Imaging.EncoderValue]::CompressionLZW
            if ($useCcitt) { $compValue = [System.Drawing.Imaging.EncoderValue]::CompressionCCITT4 }
            $startParams = New-Object System.Drawing.Imaging.EncoderParameters(2)
            $startParams.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter($saveFlag, [int][System.Drawing.Imaging.EncoderValue]::MultiFrame)
            $startParams.Param[1] = New-Object System.Drawing.Imaging.EncoderParameter($compression, [int]$compValue)
            $first.Save($temp, $codec, $startParams)
            for ($page = 1; $page -lt $frames.Count; $page++) {
                $addParams = New-Object System.Drawing.Imaging.EncoderParameters(2)
                $addParams.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter($saveFlag, [int][System.Drawing.Imaging.EncoderValue]::FrameDimensionPage)
                $addParams.Param[1] = New-Object System.Drawing.Imaging.EncoderParameter($compression, [int]$compValue)
                $first.SaveAdd($frames[$page], $addParams)
            }
            $flush = New-Object System.Drawing.Imaging.EncoderParameters(1)
            $flush.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter($saveFlag, [int][System.Drawing.Imaging.EncoderValue]::Flush)
            $first.SaveAdd($flush)
            foreach ($frame in $frames) { $frame.Dispose() }
        }
        else { return @() }
        if (-not (Test-Path -LiteralPath $temp)) { return @() }
        try { [System.IO.File]::Replace($temp, $Path, $null) }
        catch {
            [System.IO.File]::Copy($temp, $Path, $true)
            Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
        }
        return @($notes.ToArray())
    }
    finally {
        if ($image) { $image.Dispose() }
        if ($stream) { $stream.Dispose() }
    }
}

function Restore-RasterTurns {
    param([string]$Path, $Notes)
    $groups = @{}
    foreach ($note in @($Notes)) {
        if ([string]$note.Kind -ne 'image') { continue }
        $delta = Get-InverseDelta ([int]$note.Delta)
        if (-not $groups.ContainsKey([string]$delta)) { $groups[[string]$delta] = New-Object System.Collections.Generic.List[int] }
        [void]$groups[[string]$delta].Add([int]$note.Page)
    }
    foreach ($key in @($groups.Keys)) {
        Restore-RasterPages $Path ([int]$key) $groups[$key]
    }
}

function Restore-RasterPages {
    param([string]$Path, [int]$Delta, $PageIndexes)
    if ($Delta -eq 0) { return }
    Add-Type -AssemblyName System.Drawing
    $wanted = @{}
    foreach ($page in @($PageIndexes)) { $wanted[[int]$page] = $true }
    $ext = [System.IO.Path]::GetExtension($Path).ToLowerInvariant()
    $flip = Get-DrawingRotateFlip $Delta
    $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    $image = [System.Drawing.Image]::FromStream($stream, $false, $false)
    try {
        $temp = $Path + '.turn.tmp'
        if ($ext -eq '.jpg' -or $ext -eq '.jpeg') {
            if (-not $wanted.ContainsKey(0)) { return }
            if (-not (Save-JpegTurn $image $temp $Delta)) {
                $copy = New-Object System.Drawing.Bitmap $image
                $copy.RotateFlip($flip)
                $copy.Save($temp, [System.Drawing.Imaging.ImageFormat]::Jpeg)
                $copy.Dispose()
            }
        }
        elseif ($ext -eq '.png' -or $ext -eq '.bmp') {
            if (-not $wanted.ContainsKey(0)) { return }
            $copy = New-Object System.Drawing.Bitmap $image
            $copy.RotateFlip($flip)
            $format = [System.Drawing.Imaging.ImageFormat]::Png
            if ($ext -eq '.bmp') { $format = [System.Drawing.Imaging.ImageFormat]::Bmp }
            $copy.Save($temp, $format)
            $copy.Dispose()
        }
        elseif ($ext -eq '.tif' -or $ext -eq '.tiff') {
            $dimension = [System.Drawing.Imaging.FrameDimension]::Page
            $count = $image.GetFrameCount($dimension)
            $frames = New-Object System.Collections.Generic.List[object]
            for ($page = 0; $page -lt $count; $page++) {
                [void]$image.SelectActiveFrame($dimension, $page)
                $frame = New-Object System.Drawing.Bitmap $image
                if ($wanted.ContainsKey($page)) { $frame.RotateFlip($flip) }
                [void]$frames.Add($frame)
            }
            $codec = $null
            foreach ($item in [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders()) {
                if ($item.MimeType -eq 'image/tiff') { $codec = $item; break }
            }
            $compression = [System.Drawing.Imaging.Encoder]::Compression
            $saveFlag = [System.Drawing.Imaging.Encoder]::SaveFlag
            $compValue = [System.Drawing.Imaging.EncoderValue]::CompressionLZW
            if ($frames[0].PixelFormat -eq [System.Drawing.Imaging.PixelFormat]::Format1bppIndexed) {
                $compValue = [System.Drawing.Imaging.EncoderValue]::CompressionCCITT4
            }
            $startParams = New-Object System.Drawing.Imaging.EncoderParameters(2)
            $startParams.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter($saveFlag, [int][System.Drawing.Imaging.EncoderValue]::MultiFrame)
            $startParams.Param[1] = New-Object System.Drawing.Imaging.EncoderParameter($compression, [int]$compValue)
            $frames[0].Save($temp, $codec, $startParams)
            for ($page = 1; $page -lt $frames.Count; $page++) {
                $addParams = New-Object System.Drawing.Imaging.EncoderParameters(2)
                $addParams.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter($saveFlag, [int][System.Drawing.Imaging.EncoderValue]::FrameDimensionPage)
                $addParams.Param[1] = New-Object System.Drawing.Imaging.EncoderParameter($compression, [int]$compValue)
                $frames[0].SaveAdd($frames[$page], $addParams)
            }
            $flush = New-Object System.Drawing.Imaging.EncoderParameters(1)
            $flush.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter($saveFlag, [int][System.Drawing.Imaging.EncoderValue]::Flush)
            $frames[0].SaveAdd($flush)
            foreach ($frame in $frames) { $frame.Dispose() }
        }
        if (Test-Path -LiteralPath $temp) {
            try { [System.IO.File]::Replace($temp, $Path, $null) }
            catch {
                [System.IO.File]::Copy($temp, $Path, $true)
                Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
            }
        }
    }
    finally {
        if ($image) { $image.Dispose() }
        if ($stream) { $stream.Dispose() }
    }
}

function New-SimplePdfBytes {
    param([string[]]$PageBodies)
    $list = New-Object System.Collections.Generic.List[byte]
    $offsets = @(0)
    $add = {
        param([string]$Text)
        $bytes = [System.Text.Encoding]::ASCII.GetBytes($Text)
        $list.AddRange($bytes)
    }
    & $add "%PDF-1.4`n"
    $kids = @()
    for ($i = 0; $i -lt $PageBodies.Count; $i++) { $kids += ([string]($i + 3) + ' 0 R') }
    $objects = New-Object System.Collections.Generic.List[string]
    [void]$objects.Add("<< /Type /Catalog /Pages 2 0 R >>")
    [void]$objects.Add("<< /Type /Pages /Kids [" + ($kids -join ' ') + "] /Count " + $PageBodies.Count + " /MediaBox [0 0 842 595] >>")
    foreach ($body in $PageBodies) { [void]$objects.Add($body) }
    $objOffsets = @(0)
    for ($n = 0; $n -lt $objects.Count; $n++) {
        $objOffsets += $list.Count
        $num = $n + 1
        & $add ($num.ToString() + " 0 obj`n" + $objects[$n] + "`nendobj`n")
    }
    $xrefAt = $list.Count
    & $add "xref`n"
    & $add ("0 " + ($objects.Count + 1) + "`n")
    & $add "0000000000 65535 f `n"
    for ($n = 1; $n -lt $objOffsets.Count; $n++) {
        & $add (('{0:D10} 00000 n ' -f $objOffsets[$n]) + "`n")
    }
    & $add "trailer`n"
    & $add ("<< /Size " + ($objects.Count + 1) + " /Root 1 0 R >>`n")
    & $add "startxref`n"
    & $add ($xrefAt.ToString() + "`n%%EOF`n")
    return ,$list.ToArray()
}

function ConvertTo-ZlibBytes {
    param([byte[]]$Raw)
    $memory = New-Object System.IO.MemoryStream
    $deflate = New-Object System.IO.Compression.DeflateStream($memory, [System.IO.Compression.CompressionMode]::Compress, $true)
    $deflate.Write($Raw, 0, $Raw.Length)
    $deflate.Dispose()
    $deflated = $memory.ToArray()
    $memory.Dispose()
    $zlib = New-Object byte[] ($deflated.Length + 6)
    $zlib[0] = 120
    $zlib[1] = 156
    [System.Array]::Copy($deflated, 0, $zlib, 2, $deflated.Length)
    $s1 = 1
    $s2 = 0
    foreach ($one in $Raw) {
        $s1 = ($s1 + [int]$one) % 65521
        $s2 = ($s2 + $s1) % 65521
    }
    $adler = ([uint32]$s2 -shl 16) -bor [uint32]$s1
    $zlib[$zlib.Length - 4] = [byte](($adler -shr 24) -band 255)
    $zlib[$zlib.Length - 3] = [byte](($adler -shr 16) -band 255)
    $zlib[$zlib.Length - 2] = [byte](($adler -shr 8) -band 255)
    $zlib[$zlib.Length - 1] = [byte]($adler -band 255)
    return ,$zlib
}

function New-ObjectStreamPdfBytes {
    $list = New-Object System.Collections.Generic.List[byte]
    $add = {
        param([string]$Text)
        $bytes = [System.Text.Encoding]::ASCII.GetBytes($Text)
        $list.AddRange($bytes)
    }
    & $add "%PDF-1.5`n"
    $off1 = $list.Count
    & $add "1 0 obj`n<< /Type /Catalog /Pages 2 0 R >>`nendobj`n"
    $off2 = $list.Count
    & $add "2 0 obj`n<< /Type /Pages /Kids [4 0 R] /Count 1 >>`nendobj`n"
    $page = [System.Text.Encoding]::ASCII.GetBytes('<< /Type /Page /Parent 2 0 R /MediaBox [0 0 842 595] /Resources << /Rotate 5 >> >>')
    $header = [System.Text.Encoding]::ASCII.GetBytes('4 0 ')
    $stm = New-Object byte[] ($header.Length + $page.Length)
    [System.Array]::Copy($header, 0, $stm, 0, $header.Length)
    [System.Array]::Copy($page, 0, $stm, $header.Length, $page.Length)
    $off3 = $list.Count
    & $add ("3 0 obj`n<< /Type /ObjStm /N 1 /First " + $header.Length + " /Length " + $stm.Length + " >>`nstream`n")
    $list.AddRange($stm)
    & $add "`nendstream`nendobj`n"
    $off5 = $list.Count
    $raw = New-Object byte[] 24
    $put = {
        param([int]$Index, [int]$Type, [int]$Value, [int]$Extra)
        $at = $Index * 4
        $raw[$at] = [byte]$Type
        $raw[$at + 1] = [byte](($Value -shr 8) -band 255)
        $raw[$at + 2] = [byte]($Value -band 255)
        $raw[$at + 3] = [byte]$Extra
    }
    & $put 0 0 0 255
    & $put 1 1 $off1 0
    & $put 2 1 $off2 0
    & $put 3 1 $off3 0
    & $put 4 2 3 0
    & $put 5 1 $off5 0
    $zlib = ConvertTo-ZlibBytes $raw
    & $add ("5 0 obj`n<< /Type /XRef /Size 6 /Root 1 0 R /W [1 2 1] /Index [0 6] /Filter /FlateDecode /Length " + $zlib.Length + " >>`nstream`n")
    $list.AddRange($zlib)
    & $add "`nendstream`nendobj`nstartxref`n"
    & $add ($off5.ToString() + "`n%%EOF`n")
    return ,$list.ToArray()
}

function Invoke-PageTurnSelfTest {
    $failed = New-Object System.Collections.Generic.List[string]
    function Add-Fail {
        param([string]$Text)
        [void]$failed.Add($Text)
    }
    try {
        $upright = @(
            (New-Word '文件编码' 10 10 80 24),
            (New-Word 'SOP-QA-001' 120 10 120 24),
            (New-Word '文件名称' 10 50 80 24),
            (New-Word '偏差处理规程' 120 50 140 24)
        )
        $side = @(
            (New-Word '文' 10 10 20 28),
            (New-Word '件' 10 40 20 28)
        )
        $scoreUp = Get-UprightTextScore $upright
        $scoreSide = Get-UprightTextScore $side
        if ($scoreUp -lt 8) { Add-Fail "正向文字分数过低 $scoreUp" }
        if (-not ($scoreUp -gt $scoreSide)) { Add-Fail '正向文字应高于侧向文字' }
        if ((Select-TurnFromScores 20 2 1) -ne 0) { Add-Fail '已正向的横版不应转动' }
        if ((Select-TurnFromScores 1 16 2) -ne 90) { Add-Fail '应顺时针转正' }
        if ((Select-TurnFromScores 1 2 16) -ne 270) { Add-Fail '应逆时针转正' }
        if ((Select-TurnFromScores 1 2 1) -ne 90) { Add-Fail '无法判断方向时横版应转为竖版' }
        if ((Get-InverseDelta 90) -ne 270) { Add-Fail '90 度的反向应为 270' }
        if ((Get-InverseDelta 270) -ne 90) { Add-Fail '270 度的反向应为 90' }

        $jpeg = [byte[]](0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x11, 0x08, 0x01, 0x2C, 0x01, 0x90)
        $jpegSize = Get-JpegPixelSize $jpeg
        if ($jpegSize.W -ne 400 -or $jpegSize.H -ne 300) { Add-Fail 'JPEG 尺寸读错' }
        if (-not (Test-LandscapeSize $jpegSize.W $jpegSize.H)) { Add-Fail '400x300 应为横版' }

        $png = New-Object byte[] 24
        $png[0] = 137
        $png[16] = 0; $png[17] = 0; $png[18] = 1; $png[19] = 44
        $png[20] = 0; $png[21] = 0; $png[22] = 2; $png[23] = 88
        $pngSize = Get-PngPixelSize $png
        if ($pngSize.W -ne 300 -or $pngSize.H -ne 600) { Add-Fail 'PNG 尺寸读错' }

        $tiff = [byte[]]@(
            73, 73, 42, 0, 8, 0, 0, 0,
            3, 0,
            0, 1, 3, 0, 1, 0, 0, 0, 44, 1, 0, 0,
            1, 1, 3, 0, 1, 0, 0, 0, 144, 1, 0, 0,
            18, 1, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0,
            0, 0, 0, 0
        )
        $tiffPages = @(Get-TiffPageSizes $tiff)
        if ($tiffPages.Count -ne 1 -or -not $tiffPages[0].Landscape) { Add-Fail 'TIFF 方向 6 应视为横版' }

        $pdf = New-SimplePdfBytes @(
            '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 842 595] >>',
            '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] >>'
        )
        $before = @(Get-PdfPageRecords $pdf)
        if ($before.Count -ne 2) { Add-Fail "PDF 页数应为 2，实际 $($before.Count)" }
        if (-not $before[0].Landscape) { Add-Fail '第一页应为横版' }
        if ($before[1].Landscape) { Add-Fail '第二页应为竖版' }
        $turned = Update-PdfPortraitBytes $pdf 90
        if (@($turned.Notes).Count -ne 1) { Add-Fail "应只转动 1 页，实际 $(@($turned.Notes).Count)" }
        $prefixSame = $true
        if ($turned.Bytes.Length -lt $pdf.Length) { $prefixSame = $false }
        else {
            for ($i = 0; $i -lt $pdf.Length; $i++) {
                if ($pdf[$i] -ne $turned.Bytes[$i]) { $prefixSame = $false; break }
            }
        }
        if (-not $prefixSame) { Add-Fail '转动 PDF 不应改写原来的字节' }
        $after = @(Get-PdfPageRecords $turned.Bytes)
        if ($after[0].Landscape) { Add-Fail '转动后第一页仍是横版' }
        if ($after[0].Rotate -ne 90) { Add-Fail "转动后角度应为 90，实际 $($after[0].Rotate)" }
        if ($after[1].Rotate -ne 0) { Add-Fail '竖版页不应被改角度' }
        $restored = Set-PdfAbsoluteRotations $turned.Bytes $turned.Notes
        $back = @(Get-PdfPageRecords $restored)
        if ($back[0].Rotate -ne 0 -or -not $back[0].Landscape) { Add-Fail '撤销后应恢复横版' }

        $sideways = New-SimplePdfBytes @('<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Rotate 90 >>')
        $sidePages = @(Get-PdfPageRecords $sideways)
        if (-not $sidePages[0].Landscape) { Add-Fail '已有旋转的页面应按显示方向判断横版' }
        $fixed = Update-PdfPortraitBytes $sideways 90
        $fixedPages = @(Get-PdfPageRecords $fixed.Bytes)
        if ($fixedPages[0].Landscape) { Add-Fail '已有 90 度旋转的横版页转正后仍是横版' }
        if ($fixedPages[0].Rotate -ne 180) { Add-Fail "叠加旋转后应为 180，实际 $($fixedPages[0].Rotate)" }

        $bare = New-SimplePdfBytes @('<< /Type /Page /Parent 2 0 R >>')
        $bareBefore = @(Get-PdfPageRecords $bare)
        if (-not $bareBefore[0].Landscape) { Add-Fail '继承的横版尺寸应算横版' }
        $bareTurn = Update-PdfPortraitBytes $bare 90
        $bareAfter = @(Get-PdfPageRecords $bareTurn.Bytes)
        if ($bareAfter[0].Landscape -or $bareAfter[0].Rotate -ne 90) { Add-Fail '继承尺寸的横版页应被转正' }

        $nested = New-SimplePdfBytes @('<< /Type /Page /Parent 2 0 R /MediaBox [0 0 842 595] /Resources << /Rotate 5 >> >>')
        $nestedTurn = Update-PdfPortraitBytes $nested 90
        $nestedPages = @(Get-PdfPageRecords $nestedTurn.Bytes)
        $nestedText = $script:PdfLatin1.GetString($nestedPages[0].Body)
        if ($nestedText -notmatch '/Rotate 90') { Add-Fail '页面自身应写入旋转角度' }
        if ($nestedText -notmatch '/Rotate 5') { Add-Fail '嵌套字典里的旋转不应被改' }

        $plain = [System.Text.Encoding]::ASCII.GetBytes('hello landscape hello landscape')
        $round = Expand-PdfFlate (ConvertTo-ZlibBytes $plain)
        $roundText = [System.Text.Encoding]::ASCII.GetString($round)
        if ($roundText -ne 'hello landscape hello landscape') { Add-Fail 'Flate 压缩应能解压' }
        $predicted = Undo-PngPredictor ([byte[]](1, 10, 5)) 2 15
        if ($predicted.Length -ne 2 -or $predicted[0] -ne 10 -or $predicted[1] -ne 15) { Add-Fail 'PNG 预测还原错误' }

        $packed = New-ObjectStreamPdfBytes
        $packedPages = @(Get-PdfPageRecords $packed)
        if ($packedPages.Count -ne 1 -or -not $packedPages[0].Landscape) { Add-Fail '对象流里的横版页应被找到' }
        $packedTurn = Update-PdfPortraitBytes $packed 90
        $packedAfter = @(Get-PdfPageRecords $packedTurn.Bytes)
        if ($packedAfter[0].Landscape -or $packedAfter[0].Rotate -ne 90) { Add-Fail '对象流里的横版页应被转正' }
        $packedText = $script:PdfLatin1.GetString($packedAfter[0].Body)
        if ($packedText -notmatch '/Rotate 5') { Add-Fail '对象流里的嵌套旋转不应被改' }

        $secret = $script:PdfLatin1.GetString($pdf).Replace('/Root 1 0 R', '/Root 1 0 R /Encrypt 9 0 R')
        $blocked = $false
        try { Get-PdfPageRecords ($script:PdfLatin1.GetBytes($secret)) | Out-Null }
        catch { if ($_.Exception.Message -like '*加密*') { $blocked = $true } }
        if (-not $blocked) { Add-Fail '加密 PDF 应拒绝转动' }
    }
    catch {
        Add-Fail ('转正自检抛错: ' + $_.Exception.Message)
    }
    if ($failed.Count -gt 0) {
        foreach ($item in $failed) { Write-Host $item }
    }
    return $failed.Count
}
