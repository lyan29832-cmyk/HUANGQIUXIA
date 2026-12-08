"""按分节去掉记录首页和末页，并保持中间各节原来的页眉、页脚和页码。

Word 和 WPS 在删除分节符时，会让分节符前面的正文改用后面那一节的页面设置。
因此手动删掉变更页后，中间记录的页眉页脚有时会变成变更页的。这里不走删除分节符，
而是另存一份只保留选定节的文件，并把这些节实际显示的页眉页脚写到它们自己身上。
"""

from __future__ import annotations

import copy
import io
import re
import threading
import zipfile
from dataclasses import dataclass, field
from pathlib import Path
from xml.etree import ElementTree as ET

W = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
R = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
CT = "http://schemas.openxmlformats.org/package/2006/content-types"
REL = "http://schemas.openxmlformats.org/package/2006/relationships"
XML = "http://www.w3.org/XML/1998/namespace"

WN = "{%s}" % W
RN = "{%s}" % R

_NS_LOCK = threading.Lock()
_STANDARD_NS = {
    "w": W,
    "r": R,
    "wp": "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing",
    "a": "http://schemas.openxmlformats.org/drawingml/2006/main",
    "pic": "http://schemas.openxmlformats.org/drawingml/2006/picture",
    "w14": "http://schemas.microsoft.com/office/word/2010/wordml",
    "w15": "http://schemas.microsoft.com/office/word/2012/wordml",
    "mc": "http://schemas.openxmlformats.org/markup-compatibility/2006",
    "m": "http://schemas.openxmlformats.org/officeDocument/2006/math",
    "v": "urn:schemas-microsoft-com:vml",
    "o": "urn:schemas-microsoft-com:office:office",
    "wne": "http://schemas.microsoft.com/office/word/2006/wordml",
    "wpc": "http://schemas.microsoft.com/office/word/2010/wordprocessingCanvas",
    "wpg": "http://schemas.microsoft.com/office/word/2010/wordprocessingGroup",
    "wpi": "http://schemas.microsoft.com/office/word/2010/wordprocessingInk",
    "wps": "http://schemas.microsoft.com/office/word/2010/wordprocessingShape",
}


class TrimError(Exception):
    """文件不能按当前选择处理。原文件不会被修改。"""


@dataclass
class SectionView:
    index: int
    text_preview: str
    header_preview: str
    header_from: str
    footer_preview: str
    footer_from: str
    first_header_preview: str
    page_start: int | None
    suggested_drop: bool

    def to_dict(self) -> dict:
        return {
            "index": self.index,
            "textPreview": self.text_preview,
            "headerPreview": self.header_preview,
            "headerFrom": self.header_from,
            "footerPreview": self.footer_preview,
            "footerFrom": self.footer_from,
            "firstHeaderPreview": self.first_header_preview,
            "pageStart": self.page_start,
            "suggestedDrop": self.suggested_drop,
        }


@dataclass
class Analysis:
    sections: list[SectionView]
    warnings: list[str] = field(default_factory=list)

    def to_dict(self) -> dict:
        return {
            "sectionCount": len(self.sections),
            "warnings": list(self.warnings),
            "sections": [section.to_dict() for section in self.sections],
        }


@dataclass
class TransformResult:
    data: bytes
    warnings: list[str]
    kept: list[SectionView]
    removed: list[SectionView]

    def to_report(self) -> dict:
        return {
            "warnings": list(self.warnings),
            "kept": [section.to_dict() for section in self.kept],
            "removed": [section.to_dict() for section in self.removed],
        }


@dataclass
class _Rel:
    id: str
    type: str
    target: str
    mode: str | None = None


@dataclass
class _Section:
    index: int
    blocks: list[ET.Element]
    sect_pr: ET.Element
    embedded: bool


def copy_name(filename: str) -> str:
    """由原文件名得到查阅副本文件名。不符合要求时抛出 TrimError。"""
    name = Path(filename).name
    if not name or name in {".", ".."}:
        raise TrimError("文件名不正确。")
    if name.startswith("~$"):
        raise TrimError("这是 Word 正在使用的临时文件。请先关闭文档，再选择正式文件。")
    suffix = Path(name).suffix
    lowered = suffix.lower()
    if lowered == ".doc":
        stem = Path(name).stem
        if stem.endswith("_查阅"):
            raise TrimError("这是已经生成的查阅副本。请选择带签名页和变更页的原文件。")
        return f"{stem}_查阅.docx"
    if lowered not in {".docx", ".docm"}:
        raise TrimError("请选择 Word 的 .doc 或 .docx 文件。")
    stem = Path(name).stem
    if stem.endswith("_查阅"):
        raise TrimError("这是已经生成的查阅副本。请选择带签名页和变更页的原文件。")
    return f"{stem}_查阅{suffix}"


def default_drop_indexes(section_count: int) -> set[int]:
    if section_count >= 3:
        return {1, section_count}
    return set()


def analyze_bytes(data: bytes) -> Analysis:
    package = _load(data)
    return package.analysis


def transform_bytes(data: bytes, drop: set[int] | None = None) -> TransformResult:
    package = _load(data)
    chosen = default_drop_indexes(len(package.sections)) if drop is None else set(drop)
    if not chosen:
        raise TrimError(
            "没有选择要去掉的节。分节少于 3 个时，请按预览手动指定首页和末页。"
        )
    indexes = {section.index for section in package.sections}
    unknown = chosen - indexes
    if unknown:
        missing = "、".join(str(number) for number in sorted(unknown))
        raise TrimError(f"没有第 {missing} 节。")
    kept_indexes = indexes - chosen
    if not kept_indexes:
        raise TrimError("不能把所有节都去掉。")

    warnings = [item for item in package.analysis.warnings if not item.startswith("这份文件只有")]
    numbering = _numbering_warning(package.analysis.sections, chosen)
    if numbering:
        warnings.append(numbering)
    warnings.extend(_inherit_notes(package.analysis.sections, chosen))

    _materialize(package.sections, chosen, package.even_and_odd)
    _rebuild_body(package.body, package.sections, kept_indexes)
    package.parts["word/document.xml"] = _serialize(package.root, package.document_xml)
    _drop_unused_headers(package.parts, package.root)
    if "word/settings.xml" in package.parts:
        package.parts["word/settings.xml"] = _enable_update_fields(package.parts["word/settings.xml"])

    by_index = {section.index: section for section in package.analysis.sections}
    return TransformResult(
        data=_save_zip(package.parts),
        warnings=warnings,
        kept=[by_index[index] for index in sorted(kept_indexes)],
        removed=[by_index[index] for index in sorted(chosen)],
    )


@dataclass
class _Package:
    parts: dict[str, bytes]
    root: ET.Element
    body: ET.Element
    document_xml: bytes
    sections: list[_Section]
    analysis: Analysis
    even_and_odd: bool


def _load(data: bytes) -> _Package:
    if data[:8] == bytes.fromhex("D0CF11E0A1B11AE1"):
        raise TrimError("这是旧版 .doc 文件。请双击「记录查阅副本.bat」，由本机 Word 或 WPS 转换。直接打开网页时，请先另存为 .docx。")
    try:
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            parts = {
                info.filename: archive.read(info.filename)
                for info in archive.infolist()
                if not info.is_dir() and _safe_zip_name(info.filename)
            }
    except zipfile.BadZipFile as exc:
        raise TrimError("无法打开文件。请确认它是没有加密的 docx。") from exc
    document_xml = parts.get("word/document.xml")
    if document_xml is None:
        raise TrimError("文件里没有正文，无法处理。请确认它是 Word 的 docx。")
    if "word/_rels/document.xml.rels" not in parts:
        raise TrimError("文件缺少关系部件，无法可靠处理页眉页脚。")

    _reject_protection(parts.get("word/settings.xml"))
    root = ET.fromstring(document_xml)
    body = root.find(f"{WN}body")
    if body is None:
        raise TrimError("文件里没有正文，无法处理。")
    sections = _split_sections(body)
    rels = _parse_rels(parts["word/_rels/document.xml.rels"])
    even_and_odd = _even_and_odd(parts.get("word/settings.xml"))
    analysis = _build_analysis(sections, rels, parts, body)
    return _Package(parts, root, body, document_xml, sections, analysis, even_and_odd)


def _safe_zip_name(name: str) -> bool:
    path = Path(name)
    return not path.is_absolute() and ".." not in path.parts


def _reject_protection(settings_xml: bytes | None) -> None:
    if not settings_xml:
        return
    root = ET.fromstring(settings_xml)
    protection = root.find(f"{WN}documentProtection")
    if protection is None:
        return
    enforcement = protection.get(f"{WN}enforcement")
    if enforcement is not None and enforcement.lower() not in {"0", "false", "off"}:
        raise TrimError("文档有编辑保护。请先在 Word 或 WPS 里解除保护，再生成查阅副本。")


def _element_on(element: ET.Element | None) -> bool:
    if element is None:
        return False
    value = element.get(f"{WN}val")
    if value is None:
        return True
    return value.lower() not in {"0", "false", "off", "none"}


def _even_and_odd(settings_xml: bytes | None) -> bool:
    if not settings_xml:
        return False
    root = ET.fromstring(settings_xml)
    return _element_on(root.find(f"{WN}evenAndOddHeaders"))


def _split_sections(body: ET.Element) -> list[_Section]:
    sections: list[_Section] = []
    current: list[ET.Element] = []
    for child in list(body):
        if child.tag == f"{WN}sectPr":
            sections.append(
                _Section(len(sections) + 1, current, copy.deepcopy(child), embedded=False)
            )
            current = []
            continue
        cloned = copy.deepcopy(child)
        current.append(cloned)
        embedded = _embedded_sectpr(cloned)
        if embedded is not None:
            sections.append(_Section(len(sections) + 1, current, embedded, embedded=True))
            current = []
    if current:
        if not sections:
            sections.append(_Section(1, current, ET.Element(f"{WN}sectPr"), embedded=False))
        else:
            sections[-1].blocks.extend(current)
    found = list(body.iter(f"{WN}sectPr"))
    if not (len(found) == 0 and len(sections) == 1) and len(found) != len(sections):
        raise TrimError(
            "这份文件的分节符不在正文段落上，可能在文本框、内容控件或未接受的修订里。"
            "请在 Word 里接受修订，并把首页、正文、末页改成普通的“下一页”分节符后再试。"
        )
    if not sections:
        raise TrimError("文件里没有可处理的正文。")
    return sections


def _embedded_sectpr(element: ET.Element) -> ET.Element | None:
    if element.tag != f"{WN}p":
        return None
    properties = element.find(f"{WN}pPr")
    if properties is None:
        return None
    return properties.find(f"{WN}sectPr")


def _build_analysis(
    sections: list[_Section],
    rels: list[_Rel],
    parts: dict[str, bytes],
    body: ET.Element,
) -> Analysis:
    maps = [_ref_map(section.sect_pr) for section in sections]
    count = len(sections)
    views: list[SectionView] = []
    for offset, section in enumerate(sections):
        header_from, header_rid = _source_label(maps, offset, "header", "default")
        footer_from, footer_rid = _source_label(maps, offset, "footer", "default")
        first_text = ""
        if _element_on(section.sect_pr.find(f"{WN}titlePg")):
            _, first_rid = _source_label(maps, offset, "header", "first")
            first_text = _part_preview(parts, rels, first_rid)
        suggested = count >= 3 and section.index in {1, count}
        views.append(
            SectionView(
                index=section.index,
                text_preview=_blocks_preview(section.blocks),
                header_preview=_part_preview(parts, rels, header_rid),
                header_from=header_from,
                footer_preview=_part_preview(parts, rels, footer_rid),
                footer_from=footer_from,
                first_header_preview=first_text,
                page_start=_page_start(section.sect_pr),
                suggested_drop=suggested,
            )
        )
    warnings: list[str] = []
    if count < 3:
        warnings.append(
            f"这份文件只有 {count} 个分节，少于首页、正文、末页各一节的常见结构。"
            "请看每一节开头的文字，手动勾选要去掉的节。批量处理会跳过这种文件。"
        )
    if body.find(f".//{WN}ins") is not None or body.find(f".//{WN}del") is not None:
        warnings.append("文件里还有未处理的修订。建议先在 Word 里接受或拒绝修订，再生成查阅副本。")
    return Analysis(views, warnings)


def _ref_map(sect_pr: ET.Element) -> dict[tuple[str, str], str]:
    found: dict[tuple[str, str], str] = {}
    for kind, tag in (("header", "headerReference"), ("footer", "footerReference")):
        for element in sect_pr.findall(f"{WN}{tag}"):
            ref_type = element.get(f"{WN}type") or "default"
            rid = element.get(f"{RN}id")
            if rid:
                found[(kind, ref_type)] = rid
    return found


def _source_label(
    maps: list[dict[tuple[str, str], str]],
    index: int,
    kind: str,
    ref_type: str,
) -> tuple[str, str | None]:
    key = (kind, ref_type)
    if key in maps[index]:
        return "本节", maps[index][key]
    for earlier in range(index - 1, -1, -1):
        if key in maps[earlier]:
            return f"第{earlier + 1}节", maps[earlier][key]
    return "", None


def _part_preview(parts: dict[str, bytes], rels: list[_Rel], rid: str | None) -> str:
    if not rid:
        return "（无）"
    target = _target_for(rels, rid)
    blob = parts.get(target or "")
    if blob is None:
        return "（找不到页眉或页脚）"
    text = _marked_text(ET.fromstring(blob), note_page_field=True) or "（空白）"
    if len(text) > 80:
        return text[:80] + "…"
    return text


def _blocks_preview(blocks: list[ET.Element], limit: int = 40) -> str:
    text = re.sub(r"\s+", " ", "".join(_plain_text(block) for block in blocks)).strip()
    if not text:
        return "（这一节没有正文文字）"
    if len(text) > limit:
        return text[:limit] + "…"
    return text


def _plain_text(element: ET.Element) -> str:
    return _marked_text(element, note_page_field=False)


def _marked_text(element: ET.Element, note_page_field: bool) -> str:
    parents: dict[ET.Element, ET.Element] = {}
    for parent in element.iter():
        for child in parent:
            parents[child] = parent
    chunks: list[str] = []
    has_page = False
    for node in element.iter():
        if node.tag == f"{WN}instrText" and node.text and "PAGE" in node.text.upper():
            has_page = True
        if node.tag == f"{WN}t" and node.text and not _has_ancestor(node, parents, f"{WN}del"):
            chunks.append(node.text)
    text = re.sub(r"\s+", " ", "".join(chunks)).strip()
    if note_page_field and has_page:
        text = f"{text}（含页码域）".strip()
    return text


def _has_ancestor(node: ET.Element, parents: dict[ET.Element, ET.Element], tag: str) -> bool:
    while node in parents:
        node = parents[node]
        if node.tag == tag:
            return True
    return False


def _page_start(sect_pr: ET.Element) -> int | None:
    numbering = sect_pr.find(f"{WN}pgNumType")
    if numbering is None:
        return None
    start = numbering.get(f"{WN}start")
    if start and start.isdigit():
        return int(start)
    return None


def _numbering_warning(sections: list[SectionView], drop: set[int]) -> str | None:
    kept = [section for section in sections if section.index not in drop]
    if not kept:
        return None
    first = kept[0]
    dropped_before = any(section.index < first.index and section.index in drop for section in sections)
    if dropped_before and first.page_start is None:
        return (
            "保留下来的第一节没有单独设置起始页码。"
            "去掉它前面的节以后，用 Word 或 WPS 打开时，这一节的页码通常会从 1 开始。"
            "如果必须维持现在看到的页码数字，请先在原文件里给这一节设置起始页码，再生成查阅副本。"
        )
    return None


def _inherit_notes(sections: list[SectionView], drop: set[int]) -> list[str]:
    notes: list[str] = []
    for section in sections:
        if section.index in drop:
            continue
        if section.header_from and section.header_from != "本节":
            notes.append(
                f"第{section.index}节的页眉沿用{section.header_from}，内容是「{section.header_preview}」。"
                "查阅副本会继续用这个页眉。"
            )
        if section.footer_from and section.footer_from != "本节":
            notes.append(
                f"第{section.index}节的页脚沿用{section.footer_from}，内容是「{section.footer_preview}」。"
                "查阅副本会继续用这个页脚。"
            )
    return notes


def _materialize(sections: list[_Section], drop: set[int], even_and_odd: bool) -> None:
    maps = [_ref_map(section.sect_pr) for section in sections]
    for section in sections:
        if section.index in drop:
            continue
        offset = section.index - 1
        for kind in ("header", "footer"):
            _ensure_inherited(section.sect_pr, maps, offset, kind, "default")
            if even_and_odd:
                _ensure_inherited(section.sect_pr, maps, offset, kind, "even")
            if _element_on(section.sect_pr.find(f"{WN}titlePg")):
                _ensure_inherited(section.sect_pr, maps, offset, kind, "first")


def _ensure_inherited(
    sect_pr: ET.Element,
    maps: list[dict[tuple[str, str], str]],
    index: int,
    kind: str,
    ref_type: str,
) -> None:
    if (kind, ref_type) in maps[index]:
        return
    rid = None
    for earlier in range(index - 1, -1, -1):
        rid = maps[earlier].get((kind, ref_type))
        if rid:
            break
    if rid:
        _ensure_ref(sect_pr, kind, ref_type, rid)


def _ensure_ref(sect_pr: ET.Element, kind: str, ref_type: str, rid: str) -> None:
    tag = "headerReference" if kind == "header" else "footerReference"
    for element in sect_pr.findall(f"{WN}{tag}"):
        if (element.get(f"{WN}type") or "default") == ref_type:
            return
    element = ET.Element(f"{WN}{tag}")
    element.set(f"{WN}type", ref_type)
    element.set(f"{RN}id", rid)
    insert_at = len(list(sect_pr))
    for index, child in enumerate(list(sect_pr)):
        if child.tag not in {f"{WN}headerReference", f"{WN}footerReference"}:
            insert_at = index
            break
    sect_pr.insert(insert_at, element)


def _rebuild_body(body: ET.Element, sections: list[_Section], kept_indexes: set[int]) -> None:
    kept = [section for section in sections if section.index in kept_indexes]
    blocks: list[ET.Element] = []
    final_sect: ET.Element | None = None
    for position, section in enumerate(kept):
        last = position == len(kept) - 1
        if last:
            if section.embedded:
                section.blocks = _detach_sectpr(section.blocks, section.sect_pr)
            blocks.extend(section.blocks)
            final_sect = section.sect_pr
        else:
            if not section.embedded:
                raise TrimError("分节结构异常，已停止。原文件未改。")
            blocks.extend(section.blocks)
    if final_sect is None:
        raise TrimError("没有可保留的正文。")
    for child in list(body):
        body.remove(child)
    for block in blocks:
        body.append(block)
    body.append(final_sect)


def _detach_sectpr(blocks: list[ET.Element], sect_pr: ET.Element) -> list[ET.Element]:
    found = False
    for block in blocks:
        parents = {child: parent for parent in block.iter() for child in parent}
        parent = parents.get(sect_pr)
        if parent is None:
            continue
        parent.remove(sect_pr)
        found = True
        if parent.tag == f"{WN}pPr" and len(parent) == 0:
            paragraph = parents.get(parent)
            if paragraph is not None and parent in list(paragraph):
                paragraph.remove(parent)
        break
    if not found:
        raise TrimError("无法整理中间记录的分节，已停止。原文件未改。")
    return [block for block in blocks if not _empty_paragraph(block)]


def _empty_paragraph(element: ET.Element) -> bool:
    if element.tag != f"{WN}p":
        return False
    for child in element:
        if child.tag == f"{WN}pPr":
            if len(child):
                return False
        else:
            return False
    return True


def _referenced_rids(root: ET.Element) -> set[str]:
    found: set[str] = set()
    prefix = "{%s}" % R
    for element in root.iter():
        for key, value in element.attrib.items():
            if key.startswith(prefix) and value:
                found.add(value)
    return found


def _drop_unused_headers(parts: dict[str, bytes], root: ET.Element) -> None:
    rels_path = "word/_rels/document.xml.rels"
    rels = _parse_rels(parts[rels_path])
    used = _referenced_rids(root)
    kept: list[_Rel] = []
    removed: set[str] = set()
    for rel in rels:
        kind = rel.type.rsplit("/", 1)[-1]
        if kind in {"header", "footer"} and rel.id not in used:
            removed.add(_normalize_target("word", rel.target))
            continue
        kept.append(rel)
    parts[rels_path] = _serialize_rels(kept)
    for target in removed:
        parts.pop(target, None)
        path = Path(target)
        parts.pop(f"{path.parent.as_posix()}/_rels/{path.name}.rels", None)
    if removed and "[Content_Types].xml" in parts:
        parts["[Content_Types].xml"] = _strip_overrides(parts["[Content_Types].xml"], removed)


def _parse_rels(xml: bytes) -> list[_Rel]:
    root = ET.fromstring(xml)
    rels: list[_Rel] = []
    for element in root:
        if not element.tag.endswith("Relationship"):
            continue
        rels.append(
            _Rel(
                id=element.get("Id") or "",
                type=element.get("Type") or "",
                target=element.get("Target") or "",
                mode=element.get("TargetMode"),
            )
        )
    return rels


def _serialize_rels(rels: list[_Rel]) -> bytes:
    rows = [
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>',
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">',
    ]
    for rel in rels:
        mode = f' TargetMode="{_xml_attr(rel.mode)}"' if rel.mode else ""
        rows.append(
            f'<Relationship Id="{_xml_attr(rel.id)}" Type="{_xml_attr(rel.type)}" '
            f'Target="{_xml_attr(rel.target)}"{mode}/>'
        )
    rows.append("</Relationships>")
    return "\n".join(rows).encode("utf-8")


def _target_for(rels: list[_Rel], rid: str) -> str | None:
    for rel in rels:
        if rel.id == rid:
            return _normalize_target("word", rel.target)
    return None


def _normalize_target(base: str, target: str) -> str:
    if target.startswith("/"):
        return target.lstrip("/")
    path = Path(base)
    for part in Path(target).parts:
        if part == "..":
            path = path.parent
        elif part not in {"", "."}:
            path = path / part
    return path.as_posix()


def _strip_overrides(xml: bytes, removed: set[str]) -> bytes:
    root = ET.fromstring(xml)
    defaults: list[tuple[str, str]] = []
    overrides: list[tuple[str, str]] = []
    for element in root:
        if element.tag == f"{{{CT}}}Default":
            defaults.append((element.get("Extension") or "", element.get("ContentType") or ""))
        elif element.tag == f"{{{CT}}}Override":
            part_name = element.get("PartName") or ""
            if part_name.lstrip("/") in removed:
                continue
            overrides.append((part_name, element.get("ContentType") or ""))
    rows = [
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>',
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">',
    ]
    for extension, content_type in defaults:
        rows.append(
            f'<Default Extension="{_xml_attr(extension)}" ContentType="{_xml_attr(content_type)}"/>'
        )
    for part_name, content_type in overrides:
        rows.append(
            f'<Override PartName="{_xml_attr(part_name)}" ContentType="{_xml_attr(content_type)}"/>'
        )
    rows.append("</Types>")
    return "\n".join(rows).encode("utf-8")


def _xml_attr(value: str) -> str:
    return (
        value.replace("&", "&amp;")
        .replace('"', "&quot;")
        .replace("<", "&lt;")
    )


def _enable_update_fields(settings_xml: bytes) -> bytes:
    root = ET.fromstring(settings_xml)
    element = root.find(f"{WN}updateFields")
    if element is None:
        element = ET.Element(f"{WN}updateFields")
        root.insert(0, element)
    element.set(f"{WN}val", "true")
    return _serialize(root, settings_xml)


def _serialize(root: ET.Element, original_xml: bytes) -> bytes:
    with _NS_LOCK:
        for prefix, uri in _STANDARD_NS.items():
            ET.register_namespace(prefix, uri)
        for match in re.finditer(rb'xmlns:([A-Za-z0-9_]+)="([^"]+)"', original_xml):
            ET.register_namespace(match.group(1).decode("ascii"), match.group(2).decode("utf-8"))
        raw = ET.tostring(root, encoding="utf-8")
    return b'<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n' + raw


def _save_zip(parts: dict[str, bytes]) -> bytes:
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        names = sorted(parts, key=lambda name: (name != "[Content_Types].xml", name))
        for name in names:
            archive.writestr(name, parts[name])
    return buffer.getvalue()
