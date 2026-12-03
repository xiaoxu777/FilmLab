#!/usr/bin/env python3
"""Write FilmLab's single-folder Finder layout, or inspect a Finder B-tree."""
import argparse
import io
import plistlib
import pprint
import struct
from pathlib import Path


def pack(fmt, *values):
    return struct.pack(">" + fmt, *values)


def unicode_name(name):
    data = name.encode("utf-16be")
    return pack("H", len(data) // 2) + data


def alias_record(volume, parts):
    """A v2 path alias for an HFS+ disk image that has yet to be created."""
    folder, filename = parts[-2:]
    # Do not borrow CNIDs or volume dates from the staging filesystem. The
    # Alias Manager's unknown values leave the Unicode volume/path authoritative.
    unknown_id = 0xffffffff
    legacy_vol = volume.encode("mac_roman", errors="replace")
    legacy_name = filename.encode("mac_roman", errors="replace")
    fixed = pack("28pI2sHI64pII8shhI2s10x", legacy_vol, 0, b"H+", 5,
                 unknown_id, legacy_name, unknown_id, 0, bytes(8), -1, -1,
                 0x0d02, bytes(2))
    def tag(number, data):
        return pack("hH", number, len(data)) + data + bytes(len(data) % 2)
    # Finder inserts a NUL after the final HFS separator in tag 2.
    hfs_path = (":".join([volume, *parts[:-1]]) + ":\0" + filename)
    extras = [
        tag(0, folder.encode("mac_roman", errors="replace")),
        tag(2, hfs_path.encode("mac_roman", errors="replace")),
        tag(14, unicode_name(filename)), tag(15, unicode_name(volume)),
        tag(18, ("/" + "/".join(parts)).encode()),
        tag(19, ("/Volumes/" + volume).encode()), tag(-1, b""),
    ]
    body = fixed + b"".join(extras)
    return pack("4xHHH", 10 + len(body), 2, 0) + body


def picture_bookmark(alias):
    """An alias-backed CFURL bookmark (CFURLCreateBookmarkDataFromAliasRecord)."""
    # Both Finder picture records then use the very same volume-relative
    # locator. No bookmark points back to the build machine or its temporary DMG.
    header_size = 64
    chunk_size = 1500
    data = bytearray(4)
    data.extend(struct.pack("<II", len(alias), 0x201) + alias)
    data.extend(bytes(-len(data) % 4))
    # Finder chunks the bookmark at byte 1500. Align its TOC to the next
    # chunk so pBB0 contains the complete index even for a short volume name.
    data.extend(bytes(max(0, chunk_size - header_size - len(data))))
    struct.pack_into("<I", data, 0, len(data))
    data.extend(struct.pack("<8I", 24, 0xfffffffe, 1, 0, 1, 0xfe00, 4, 0))
    return struct.pack("<4sIII48x", b"alis", len(data) + header_size,
                       0x10050000, header_size) + data


def layout(volume):
    parts = [".background", "background.tiff"]
    alias = alias_record(volume, parts)
    window = dict(ShowStatusBar=False, ShowToolbar=False, ShowTabView=False,
                  ContainerShowSidebar=False, ShowSidebar=False,
                  WindowBounds="{{120, 120}, {660, 448}}")
    icons = dict(backgroundType=2, backgroundImageAlias=alias,
                 backgroundColorRed=1., backgroundColorGreen=1., backgroundColorBlue=1.,
                 gridSpacing=100., gridOffsetX=0., gridOffsetY=0.,
                 scrollPositionX=0., scrollPositionY=0., textSize=12., axTextSize=12.,
                 iconSize=112., showItemInfo=False, viewOptionsVersion=1,
                 arrangeBy="none", labelOnBottom=True, showIconPreview=False)
    book = picture_bookmark(alias)
    records = [(".", key, "blob", plistlib.dumps(value, fmt=plistlib.FMT_BINARY))
               for key, value in [("bwsp", window), ("icvp", icons)]]
    records += [(".", "pBB0", "blob", book[1500:]), (".", "pBBk", "blob", book[:1500]),
                (".", "vSrn", "long", 1)]
    # Gift artwork reserves the band below the wordmark for up to two lines.
    icon_y = 247 if volume.startswith("FilmLab · ") else 215
    for name, x in [("Applications", 480), ("FilmLab.app", 180)]:
        records.append((name, "Iloc", "blob", pack("IIHHHH", x, icon_y, 65535, 65535, 65535, 0)))
    return records


def write_store(volume):
    records = layout(volume)
    leaf = bytearray(pack("II", 0, len(records)))
    for name, key, kind, value in records:
        name = name.encode("utf-16be")
        leaf.extend(pack("I", len(name) // 2) + name + (key + kind).encode("ascii"))
        if kind == "blob":
            leaf.extend(pack("I", len(value)) + value)
        else:  # vSrn is a long
            leaf.extend(pack("I", value))
    page = 4096
    while len(leaf) > page:
        page *= 2
    # Buddy block addresses are relative to byte 4. Block 0 is the allocator,
    # block 1 the DSDB superblock, block 2 the single B-tree leaf.
    root = 2048
    out = bytearray(4 + 2 * page)
    def put(offset, content):
        out[4 + offset:4 + offset + len(content)] = content
    out[:36] = pack("I4sIIII12x", 1, b"Bud1", root, 2048, root, page | (page.bit_length() - 1))
    put(32, pack("5I", 2, 0, len(records), 1, page))
    put(page, leaf)
    table = pack("5I", 3, 0, root | 11, 32 | 5, page | (page.bit_length() - 1))
    table += bytes((256 - 3) * 4) + pack("IB4sI", 1, 4, b"DSDB", 1)
    # Largest aligned free buddies between occupied blocks and up to 2 GiB.
    free = [[] for _ in range(32)]
    for begin, end in [(64, root), (4096, page), (2 * page, 1 << 31)]:
        while begin < end:
            width = (begin & -begin).bit_length() - 1
            free[width].append(begin)
            begin += 1 << width
    for offsets in free:
        table += pack("I", len(offsets)) + b"".join(pack("I", n) for n in offsets)
    put(root, table)
    return out


def read_store(path):
    raw = path.read_bytes()
    f = io.BytesIO(raw)
    def read(n):
        if n < 0 or n > len(raw) - f.tell():
            raise ValueError("truncated DS_Store")
        return f.read(n)
    def num():
        return int.from_bytes(read(4), "big")
    if read(8) != pack("I4s", 1, b"Bud1"):
        raise ValueError("missing Bud1 header")
    root = num()
    f.seek(4 + root)
    count, _ = num(), num()
    blocks = [num() for _ in range(count)]
    f.seek(4 + root + 8 + ((count + 255) // 256) * 1024)
    directories = {}
    for _ in range(num()):
        key = read(read(1)[0])
        directories[key] = num()
    def seek_block(index):
        f.seek(4 + (blocks[index] & ~31))
    seek_block(directories[b"DSDB"])
    first, _, total, nodes, _ = struct.unpack(">5I", read(20))
    seen = set()
    def walk(index):
        if index in seen:
            raise ValueError("cyclic DS_Store tree")
        seen.add(index)
        seek_block(index)
        right, count = num(), num()
        for _ in range(count):
            if right:
                left = num()
                resume = f.tell()
                yield from walk(left)
                f.seek(resume)
            name = read(num() * 2).decode("utf-16be")
            key, kind = read(4).decode("ascii"), read(4).decode("ascii")
            if kind == "blob":
                value = read(num())
            elif kind == "ustr":
                value = read(num() * 2).decode("utf-16be")
            elif kind == "type":
                value = read(4)
            elif kind == "bool":
                value = bool(read(1)[0])
            else:
                size = {"long": 4, "shor": 4, "comp": 8, "dutc": 8}[kind]
                value = int.from_bytes(read(size), "big")
            yield name, key, kind, value
        if right:
            yield from walk(right)
    result = list(walk(first))
    if len(result) != total or len(seen) != nodes:
        raise ValueError("inconsistent DSDB record or node count")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--volname")
    mode.add_argument("--dump", type=Path)
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    if args.dump:
        if args.out:
            parser.error("--dump takes no --out")
        for name, key, kind, value in read_store(args.dump):
            if kind == "blob":
                if value.startswith(b"bplist"):
                    value = plistlib.loads(value)
                elif key == "Iloc":
                    value = struct.unpack(">IIHHHH", value)
                else:
                    value = value.hex()
            print(name, key, kind, pprint.pformat(value))
    else:
        if not args.out or not args.volname or any(c in args.volname for c in "/:\0"):
            parser.error("specify a volume name and --out FILE")
        args.out.write_bytes(write_store(args.volname))


if __name__ == "__main__":
    main()
