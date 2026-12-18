#!/usr/bin/env python3
"""Generate the Create mod 3x3 sticky-piston door schematic (.nbt).

The output is a gzip-compressed vanilla structure NBT (the format produced by
Create's Schematic and Quill / SchematicExport and accepted by the Schematic
Table, Schematicannon and vanilla structure blocks).

Target: Minecraft Java 1.21.1, Create 6.0.x (source reference: Create 6.0.11).

Local coordinates: x = 0..2 (west -> east), y = 0..6 (bottom -> top), z = 0.
All blocks live in the single z = 0 plane.
"""
from __future__ import annotations

import gzip
import struct
from pathlib import Path

# ---------------------------------------------------------------------------
# Minimal big-endian NBT writer (only the tags this schematic needs)
# ---------------------------------------------------------------------------

TAG_END = 0
TAG_BYTE = 1
TAG_SHORT = 2
TAG_INT = 3
TAG_LONG = 4
TAG_FLOAT = 5
TAG_DOUBLE = 6
TAG_STRING = 8
TAG_LIST = 9
TAG_COMPOUND = 10


def _string(value: str) -> bytes:
    raw = value.encode("utf-8")
    return struct.pack(">H", len(raw)) + raw


def _named(tag_id: int, name: str, payload: bytes) -> bytes:
    return bytes([tag_id]) + _string(name) + payload


def nbt_byte(value: int) -> bytes:
    return struct.pack(">b", value)


def nbt_int(value: int) -> bytes:
    return struct.pack(">i", value)


def nbt_double(value: float) -> bytes:
    return struct.pack(">d", value)


def nbt_string(value: str) -> bytes:
    return _string(value)


def nbt_list(element_type: int, elements: list[bytes]) -> bytes:
    return struct.pack(">bi", element_type, len(elements)) + b"".join(elements)


def nbt_compound(fields: list[tuple[int, str, bytes]]) -> bytes:
    body = b"".join(_named(tag_id, name, payload) for tag_id, name, payload in fields)
    return body + b"\x00"


def int_list(values: list[int]) -> bytes:
    return nbt_list(TAG_INT, [nbt_int(v) for v in values])


def double_list(values: list[float]) -> bytes:
    return nbt_list(TAG_DOUBLE, [nbt_double(v) for v in values])


# ---------------------------------------------------------------------------
# Block palette
# ---------------------------------------------------------------------------

PALETTE = [
    {"Name": "create:industrial_iron_block"},
    {
        "Name": "create:sticky_mechanical_piston",
        # facing=up: pushes/pulls along +Y.
        # axis_along_first=true: rotation axis is X (shaft connections on +/-X).
        # state=retracted: door starts closed above the piston.
        "Properties": {
            "axis_along_first": "true",
            "facing": "up",
            "state": "retracted",
        },
    },
    {
        "Name": "create:piston_extension_pole",
        # Three poles are stacked below the piston: extension range = 3 blocks.
        "Properties": {"facing": "up", "waterlogged": "false"},
    },
    {
        "Name": "create:gearshift",
        # axis=x connects piston (west) to the stress source placeholder (east).
        "Properties": {"axis": "x", "powered": "false"},
    },
    {
        "Name": "minecraft:lever",
        # Ceiling-mounted in the cell under the gearshift: powers the gearshift.
        "Properties": {"face": "ceiling", "facing": "north", "powered": "false"},
    },
]

IRON = 0
PISTON = 1
POLE = 2
GEARSHIFT = 3
LEVER = 4

# (x, y, z, palette index)
BLOCKS: list[tuple[int, int, int, int]] = []

# Door body: 3 wide x 3 tall x 1 thick, industrial iron blocks, closed position.
for y in range(4, 7):
    for x in range(3):
        BLOCKS.append((x, y, 0, IRON))

# Stress source placeholder: industrial iron block below the door's east column.
# Replace it with a Creative Motor facing west (towards the gearshift), e.g.
# speed -32 or 32 RPM depending on the desired open/close mapping.
BLOCKS.append((2, 3, 0, IRON))

# Three extension poles directly below the piston at x=0: extension range 3.
for y in range(0, 3):
    BLOCKS.append((0, y, 0, POLE))

# Sticky mechanical piston at x=0, y=3, facing up, driving the door from below.
BLOCKS.append((0, 3, 0, PISTON))

# Gearshift between the piston (x=0) and the stress placeholder (x=2).
BLOCKS.append((1, 3, 0, GEARSHIFT))

# Lever attached to the underside of the gearshift; toggling it flips the
# gearshift and reverses the piston rotation direction.
BLOCKS.append((1, 2, 0, LEVER))

SIZE = [3, 7, 1]
DATA_VERSION = 3955  # Minecraft Java 1.21.1

# One Super Glue box covering the whole 3x3x1 door volume, so the single
# centre/edge drive block moves all nine door blocks as one rigid contraption.
# Matches Create's SchematicAndQuillItem.clampGlueBoxes() output:
#   entry.pos      = entity position relative to schematic origin
#   entry.blockPos = floor(entry.pos)
#   entry.nbt      = entity.save(), whose From/To are relative to entity Pos.
GLUE_ENTITY = {
    "pos": [1.5, 4.0, 0.5],
    "blockPos": [1, 4, 0],
    "nbt": {
        "id": "create:super_glue",
        "Pos": [1.5, 4.0, 0.5],
        "From": [-1.5, 0.0, -0.5],
        "To": [1.5, 3.0, 0.5],
    },
}


def build_root() -> bytes:
    palette_tags = []
    for entry in PALETTE:
        fields: list[tuple[int, str, bytes]] = [
            (TAG_STRING, "Name", nbt_string(entry["Name"]))
        ]
        props = entry.get("Properties")
        if props:
            prop_tags = [
                (TAG_STRING, key, nbt_string(value)) for key, value in props.items()
            ]
            fields.append((TAG_COMPOUND, "Properties", nbt_compound(prop_tags)))
        palette_tags.append(nbt_compound(fields))

    block_tags = []
    for x, y, z, state in sorted(BLOCKS, key=lambda b: (b[1], b[2], b[0])):
        block_tags.append(
            nbt_compound(
                [
                    (TAG_LIST, "pos", int_list([x, y, z])),
                    (TAG_INT, "state", nbt_int(state)),
                ]
            )
        )

    entity_tags = []
    for entity in [GLUE_ENTITY]:
        nbt = entity["nbt"]
        nbt_fields: list[tuple[int, str, bytes]] = [
            (TAG_STRING, "id", nbt_string(nbt["id"])),
            (TAG_LIST, "Pos", double_list(nbt["Pos"])),
            (TAG_LIST, "From", double_list(nbt["From"])),
            (TAG_LIST, "To", double_list(nbt["To"])),
        ]
        entity_tags.append(
            nbt_compound(
                [
                    (TAG_LIST, "pos", double_list(entity["pos"])),
                    (TAG_LIST, "blockPos", int_list(entity["blockPos"])),
                    (TAG_COMPOUND, "nbt", nbt_compound(nbt_fields)),
                ]
            )
        )

    root_fields: list[tuple[int, str, bytes]] = [
        (TAG_INT, "DataVersion", nbt_int(DATA_VERSION)),
        (TAG_LIST, "size", int_list(SIZE)),
        (TAG_LIST, "palette", nbt_list(TAG_COMPOUND, palette_tags)),
        (TAG_LIST, "blocks", nbt_list(TAG_COMPOUND, block_tags)),
        (TAG_LIST, "entities", nbt_list(TAG_COMPOUND, entity_tags)),
    ]
    return _named(TAG_COMPOUND, "", nbt_compound(root_fields))


def main() -> None:
    out_dir = Path(__file__).resolve().parent
    out_path = out_dir / "create_3x3_iron_door.nbt"
    root = build_root()
    with open(out_path, "wb") as raw:
        with gzip.GzipFile(filename="", mode="wb", fileobj=raw, mtime=0) as gz:
            gz.write(root)
    print(f"wrote {out_path} ({out_path.stat().st_size} bytes, {len(BLOCKS)} blocks)")


if __name__ == "__main__":
    main()
