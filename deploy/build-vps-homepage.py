#!/usr/bin/env python3
"""Write a VPS homepage that can start from a single HTTP response."""

from pathlib import Path
import re
import sys


ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = (
    "assets/vendor/three.r128.min.js",
    "assets/vendor/OrbitControls.r128.js",
    "assets/gran-visual.js",
    "assets/gran-project-lighting.js",
    "assets/reference-project.js",
    "assets/ryabinovaya-project.js",
    "assets/photo-tower-project.js",
    "assets/twin-quarter-project.js",
)
STYLE = "assets/portfolio-design.css"


def replace_one(html, old, new):
    if html.count(old) != 1:
        raise ValueError(f"Expected exactly one occurrence of {old}")
    return html.replace(old, new, 1)


def inline_asset(path, tag):
    source = (ROOT / path).read_text(encoding="utf-8")
    if re.search(rf"</{tag}|<!--", source, re.IGNORECASE):
        raise ValueError(f"{path} cannot be embedded as raw HTML text")
    return f'<{tag} data-source="{path}">\n{source}\n</{tag}>'


def build():
    html = (ROOT / "index.html").read_text(encoding="utf-8")
    for path in SCRIPTS:
        html = replace_one(html, f'<script src="{path}"></script>', inline_asset(path, "script"))

    html = replace_one(
        html, f'<link rel="stylesheet" href="{STYLE}">', inline_asset(STYLE, "style")
    )
    fonts = re.findall(r'<link href="https://fonts\.googleapis\.com/css2\?[^"]+" rel="stylesheet">', html)
    if len(fonts) != 1:
        raise ValueError("Expected exactly one Google Fonts stylesheet")
    return replace_one(
        html, fonts[0], fonts[0][:-1] + " media=\"print\" onload=\"this.media='all'\">"
    )


if __name__ == "__main__":
    sys.stdout.buffer.write(build().encode("utf-8"))
