import io
import json
import threading
import unittest
import zipfile
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from record_trim.core import analyze_bytes
from record_trim.sample_doc import demo_bytes
from record_trim.webapp import _parse_multipart, make_server


def encode_multipart(fields, files, boundary="----recordtrimtestboundary7f3a"):
    chunks = []
    for key, value in fields:
        chunks.append(
            (
                f"--{boundary}\r\n"
                f'Content-Disposition: form-data; name="{key}"\r\n\r\n'
                f"{value}\r\n"
            ).encode("utf-8")
        )
    for key, filename, data in files:
        header = (
            f"--{boundary}\r\n"
            f'Content-Disposition: form-data; name="{key}"; filename="{filename}"\r\n'
            f"Content-Type: application/octet-stream\r\n\r\n"
        ).encode("utf-8")
        chunks.append(header + data + b"\r\n")
    chunks.append(f"--{boundary}--\r\n".encode("utf-8"))
    return boundary, b"".join(chunks)


class WebTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.httpd = make_server()
        cls.port = cls.httpd.server_address[1]
        cls.thread = threading.Thread(target=cls.httpd.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.httpd.shutdown()
        cls.httpd.server_close()

    def url(self, path: str) -> str:
        return f"http://127.0.0.1:{self.port}{path}"

    def test_multipart_roundtrip_keeps_docx_bytes(self):
        payload = demo_bytes()
        boundary, body = encode_multipart([], [("file", "原料记录.docx", payload)])
        parts = _parse_multipart(body, f"multipart/form-data; boundary={boundary}")
        self.assertEqual(parts, [("file", "原料记录.docx", payload)])

    def test_page_and_sample_flow(self):
        with urlopen(self.url("/")) as response:
            html = response.read().decode("utf-8")
        self.assertIn("不修改原文件", html)
        self.assertIn("爱数", html)

        with urlopen(self.url("/api/sample-preview")) as response:
            preview = json.loads(response.read().decode("utf-8"))
        self.assertEqual(preview["sections"][1]["headerPreview"], "批记录页眉")
        self.assertTrue(preview["sections"][0]["suggestedDrop"])
        self.assertFalse(preview["sections"][1]["suggestedDrop"])

        request = Request(
            self.url("/api/sample-export"),
            data=json.dumps({"drop": [1, 3]}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        with urlopen(request) as response:
            data = response.read()
            report = json.loads(
                __import__("base64").b64decode(response.headers["X-Trim-Report"]).decode("utf-8")
            )
        self.assertEqual(report["outputName"], "示例记录_查阅.docx")
        self.assertEqual(report["kept"][0]["headerPreview"], "批记录页眉")
        self.assertEqual(analyze_bytes(data).sections[0].header_preview, "批记录页眉")

    def test_upload_preview_export_and_batch(self):
        payload = demo_bytes()
        boundary, body = encode_multipart([], [("file", "原料记录.docx", payload)])
        request = Request(
            self.url("/api/preview"),
            data=body,
            headers={"Content-Type": f"multipart/form-data; boundary={boundary}"},
            method="POST",
        )
        with urlopen(request) as response:
            preview = json.loads(response.read().decode("utf-8"))
        self.assertEqual(preview["sectionCount"], 3)

        boundary, body = encode_multipart(
            [("drop", "1,3")],
            [("file", "原料记录.docx", payload)],
        )
        request = Request(
            self.url("/api/export"),
            data=body,
            headers={"Content-Type": f"multipart/form-data; boundary={boundary}"},
            method="POST",
        )
        with urlopen(request) as response:
            exported = response.read()
        self.assertNotIn("变更页页眉".encode(), exported)
        self.assertEqual(analyze_bytes(exported).sections[0].header_preview, "批记录页眉")

        plan = json.dumps([[1, 3], [1, 3]])
        boundary, body = encode_multipart(
            [("plan", plan)],
            [("file", "原料记录.docx", payload), ("file", "原料记录.docx", payload)],
        )
        request = Request(
            self.url("/api/batch"),
            data=body,
            headers={"Content-Type": f"multipart/form-data; boundary={boundary}"},
            method="POST",
        )
        with urlopen(request) as response:
            archive_bytes = response.read()
        with zipfile.ZipFile(io.BytesIO(archive_bytes)) as archive:
            names = set(archive.namelist())
            log = archive.read("处理记录.txt").decode("utf-8")
            first = archive.read("原料记录_查阅.docx")
            second = archive.read("原料记录_查阅(2).docx")
        self.assertIn("处理记录.txt", names)
        self.assertIn("批记录页眉", log)
        self.assertEqual(analyze_bytes(first).sections[0].header_preview, "批记录页眉")
        self.assertEqual(analyze_bytes(second).sections[0].header_preview, "批记录页眉")

    def test_copy_of_a_copy_is_refused(self):
        boundary, body = encode_multipart(
            [("drop", "1")],
            [("file", "原料记录_查阅.docx", demo_bytes())],
        )
        request = Request(
            self.url("/api/export"),
            data=body,
            headers={"Content-Type": f"multipart/form-data; boundary={boundary}"},
            method="POST",
        )
        with self.assertRaises(HTTPError) as caught:
            urlopen(request)
        self.assertEqual(caught.exception.code, 400)


if __name__ == "__main__":
    unittest.main()
