"""去掉记录首页和末页，并保持中间各节的页眉页脚。"""

from .core import (
    Analysis,
    TransformResult,
    TrimError,
    analyze_bytes,
    copy_name,
    transform_bytes,
)

__all__ = [
    "Analysis",
    "TransformResult",
    "TrimError",
    "analyze_bytes",
    "copy_name",
    "transform_bytes",
]
