"""构造测试和界面示例用的 docx。"""

from __future__ import annotations

import io
import zipfile
from dataclasses import dataclass

W = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
R = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
W14 = "http://schemas.microsoft.com/office/word/2010/wordml"
MC = "http://schemas.openxmlformats.org/markup-compatibility/2006"

HEADER_TYPE = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/header"
FOOTER_TYPE = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer"
STYLES_TYPE = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles"
SETTINGS_TYPE = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/settings"
OFFICE_DOC = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument"


def _esc(text: str) -> str:
    return (
        text.replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
    )


@dataclass
class SectionSpec:
    paragraphs: list[str]
    header: str | None = None
    footer: str | None = None
    even_header: str | None = None
    first_header: str | None = None
    title_page: bool = False
    page_field: bool = False
    page_start: int | None = 1
    bottom: int = 1440
    sect_on_text: bool = False
    para_id: str | None = None


def demo_bytes() -> bytes:
    """三节示例：签名页、中间记录、变更页，页眉各不相同。"""
    return build_docx(
        [
            SectionSpec(
                paragraphs=["这是签名页，供批准人签字。"],
                header="签名页页眉",
                footer="签名页页脚",
                page_start=1,
                bottom=720,
            ),
            SectionSpec(
                paragraphs=["这是中间记录正文，应完整保留。", "  第二段也应保留。"],
                header="批记录页眉",
                footer="批记录页脚",
                page_field=True,
                page_start=1,
                bottom=1440,
                para_id="A1B2C3D4",
            ),
            SectionSpec(
                paragraphs=["这是变更履历页。"],
                header="变更页页眉",
                footer="变更页页脚",
                page_start=1,
                bottom=2880,
            ),
        ]
    )


def _part_xml(tag: str, inner: str) -> str:
    return (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
        f'<w:{tag} xmlns:w="{W}" xmlns:r="{R}">{inner}</w:{tag}>'
    )


def _header_xml(text: str, tag: str = "hdr") -> str:
    return _part_xml(tag, f"<w:p><w:r><w:t>{_esc(text)}</w:t></w:r></w:p>")


def _footer_xml(text: str, page_field: bool) -> str:
    field = ""
    if page_field:
        field = (
            '<w:r><w:fldChar w:fldCharType="begin"/></w:r>'
            '<w:r><w:instrText xml:space="preserve"> PAGE </w:instrText></w:r>'
            '<w:r><w:fldChar w:fldCharType="end"/></w:r>'
        )
    return _part_xml("ftr", f"<w:p><w:r><w:t>{_esc(text)}</w:t></w:r>{field}</w:p>")


def _paragraph(text: str, para_id: str | None = None, sect_xml: str | None = None) -> str:
    attrs = f' w14:paraId="{para_id}"' if para_id else ""
    ppr = f"<w:pPr>{sect_xml}</w:pPr>" if sect_xml else ""
    return (
        f"<w:p{attrs}>{ppr}"
        f'<w:r><w:t xml:space="preserve">{_esc(text)}</w:t></w:r></w:p>'
    )


def _sect_pr(refs: list[str], spec: SectionSpec) -> str:
    title = "<w:titlePg/>" if spec.title_page else ""
    pgnum = (
        f'<w:pgNumType w:start="{spec.page_start}"/>'
        if spec.page_start is not None
        else ""
    )
    return (
        "<w:sectPr>"
        + "".join(refs)
        + title
        + '<w:pgSz w:w="11906" w:h="16838"/>'
        + (
            f'<w:pgMar w:top="1440" w:right="1800" w:bottom="{spec.bottom}" '
            'w:left="1800" w:header="851" w:footer="992" w:gutter="0"/>'
        )
        + pgnum
        + '<w:cols w:space="425"/>'
        + "</w:sectPr>"
    )


def build_docx(
    sections: list[SectionSpec],
    *,
    even_and_odd: bool = False,
    protection: bool = False,
    rogue_sect: bool = False,
) -> bytes:
    if not sections:
        raise ValueError("至少要有一节")

    rels: list[tuple[str, str, str]] = [
        ("rId1", STYLES_TYPE, "styles.xml"),
        ("rId2", SETTINGS_TYPE, "settings.xml"),
    ]
    rid_n = 3
    header_n = 1
    footer_n = 1
    parts: dict[str, str] = {}

    def add_rel(rel_type: str, target: str) -> str:
        nonlocal rid_n
        rid = f"rId{rid_n}"
        rid_n += 1
        rels.append((rid, rel_type, target))
        return rid

    body: list[str] = []
    final_sect = ""
    for index, spec in enumerate(sections):
        refs: list[str] = []
        if spec.header is not None:
            name = f"header{header_n}.xml"
            header_n += 1
            parts[f"word/{name}"] = _header_xml(spec.header)
            refs.append(
                f'<w:headerReference w:type="default" r:id="{add_rel(HEADER_TYPE, name)}"/>'
            )
        if spec.even_header is not None:
            name = f"header{header_n}.xml"
            header_n += 1
            parts[f"word/{name}"] = _header_xml(spec.even_header)
            refs.append(
                f'<w:headerReference w:type="even" r:id="{add_rel(HEADER_TYPE, name)}"/>'
            )
        if spec.first_header is not None:
            name = f"header{header_n}.xml"
            header_n += 1
            parts[f"word/{name}"] = _header_xml(spec.first_header)
            refs.append(
                f'<w:headerReference w:type="first" r:id="{add_rel(HEADER_TYPE, name)}"/>'
            )
        if spec.footer is not None:
            name = f"footer{footer_n}.xml"
            footer_n += 1
            parts[f"word/{name}"] = _footer_xml(spec.footer, spec.page_field)
            refs.append(
                f'<w:footerReference w:type="default" r:id="{add_rel(FOOTER_TYPE, name)}"/>'
            )
        sect = _sect_pr(refs, spec)
        last = index == len(sections) - 1
        for para_index, text in enumerate(spec.paragraphs):
            carry = sect if (not last and spec.sect_on_text and para_index == len(spec.paragraphs) - 1) else None
            body.append(
                _paragraph(
                    text,
                    spec.para_id if para_index == 0 else None,
                    carry,
                )
            )
        if rogue_sect and index == 0:
            body.append(
                "<w:p><w:r><w:t>多余分节</w:t></w:r>"
                '<w:sectPr><w:pgSz w:w="11906" w:h="16838"/></w:sectPr></w:p>'
            )
        if last:
            final_sect = sect
        elif not spec.sect_on_text:
            body.append(f"<w:p><w:pPr>{sect}</w:pPr></w:p>")

    document = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
        f'<w:document xmlns:w="{W}" xmlns:r="{R}" xmlns:mc="{MC}" '
        f'xmlns:w14="{W14}" mc:Ignorable="w14"><w:body>'
        + "".join(body)
        + final_sect
        + "</w:body></w:document>"
    )
    styles = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
        f'<w:styles xmlns:w="{W}">'
        '<w:style w:type="paragraph" w:default="1" w:styleId="Normal">'
        '<w:name w:val="Normal"/></w:style></w:styles>'
    )
    settings_bits = ['<w:zoom w:percent="100"/>']
    if even_and_odd:
        settings_bits.append("<w:evenAndOddHeaders/>")
    if protection:
        settings_bits.append('<w:documentProtection w:edit="readOnly" w:enforcement="1"/>')
    settings = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
        f'<w:settings xmlns:w="{W}">' + "".join(settings_bits) + "</w:settings>"
    )
    rel_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        + "".join(
            f'<Relationship Id="{rid}" Type="{rel_type}" Target="{target}"/>'
            for rid, rel_type, target in rels
        )
        + "</Relationships>"
    )
    root_rels = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        f'<Relationship Id="rId1" Type="{OFFICE_DOC}" Target="word/document.xml"/>'
        "</Relationships>"
    )
    overrides = [
        (
            "/word/document.xml",
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml",
        ),
        (
            "/word/styles.xml",
            "application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml",
        ),
        (
            "/word/settings.xml",
            "application/vnd.openxmlformats-officedocument.wordprocessingml.settings+xml",
        ),
    ]
    for name in parts:
        if "/header" in f"/{name}" or name.startswith("word/header"):
            overrides.append(
                (
                    "/" + name,
                    "application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml",
                )
            )
        elif name.startswith("word/footer"):
            overrides.append(
                (
                    "/" + name,
                    "application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml",
                )
            )
    content_types = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        + "".join(
            f'<Override PartName="{part}" ContentType="{ctype}"/>' for part, ctype in overrides
        )
        + "</Types>"
    )
    files = {
        "[Content_Types].xml": content_types,
        "_rels/.rels": root_rels,
        "word/document.xml": document,
        "word/styles.xml": styles,
        "word/settings.xml": settings,
        "word/_rels/document.xml.rels": rel_xml,
    }
    files.update(parts)
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        for name, text in files.items():
            info = zipfile.ZipInfo(filename=name, date_time=(2026, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(info, text.encode("utf-8"))
    return buffer.getvalue()
