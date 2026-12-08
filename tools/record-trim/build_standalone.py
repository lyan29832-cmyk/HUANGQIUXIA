"""把页眉处理和页面收成一个可双击打开的 html。用户电脑不需要 Python。"""

from __future__ import annotations

import base64
from pathlib import Path

from record_trim.sample_doc import demo_bytes

ROOT = Path(__file__).resolve().parent
INDEX = ROOT / "record_trim" / "index.html"
TRIM = ROOT / "record_trim" / "trim.js"
PAGE = ROOT / "record_trim" / "page.js"
JSZIP = ROOT / "vendor" / "jszip.min.js"
OUTPUT = ROOT / "记录查阅副本.html"
LAUNCHER = ROOT / "记录查阅副本.bat"
SERVER = ROOT / "local_server.ps1"


def build() -> str:
    index = INDEX.read_text(encoding="utf-8")
    style = index.split("<style>", 1)[1].split("</style>", 1)[0]
    body = index.split("<body>", 1)[1].split("<script>", 1)[0]
    body = body.replace(
        "本工具不修改原文件。",
        "原文件不会被修改。doc 和 docx 都可以。请双击「记录查阅副本.bat」打开，不要在浏览器地址栏里打开程序。",
    )
    jszip = JSZIP.read_text(encoding="utf-8").replace("</script", "<\\/script")
    trim = TRIM.read_text(encoding="utf-8").replace("</script", "<\\/script")
    page = PAGE.read_text(encoding="utf-8").replace("</script", "<\\/script")
    demo = base64.b64encode(demo_bytes()).decode("ascii")
    return f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; img-src data:; form-action 'none'; base-uri 'none'">
  <title>记录查阅副本</title>
  <style>{style}</style>
</head>
<body>
{body}
  <script>
/* JSZip 3.10.2，MIT 许可证。Copyright (c) 2009-2016 Stuart Knightley, David Duponchel, Franz Buchinger, António Afonso. */
{jszip}
  </script>
  <script>
{trim}
  </script>
  <script>
const DEMO_DOCX = "{demo}";
{page}
  </script>
</body>
</html>
"""


def build_launcher(html: str) -> str:
    script = SERVER.read_text(encoding="utf-8")
    payload = script + "\n###HTML_B64###\n" + base64.b64encode(html.encode("utf-8")).decode("ascii") + "\n"
    extractor = """
$p = $env:BATPATH
if (-not $p) { throw "没有找到程序路径。" }
$bytes = [IO.File]::ReadAllBytes($p)
$text = [Text.Encoding]::UTF8.GetString($bytes)
$marker = "###RECORD_TRIM_SCRIPT###"
$i = $text.LastIndexOf($marker)
if ($i -lt 0) { throw "文件不完整。请用 Ctrl+S 重新保存为 记录查阅副本.bat，不要从网页复制文字。" }
$script = $text.Substring($i + $marker.Length).TrimStart([char]13, [char]10)
$out = Join-Path $env:TEMP "record-trim-run.ps1"
$utf8 = New-Object Text.UTF8Encoding $true
[IO.File]::WriteAllText($out, $script, $utf8)
& powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $out
if (-not $?) { exit 1 }
""".strip()
    encoded = base64.b64encode(extractor.encode("utf-16le")).decode("ascii")
    header = f"""@echo off
chcp 65001 >nul
rem 这是程序，不是网页。请按 Ctrl+S，文件名保存为 记录查阅副本.bat，保存类型选“所有文件”，然后双击保存下来的文件。
rem 不要复制页面上的文字。doc 和 docx 都可以。文件只在本机处理，不会传到外网。
echo 正在打开记录查阅副本。doc 和 docx 都可以。
set "BATPATH=%~f0"
powershell -NoProfile -STA -ExecutionPolicy Bypass -EncodedCommand {encoded}
echo.
echo 如果上面有红色错误，请把这个窗口留着。
pause
exit /b
###RECORD_TRIM_SCRIPT###
"""
    return header + payload


def main() -> None:
    html = build()
    OUTPUT.write_text(html, encoding="utf-8")
    LAUNCHER.write_text(build_launcher(html), encoding="utf-8", newline="\r\n")
    print(OUTPUT)
    print(LAUNCHER)


if __name__ == "__main__":
    main()
