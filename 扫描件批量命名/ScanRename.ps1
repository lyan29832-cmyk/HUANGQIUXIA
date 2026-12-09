# 扫描件批量命名
# 双击同目录「启动扫描件命名.vbs」打开。不需要安装。
# 自检：powershell.exe -STA -NoProfile -ExecutionPolicy Bypass -File ScanRename.ps1 -SelfTest
#Requires -Version 5.1

param(
    [switch]$SelfTest
)

$ErrorActionPreference = 'Stop'

$script:DefaultCodeLabels = @('文件编码', '文件编号', '文件代号', '文档编码', '文档编号')
$script:DefaultNameLabels = @('文件名称', '文件标题', '文档名称', '文档标题')
. (Join-Path $PSScriptRoot 'PageTurn.ps1')

function Get-ToolRoot {
    if ($PSScriptRoot) { return $PSScriptRoot }
    return (Get-Location).Path
}

function Repair-OcrToken {
    param([string]$Text)
    if (-not $Text) { return '' }
    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $Text.ToCharArray()) {
        $code = [int]$ch
        if (($code -ge 0xFF10 -and $code -le 0xFF19) -or
            ($code -ge 0xFF21 -and $code -le 0xFF3A) -or
            ($code -ge 0xFF41 -and $code -le 0xFF5A)) {
            [void]$sb.Append([char]($code - 0xFEE0))
        }
        elseif ($code -eq 0x3000) {
            [void]$sb.Append(' ')
        }
        elseif ($code -eq 0xFF0D -or $code -eq 0x2014 -or $code -eq 0x2013 -or
                $code -eq 0x2212 -or $code -eq 0x2010 -or $code -eq 0x2011) {
            [void]$sb.Append('-')
        }
        elseif ($code -eq 0xFF1A) {
            [void]$sb.Append(':')
        }
        else {
            [void]$sb.Append($ch)
        }
    }
    return ($sb.ToString() -replace '[\u200B-\u200D\uFEFF]', '').Trim()
}

function Split-LabelList {
    param([string]$Text)
    $list = New-Object System.Collections.Generic.List[string]
    if (-not $Text) { return $list }
    foreach ($part in ($Text -split '[，,;；、\r\n]+')) {
        $token = $part.Trim()
        if ($token) { [void]$list.Add($token) }
    }
    return $list
}

function Split-LabelPrefix {
    param([string]$Text, [string[]]$Labels)
    $result = [pscustomobject]@{ Matched = $false; Label = ''; Rest = '' }
    if (-not $Text -or -not $Labels) { return $result }
    $ordered = @($Labels | Where-Object { $_ } | Sort-Object { $_.Length } -Descending)
    $chars = $Text.ToCharArray()
    foreach ($label in $ordered) {
        $labelChars = $label.ToCharArray()
        $ti = 0
        $li = 0
        $ok = $true
        while ($li -lt $labelChars.Length) {
            if ($ti -ge $chars.Length) { $ok = $false; break }
            $c = $chars[$ti]
            $expect = $labelChars[$li]
            if (($c -eq ' ' -or $c -eq ':' -or $c -eq '：' -or $c -eq "`t") -and $expect -ne $c) {
                $ti++
                continue
            }
            if ($c -ne $expect) { $ok = $false; break }
            $ti++
            $li++
        }
        if (-not $ok) { continue }
        while ($ti -lt $chars.Length) {
            $c = $chars[$ti]
            if ($c -eq ' ' -or $c -eq ':' -or $c -eq '：' -or $c -eq "`t") { $ti++; continue }
            break
        }
        $rest = ''
        if ($ti -lt $chars.Length) { $rest = $Text.Substring($ti).Trim() }
        $result.Matched = $true
        $result.Label = [string]$label
        $result.Rest = $rest
        return $result
    }
    return $result
}

function Remove-TrailingFields {
    param([string]$Value)
    if (-not $Value) { return '' }
    $markers = '版本号|生效日期|实施日期|页码|页次|密级|受控状态|受控号|修订日期'
    $value = [regex]::Replace($Value, "\s+($markers).*$", '')
    $value = [regex]::Replace($value, "($markers)\s*[:：].*$", '')
    $value = [regex]::Replace($value, "($markers)\s*\d.*$", '')
    return $value.Trim()
}

function Test-StopWord {
    param([string]$Value)
    $compact = ($Value -replace '\s', '')
    $stops = @(
        '版本号', '版本', '生效日期', '实施日期', '页码', '页次', '密级', '受控状态', '受控号',
        '修订日期', '颁发部门', '编制', '审核', '批准', '日期', '部门', '页数', '复制', '复印件',
        '文件编码', '文件编号', '文件代号', '文件名称', '文件标题',
        '文档编码', '文档编号', '文档名称', '文档标题'
    )
    return ($stops -contains $compact)
}

function Test-PunctuationOnly {
    param([string]$Text)
    if (-not $Text) { return $true }
    return $Text -match '^[\s:：;；,，.。、\-_/\\]+$'
}

function Get-CleanCode {
    param([string]$Value)
    if (-not $Value) { return $null }
    $value = Remove-TrailingFields (Repair-OcrToken $Value)
    $value = $value.Trim()
    if (-not $value) { return $null }
    if (Test-StopWord $value) { return $null }
    $collapsed = ($value -replace '\s+', '')
    $collapsed = $collapsed.Trim('.,;；，。:：、')
    if (-not $collapsed) { return $null }
    if ($collapsed -match '^\d{4}-\d{1,2}-\d{1,2}$') { return $null }
    if ($collapsed -notmatch '[A-Za-z0-9]') { return $null }
    if ($collapsed -match '^[0-9]+$' -and $collapsed.Length -lt 4) { return $null }
    if ($collapsed -match '^[A-Za-z0-9][A-Za-z0-9._\-]{1,59}$') { return $collapsed }
    $found = [regex]::Match($collapsed, '[A-Za-z][A-Za-z0-9._\-]{1,59}')
    if ($found.Success -and $found.Value -match '[A-Za-z0-9]' -and $found.Value.Length -ge 2) {
        if ($found.Value -match '\d' -or $found.Value -match '[-_]') { return $found.Value }
    }
    return $null
}

function Get-CleanName {
    param([string]$Value)
    if (-not $Value) { return $null }
    $value = Remove-TrailingFields (Repair-OcrToken $Value)
    $value = ($value -replace '\s+', ' ').Trim()
    $value = $value.Trim('：:;；，,。 ')
    if (-not $value) { return $null }
    if (Test-StopWord $value) { return $null }
    if ($value -notmatch '[\p{L}]') { return $null }
    if ($value.Length -lt 2 -or $value.Length -gt 60) { return $null }
    return $value
}

function ConvertTo-LegalFileName {
    param([string]$Base)
    if (-not $Base) { return '' }
    $map = @{
        '\' = '＼'
        '/' = '／'
        ':' = '：'
        '*' = '＊'
        '?' = '？'
        '"' = '＂'
        '<' = '＜'
        '>' = '＞'
        '|' = '｜'
    }
    foreach ($key in @($map.Keys)) {
        $Base = $Base.Replace([string]$key, [string]$map[$key])
    }
    $Base = $Base -replace '[\x00-\x1F]', ''
    $Base = $Base.Trim()
    while ($Base.EndsWith('.')) {
        $Base = $Base.Substring(0, $Base.Length - 1).TrimEnd()
    }
    if ($Base.Length -gt 180) { $Base = $Base.Substring(0, 180).TrimEnd() }
    return $Base
}

function Format-ScanFileName {
    param([string]$Code, [string]$Name, [string]$Extension)
    $cleanCode = ''
    $cleanName = ''
    if ($Code) { $cleanCode = ($Code -replace '\s+', '') }
    if ($Name) { $cleanName = (($Name -replace '\s+', ' ').Trim()) }
    $cleanCode = ($cleanCode -replace '[\u0000-\u001F]', '')
    $cleanName = ($cleanName -replace '[\u0000-\u001F]', '')
    if (-not $cleanCode -or -not $cleanName) { return $null }
    $gap = [string]([char]32 + [char]32)
    $base = ConvertTo-LegalFileName ($cleanCode + $gap + $cleanName)
    if (-not $base) { return $null }
    $sep = $base.IndexOf($gap)
    if ($sep -lt 1 -or ($sep + 2) -ge $base.Length) { return $null }
    $ext = [string]$Extension
    if ($ext -and -not $ext.StartsWith('.')) { $ext = '.' + $ext }
    return $base + $ext
}

function Get-CellGapLimit {
    param([double]$Height)
    return [Math]::Max(14.0, $Height * 0.55)
}

function Join-CellWords {
    param($Words)
    $parts = New-Object System.Text.StringBuilder
    $prev = $null
    foreach ($word in $Words) {
        $thisText = [string]$word.Text
        if ($null -eq $prev) {
            [void]$parts.Append($thisText)
            $prev = $word
            continue
        }
        $gap = [double]$word.X - ([double]$prev.X + [double]$prev.W)
        $prevText = [string]$prev.Text
        $cjk = ($prevText -match '[\u4e00-\u9fff]$') -or ($thisText -match '^[\u4e00-\u9fff]')
        $narrow = $gap -lt ([double]$prev.H * 0.35)
        if (-not $narrow -and -not $cjk) { [void]$parts.Append(' ') }
        [void]$parts.Append($thisText)
        $prev = $word
    }
    return $parts.ToString()
}

function New-OcrCell {
    param($Word)
    $words = New-Object System.Collections.Generic.List[object]
    [void]$words.Add($Word)
    return [pscustomobject]@{
        Words  = $words
        Text   = [string]$Word.Text
        X      = [double]$Word.X
        Y      = [double]$Word.Y
        Right  = [double]($Word.X + $Word.W)
        Bottom = [double]($Word.Y + $Word.H)
        Height = [double]$Word.H
    }
}

function Add-WordToCell {
    param($Cell, $Word)
    [void]$Cell.Words.Add($Word)
    $Cell.Right = [Math]::Max([double]$Cell.Right, [double]$Word.X + [double]$Word.W)
    $Cell.Bottom = [Math]::Max([double]$Cell.Bottom, [double]$Word.Y + [double]$Word.H)
    $Cell.Height = [Math]::Max([double]$Cell.Height, [double]$Word.H)
    $Cell.X = [Math]::Min([double]$Cell.X, [double]$Word.X)
    $Cell.Text = Join-CellWords $Cell.Words
}

function Split-RowIntoCells {
    param($Words)
    $cells = New-Object System.Collections.Generic.List[object]
    $ordered = @($Words | Sort-Object X)
    $current = $null
    foreach ($word in $ordered) {
        if ($null -eq $current) {
            $current = New-OcrCell $word
            continue
        }
        $gap = [double]$word.X - [double]$current.Right
        if ($gap -le (Get-CellGapLimit ([double]$current.Height))) {
            Add-WordToCell $current $word
        }
        else {
            [void]$cells.Add($current)
            $current = New-OcrCell $word
        }
    }
    if ($null -ne $current) { [void]$cells.Add($current) }
    return $cells
}

function ConvertTo-WordList {
    param($Words)
    $list = New-Object System.Collections.Generic.List[object]
    if ($null -eq $Words) { return $list }
    foreach ($word in @($Words)) {
        if ($null -eq $word) { continue }
        $text = Repair-OcrToken ([string]$word.Text)
        if (-not $text) { continue }
        $height = 0.0
        $width = 0.0
        if ($null -ne $word.H) { $height = [double]$word.H }
        if ($null -ne $word.W) { $width = [double]$word.W }
        if ($height -le 0) { $height = 20 }
        if ($width -le 0) { $width = [Math]::Max(20, $text.Length * $height * 0.8) }
        [void]$list.Add([pscustomobject]@{
            Text = $text
            X    = [double]$word.X
            Y    = [double]$word.Y
            W    = $width
            H    = $height
        })
    }
    return $list
}

function Group-WordsIntoRows {
    param($Words)
    $rows = New-Object System.Collections.Generic.List[object]
    $ordered = @($Words | Sort-Object { $_.Y + ($_.H / 2) }, { $_.X })
    foreach ($word in $ordered) {
        $center = [double]$word.Y + ([double]$word.H / 2)
        $row = $null
        if ($rows.Count -gt 0) {
            $last = $rows[$rows.Count - 1]
            $limit = [Math]::Max([double]$last.Height, [double]$word.H) * 0.55
            if ([Math]::Abs($center - [double]$last.CenterY) -le $limit) { $row = $last }
        }
        if ($null -eq $row) {
            $row = [pscustomobject]@{
                CenterY = $center
                Height  = [double]$word.H
                Words   = (New-Object System.Collections.Generic.List[object])
                Cells   = $null
            }
            [void]$rows.Add($row)
        }
        [void]$row.Words.Add($word)
        if ([double]$word.H -gt [double]$row.Height) { $row.Height = [double]$word.H }
    }
    foreach ($row in $rows) {
        $row.Cells = Split-RowIntoCells $row.Words
    }
    return $rows
}

function Find-OverlappingCell {
    param($Row, $Cell)
    $best = $null
    $bestRatio = 0.3
    foreach ($other in $Row.Cells) {
        $overlap = [Math]::Min([double]$Cell.Right, [double]$other.Right) - [Math]::Max([double]$Cell.X, [double]$other.X)
        if ($overlap -le 0) { continue }
        $minWidth = [Math]::Min(([double]$Cell.Right - [double]$Cell.X), ([double]$other.Right - [double]$other.X))
        if ($minWidth -le 0) { continue }
        $ratio = $overlap / $minWidth
        if ($ratio -ge $bestRatio) {
            $bestRatio = $ratio
            $best = $other
        }
    }
    return $best
}

function Find-AllLabelHits {
    param($Rows, [string]$Label)
    $hits = New-Object System.Collections.Generic.List[object]
    for ($r = 0; $r -lt $Rows.Count; $r++) {
        $cells = $Rows[$r].Cells
        for ($c = 0; $c -lt $cells.Count; $c++) {
            $split = Split-LabelPrefix $cells[$c].Text @($Label)
            if ($split.Matched) {
                [void]$hits.Add([pscustomobject]@{ Row = $r; Cell = $c; Split = $split })
            }
        }
    }
    return $hits
}

function Get-ValueCandidates {
    param($Rows, $Hit, [string[]]$AllLabels)
    $list = New-Object System.Collections.Generic.List[string]
    if ($Hit.Split.Rest -and -not (Test-PunctuationOnly $Hit.Split.Rest)) {
        [void]$list.Add([string]$Hit.Split.Rest)
    }
    $row = $Rows[$Hit.Row]
    $index = [int]$Hit.Cell + 1
    while ($index -lt $row.Cells.Count) {
        $rightText = [string]$row.Cells[$index].Text
        if (Test-PunctuationOnly $rightText) { $index++; continue }
        $split = Split-LabelPrefix $rightText $AllLabels
        if (-not $split.Matched) { [void]$list.Add($rightText) }
        elseif ($split.Rest) { [void]$list.Add([string]$split.Rest) }
        break
    }
    $cell = $row.Cells[$Hit.Cell]
    $lastRow = [Math]::Min($Rows.Count - 1, [int]$Hit.Row + 3)
    for ($r = [int]$Hit.Row + 1; $r -le $lastRow; $r++) {
        $below = Find-OverlappingCell $Rows[$r] $cell
        if ($null -eq $below) { continue }
        $belowText = [string]$below.Text
        if (Test-PunctuationOnly $belowText) { continue }
        $split = Split-LabelPrefix $belowText $AllLabels
        if ($split.Matched -and -not $split.Rest) { break }
        if ($split.Rest) { [void]$list.Add([string]$split.Rest) }
        else { [void]$list.Add($belowText) }
        break
    }
    return $list
}

function Resolve-LabeledField {
    param($Rows, [string[]]$Labels, [string[]]$AllLabels, [scriptblock]$Cleaner)
    foreach ($label in $Labels) {
        if (-not $label) { continue }
        $hits = Find-AllLabelHits $Rows $label
        foreach ($hit in $hits) {
            $candidates = Get-ValueCandidates $Rows $hit $AllLabels
            foreach ($candidate in $candidates) {
                $value = & $Cleaner $candidate
                if ($value) {
                    return [pscustomobject]@{ Value = [string]$value; Label = [string]$label }
                }
            }
        }
    }
    return $null
}

function Find-TitleGuess {
    param($Rows, [string[]]$AllLabels, [string]$Code)
    $bestText = $null
    $bestH = -1.0
    $bestY = [double]::MaxValue
    foreach ($row in $Rows) {
        foreach ($cell in $row.Cells) {
            $split = Split-LabelPrefix $cell.Text $AllLabels
            if ($split.Matched) { continue }
            $cleaned = Get-CleanName $cell.Text
            if (-not $cleaned) { continue }
            if ($Code -and $cleaned -eq $Code) { continue }
            $cjk = ([regex]::Matches($cleaned, '[\u4e00-\u9fff]')).Count
            if ($cjk -lt 4) { continue }
            if ($cleaned -match '有限公司|股份有限|机密|受控|复印件|未经许可') { continue }
            $height = [double]$cell.Height
            $y = [double]$cell.Y
            $better = $false
            if ($height -gt ($bestH + 0.5)) { $better = $true }
            elseif (([Math]::Abs($height - $bestH) -le 0.5) -and ($y -lt $bestY)) { $better = $true }
            if ($better) {
                $bestText = $cleaned
                $bestH = $height
                $bestY = $y
            }
        }
    }
    return $bestText
}

function Get-DocumentIdentity {
    param($Words, [string[]]$CodeLabels, [string[]]$NameLabels)
    if (-not $CodeLabels -or @($CodeLabels).Count -eq 0) { $CodeLabels = $script:DefaultCodeLabels }
    if (-not $NameLabels -or @($NameLabels).Count -eq 0) { $NameLabels = $script:DefaultNameLabels }
    $codeLabels = @($CodeLabels | Where-Object { $_ })
    $nameLabels = @($NameLabels | Where-Object { $_ })
    $allLabels = @($codeLabels + $nameLabels)
    $wordList = ConvertTo-WordList $Words
    $rows = Group-WordsIntoRows $wordList
    $codeHit = Resolve-LabeledField $rows $codeLabels $allLabels { param($v) Get-CleanCode $v }
    $nameHit = Resolve-LabeledField $rows $nameLabels $allLabels { param($v) Get-CleanName $v }
    $code = $null
    $name = $null
    $codeLabel = ''
    $nameLabel = ''
    $guessed = $false
    if ($codeHit) {
        $code = $codeHit.Value
        $codeLabel = $codeHit.Label
    }
    if ($nameHit) {
        $name = $nameHit.Value
        $nameLabel = $nameHit.Label
    }
    if (-not $name) {
        $guess = Find-TitleGuess $rows $allLabels $code
        if ($guess) {
            $name = $guess
            $guessed = $true
        }
    }
    return [pscustomobject]@{
        Code       = $code
        Name       = $name
        CodeLabel  = $codeLabel
        NameLabel  = $nameLabel
        NameGuessed = $guessed
    }
}

function Get-PlanKey {
    param([string]$Directory, [string]$FileName)
    $dir = ''
    if ($Directory) { $dir = $Directory.TrimEnd('\', '/').ToLowerInvariant() }
    $name = ''
    if ($FileName) { $name = $FileName.ToLowerInvariant() }
    return ($dir + '|' + $name)
}

function Update-RenamePlan {
    param($Items, $ExistingKeys)
    $counts = @{}
    foreach ($item in $Items) {
        $item.NewName = Format-ScanFileName $item.Code $item.Name $item.Extension
        $item.AlreadyNamed = $false
        $item.BatchDuplicate = $false
        $item.TargetExists = $false
        $item.PathTooLong = $false
        if (-not $item.NewName) { continue }
        $key = Get-PlanKey $item.Directory $item.NewName
        if (-not $counts.ContainsKey($key)) { $counts[$key] = 0 }
        $counts[$key] = [int]$counts[$key] + 1
    }
    foreach ($item in $Items) {
        if ($item.NewName) {
            $full = [System.IO.Path]::Combine([string]$item.Directory, [string]$item.NewName)
            $item.PathTooLong = ($full.Length -gt 240)
            $item.AlreadyNamed = [string]::Equals([string]$item.NewName, [string]$item.OldName, 'OrdinalIgnoreCase')
            $key = Get-PlanKey $item.Directory $item.NewName
            $item.BatchDuplicate = ([int]$counts[$key] -gt 1)
            $own = Get-PlanKey $item.Directory $item.OldName
            $exists = $false
            if ($ExistingKeys -and $ExistingKeys.Contains($key) -and ($key -ne $own)) { $exists = $true }
            $item.TargetExists = $exists
        }
        $item.Status = Get-ItemStatus $item
    }
}

function Test-RotateEnabled {
    if ($script:Ui -and $script:Ui.Rotate) { return [bool]$script:Ui.Rotate.Checked }
    return $true
}

function Test-CanRename {
    param($Item)
    if ($Item.Renamed) { return $false }
    if ($Item.Error) { return $false }
    if (-not $Item.NewName) { return $false }
    if (-not $Item.Code -or -not $Item.Name) { return $false }
    if ($Item.PathTooLong -or $Item.BatchDuplicate -or $Item.TargetExists) { return $false }
    if ($Item.AlreadyNamed) {
        if ([int]$Item.LandscapePages -gt 0 -and (Test-RotateEnabled)) { return $true }
        return $false
    }
    return $true
}

function Get-ItemStatus {
    param($Item)
    if ($Item.Renamed) { return '命名成功' }
    if ($Item.Error) { return [string]$Item.Error }
    if (-not $Item.Code) { return '未找到文件编码' }
    if (-not $Item.Name) { return '未找到文件名称' }
    if (-not $Item.NewName) { return '无法生成文件名' }
    if ($Item.PathTooLong) { return '路径过长' }
    if ($Item.BatchDuplicate) { return '本批文件名重复' }
    if ($Item.TargetExists) { return '目标已存在' }
    if ($Item.AlreadyNamed) { return '已是该文件名' }
    if ($Item.Source -eq 'guess') { return '名称按字号猜测，请核对' }
    if ($Item.Source -eq 'manual') { return '手工填写' }
    return '已识别'
}

function New-PlanItem {
    param($Directory, $OldName, $Code, $Name, $Extension, $Source)
    return [pscustomobject]@{
        Directory      = [string]$Directory
        OldName        = [string]$OldName
        FullPath       = [System.IO.Path]::Combine([string]$Directory, [string]$OldName)
        Extension      = [string]$Extension
        Code           = [string]$Code
        Name           = [string]$Name
        Source         = [string]$Source
        Error          = $null
        Renamed        = $false
        Selected       = $false
        NewName        = $null
        Status         = $null
        AlreadyNamed   = $false
        BatchDuplicate = $false
        TargetExists   = $false
        PathTooLong    = $false
        OcrText        = ''
        LandscapePages = 0
    }
}

function New-Word {
    param($Text, $X, $Y, $W, $H)
    return [pscustomobject]@{
        Text = [string]$Text
        X    = [double]$X
        Y    = [double]$Y
        W    = [double]$W
        H    = [double]$H
    }
}

function Invoke-SelfTest {
    $script:TestFailures = New-Object System.Collections.Generic.List[string]
    function Assert-Equal {
        param($Name, $Actual, $Expected)
        $left = [string]$Actual
        $right = [string]$Expected
        if ($left -ne $right) {
            [void]$script:TestFailures.Add("${Name}: 期望 [$right] 实际 [$left]")
        }
    }
    function Assert-True {
        param($Name, $Condition)
        if (-not $Condition) { [void]$script:TestFailures.Add("${Name}: 应为真") }
    }
    function Assert-False {
        param($Name, $Condition)
        if ($Condition) { [void]$script:TestFailures.Add("${Name}: 应为假") }
    }

    $cases = @(
        @{
            Name = '清洗全角编码'
            Run  = { Assert-Equal '清洗全角编码' (Get-CleanCode 'ＳＯＰ－ＱＡ－００１') 'SOP-QA-001' }
        },
        @{
            Name = '编码中的空格'
            Run  = { Assert-Equal '编码中的空格' (Get-CleanCode 'S O P - Q A - 0 0 1') 'SOP-QA-001' }
        },
        @{
            Name = '日期不是编码'
            Run  = { Assert-Equal '日期不是编码' (Get-CleanCode '2024-01-05') '' }
        },
        @{
            Name = '短数字不是编码'
            Run  = { Assert-Equal '短数字不是编码' (Get-CleanCode '05') '' }
        },
        @{
            Name = '去掉生效日期'
            Run  = { Assert-Equal '去掉生效日期' (Get-CleanCode 'HZ-QA-SOP-003 生效日期 2026-01-01') 'HZ-QA-SOP-003' }
        },
        @{
            Name = '标题保留版本二字'
            Run  = { Assert-Equal '标题保留版本二字' (Get-CleanName '文件版本管理规程') '文件版本管理规程' }
        },
        @{
            Name = '去掉分开的版本号'
            Run  = { Assert-Equal '去掉分开的版本号' (Get-CleanName '偏差处理规程 版本号 05') '偏差处理规程' }
        },
        @{
            Name = '去掉粘连的版本号'
            Run  = { Assert-Equal '去掉粘连的版本号' (Get-CleanName '偏差处理规程版本号05') '偏差处理规程' }
        },
        @{
            Name = '保留全角括号'
            Run  = {
                $fn = Format-ScanFileName 'QA-002' '变更控制程序（试行）' '.PDF'
                Assert-Equal '保留全角括号' $fn ('QA-002' + '  ' + '变更控制程序（试行）.PDF')
            }
        },
        @{
            Name = '斜杠改成全角'
            Run  = {
                $fn = Format-ScanFileName 'QA-001' '供应商/物料管理规程' '.pdf'
                Assert-Equal '斜杠改成全角' $fn ('QA-001' + '  ' + '供应商／物料管理规程.pdf')
            }
        },
        @{
            Name = '中间正好两个空格'
            Run  = {
                $fn = Format-ScanFileName 'A1' '名称' '.pdf'
                Assert-Equal '空格1' ([int][char]$fn[2]) '32'
                Assert-Equal '空格2' ([int][char]$fn[3]) '32'
                Assert-Equal '空格后' $fn.Substring(4) '名称.pdf'
            }
        }
    )

    $labelsC = $script:DefaultCodeLabels
    $labelsN = $script:DefaultNameLabels

    $cases += @{
        Name = '同一行的编码和名称'
        Run  = {
            $words = @(
                (New-Word '文件编码' 10 10 90 24),
                (New-Word 'SOP-QA-001' 220 10 140 24),
                (New-Word '文件名称' 10 60 90 24),
                (New-Word '偏差处理规程' 220 60 160 24)
            )
            $id = Get-DocumentIdentity -Words $words -CodeLabels $labelsC -NameLabels $labelsN
            Assert-Equal '同行编码' $id.Code 'SOP-QA-001'
            Assert-Equal '同行名称' $id.Name '偏差处理规程'
            Assert-False '同行不是猜测' $id.NameGuessed
            $fn = Format-ScanFileName $id.Code $id.Name '.pdf'
            Assert-Equal '同行文件名' $fn ('SOP-QA-001' + '  ' + '偏差处理规程.pdf')
        }
    }
    $cases += @{
        Name = '编码写在标签下面'
        Run  = {
            $words = @(
                (New-Word '文件编码' 40 20 100 24),
                (New-Word 'SMP-QC-012' 40 64 140 24),
                (New-Word '文件名称' 40 110 100 24),
                (New-Word '取样管理规程' 40 154 140 24)
            )
            $id = Get-DocumentIdentity -Words $words -CodeLabels $labelsC -NameLabels $labelsN
            Assert-Equal '下方编码' $id.Code 'SMP-QC-012'
            Assert-Equal '下方名称' $id.Name '取样管理规程'
        }
    }
    $cases += @{
        Name = '标签被拆成单字'
        Run  = {
            $words = @(
                (New-Word '文' 10 10 22 24),
                (New-Word '件' 34 10 22 24),
                (New-Word '编' 58 10 22 24),
                (New-Word '码' 82 10 22 24),
                (New-Word '：' 106 10 22 24),
                (New-Word 'SOP' 220 10 40 24),
                (New-Word '-' 262 10 12 24),
                (New-Word 'QA' 276 10 28 24),
                (New-Word '-' 306 10 12 24),
                (New-Word '001' 320 10 36 24),
                (New-Word '文件名称' 10 60 90 24),
                (New-Word '变更控制程序（试行）' 220 60 220 24)
            )
            $id = Get-DocumentIdentity -Words $words -CodeLabels $labelsC -NameLabels $labelsN
            Assert-Equal '单字编码' $id.Code 'SOP-QA-001'
            Assert-Equal '单字名称' $id.Name '变更控制程序（试行）'
        }
    }
    $cases += @{
        Name = '同一行还有版本号'
        Run  = {
            $words = @(
                (New-Word '文件编码' 10 10 80 24),
                (New-Word 'HZ-QA-SOP-003' 150 10 150 24),
                (New-Word '版本号' 360 10 70 24),
                (New-Word '05' 450 10 30 24),
                (New-Word '文件名称' 10 60 80 24),
                (New-Word '供应商管理规程' 150 60 160 24)
            )
            $id = Get-DocumentIdentity -Words $words -CodeLabels $labelsC -NameLabels $labelsN
            Assert-Equal '带版本的编码' $id.Code 'HZ-QA-SOP-003'
            Assert-Equal '带版本的名称' $id.Name '供应商管理规程'
        }
    }
    $cases += @{
        Name = '冒号单独一格'
        Run  = {
            $words = @(
                (New-Word '文件编码' 10 10 80 24),
                (New-Word ':' 100 10 12 24),
                (New-Word 'JSYX-QA-SMP-001' 140 10 180 24),
                (New-Word '文件名称' 10 60 80 24),
                (New-Word '质量手册' 140 60 100 24)
            )
            $id = Get-DocumentIdentity -Words $words -CodeLabels $labelsC -NameLabels $labelsN
            Assert-Equal '冒号编码' $id.Code 'JSYX-QA-SMP-001'
            Assert-Equal '冒号名称' $id.Name '质量手册'
        }
    }
    $cases += @{
        Name = '文件编码优先于文件编号'
        Run  = {
            $words = @(
                (New-Word '文件编号' 10 10 80 24),
                (New-Word 'OLD-9' 160 10 80 24),
                (New-Word '文件编码' 10 50 80 24),
                (New-Word 'SOP-1' 160 50 80 24),
                (New-Word '文件名称' 10 90 80 24),
                (New-Word '偏差管理规程' 160 90 140 24)
            )
            $id = Get-DocumentIdentity -Words $words -CodeLabels $labelsC -NameLabels $labelsN
            Assert-Equal '优先编码' $id.Code 'SOP-1'
            Assert-Equal '优先标签' $id.CodeLabel '文件编码'
        }
    }
    $cases += @{
        Name = '只有文件编号时也能用'
        Run  = {
            $words = @(
                (New-Word '文件编号' 10 10 80 24),
                (New-Word 'QA-001' 160 10 80 24),
                (New-Word '文件标题' 10 50 80 24),
                (New-Word '质量手册' 160 50 100 24)
            )
            $id = Get-DocumentIdentity -Words $words -CodeLabels $labelsC -NameLabels $labelsN
            Assert-Equal '编号' $id.Code 'QA-001'
            Assert-Equal '标题' $id.Name '质量手册'
            Assert-Equal '编号标签' $id.CodeLabel '文件编号'
        }
    }
    $cases += @{
        Name = '没有名称标签时按字号猜测'
        Run  = {
            $words = @(
                (New-Word '某某制药有限公司' 10 8 280 40),
                (New-Word '文件编码' 10 70 90 22),
                (New-Word 'SOP-QA-009' 180 70 120 22),
                (New-Word '偏差调查与处理规程' 80 120 260 36)
            )
            $id = Get-DocumentIdentity -Words $words -CodeLabels $labelsC -NameLabels $labelsN
            Assert-Equal '猜测编码' $id.Code 'SOP-QA-009'
            Assert-Equal '猜测名称' $id.Name '偏差调查与处理规程'
            Assert-True '标记为猜测' $id.NameGuessed
        }
    }
    $cases += @{
        Name = '本批重名和已存在'
        Run  = {
            $items = New-Object System.Collections.Generic.List[object]
            [void]$items.Add((New-PlanItem 'C:\scan' 'a.pdf' 'SOP-QA-001' '偏差处理规程' '.pdf' 'label'))
            [void]$items.Add((New-PlanItem 'C:\scan' 'b.pdf' 'SOP-QA-001' '偏差处理规程' '.pdf' 'label'))
            $existing = New-Object 'System.Collections.Generic.HashSet[string]'
            [void]$existing.Add((Get-PlanKey 'C:\scan' 'a.pdf'))
            [void]$existing.Add((Get-PlanKey 'C:\scan' 'b.pdf'))
            Update-RenamePlan $items $existing
            Assert-True '重名甲' $items[0].BatchDuplicate
            Assert-True '重名乙' $items[1].BatchDuplicate
            Assert-Equal '重名状态' $items[0].Status '本批文件名重复'

            $one = New-Object System.Collections.Generic.List[object]
            $same = 'SOP-QA-001' + '  ' + '偏差处理规程.pdf'
            [void]$one.Add((New-PlanItem 'C:\scan' $same 'SOP-QA-001' '偏差处理规程' '.pdf' 'label'))
            Update-RenamePlan $one $existing
            Assert-True '已是该名' $one[0].AlreadyNamed
            Assert-Equal '已是状态' $one[0].Status '已是该文件名'

            $clash = New-Object System.Collections.Generic.List[object]
            [void]$clash.Add((New-PlanItem 'C:\scan' 'scan.pdf' 'SOP-QA-001' '偏差处理规程' '.pdf' 'label'))
            $exist2 = New-Object 'System.Collections.Generic.HashSet[string]'
            [void]$exist2.Add((Get-PlanKey 'C:\scan' 'scan.pdf'))
            [void]$exist2.Add((Get-PlanKey 'C:\scan' ('SOP-QA-001' + '  ' + '偏差处理规程.pdf')))
            Update-RenamePlan $clash $exist2
            Assert-True '目标已存在' $clash[0].TargetExists
            Assert-Equal '存在状态' $clash[0].Status '目标已存在'

            $longDir = 'C:\' + ('a' * 230)
            $longItems = New-Object System.Collections.Generic.List[object]
            [void]$longItems.Add((New-PlanItem $longDir 'a.pdf' 'SOP-QA-001' '偏差处理规程' '.pdf' 'label'))
            Update-RenamePlan $longItems (New-Object 'System.Collections.Generic.HashSet[string]')
            Assert-True '路径过长' $longItems[0].PathTooLong
            Assert-False '过长不能命名' (Test-CanRename $longItems[0])

            $turnOnly = New-Object System.Collections.Generic.List[object]
            $readyName = 'SOP-QA-001' + '  ' + '偏差处理规程.pdf'
            $ready = New-PlanItem 'C:\scan' $readyName 'SOP-QA-001' '偏差处理规程' '.pdf' 'label'
            $ready.LandscapePages = 2
            [void]$turnOnly.Add($ready)
            Update-RenamePlan $turnOnly (New-Object 'System.Collections.Generic.HashSet[string]')
            Assert-True '已命名但含横版可转正' (Test-CanRename $turnOnly[0])
            $turnOnly[0].LandscapePages = 0
            Update-RenamePlan $turnOnly (New-Object 'System.Collections.Generic.HashSet[string]')
            Assert-False '已命名且无横版不能再改' (Test-CanRename $turnOnly[0])
        }
    }

    foreach ($case in $cases) {
        try {
            & $case.Run
        }
        catch {
            [void]$script:TestFailures.Add(('{0} 抛错: {1}' -f $case.Name, $_.Exception.Message))
        }
    }

    $turnFailed = Invoke-PageTurnSelfTest
    $totalFailed = [int]$script:TestFailures.Count + [int]$turnFailed
    if ($totalFailed -gt 0) {
        foreach ($failure in $script:TestFailures) { Write-Host $failure }
        Write-Host ('自检失败 {0} 项' -f $totalFailed)
        return $totalFailed
    }
    return 0
}

if ($SelfTest) {
    $failed = Invoke-SelfTest
    if ($failed -gt 0) { exit 1 }
    Write-Host 'SelfTest passed'
    exit 0
}

function Initialize-WinRt {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $null = [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
    $null = [Windows.Storage.FileAccessMode, Windows.Storage, ContentType = WindowsRuntime]
    $null = [Windows.Storage.Streams.IRandomAccessStream, Windows.Storage.Streams, ContentType = WindowsRuntime]
    $null = [Windows.Storage.Streams.InMemoryRandomAccessStream, Windows.Storage.Streams, ContentType = WindowsRuntime]
    $null = [Windows.Storage.Streams.DataWriter, Windows.Storage.Streams, ContentType = WindowsRuntime]
    $null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics.Imaging, ContentType = WindowsRuntime]
    $null = [Windows.Graphics.Imaging.BitmapTransform, Windows.Graphics.Imaging, ContentType = WindowsRuntime]
    $null = [Windows.Graphics.Imaging.SoftwareBitmap, Windows.Graphics.Imaging, ContentType = WindowsRuntime]
    $null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
    $null = [Windows.Globalization.Language, Windows.Globalization, ContentType = WindowsRuntime]
    $null = [Windows.Data.Pdf.PdfDocument, Windows.Data.Pdf, ContentType = WindowsRuntime]
    $null = [Windows.Data.Pdf.PdfPageRenderOptions, Windows.Data.Pdf, ContentType = WindowsRuntime]

    $script:AsTaskGeneric = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    } | Select-Object -First 1
    $script:AsTaskAction = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncAction'
    } | Select-Object -First 1
    if (-not $script:AsTaskGeneric -or -not $script:AsTaskAction) {
        throw '这台电脑的 Windows 组件不完整，无法使用自带的文字识别。'
    }
}

function Await-WinRt {
    param($Operation, [Type]$ResultType)
    $method = $script:AsTaskGeneric.MakeGenericMethod($ResultType)
    $task = $method.Invoke($null, @($Operation))
    $null = $task.Wait(-1)
    if ($task.IsFaulted) { throw $task.Exception.GetBaseException() }
    return $task.Result
}

function Await-Action {
    param($Action)
    $task = $script:AsTaskAction.Invoke($null, @($Action))
    $null = $task.Wait(-1)
    if ($task.IsFaulted) { throw $task.Exception.GetBaseException() }
}

function Invoke-AsyncMethod {
    param($Instance, [string]$MethodName, [object[]]$Arguments, [Type]$ResultType)
    $count = 0
    if ($null -ne $Arguments) { $count = $Arguments.Count }
    $method = $null
    foreach ($candidate in $Instance.GetType().GetMethods()) {
        if ($candidate.Name -eq $MethodName -and $candidate.GetParameters().Count -eq $count) {
            $method = $candidate
            break
        }
    }
    if (-not $method) { throw "无法调用 $MethodName" }
    $invokeArgs = $null
    if ($count -gt 0) { $invokeArgs = $Arguments }
    $operation = $method.Invoke($Instance, $invokeArgs)
    if ($ResultType) { return Await-WinRt $operation $ResultType }
    Await-Action $operation
    return $null
}

function Get-ChineseOcrEngine {
    $available = @([Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages)
    $preferred = @('zh-CN', 'zh-Hans-CN', 'zh-Hans', 'zh-SG', 'zh')
    foreach ($tag in $preferred) {
        $language = $available | Where-Object { $_.LanguageTag -eq $tag } | Select-Object -First 1
        if ($language) {
            $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($language)
            if ($engine) { return $engine }
        }
    }
    foreach ($language in $available) {
        if ($language.LanguageTag -like 'zh*') {
            $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($language)
            if ($engine) { return $engine }
        }
    }
    return $null
}

function Convert-OcrResult {
    param($Result)
    $words = New-Object System.Collections.Generic.List[object]
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($line in $Result.Lines) {
        [void]$lines.Add([string]$line.Text)
        foreach ($word in $line.Words) {
            $rect = $word.BoundingRect
            [void]$words.Add([pscustomobject]@{
                Text = [string]$word.Text
                X    = [double]$rect.X
                Y    = [double]$rect.Y
                W    = [double]$rect.Width
                H    = [double]$rect.Height
            })
        }
    }
    $text = ($lines -join "`r`n")
    if ($words.Count -eq 0 -and $text) {
        $y = 0.0
        foreach ($line in $lines) {
            if (-not $line.Trim()) { continue }
            [void]$words.Add([pscustomobject]@{
                Text = [string]$line
                X    = 0.0
                Y    = $y
                W    = [double]($line.Length * 18)
                H    = 24.0
            })
            $y += 32
        }
    }
    if ($text.Length -gt 4000) { $text = $text.Substring(0, 4000) }
    return [pscustomobject]@{ Text = $text; Words = $words }
}

function Invoke-OcrBitmap {
    param($Bitmap)
    $format = $Bitmap.BitmapPixelFormat
    $bgra = [Windows.Graphics.Imaging.BitmapPixelFormat]::Bgra8
    $gray = [Windows.Graphics.Imaging.BitmapPixelFormat]::Gray8
    $owned = $Bitmap
    if ($format -ne $bgra -and $format -ne $gray) {
        $owned = [Windows.Graphics.Imaging.SoftwareBitmap]::Convert(
            $Bitmap,
            $bgra,
            [Windows.Graphics.Imaging.BitmapAlphaMode]::Premultiplied)
        $Bitmap.Dispose()
    }
    try {
        $result = Invoke-AsyncMethod $script:OcrEngine 'RecognizeAsync' @($owned) ([Windows.Media.Ocr.OcrResult])
        return Convert-OcrResult $result
    }
    finally {
        if ($owned) { $owned.Dispose() }
    }
}

function Read-OcrFromDecoder {
    param($Decoder)
    $maxDim = [int][Windows.Media.Ocr.OcrEngine]::MaxImageDimension
    $target = [Math]::Min(2200, $maxDim - 8)
    $width = [double]$Decoder.PixelWidth
    $height = [double]$Decoder.PixelHeight
    $long = [Math]::Max($width, $height)
    if ($long -le 0) { throw '图片没有有效尺寸' }
    $scale = 1.0
    if ($long -gt $target) { $scale = $target / $long }
    if ($long * $scale -lt 80) { $scale = 80 / $long }
    $transform = New-Object Windows.Graphics.Imaging.BitmapTransform
    $transform.ScaledWidth = [uint32][Math]::Max(1, [Math]::Round($width * $scale))
    $transform.ScaledHeight = [uint32][Math]::Max(1, [Math]::Round($height * $scale))
    $bitmap = Invoke-AsyncMethod $Decoder 'GetSoftwareBitmapAsync' @(
        [Windows.Graphics.Imaging.BitmapPixelFormat]::Bgra8,
        [Windows.Graphics.Imaging.BitmapAlphaMode]::Premultiplied,
        $transform,
        [Windows.Graphics.Imaging.ExifOrientationMode]::RespectExifOrientation,
        [Windows.Graphics.Imaging.ColorManagementMode]::DoNotColorManage
    ) ([Windows.Graphics.Imaging.SoftwareBitmap])
    return Invoke-OcrBitmap $bitmap
}

function Read-PdfFirstPage {
    param([string]$Path)
    $full = [System.IO.Path]::GetFullPath($Path)
    $file = Await-WinRt ([Windows.Storage.StorageFile]::GetFileFromPathAsync($full)) ([Windows.Storage.StorageFile])
    $pdf = Await-WinRt ([Windows.Data.Pdf.PdfDocument]::LoadFromFileAsync($file)) ([Windows.Data.Pdf.PdfDocument])
    if ([int]$pdf.PageCount -lt 1) { throw 'PDF 没有页面' }
    $page = $pdf.GetPage(0)
    $stream = New-Object Windows.Storage.Streams.InMemoryRandomAccessStream
    try {
        $options = New-Object Windows.Data.Pdf.PdfPageRenderOptions
        $size = $page.Size
        $width = [double]$size.Width
        $height = [double]$size.Height
        if ($width -lt 1) { $width = 1 }
        if ($height -lt 1) { $height = 1 }
        $target = 2000.0
        $maxDim = [double][Windows.Media.Ocr.OcrEngine]::MaxImageDimension
        if ($target -gt ($maxDim - 16)) { $target = $maxDim - 16 }
        if ($width -ge $height) { $destW = $target }
        else { $destW = $target * ($width / $height) }
        $options.DestinationWidth = [uint32][Math]::Max(40, [Math]::Round($destW))
        $rendered = $false
        foreach ($method in $page.GetType().GetMethods()) {
            if ($method.Name -eq 'RenderToStreamAsync' -and $method.GetParameters().Count -eq 2) {
                Await-Action ($method.Invoke($page, @($stream, $options)))
                $rendered = $true
                break
            }
        }
        if (-not $rendered) { Await-Action ($page.RenderToStreamAsync($stream)) }
        $stream.Seek(0) | Out-Null
        $decoder = Await-WinRt ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
        try {
            $bitmap = Await-WinRt ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
        }
        catch {
            $bitmap = Invoke-AsyncMethod $decoder 'GetSoftwareBitmapAsync' @(
                [Windows.Graphics.Imaging.BitmapPixelFormat]::Bgra8,
                [Windows.Graphics.Imaging.BitmapAlphaMode]::Premultiplied
            ) ([Windows.Graphics.Imaging.SoftwareBitmap])
        }
        return Invoke-OcrBitmap $bitmap
    }
    finally {
        if ($page) { $page.Dispose() }
        if ($stream) { $stream.Dispose() }
    }
}

function Read-ImageFirstPage {
    param([string]$Path)
    $full = [System.IO.Path]::GetFullPath($Path)
    $file = Await-WinRt ([Windows.Storage.StorageFile]::GetFileFromPathAsync($full)) ([Windows.Storage.StorageFile])
    $stream = Await-WinRt ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
    try {
        $decoder = Await-WinRt ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
        return Read-OcrFromDecoder $decoder
    }
    finally {
        if ($stream) { $stream.Dispose() }
    }
}

function Write-BytesToRandomAccessStream {
    param([byte[]]$Bytes)
    $stream = New-Object Windows.Storage.Streams.InMemoryRandomAccessStream
    $writer = New-Object Windows.Storage.Streams.DataWriter ($stream.GetOutputStreamAt(0))
    $write = [Windows.Storage.Streams.DataWriter].GetMethod('WriteBytes')
    $null = $write.Invoke($writer, (, $Bytes))
    $null = Await-WinRt ($writer.StoreAsync()) ([UInt32])
    $null = Await-WinRt ($writer.FlushAsync()) ([bool])
    $null = $writer.DetachStream()
    $writer.Dispose()
    $stream.Seek(0) | Out-Null
    return $stream
}

function Read-ImageWithDrawing {
    param([string]$Path)
    Add-Type -AssemblyName System.Drawing
    $fs = $null
    $source = $null
    $bitmap = $null
    $graphics = $null
    $memory = $null
    try {
        $fs = [System.IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
        $source = [System.Drawing.Image]::FromStream($fs, $false, $false)
        try { $null = $source.SelectActiveFrame([System.Drawing.Imaging.FrameDimension]::Page, 0) } catch {}
        $maxDim = 2200
        try {
            $ocrMax = [int][Windows.Media.Ocr.OcrEngine]::MaxImageDimension
            if ($ocrMax -gt 32) { $maxDim = [Math]::Min(2200, $ocrMax - 8) }
        }
        catch {}
        $width = [double]$source.Width
        $height = [double]$source.Height
        $long = [Math]::Max($width, $height)
        if ($long -le 0) { throw '图片没有有效尺寸' }
        $scale = 1.0
        if ($long -gt $maxDim) { $scale = $maxDim / $long }
        if ($long * $scale -lt 80) { $scale = 80 / $long }
        $newW = [int][Math]::Max(1, [Math]::Round($width * $scale))
        $newH = [int][Math]::Max(1, [Math]::Round($height * $scale))
        $bitmap = New-Object System.Drawing.Bitmap $newW, $newH, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $graphics.DrawImage($source, 0, 0, $newW, $newH)
        $memory = New-Object System.IO.MemoryStream
        $bitmap.Save($memory, [System.Drawing.Imaging.ImageFormat]::Png)
        $bytes = $memory.ToArray()
        $stream = Write-BytesToRandomAccessStream $bytes
        try {
            $decoder = Await-WinRt ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
            $software = Await-WinRt ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
            return Invoke-OcrBitmap $software
        }
        finally {
            if ($stream) { $stream.Dispose() }
        }
    }
    finally {
        if ($graphics) { $graphics.Dispose() }
        if ($bitmap) { $bitmap.Dispose() }
        if ($source) { $source.Dispose() }
        if ($memory) { $memory.Dispose() }
        if ($fs) { $fs.Dispose() }
    }
}

function Read-FirstPageOcr {
    param([string]$Path)
    $ext = [System.IO.Path]::GetExtension($Path).ToLowerInvariant()
    if ($ext -eq '.pdf') { return Read-PdfFirstPage $Path }
    $firstError = $null
    try { return Read-ImageFirstPage $Path }
    catch { $firstError = $_.Exception.Message }
    try { return Read-ImageWithDrawing $Path }
    catch {
        $second = $_.Exception.Message
        throw ("无法读取首页。{0} {1}" -f $firstError, $second)
    }
}

function Read-RandomAccessBytes {
    param($Stream)
    $Stream.Seek(0) | Out-Null
    $size = [int]$Stream.Size
    if ($size -le 0) { return (New-Object byte[] 0) }
    $reader = New-Object Windows.Storage.Streams.DataReader ($Stream.GetInputStreamAt(0))
    $loaded = Await-WinRt ($reader.LoadAsync([uint32]$size)) ([uint32])
    $bytes = New-Object byte[] ([int]$loaded)
    $method = [Windows.Storage.Streams.DataReader].GetMethod('ReadBytes')
    $null = $method.Invoke($reader, (, $bytes))
    $reader.Dispose()
    return $bytes
}

function New-DrawingBitmapFromBytes {
    param([byte[]]$Bytes)
    Add-Type -AssemblyName System.Drawing
    $memory = New-Object System.IO.MemoryStream(, $Bytes)
    $temp = [System.Drawing.Bitmap]::FromStream($memory)
    $clone = New-Object System.Drawing.Bitmap $temp
    $temp.Dispose()
    $memory.Dispose()
    return $clone
}

function Get-PdfPageDrawing {
    param([string]$Path, [int]$PageIndex)
    $full = [System.IO.Path]::GetFullPath($Path)
    $file = Await-WinRt ([Windows.Storage.StorageFile]::GetFileFromPathAsync($full)) ([Windows.Storage.StorageFile])
    $pdf = Await-WinRt ([Windows.Data.Pdf.PdfDocument]::LoadFromFileAsync($file)) ([Windows.Data.Pdf.PdfDocument])
    if ([int]$PageIndex -ge [int]$pdf.PageCount) { throw 'PDF 没有这一页' }
    $page = $pdf.GetPage([uint32]$PageIndex)
    $stream = New-Object Windows.Storage.Streams.InMemoryRandomAccessStream
    try {
        $options = New-Object Windows.Data.Pdf.PdfPageRenderOptions
        $size = $page.Size
        $width = [double]$size.Width
        $height = [double]$size.Height
        if ($width -lt 1) { $width = 1 }
        if ($height -lt 1) { $height = 1 }
        $target = 1600.0
        try {
            $maxDim = [double][Windows.Media.Ocr.OcrEngine]::MaxImageDimension
            if ($target -gt ($maxDim - 16)) { $target = $maxDim - 16 }
        }
        catch {}
        if ($width -ge $height) { $destW = $target }
        else { $destW = $target * ($width / $height) }
        $options.DestinationWidth = [uint32][Math]::Max(40, [Math]::Round($destW))
        $rendered = $false
        foreach ($method in $page.GetType().GetMethods()) {
            if ($method.Name -eq 'RenderToStreamAsync' -and $method.GetParameters().Count -eq 2) {
                Await-Action ($method.Invoke($page, @($stream, $options)))
                $rendered = $true
                break
            }
        }
        if (-not $rendered) { Await-Action ($page.RenderToStreamAsync($stream)) }
        return New-DrawingBitmapFromBytes (Read-RandomAccessBytes $stream)
    }
    finally {
        if ($page) { $page.Dispose() }
        if ($stream) { $stream.Dispose() }
    }
}

function Get-ImagePageDrawing {
    param([string]$Path, [int]$PageIndex)
    Add-Type -AssemblyName System.Drawing
    $fs = [System.IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
    $source = [System.Drawing.Image]::FromStream($fs, $false, $false)
    try {
        try { $null = $source.SelectActiveFrame([System.Drawing.Imaging.FrameDimension]::Page, $PageIndex) } catch {}
        return (New-Object System.Drawing.Bitmap $source)
    }
    finally {
        if ($source) { $source.Dispose() }
        if ($fs) { $fs.Dispose() }
    }
}

function Get-BitmapUprightScore {
    param($Bitmap)
    if (-not $script:OcrEngine) { return 0 }
    $memory = New-Object System.IO.MemoryStream
    try {
        $Bitmap.Save($memory, [System.Drawing.Imaging.ImageFormat]::Png)
        $stream = Write-BytesToRandomAccessStream ($memory.ToArray())
        try {
            $decoder = Await-WinRt ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
            $software = Await-WinRt ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
            $ocr = Invoke-OcrBitmap $software
            return [int](Get-UprightTextScore $ocr.Words)
        }
        finally { if ($stream) { $stream.Dispose() } }
    }
    finally { if ($memory) { $memory.Dispose() } }
}

function Get-UprightDeltaForPath {
    param([string]$Path)
    $pages = @(Get-DocumentPageInfo $Path)
    $index = -1
    foreach ($page in $pages) {
        if ($page.Landscape) { $index = [int]$page.Index; break }
    }
    if ($index -lt 0) { return 0 }
    $bitmap = $null
    $clockwise = $null
    $counter = $null
    try {
        $ext = [System.IO.Path]::GetExtension($Path).ToLowerInvariant()
        if ($ext -eq '.pdf') { $bitmap = Get-PdfPageDrawing $Path $index }
        else { $bitmap = Get-ImagePageDrawing $Path $index }
        if ($null -eq $bitmap) { return 90 }
        $score0 = 0
        try { $score0 = Get-BitmapUprightScore $bitmap } catch { $score0 = 0 }
        if ($score0 -ge 12) { return 0 }
        $clockwise = $bitmap.Clone()
        $counter = $bitmap.Clone()
        $clockwise.RotateFlip([System.Drawing.RotateFlipType]::Rotate90FlipNone)
        $counter.RotateFlip([System.Drawing.RotateFlipType]::Rotate270FlipNone)
        $score90 = 0
        $score270 = 0
        try { $score90 = Get-BitmapUprightScore $clockwise } catch { $score90 = 0 }
        try { $score270 = Get-BitmapUprightScore $counter } catch { $score270 = 0 }
        return [int](Select-TurnFromScores $score0 $score90 $score270)
    }
    catch { return 90 }
    finally {
        if ($clockwise) { $clockwise.Dispose() }
        if ($counter) { $counter.Dispose() }
        if ($bitmap) { $bitmap.Dispose() }
    }
}

function Get-LogTurns {
    param($Entry)
    if ($null -eq $Entry) { return @() }
    $prop = $Entry.PSObject.Properties['turns']
    if (-not $prop -or $null -eq $prop.Value) { return @() }
    return @($prop.Value)
}

function Restore-ScanTurns {
    param([string]$Path, $Turns)
    $notes = @($Turns)
    $pdfNotes = @($notes | Where-Object { $_ -and [string]$_.Kind -eq 'pdf' })
    $imageNotes = @($notes | Where-Object { $_ -and [string]$_.Kind -eq 'image' })
    if ($pdfNotes.Count -gt 0) { Restore-PdfFileRotations $Path $pdfNotes }
    if ($imageNotes.Count -gt 0) { Restore-RasterTurns $Path $imageNotes }
}

function Get-ShortError {
    param($ErrorRecord)
    $message = ''
    if ($ErrorRecord.Exception -and $ErrorRecord.Exception.Message) { $message = $ErrorRecord.Exception.Message }
    elseif ($ErrorRecord) { $message = [string]$ErrorRecord }
    $message = ($message -split '\r?\n')[0]
    if ($message.Length -gt 80) { $message = $message.Substring(0, 80) }
    return $message
}

function Save-JsonFile {
    param([string]$Path, $Object)
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent | Out-Null
    }
    $json = $Object | ConvertTo-Json -Depth 6
    $utf8 = New-Object System.Text.UTF8Encoding $true
    [System.IO.File]::WriteAllText($Path, $json, $utf8)
}

function Read-Settings {
    $path = Join-Path (Get-ToolRoot) 'settings.json'
    $settings = [pscustomobject]@{
        lastFolder         = ''
        includeSubfolders  = $false
        codeLabels         = ($script:DefaultCodeLabels -join '，')
        nameLabels         = ($script:DefaultNameLabels -join '，')
        rotateLandscape    = $true
    }
    if (-not (Test-Path -LiteralPath $path)) { return $settings }
    try {
        $json = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($json.lastFolder) { $settings.lastFolder = [string]$json.lastFolder }
        if ($null -ne $json.includeSubfolders) { $settings.includeSubfolders = [bool]$json.includeSubfolders }
        if ($json.codeLabels) { $settings.codeLabels = [string]$json.codeLabels }
        if ($json.nameLabels) { $settings.nameLabels = [string]$json.nameLabels }
        if ($null -ne $json.rotateLandscape) { $settings.rotateLandscape = [bool]$json.rotateLandscape }
    }
    catch {}
    return $settings
}

function Save-Settings {
    if (-not $script:Ui) { return }
    $settings = [pscustomobject]@{
        lastFolder        = [string]$script:Ui.Folder.Text
        includeSubfolders = [bool]$script:Ui.Subfolders.Checked
        codeLabels        = [string]$script:Ui.CodeLabels.Text
        nameLabels        = [string]$script:Ui.NameLabels.Text
        rotateLandscape   = [bool]$script:Ui.Rotate.Checked
    }
    try { Save-JsonFile (Join-Path (Get-ToolRoot) 'settings.json') $settings } catch {}
}

function Get-ActiveLabelArray {
    param([string]$Text, [string[]]$Defaults)
    $list = Split-LabelList $Text
    if ($list.Count -eq 0) { return @($Defaults) }
    return @($list.ToArray())
}

function Set-RowColor {
    param($Row, [string]$Status)
    $color = [System.Drawing.Color]::FromArgb(255, 235, 238)
    if ($Status -like '命名成功*' -or $Status -like '已转正*' -or $Status -eq '横版保持原样') { $color = [System.Drawing.Color]::FromArgb(232, 245, 233) }
    elseif ($Status -eq '已识别' -or $Status -eq '手工填写') { $color = [System.Drawing.Color]::White }
    elseif ($Status -eq '已是该文件名') { $color = [System.Drawing.Color]::FromArgb(245, 245, 245) }
    elseif ($Status -like '名称按字号*') { $color = [System.Drawing.Color]::FromArgb(255, 248, 225) }
    $Row.DefaultCellStyle.BackColor = $color
}

function Write-ItemRow {
    param($Row, $Item)
    $Row.Cells['use'].Value = [bool]$Item.Selected
    $Row.Cells['old'].Value = [string]$Item.OldName
    $Row.Cells['code'].Value = [string]$Item.Code
    $Row.Cells['name'].Value = [string]$Item.Name
    $Row.Cells['new'].Value = [string]$Item.NewName
    $shown = [string]$Item.Status
    if ($shown -notlike '命名成功*' -and $shown -notlike '已转正*' -and $shown -notlike '*横版保持*') {
        if ([int]$Item.LandscapePages -gt 0) { $shown = $shown + '，含横版 ' + [int]$Item.LandscapePages + ' 页' }
    }
    $Row.Cells['status'].Value = $shown
    $Row.Cells['new'].ToolTipText = '文件编码和文件名称之间是两个空格'
    Set-RowColor $Row $Item.Status
}

function Update-AllRows {
    $script:SuppressGrid = $true
    try {
        foreach ($row in $script:Ui.Grid.Rows) {
            if ($row.IsNewRow) { continue }
            if ($null -ne $row.Tag) { Write-ItemRow $row $row.Tag }
        }
    }
    finally { $script:SuppressGrid = $false }
    Update-Summary
}

function Update-Summary {
    $total = $script:Items.Count
    $ready = 0
    $guess = 0
    $chosen = 0
    foreach ($item in $script:Items) {
        if ($item.Status -eq '已识别') { $ready++ }
        if ($item.Status -like '名称按字号*') { $guess++ }
        if ($item.Selected -and (Test-CanRename $item)) { $chosen++ }
    }
    if (-not $script:Busy) {
        $script:Ui.Status.Text = "共 $total 个    已识别 $ready    需核对 $guess    勾选可命名 $chosen"
    }
}

function Show-Box {
    param([string]$Text, [string]$Icon)
    $buttons = [System.Windows.Forms.MessageBoxButtons]::OK
    $icon = [System.Windows.Forms.MessageBoxIcon]::Information
    if ($Icon -eq 'Warning') { $icon = [System.Windows.Forms.MessageBoxIcon]::Warning }
    if ($Icon -eq 'Question') {
        $buttons = [System.Windows.Forms.MessageBoxButtons]::YesNo
        $icon = [System.Windows.Forms.MessageBoxIcon]::Question
    }
    return [System.Windows.Forms.MessageBox]::Show($Text, '扫描件批量命名', $buttons, $icon)
}

function Build-ExistingSet {
    param([string]$Folder, [bool]$Recurse)
    $set = New-Object 'System.Collections.Generic.HashSet[string]'
    $files = Get-ChildItem -LiteralPath $Folder -File -Recurse:$Recurse -ErrorAction SilentlyContinue
    foreach ($file in @($files)) {
        [void]$set.Add((Get-PlanKey $file.DirectoryName $file.Name))
    }
    return $set
}

function Ensure-OcrEngine {
    if (-not $script:WinRtReady) {
        Initialize-WinRt
        $script:WinRtReady = $true
    }
    if (-not $script:OcrEngine) {
        $script:OcrEngine = Get-ChineseOcrEngine
    }
    if (-not $script:OcrEngine) {
        $help = @"
这台电脑还不能识别中文。

请打开 Windows 设置：
时间和语言 → 语言和区域 → 中文(简体) → 语言选项
找到「光学字符识别」，点下载。

如果还没有中文(简体)，先点「添加语言」，添加时勾选「光学字符识别」。

下载完成后再点「识别首页」。识别在本机完成，扫描件不会上传。
"@
        Show-Box $help 'Warning' | Out-Null
        return $false
    }
    return $true
}

function Show-MainForm {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()
    try { [System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false) } catch {}
    try {
        Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
public static class ScanRenameDpi {
    [DllImport("user32.dll")]
    public static extern bool SetProcessDPIAware();
}
'@ -ErrorAction Stop
        [void][ScanRenameDpi]::SetProcessDPIAware()
    }
    catch {}

    $font = $null
    try { $font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9) }
    catch { $font = New-Object System.Drawing.Font('Microsoft Sans Serif', 9) }

    $form = New-Object System.Windows.Forms.Form
    $form.Text = '扫描件批量命名'
    $form.StartPosition = 'CenterScreen'
    $form.ClientSize = New-Object System.Drawing.Size(1160, 760)
    $form.MinimumSize = New-Object System.Drawing.Size(980, 640)
    $form.Font = $font

    $top = New-Object System.Windows.Forms.Panel
    $top.Size = New-Object System.Drawing.Size(1160, 200)
    $top.Dock = 'Fill'

    $lblFolder = New-Object System.Windows.Forms.Label
    $lblFolder.Text = '文件夹'
    $lblFolder.Location = New-Object System.Drawing.Point(12, 16)
    $lblFolder.Size = New-Object System.Drawing.Size(68, 24)
    $txtFolder = New-Object System.Windows.Forms.TextBox
    $txtFolder.Location = New-Object System.Drawing.Point(84, 14)
    $txtFolder.Size = New-Object System.Drawing.Size(960, 28)
    $txtFolder.Anchor = 'Top,Left,Right'
    $btnBrowse = New-Object System.Windows.Forms.Button
    $btnBrowse.Text = '浏览'
    $btnBrowse.Location = New-Object System.Drawing.Point(1052, 12)
    $btnBrowse.Size = New-Object System.Drawing.Size(88, 30)
    $btnBrowse.Anchor = 'Top,Right'

    $lblCode = New-Object System.Windows.Forms.Label
    $lblCode.Text = '编码标签'
    $lblCode.Location = New-Object System.Drawing.Point(12, 54)
    $lblCode.Size = New-Object System.Drawing.Size(68, 24)
    $txtCode = New-Object System.Windows.Forms.TextBox
    $txtCode.Location = New-Object System.Drawing.Point(84, 50)
    $txtCode.Size = New-Object System.Drawing.Size(390, 28)
    $lblName = New-Object System.Windows.Forms.Label
    $lblName.Text = '名称标签'
    $lblName.Location = New-Object System.Drawing.Point(486, 54)
    $lblName.Size = New-Object System.Drawing.Size(68, 24)
    $txtName = New-Object System.Windows.Forms.TextBox
    $txtName.Location = New-Object System.Drawing.Point(556, 50)
    $txtName.Size = New-Object System.Drawing.Size(390, 28)
    $chkSub = New-Object System.Windows.Forms.CheckBox
    $chkSub.Text = '包含子文件夹'
    $chkSub.Location = New-Object System.Drawing.Point(960, 52)
    $chkSub.Size = New-Object System.Drawing.Size(160, 24)
    $chkSub.Anchor = 'Top,Right'

    $lblHint = New-Object System.Windows.Forms.Label
    $lblHint.Text = "新文件名 = 文件编码 + 两个空格 + 文件名称。只识别首页。勾选后，命名时把横版页面转成竖版。请先核对再命名，不会覆盖已有文件。双击原文件名可打开扫描件。"
    $lblHint.Location = New-Object System.Drawing.Point(12, 88)
    $lblHint.Size = New-Object System.Drawing.Size(1130, 40)
    $lblHint.Anchor = 'Top,Left,Right'
    $lblHint.ForeColor = [System.Drawing.Color]::FromArgb(70, 70, 70)

    $btnRecognize = New-Object System.Windows.Forms.Button
    $btnRecognize.Text = '识别首页'
    $btnRecognize.Location = New-Object System.Drawing.Point(12, 142)
    $btnRecognize.Size = New-Object System.Drawing.Size(100, 32)
    $btnStop = New-Object System.Windows.Forms.Button
    $btnStop.Text = '停止'
    $btnStop.Location = New-Object System.Drawing.Point(120, 142)
    $btnStop.Size = New-Object System.Drawing.Size(70, 32)
    $btnStop.Enabled = $false
    $btnRename = New-Object System.Windows.Forms.Button
    $btnRename.Text = '按预览命名'
    $btnRename.Location = New-Object System.Drawing.Point(198, 142)
    $btnRename.Size = New-Object System.Drawing.Size(110, 32)
    $btnUndo = New-Object System.Windows.Forms.Button
    $btnUndo.Text = '撤销上次命名'
    $btnUndo.Location = New-Object System.Drawing.Point(316, 142)
    $btnUndo.Size = New-Object System.Drawing.Size(120, 32)
    $btnExport = New-Object System.Windows.Forms.Button
    $btnExport.Text = '导出预览'
    $btnExport.Location = New-Object System.Drawing.Point(444, 142)
    $btnExport.Size = New-Object System.Drawing.Size(100, 32)
    $btnAll = New-Object System.Windows.Forms.Button
    $btnAll.Text = '全选可命名'
    $btnAll.Location = New-Object System.Drawing.Point(552, 142)
    $btnAll.Size = New-Object System.Drawing.Size(110, 32)
    $btnNone = New-Object System.Windows.Forms.Button
    $btnNone.Text = '全不选'
    $btnNone.Location = New-Object System.Drawing.Point(670, 142)
    $btnNone.Size = New-Object System.Drawing.Size(80, 32)
    $chkTurn = New-Object System.Windows.Forms.CheckBox
    $chkTurn.Text = '横版页面转为竖版'
    $chkTurn.Location = New-Object System.Drawing.Point(760, 146)
    $chkTurn.Size = New-Object System.Drawing.Size(180, 24)
    $chkTurn.Checked = $true

    $top.Controls.AddRange(@($lblFolder, $txtFolder, $btnBrowse, $lblCode, $txtCode, $lblName, $txtName, $chkSub, $lblHint, $btnRecognize, $btnStop, $btnRename, $btnUndo, $btnExport, $btnAll, $btnNone, $chkTurn))

    $grid = New-Object System.Windows.Forms.DataGridView
    $grid.Dock = 'Fill'
    $grid.AllowUserToAddRows = $false
    $grid.AllowUserToDeleteRows = $false
    $grid.RowHeadersVisible = $false
    $grid.SelectionMode = 'FullRowSelect'
    $grid.MultiSelect = $false
    $grid.AutoSizeColumnsMode = 'Fill'
    $grid.Font = $font
    $grid.RowTemplate.Height = 28
    $grid.BackgroundColor = [System.Drawing.Color]::White
    $grid.BorderStyle = 'None'

    $colUse = New-Object System.Windows.Forms.DataGridViewCheckBoxColumn
    $colUse.Name = 'use'
    $colUse.HeaderText = '命名'
    $colUse.FillWeight = 8
    $colOld = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $colOld.Name = 'old'
    $colOld.HeaderText = '原文件名'
    $colOld.ReadOnly = $true
    $colOld.FillWeight = 22
    $colCode = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $colCode.Name = 'code'
    $colCode.HeaderText = '文件编码'
    $colCode.FillWeight = 16
    $colTitle = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $colTitle.Name = 'name'
    $colTitle.HeaderText = '文件名称'
    $colTitle.FillWeight = 24
    $colNew = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $colNew.Name = 'new'
    $colNew.HeaderText = '新文件名'
    $colNew.ReadOnly = $true
    $colNew.FillWeight = 28
    $colStatus = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $colStatus.Name = 'status'
    $colStatus.HeaderText = '说明'
    $colStatus.ReadOnly = $true
    $colStatus.FillWeight = 18
    [void]$grid.Columns.Add($colUse)
    [void]$grid.Columns.Add($colOld)
    [void]$grid.Columns.Add($colCode)
    [void]$grid.Columns.Add($colTitle)
    [void]$grid.Columns.Add($colNew)
    [void]$grid.Columns.Add($colStatus)

    $bottom = New-Object System.Windows.Forms.Panel
    $bottom.Size = New-Object System.Drawing.Size(1160, 170)
    $bottom.Dock = 'Fill'
    $lblOcr = New-Object System.Windows.Forms.Label
    $lblOcr.Text = '选中文件的首页文字'
    $lblOcr.Location = New-Object System.Drawing.Point(12, 6)
    $lblOcr.Size = New-Object System.Drawing.Size(400, 22)
    $txtOcr = New-Object System.Windows.Forms.TextBox
    $txtOcr.Location = New-Object System.Drawing.Point(12, 28)
    $txtOcr.Size = New-Object System.Drawing.Size(1136, 96)
    $txtOcr.Multiline = $true
    $txtOcr.ReadOnly = $true
    $txtOcr.ScrollBars = 'Both'
    $txtOcr.Anchor = 'Top,Bottom,Left,Right'
    $txtOcr.WordWrap = $false
    $lblStatus = New-Object System.Windows.Forms.Label
    $lblStatus.Text = '请选择复印机扫描件所在的文件夹，然后点「识别首页」。'
    $lblStatus.Location = New-Object System.Drawing.Point(12, 128)
    $lblStatus.Size = New-Object System.Drawing.Size(1136, 22)
    $lblStatus.Anchor = 'Bottom,Left,Right'
    $progress = New-Object System.Windows.Forms.ProgressBar
    $progress.Location = New-Object System.Drawing.Point(12, 150)
    $progress.Size = New-Object System.Drawing.Size(1136, 12)
    $progress.Anchor = 'Bottom,Left,Right'
    $progress.Minimum = 0
    $progress.Maximum = 1
    $bottom.Controls.AddRange(@($lblOcr, $txtOcr, $lblStatus, $progress))

    $table = New-Object System.Windows.Forms.TableLayoutPanel
    $table.Dock = 'Fill'
    $table.ColumnCount = 1
    $table.RowCount = 3
    [void]$table.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    [void]$table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 200)))
    [void]$table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    [void]$table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 170)))
    $table.Controls.Add($top, 0, 0)
    $table.Controls.Add($grid, 0, 1)
    $table.Controls.Add($bottom, 0, 2)
    $form.Controls.Add($table)

    $script:Ui = @{
        Form       = $form
        Folder     = $txtFolder
        Subfolders = $chkSub
        CodeLabels = $txtCode
        NameLabels = $txtName
        Grid       = $grid
        Ocr        = $txtOcr
        Status     = $lblStatus
        Progress   = $progress
        Recognize  = $btnRecognize
        Rename     = $btnRename
        Stop       = $btnStop
        Rotate     = $chkTurn
    }
    $script:Items = New-Object System.Collections.Generic.List[object]
    $script:Existing = New-Object 'System.Collections.Generic.HashSet[string]'
    $script:Busy = $false
    $script:Cancel = $false
    $script:SuppressGrid = $false
    $script:OcrEngine = $null

    $saved = Read-Settings
    $txtFolder.Text = $saved.lastFolder
    $chkSub.Checked = [bool]$saved.includeSubfolders
    $txtCode.Text = $saved.codeLabels
    $txtName.Text = $saved.nameLabels
    $chkTurn.Checked = [bool]$saved.rotateLandscape

    $btnBrowse.Add_Click({
        $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
        $dialog.Description = '选择复印机扫描件所在的文件夹'
        $dialog.ShowNewFolderButton = $false
        if ($script:Ui.Folder.Text -and (Test-Path -LiteralPath $script:Ui.Folder.Text)) {
            $dialog.SelectedPath = $script:Ui.Folder.Text
        }
        if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $script:Ui.Folder.Text = $dialog.SelectedPath
        }
    })

    $btnStop.Add_Click({ $script:Cancel = $true })

    $script:Ui.Grid.Add_CurrentCellDirtyStateChanged({
        if ($script:Ui.Grid.IsCurrentCellDirty) {
            [void]$script:Ui.Grid.CommitEdit([System.Windows.Forms.DataGridViewDataErrorContexts]::Commit)
        }
    })

    $script:Ui.Grid.Add_CellValueChanged({
        param($sender, $e)
        if ($script:SuppressGrid) { return }
        if ($e.RowIndex -lt 0) { return }
        if ($script:Ui.Grid.Columns[$e.ColumnIndex].Name -ne 'use') { return }
        $row = $script:Ui.Grid.Rows[$e.RowIndex]
        if ($null -eq $row.Tag) { return }
        $row.Tag.Selected = [bool]$row.Cells['use'].Value
        if ($row.Tag.Selected -and -not (Test-CanRename $row.Tag)) {
            $row.Tag.Selected = $false
            $script:SuppressGrid = $true
            $row.Cells['use'].Value = $false
            $script:SuppressGrid = $false
        }
        Update-Summary
    })

    $script:Ui.Grid.Add_CellEndEdit({
        param($sender, $e)
        if ($e.RowIndex -lt 0) { return }
        $row = $script:Ui.Grid.Rows[$e.RowIndex]
        $item = $row.Tag
        if ($null -eq $item) { return }
        $column = $script:Ui.Grid.Columns[$e.ColumnIndex].Name
        if ($column -ne 'code' -and $column -ne 'name') { return }
        $code = (([string]$row.Cells['code'].Value) -replace '\s+', '')
        $name = (([string]$row.Cells['name'].Value) -replace '\s+', ' ').Trim()
        if ($code -eq [string]$item.Code -and $name -eq [string]$item.Name) { return }
        $item.Code = $code
        $item.Name = $name
        $item.Source = 'manual'
        $item.Error = $null
        $item.Renamed = $false
        Update-RenamePlan $script:Items $script:Existing
        foreach ($one in $script:Items) {
            if (-not (Test-CanRename $one)) { $one.Selected = $false }
        }
        if (Test-CanRename $item) { $item.Selected = $true }
        Update-AllRows
    })

    $script:Ui.Grid.Add_SelectionChanged({
        if ($script:Ui.Grid.SelectedRows.Count -lt 1) { return }
        $item = $script:Ui.Grid.SelectedRows[0].Tag
        if ($null -eq $item) { $script:Ui.Ocr.Text = ''; return }
        $script:Ui.Ocr.Text = [string]$item.OcrText
    })

    $script:Ui.Grid.Add_CellDoubleClick({
        param($sender, $e)
        if ($e.RowIndex -lt 0) { return }
        if ($script:Ui.Grid.Columns[$e.ColumnIndex].Name -ne 'old') { return }
        $item = $script:Ui.Grid.Rows[$e.RowIndex].Tag
        if ($item -and (Test-Path -LiteralPath $item.FullPath)) {
            Start-Process -FilePath $item.FullPath
        }
    })

    $btnAll.Add_Click({
        foreach ($item in $script:Items) {
            $item.Selected = (Test-CanRename $item)
        }
        Update-AllRows
    })
    $btnNone.Add_Click({
        foreach ($item in $script:Items) { $item.Selected = $false }
        Update-AllRows
    })
    $chkTurn.Add_CheckedChanged({
        if ($script:Busy) { return }
        foreach ($item in $script:Items) {
            if ($item.Selected -and -not (Test-CanRename $item)) { $item.Selected = $false }
        }
        Update-AllRows
    })

    $btnRecognize.Add_Click({
        if ($script:Busy) { return }
        $folder = $script:Ui.Folder.Text.Trim()
        if (-not $folder -or -not (Test-Path -LiteralPath $folder -PathType Container)) {
            Show-Box '请先选择存放扫描件的文件夹。' 'Warning' | Out-Null
            return
        }
        $script:Busy = $true
        $script:Cancel = $false
        $script:Ui.Recognize.Enabled = $false
        $script:Ui.Rename.Enabled = $false
        $script:Ui.Stop.Enabled = $true
        try {
            if (-not (Ensure-OcrEngine)) { return }
            $codeLabels = Get-ActiveLabelArray $script:Ui.CodeLabels.Text $script:DefaultCodeLabels
            $nameLabels = Get-ActiveLabelArray $script:Ui.NameLabels.Text $script:DefaultNameLabels
            $recurse = [bool]$script:Ui.Subfolders.Checked
            $exts = @('.pdf', '.tif', '.tiff', '.jpg', '.jpeg', '.png', '.bmp')
            $files = @(Get-ChildItem -LiteralPath $folder -File -Recurse:$recurse | Where-Object {
                $exts -contains $_.Extension.ToLowerInvariant()
            } | Sort-Object FullName)
            $script:Items = New-Object System.Collections.Generic.List[object]
            $script:Existing = Build-ExistingSet $folder $recurse
            $script:SuppressGrid = $true
            $script:Ui.Grid.Rows.Clear()
            $script:SuppressGrid = $false
            $script:Ui.Ocr.Text = ''
            if ($files.Count -eq 0) {
                Show-Box '这个文件夹里没有 PDF、TIFF、JPG、PNG 或 BMP 扫描件。' 'Warning' | Out-Null
                Update-Summary
                return
            }
            $script:Ui.Progress.Maximum = $files.Count
            $script:Ui.Progress.Value = 0
            $index = 0
            foreach ($file in $files) {
                if ($script:Cancel -or $script:Ui.Form.IsDisposed) { break }
                $index++
                $script:Ui.Status.Text = "正在识别 $index/$($files.Count)：$($file.Name)"
                $script:Ui.Progress.Value = [Math]::Min($script:Ui.Progress.Maximum, $index)
                [System.Windows.Forms.Application]::DoEvents()
                $item = New-PlanItem $file.DirectoryName $file.Name '' '' $file.Extension 'none'
                $item.FullPath = $file.FullName
                if ($file.Length -eq 0) {
                    $item.Error = '文件是空的'
                }
                else {
                    try { $item.LandscapePages = [int](Get-LandscapePageCount $file.FullName) } catch { $item.LandscapePages = 0 }
                    try {
                        $ocr = Read-FirstPageOcr $file.FullName
                        $item.OcrText = [string]$ocr.Text
                        $identity = Get-DocumentIdentity -Words $ocr.Words -CodeLabels $codeLabels -NameLabels $nameLabels
                        if ($identity.Code) { $item.Code = [string]$identity.Code }
                        if ($identity.Name) { $item.Name = [string]$identity.Name }
                        if ($identity.Code -and $identity.Name -and $identity.NameGuessed) { $item.Source = 'guess' }
                        elseif ($identity.Code -and $identity.Name) { $item.Source = 'label' }
                        else { $item.Source = 'none' }
                    }
                    catch {
                        $item.Error = '无法识别：' + (Get-ShortError $_)
                    }
                }
                [void]$script:Items.Add($item)
                if (($index % 3) -eq 0) { [System.Windows.Forms.Application]::DoEvents() }
            }
            Update-RenamePlan $script:Items $script:Existing
            foreach ($item in $script:Items) {
                $item.Selected = ($item.Status -eq '已识别')
                if (-not $item.Selected -and $item.Status -eq '已是该文件名' -and (Test-CanRename $item)) {
                    $item.Selected = $true
                }
            }
            $script:SuppressGrid = $true
            try {
                $script:Ui.Grid.Rows.Clear()
                foreach ($item in $script:Items) {
                    $rowIndex = $script:Ui.Grid.Rows.Add()
                    $row = $script:Ui.Grid.Rows[$rowIndex]
                    $row.Tag = $item
                    Write-ItemRow $row $item
                }
            }
            finally { $script:SuppressGrid = $false }
            Update-Summary
        }
        catch {
            if (-not $script:Ui.Form.IsDisposed) { Show-Box $_.Exception.Message 'Warning' | Out-Null }
        }
        finally {
            $script:Busy = $false
            if ($script:Ui -and -not $script:Ui.Form.IsDisposed) {
                $script:Ui.Stop.Enabled = $false
                $script:Ui.Recognize.Enabled = $true
                $script:Ui.Rename.Enabled = $true
                Update-Summary
                if ($script:Cancel) { $script:Ui.Status.Text = '已停止。' + $script:Ui.Status.Text }
            }
        }
    })

    $btnRename.Add_Click({
        if ($script:Busy) { return }
        $targets = @($script:Items | Where-Object { $_.Selected -and (Test-CanRename $_) })
        if ($targets.Count -eq 0) {
            Show-Box '没有可以命名的文件。请先识别，核对编码和名称，并勾选要改名的行。' 'Warning' | Out-Null
            return
        }
        $preview = New-Object System.Collections.Generic.List[string]
        $shown = 0
        foreach ($item in $targets) {
            if ($shown -ge 5) { break }
            [void]$preview.Add('「' + $item.NewName + '」')
            $shown++
        }
        $more = ''
        if ($targets.Count -gt 5) { $more = "`r`n……共 $($targets.Count) 个" }
        $renameCount = 0
        $turnCount = 0
        foreach ($item in $targets) {
            if (-not $item.AlreadyNamed) { $renameCount++ }
            if ((Test-RotateEnabled) -and [int]$item.LandscapePages -gt 0) { $turnCount++ }
        }
        $question = '将处理 ' + $targets.Count + ' 个文件。'
        if ($renameCount -gt 0) {
            $question = $question + ' 其中 ' + $renameCount + ' 个会按预览改名，编码和名称之间是两个空格，不会覆盖已有文件。'
        }
        if ($turnCount -gt 0) {
            $question = $question + ' ' + $turnCount + ' 个含横版页面：文字侧过来的会转成竖版，文字已经横排的保持不动。'
        }
        $question = $question + "`r`n`r`n" + ($preview -join "`r`n") + $more + "`r`n`r`n确定继续吗？"
        $answer = Show-Box $question 'Question'
        if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { return }

        $script:Busy = $true
        $script:Cancel = $false
        $script:Ui.Recognize.Enabled = $false
        $script:Ui.Rename.Enabled = $false
        $script:Ui.Stop.Enabled = $true
        $done = New-Object System.Collections.Generic.List[object]
        $logPath = Join-Path (Join-Path (Get-ToolRoot) '命名记录') (('命名_{0}.json' -f (Get-Date).ToString('yyyyMMdd_HHmmss')))
        try {
            $step = 0
            $script:Ui.Progress.Maximum = $targets.Count
            $script:Ui.Progress.Value = 0
            foreach ($item in $targets) {
                if ($script:Cancel -or $script:Ui.Form.IsDisposed) { break }
                $step++
                $script:Ui.Status.Text = "正在处理 $step/$($targets.Count)：$($item.OldName)"
                $script:Ui.Progress.Value = $step
                [System.Windows.Forms.Application]::DoEvents()
                if (-not (Test-CanRename $item)) { continue }
                $from = [string]$item.FullPath
                $turns = @()
                $turnError = ''
                $kept = $false
                if ((Test-RotateEnabled) -and [int]$item.LandscapePages -gt 0) {
                    try {
                        $delta = 90
                        try { $delta = [int](Get-UprightDeltaForPath $from) } catch { $delta = 90 }
                        if ($delta -eq 0) { $kept = $true }
                        else {
                            $ext = [System.IO.Path]::GetExtension($from).ToLowerInvariant()
                            if ($ext -eq '.pdf') { $turns = @(Set-PdfFilePortrait $from $delta) }
                            else { $turns = @(Set-RasterFilePortrait $from $delta) }
                        }
                    }
                    catch { $turnError = Get-ShortError $_ }
                }
                try {
                    $to = $from
                    $didRename = $false
                    if (-not $item.AlreadyNamed) {
                        $destination = [System.IO.Path]::Combine($item.Directory, $item.NewName)
                        if (Test-Path -LiteralPath $destination) { throw '目标文件已经存在' }
                        $previousName = $item.OldName
                        Rename-Item -LiteralPath $from -NewName $item.NewName
                        $to = $destination
                        $didRename = $true
                        $item.FullPath = $destination
                        $item.OldName = $item.NewName
                        $item.Renamed = $true
                        [void]$script:Existing.Remove((Get-PlanKey $item.Directory $previousName))
                        [void]$script:Existing.Add((Get-PlanKey $item.Directory $item.NewName))
                    }
                    $item.Selected = $false
                    $item.Error = $null
                    $turned = @($turns).Count
                    if ($didRename -and $turnError) { $item.Status = '命名成功，未能转正：' + $turnError }
                    elseif ($didRename -and $turned -gt 0) { $item.Status = '命名成功，已转正 ' + $turned + ' 页' }
                    elseif ($didRename -and $kept) { $item.Status = '命名成功，横版保持原样' }
                    elseif ($didRename) { $item.Status = '命名成功' }
                    elseif ($turned -gt 0) { $item.Status = '已转正 ' + $turned + ' 页' }
                    elseif ($turnError) { $item.Status = '未能转正：' + $turnError }
                    elseif ($kept) { $item.Status = '横版保持原样' }
                    if ($didRename -or $turned -gt 0) {
                        $entry = [pscustomobject]@{ from = $from; to = $to }
                        if ($turned -gt 0) { $entry | Add-Member -NotePropertyName turns -NotePropertyValue @($turns) -Force }
                        [void]$done.Add($entry)
                        Save-JsonFile $logPath ([pscustomobject]@{
                            time    = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
                            undone  = $false
                            entries = @($done.ToArray())
                        })
                    }
                }
                catch {
                    if (@($turns).Count -gt 0) {
                        $entry = [pscustomobject]@{ from = $from; to = $from }
                        $entry | Add-Member -NotePropertyName turns -NotePropertyValue @($turns) -Force
                        [void]$done.Add($entry)
                        Save-JsonFile $logPath ([pscustomobject]@{
                            time    = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
                            undone  = $false
                            entries = @($done.ToArray())
                        })
                    }
                    $extra = ''
                    if (@($turns).Count -gt 0) { $extra = '。页面已转动，可点撤销转回' }
                    $item.Error = '命名失败：' + (Get-ShortError $_) + $extra
                    $item.Status = $item.Error
                }
            }
            Update-AllRows
            $script:Ui.Status.Text = '处理完成。成功 ' + $done.Count + ' 个。记录在「命名记录」文件夹。'
        }
        catch {
            Show-Box $_.Exception.Message 'Warning' | Out-Null
        }
        finally {
            $script:Busy = $false
            if ($script:Ui -and -not $script:Ui.Form.IsDisposed) {
                $script:Ui.Stop.Enabled = $false
                $script:Ui.Recognize.Enabled = $true
                $script:Ui.Rename.Enabled = $true
            }
        }
    })

    $btnUndo.Add_Click({
        if ($script:Busy) { return }
        $dir = Join-Path (Get-ToolRoot) '命名记录'
        if (-not (Test-Path -LiteralPath $dir)) {
            Show-Box '还没有可以撤销的命名记录。' 'Information' | Out-Null
            return
        }
        $logs = @(Get-ChildItem -LiteralPath $dir -Filter '命名_*.json' | Sort-Object Name -Descending)
        $picked = $null
        $pickedFile = $null
        foreach ($log in $logs) {
            try {
                $obj = Get-Content -LiteralPath $log.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            }
            catch { continue }
            if ($obj.undone) { continue }
            $picked = $obj
            $pickedFile = $log
            break
        }
        if (-not $picked) {
            Show-Box '还没有可以撤销的命名记录。' 'Information' | Out-Null
            return
        }
        $entries = @($picked.entries)
        $turnFiles = 0
        foreach ($entry in $entries) {
            if ((Get-LogTurns $entry).Count -gt 0) { $turnFiles++ }
        }
        $undoText = '撤销 ' + $picked.time + ' 的 ' + $entries.Count + ' 个文件？'
        if ($turnFiles -gt 0) { $undoText = $undoText + ' 转过的页面会转回去。' }
        $answer = Show-Box $undoText 'Question'
        if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        $restored = 0
        $skipped = 0
        for ($i = $entries.Count - 1; $i -ge 0; $i--) {
            $entry = $entries[$i]
            $from = [string]$entry.from
            $to = [string]$entry.to
            $notes = @(Get-LogTurns $entry)
            $wantRename = ($from -ne $to)
            $path = $null
            $ok = $true
            if ($wantRename) {
                if ((Test-Path -LiteralPath $to) -and -not (Test-Path -LiteralPath $from)) {
                    try {
                        Rename-Item -LiteralPath $to -NewName ([System.IO.Path]::GetFileName($from))
                        $path = $from
                        $fromDir = [System.IO.Path]::GetDirectoryName($from)
                        $toDir = [System.IO.Path]::GetDirectoryName($to)
                        [void]$script:Existing.Remove((Get-PlanKey $toDir ([System.IO.Path]::GetFileName($to))))
                        [void]$script:Existing.Add((Get-PlanKey $fromDir ([System.IO.Path]::GetFileName($from))))
                        foreach ($item in $script:Items) {
                            if ($item.FullPath -eq $to) {
                                $item.FullPath = $from
                                $item.OldName = [System.IO.Path]::GetFileName($from)
                                $item.Renamed = $false
                                $item.Selected = $false
                            }
                        }
                    }
                    catch { $ok = $false }
                }
                elseif (Test-Path -LiteralPath $from) { $path = $from }
                else { $ok = $false }
            }
            elseif (Test-Path -LiteralPath $to) { $path = $to }
            else { $ok = $false }
            if ($notes.Count -gt 0) {
                if ($path) {
                    try { Restore-ScanTurns $path (, $notes) }
                    catch { $ok = $false }
                }
                else { $ok = $false }
            }
            if ($ok) { $restored++ } else { $skipped++ }
        }
        $picked.undone = $true
        Save-JsonFile $pickedFile.FullName $picked
        Update-RenamePlan $script:Items $script:Existing
        Update-AllRows
        Show-Box "已撤销 $restored 个。跳过 $skipped 个。" 'Information' | Out-Null
    })

    $btnExport.Add_Click({
        if ($script:Items.Count -eq 0) {
            Show-Box '还没有预览可以导出。' 'Information' | Out-Null
            return
        }
        $dialog = New-Object System.Windows.Forms.SaveFileDialog
        $dialog.Filter = 'CSV (*.csv)|*.csv'
        $dialog.FileName = '扫描件命名预览.csv'
        if ($dialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
        $lines = New-Object System.Collections.Generic.List[string]
        [void]$lines.Add('"原文件名","文件编码","文件名称","新文件名","说明","完整路径"')
        foreach ($item in $script:Items) {
            $fields = @($item.OldName, $item.Code, $item.Name, $item.NewName, $item.Status, $item.FullPath)
            $quoted = @()
            foreach ($field in $fields) {
                $quoted += '"' + ([string]$field -replace '"', '""') + '"'
            }
            [void]$lines.Add($quoted -join ',')
        }
        $utf8 = New-Object System.Text.UTF8Encoding $true
        [System.IO.File]::WriteAllText($dialog.FileName, ($lines -join "`r`n"), $utf8)
        $script:Ui.Status.Text = '预览已导出。'
    })

    $form.Add_FormClosing({ Save-Settings })
    [void]$form.ShowDialog()
}

if ($env:OS -ne 'Windows_NT') {
    Write-Error '扫描件批量命名只能在 Windows 10 或 Windows 11 上运行。'
    exit 2
}

try {
    Show-MainForm
    exit 0
}
catch {
    try {
        $log = Join-Path (Get-ToolRoot) 'startup-error.log'
        $utf8 = New-Object System.Text.UTF8Encoding $true
        [System.IO.File]::WriteAllText($log, ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + "`r`n" + $_.ToString()), $utf8)
    }
    catch {}
    $shown = $false
    try {
        Add-Type -AssemblyName System.Windows.Forms
        [void][System.Windows.Forms.MessageBox]::Show(
            ("软件没能打开。`r`n`r`n{0}`r`n`r`n详情已写到同目录的 startup-error.log" -f $_.Exception.Message),
            '扫描件批量命名')
        $shown = $true
    }
    catch {}
    if ($shown) { exit 2 }
    Write-Error $_
    exit 1
}
