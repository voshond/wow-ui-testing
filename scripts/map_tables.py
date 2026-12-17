"""Builds the map table of a pinned client build from the wago.tools UiMap,
UiMapAssignment and AreaTable exports whose checksums live in
clientdata/<flavor>.json. wowmock's position and C_Map functions answer from
it (wowmock/world.lua).

A table keeps only some maps: the UiMap IDs its scan mentions as number
literals, their ancestors (a map's rect on its parents needs them), their
assignments (where each map lies in the world), and the areas those
assignments name with their parent areas and subzones. The lib's own table,
clientdata/maps/<flavor>-<build>.lua, covers wowmock and spec/mock/world_spec.lua; hosts
generate their subset with --scan and --output.

  python3 -B scripts/map_tables.py --fetch --check   verify the lib's table against the pins
  python3 -B scripts/map_tables.py --update          download the build's exports and repin their checksums
  python3 -B scripts/map_tables.py --fetch --scan 'MyAddon/**/*.lua' --output tests/maps.lua
"""
import re

from client_exports import ROOT, check_pin, parse_arguments, pinned_source, pinned_tables, run, source_files, write_output


CACHE = ROOT / ".client-source/map-exports"
KEY = "mapExports"
LIB_SCAN = ("wowmock/**/*.lua", "spec/mock/world_spec.lua")
CORNERS = ("UiMin_0", "UiMin_1", "UiMax_0", "UiMax_1", "Region_0", "Region_1", "Region_3", "Region_4")
TABLES = {
    "UiMap": {"ID", "Name_lang", "ParentUiMapID", "Type", "Flags", "System"},
    "UiMapAssignment": {"ID", "UiMapID", "OrderIndex", "MapID", "AreaID", *CORNERS},
    "AreaTable": {"ID", "AreaName_lang", "ParentAreaID", "ContinentID"},
}
NUMBER = re.compile(r"\b\d{3,6}\b")
ESCAPES = {"\\": "\\\\", '"': '\\"', "\n": "\\n", "\r": "\\r", "\t": "\\t"}


def default_output(pin):
    return ROOT / f"clientdata/maps/{pin['flavor']}-{pin['build']}.lua"


def scanned_numbers(scans):
    numbers = set()
    for patterns, root in scans:
        for path in source_files(patterns, root):
            numbers.update(int(match) for match in NUMBER.findall(path.read_text(encoding="utf-8", errors="replace")))
    return numbers


def by_id(rows):
    return {int(row["ID"]): row for row in rows}


def ancestors(table, start, parent_column):
    """`start` and its parents in `table`, up to the root."""
    found, current = set(), start
    while current in table and current not in found:
        found.add(current)
        current = int(table[current][parent_column])
    return found


def compile_maps(tables, wanted):
    maps, areas = by_id(tables["UiMap"]), by_id(tables["AreaTable"])
    kept = set()
    for map_id in wanted & maps.keys():
        kept |= ancestors(maps, map_id, "ParentUiMapID")
    if not kept:
        raise ValueError("no wanted map was found in the client tables")
    assignments = {int(row["ID"]): row for row in tables["UiMapAssignment"] if int(row["UiMapID"]) in kept}
    zones = {int(row["AreaID"]) for row in assignments.values()} & areas.keys()
    area_ids = set()
    for area_id in zones:
        area_ids |= ancestors(areas, area_id, "ParentAreaID")
    area_ids |= {area_id for area_id, row in areas.items() if int(row["ParentAreaID"]) in zones}
    return ({map_id: maps[map_id] for map_id in kept}, assignments, {area_id: areas[area_id] for area_id in area_ids})


def lua_string(text):
    return '"' + "".join(ESCAPES.get(char, f"\\{ord(char):03d}" if ord(char) < 32 else char) for char in text) + '"'


def lua_number(text):
    value = float(text)
    return str(int(value)) if value.is_integer() else text


def lua_maps(maps, assignments, areas, build):
    lines = ["return {", f'\tbuild = "{build}",', "\t-- UiMap: { name, parentUiMapID, type (Enum.UIMapType), flags, system }.", "\tmaps = {"]
    lines += [f'\t\t[{map_id}] = {{ {lua_string(row["Name_lang"])}, {row["ParentUiMapID"]}, {row["Type"]}, {row["Flags"]}, {row["System"]} }},'
              for map_id, row in sorted(maps.items())]
    lines += ["\t},",
              "\t-- UiMapAssignment: { uiMapID, orderIndex, instance (MapID), areaID, the map rect it fills",
              "\t-- (uiMinX, uiMinY, uiMaxX, uiMaxY in 0..1) and the world rect it shows (minY, minX, maxY, maxX:",
              "\t-- UnitPosition's y (north) and x (west)) }.",
              "\tassignments = {"]
    for assignment_id, row in sorted(assignments.items()):
        fields = [row["UiMapID"], row["OrderIndex"], row["MapID"], row["AreaID"]] + [lua_number(row[column]) for column in CORNERS]
        lines.append(f"\t\t[{assignment_id}] = {{ {', '.join(fields)} }},")
    lines += ["\t},", "\t-- AreaTable: { name, parentAreaID, instance (ContinentID) }.", "\tareas = {"]
    lines += [f'\t\t[{area_id}] = {{ {lua_string(row["AreaName_lang"])}, {row["ParentAreaID"]}, {row["ContinentID"]} }},'
              for area_id, row in sorted(areas.items())]
    return "\n".join(lines + ["\t},", "}", ""])


def main():
    args = parse_arguments(CACHE, "host Lua and XML files (globs, from --root) whose UiMap IDs to keep")
    pin = pinned_source(args.flavor)
    output = (args.output or default_output(pin)).resolve()
    if args.check_pin:
        check_pin(pin, KEY, TABLES, output, "map table")
        print(f'{args.flavor} {pin["build"]}: map table pin verified')
        return
    tables = pinned_tables(args, pin, KEY, TABLES)
    scans = [(args.scan, args.root.resolve())] if args.scan else [(LIB_SCAN, ROOT)]
    maps, assignments, areas = compile_maps(tables, scanned_numbers(scans))
    write_output(args, output, lua_maps(maps, assignments, areas, pin["build"]))
    print(f'{args.flavor} {pin["build"]}: {len(maps)} maps, {len(assignments)} assignments, {len(areas)} areas')


if __name__ == "__main__":
    run(main)
