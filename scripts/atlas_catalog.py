"""Builds proof atlas tables for a pinned client build from wago.tools
UiTextureAtlas exports whose checksums live in clientdata/<flavor>.json.

The full table (about 17k atlases, 3.3 MB) is too large to commit, so every
table keeps only the atlas names some Lua or XML source uses. The lib's own
table, clientdata/atlases/<flavor>-<build>.lua, covers wowmock, the spec
fixtures and the Blizzard addons the mock loads from the pinned wow-ui-source
checkout (bash scripts/update-client-source.sh --sync); hosts generate their
subset with --scan and --output.

  python3 -B scripts/atlas_catalog.py --fetch --check   verify the lib's table against the pins
  python3 -B scripts/atlas_catalog.py --update          download the build's exports and repin their checksums
  python3 -B scripts/atlas_catalog.py --fetch --scan 'MyAddon/**/*.lua' 'MyAddon/**/*.xml' --output tests/proof/atlases.lua
"""
import re
from collections import defaultdict

from client_exports import ROOT, blizzard_scan, check_pin, parse_arguments, pinned_source, pinned_tables, run, source_files, write_output


CACHE = ROOT / ".client-source/atlas-exports"
KEY = "atlasExports"
LIB_SCAN = ("wowmock/**/*.lua", "spec/fixtures/**/*.lua", "spec/fixtures/**/*.xml")
TABLES = {
    "UiTextureAtlas": {"ID", "FileDataID", "AtlasWidth", "AtlasHeight"},
    "UiTextureAtlasMember": {"ID", "CommittedName", "UiTextureAtlasID", "Width", "Height", "CommittedLeft", "CommittedRight", "CommittedTop", "CommittedBottom", "UiTextureAtlasElementID", "OverrideWidth", "OverrideHeight", "CommittedFlags", "UiCanvasID"},
    "UiTextureAtlasElement": {"ID", "Name"},
    "UiCanvas": {"ID", "Width", "Height"},
}
# A member's size is in units of its UiCanvas; the UI's own canvas is 1024 wide.
UI_CANVAS_WIDTH = 1024
TILES_VERTICALLY, TILES_HORIZONTALLY = 2, 4
# Any quoted word may name an atlas: most names have a hyphen, some only
# underscores (Ping_Wheel_Icon_Attack). compile_atlases keeps only the words
# the client's tables know.
LITERAL = re.compile(r"""(["'])([^"'\s\\]*[A-Za-z][^"'\s\\]*)\1""")
CONCATENATION = re.compile(r"""(["'])([^"'\s\\]+[-_])\1\s*\.\.\s*[\w.:\[\]()]+(?:\s*\.\.\s*(["'])([^"'\s\\]*)\3)?""")


def default_output(pin):
    return ROOT / f"clientdata/atlases/{pin['flavor']}-{pin['build']}.lua"


def atlas_uses(scans):
    literals, concatenations = set(), set()
    for patterns, root in scans:
        for path in source_files(patterns, root):
            text = path.read_text(encoding="utf-8", errors="replace")
            if not re.search("atlas", text, re.I):
                continue
            literals.update(match[2].lower() for match in LITERAL.finditer(text))
            for match in CONCATENATION.finditer(text):
                concatenations.add(re.escape(match[2].lower()) + r"[a-z]+" + re.escape((match[4] or "").lower()))
    return literals, re.compile("|".join(sorted(concatenations))) if concatenations else None


def preferred_member(members):
    def rank(member):
        name = member["CommittedName"].lower()
        return (name.endswith("-2x"), not name.endswith("-c60"), int(member["ID"]))
    return min(members, key=rank)


def member_size(member, canvases):
    """The size the client reports: the override, else the size on the UI's canvas."""
    width, height = int(member["OverrideWidth"]), int(member["OverrideHeight"])
    if width and height:
        return width, height
    scale = UI_CANVAS_WIDTH / canvases.get(member["UiCanvasID"], UI_CANVAS_WIDTH)
    return round(int(member["Width"]) * scale), round(int(member["Height"]) * scale)


def compile_atlases(tables, wanted):
    atlases = {row["ID"]: row for row in tables["UiTextureAtlas"]}
    canvases = {row["ID"]: int(row["Width"]) for row in tables["UiCanvas"]}
    members = defaultdict(list)
    for row in tables["UiTextureAtlasMember"]:
        members[row["UiTextureAtlasElementID"]].append(row)
    literals, pattern = wanted
    selected = {}
    for element in tables["UiTextureAtlasElement"]:
        name = element["Name"]
        lower = name.lower()
        if not members[element["ID"]]:
            continue
        if lower not in literals and not (pattern and pattern.fullmatch(lower)):
            continue
        member = preferred_member(members[element["ID"]])
        atlas = atlases[member["UiTextureAtlasID"]]
        width, height = int(atlas["AtlasWidth"]), int(atlas["AtlasHeight"])
        flags = int(member["CommittedFlags"])
        size = member_size(member, canvases)
        selected[name] = {
            "file": int(atlas["FileDataID"]),
            "width": size[0],
            "height": size[1],
            "left": int(member["CommittedLeft"]) / width,
            "right": int(member["CommittedRight"]) / width,
            "top": int(member["CommittedTop"]) / height,
            "bottom": int(member["CommittedBottom"]) / height,
            "tilesH": bool(flags & TILES_HORIZONTALLY),
            "tilesV": bool(flags & TILES_VERTICALLY),
        }
    if not selected:
        raise ValueError("no wanted atlas was found in the client tables")
    return selected


def lua_atlases(atlases, build):
    lines = ["return {", f'\tbuild = "{build}",', "\tatlases = {"]
    for name in sorted(atlases, key=str.lower):
        info = atlases[name]
        fields = [f'file = {info["file"]}', f'width = {info["width"]}', f'height = {info["height"]}']
        fields += [f"{key} = {info[key]:.12g}" for key in ("left", "right", "top", "bottom")]
        fields += [f'{key} = {"true" if info[key] else "false"}' for key in ("tilesH", "tilesV")]
        lines.append(f'\t\t["{name}"] = {{ ' + ", ".join(fields) + " },")
    return "\n".join(lines + ["\t},", "}", ""])


def main():
    args = parse_arguments(CACHE, "host Lua and XML files (globs, from --root) whose atlas names to keep")
    pin = pinned_source(args.flavor)
    output = (args.output or default_output(pin)).resolve()
    if args.check_pin:
        check_pin(pin, KEY, TABLES, output, "atlas table")
        print(f'{args.flavor} {pin["build"]}: atlas table pin verified')
        return
    tables = pinned_tables(args, pin, KEY, TABLES)
    if args.scan:
        scans = [(args.scan, args.root.resolve())]
    else:
        scans = [(LIB_SCAN, ROOT), blizzard_scan(args)]
    wanted = atlas_uses(scans)
    atlases = compile_atlases(tables, wanted)
    write_output(args, output, lua_atlases(atlases, pin["build"]))
    print(f'{args.flavor} {pin["build"]}: {len(atlases)} atlases')


if __name__ == "__main__":
    run(main)
