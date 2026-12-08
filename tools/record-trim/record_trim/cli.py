"""命令行入口。不带参数时打开本机页面。"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

from .core import TrimError, analyze_bytes, default_drop_indexes, transform_bytes


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="去掉记录首页和末页，生成页眉页脚不变的查阅副本。")
    sub = parser.add_subparsers(dest="command")

    preview = sub.add_parser("preview", help="查看各分节的页眉、页脚和开头文字")
    preview.add_argument("file")

    export = sub.add_parser("export", help="生成一个查阅副本")
    export.add_argument("file")
    export.add_argument("-o", "--output")
    export.add_argument("--drop", help="要去掉的节，例如 1,3。默认去掉第1节和最后1节")

    export_dir = sub.add_parser("export-dir", help="处理文件夹里的 docx，默认去掉每个文件的首节和末节")
    export_dir.add_argument("folder")
    export_dir.add_argument("-o", "--output", required=True)

    sub.add_parser("serve", help="打开本机页面")
    args = parser.parse_args(argv)

    try:
        if args.command is None or args.command == "serve":
            from .webapp import serve

            serve()
            return 0
        if args.command == "preview":
            return _preview(Path(args.file))
        if args.command == "export":
            return _export(Path(args.file), Path(args.output) if args.output else None, args.drop)
        if args.command == "export-dir":
            return _export_dir(Path(args.folder), Path(args.output))
    except TrimError as exc:
        print(exc, file=sys.stderr)
        return 2
    return 2


def _preview(path: Path) -> int:
    analysis = analyze_bytes(path.read_bytes())
    print(f"{path.name}  共 {len(analysis.sections)} 节")
    for warning in analysis.warnings:
        print(f"注意：{warning}")
    for section in analysis.sections:
        mark = "去掉" if section.suggested_drop else "保留"
        start = "接上一节" if section.page_start is None else str(section.page_start)
        print(
            f"[{mark}] 第{section.index}节  页眉：{section.header_preview}"
            f"（{section.header_from or '无'}）  页脚：{section.footer_preview}"
            f"（{section.footer_from or '无'}）  起始页码：{start}"
        )
        print(f"       开头：{section.text_preview}")
        if section.first_header_preview:
            print(f"       首页页眉：{section.first_header_preview}")
    return 0


def _export(path: Path, output: Path | None, drop_text: str | None) -> int:
    if output is None:
        output = path.with_name(f"{path.stem}_查阅{path.suffix}")
    if output.resolve() == path.resolve():
        raise TrimError("不能覆盖原文件。")
    if output.exists():
        raise TrimError(f"目标已存在，没有覆盖：{output}")
    drop = None if not drop_text else _parse_drop(drop_text)
    result = transform_bytes(path.read_bytes(), drop)
    output.write_bytes(result.data)
    removed = "、".join(str(section.index) for section in result.removed)
    kept = "、".join(str(section.index) for section in result.kept)
    print(f"已生成：{output}")
    print(f"去掉第 {removed} 节，保留第 {kept} 节。原文件未修改。")
    for warning in result.warnings:
        print(f"注意：{warning}")
    return 0


def _export_dir(folder: Path, output: Path) -> int:
    if not folder.is_dir():
        raise TrimError("请选择文件夹。")
    output.mkdir(parents=True, exist_ok=True)
    files = sorted(
        path
        for path in folder.iterdir()
        if path.is_file()
        and path.suffix.lower() in {".docx", ".docm"}
        and not path.name.startswith("~$")
        and not path.stem.endswith("_查阅")
    )
    if not files:
        raise TrimError("文件夹里没有可处理的 docx。")
    failed = 0
    log: list[str] = []
    for path in files:
        try:
            analysis = analyze_bytes(path.read_bytes())
            drop = default_drop_indexes(len(analysis.sections))
            if not drop:
                log.append(f"{path.name}  已跳过：{analysis.warnings[0] if analysis.warnings else '分节不足'}")
                failed += 1
                continue
            result = transform_bytes(path.read_bytes(), drop)
            target = output / f"{path.stem}_查阅{path.suffix}"
            if target.exists():
                log.append(f"{path.name}  已跳过：目标已存在 {target.name}")
                failed += 1
                continue
            target.write_bytes(result.data)
            log.append(f"{path.name}  已生成 {target.name}")
        except TrimError as exc:
            log.append(f"{path.name}  未处理：{exc}")
            failed += 1
    report = output / "处理记录.txt"
    report.write_text("\n".join(log) + "\n", encoding="utf-8")
    print("\n".join(log))
    print(f"处理记录：{report}")
    return 1 if failed == len(files) else 0


def _parse_drop(text: str) -> set[int]:
    chosen: set[int] = set()
    for part in text.split(","):
        part = part.strip()
        if not part:
            continue
        if not part.isdigit() or int(part) < 1:
            raise TrimError("节的序号不正确。示例：--drop 1,3")
        chosen.add(int(part))
    if not chosen:
        raise TrimError("没有选择要去掉的节。")
    return chosen


if __name__ == "__main__":
    sys.exit(main())
