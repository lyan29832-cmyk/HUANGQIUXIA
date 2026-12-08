"""本机网页：选择记录，生成去掉首页和末页的查阅副本。"""

from __future__ import annotations

import base64
import io
import json
import re
import webbrowser
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import unquote, urlparse

from .core import TrimError, analyze_bytes, copy_name, transform_bytes
from .sample_doc import demo_bytes

MAX_BYTES = 80 * 1024 * 1024
INDEX_PATH = Path(__file__).with_name("index.html")


def make_server(host: str = "127.0.0.1", port: int = 0) -> ThreadingHTTPServer:
    return ThreadingHTTPServer((host, port), Handler)


def serve(host: str = "127.0.0.1", port: int = 8765, open_browser: bool = True) -> None:
    httpd = None
    last_error: OSError | None = None
    for candidate in range(port, port + 20):
        try:
            httpd = make_server(host, candidate)
            port = candidate
            break
        except OSError as exc:
            last_error = exc
    if httpd is None:
        raise SystemExit(f"无法启动本地页面：{last_error}")
    url = f"http://{host}:{port}/"
    print(f"记录查阅副本已打开：{url}")
    print("文件只在这台电脑上处理，不会上传到外网。关闭本窗口即停止。")
    if open_browser:
        webbrowser.open(url)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\n已停止。")
    finally:
        httpd.server_close()


class Handler(BaseHTTPRequestHandler):
    server_version = "RecordTrim/1.0"

    def do_GET(self) -> None:  # noqa: N802
        path = urlparse(self.path).path
        if path == "/":
            html = INDEX_PATH.read_text(encoding="utf-8").encode("utf-8")
            self._send(200, "text/html; charset=utf-8", html)
            return
        if path == "/favicon.ico":
            self.send_response(204)
            self.end_headers()
            return
        if path == "/api/sample-preview":
            try:
                analysis = analyze_bytes(demo_bytes())
            except TrimError as exc:
                self._send_json(400, {"error": str(exc)})
                return
            self._send_json(200, analysis.to_dict())
            return
        self._send_json(404, {"error": "没有这个页面。"})

    def do_POST(self) -> None:  # noqa: N802
        path = urlparse(self.path).path
        try:
            body = self._read_body()
        except TrimError as exc:
            self._send_json(413, {"error": str(exc)})
            return
        try:
            if path == "/api/preview":
                self._preview(body)
            elif path == "/api/export":
                self._export(body)
            elif path == "/api/batch":
                self._batch(body)
            elif path == "/api/sample-export":
                self._sample_export(body)
            else:
                self._send_json(404, {"error": "没有这个功能。"})
        except TrimError as exc:
            self._send_json(400, {"error": str(exc)})
        except (json.JSONDecodeError, ValueError):
            self._send_json(400, {"error": "请求内容无法识别。"})

    def log_message(self, fmt: str, *args) -> None:
        print("%s %s" % (self.address_string(), fmt % args))

    def _read_body(self) -> bytes:
        length = int(self.headers.get("Content-Length", "0"))
        if length < 0 or length > MAX_BYTES:
            raise TrimError("文件太大。请分开处理，单个文件不要超过 80 MB。")
        return self.rfile.read(length)

    def _preview(self, body: bytes) -> None:
        files = _uploaded_files(body, self.headers.get("Content-Type", ""))
        if len(files) != 1:
            raise TrimError("请一次预览一个文件。")
        _filename, data = files[0]
        analysis = analyze_bytes(data)
        self._send_json(200, analysis.to_dict())

    def _export(self, body: bytes) -> None:
        parts = _parse_multipart(body, self.headers.get("Content-Type", ""))
        files = [(name, data) for field, name, data in parts if field == "file"]
        if len(files) != 1:
            raise TrimError("请选择一个 Word 文件。")
        filename, data = files[0]
        output_name = copy_name(filename)
        drop_field = next((data.decode("utf-8") for field, _, data in parts if field == "drop"), "")
        result = transform_bytes(data, _parse_drop(drop_field))
        report = result.to_report()
        report["outputName"] = output_name
        self._send(
            200,
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
            result.data,
            output_name,
            report,
        )

    def _sample_export(self, body: bytes) -> None:
        payload = json.loads(body.decode("utf-8") or "{}")
        drop = {int(item) for item in payload.get("drop", [])}
        output_name = copy_name("示例记录.docx")
        result = transform_bytes(demo_bytes(), drop)
        report = result.to_report()
        report["outputName"] = output_name
        self._send(
            200,
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
            result.data,
            output_name,
            report,
        )

    def _batch(self, body: bytes) -> None:
        parts = _parse_multipart(body, self.headers.get("Content-Type", ""))
        files = [(name, data) for field, name, data in parts if field == "file"]
        plan_raw = next((data for field, _, data in parts if field == "plan"), None)
        if plan_raw is None:
            raise TrimError("没有收到要去掉哪些节的说明。")
        plan = json.loads(plan_raw.decode("utf-8"))
        if not isinstance(plan, list) or len(plan) != len(files):
            raise TrimError("文件和分节选择没有对上，请重新选择后再生成。")
        entries: list[dict] = []
        archive_buf = io.BytesIO()
        used_names: set[str] = set()
        with zipfile.ZipFile(archive_buf, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            for (filename, data), drop_list in zip(files, plan):
                entry: dict = {"source": Path(filename).name}
                try:
                    if not isinstance(drop_list, list):
                        raise TrimError("分节选择不正确。")
                    output_name = _unique_copy_name(filename, used_names)
                    result = transform_bytes(data, {int(item) for item in drop_list})
                    archive.writestr(output_name, result.data)
                    entry.update(
                        {
                            "ok": True,
                            "output": output_name,
                            "warnings": result.warnings,
                            "kept": [section.to_dict() for section in result.kept],
                            "removed": [section.to_dict() for section in result.removed],
                        }
                    )
                except (TrimError, TypeError, ValueError) as exc:
                    message = str(exc) if str(exc) else "无法处理这个文件。"
                    entry.update({"ok": False, "error": message})
                entries.append(entry)
            archive.writestr("处理记录.txt", _batch_log(entries).encode("utf-8"))
        succeeded = [entry for entry in entries if entry.get("ok")]
        if not succeeded:
            self._send_json(400, {"error": "没有生成任何查阅副本。", "files": entries})
            return
        report = {"files": entries, "outputName": "查阅副本.zip"}
        self._send(200, "application/zip", archive_buf.getvalue(), "查阅副本.zip", report)

    def _send(
        self,
        status: int,
        content_type: str,
        payload: bytes,
        download_name: str | None = None,
        report: dict | None = None,
    ) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("Cache-Control", "no-store")
        if download_name:
            self.send_header("Content-Disposition", _content_disposition(download_name))
        if report is not None:
            encoded = base64.b64encode(
                json.dumps(report, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
            ).decode("ascii")
            self.send_header("X-Trim-Report", encoded)
        self.end_headers()
        self.wfile.write(payload)

    def _send_json(self, status: int, payload: dict) -> None:
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self._send(status, "application/json; charset=utf-8", data)


def _uploaded_files(body: bytes, content_type: str) -> list[tuple[str, bytes]]:
    return [(name, data) for field, name, data in _parse_multipart(body, content_type) if field == "file"]


def _parse_drop(text: str) -> set[int]:
    if not text.strip():
        raise TrimError("没有选择要去掉的节。")
    chosen: set[int] = set()
    for part in text.split(","):
        part = part.strip()
        if not part:
            continue
        if not part.isdigit() or int(part) < 1:
            raise TrimError("节的序号不正确。")
        chosen.add(int(part))
    if not chosen:
        raise TrimError("没有选择要去掉的节。")
    return chosen


def _unique_copy_name(filename: str, used: set[str]) -> str:
    name = copy_name(filename)
    if name not in used:
        used.add(name)
        return name
    path = Path(name)
    for number in range(2, 100):
        candidate = f"{path.stem}({number}){path.suffix}"
        if candidate not in used:
            used.add(candidate)
            return candidate
    raise TrimError("同名文件太多，请分批处理。")


def _batch_log(entries: list[dict]) -> str:
    lines = ["记录查阅副本处理记录", ""]
    for entry in entries:
        lines.append(entry.get("source") or "未命名")
        if not entry.get("ok"):
            lines.append(f"  未处理：{entry.get('error', '无法处理')}")
            lines.append("")
            continue
        removed = "、".join(
            f"第{item['index']}节（{item['textPreview']}）" for item in entry.get("removed", [])
        )
        lines.append(f"  去掉：{removed}")
        for item in entry.get("kept", []):
            start = "接上一节" if item.get("pageStart") is None else str(item.get("pageStart"))
            lines.append(
                f"  保留第{item['index']}节：页眉「{item['headerPreview']}」"
                f"（{item['headerFrom'] or '无'}），页脚「{item['footerPreview']}」"
                f"（{item['footerFrom'] or '无'}），起始页码 {start}"
            )
        for warning in entry.get("warnings", []):
            lines.append(f"  注意：{warning}")
        lines.append(f"  输出：{entry.get('output')}")
        lines.append("")
    return "\n".join(lines).rstrip() + "\n"


def _content_disposition(filename: str) -> str:
    from urllib.parse import quote

    encoded = quote(filename)
    return f"attachment; filename=\"copy.docx\"; filename*=UTF-8''{encoded}"


def _parse_multipart(body: bytes, content_type: str) -> list[tuple[str, str, bytes]]:
    match = re.search(r"boundary=([^;]+)", content_type, re.IGNORECASE)
    if not match:
        raise TrimError("没有收到文件。")
    boundary = match.group(1).strip().strip('"')
    delimiter = b"--" + boundary.encode("utf-8")
    parts: list[tuple[str, str, bytes]] = []
    for chunk in body.split(delimiter):
        if not chunk or chunk in {b"--", b"--\r\n"} or chunk.startswith(b"--"):
            continue
        if chunk.startswith(b"\r\n"):
            chunk = chunk[2:]
        if chunk.endswith(b"\r\n"):
            chunk = chunk[:-2]
        header_blob, separator, data = chunk.partition(b"\r\n\r\n")
        if not separator:
            continue
        headers: dict[str, str] = {}
        for line in header_blob.decode("utf-8", "replace").split("\r\n"):
            if ":" not in line:
                continue
            key, value = line.split(":", 1)
            headers[key.strip().lower()] = value.strip()
        disposition = headers.get("content-disposition", "")
        field = _disposition_param(disposition, "name")
        filename = _disposition_param(disposition, "filename")
        parts.append((field, filename, data))
    return parts


def _disposition_param(disposition: str, key: str) -> str:
    starred = re.search(rf"{key}\*=([^']*)''([^;]+)", disposition, re.IGNORECASE)
    if starred:
        return unquote(starred.group(2))
    quoted = re.search(rf'{key}="([^"]*)"', disposition, re.IGNORECASE)
    if quoted:
        return quoted.group(1)
    plain = re.search(rf"{key}=([^;]+)", disposition, re.IGNORECASE)
    if plain:
        return plain.group(1).strip().strip('"')
    return ""
