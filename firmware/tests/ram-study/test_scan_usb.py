"""Offline USB scan tests with simulated serial, ADB, and time."""

from contextlib import nullcontext, redirect_stderr, redirect_stdout
from io import StringIO
from itertools import count
import json
import os
import re
import subprocess
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

import scan_usb as scan


PORT = "/dev/cu.usbmodemTEST"
SSID = "XuanHui-A10F"
BSSID = "12:34:56:78:90:ab"
PRIVATE = "mock-private-device-serial"
CONNECTED = f'Wifi is enabled\nWifi scanning is always available\nWifi is connected to "{SSID}"\n'
DISCONNECTED = "Wifi is enabled\nWifi is not connected\n"
REDACTED = "Wifi is connected to <unknown ssid>\n"
STATUS = {"version": "1.0.0" + scan.VERSION_SUFFIX, "slot": "ota_0", "setup": True, "ssid": SSID, "clients": 1}
BOOT = "face0102"
CONNECTED_BLE = b"I (112) xh_ble_lab: connected internal=6712/6341/2048 dma=4124/4120/2048 host_hwm=911\n"
RESET_BLE = b"W (220) xh_ble_lab: host reset reason=19\n"


def frame(ticket, *, ok=True, boot=BOOT, **fields):
    return b"XH1 " + ticket + b" " + json.dumps(dict(ok=ok, boot=boot, **fields)).encode("ascii") + b"\r\n"


class FakeWire:
    def __init__(self, *, chunk=4096):
        self.now, self.scan_start = 0.0, None
        self.pending, self.delayed, self.sent = bytearray(), [], []
        self.chunk = chunk
        self.respond = self.default_reply

    @property
    def commands(self):
        return [command for command, _ in self.sent]

    @property
    def in_waiting(self):
        for when, data in self.delayed[:]:
            if when <= self.now:
                self.delayed.remove((when, data))
                self.pending.extend(data)
        return len(self.pending)

    def queue(self, data, *, delay=0):
        self.delayed.append((self.now + delay, data))

    def read(self, size):
        if not self.pending:
            self.now += 0.079
            return b""
        n = min(size, self.chunk)
        data = bytes(self.pending[:n])
        del self.pending[:n]
        return data

    def write(self, data):
        match = re.fullmatch(rb"XH1 ([0-9a-f]{8}) (status|adv-on|adv-off|scan)\n", data)
        if not match:
            raise AssertionError("unexpected USB command")
        ticket, command = match[1], match[2].decode("ascii")
        self.sent.append((command, self.now))
        if command == "scan":
            self.scan_start = self.now
        self.respond(command, ticket)
        return len(data)

    def default_reply(self, command, ticket):
        self.queue(f"I (100) wifi: SSID: {SSID}, BSSID: {BSSID}\n".encode("ascii"))
        if command == "status":
            self.queue(frame(ticket, **STATUS))
        elif command.startswith("adv-"):
            self.queue(frame(ticket, adv=command == "adv-on", links=0))
        else:
            self.queue(b"I (111) xh_scan_diag: wifi-start rc=0 n=0 internal=5100/5100/4096 http_hwm=511\n")
            self.queue(b"I (121) xh_scan_diag: http-reply-done rc=0 n=5\n" + frame(ticket, http=200), delay=1.5)


class ParseTest(unittest.TestCase):
    def test_only_matching_independent_replies_are_parsed(self):
        ticket = b"abcd1234"
        self.assertIsNone(scan.matching_reply(b"I (56) esp: " + frame(ticket), ticket))
        self.assertIsNone(scan.matching_reply(b"XH1 11111111 invalid", ticket))
        self.assertIsNone(scan.matching_reply(b"XH1 abcd12345 invalid", ticket))
        self.assertEqual(scan.matching_reply(frame(ticket, http=200).rstrip(b"\n"), ticket),
                         {"ok": True, "http": 200, "boot": BOOT})
        for line in (b"XH1 abcd1234", b"XH1 abcd1234 [0]", frame(ticket, boot="FACE0102"),
                     frame(ticket, ok=1), b"XH1 abcd1234 {" + PRIVATE.encode("ascii")):
            with self.subTest(line=line), self.assertRaises(scan.ScanError) as err:
                scan.matching_reply(line, ticket)
            self.assertNotIn(PRIVATE, str(err.exception))

    def test_only_safe_trace_values_are_returned(self):
        record = b"I (110) xh_scan_diag: ap-leave aid=3 reason=4"
        self.assertEqual(scan.diagnostic(b"\x1b[0;32m" + record + b"\x1b[0m\r"), "ap-leave aid=3 reason=4")
        self.assertIsNone(scan.diagnostic(record + b" bssid=" + BSSID.encode("ascii")))
        self.assertIsNone(scan.diagnostic(b"I (121) xh_scan_diag: http-json-ready rc=0 n=5"))
        self.assertEqual(scan.diagnostic(CONNECTED_BLE.rstrip()), "BLE connection observed")
        self.assertEqual(scan.diagnostic(RESET_BLE.rstrip()), "BLE host reset observed")
        self.assertIsNone(scan.diagnostic(b"I (200) xh_ble_lab: disconnected internal=4100/2341/1024"))

    def test_wifi_status_variants_preserve_unknown(self):
        for text, state in (
            (CONNECTED, scan.Wifi.HOTSPOT),
            (f"Wi-Fi is connected to: {SSID}\r\n", scan.Wifi.HOTSPOT),
            (f"Wi-Fi is connected to:{SSID}", scan.Wifi.HOTSPOT),
            (f'WifiInfo: SSID: "{SSID}", BSSID: {BSSID}, Supplicant state: COMPLETED, RSSI: -54', scan.Wifi.HOTSPOT),
            (f'WifiInfo: SSID: "{SSID}", BSSID: {BSSID}, Supplicant state: DISCONNECTED', scan.Wifi.DISCONNECTED),
            (f'WifiInfo: SSID: "{SSID}", BSSID: {BSSID}, Supplicant state: ASSOCIATING', scan.Wifi.UNKNOWN),
            (f'Wifi is connected to "{SSID}-other"', scan.Wifi.OTHER),
            (f'Wifi is connected to "{SSID.lower()}"', scan.Wifi.OTHER),
            (f'Wifi is connected to "{SSID} "', scan.Wifi.OTHER),
            (f"Wifi is connected to {SSID} ", scan.Wifi.OTHER),
            (DISCONNECTED, scan.Wifi.DISCONNECTED),
            ("Wifi is disabled\nWifi scanning is always available", scan.Wifi.DISCONNECTED),
            (REDACTED, scan.Wifi.UNKNOWN),
            (CONNECTED + DISCONNECTED, scan.Wifi.UNKNOWN),
            (f"WifiInfo: SSID: {SSID}, BSSID: {BSSID}", scan.Wifi.UNKNOWN),
            ("Wifi is enabled\nWifi scanning is always available\n", scan.Wifi.UNKNOWN),
            (f"adb: device {PRIVATE} unauthorized", scan.Wifi.UNKNOWN),
        ):
            with self.subTest(text=text):
                self.assertIs(scan.wifi_association(text, SSID), state)

    def test_adb_timeout_or_nonzero_status_is_not_a_disconnect(self):
        with patch.object(scan.subprocess, "run", side_effect=subprocess.TimeoutExpired(scan.ADB, 1)) as adb:
            self.assertIs(scan.adb_wifi(SSID), scan.Wifi.UNKNOWN)
            self.assertEqual(adb.call_args.args[0], ("adb", "-d", "shell", "cmd", "wifi", "status"))
        with patch.object(scan.subprocess, "run", return_value=SimpleNamespace(returncode=1, stdout=DISCONNECTED)):
            self.assertIs(scan.adb_wifi(SSID), scan.Wifi.UNKNOWN)


class SerialConfigTest(unittest.TestCase):
    def test_selects_verified_port_and_configures_lines_before_open(self):
        seen = []

        class Port:
            def __enter__(self):
                seen.append((self.port, self.dtr, self.rts))
                return self

            def __exit__(self, *_):
                seen.append("closed")

        serial = SimpleNamespace(Serial=Mock(return_value=Port()))
        with (patch.object(scan.sys, "platform", "linux"), patch.dict(sys.modules, serial=serial),
              patch.object(scan.usb, "esp_ports", return_value=[PORT]),
              patch.object(scan.usb, "validate_port") as validate):
            with scan.open_board(None) as wire:
                self.assertIs(wire, serial.Serial.return_value)
        validate.assert_called_once_with(PORT)
        serial.Serial.assert_called_once_with(port=None, baudrate=115200, timeout=0.08, write_timeout=1, exclusive=True)
        self.assertEqual(seen, [(PORT, False, False), "closed"])

    @unittest.skipUnless(hasattr(os, "openpty"), "POSIX pseudo terminal required")
    def test_native_wire_has_raw_reads_and_writes(self):
        master, slave = os.openpty()
        try:
            with (patch.object(scan, "sleep"), scan.open_macos_wire(os.ttyname(slave)) as wire):
                os.write(master, b"XH1 native\r\n")
                self.assertEqual(wire.read(256), b"XH1 native\r\n")
                self.assertEqual(wire.write(b"status\n"), 7)
                self.assertEqual(os.read(master, 256), b"status\n")
        finally:
            os.close(slave)
            os.close(master)

    def test_no_auto_open_with_zero_or_ambiguous_ports(self):
        serial = SimpleNamespace(Serial=Mock())
        with patch.dict(sys.modules, serial=serial):
            for ports in ([], [PORT, PORT + "2"]):
                with patch.object(scan.usb, "esp_ports", return_value=ports), self.assertRaises(scan.ScanError):
                    with scan.open_board(None):
                        self.fail("invalid port count")
        serial.Serial.assert_not_called()


class RunTest(unittest.TestCase):
    def setUp(self):
        self.wire = FakeWire()
        self.out, self.err = StringIO(), StringIO()
        self.phone = lambda: CONNECTED
        self.enterContext(redirect_stdout(self.out))
        self.enterContext(redirect_stderr(self.err))
        self.enterContext(patch.object(scan, "monotonic", side_effect=lambda: self.wire.now))
        self.enterContext(patch.object(scan, "open_board", side_effect=lambda _: nullcontext(self.wire)))
        self.adb = self.enterContext(patch.object(scan.subprocess, "run", side_effect=self.adb_result))
        self.tickets = count(1)
        self.enterContext(patch.object(scan.secrets, "token_hex", side_effect=lambda n: f"{next(self.tickets):0{n * 2}x}"))

    def adb_result(self, args, **kwargs):
        self.assertEqual(args, ("adb", "-d", "shell", "cmd", "wifi", "status"))
        self.assertTrue(kwargs["capture_output"])
        return SimpleNamespace(returncode=0, stdout=self.phone(), stderr=PRIVATE)

    def assert_private(self):
        for value in (SSID, BSSID, PRIVATE):
            self.assertNotIn(value, self.out.getvalue() + self.err.getvalue())

    def test_status_only_with_fragmented_and_oversized_serial_lines(self):
        self.wire.chunk = 3

        def noisy(command, ticket):
            self.wire.queue(b"x" * (scan.LINE_LIMIT + 9) + frame(ticket, boot="1234abcd", **STATUS))
            self.wire.queue(frame(b"00000000", boot="1234abcd", **STATUS))
            self.wire.default_reply(command, ticket)

        self.wire.respond = noisy
        self.assertEqual(scan.main(["status", "--port", PORT]), 0)
        self.assertEqual(self.wire.commands, ["status"])
        self.adb.assert_not_called()
        self.assertIn(f"boot={BOOT} setup=true clients=1", self.out.getvalue())
        self.assert_private()

    def test_comparison_scans_once_per_phase_and_records_loss_and_return(self):
        def phone():
            elapsed = self.wire.now - self.wire.scan_start if self.wire.scan_start is not None else -1
            return DISCONNECTED if 0.1 <= elapsed < 1.0 else REDACTED if 1.0 <= elapsed < 2.0 else CONNECTED

        self.phone = phone
        self.assertEqual(scan.main(["compare"]), 0)
        self.assertEqual(self.wire.commands, ["status"] + [
            command for adv in ("adv-on", "adv-off", "adv-on") for command in (adv, "status", "scan", "status")])
        for (_, start), (_, trigger), (_, end) in zip(self.wire.sent[1::4], self.wire.sent[3::4], self.wire.sent[4::4]):
            self.assertGreaterEqual(trigger - start, 10)
            self.assertGreaterEqual(end - trigger, 9.5)
        self.assertEqual(self.out.getvalue().count("Hotspot association loss observed; return observed."), 3)
        self.assertIn("wifi-start rc=0", self.out.getvalue())
        self.assert_private()

    def test_compare_requires_exactly_one_reported_client(self):
        for clients in (-1, 0, 2):
            with self.subTest(clients=clients):
                self.wire = FakeWire()

                def no_count(command, ticket):
                    if command == "status":
                        self.wire.queue(frame(ticket, **dict(STATUS, clients=clients)))
                    else:
                        self.wire.default_reply(command, ticket)

                self.wire.respond = no_count
                self.assertEqual(scan.main(["compare"]), 1)
                self.assertEqual(self.wire.commands, ["status"])
                self.assertIn("Could not confirm exactly one setup-hotspot client.", self.err.getvalue())
        self.adb.assert_not_called()

    def test_compare_rejects_initial_association_to_another_hotspot(self):
        self.phone = lambda: CONNECTED.replace(SSID, "XuanHui-F000")
        self.assertEqual(scan.main(["compare"]), 1)
        self.assertEqual(self.wire.commands, ["status"])
        self.assert_private()

    def test_single_off_phase_restores_after_confirming_same_boot_and_hotspot(self):
        self.assertEqual(scan.main(["compare", "--adv", "off"]), 0)
        self.assertEqual(self.wire.commands, ["status", "adv-off", "status", "scan", "status", "status", "adv-on"])
        self.assertIn("Advertising restored to on", self.out.getvalue())

    def test_timeout_on_wrong_ticket_never_reissues_scan_and_restores_advertising(self):
        def stale(command, ticket):
            if command == "scan":
                self.wire.queue(frame(b"00000000", boot="1234abcd", http=200))
            else:
                self.wire.default_reply(command, ticket)

        self.wire.respond = stale
        self.assertEqual(scan.main(["compare", "--adv", "off"]), 1)
        self.assertEqual(self.wire.commands, ["status", "adv-off", "status", "scan", "status", "adv-on"])
        self.assertIn("No matching USB reply to scan", self.err.getvalue())
        self.assertIn("Advertising restored to on", self.out.getvalue())

    def test_malformed_matching_scan_reply_never_reissues_scan(self):
        def malformed(command, ticket):
            if command == "scan":
                self.wire.queue(b"XH1 " + ticket + b" {" + PRIVATE.encode("ascii"))
                self.wire.queue(b"\n", delay=0.1)
            else:
                self.wire.default_reply(command, ticket)

        self.wire.respond = malformed
        self.assertEqual(scan.main(["compare", "--adv", "off"]), 1)
        self.assertEqual(self.wire.commands[-3:], ["scan", "status", "adv-on"])
        self.assertIn("Invalid matching USB reply", self.err.getvalue())
        self.assert_private()

    def test_boot_change_aborts_scan_without_writing_to_new_boot(self):
        for marker in (False, True):
            with self.subTest(boot_marker=marker):
                self.wire = FakeWire()

                def reboot(command, ticket):
                    if command == "scan":
                        self.wire.queue(b"I (101) xh_scan_diag: boot reset=panic(4)\n" if marker else
                                        frame(ticket, boot="1234abcd", http=200))
                    else:
                        self.wire.default_reply(command, ticket)

                self.wire.respond = reboot
                self.assertEqual(scan.main(["compare", "--adv", "off"]), 1)
                self.assertEqual(self.wire.commands, ["status", "adv-off", "status", "scan"])
                self.assertIn("Board boot", self.err.getvalue())

    def test_unknown_recovery_is_not_reported_as_association_loss(self):
        self.phone = lambda: CONNECTED if self.wire.scan_start is None else REDACTED
        self.assertEqual(scan.main(["compare"]), 1)
        self.assertEqual(self.wire.commands, ["status", "adv-on", "status", "scan", "status"])
        self.assertIn("No confirmed hotspot loss; unknown samples leave gaps.", self.out.getvalue())
        self.assertIn("not confirmed on the hotspot", self.err.getvalue())

    def test_ble_connection_after_ack_in_same_serial_chunk_invalidates_phase(self):
        def contaminated(command, ticket):
            self.wire.default_reply(command, ticket)
            if command == "adv-on":
                self.wire.queue(CONNECTED_BLE)

        self.wire.respond = contaminated
        self.assertEqual(scan.main(["compare"]), 1)
        self.assertEqual(self.wire.commands, ["status", "adv-on"])
        self.assertIn("phase inconclusive: BLE connection observed", self.err.getvalue())

    def test_final_phone_probe_does_not_hide_pending_serial_evidence(self):
        for event, message in (
            (CONNECTED_BLE, "phase inconclusive: BLE connection observed"),
            (b"I (210) xh_scan_diag: ap-leave aid=1 reason=4\n", "clients changed during baseline"),
            (b"I (210) xh_scan_diag: boot reset=panic(4)\n", "Board boot marker seen"),
        ):
            with self.subTest(event=event):
                self.wire = FakeWire()

                def phone():
                    if self.wire.commands == ["status", "adv-on", "status"]:
                        self.wire.queue(event)
                    return CONNECTED

                self.phone = phone
                self.assertEqual(scan.main(["compare"]), 1)
                self.assertEqual(self.wire.commands, ["status", "adv-on", "status"])
                self.assertIn(message, self.err.getvalue())

    def test_ble_host_reset_during_scan_invalidates_arm_even_if_scan_succeeds(self):
        def contaminated(command, ticket):
            if command == "scan":
                self.wire.queue(RESET_BLE)
            self.wire.default_reply(command, ticket)

        self.wire.respond = contaminated
        self.assertEqual(scan.main(["compare", "--adv", "off"]), 1)
        self.assertEqual(self.wire.commands[-3:], ["scan", "status", "adv-on"])
        self.assertIn("Scan reply: HTTP 200", self.out.getvalue())
        self.assertIn("phase inconclusive: BLE host reset observed", self.err.getvalue())


if __name__ == "__main__":
    unittest.main()
