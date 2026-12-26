"""Host-side tests for the USB and ATT batch boundaries. No ADB or network."""
import base64
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
from tempfile import TemporaryDirectory
from unittest import TestCase, mock

import probe


class AndroidOtaTests(TestCase):
    def setUp(self):
        self.phone = probe.Probe()

    def test_existing_bond_only(self):
        address = "aa:bb:cc:00:00:01"
        with mock.patch.object(self.phone, "_call", return_value={"state": "0032a00f" + "00" * 8}) as call:
            self.phone.open(address)
            with self.assertRaises(TypeError):
                self.phone.open(address, pair=True)
            call.assert_called_once_with(op="open", address=address.upper(), pair=False)

    def test_mtu_status_and_command(self):
        payload = bytes(range(100))
        with mock.patch.object(self.phone, "_call", side_effect=[
                {"mtu": 247}, {"value": payload.hex()}, {}, {"mtu": 103}]) as call:
            self.assertEqual(self.phone.ota_mtu(), 247)
            self.assertEqual(self.phone.ota_status(), payload)
            self.phone.ota_command(payload)
            call.assert_called_with(op="ota_command", value=base64.b64encode(payload).decode())
            with self.assertRaisesRegex(RuntimeError, "ota_bad_mtu"):
                self.phone.ota_mtu()

    def test_wire_size_and_offsets(self):
        data = bytes(range(256)) * 65
        wire, local = socket.socketpair()
        with wire, local, ThreadPoolExecutor(max_workers=1) as worker:
            wire.settimeout(3)
            local.settimeout(3)
            self.phone.sock = local
            sending = worker.submit(self.phone.ota_data, 0x123456, data)
            for pos in (0, 16384):
                size, = struct.unpack("!I", probe._exact(wire, 4))
                self.assertLessEqual(size, 22 * 1024)
                body = json.loads(probe._exact(wire, size))
                self.assertEqual(body["offset"], 0x123456 + pos)
                self.assertEqual(body["op"], "ota_data")
                self.assertEqual(base64.b64decode(body["value"]), data[pos:pos + 16384])
                wire.sendall(struct.pack("!I", 2) + b"{}")
            sending.result()

    def test_stop_on_ambiguous_ack(self):
        with mock.patch.object(self.phone, "_call", side_effect=[{}, RuntimeError("disconnected")]) as call:
            with self.assertRaisesRegex(RuntimeError, "disconnected"):
                self.phone.ota_data(0, bytes(3 * 16384))
            self.assertEqual(call.call_count, 2)

    def test_bad_ranges_never_send(self):
        with mock.patch.object(self.phone, "_call") as call:
            for offset, data in ((-1, b"a"), (0, b""), (True, b"a"), (0xffffffff, b"ab")):
                with self.assertRaises(ValueError):
                    self.phone.ota_data(offset, data)
            for invalid in (b"", bytes(513)):
                with self.assertRaises(ValueError):
                    self.phone.ota_command(invalid)
            call.assert_not_called()

    def test_android_packetizer(self):
        root = Path(__file__).resolve().parent
        java = Path(os.environ.get("JAVA_HOME", "/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home"))
        if not (java / "bin/javac").is_file():
            self.skipTest("set JAVA_HOME to run the Android packetizer on the host JVM")
        with TemporaryDirectory() as classes:
            subprocess.run([java / "bin/javac", "--release", "11", "-d", classes,
                            root / "OtaFrames.java", root / "jvm/OtaFramesTest.java"], check=True)
            subprocess.run([java / "bin/java", "-cp", classes, "org.xuanhui.bleprobe.OtaFramesTest"], check=True)
