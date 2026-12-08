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


def build() -> str:
    index = INDEX.read_text(encoding="utf-8")
    style = index.split("<style>", 1)[1].split("</style>", 1)[0]
    body = index.split("<body>", 1)[1].split("<script>", 1)[0]
    body = body.replace(
        "本工具不修改原文件。",
        "原文件不会被修改。不用安装软件：把本文件复制到任何电脑，用 Edge、Chrome 或 Firefox 打开即可。",
    )
    body = body.replace(
        "文件只在这台电脑上处理，不会上传到外网。",
        "文件只在这台电脑的浏览器里处理。这个页面已禁止联网。",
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
  <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'none'; img-src data:; form-action 'none'; base-uri 'none'">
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


def main() -> None:
    OUTPUT.write_text(build(), encoding="utf-8")
    print(OUTPUT)


if __name__ == "__main__":
    main()
