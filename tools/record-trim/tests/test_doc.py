"""旧版 doc 先在本机转成 docx，再按原来的分节去掉首页和末页。"""

from __future__ import annotations

import base64
import io
import shutil
import subprocess
import tempfile
import time
import unittest
import urllib.request
import zipfile
from pathlib import Path

from record_trim.core import analyze_bytes
from record_trim.sample_doc import demo_bytes

ROOT = Path(__file__).resolve().parents[1]


class DocConversionTests(unittest.TestCase):
    def test_local_server_keeps_middle_header(self) -> None:
        if shutil.which("pwsh") is None or shutil.which("soffice") is None:
            self.skipTest("没有 PowerShell 或 LibreOffice")
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            source = root / "demo.docx"
            source.write_bytes(demo_bytes())
            profile = root / "profile"
            profile.mkdir()
            subprocess.run(
                [
                    "soffice",
                    f"-env:UserInstallation={profile.as_uri()}",
                    "--headless",
                    "--norestore",
                    "--nolockcheck",
                    "--nologo",
                    "--convert-to",
                    "doc",
                    "--outdir",
                    str(root),
                    str(source),
                ],
                check=True,
                capture_output=True,
                text=True,
            )
            legacy = root / "demo.doc"
            self.assertTrue(legacy.is_file())
            server = subprocess.Popen(
                [
                    "pwsh",
                    "-NoProfile",
                    "-File",
                    str(ROOT / "local_server.ps1"),
                    "-HtmlPath",
                    str(ROOT / "记录查阅副本.html"),
                    "-NoBrowser",
                ],
                cwd=ROOT,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
            )
            try:
                port = None
                deadline = time.time() + 20
                while time.time() < deadline and port is None:
                    line = server.stdout.readline() if server.stdout is not None else ""
                    if not line:
                        break
                    if line.startswith("PORT="):
                        port = int(line.split("=", 1)[1])
                self.assertIsNotNone(port)
                request = urllib.request.Request(
                    f"http://127.0.0.1:{port}/api/doc-to-docx",
                    data=legacy.read_bytes(),
                    method="POST",
                )
                with urllib.request.urlopen(request, timeout=60) as response:
                    converted = response.read()
                self.assertTrue(converted.startswith(b"PK"))
                analysis = analyze_bytes(converted)
                self.assertEqual(
                    [section.header_preview for section in analysis.sections],
                    ["签名页页眉", "批记录页眉", "变更页页眉"],
                )
                rtf = ("{\\rtf1\\ansi\\pard RECORD-BODY-KEEP " + ("pad " * 40) + "\\par}").encode("ascii")
                token = base64.urlsafe_b64encode("异常情况上报记录.doc".encode()).decode().rstrip("=")
                odd_request = urllib.request.Request(
                    f"http://127.0.0.1:{port}/api/doc-to-docx?name={token}",
                    data=rtf,
                    method="POST",
                )
                with urllib.request.urlopen(odd_request, timeout=60) as response:
                    odd = response.read()
                self.assertTrue(odd.startswith(b"PK"))
                package = zipfile.ZipFile(io.BytesIO(odd))
                text = b"\n".join(package.read(item) for item in package.namelist())
                self.assertIn(b"RECORD-BODY-KEEP", text)
            finally:
                server.kill()
                server.wait(timeout=10)
                if server.stdout is not None:
                    server.stdout.close()
