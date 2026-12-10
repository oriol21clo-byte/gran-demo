"""Add the private service routes to the existing verified HTTPS block."""

from pathlib import Path
import re
import sys


path = Path(sys.argv[1])
text = path.read_text()
include = "include /etc/nginx/snippets/gran-public-routes.conf;"
if include in text:
    raise SystemExit("Маршруты уже подключены.")
blocks = []
for start in re.finditer(r"(?m)^\s*server\s*\{", text):
    depth = 1
    pos = start.end()
    while depth and pos < len(text):
        if text[pos] == "{":
            depth += 1
        elif text[pos] == "}":
            depth -= 1
        pos += 1
    if depth:
        raise SystemExit("Незавершённый блок Nginx.")
    block = text[start.end():pos - 1]
    if re.search(r"\blisten\s+[^;]*\b443\b", block):
        if not re.search(r"\bserver_name\s+gran-agr\.ru\s+www\.gran-agr\.ru\s*;", block):
            raise SystemExit("Неожиданный server_name.")
        if not re.search(r"\broot\s+/var/www/gran/releases/3ecbb98206a6\s*;", block):
            raise SystemExit("Неожиданный root.")
        blocks.append(start.end())
if len(blocks) != 1:
    raise SystemExit("Ожидался один HTTPS-блок.")
pos = blocks[0]
path.write_text(text[:pos] + "\n    " + include + "\n" + text[pos:])
