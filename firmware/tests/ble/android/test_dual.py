"""Host-only checks for the dual-link acceptance driver."""
import asyncio
from contextlib import asynccontextmanager
import json
from pathlib import Path
import socket
import struct
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest import TestCase, mock

import dual
import probe


class Fixture:
    def __init__(self):
        self.links = 0
        self.version, self.pct, self.k = 1, 100, 5000
        self.ble = []
        self.subscribed = False
        self.logged_out = False
        self.writes = 0
        self.pair_mode = False
        self.inbox = asyncio.Queue()

    def http(self, ip, path, body, token):
        if path == "/api/status":
            return 200, dict(configured=True, project="xuanhui-hub", model="XH-HUB-01",
                             hostname="xuanhui-hub-1234.local", ip=ip, connecting=False,
                             recovery_ap=False, authenticated=bool(token), error="", boot="same", ble=True)
        if path == "/api/login":
            return 200, {"token": "test-session"}
        if token != "test-session":
            return 401, {}
        if path == "/api/logout":
            self.logged_out = True
            return 200, {}
        if path == "/api/homekit":
            return 200, dict(free_heap=50_000, min_heap=40_000, largest=28_000)
        if path == "/api/ble":
            return 200, dict(connections=self.links, bonds=2, remaining_s=0, available=True, stack_free=1500,
                             pair_mode=self.pair_mode, pending=False, physical_pairing=True)
        if path == "/api/light":
            if body:
                self.write(dual.encode_patch(**body))
            return 200, dict(boot="same", on=False, brightness=self.pct, cct_k=self.k, version=self.version,
                             power=dict(min_pct=1, max_pct=100), output=dict(fixture=False, active=False, en=False))
        raise AssertionError("unexpected path")

    def open(self, address):
        self.links += 1
        return self.read()

    def close(self):
        self.links -= 1

    def read(self):
        return struct.pack("<BBHQ", 0, self.pct, self.k, self.version)

    def write(self, patch):
        on, pct, kelvin = struct.unpack("<BBH", patch)
        if on != 255:
            raise AssertionError("board must remain off")
        self.writes += 1
        self.pct = pct or self.pct
        self.k = kelvin or self.k
        self.version += 1
        self.ble.append(self.read())
        if self.subscribed:
            self.inbox.put_nowait(self.read())

    def poll(self):
        data, self.ble = self.ble, []
        return data

    @asynccontextmanager
    async def mac(self, uuid):
        self.links += 1
        try:
            yield Mac(self)
        finally:
            self.links -= 1


class Mac:
    def __init__(self, board):
        self.board = board
        self.inbox = board.inbox

    async def subscribe(self):
        self.board.subscribed = True

    async def unsubscribe(self):
        self.board.subscribed = False

    async def read(self):
        if self.board.subscribed:
            raise AssertionError("cannot read back while subscribed")
        return dual.State.decode(self.board.read())

    async def write(self, **patch):
        self.board.write(dual.encode_patch(**patch))

    async def wait_notification(self):
        return dual.State.decode(self.inbox.get_nowait())


class DualTests(TestCase):
    def setUp(self):
        self.board = Fixture()
        args = SimpleNamespace(android="01:02:03:04:12:36", mac="mock", ip="192.168.4.2",
                               seconds=0, admin_file=None)
        self.check = dual.Check(args, self.board)

    def exercise(self):
        with mock.patch.object(dual, "connect", self.board.mac), mock.patch("builtins.print"), \
                mock.patch.object(dual, "password", return_value="fixture-secret"):
            asyncio.run(self.check.run())

    def test_roundtrip(self):
        self.exercise()
        self.assertTrue(self.check.report["pass"])
        self.assertEqual(self.check.report["scheduled_reads"], 5)
        self.assertEqual((self.board.pct, self.board.k, self.board.version), (100, 5000, 7))
        self.assertEqual(self.board.links, 0)
        self.assertTrue(self.board.logged_out)
        self.assertNotIn("fixture-secret", json.dumps(self.check.report))
        self.assertNotIn("test-session", json.dumps(self.check.report))

    def test_wrong_peer_no_writes(self):
        self.check.hostname = "other.local"
        with self.assertRaises(dual.CheckFailed):
            self.exercise()
        self.assertEqual(self.board.writes, 0)

    def test_pairing_window_blocks_test_even_with_zero_seconds(self):
        self.board.pair_mode = True
        with self.assertRaisesRegex(dual.CheckFailed, "按键配对"):
            self.exercise()
        self.assertEqual(self.board.writes, 0)
        self.assertTrue(self.board.logged_out)

    def test_duplicate_notification_stops_without_resend(self):
        original = self.board.poll
        self.board.poll = lambda: original() * 2
        with self.assertRaises(dual.CheckFailed):
            self.exercise()
        self.assertEqual(self.board.writes, 1)
        self.assertFalse(self.check.report["pass"])
        self.assertEqual(self.board.links, 0)
        self.assertTrue(self.board.logged_out)

    def test_private_file(self):
        with TemporaryDirectory() as directory:
            path = Path(directory) / "admin"
            path.write_bytes(b"test-only\n")
            path.chmod(0o644)
            with self.assertRaises(dual.CheckFailed):
                dual.password(path)
            path.chmod(0o600)
            self.assertEqual(dual.password(path), "test-only")

    def test_driver_frames_and_notifications(self):
        phone = probe.Probe()
        wire, local = socket.socketpair()
        with wire, local:
            phone.sock = local
            payload = json.dumps({"notifications": [self.board.read().hex()]}).encode()
            wire.sendall(struct.pack("!I", len(payload)) + payload)
            self.assertEqual(phone.poll(), [self.board.read()])
            size, = struct.unpack("!I", wire.recv(4))
            self.assertEqual(json.loads(wire.recv(size)), {"op": "poll"})
            wire.sendall(struct.pack("!I", 131073))
            with self.assertRaises(ConnectionError):
                phone.poll()
