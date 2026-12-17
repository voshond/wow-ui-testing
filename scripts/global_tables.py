"""Builds the GlobalStrings and GlobalColor table of a pinned client build from
wago.tools exports whose checksums live in clientdata/<flavor>.json. Neither
is in wow-ui-source: the client defines the strings as globals, and
C_UIColor.GetColors() returns the colours Color.lua turns into globals.

The colour table is small and kept whole. The game's strings (Flags bit 1;
bit 2 alone is the login screen) are about 26k and 1.9 MB, so every table
keeps only the names some source uses. The lib's own table,
clientdata/globals/<flavor>-<build>.lua, covers wowmock, the spec fixtures and
the Blizzard addons the mock loads from the pinned wow-ui-source checkout
(bash scripts/update-client-source.sh --sync); hosts generate their subset
with --scan and --output.

  python3 -B scripts/global_tables.py --fetch --check   verify the lib's table against the pins
  python3 -B scripts/global_tables.py --update          download the build's exports and repin their checksums
  python3 -B scripts/global_tables.py --fetch --scan 'MyAddon/**/*.lua' 'MyAddon/**/*.xml' --output tests/globals.lua
"""
from pathlib import Path
import re

from client_exports import ROOT, check_pin, parse_arguments, pinned_source, pinned_tables, run, source_files, write_output


CACHE = ROOT / ".client-source/global-exports"
KEY = "globalExports"
LIB_SCAN = ("wowmock/**/*.lua", "spec/fixtures/**/*.lua", "spec/fixtures/**/*.xml")
# The Blizzard addons the mock loads by default or on request
# (docs/research/blizzard-templates.md, Recommendation).
BLIZZARD_ADDONS = (
    "Blizzard_SharedXMLBase", "Blizzard_SharedXML", "Blizzard_Menu", "Blizzard_Colors", "Blizzard_Fonts_Shared",
    "Blizzard_Narration", "Blizzard_HelpPlate", "Blizzard_ProjectConstants", "Blizzard_PrintHandler",
    "Blizzard_LoadLocale", "Blizzard_SharedXMLGame", "Blizzard_UIPanelTemplates", "Blizzard_GameTooltip",
    "Blizzard_Minimap",
)
TABLES = {
    "GlobalStrings": {"ID", "BaseTag", "TagText_lang", "Flags"},
    "GlobalColor": {"ID", "LuaConstantName", "Color"},
}
GAME_STRING = 1
NAME = re.compile(r"\b[A-Z][A-Z0-9_]*\b")
# _G["FACTION_STANDING_LABEL" .. i] keeps every string with that prefix.
PREFIX = re.compile(r"""(["'])([A-Z][A-Z0-9_]*_)\1\s*\.\.""")
ESCAPES = {"\\": "\\\\", '"': '\\"', "\n": "\\n", "\r": "\\r", "\t": "\\t"}


def default_output(pin):
    return ROOT / f"clientdata/globals/{pin['flavor']}-{pin['build']}.lua"


def blizzard_scan(source):
    addons = source / "Interface/AddOns"
    if not addons.is_dir():
        raise ValueError(f"{addons} is missing: run bash scripts/update-client-source.sh --sync")
    return tuple(f"{name}/**/*.{extension}" for name in BLIZZARD_ADDONS for extension in ("lua", "xml")), addons


def string_uses(scans):
    names, prefixes = set(), set()
    for patterns, root in scans:
        for path in source_files(patterns, root):
            text = path.read_text(encoding="utf-8", errors="replace")
            names.update(NAME.findall(text))
            prefixes.update(match[2] for match in PREFIX.finditer(text))
    return names, tuple(sorted(prefixes))


def compile_strings(rows, wanted):
    names, prefixes = wanted
    strings = {}
    for row in rows:
        name = row["BaseTag"]
        if int(row["Flags"] or 0) & GAME_STRING and (name in names or name.startswith(prefixes)):
            strings[name] = row["TagText_lang"]
    if not strings:
        raise ValueError("no wanted string was found in the client tables")
    return strings


def compile_colors(rows):
    colors = []
    for row in sorted(rows, key=lambda row: int(row["ID"])):
        argb = int(row["Color"]) & 0xFFFFFFFF
        colors.append((row["LuaConstantName"], argb >> 16 & 0xFF, argb >> 8 & 0xFF, argb & 0xFF, argb >> 24))
    return colors


def lua_string(text):
    return '"' + "".join(ESCAPES.get(char, f"\\{ord(char):03d}" if ord(char) < 32 else char) for char in text) + '"'


def lua_globals(strings, colors, build):
    lines = ["return {", f'\tbuild = "{build}",', "\t-- GlobalColor in ID order: { LuaConstantName, red, green, blue, alpha } in bytes.", "\tcolors = {"]
    lines += [f'\t\t{{ "{name}", {red}, {green}, {blue}, {alpha} }},' for name, red, green, blue, alpha in colors]
    lines += ["\t},", "\tstrings = {"]
    lines += [f'\t\t["{name}"] = {lua_string(strings[name])},' for name in sorted(strings)]
    return "\n".join(lines + ["\t},", "}", ""])


def main():
    def options(parser):
        parser.add_argument("--source", type=Path, help="the wow-ui-source checkout (default: .client-source/<flavor>)")

    args = parse_arguments(CACHE, "host Lua and XML files (globs, from --root) whose global strings to keep", options)
    pin = pinned_source(args.flavor)
    output = (args.output or default_output(pin)).resolve()
    if args.check_pin:
        check_pin(pin, KEY, TABLES, output, "globals table")
        print(f'{args.flavor} {pin["build"]}: globals table pin verified')
        return
    tables = pinned_tables(args, pin, KEY, TABLES)
    if args.scan:
        scans = [(args.scan, args.root.resolve())]
    else:
        scans = [(LIB_SCAN, ROOT), blizzard_scan((args.source or ROOT / f".client-source/{args.flavor}").resolve())]
    strings = compile_strings(tables["GlobalStrings"], string_uses(scans))
    colors = compile_colors(tables["GlobalColor"])
    write_output(args, output, lua_globals(strings, colors, pin["build"]))
    print(f'{args.flavor} {pin["build"]}: {len(strings)} strings, {len(colors)} colours')


if __name__ == "__main__":
    run(main)
