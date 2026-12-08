param(
    [string]$HtmlPath = "",
    [int]$Port = 0,
    [switch]$NoBrowser,
    [string]$ConvertInput = "",
    [string]$ConvertOutput = ""
)

$ErrorActionPreference = "Stop"
if ($env:SystemRoot) {
    & "$env:SystemRoot\System32\chcp.com" 65001 | Out-Null
    [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false
}

function Get-PageHtml {
    if ($HtmlPath -and (Test-Path -LiteralPath $HtmlPath)) {
        return [IO.File]::ReadAllText((Resolve-Path -LiteralPath $HtmlPath), [Text.Encoding]::UTF8)
    }
    $self = $PSCommandPath
    if (-not $self) { $self = $MyInvocation.MyCommand.Path }
    if ($self -and (Test-Path -LiteralPath $self)) {
        $raw = [IO.File]::ReadAllText($self, [Text.Encoding]::UTF8)
        $marker = "###HTML_B64###"
        $idx = $raw.LastIndexOf($marker)
        if ($idx -ge 0) {
            $b64 = ($raw.Substring($idx + $marker.Length) -replace "\s", "")
            if ($b64 -match "^[A-Za-z0-9+/=]+$" -and $b64.Length -gt 100) {
                return [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64))
            }
        }
        $beside = Join-Path (Split-Path -Parent $self) "记录查阅副本.html"
        if (Test-Path -LiteralPath $beside) {
            return [IO.File]::ReadAllText($beside, [Text.Encoding]::UTF8)
        }
    }
    throw "找不到操作页面。"
}

function Test-LocalRequest($request) {
    $remote = $request.RemoteEndPoint.Address
    return $remote.Equals([Net.IPAddress]::Loopback) -or $remote.Equals([Net.IPAddress]::IPv6Loopback)
}

function Write-Bytes($response, $status, $contentType, [byte[]]$body) {
    $response.StatusCode = $status
    $response.ContentType = $contentType
    $response.ContentLength64 = $body.LongLength
    if ($body.Length -gt 0) {
        $response.OutputStream.Write($body, 0, $body.Length)
    }
}

function Write-Text($response, $status, [string]$message) {
    Write-Bytes $response $status "text/plain; charset=utf-8" ([Text.Encoding]::UTF8.GetBytes($message))
}

function Convert-WithCom($progId, $src, $dst) {
    try {
        $app = New-Object -ComObject $progId
    } catch {
        return $false
    }
    $doc = $null
    try {
        try { $app.Visible = $true } catch {}
        try { $app.DisplayAlerts = 0 } catch {}
        try { $app.AutomationSecurity = 3 } catch {}
        $doc = $app.Documents.Open($src, $false, $true, $false)
        try {
            $doc.SaveAs2($dst, 12)
        } catch {
            $format = 12
            $doc.SaveAs([ref]$dst, [ref]$format)
        }
        if (-not (Test-Path -LiteralPath $dst)) {
            throw "没有生成 docx。"
        }
        return $true
    } finally {
        if ($doc) {
            try { $doc.Close($false) } catch {}
        }
        try { $app.Quit() } catch {}
    }
}

function Find-Soffice {
    foreach ($name in @("soffice", "soffice.bin")) {
        $cmd = Get-Command $name -ErrorAction SilentlyContinue
        if ($cmd) { return $cmd.Source }
    }
    foreach ($path in @(
        "C:\Program Files\LibreOffice\program\soffice.exe",
        "C:\Program Files (x86)\LibreOffice\program\soffice.exe"
    )) {
        if (Test-Path -LiteralPath $path) { return $path }
    }
    return $null
}

function Convert-WithLibreOffice($src, $dir, $dst) {
    $soffice = Find-Soffice
    if (-not $soffice) { return $false }
    $profile = Join-Path $dir "profile"
    New-Item -ItemType Directory -Path $profile | Out-Null
    $uri = (New-Object System.Uri $profile).AbsoluteUri
    $stdout = Join-Path $dir "soffice.log"
    $stderr = Join-Path $dir "soffice.err"
    $proc = Start-Process -FilePath $soffice -Wait -PassThru -NoNewWindow -RedirectStandardOutput $stdout -RedirectStandardError $stderr -ArgumentList @(
        "--headless", "--norestore", "--nolockcheck", "--nologo",
        "-env:UserInstallation=$uri",
        "--convert-to", "docx",
        "--outdir", $dir,
        $src
    )
    $produced = Join-Path $dir ([IO.Path]::GetFileNameWithoutExtension($src) + ".docx")
    if ($proc.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $produced)) {
        $detail = ""
        if (Test-Path -LiteralPath $stderr) { $detail = [IO.File]::ReadAllText($stderr) }
        throw "LibreOffice 转换失败。$detail"
    }
    return $produced
}

function Get-SafeLeaf([string]$token) {
    if (-not $token) { return "source.doc" }
    $token = $token.Replace("-", "+").Replace("_", "/")
    switch ($token.Length % 4) {
        2 { $token += "==" }
        3 { $token += "=" }
    }
    try {
        $text = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($token))
    } catch {
        return "source.doc"
    }
    $text = [IO.Path]::GetFileName($text)
    if (-not $text) { return "source.doc" }
    foreach ($char in [IO.Path]::GetInvalidFileNameChars()) {
        $text = $text.Replace([string]$char, "_")
    }
    return $text
}

function Convert-LocalFile([string]$src, [string]$dst) {
    $errors = New-Object System.Collections.Generic.List[string]
    foreach ($prog in @("kwps.Application", "wps.Application", "Word.Application")) {
        $registered = $false
        try { $registered = $null -ne [Type]::GetTypeFromProgID($prog) } catch { $registered = $false }
        if (-not $registered) { continue }
        try {
            if (Convert-WithCom $prog $src $dst) { return }
        } catch {
            $errors.Add($_.Exception.Message) | Out-Null
        }
    }
    $dir = Split-Path -Parent $dst
    $produced = Convert-WithLibreOffice $src $dir $dst
    if ($produced -and (Test-Path -LiteralPath $produced)) {
        if ($produced -ne $dst) {
            Copy-Item -LiteralPath $produced -Destination $dst -Force
        }
        return
    }
    $tail = ""
    if ($errors.Count -gt 0) { $tail = [Environment]::NewLine + $errors[$errors.Count - 1] }
    throw ("本机 Word 或 WPS 没有打开这个文件。请确认文件没有密码。如果弹出了窗口，先点确定。" + $tail)
}

function Convert-DocBytes([byte[]]$inputBytes, [string]$leaf) {
    if ($inputBytes.Length -ge 2 -and $inputBytes[0] -eq 0x50 -and $inputBytes[1] -eq 0x4B) {
        return $inputBytes
    }
    $ext = [IO.Path]::GetExtension($leaf)
    if (-not $ext) { $ext = ".doc" }
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("record-trim-" + [guid]::NewGuid().ToString("n"))
    New-Item -ItemType Directory -Path $dir | Out-Null
    try {
        $src = Join-Path $dir ("source" + $ext)
        $dst = Join-Path $dir "converted.docx"
        $log = Join-Path $dir "error.txt"
        [IO.File]::WriteAllBytes($src, $inputBytes)
        $shell = (Get-Process -Id $PID).Path
        $argList = New-Object System.Collections.Generic.List[string]
        $argList.Add("-NoProfile")
        if ($env:SystemRoot) { $argList.Add("-STA") }
        $argList.Add("-ExecutionPolicy")
        $argList.Add("Bypass")
        $argList.Add("-File")
        $argList.Add($PSCommandPath)
        $argList.Add("-ConvertInput")
        $argList.Add($src)
        $argList.Add("-ConvertOutput")
        $argList.Add($dst)
        $start = @{
            FilePath = $shell
            ArgumentList = $argList
            PassThru = $true
        }
        if ($env:SystemRoot) { $start.WindowStyle = "Hidden" }
        $proc = Start-Process @start
        if (-not $proc.WaitForExit(180000)) {
            try { $proc.Kill() } catch {}
            throw "打开时间太长，已停止。请用 Word 或 WPS 自己打开一次这个文件，处理弹出的提示后再拖进来。黑色窗口要留着。"
        }
        if (Test-Path -LiteralPath $dst) {
            return [IO.File]::ReadAllBytes($dst)
        }
        $detail = ""
        if (Test-Path -LiteralPath $log) { $detail = [IO.File]::ReadAllText($log) }
        if (-not $detail) { $detail = "转换进程已退出，没有生成 docx。" }
        throw $detail
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Read-RequestBody($request) {
    $limit = 80MB
    if ($request.ContentLength64 -gt $limit) {
        throw "文件超过 80 MB，请分开处理。"
    }
    $memory = New-Object IO.MemoryStream
    $buffer = New-Object byte[] 65536
    $stream = $request.InputStream
    while (($count = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
        if ($memory.Length + $count -gt $limit) {
            throw "文件超过 80 MB，请分开处理。"
        }
        $memory.Write($buffer, 0, $count)
    }
    return $memory.ToArray()
}

function Handle-Request($context, [string]$page) {
    $request = $context.Request
    $response = $context.Response
    try {
        if (-not (Test-LocalRequest $request)) {
            Write-Text $response 403 "只接受本机访问。"
            return
        }
        $path = $request.Url.AbsolutePath
        if ($request.HttpMethod -eq "GET" -and ($path -eq "/" -or $path -eq "/index.html")) {
            $response.Headers["Cache-Control"] = "no-store"
            Write-Bytes $response 200 "text/html; charset=utf-8" ([Text.Encoding]::UTF8.GetBytes($page))
            return
        }
        if ($request.HttpMethod -eq "POST" -and $path -eq "/api/doc-to-docx") {
            $converted = Convert-DocBytes (Read-RequestBody $request) (Get-SafeLeaf $request.QueryString["name"])
            Write-Bytes $response 200 "application/vnd.openxmlformats-officedocument.wordprocessingml.document" $converted
            return
        }
        Write-Text $response 404 "没有这个地址。"
    } catch {
        try { Write-Text $response 400 $_.Exception.Message } catch {}
    } finally {
        try { $response.Close() } catch {}
    }
}

if ($ConvertInput) {
    try {
        Convert-LocalFile $ConvertInput $ConvertOutput
        exit 0
    } catch {
        $log = Join-Path (Split-Path -Parent $ConvertOutput) "error.txt"
        try { [IO.File]::WriteAllText($log, $_.Exception.Message) } catch {}
        exit 1
    }
}

if ($Port -le 0) {
    $tcp = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback, 0)
    $tcp.Start()
    $Port = $tcp.LocalEndpoint.Port
    $tcp.Stop()
}

$page = Get-PageHtml
$listener = New-Object Net.HttpListener
$listener.Prefixes.Add("http://127.0.0.1:$Port/")
$listener.Start()
[Console]::Out.WriteLine("PORT=$Port")
[Console]::Out.Flush()
Write-Host "记录查阅副本已打开： http://127.0.0.1:$Port/"
Write-Host "只要 Word 或 WPS 能打开，就可以拖进来。文件只在这台电脑上处理，不会传到外网。"
Write-Host "用完后关闭这个窗口。"
if (-not $NoBrowser) {
    Start-Process "http://127.0.0.1:$Port/"
}

try {
    while ($listener.IsListening) {
        $context = $listener.GetContext()
        Handle-Request $context $page
    }
} finally {
    try { $listener.Stop() } catch {}
    try { $listener.Close() } catch {}
}
