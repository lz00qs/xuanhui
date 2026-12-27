"""Offline OTA checks. Pass built application .bin paths to verify the actual packages."""
import argparse
import hashlib
import json
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
import ota


def fixture(project=b"xuanhui-hub", version=b"1.0.0", chip=5):
    # Synthetic header only. Never written to disk or sent to a device.
    data = bytearray(288)
    data[0], data[12] = 0xe9, chip
    data[32:36] = bytes.fromhex("3254cdab")
    data[48:80] = version.ljust(32, b"\0")
    data[80:112] = project.ljust(32, b"\0")
    return bytes(data) + hashlib.sha256(data).digest()


class ImageTest(unittest.TestCase):
    def test_identity_and_version(self):
        data = fixture()
        self.assertEqual(ota.image_version(data), "1.0.0")
        for invalid in [fixture(project=b"xuanhui-bar"), fixture(project=b"xuanhui-ble-lab"),
                        fixture(chip=1), fixture(version=b""), fixture(version=b"1/2"),
                        fixture(version=b"x"*32), data[:288], data[:-1] + bytes([data[-1] ^ 1])]:
            with self.assertRaises(RuntimeError):
                ota.image_version(invalid)

    def test_package_names(self):
        for version, label in [("1.2.3", "1.2.3"), ("v1.2.3", "1.2.3"),
                               ("8s-1.17", "8s-1.17"), ("load-bench-7", "load-bench-7")]:
            self.assertEqual(ota.package_path(ota.IMAGE, version).name, f"xuanhui-hub-v{label}.bin")

    def test_upload_policy(self):
        for dev, label in [(False, "1.2.3"), (True, "1.2.3-dev-no-pd")]:
            image = fixture(version=label.encode())
            old = dict(version=label, capacity=len(image), authenticated=True)
            new = dict(old, signed_ota=True, dev_board=dev, developer=False)
            with self.subTest(label=label), patch.object(ota, "signed_package", return_value=b"signed") as read:
                self.assertEqual(ota.upload_body(image, new), b"signed")
                read.assert_called_with(ota.DEV_IMAGE if dev else ota.IMAGE, image)
                self.assertEqual(ota.upload_body(image, dict(new, developer=True)), b"signed")
                self.assertEqual(ota.upload_body(image, dict(new, developer=True), developer_bin=True), image)
                self.assertEqual(ota.upload_body(image, old, legacy_bin=True), image)
                for status, flags in [
                    (old, {}), (old, dict(developer_bin=True)), (new, dict(legacy_bin=True)),
                    (new, dict(developer_bin=True)), (dict(new, signed_ota=False), {}),
                    (dict(new, capacity=len(image) - 1), {}), (dict(new, dev_board=not dev), {}),
                    (dict(new, authenticated=False, developer=True), dict(developer_bin=True)),
                    (dict(new, dev_board=not dev, developer=True), dict(developer_bin=True)),
                    (dict(old, version="1.0.0" if dev else "1.0.0-dev-no-pd"), dict(legacy_bin=True)),
                ]:
                    with self.assertRaises(RuntimeError):
                        ota.upload_body(image, status, **flags)
                read.side_effect = RuntimeError("bad package")
                with self.assertRaisesRegex(RuntimeError, "bad package"):
                    ota.upload_body(image, dict(new, developer=True))

    def test_signed_board_versions(self):
        for label in ["1.2", "01.2.3", "v1.2.3", "1.2.3-test", "1.0.0-dev", "load-bench-7"]:
            with self.assertRaises(RuntimeError):
                ota.board_type(label)

    def test_app_test_isolation(self):
        for suffix in "abr":
            version = "1.2.3-app-test-" + suffix
            image = fixture(version=version.encode())
            board = dict(version=version, signed_ota=True, dev_board=False, app_test=True,
                         authenticated=True, developer=True, capacity=len(image))
            with patch.object(ota, "signed_package", return_value=b"signed") as read:
                self.assertEqual(ota.upload_body(image, board), b"signed")
                read.assert_called_once_with(ota.APP_TEST_IMAGE, image)
            self.assertEqual(ota.upload_body(image, board, developer_bin=True), image)
            for dev in (False, True):
                other = fixture(version=b"1.2.3-dev-no-pd" if dev else b"1.2.3")
                with self.assertRaises(RuntimeError):
                    ota.upload_body(other, board, developer_bin=True)
                with self.assertRaises(RuntimeError):
                    ota.upload_body(image, dict(board, dev_board=dev, app_test=False), developer_bin=True)
            with self.assertRaises(RuntimeError):
                ota.upload_body(image, dict(version="1.0.0", capacity=len(image)), legacy_bin=True)
        for version in ("1.0.0-app-test", "1.0.0-app-test-rr", "1.0.0-app-test-x"):
            with self.assertRaises(RuntimeError):
                ota.board_type(version)

    def test_built_packages(self):
        for source in images:
            with self.subTest(source=source):
                data = source.read_bytes()
                version = ota.image_version(data)
                info = json.loads((source.parent / "project_description.json").read_text())
                self.assertEqual(info["project_name"], "xuanhui-hub")
                self.assertEqual(info["project_version"], version)
                self.assertEqual(info["app_bin"], source.name)
                self.assertEqual(info["target"], "esp32c3")
                self.assertNotIn(b"xh_scan_diag\0", data)
                self.assertNotIn(b"/api/scan-diag/ble\0", data)
                self.assertNotIn(b"xh_scan_usb\0", data)
                self.assertEqual(b"XHT status" in data, "-app-test-" in version)
                self.assertEqual(ota.package_path(source, version).read_bytes(), data)
                if not version.startswith("load-bench-"):
                    self.assertEqual(ota.signed_package(source, data)[101:], data)
                print(f"PASS {source} {version} ({len(data)} bytes)")

    def test_ble_lab_images(self):
        for source in lab_images:
            with self.subTest(source=source):
                data = source.read_bytes()
                info = json.loads((source.parent / "project_description.json").read_text())
                version = data[48:80].split(b"\0", 1)[0].decode("ascii")
                self.assertEqual(data[0], 0xE9)
                self.assertEqual(data[12:14], b"\x05\x00")
                self.assertEqual(data[32:36], b"\x32\x54\xcd\xab")
                self.assertLessEqual(len(version), 31)
                self.assertEqual(data[80:112].split(b"\0", 1)[0], b"xuanhui-ble-lab")
                self.assertEqual(hashlib.sha256(data[:-32]).digest(), data[-32:])
                self.assertEqual(info["project_name"], "xuanhui-ble-lab")
                self.assertEqual(info["project_version"], version)
                self.assertRegex(version, r"^\d+\.\d+\.\d+-ble-(stock3|periph3|periph2(?:-diag(?:-ab|-usb)?)?|small2|flash2)$")
                self.assertEqual(b"xh_scan_diag\0" in data, version.endswith(("-diag", "-diag-ab", "-diag-usb")))
                self.assertEqual(b"/api/scan-diag/ble\0" in data, version.endswith("-diag-ab"))
                self.assertEqual(b"xh_scan_usb\0" in data, version.endswith("-diag-usb"))
                self.assertEqual(info["app_bin"], source.name)
                self.assertEqual(info["target"], "esp32c3")
                self.assertFalse(any((source.parent / "ota").glob("*.bin")))
                with self.assertRaises(RuntimeError):
                    ota.image_version(data)
                print(f"PASS {source} {version} ({len(data)} bytes, not a production OTA image)")


images, lab_images = [], []
if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("images", type=Path, nargs="*")
    parser.add_argument("--ble-lab", type=Path, nargs="+", default=[])
    args = parser.parse_args()
    images, lab_images = args.images, args.ble_lab
    unittest.main(argv=sys.argv[:1])
