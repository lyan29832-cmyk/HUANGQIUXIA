import io
import tempfile
import unittest
import zipfile
from pathlib import Path
from xml.etree import ElementTree as ET

from record_trim.cli import main
from record_trim.core import TrimError, analyze_bytes, copy_name, transform_bytes
from record_trim.sample_doc import SectionSpec, build_docx, demo_bytes

W = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"


def unzip(data: bytes) -> dict[str, bytes]:
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        return {name: archive.read(name) for name in archive.namelist()}


def rezip(parts: dict[str, bytes]) -> bytes:
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        for name, blob in parts.items():
            archive.writestr(name, blob)
    return buffer.getvalue()


def body_sect(data: bytes) -> ET.Element:
    root = ET.fromstring(unzip(data)["word/document.xml"])
    sect = root.find(f"{W}body/{W}sectPr")
    if sect is None:
        raise AssertionError("缺少正文分节")
    return sect


def package_text(data: bytes) -> bytes:
    return b"\n".join(unzip(data).values())


class TrimTests(unittest.TestCase):
    def test_preview_marks_first_and_last_sections(self):
        analysis = analyze_bytes(demo_bytes())
        self.assertEqual(len(analysis.sections), 3)
        self.assertEqual([section.suggested_drop for section in analysis.sections], [True, False, True])
        self.assertEqual(analysis.sections[0].header_preview, "签名页页眉")
        self.assertEqual(analysis.sections[1].header_preview, "批记录页眉")
        self.assertEqual(analysis.sections[1].header_from, "本节")
        self.assertEqual(analysis.sections[1].footer_preview, "批记录页脚（含页码域）")
        self.assertIn("中间记录正文", analysis.sections[1].text_preview)
        self.assertEqual(analysis.warnings, [])

    def test_remove_ends_keeps_middle_header_footer_and_page_setup(self):
        source = demo_bytes()
        original_parts = unzip(source)
        result = transform_bytes(source, {1, 3})
        output = unzip(result.data)
        blob = package_text(result.data)

        self.assertIn("批记录页眉".encode(), blob)
        self.assertIn("批记录页脚".encode(), blob)
        self.assertIn(b" PAGE ", blob)
        self.assertNotIn("签名页页眉".encode(), blob)
        self.assertNotIn("变更页页眉".encode(), blob)
        self.assertNotIn("这是签名页".encode(), blob)
        self.assertNotIn("这是变更履历页".encode(), blob)
        self.assertIn("这是中间记录正文，应完整保留。".encode(), blob)
        self.assertIn("  第二段也应保留。".encode(), blob)

        document = output["word/document.xml"]
        self.assertNotIn(b"ns0", document)
        self.assertNotIn(b"ns1", document)
        self.assertIn(b'w14:paraId="A1B2C3D4"', document)
        self.assertIn(b"xml:space", document)
        self.assertEqual(len(list(ET.fromstring(document).iter(f"{W}sectPr"))), 1)
        self.assertEqual(body_sect(result.data).find(f"{W}pgMar").get(f"{W}bottom"), "1440")
        self.assertEqual(body_sect(result.data).find(f"{W}pgNumType").get(f"{W}start"), "1")

        before = [blob for blob in original_parts.values() if "批记录页眉".encode() in blob]
        after = [blob for blob in output.values() if "批记录页眉".encode() in blob]
        self.assertEqual(before, after)
        self.assertEqual(original_parts["word/styles.xml"], output["word/styles.xml"])

        settings = ET.fromstring(output["word/settings.xml"])
        self.assertEqual(settings.find(f"{W}zoom").get(f"{W}percent"), "100")
        self.assertEqual(settings.find(f"{W}updateFields").get(f"{W}val"), "true")
        self.assertEqual(result.warnings, [])

        again = analyze_bytes(result.data)
        self.assertEqual(len(again.sections), 1)
        self.assertEqual(again.sections[0].header_preview, "批记录页眉")

    def test_removing_last_section_does_not_take_its_header(self):
        result = transform_bytes(demo_bytes(), {3})
        blob = package_text(result.data)
        self.assertIn("签名页页眉".encode(), blob)
        self.assertIn("批记录页眉".encode(), blob)
        self.assertNotIn("变更页页眉".encode(), blob)
        self.assertEqual(body_sect(result.data).find(f"{W}pgMar").get(f"{W}bottom"), "1440")
        analysis = analyze_bytes(result.data)
        self.assertEqual([section.header_preview for section in analysis.sections], ["签名页页眉", "批记录页眉"])

    def test_linked_header_is_kept_and_last_header_is_not(self):
        source = build_docx(
            [
                SectionSpec(["签名页"], header="沿用的首页眉", footer="首页脚", bottom=100),
                SectionSpec(["正文段落"], header=None, footer="正文自己的页脚", bottom=1500, page_start=5),
                SectionSpec(["变更页"], header="不该出现的末页眉", footer="末页脚", bottom=3000),
            ]
        )
        preview = analyze_bytes(source)
        self.assertEqual(preview.sections[1].header_from, "第1节")
        self.assertEqual(preview.sections[1].header_preview, "沿用的首页眉")
        self.assertEqual(preview.sections[1].footer_from, "本节")

        result = transform_bytes(source, {1, 3})
        blob = package_text(result.data)
        self.assertIn("沿用的首页眉".encode(), blob)
        self.assertIn("正文自己的页脚".encode(), blob)
        self.assertNotIn("不该出现的末页眉".encode(), blob)
        self.assertNotIn("首页脚".encode(), blob)
        self.assertEqual(body_sect(result.data).find(f"{W}pgMar").get(f"{W}bottom"), "1500")
        self.assertEqual(body_sect(result.data).find(f"{W}pgNumType").get(f"{W}start"), "5")
        self.assertTrue(any("沿用第1节" in warning for warning in result.warnings))
        kept = analyze_bytes(result.data)
        self.assertEqual(kept.sections[0].header_from, "本节")
        self.assertEqual(kept.sections[0].header_preview, "沿用的首页眉")

    def test_internal_sections_between_ends_are_preserved(self):
        source = build_docx(
            [
                SectionSpec(["甲签名"], header="眉甲", footer="脚甲", bottom=1111),
                SectionSpec(["乙正文"], header="眉乙", footer="脚乙", bottom=2222),
                SectionSpec(["丙正文"], header="眉丙", footer="脚丙", bottom=3333),
                SectionSpec(["丁变更"], header="眉丁", footer="脚丁", bottom=4444),
            ]
        )
        result = transform_bytes(source)
        blob = package_text(result.data)
        self.assertIn("眉乙".encode(), blob)
        self.assertIn("眉丙".encode(), blob)
        self.assertNotIn("眉甲".encode(), blob)
        self.assertNotIn("眉丁".encode(), blob)
        root = ET.fromstring(unzip(result.data)["word/document.xml"])
        bottoms = [
            sect.find(f"{W}pgMar").get(f"{W}bottom")
            for sect in root.iter(f"{W}sectPr")
        ]
        self.assertEqual(bottoms, ["2222", "3333"])

    def test_section_break_paragraph_keeps_its_text(self):
        source = build_docx(
            [
                SectionSpec(["签名"], header="眉1", footer="脚1"),
                SectionSpec(["最后一句不能丢"], header="眉2", footer="脚2", sect_on_text=True),
                SectionSpec(["变更"], header="眉3", footer="脚3", bottom=2880),
            ]
        )
        result = transform_bytes(source, {1, 3})
        root = ET.fromstring(unzip(result.data)["word/document.xml"])
        body = root.find(f"{W}body")
        paragraphs = [child for child in body if child.tag == f"{W}p"]
        texts = [
            "".join(node.text or "" for node in paragraph.iter(f"{W}t"))
            for paragraph in paragraphs
        ]
        self.assertIn("最后一句不能丢", texts)
        for paragraph in paragraphs:
            self.assertIsNone(paragraph.find(f"{W}pPr/{W}sectPr"))
        self.assertEqual(body[-1].tag, f"{W}sectPr")
        self.assertEqual(body[-1].find(f"{W}pgMar").get(f"{W}bottom"), "1440")

    def test_missing_page_start_warns_and_is_not_invented(self):
        source = build_docx(
            [
                SectionSpec(["签名"], header="眉1", footer="脚1"),
                SectionSpec(["正文"], header="眉2", footer="脚2", page_start=None, bottom=1600),
                SectionSpec(["变更"], header="眉3", footer="脚3"),
            ]
        )
        result = transform_bytes(source, {1, 3})
        self.assertTrue(any("起始页码" in warning for warning in result.warnings))
        self.assertIsNone(body_sect(result.data).find(f"{W}pgNumType"))

    def test_even_header_is_materialized(self):
        source = build_docx(
            [
                SectionSpec(["甲"], header="奇数页眉甲", even_header="偶数页眉甲", footer="脚甲"),
                SectionSpec(["乙"], header="奇数页眉乙", footer="脚乙", bottom=1700),
                SectionSpec(["丙"], header="奇数页眉丙", footer="脚丙"),
            ],
            even_and_odd=True,
        )
        result = transform_bytes(source, {1, 3})
        blob = package_text(result.data)
        self.assertIn("偶数页眉甲".encode(), blob)
        self.assertIn("奇数页眉乙".encode(), blob)
        self.assertNotIn("奇数页眉甲".encode(), blob)
        self.assertNotIn("奇数页眉丙".encode(), blob)
        types = sorted(
            element.get(f"{W}type")
            for element in body_sect(result.data).findall(f"{W}headerReference")
        )
        self.assertEqual(types, ["default", "even"])

    def test_different_first_page_header_stays(self):
        source = build_docx(
            [
                SectionSpec(["签"], header="签页眉", footer="签脚"),
                SectionSpec(
                    ["文"],
                    header="后续页眉",
                    first_header="首页不同眉",
                    title_page=True,
                    footer="文脚",
                    bottom=1800,
                ),
                SectionSpec(["变"], header="变页眉", footer="变脚"),
            ]
        )
        result = transform_bytes(source, {1, 3})
        blob = package_text(result.data)
        self.assertIn("后续页眉".encode(), blob)
        self.assertIn("首页不同眉".encode(), blob)
        self.assertNotIn("签页眉".encode(), blob)
        self.assertNotIn("变页眉".encode(), blob)
        self.assertIsNotNone(body_sect(result.data).find(f"{W}titlePg"))

    def test_too_few_sections_and_invalid_choices(self):
        source = build_docx(
            [
                SectionSpec(["只有两节之一"], header="眉1", footer="脚1"),
                SectionSpec(["只有两节之二"], header="眉2", footer="脚2"),
            ]
        )
        analysis = analyze_bytes(source)
        self.assertTrue(any("只有 2 个分节" in warning for warning in analysis.warnings))
        with self.assertRaises(TrimError):
            transform_bytes(source)
        with self.assertRaises(TrimError):
            transform_bytes(demo_bytes(), {1, 2, 3})
        with self.assertRaises(TrimError):
            transform_bytes(demo_bytes(), {9})

    def test_protected_document_is_refused_but_unenforced_flag_is_allowed(self):
        protected = build_docx(
            [SectionSpec(["正文"], header="眉", footer="脚")],
            protection=True,
        )
        with self.assertRaises(TrimError) as caught:
            analyze_bytes(protected)
        self.assertIn("编辑保护", str(caught.exception))

        parts = unzip(demo_bytes())
        settings = parts["word/settings.xml"].decode("utf-8")
        settings = settings.replace(
            "</w:settings>",
            '<w:documentProtection w:edit="readOnly" w:enforcement="0"/></w:settings>',
        )
        parts["word/settings.xml"] = settings.encode("utf-8")
        analysis = analyze_bytes(rezip(parts))
        self.assertEqual(len(analysis.sections), 3)

    def test_rejects_old_doc_bad_zip_and_rogue_section_break(self):
        with self.assertRaises(TrimError) as caught:
            analyze_bytes(bytes.fromhex("D0CF11E0A1B11AE1") + b"rest")
        self.assertIn("另存为", str(caught.exception))
        with self.assertRaises(TrimError):
            analyze_bytes(b"this is not a docx")
        rogue = build_docx(
            [
                SectionSpec(["甲"], header="眉", footer="脚"),
                SectionSpec(["乙"], header="眉乙", footer="脚乙"),
            ],
            rogue_sect=True,
        )
        with self.assertRaises(TrimError) as caught:
            analyze_bytes(rogue)
        self.assertIn("分节符", str(caught.exception))

    def test_copy_name_and_cli_do_not_touch_the_original(self):
        self.assertEqual(copy_name("批记录.docx"), "批记录_查阅.docx")
        self.assertEqual(copy_name("批记录.doc"), "批记录_查阅.docx")
        with self.assertRaises(TrimError):
            copy_name("批记录_查阅.docx")
        with self.assertRaises(TrimError):
            copy_name("~$批记录.docx")

        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            source = root / "批记录.docx"
            original = demo_bytes()
            source.write_bytes(original)
            output = root / "结果.docx"
            self.assertEqual(main(["export", str(source), "-o", str(output)]), 0)
            self.assertEqual(source.read_bytes(), original)
            self.assertEqual(analyze_bytes(output.read_bytes()).sections[0].header_preview, "批记录页眉")
            self.assertEqual(main(["export", str(source), "-o", str(output)]), 2)
            self.assertEqual(source.read_bytes(), original)

            incoming = root / "in"
            outgoing = root / "out"
            incoming.mkdir()
            (incoming / "批记录.docx").write_bytes(original)
            (incoming / "两节.docx").write_bytes(
                build_docx(
                    [
                        SectionSpec(["一"], header="眉1", footer="脚1"),
                        SectionSpec(["二"], header="眉2", footer="脚2"),
                    ]
                )
            )
            self.assertEqual(main(["export-dir", str(incoming), "-o", str(outgoing)]), 0)
            self.assertTrue((outgoing / "批记录_查阅.docx").is_file())
            self.assertFalse((outgoing / "两节_查阅.docx").is_file())
            self.assertIn("已跳过", (outgoing / "处理记录.txt").read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
