"""Host-only signed package and BLE update state machine checks. No ADB."""
from hashlib import sha256
import json
from pathlib import Path
import struct
from tempfile import TemporaryDirectory
from unittest import TestCase, mock

import ble_update as client

try:
    import ble_ota_sign as signer
except ModuleNotFoundError as exc:
    if exc.name != "cryptography":
        raise
    signer = None


ADDRESS = "04:01:02:03:04:05"


def image(tag, version=b"1.0.0-dev-no-pd"):
    data = bytearray(131488)
    data[0], data[12] = 0xe9, 5
    data[32:36] = bytes.fromhex("3254cdab")
    data[48:80] = version.ljust(32, b"\0")
    data[80:112] = b"xuanhui-hub".ljust(32, b"\0")
    data[176:208] = sha256(tag).digest()
    return bytes(data) + sha256(data).digest()


OLD, NEW = image(b"old"), image(b"new")


class Phone:
    """A single physical board, reached through one or more fresh probe sockets."""

    def __init__(self):
        self.elf, self.boot_elf = OLD[176:208], NEW[176:208]
        self.slot, self.boot_slot = 17, 16
        self.dev = self.valid = self.boot_valid = 1
        self.state = self.error = self.processed = self.total = self.on = 0
        self.addresses, self.commands, self.offsets = [], [], []
        self.image = bytearray()
        self.mtu, self.lag, self.opens, self.exits = 247, False, 0, 0
        self.mode = None

    def __enter__(self):
        self.opens += 1
        return self

    def __exit__(self, *_):
        self.exits += 1

    def open(self, address):
        self.addresses.append(address)
        if self.opens > 1:
            if self.mode == "slow_boot" and self.opens == 2:
                raise ConnectionError("private detail")
            if self.mode == "never_boot":
                raise TimeoutError("private detail")
            if self.state == 4:
                self.elf, self.slot, self.valid = self.boot_elf, self.boot_slot, self.boot_valid
                self.state = self.total = self.processed = 0
        return struct.pack("<BBHQ", self.on, 40, 3500, 9)

    def ota_mtu(self):
        return self.mtu

    def ota_command(self, command):
        self.commands.append(command)
        if command[:1] == b"\x01":
            self.state, self.total = 1, int.from_bytes(command[1:5], "little")
            self.error = 0
            if self.mode == "start_lost":
                raise TimeoutError("private detail")
            if self.mode == "refused":
                self.state, self.error = 5, 3
        elif command == b"\x02":
            self.state = 3
            if self.mode == "commit_lost":
                self.state = 4
                raise RuntimeError("disconnected")
            if self.mode == "integrity":
                self.state, self.error = 5, 7
        elif command == b"\x03":
            self.state, self.error = 5, 1
        else:
            raise AssertionError("unexpected command")

    def ota_data(self, offset, data):
        assert self.state == 2 and self.processed == offset == len(self.image)
        assert 0 < len(data) <= 16384
        self.offsets.append(offset)
        self.image.extend(data)
        if self.mode == "data_lost":
            raise TimeoutError("private detail")
        self.lag = True

    def ota_status(self):
        if self.mode == "short":
            return bytes(63)
        raw = struct.pack("<BBBB6I32s4B", 1, self.state, self.error, self.slot,
                          self.processed, self.total, 51000, 42000, 35000, 1700, self.elf,
                          self.valid, self.dev, 0, 0)
        if self.state == 1:
            self.state = 2
        elif self.state == 3:
            self.state = 4
            if self.mode == "accepted_lost":
                raise RuntimeError("disconnected")
            if self.mode == "commit_short":
                return raw[:11]
        elif self.lag:
            if self.mode != "stalled":
                self.lag = False
                self.processed = len(self.image) + int(self.mode == "overrun")
        return raw


class ProtocolTests(TestCase):
    def test_status(self):
        phone = Phone()
        value = phone.ota_status()
        s = client.Status.decode(value)
        self.assertEqual((s.elf, s.dev, s.slot, s.stack_free), (OLD[176:208], 1, 17, 1700))
        self.assertEqual(client.Status.decode(value[:61] + bytes([2, 2, 0])).dev, 2)
        self.assertEqual(client.image_metadata(image(b"fixture", b"1.0.0-app-test-b"))[0], 2)
        for field, bad in [(0, 2), (1, 6), (2, 10), (3, 18), (4, 1), (60, 2), (61, 3), (62, 1)]:
            with self.subTest(field=field), self.assertRaises(client.Failure):
                client.Status.decode(value[:field] + bytes([bad]) + value[field + 1:])


class UploadTests(TestCase):
    def setUp(self):
        if signer is None:
            self.skipTest("Use the ESP-IDF Python interpreter with cryptography")
        work = TemporaryDirectory()
        self.addCleanup(work.cleanup)
        root = Path(work.name)
        self.current, self.package, self.public = root / "old.bin", root / "new.xhota", root / "key.pem"
        self.current.write_bytes(OLD)
        self.key = signer.Ed25519PrivateKey.generate()
        self.public.write_bytes(self.key.public_key().public_bytes(
            signer.pem.Encoding.PEM, signer.pem.PublicFormat.SubjectPublicKeyInfo))
        self.package.write_bytes(signer.sign(NEW, self.key))
        self.clock = 0.0

    def sleep(self, duration):
        self.clock += duration

    def check(self, phone, expected=False, address=ADDRESS):
        with mock.patch.object(client.time, "monotonic", lambda: self.clock), \
                mock.patch.object(client.time, "sleep", self.sleep):
            result = client.update(address, self.current, self.package, self.public, phone_factory=lambda: phone)
        self.assertEqual(result["pass"], expected, result)
        self.assertEqual(phone.opens, phone.exits)
        for secret in (ADDRESS, self.current.parent.name, "private detail", phone.elf.hex()):
            self.assertNotIn(secret, json.dumps(result))
        return result

    def test_end_to_end(self):
        for mode in (None, "slow_boot", "commit_lost", "accepted_lost", "commit_short"):
            with self.subTest(mode=mode):
                phone = Phone()
                phone.mode = mode
                report = self.check(phone, True)
                self.assertEqual(phone.commands, [self.package.read_bytes()[:101], b"\x02"])
                self.assertEqual(phone.image, NEW)
                self.assertEqual(phone.offsets, list(range(0, len(NEW), 16384)))
                self.assertEqual(phone.addresses, [ADDRESS] * phone.opens)
                self.assertEqual((report["from_slot"], report["to_slot"]), (1, 0))
                self.assertTrue(report["valid"])
                self.assertEqual(report["confirmed_bytes"], len(NEW))
                self.assertIn(131072, [r["processed"] for r in report["samples"]])
                self.assertEqual(report["commit_ack"], mode != "commit_lost")
                self.assertEqual(report["accepted"], mode in (None, "slow_boot"))

    def test_reject_before_connecting(self):
        phone = Phone()
        self.check(phone, address="not-a-device")
        self.check(phone, address="FF:FF:FF:FF:FF:FF")
        signed = self.package.read_bytes()
        for data in (signed[:100], signed[:-1], signed[:-1] + bytes([signed[-1] ^ 1]),
                     signer.sign(OLD, self.key), signer.sign(NEW, signer.Ed25519PrivateKey.generate()),
                     signer.sign(image(b"mode", b"1.0.0"), self.key),
                     signer.sign(image(b"fixture", b"load-bench-7"), self.key)):
            self.package.write_bytes(data)
            self.check(phone)
        self.assertFalse(phone.opens)

    def test_preflight_never_writes(self):
        for field, value in (("dev", 0), ("on", 1), ("elf", NEW[176:208]), ("state", 2),
                             ("mtu", 103), ("slot", 15), ("mode", "short")):
            with self.subTest(field=field):
                phone = Phone()
                setattr(phone, field, value)
                self.check(phone)
                self.assertFalse(phone.commands)

    def test_first_ota_after_usb_flash(self):
        phone = Phone()
        phone.valid, phone.slot, phone.boot_slot = 0, 16, 17
        result = self.check(phone, True)
        self.assertFalse(result["from_valid"])
        self.assertTrue(result["valid"])
        self.assertEqual((result["from_slot"], result["to_slot"]), (0, 1))

    def test_ambiguous_transfer_does_not_resend(self):
        for mode, batches in (("start_lost", 0), ("data_lost", 1), ("refused", 0),
                              ("stalled", 1), ("overrun", 1)):
            with self.subTest(mode=mode):
                phone = Phone()
                phone.mode = mode
                r = self.check(phone)
                self.assertEqual(len(phone.offsets), batches)
                self.assertEqual(len(phone.commands), 1 + int(mode in ("stalled", "overrun")))
                self.assertEqual(phone.commands[1:], [b"\x03"] if mode in ("stalled", "overrun") else [])
                self.assertFalse(r["commit_sent"])

    def test_reboot_required(self):
        for field, value in (("boot_slot", 17), ("boot_elf", OLD[176:208]), ("boot_valid", 0),
                             ("mode", "never_boot"), ("mode", "integrity")):
            with self.subTest(field=field):
                phone = Phone()
                setattr(phone, field, value)
                self.check(phone)
                self.assertEqual(phone.commands, [self.package.read_bytes()[:101], b"\x02"])
