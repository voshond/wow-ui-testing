"""Builds the file ID table of a pinned client build from the wago.tools
ManifestInterfaceData export (every Interface file and its file data ID)
whose checksum lives in clientdata/<flavor>.json. wowmock's
GetFileIDFromPath and Texture:GetTextureFileID answer from it
(wowmock/clientdata.lua).

A table keeps only the files its scan names in a string: a path that starts
with Interface\\ (either slash, any case, with or without its extension) and
that the build has. The lib's own table, clientdata/files/<flavor>-<build>.lua,
covers wowmock and its specs; hosts generate their subset with --scan and
--output.

  python3 -B scripts/file_tables.py --fetch --check   verify the lib's table against the pins
  python3 -B scripts/file_tables.py --update          download the build's export and repin its checksum
  python3 -B scripts/file_tables.py --fetch --scan 'MyAddon/**/*.lua' 'MyAddon/**/*.xml' --output tests/files.lua
"""
import re

from client_exports import ROOT, check_pin, parse_arguments, pinned_source, pinned_tables, run, source_files, write_output


CACHE = ROOT / ".client-source/file-exports"
KEY = "fileExports"
LIB_SCAN = ("wowmock/**/*.lua", "spec/**/*.lua", "spec/fixtures/**/*.xml")
TABLES = {"ManifestInterfaceData": {"ID", "FilePath", "FileName"}}
PATH = re.compile(r"interface(?:\\\\|\\|/)[^\"'<>\[\](),\n]+", re.I)
EXTENSION = re.compile(r"\.(blp|tga|png|jpg|m2|ttf)$", re.I)
ESCAPES = {"\\": "\\\\", '"': '\\"'}


def default_output(pin):
    return ROOT / f"clientdata/files/{pin['flavor']}-{pin['build']}.lua"


def normalized(path):
    """The key the mock looks a path up by: lower case, backslashes, no extension."""
    return EXTENSION.sub("", path.replace("\\\\", "\\").replace("/", "\\").strip().lower())


def scanned_paths(scans):
    paths = set()
    for patterns, root in scans:
        for path in source_files(patterns, root):
            paths.update(normalized(match) for match in PATH.findall(path.read_text(encoding="utf-8", errors="replace")))
    return paths


def compile_files(rows, wanted):
    files = {}
    for row in rows:
        key = normalized(row["FilePath"] + row["FileName"])
        if key in wanted:
            files[key] = min(int(row["ID"]), files.get(key, int(row["ID"])))
    if not files:
        raise ValueError("no scanned path was found in the client's interface files")
    return files


def lua_string(text):
    return '"' + "".join(ESCAPES.get(char, char) for char in text) + '"'


def lua_files(files, build):
    lines = ["return {", f'\tbuild = "{build}",', "\t-- { [path] = fileID }: paths lower case, with backslashes and without their extension.", "\tfiles = {"]
    lines += [f"\t\t[{lua_string(path)}] = {file_id}," for path, file_id in sorted(files.items())]
    return "\n".join(lines + ["\t},", "}", ""])


def main():
    args = parse_arguments(CACHE, "host Lua and XML files (globs, from --root) whose Interface file paths to keep")
    pin = pinned_source(args.flavor)
    output = (args.output or default_output(pin)).resolve()
    if args.check_pin:
        check_pin(pin, KEY, TABLES, output, "file table")
        print(f'{args.flavor} {pin["build"]}: file table pin verified')
        return
    tables = pinned_tables(args, pin, KEY, TABLES)
    scans = [(args.scan, args.root.resolve())] if args.scan else [(LIB_SCAN, ROOT)]
    files = compile_files(tables["ManifestInterfaceData"], scanned_paths(scans))
    write_output(args, output, lua_files(files, pin["build"]))
    print(f'{args.flavor} {pin["build"]}: {len(files)} files')


if __name__ == "__main__":
    run(main)
