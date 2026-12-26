"""Offline BLE OTA tests. Optionally pass paths to built XuanHui application binaries."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import runpy
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from cryptography.hazmat.primitives import serialization as pem
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
import ble_ota_sign as ble

fixture = runpy.run_path(str(Path(__file__).with_name("test-image.py")))["fixture"]


class PackageTest(unittest.TestCase):
    def setUp(self):
        self.private = Ed25519PrivateKey.generate()
        self.public = self.private.public_key()

    def test_wire_format(self):
        for source in [None, *images]:
            with self.subTest(source=source):
                image = source.read_bytes() if source else fixture()
                package = ble.sign(image, self.private)
                prefix = b"\x01" + len(image).to_bytes(4, "little") + hashlib.sha256(image).digest()
                self.assertEqual(package[:37], prefix)
                self.public.verify(package[37:101], prefix)
                self.assertEqual(package[101:], image)
                self.assertEqual(ble.verify(package, self.public), image)
                if source:
                    print(f"PASS {source} ({len(image)} bytes + 101 byte manifest)")

    def test_tampering_and_wrong_key(self):
        package = ble.sign(fixture(), self.private)
        with self.assertRaises(ValueError):
            ble.verify(package, Ed25519PrivateKey.generate().public_key())
        for offset in (0, 1, 5, 37, 100, 101, len(package) - 1):
            damaged = bytearray(package)
            damaged[offset] ^= 1
            with self.subTest(offset=offset), self.assertRaises(ValueError):
                ble.verify(bytes(damaged), self.public)
        for invalid in (package[:100], package[:-1], package + b"\0"):
            with self.assertRaises(ValueError):
                ble.verify(invalid, self.public)

    def test_only_valid_applications(self):
        for image in (fixture(project=b"xuanhui-ble-lab"), fixture(chip=1), fixture()[:-1]):
            with self.assertRaises(RuntimeError):
                ble.sign(image, self.private)
            # Validation also applies to a correctly signed non-application.
            prefix = b"\x01" + len(image).to_bytes(4, "little") + hashlib.sha256(image).digest()
            with self.assertRaises(RuntimeError):
                ble.verify(prefix + self.private.sign(prefix) + image, self.public)


class FileTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.private = self.root / "private.pem"
        self.public = self.root / "public.pem"

    def cli(self, *args, success=True):
        result = subprocess.run([sys.executable, "-B", ble.__file__, *args], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0 if success else 1, result.stderr)
        self.assertNotIn("Traceback", result.stderr)

    def test_keygen_header_sign_verify(self):
        self.cli("keygen", "--private", self.private, "--public", self.public)
        self.assertTrue(self.private.read_bytes().startswith(b"-----BEGIN PRIVATE KEY-----"))
        self.assertTrue(self.public.read_bytes().startswith(b"-----BEGIN PUBLIC KEY-----"))
        raw = ble.load_private(self.private).public_key().public_bytes(pem.Encoding.Raw, pem.PublicFormat.Raw)
        header = self.root / "key.h"
        self.cli("header", "--public", self.public, "--output", header)
        text = header.read_text("ascii")
        self.assertIn("static const uint8_t xh_ota_public_key[32]", text)
        self.assertEqual(bytes(int(v, 16) for v in re.findall(r"0x[\da-f]{2}", text)), raw)
        source = self.root / "app.bin"
        source.write_bytes(fixture())
        package = source.with_suffix(".xhota")
        self.cli("sign", "--private", self.private, "--image", source)
        check = ("verify", "--public", self.public, "--package", package, "--image", source)
        self.cli(*check)
        source.write_bytes(fixture(version=b"1.0.1"))
        self.cli(*check, success=False)
        self.cli("sign", "--private", self.private, "--image", source, "--output", package)
        self.cli(*check)

    def test_no_key_overwrite(self):
        ble.keygen(self.private, self.public)
        secret, public = self.private.read_bytes(), self.public.read_bytes()
        fresh = self.root / "fresh.pem"
        for priv, pub in ((self.private, fresh), (fresh, self.public)):
            with self.assertRaises(FileExistsError):
                ble.keygen(priv, pub)
            self.assertFalse(fresh.exists())
        with self.assertRaises(ValueError):
            ble.keygen(fresh, fresh)
        with self.assertRaises(ValueError):
            ble.write_output(self.private, b"data", self.private)
        self.assertTrue(self.private.read_bytes() == secret)
        self.assertEqual(self.public.read_bytes(), public)

    def test_local_packaging(self):
        ble.keygen(self.private, self.public)
        image = fixture(version=b"1.2.3-dev-no-pd")
        source = self.root / "app.bin"
        source.write_bytes(image)
        with patch.object(ble.ota, "KEYS", self.root):
            ble.ota.package_image(source, sign_local=True)
            target = ble.ota.package_path(source, "1.2.3-dev-no-pd")
            self.assertEqual(target.read_bytes(), image)
            signed = target.with_suffix(".xhota")
            self.assertEqual(ble.verify(signed.read_bytes(), ble.load_public(self.public)), image)
            self.assertEqual(ble.ota.signed_image(signed.read_bytes()), image)
            # A mismatched private key must not replace a working artifact.
            old = signed.read_bytes()
            self.public.write_bytes(Ed25519PrivateKey.generate().public_key().public_bytes(
                pem.Encoding.PEM, pem.PublicFormat.SubjectPublicKeyInfo))
            with self.assertRaises(ValueError):
                ble.ota.package_image(source, sign_local=True)
            self.assertEqual(signed.read_bytes(), old)

    @unittest.skipUnless(os.name == "posix", "POSIX permissions")
    def test_private_permissions(self):
        ble.keygen(self.private, self.public)
        self.assertEqual(stat.S_IMODE(self.private.stat().st_mode), 0o600)
        for mode in (0o640, 0o604):
            self.private.chmod(mode)
            with self.assertRaises(ValueError):
                ble.load_private(self.private)

    def test_wrong_key_type(self):
        key = X25519PrivateKey.generate()
        self.private.write_bytes(key.private_bytes(pem.Encoding.PEM, pem.PrivateFormat.PKCS8, pem.NoEncryption()))
        self.private.chmod(0o600)
        self.public.write_bytes(key.public_key().public_bytes(pem.Encoding.PEM, pem.PublicFormat.SubjectPublicKeyInfo))
        with self.assertRaisesRegex(ValueError, "Ed25519"):
            ble.load_private(self.private)
        with self.assertRaisesRegex(ValueError, "Ed25519"):
            ble.load_public(self.public)


images = []
if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("images", type=Path, nargs="*")
    images = parser.parse_args().images
    unittest.main(argv=sys.argv[:1])
