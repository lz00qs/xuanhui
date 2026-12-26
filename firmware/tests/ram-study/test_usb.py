"""Offline USB safety and operation-order regression tests; no ports are opened."""

from contextlib import contextmanager, redirect_stdout
from io import StringIO
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import MagicMock, Mock, call, patch

import usb


PORT = "/dev/cu.usbmodemTEST"
MAC = "02:11:22:33:44:55"


def full_image(app=b""):
    data = bytearray(b"\xff" * usb.FLASH_BYTES)
    data[0], data[12:14], data[0x8000:0x8002] = 0xE9, b"\x05\x00", b"\xaa\x50"
    data[usb.APP_OFFSET:usb.APP_OFFSET + len(app)] = app
    return bytes(data)


class TransferTest(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.backup = self.root / "original"
        self.original = full_image(b"mock original")
        self.app = b"mock trial app" * 32
        self.trial = full_image(self.app)
        self.rom = SimpleNamespace(CHIP_NAME="ESP32-C3", secure_download_mode=False,
                                   uses_usb_jtag_serial=Mock(return_value=True),
                                   get_secure_boot_enabled=Mock(return_value=False),
                                   get_flash_encryption_enabled=Mock(return_value=False),
                                   read_mac=Mock(return_value=bytes.fromhex(MAC.replace(":", ""))))
        self.stub = object()
        self.tool = Mock()
        self.tool.run_stub.return_value = self.stub
        self.tool.detect_flash_size.return_value = "4MB"
        self.tool.read_flash.return_value = self.original
        self.connect = Mock(side_effect=self.connection)
        self.enterContext(patch.object(usb, "ROOT", self.root))
        self.enterContext(redirect_stdout(StringIO()))
        self.enterContext(patch.object(usb.sys.stdin, "isatty", return_value=True))

    @contextmanager
    def connection(self, port, *, manual_boot):
        self.assertEqual(port, PORT)
        mac = usb.check_device(self.rom, self.tool)
        yield self.tool, self.rom, mac

    def run_command(self, command, prompt=None):
        usb.transfer(SimpleNamespace(command=command, port=PORT, backup=self.backup, profile="reference", manual_boot=False),
                     self.connect, prompt if prompt is not None else Mock(side_effect=AssertionError("unexpected prompt")))

    def install_profile(self):
        test_dir = self.root / "profiles" / "reference"
        test_dir.mkdir(parents=True)
        (test_dir / "app.bin").write_bytes(self.app)
        (test_dir / "factory.bin").write_bytes(self.trial)
        manifest = {"format": 1, "chip": "esp32c3", "flash_bytes": usb.FLASH_BYTES, "profiles": {
            "reference": {"factory_sha256": usb.digest(self.trial), "app_sha256": usb.digest(self.app)}}}
        (self.root / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
        return test_dir

    def assert_no_write(self):
        self.tool.write_flash.assert_not_called()

    def test_backup_verifies_device_before_saving_and_stays_private(self):
        def verify(esp, segments):
            self.assertIs(esp, self.stub)
            self.assertEqual(segments, [(0, self.original)])
            self.assertFalse(self.backup.exists())

        self.tool.verify_flash.side_effect = verify
        self.run_command("backup")
        self.assertEqual(self.tool.mock_calls, [call.attach_flash(self.rom), call.detect_flash_size(self.rom),
                         call.run_stub(self.rom), call.attach_flash(self.stub),
                         call.read_flash(self.stub, 0, usb.FLASH_BYTES), call.verify_flash(self.stub, [(0, self.original)])])
        self.assertEqual(usb.read_backup(self.backup), (MAC, self.original))
        self.assertEqual(self.backup.stat().st_mode & 0o077, 0)
        for path in self.backup.iterdir():
            self.assertEqual(path.stat().st_mode & 0o077, 0)

    def test_backup_verify_failure_leaves_no_backup(self):
        self.tool.verify_flash.side_effect = RuntimeError("fake mismatch")
        with self.assertRaisesRegex(RuntimeError, "fake mismatch"):
            self.run_command("backup")
        self.assertFalse(self.backup.exists())
        self.assert_no_write()

    def test_backup_wont_overwrite_an_existing_directory_or_dangling_link(self):
        self.backup.mkdir()
        with self.assertRaisesRegex(ValueError, "已存在"):
            self.run_command("backup")
        self.backup = self.root / "link"
        self.backup.symlink_to(self.root / "absent")
        with self.assertRaisesRegex(ValueError, "已存在"):
            self.run_command("backup")
        self.connect.assert_not_called()

    def test_rejects_other_chips_transport_or_security_modes_before_stub(self):
        restrictions = {"CHIP_NAME": "ESP32-S3", "secure_download_mode": True,
                        "uses_usb_jtag_serial": Mock(return_value=False),
                        "get_secure_boot_enabled": Mock(return_value=True),
                        "get_flash_encryption_enabled": Mock(return_value=True)}
        for name, value in restrictions.items():
            with self.subTest(name=name), patch.object(self.rom, name, value):
                with self.assertRaises(ValueError):
                    self.run_command("backup")
        self.tool.attach_flash.assert_not_called()
        self.tool.run_stub.assert_not_called()
        self.assert_no_write()

    def test_rejects_different_flash_size(self):
        self.tool.detect_flash_size.return_value = "8MB"
        with self.assertRaisesRegex(ValueError, "4 MiB Flash"):
            self.run_command("backup")
        self.tool.run_stub.assert_not_called()

    def test_restore_rejects_tampered_backup_before_connection(self):
        usb.save_backup(self.backup, self.original, MAC)
        with (self.backup / "flash.bin").open("r+b") as stream:
            stream.seek(-1, 2)
            stream.write(b"\0")
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            self.run_command("restore")
        self.connect.assert_not_called()

    def test_flash_rejects_tampered_package_before_connection(self):
        usb.save_backup(self.backup, self.original, MAC)
        (self.install_profile() / "app.bin").write_bytes(self.app[:-1])
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            self.run_command("flash")
        self.connect.assert_not_called()

    def test_restore_rejects_different_board_before_prompt(self):
        usb.save_backup(self.backup, self.original, "02:00:00:00:00:01")
        with self.assertRaisesRegex(ValueError, "MAC"):
            self.run_command("restore")
        self.tool.run_stub.assert_not_called()
        self.assert_no_write()

    def test_write_requires_interactive_exact_confirmation(self):
        usb.save_backup(self.backup, self.original, MAC)
        self.install_profile()
        with patch.object(usb.sys.stdin, "isatty", return_value=False):
            with self.assertRaisesRegex(ValueError, "交互终端"):
                self.run_command("flash")
        with self.assertRaisesRegex(ValueError, "未确认"):
            self.run_command("flash", Mock(return_value="RESTORE"))
        self.tool.run_stub.assert_not_called()
        self.assert_no_write()

    def test_confirmed_flash_and_restore_write_and_verify_exact_bytes(self):
        usb.save_backup(self.backup, self.original, MAC)
        self.install_profile()
        for command, phrase, blob in (("flash", "FLASH reference", self.trial),
                                      ("restore", "RESTORE", self.original)):
            with self.subTest(command=command):
                self.tool.reset_mock()
                prompt = Mock(return_value=phrase)
                self.run_command(command, prompt)
                self.assertIn(phrase, prompt.call_args.args[0])
                self.assertEqual(self.tool.mock_calls[-2:], [call.write_flash(self.stub, [(0, blob)], compress=True),
                                                            call.verify_flash(self.stub, [(0, blob)])])
                self.assertEqual(usb.read_backup(self.backup), (MAC, self.original))


class PortTest(unittest.TestCase):
    def test_manual_boot_syncs_with_rom_without_reset(self):
        opened = MagicMock()
        tool = SimpleNamespace(detect_chip=Mock(return_value=opened))
        with (patch.dict(sys.modules, esptool=tool), patch.object(usb, "validate_port") as validate,
              patch.object(usb, "version", return_value=usb.TOOLS["esptool"]),
              patch.object(usb, "check_device", return_value=MAC)):
            for manual, mode in ((False, "default-reset"), (True, "no-reset")):
                with self.subTest(manual=manual), usb.rom_connection(PORT, manual_boot=manual) as result:
                    self.assertEqual(result, (tool, opened.__enter__.return_value, MAC))
                    validate.assert_called_with(PORT)
                    tool.detect_chip.assert_called_with(port=PORT, connect_mode=mode, connect_attempts=4)

    def test_accepts_only_an_enumerated_mac_esp_port(self):
        with patch.object(usb, "esp_ports", return_value=[PORT]):
            usb.validate_port(PORT)
            for name in ("/dev/cu.usbmodemOTHER", "/dev/tty.usbmodemTEST", "socket://10.0.0.8:80", "../" + PORT):
                with self.subTest(name=name), self.assertRaises(ValueError):
                    usb.validate_port(name)


if __name__ == "__main__":
    unittest.main()
