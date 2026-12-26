"""Offline: synthetic ESP app images and scripted HTTP sockets (never real Wi-Fi)."""

from contextlib import ExitStack, redirect_stderr, redirect_stdout
import csv
import hashlib
import io
import json
from pathlib import Path
import re
import struct
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch
import warnings

import heap


IP = "192.168.10.40"
ELF_HASH = bytes(range(32))
PASSWORD = "sample-admin-only"
TOKEN = "12ab" * 12
SECRET_CODE = "987-65-432"
SECRET_PAYLOAD = "payload-canary"
STAGE = "A-wifi-idle"
KEYS = ("start_heap", "pairing_min", "free_heap", "min_heap", "largest", "http_stack",
        "worker_stack", "loop_stack", "controllers", "sessions")


def digest(body):
    return bytes(body) + hashlib.sha256(body).digest()


def app_bin(project=b"xuanhui-hub", version=b"1.0.0"):
    header = bytearray(24)
    header[0], header[1], header[12], header[23] = 0xE9, 1, 5, 1
    descriptor = bytearray(256)
    descriptor[:4] = b"\x32\x54\xcd\xab"
    descriptor[16:48] = version.ljust(32, b"\0")
    descriptor[48:80] = project.ljust(32, b"\0")
    descriptor[144:176] = ELF_HASH
    body = header + struct.pack("<II", 0x3C000020, len(descriptor)) + descriptor
    checksum = 0xEF
    for byte in descriptor:
        checksum ^= byte
    body.extend(bytes(15 - (len(body) % 16)))
    body.append(checksum)
    return digest(body)


def response(value, status=200, headers=b""):
    data = value if isinstance(value, bytes) else json.dumps(value).encode("ascii")
    return (f"HTTP/1.1 {status} Test\r\nContent-Length: {len(data)}\r\n".encode("ascii")
            + headers + b"\r\n" + data)


class FakeSocket:
    """Feed fake HTTP/1.1 wire replies to the real stdlib HTTPConnection."""

    def __init__(self, peer, replies):
        self.peer = peer
        self.replies = iter(replies)
        self.sent = bytearray()
        self.closed = False

    def setsockopt(self, *_):
        pass

    def getpeername(self):
        return self.peer

    def sendall(self, data):
        if self.closed:
            raise AssertionError("mock socket was already closed")
        self.sent.extend(data)

    def makefile(self, *_):
        return io.BytesIO(next(self.replies))

    def close(self):
        self.closed = True

    def paths(self):
        return re.findall(rb"(?:^|\r\n)([A-Z]+ /api/[a-z]+) HTTP/1\.1", self.sent)


class ImageTest(unittest.TestCase):
    def test_pins_elf_hash_for_production_and_lab(self):
        for project, version in [(b"xuanhui-hub", b"1.0.0"), (b"xuanhui-ble-lab", b"1.0.0-ble-periph2")]:
            data = app_bin(project, version)
            image = heap.image_identity(data)
            self.assertEqual((image.project, image.version), (project.decode(), version.decode()))
            self.assertEqual(image.elf_hash, ELF_HASH.hex())
            self.assertNotEqual(image.elf_hash, data[-32:].hex())

    def test_rejects_bad_app_structure_and_both_bad_checksums(self):
        app = app_bin()
        for label, data in [
            ("truncated", app[:319]),
            ("merged", bytes(32768) + app),
            ("chip", digest(app[:12] + b"\x01" + app[13:-32])),
            ("no digest flag", digest(app[:23] + b"\x00" + app[24:-32])),
            ("segment length", digest(app[:28] + struct.pack("<I", 0xFFFFFFFC) + app[32:-32])),
            ("descriptor magic", digest(app[:32] + b"\x00\x00\x00\x00" + app[36:-33]
                                        + bytes([app[-33] ^ 0x32 ^ 0x54 ^ 0xCD ^ 0xAB]))),
            ("unknown project", app_bin(project=b"not-xuanhui")),
            ("invalid version", app_bin(version=b"a/b")),
            ("non-HomeKit bench build", app_bin(version=b"load-bench-7")),
            ("bad appended SHA", app[:-1] + bytes([app[-1] ^ 1])),
            ("bad ESP checksum with correct SHA", digest(app[:-33] + bytes([app[-33] ^ 1]))),
        ]:
            with self.subTest(label=label), self.assertRaises(heap.SampleError):
                heap.image_identity(data)


class SamplerTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = Path(directory.name)
        self.image = self.directory / "lab.bin"
        self.image.write_bytes(app_bin())
        self.status = {
            "ip": IP, "configured": True, "connecting": False, "recovery_ap": False,
            "model": "XH-HUB-01", "project": "xuanhui-hub", "version": "1.0.0",
            "image": ELF_HASH.hex(), "valid": True, "boot": "0123456789abcdef",
            "slot": "ota_0", "target": "ota_1", "ssid": "ssid-canary",
        }
        self.hk = dict(zip(KEYS, (39000, 20780, 32100, 20100, 14500, 1000, 1200, 2200, 1, 2)),
                       code=SECRET_CODE, payload=SECRET_PAYLOAD, id="device-id-canary", online=True)
        self.preflight = response(self.status)
        self.logged_in = (self.preflight, response({"token": TOKEN}))

    def run_cli(self, script, *options, ip=IP, password=PASSWORD):
        sockets, pending = [], iter(script)

        def connect(address, *_):
            self.assertEqual(address, (ip, 80))
            sock = FakeSocket(address, next(pending))
            sockets.append(sock)
            return sock

        argv = ["--ip", ip, "--image", str(self.image), "--stage", STAGE,
                "--samples", "1", "--interval", "0.25", *options]
        out, err = io.StringIO(), io.StringIO()
        with ExitStack() as stack:
            stack.enter_context(patch("socket.create_connection", side_effect=connect))
            prompt = stack.enter_context(patch.object(heap.getpass, "getpass"))
            sleep = stack.enter_context(patch.object(heap.time, "sleep"))
            stack.enter_context(redirect_stdout(out))
            stack.enter_context(redirect_stderr(err))
            if callable(password):
                prompt.side_effect = password
            else:
                prompt.return_value = password
            try:
                code = heap.main(argv)
            except SystemExit as error:
                code = error.code
        self.assertEqual(len(sockets), len(script))
        self.assertTrue(all(sock.closed for sock in sockets))
        result = SimpleNamespace(code=code, out=out.getvalue(), err=err.getvalue(),
                                 sockets=sockets, prompt=prompt, sleep=sleep)
        for secret in (PASSWORD, TOKEN, SECRET_CODE, SECRET_PAYLOAD, "device-id-canary", "ssid-canary"):
            self.assertNotIn(secret, result.out + result.err)
        return result

    def test_csv_uses_only_allowlisted_metrics_and_event_label(self):
        second_hk = dict(self.hk)
        del second_hk["loop_stack"]
        result = self.run_cli([(self.preflight,), self.logged_in, (self.preflight, response(self.hk)),
                               (self.preflight, response(second_hk)), (self.preflight, response({}))],
                              "--samples", "2")
        self.assertEqual(result.code, 0, result.err)
        result.prompt.assert_called_once()
        result.sleep.assert_called_once_with(0.25)
        reader = csv.DictReader(io.StringIO(result.out))
        self.assertEqual(tuple(reader.fieldnames), ("stage", "sample", "elapsed_s", "ota_valid", *KEYS))
        first, second = reader
        self.assertEqual(first["stage"], STAGE)
        self.assertEqual((first["sample"], second["sample"]), ("1", "2"))
        self.assertEqual(first["ota_valid"], "1")
        self.assertGreaterEqual(float(first["elapsed_s"]), 0)
        self.assertEqual({key: first[key] for key in KEYS}, {key: str(self.hk[key]) for key in KEYS})
        self.assertEqual(second["loop_stack"], "")

        routes = [b"POST /api/login", b"GET /api/homekit", b"GET /api/homekit", b"POST /api/logout"]
        self.assertEqual([sock.paths() for sock in result.sockets],
                         [[b"GET /api/status"], *([b"GET /api/status", route] for route in routes)])
        self.assertIn(json.dumps({"password": PASSWORD}).encode(), result.sockets[1].sent)
        for index, sock in enumerate(result.sockets):
            self.assertIn(b"X-XH-Request: 1\r\n", sock.sent)
            self.assertEqual(sock.sent.count(b"X-XH-Session: " + TOKEN.encode()), int(index >= 2))

    def test_output_creates_new_csv_without_overwriting(self):
        output = self.directory / "trial.csv"
        options = ("--output", str(output))
        run = self.run_cli([(self.preflight,), self.logged_in, (self.preflight, response(self.hk)),
                            (self.preflight, response({}))], *options)
        self.assertEqual((run.code, run.out), (0, ""))
        first = output.read_text(encoding="utf-8")
        self.assertIn(STAGE, first)
        self.assertNotIn(SECRET_CODE, first)
        self.assertNotIn(SECRET_PAYLOAD, first)
        refused = self.run_cli([(self.preflight,)], *options)
        self.assertEqual(refused.code, 1)
        refused.prompt.assert_not_called()
        self.assertEqual(output.read_text(encoding="utf-8"), first)

    def test_preflight_requires_matching_identity_and_station_boot(self):
        for key, wrong in [("ip", "192.168.10.41"), ("model", "XH-HUB-02"), ("project", "xuanhui-ble-lab"),
                           ("version", "1.0.1"), ("image", app_bin()[-32:].hex()), ("configured", False),
                           ("connecting", True), ("recovery_ap", True), ("valid", 1),
                           ("boot", "unknown"), ("target", "ota_0")]:
            with self.subTest(key=key):
                run = self.run_cli([(response(dict(self.status, **{key: wrong})),)])
                self.assertEqual((run.code, run.out), (1, ""))
                run.prompt.assert_not_called()
                self.assertEqual(run.sockets[0].paths(), [b"GET /api/status"])

    def test_unverified_ota_boot_is_reported_but_not_mislabeled_valid(self):
        state = response(dict(self.status, valid=False))
        run = self.run_cli([(state,), (state, response({"token": TOKEN})),
                            (state, response(self.hk)), (state, response({}))])
        self.assertEqual(run.code, 0)
        self.assertEqual(next(csv.DictReader(io.StringIO(run.out)))["ota_valid"], "0")
        self.assertIn("OTA valid=false", run.err)

    def test_only_explicit_rfc1918_or_link_local_ipv4(self):
        for ip in ("127.0.0.1", "8.8.8.8", "100.64.0.1", "172.32.0.1", "192.0.2.1", "::1",
                   "xuanhui-hub.local", "192.168.10.40:80", "http://192.168.10.40", "192.168.10.40/24"):
            with self.subTest(ip=ip):
                result = self.run_cli([], ip=ip)
                self.assertEqual(result.code, 2)
                result.prompt.assert_not_called()
        for ip in ("10.1.2.3", "172.16.0.1", "169.254.1.40"):
            with self.subTest(ip=ip):
                # Reach the no-credential status call (fail its identity deliberately).
                result = self.run_cli([(self.preflight,)], ip=ip)
                self.assertEqual(result.code, 1)
                result.prompt.assert_not_called()

    def test_unsafe_arguments_do_not_echo_or_contact_device(self):
        for options in [("--password", PASSWORD), ("--stage", "=2+2"), ("--interval", "nan"),
                        ("--samples", "0"), ("--output", str(self.directory / ".ota-device.json"))]:
            with self.subTest(option=options[0]):
                result = self.run_cli([], *options)
                self.assertEqual(result.code, 2)
                result.prompt.assert_not_called()

    def test_no_password_if_boot_changes_or_tcp_is_closed_after_probe(self):
        for status in [response(dict(self.status, boot="9999999999999999")),
                       response(self.status, headers=b"Connection: close\r\n")]:
            result = self.run_cli([(self.preflight,), (status,)])
            self.assertEqual(result.code, 1)
            result.prompt.assert_called_once()
            self.assertEqual(result.sockets[1].paths(), [b"GET /api/status"])
            self.assertNotIn(PASSWORD.encode(), result.sockets[1].sent)

    def test_no_token_or_logout_after_boot_changes_during_sampling(self):
        changed = response(dict(self.status, boot="9999999999999999"))
        result = self.run_cli([(self.preflight,), self.logged_in,
                               (self.preflight, response(self.hk)), (changed,)], "--samples", "2")
        self.assertEqual(result.code, 1)
        self.assertEqual(len(list(csv.DictReader(io.StringIO(result.out)))), 1)
        self.assertEqual(result.sockets[-1].paths(), [b"GET /api/status"])
        self.assertNotIn(TOKEN.encode(), result.sockets[-1].sent)

    def test_logout_rechecks_boot_before_sending_session(self):
        changed = response(dict(self.status, slot="ota_1", target="ota_0"))
        result = self.run_cli([(self.preflight,), self.logged_in, (self.preflight, response(self.hk)), (changed,)])
        self.assertEqual(result.code, 0)
        self.assertIn("could not confirm logout", result.err)
        self.assertEqual(result.sockets[-1].paths(), [b"GET /api/status"])
        self.assertNotIn(TOKEN.encode(), result.sockets[-1].sent)

    def test_redirect_and_malformed_json_stop_without_echo(self):
        canary = json.dumps(self.hk).encode()
        for status in [response(canary, status=307, headers=b"Location: http://192.168.10.41/\r\n"),
                       response(canary[:-1]), response(canary + b" " * 8192)]:
            result = self.run_cli([(self.preflight,), self.logged_in, (self.preflight, status),
                                   (self.preflight, response({}))])
            self.assertEqual(result.code, 1)
            self.assertEqual(len(list(csv.DictReader(io.StringIO(result.out)))), 0)
            self.assertEqual(result.sockets[-1].paths(), [b"GET /api/status", b"POST /api/logout"])

    def test_password_prompt_never_uses_echo_or_accepts_empty_password(self):
        def fallback(_):
            warnings.warn("echoed fallback", heap.getpass.GetPassWarning)
            self.fail("getpass would next prompt with echo enabled")

        for password in ("", fallback):
            result = self.run_cli([(self.preflight,)], password=password)
            self.assertEqual((result.code, result.out), (1, ""))
            result.prompt.assert_called_once()

    def test_rejects_non_numeric_counters(self):
        for bad in (False, -1, 2.5, "32", None, 2**32):
            with self.subTest(value=bad), self.assertRaises(heap.SampleError):
                heap.metrics(dict(self.hk, free_heap=bad))


if __name__ == "__main__":
    unittest.main()
