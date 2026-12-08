"""双击或用 启动.bat 打开记录查阅副本工具。"""

import sys
from pathlib import Path

if sys.version_info < (3, 9):
    sys.stderr.write("需要 Python 3.9 或更高版本。\n")
    raise SystemExit(1)

sys.path.insert(0, str(Path(__file__).resolve().parent))

from record_trim.webapp import serve

if __name__ == "__main__":
    serve()
