#!/usr/bin/env python3
"""Catppuccin Icons for VS Code の配布物から、エディター面のファイルアイコンの素材を作る。

上流の配布物（VSIX）から Mocha と Latte の SVG 全種・アイコンテーマの定義（theme.json）・ライセンスを
取り出し、app/file-icons/ と licenses/ に置く。生成物はコミットする。

macOS の SVG 描画（NSImage）が上流の SVG のままでは崩して描く書き方を、描画結果を変えずに 2 つだけ直す:

  1. path の円弧（A / a）の引数を空白区切りにする。フラグを詰めた表記（`a.48.48 0 00-.6.07`）を
     macOS が読み違えるため。
  2. アルファマスク（`mask-type:alpha`）の中の塗りを白にして `mask-type` を外し、同じ結果になる
     輝度マスクにする。macOS がアルファマスクに対応していないため。

描画を確かめた要素・属性・色の書き方の一覧を持ち、一覧に無いものが 1 つでもあれば何も書かずに失敗する。
上流の新しい書き方を、macOS で描けるか確かめずに同梱しないための関門である。

再実行（出力は毎回同じ。差分が出なければ生成物は上流と一致している）:

  python3 scripts/gen-file-icons.py

上流の版を上げる手順:

  1. VERSION と SHA256 を新しい版の値に替えて再実行する。
  2. 検査で止まったら、新しい書き方を macOS の描画と参照の描画（rsvg-convert や Chrome）で見比べ、
     一致を確かめてから一覧に足す。
  3. 止まらなくても、全種を macOS の描画で並べた絵を一度見る。
"""

import hashlib
import io
import json
import re
import shutil
import sys
import urllib.request
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DST = ROOT / "app/file-icons"
LICENSE_DST = ROOT / "licenses/catppuccin-vscode-icons-LICENSE.txt"

VERSION = "1.26.0"
URL = (
    f"https://github.com/catppuccin/vscode-icons/releases/download/v{VERSION}/"
    f"catppuccin-vsc-icons-{VERSION}.vsix"
)
SHA256 = "57566136d0a8ba8d040eb6e5be866c88ccbb04f3d219d3a7e52a19978900ff3d"
FLAVORS = ("mocha", "latte")

SVG_NS = "{http://www.w3.org/2000/svg}"
ELEMENTS = {
    "svg", "g", "path", "circle", "ellipse", "rect", "defs", "clipPath", "mask", "radialGradient", "stop",
}
ATTRIBUTES = {
    "xmlns", "width", "height", "viewBox", "d", "fill", "stroke", "stroke-width", "stroke-linecap",
    "stroke-linejoin", "stroke-miterlimit", "stroke-dasharray", "fill-rule", "clip-rule", "transform",
    "cx", "cy", "r", "rx", "ry", "x", "y", "id", "mask", "maskUnits", "clip-path", "offset", "stop-color",
    "gradientUnits", "gradientTransform",
}
PAINT_ATTRIBUTES = ("fill", "stroke", "stop-color")
PAINT = re.compile(r"#[0-9a-fA-F]{3}|#[0-9a-fA-F]{6}|none|url\(#[^)]+\)")
OPAQUE = re.compile(r"#[0-9a-fA-F]{3}|#[0-9a-fA-F]{6}")
# アルファマスクの中に置けるもの。塗りを白にしても結果が変わらないのは、不透明な塗りだけの図形に限る。
MASK_SHAPES = {"path", "circle", "ellipse", "rect"}
MASK_SHAPE_ATTRIBUTES = {"d", "cx", "cy", "r", "rx", "ry", "x", "y", "width", "height", "fill", "fill-rule"}
ALPHA_MASK_STYLE = 'style="mask-type:alpha"'
# theme.json の中で、値がアイコンの名前であるもの。
NAMED_ICONS = ("file", "folder", "folderExpanded", "rootFolder", "rootFolderExpanded")
NAMED_MAPS = ("fileNames", "fileExtensions", "folderNames", "folderNamesExpanded")

COMMANDS = "MmZzLlHhVvCcSsQqTtAa"
NUMBER = re.compile(r"[+-]?(?:\d*\.\d+|\d+\.?)(?:[eE][+-]?\d+)?")
SEPARATOR = re.compile(r"[\s,]*")
NON_ARC_ARGUMENTS = re.compile(r"[0-9.eE+\-\s,]*")


class Rejected(Exception):
    pass


def normalize_path_data(d: str) -> str:
    """円弧の引数を 7 個 1 組で読み、空白区切りで書き直す。円弧以外の命令はそのままコピーする。"""
    parts = re.findall(f"([{COMMANDS}])([^{COMMANDS}]*)", d)
    if "".join(c + a for c, a in parts) != d.lstrip():
        raise Rejected(f"path を読めない: {d}")
    out = []
    for command, arguments in parts:
        if command not in "Aa":
            if not NON_ARC_ARGUMENTS.fullmatch(arguments):
                raise Rejected(f"path の引数を読めない: {command}{arguments}")
            out.append(command + arguments)
            continue
        groups, i = [], 0
        while True:
            i = SEPARATOR.match(arguments, i).end()
            if i == len(arguments):
                break
            values = []
            for k in range(7):
                i = SEPARATOR.match(arguments, i).end()
                if k in (3, 4):
                    if arguments[i : i + 1] not in ("0", "1"):
                        raise Rejected(f"円弧のフラグを読めない: {command}{arguments}")
                    values.append(arguments[i])
                    i += 1
                else:
                    m = NUMBER.match(arguments, i)
                    if not m:
                        raise Rejected(f"円弧の引数を読めない: {command}{arguments}")
                    values.append(m.group())
                    i = m.end()
            groups.append(" ".join(values))
        if not groups:
            raise Rejected(f"円弧に引数が無い: {d}")
        out.append(command + " ".join(groups))
    return "".join(out)


def check_alpha_mask(mask: ET.Element, name: str) -> None:
    for shape in mask:
        tag = shape.tag.removeprefix(SVG_NS)
        if tag not in MASK_SHAPES or len(shape):
            raise Rejected(f"{name}: アルファマスクの中に図形でないもの: {tag}")
        if not set(shape.attrib) <= MASK_SHAPE_ATTRIBUTES:
            raise Rejected(f"{name}: アルファマスクの中の図形に塗り以外の属性: {sorted(shape.attrib)}")
        if not OPAQUE.fullmatch(shape.get("fill", "")):
            raise Rejected(f"{name}: アルファマスクの中の図形が不透明な塗りでない: {shape.get('fill')}")


def rewrite_alpha_masks(svg: str, name: str) -> str:
    def rewrite(m: re.Match) -> str:
        start, body = m.group(1), m.group(2)
        if ALPHA_MASK_STYLE not in start:
            return m.group(0)
        start = start.replace(" " + ALPHA_MASK_STYLE, "")
        return start + re.sub(r'fill="[^"]*"', 'fill="#fff"', body) + "</mask>"

    if "<mask" in svg:
        for mask in ET.fromstring(svg).iter(SVG_NS + "mask"):
            if mask.find(f".//{SVG_NS}mask") is not None:
                raise Rejected(f"{name}: mask の中に mask")
            style = mask.get("style")
            if style is not None:
                if f'style="{style}"' != ALPHA_MASK_STYLE:
                    raise Rejected(f"{name}: mask の style: {style}")
                check_alpha_mask(mask, name)
    return re.sub(r"(<mask\b[^>]*>)(.*?)</mask>", rewrite, svg, flags=re.DOTALL)


def check_svg(svg: str, name: str) -> None:
    root = ET.fromstring(svg)
    for element in root.iter():
        tag = element.tag.removeprefix(SVG_NS)
        if element.tag != SVG_NS + tag or tag not in ELEMENTS:
            raise Rejected(f"{name}: 確かめていない要素: {element.tag}")
        unknown = set(element.attrib) - ATTRIBUTES
        if unknown:
            raise Rejected(f"{name}: 確かめていない属性: {sorted(unknown)}")
        for attribute in PAINT_ATTRIBUTES:
            value = element.get(attribute)
            if value is not None and not PAINT.fullmatch(value):
                raise Rejected(f"{name}: 確かめていない色の書き方: {attribute}={value}")


def convert_svg(source: bytes, name: str) -> bytes:
    svg = source.decode("utf-8")
    svg = re.sub(r'(\sd=")([^"]*)(")', lambda m: m.group(1) + normalize_path_data(m.group(2)) + m.group(3), svg)
    svg = rewrite_alpha_masks(svg, name)
    check_svg(svg, name)
    return svg.encode("utf-8")


def check_theme(theme: dict, icons: set[str]) -> None:
    named = {theme[key] for key in NAMED_ICONS}
    for key in NAMED_MAPS:
        named |= set(theme[key].values())
    missing = named - icons
    if missing:
        raise Rejected(f"theme.json が参照するアイコンの SVG が無い: {sorted(missing)}")
    for name, definition in theme["iconDefinitions"].items():
        if definition != {"iconPath": f"./icons/{name}.svg"}:
            raise Rejected(f"theme.json のアイコンの定義がアイコンの名前と SVG の名前を対応させていない: {name}")


def build(vsix: zipfile.ZipFile) -> dict[Path, bytes]:
    files = {}
    themes = {}
    icon_names = {}
    for flavor in FLAVORS:
        prefix = f"extension/dist/{flavor}/icons/"
        names = set()
        for entry in vsix.namelist():
            if entry.startswith(prefix) and entry.endswith(".svg"):
                name = entry.removeprefix(prefix).removesuffix(".svg")
                names.add(name)
                files[DST / flavor / f"{name}.svg"] = convert_svg(vsix.read(entry), f"{flavor}/{name}")
        icon_names[flavor] = names
        themes[flavor] = vsix.read(f"extension/dist/{flavor}/theme.json")
    if icon_names["mocha"] != icon_names["latte"]:
        raise Rejected("Mocha と Latte で SVG の名前の集合が違う")
    if themes["mocha"] != themes["latte"]:
        raise Rejected("Mocha と Latte で theme.json が違う")
    check_theme(json.loads(themes["mocha"]), icon_names["mocha"])
    files[DST / "theme.json"] = themes["mocha"]
    files[LICENSE_DST] = vsix.read("extension/LICENSE.txt")
    return files


def main() -> None:
    with urllib.request.urlopen(URL) as response:
        data = response.read()
    digest = hashlib.sha256(data).hexdigest()
    if digest != SHA256:
        sys.exit(f"配布物の SHA-256 が違う: {digest}")
    try:
        files = build(zipfile.ZipFile(io.BytesIO(data)))
    except Rejected as error:
        sys.exit(f"失敗（何も書いていない）: {error}")
    shutil.rmtree(DST, ignore_errors=True)
    for path, content in sorted(files.items()):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)
    print(f"{len(files)} ファイルを書いた（v{VERSION}）")


if __name__ == "__main__":
    main()
