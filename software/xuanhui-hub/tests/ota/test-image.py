"""Offline OTA checks. Pass built application .bin paths to verify the actual packages."""
import hashlib
import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
import ota


def fixture(project=b"xuanhui-hub", version=b"sw2-8s-1.17", chip=5):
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
        self.assertEqual(ota.image_version(data), "sw2-8s-1.17")
        for invalid in [fixture(project=b"xuanhui-bar"), fixture(chip=1), fixture(version=b""),
                        fixture(version=b"1/2"), fixture(version=b"x"*32), data[:288],
                        data[:-1] + bytes([data[-1] ^ 1])]:
            with self.assertRaises(RuntimeError):
                ota.image_version(invalid)

    def test_package_names(self):
        for version, label in [("1.2.3", "1.2.3"), ("v1.2.3", "1.2.3"),
                               ("sw2-8s-1.17", "sw2-8s-1.17"), ("load-bench-7", "load-bench-7")]:
            self.assertEqual(ota.package_path(ota.IMAGE, version).name, f"xuanhui-hub-v{label}.bin")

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
                self.assertEqual(ota.package_path(source, version).read_bytes(), data)
                print(f"PASS {source} {version} ({len(data)} bytes)")


images = []
if __name__ == "__main__":
    images = [Path(arg) for arg in sys.argv[1:]]
    unittest.main(argv=sys.argv[:1])
