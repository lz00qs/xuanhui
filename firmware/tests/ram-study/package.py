"""Build the offline Mac kit from the seven existing ram-study build directories."""

import argparse
from hashlib import md5, sha256
import json
import os
from pathlib import Path
import struct
from tempfile import TemporaryDirectory
import zipfile

from usb import (APP_CAPACITY, APP_OFFSET, FLASH_BYTES, PROFILES, ROOT, digest,
                 plausible_flash, require)


KIT = "xuanhui-ram-study-mac"
README_HEADING = "#### macOS 预编译试验包：备份、A/B、BLE、恢复"
LAYOUT = (
    (1, 2, 0x9000, 0x6000, b"nvs", 0),
    (1, 0, 0xF000, 0x2000, b"otadata", 0),
    (1, 1, 0x11000, 0x1000, b"phy_init", 0),
    (0, 16, APP_OFFSET, APP_CAPACITY, b"ota_0", 0),
    (0, 17, 0x1D0000, APP_CAPACITY, b"ota_1", 0),
)


def validate_layout(table):
    record = struct.Struct("<HBBII16sI")
    require(len(table) == 0xC00, "unexpected partition table size")
    for i, expected in enumerate(LAYOUT):
        magic, kind, sub, offset, size, label, flags = record.unpack_from(table, i * record.size)
        require(magic == 0x50AA and (kind, sub, offset, size, label.rstrip(b"\0"), flags) == expected,
                f"unexpected partition table entry {i}")
    end = len(LAYOUT) * record.size
    require(table[end : end + 32] == b"\xeb\xeb" + b"\xff" * 14 + md5(table[:end]).digest()
            and table[end + 32 :] == b"\xff" * (len(table) - end - 32), "invalid partition table trailer")


def validate_image(data, name):
    require(len(data) >= 320 and data[0] == 0xE9 and data[12:14] == b"\x05\x00",
            f"{name}: not an ESP32-C3 image")
    require(data[23] == 1 and sha256(data[:-32]).digest() == data[-32:], f"{name}: invalid appended digest")


def load_profile(build_root, name, merge):
    production = name in ("reference", "optimized")
    build = build_root / name / "firmware" / ("build" if production else f"build-ble-{name}")
    project = "xuanhui-hub" if production else "xuanhui-ble-lab"
    files = {"0x0": "bootloader/bootloader.bin", "0x8000": "partition_table/partition-table.bin",
             "0xf000": "ota_data_initial.bin", "0x20000": f"{project}.bin"}
    args = json.loads((build / "flasher_args.json").read_text(encoding="utf-8"))
    require(args["flash_files"] == files and args["extra_esptool_args"]["chip"] == "esp32c3"
            and args["flash_settings"] == {"flash_mode": "dio", "flash_freq": "80m", "flash_size": "4MB"},
            f"{name}: unexpected flasher settings")
    boot, table, ota, app = ((build / files[k]).read_bytes() for k in files)
    validate_image(boot, f"{name} bootloader")
    validate_image(app, f"{name} app")
    require(boot[2:4] == b"\x02\x2f" and len(boot) <= 0x8000, f"{name}: wrong bootloader settings")
    validate_layout(table)
    require(ota == b"\xff" * 0x2000 and len(app) <= APP_CAPACITY, f"{name}: wrong OTA data or app size")
    require(app[32:36] == b"\x32\x54\xcd\xab" and app[80:112].rstrip(b"\0").decode("ascii") == project,
            f"{name}: wrong app descriptor")
    label = app[48:80].rstrip(b"\0").decode("ascii")
    require(label == ("1.0.0" if production else f"1.0.0-ble-{name}") and any(app[176:208]),
            f"{name}: wrong test version or ELF hash")
    parts = list(zip((int(k, 16) for k in files), (boot, table, ota, app), strict=True))
    full = merge(parts, "esp32c3", pad_to_size="4MB")
    plausible_flash(full)
    # Compare every byte to the build artifacts and check that no other data (notably NVS,
    # phy_init, ota_1) can be carried in from a working directory or from an old unit.
    end = 0
    for start, payload in [*parts, (FLASH_BYTES, b"")]:
        require(start >= end and full[end:start] == b"\xff" * (start - end)
                and full[start : start + len(payload)] == payload, f"{name}: merge data/offset mismatch")
        end = start + len(payload)
    entry = {"project": project, "version": label, "image_elf_sha256": app[176:208].hex(),
             "app_bytes": len(app), "app_sha256": digest(app), "factory_sha256": digest(full)}
    return full, app, entry


def write_member(archive, name, data, mode=0o644):
    info = zipfile.ZipInfo(f"{KIT}/{name}")
    info.create_system = 3  # UNIX: keep the launcher executable on extraction.
    info.external_attr = (0o100000 | mode) << 16
    archive.writestr(info, data, zipfile.ZIP_DEFLATED, compresslevel=9)


def build_zip(build_root, output, merge):
    require(not output.exists() and not output.is_symlink(), "output exists; choose another --output path")
    source = (ROOT.parent / "README.md").read_text(encoding="utf-8")
    _, heading, section = source.partition(f"\n{README_HEADING}\n")
    require(heading, "kit instructions not found in the test guide")
    readme = "# 玄晖 · macOS 固件试验包\n" + section.split("\n#### ", 1)[0]
    profiles = {name: load_profile(build_root, name, merge) for name in PROFILES}
    require(len({entry["image_elf_sha256"] for _, _, entry in profiles.values()}) == len(profiles),
            "expected a distinct application build for each profile")
    manifest = {"format": 1, "chip": "esp32c3", "flash_bytes": FLASH_BYTES,
                "profiles": {name: entry for name, (_, _, entry) in profiles.items()}}
    with TemporaryDirectory(prefix=".ram-study-", dir=output.parent) as temp:
        candidate = Path(temp) / output.name
        with zipfile.ZipFile(candidate, "x") as archive:
            write_member(archive, "README.md", readme)
            write_member(archive, "manifest.json", json.dumps(manifest, indent=2) + "\n")
            write_member(archive, "LICENSE", (ROOT.parents[2] / "LICENSE").read_bytes())
            for name in ("xh", "usb.py", "heap.py", "ble.py", "requirements.txt"):
                write_member(archive, name, (ROOT / name).read_bytes(), 0o755 if name == "xh" else 0o644)
            for name, (full, app, _) in profiles.items():
                write_member(archive, f"profiles/{name}/factory.bin", full)
                write_member(archive, f"profiles/{name}/app.bin", app)
        with zipfile.ZipFile(candidate) as archive:
            require(archive.testzip() is None, "zip readback failed")
        os.link(candidate, output)  # Publish the complete archive; never replace an existing file.


def main():
    import esptool

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-root", type=Path, default=ROOT.parents[1] / "build" / "ram-study")
    parser.add_argument("--output", type=Path, default=ROOT.parents[1] / "build" / f"{KIT}.zip")
    args = parser.parse_args()
    try:
        build_zip(args.build_root, args.output, esptool.merge_bin)
    except (OSError, ValueError, KeyError) as exc:
        parser.exit(1, f"Kit not written: {exc}\n")
    print(f"{digest(args.output.read_bytes())}  {args.output.resolve()}")


if __name__ == "__main__":
    main()
