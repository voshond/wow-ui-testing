"""Shared steps of the scripts that pin wago.tools DB2 exports in
clientdata/<flavor>.json: the pin file, downloads checked against the
requested build, the gzip cache in .client-source/ and the command line.

Each script names its manifest key (atlasExports, globalExports) and its tables
with the columns it reads; every table is pinned with its URL, filename,
row count and sha256.
"""
import argparse
import csv
import gzip
import hashlib
import io
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]

# The Blizzard addons the mock loads by default or on request
# (docs/research/blizzard-templates.md, Recommendation).
BLIZZARD_ADDONS = (
    "Blizzard_SharedXMLBase", "Blizzard_SharedXML", "Blizzard_Menu", "Blizzard_Colors", "Blizzard_Fonts_Shared",
    "Blizzard_Narration", "Blizzard_HelpPlate", "Blizzard_ProjectConstants", "Blizzard_PrintHandler",
    "Blizzard_LoadLocale", "Blizzard_SharedXMLGame", "Blizzard_UIPanelTemplates", "Blizzard_GameTooltip",
    "Blizzard_Minimap", "Blizzard_GamepadSmartNavigation", "Blizzard_StaticPopup", "Blizzard_ItemButton",
    "Blizzard_AutoComplete", "Blizzard_MoneyFrame", "Blizzard_AccessibilityTemplates", "Blizzard_GameMenuEsc",
    "Blizzard_GamepadSharedUtility", "Blizzard_ManagedFrameSystem", "Blizzard_UIParentPanelManager",
    "Blizzard_Settings_Shared", "Blizzard_WorldMap", "Blizzard_MapCanvas", "Blizzard_SharedMapDataProviders",
    "Blizzard_POIButton", "Blizzard_FrameXMLUtil", "Blizzard_ObjectAPI", "Blizzard_GamepadSoftCursor",
)
# Files of Blizzard addons the mock loads only in part (wowmock/blizzard.lua: DIALOG_FILES, LoadTradeFrame,
# LoadWorldMap).
BLIZZARD_FILES = (
    "Blizzard_StaticPopup_Game/GameDialog.*", "Blizzard_StaticPopup_Game/Mainline/GameDialog.*",
    "Blizzard_UIPanels_Game/Mainline/TradeFrame.*", "Blizzard_FrameXMLUtil/Camelot/NameUtil.lua",
    "Blizzard_UnitFrame/Mainline/UnitFrame.lua",
    # LoadWorldMap's.
    "Blizzard_UIPanels_Game/Shared/WorldMapPOIQuantizer.lua", "Blizzard_UIPanels_Game/Mainline/WorldMapBountyBoard.lua",
    "Blizzard_UIPanels_Game/Camelot/QuestMapFrameOverrides.lua", "Blizzard_UIPanels_Game/Mainline/QuestMapFrame.*",
    "Blizzard_FrameXML/Mainline/NavigationBar.*", "Blizzard_FrameXMLBase/PlayerMovementFrameFader.lua",
    "Blizzard_ChatFrameBase/Shared/SlashCommandsRegistry.lua", "Blizzard_ChatFrameBase/Shared/SlashCommands.lua",
)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def canonical(value):
    return json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n"


def pin_path(flavor):
    return ROOT / f"clientdata/{flavor}.json"


def pinned_source(flavor):
    pin = json.loads(pin_path(flavor).read_text())
    if pin.get("flavor") != flavor or not re.fullmatch(r"\d+\.\d+\.\d+\.\d+", pin.get("build", "")):
        raise ValueError(f"{pin_path(flavor).name}: missing flavor or build")
    if not re.fullmatch(r"[0-9a-f]{40}", pin["wowUiSource"]["commit"]) or not re.fullmatch(r"[0-9a-f]{40}", pin["art"]["ref"]):
        raise ValueError(f"{pin_path(flavor).name}: wow-ui-source commit and art ref must be full SHAs")
    major, minor, patch, _ = map(int, pin["build"].split("."))
    if pin.get("interface") != major * 10000 + minor * 100 + patch:
        raise ValueError(f"{pin_path(flavor).name}: interface does not match the build")
    return pin


def validate_download(name, build, headers):
    responses = re.split(r"(?=HTTP/\S+ \d{3})", headers)
    final = responses[-1]
    expected = f"{name}.{build}.csv"
    filename = re.search(r"""^content-disposition:.*?\bfilename=["']?([^"';\s]+)""", final, re.I | re.M)
    if not filename or filename[1] != expected:
        raise ValueError(f"{name}: server did not confirm the requested build {build}")


def table_url(name, build):
    return f"https://wago.tools/db2/{name}/csv?build={build}&locale=enUS"


def parse_table(name, raw, columns):
    reader = csv.DictReader(io.StringIO(raw.decode("utf-8-sig")))
    missing = columns - set(reader.fieldnames or [])
    if missing:
        raise ValueError(f"{name}: missing columns {sorted(missing)}")
    rows = list(reader)
    ids = [int(row["ID"]) for row in rows]
    if not rows or len(ids) != len(set(ids)):
        raise ValueError(f"{name}: empty table or duplicate IDs")
    return rows


def download(pin, tables):
    parsed, records, compressed = {}, {}, {}
    for name, columns in tables.items():
        url = table_url(name, pin["build"])
        with tempfile.TemporaryDirectory() as directory:
            headers = Path(directory) / "headers"
            raw = subprocess.check_output(["curl", "--fail", "--silent", "--show-error", "--location", "--max-time", "90", "--dump-header", str(headers), url])
            validate_download(name, pin["build"], headers.read_text())
        parsed[name] = parse_table(name, raw, columns)
        compressed[name] = gzip.compress(raw, mtime=0)
        records[name] = {"url": url, "filename": f"{name}.{pin['build']}.csv", "sha256": digest(raw), "rows": len(parsed[name])}
        print(f"Fetched {name}: {len(parsed[name])} records", file=sys.stderr)
    return parsed, {"format": 1, "tables": records}, compressed


def read_manifest(pin, key, tables):
    manifest = pin.get(key) or {}
    if manifest.get("format") != 1 or set(manifest.get("tables", {})) != set(tables):
        raise ValueError(f"{key} pins are missing or outdated; run --update")
    for name in tables:
        record = manifest["tables"][name]
        if record["url"] != table_url(name, pin["build"]) or record.get("filename") != f"{name}.{pin['build']}.csv":
            raise ValueError(f"{name}: source does not match the pinned build")
        if not re.fullmatch(r"[0-9a-f]{64}", record["sha256"]) or record["rows"] <= 0:
            raise ValueError(f"{name}: invalid checksum or row count")
    return manifest


def read_cache(pin, key, tables, cache):
    manifest = read_manifest(pin, key, tables)
    parsed = {}
    for name, columns in tables.items():
        record = manifest["tables"][name]
        raw = gzip.decompress((cache / pin["build"] / f"{name}.csv.gz").read_bytes())
        if digest(raw) != record["sha256"]:
            raise ValueError(f"{name}: checksum mismatch")
        parsed[name] = parse_table(name, raw, columns)
        if len(parsed[name]) != record["rows"]:
            raise ValueError(f"{name}: row count mismatch")
    return parsed


def write_cache(pin, cache, compressed):
    directory = cache / pin["build"]
    directory.mkdir(parents=True, exist_ok=True)
    for name, content in compressed.items():
        (directory / f"{name}.csv.gz").write_bytes(content)


def source_files(patterns, root):
    files = set()
    for pattern in patterns:
        files.update(path for path in root.glob(pattern) if path.is_file())
    if not files:
        raise ValueError(f"--scan matched no files: {' '.join(patterns)}")
    return sorted(files)


def blizzard_scan(args):
    """The scan of the Blizzard addons in the --source checkout."""
    addons = (args.source or ROOT / f".client-source/{args.flavor}").resolve() / "Interface/AddOns"
    if not addons.is_dir():
        raise ValueError(f"{addons} is missing: run bash scripts/update-client-source.sh --sync")
    return tuple(f"{name}/**/*.{extension}" for name in BLIZZARD_ADDONS for extension in ("lua", "xml")) + BLIZZARD_FILES, addons


def parse_arguments(cache, scan_help):
    """The shared command line."""
    parser = argparse.ArgumentParser()
    parser.add_argument("--flavor", default="forever")
    parser.add_argument("--update", action="store_true")
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--fetch", action="store_true")
    parser.add_argument("--check-pin", action="store_true")
    parser.add_argument("--cache", type=Path, default=cache)
    parser.add_argument("--scan", nargs="+", metavar="GLOB", help=scan_help)
    parser.add_argument("--root", type=Path, default=Path.cwd(), help="where --scan globs start (default: current directory)")
    parser.add_argument("--output", type=Path)
    parser.add_argument("--source", type=Path, help="the wow-ui-source checkout (default: .client-source/<flavor>)")
    args = parser.parse_args()
    if args.update and (args.check or args.fetch or args.check_pin):
        parser.error("--update cannot be combined with validation or --fetch")
    if args.check_pin and (args.check or args.fetch):
        parser.error("--check-pin cannot be combined with --check or --fetch")
    if bool(args.scan) != bool(args.output):
        parser.error("--scan and --output go together (without both, the lib's own table is built)")
    if args.update and args.scan:
        parser.error("--update rebuilds the lib's own table; run --scan separately")
    args.cache = args.cache.resolve()
    return args


def pinned_tables(args, pin, key, tables):
    """The tables of the pinned build: downloaded and repinned (--update),
    downloaded and checked against the pins (--fetch), or from the cache."""
    if args.update:
        parsed, manifest, compressed = download(pin, tables)
        write_cache(pin, args.cache, compressed)
        pin[key] = manifest
        pin_path(args.flavor).write_text(canonical(pin))
        return parsed
    if args.fetch:
        manifest = read_manifest(pin, key, tables)
        parsed, fetched, compressed = download(pin, tables)
        if fetched != manifest:
            raise ValueError("downloaded tables do not match the pinned checksums; review with --update")
        write_cache(pin, args.cache, compressed)
        return parsed
    return read_cache(pin, key, tables, args.cache)


def check_pin(pin, key, tables, output, kind):
    read_manifest(pin, key, tables)
    if f'build = "{pin["build"]}"' not in output.read_text():
        raise ValueError(f"generated {kind} build does not match the pin")


def write_output(args, output, text):
    if args.check:
        if not output.exists() or output.read_text() != text:
            raise ValueError(f"stale generated artifact: {output}")
    else:
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(text)


def run(main):
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
