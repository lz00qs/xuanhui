"""Collect only the USB image, three verified updates, console and usage instructions."""
import hashlib
from pathlib import Path
import sys
from zipfile import ZipFile, ZIP_DEFLATED

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
import ble_ota_sign
import ota


def kit_guide():
    readme = (ota.ROOT / "README.md").read_text(encoding="utf-8")
    _, start, section = readme.partition("<!-- app-test-kit:start -->")
    content, end, _ = section.partition("<!-- app-test-kit:end -->")
    if not start or not end or not content.strip():
        raise ValueError("firmware/README.md 缺少 App 测试板套件说明")
    return ("# 玄晖 App 测试板\n\n" + content.strip() + "\n").encode()


def usb_image(usb):
    # Reconstruct the exact four flash segments. In particular, no NVS
    # contents or other data from a connected board may enter the archive.
    merged = bytearray()
    for offset, segment in (
        (0, "bootloader/bootloader.bin"),
        (0x8000, "partition_table/partition-table.bin"),
        (0xf000, "ota_data_initial.bin"),
        (0x20000, ota.APP_TEST_IMAGE.name),
    ):
        if offset < len(merged):
            raise ValueError("重叠的 USB 烧录区段")
        merged.extend(b"\xff" * (offset - len(merged)))
        merged.extend((usb.parent / segment).read_bytes())
    if merged != usb.read_bytes():
        raise ValueError("USB 合并镜像与测试板布局或本次构建不符")
    return merged


def collect():
    build = ota.APP_TEST_IMAGE.parent
    usb = build / "xuanhui-app-test-usb-a.bin"
    files = {usb.name: usb_image(usb)}
    _, public_path = ota.signing_config(build)
    public = ble_ota_sign.load_public(public_path)
    if (build / "esp-idf/main/ble-ota-key.h").read_bytes() != ble_ota_sign.header(public):
        raise ValueError("构建公钥与验签公钥不符")
    release = (ota.ROOT.parent / "VERSION").read_text().strip()
    for variant in "abr":
        version = release + "-app-test-" + variant
        path = ota.package_path(ota.APP_TEST_IMAGE, version)
        package = path.with_suffix(".xhota")
        data = package.read_bytes()
        image = ble_ota_sign.verify(data, public)
        if (ota.image_version(image) != version or image != path.read_bytes()
                or (variant == "a" and image != ota.APP_TEST_IMAGE.read_bytes())):
            raise ValueError(f"升级包与测试镜像不符 {version}")
        files[package.name] = data
    files["console.py"] = Path(__file__).with_name("console.py").read_bytes()
    files["README.md"] = kit_guide()
    files["SHA256SUMS"] = "".join(f"{hashlib.sha256(data).hexdigest()}  {name}\n"
                                  for name, data in files.items()).encode()
    return files


if __name__ == "__main__":
    entries = collect()
    target = ota.APP_TEST_IMAGE.parent / "xuanhui-app-test-kit.zip"
    with ZipFile(target.with_suffix(".tmp"), "w", compression=ZIP_DEFLATED) as archive:
        for name, data in entries.items():
            archive.writestr(name, data)
    target.with_suffix(".tmp").replace(target)
    print("Verified", target)
