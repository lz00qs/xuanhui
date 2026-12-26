"""Offline checks for evidence integrity; no fake result is an on-board measurement."""

from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest import mock

import acceptance as acc
import ble
import runtime_ram as ram


def meters(tick, *, host=720, current=99000, low=76000, largest=90000):
    return (f"I ({tick}) xh_ble_lab: monitor internal={current}/{low}/{largest} "
            f"dma=60000/54000/45000 host_hwm={host}").encode()


def counters(tick, *, links=0, writes=2, tx_ok=4, tx_skip=0, op=0):
    return (f"I ({tick}) xh_ble_lab: op={op} sync=1 adv={int(links < 2)} links={links} writes={writes} "
            f"tx_ok={tx_ok} tx_error=0 tx_skip={tx_skip} store_refused=0").encode()


class MonitorTests(unittest.TestCase):
    def setUp(self):
        self.board = ram.Board(None)

    def ingest(self, tick, **kw):
        self.board.line(meters(tick))
        self.board.line(counters(tick + 1, **kw))

    def test_only_boot_pinned_paired_monitor_records_enter_sample(self):
        self.ingest(100)
        self.assertIsNone(self.board.last)
        self.board.boot = "12345678"
        self.board.line(counters(201))  # Read started halfway through this pair.
        self.assertIsNone(self.board.last)
        self.board.line(b"\x1b[0;32m" + meters(10000) + b"\x1b[0m\r")
        self.board.line(b"I (10001) xh_network: unrelated/private log content")
        self.board.line(counters(10002))
        entry = {"samples": []}
        self.board.arm(0, (0, 0), entry)
        self.ingest(20000)
        self.assertEqual(entry["samples"], [dict(t_ms=10000, internal=(99000, 76000, 90000),
            dma=(60000, 54000, 45000), host_hwm=720, adv=1, links=0, writes=2, tx_ok=4,
            tx_error=0, tx_skip=0, store_refused=0)])

    def test_phase_boundary_does_not_keep_old_first_half(self):
        self.board.boot = "12345678"
        self.board.line(meters(10000))
        entry = {"samples": []}
        self.board.arm(1, (0, 0), entry)
        self.board.line(counters(10001, links=0))
        self.ingest(20000, links=1)
        self.assertEqual([item["t_ms"] for item in entry["samples"]], [10000])

    def test_never_bridge_a_missing_line_or_tick(self):
        for data, reason in (([counters(10000)], "ORPHANED"),
                             ([meters(10000), meters(10000)], "MISSING_OR_INVALID"),
                             ([meters(10000), counters(11000)], "MISALIGNED"),
                             ([meters(20000), counters(20001)], "TELEMETRY_GAP"),
                             ([meters(1), counters(2)], "UPTIME_REGRESSION")):
            with self.subTest(reason=reason):
                self.setUp()
                self.board.boot = "12345678"
                self.ingest(0)
                with self.assertRaisesRegex(acc.Stop, reason):
                    for line in data:
                        self.board.line(line)

    def test_invalid_metrics_and_growing_historical_minima_are_not_good_data(self):
        self.board.boot = "12345678"
        self.ingest(0)
        self.board.line(meters(10000, host=800))
        with self.assertRaisesRegex(acc.Stop, "REGRESSION"):
            self.board.line(counters(10001))
        self.board.line(meters(10000, low=120000))
        with self.assertRaisesRegex(acc.Stop, "INVALID_RAM_METRIC_VALUES"):
            self.board.line(counters(10001))

    def test_disconnect_inside_stable_phase_fails_even_before_next_monitor(self):
        self.board.boot = "12345678"
        self.board.arm(2, (0, 0), {"samples": []})
        with self.assertRaisesRegex(acc.Stop, "UNEXPECTED_BLE_CONNECTION_TRANSITION"):
            self.board.line(b"I (1002) xh_ble_lab: disconnect reason=531 links=1")

    def test_counter_deltas_include_all_failure_and_store_counters(self):
        before = dict(writes=7, tx_ok=14, tx_error=1, tx_skip=2, store_refused=3)
        after = dict(before, writes=8, tx_ok=16)
        self.assertEqual(ram.require_counts(before, after, 1)["tx_ok"], 2)
        for key in ram.COUNTERS:
            with self.subTest(key=key), self.assertRaisesRegex(acc.Stop, "COUNTER_DELTA"):
                ram.require_counts(before, dict(after, **{key: after[key] + 1}), 1)


class OperationTests(unittest.IsolatedAsyncioTestCase):
    async def test_intended_disconnect_can_arrive_after_central_completion(self):
        board = ram.Board(None)
        board.connects = 2
        entry = {"samples": []}

        async def board_callback(_delay):
            self.assertEqual(entry["gap_confirmation"]["observed"], [2, 0])
            self.assertIsNone(board.capture)
            board.disconnects += 1

        with mock.patch.object(ram.asyncio, "sleep", side_effect=board_callback) as wait:
            await ram.confirm_gap(board, entry, (2, 0), (2, 1))
        wait.assert_awaited_once()
        self.assertEqual(entry, {"gap_confirmation": {"expected": [2, 1], "observed": [2, 1]}, "samples": []})

    async def test_transition_requires_expected_counts_not_just_target_link_count(self):
        board = ram.Board(None)
        board.connects, board.disconnects = (3, 2)  # One link, but with an extra connect and disconnect.
        entry = {}
        with self.assertRaisesRegex(acc.Stop, "UNEXPECTED_BLE_CONNECTION_TRANSITION") as err:
            await ram.confirm_gap(board, entry, (2, 0), (2, 1))
        self.assertEqual(err.exception.status, "FAIL")
        self.assertEqual(entry["gap_confirmation"]["observed"], [3, 2])

    async def test_missing_gap_event_times_out_without_accepting_a_sample(self):
        board = ram.Board(None)
        board.connects = 2
        entry = {"samples": []}
        with self.assertRaisesRegex(acc.Stop, "EXPECTED_BOARD_GAP_TRANSITION_NOT_CONFIRMED"):
            await ram.confirm_gap(board, entry, (2, 0), (2, 1), seconds=0)
        self.assertEqual(entry["samples"], [])
        self.assertIsNone(board.capture)

    async def test_mac_peer_cannot_be_replaced_by_another_unique_advertisement(self):
        expected, other = "a", "b"
        correct = mock.Mock()
        wrong = mock.Mock()
        for matches in ({}, {other: wrong}, {expected: correct, other: wrong}):
            with self.subTest(matches=matches), mock.patch.object(ble, "scan", return_value=matches):
                with self.assertRaisesRegex(acc.Stop, "NO_UNIQUE_PINNED_MAC_LAB_ADVERTISEMENT"):
                    await ram.unique_device(None, expected)
        with mock.patch.object(ble, "scan", return_value={expected: correct}):
            self.assertIs(await ram.unique_device(None, expected), correct.device)

    async def test_callback_proof_cannot_replay_ambiguous_write(self):
        write = mock.AsyncMock(side_effect=OSError("private backend detail"))
        mac = (mock.Mock(write_gatt_char=write), object(), [], lambda: True)
        android = mock.Mock(poll=mock.AsyncMock(return_value=[]))
        rows = []
        with self.assertRaisesRegex(acc.Stop, "ACK_UNAVAILABLE_NOT_REPLAYED"):
            await ram.mock_write(mac, android, ble.MockState(0, 50, 0, 8), ble.COMMANDS[0], rows)
        write.assert_awaited_once()
        self.assertEqual(rows, [dict(write_ack=False)])

    async def test_partial_run_is_not_pass_and_keeps_completed_stage(self):
        run = ram.Run(2)
        self.assertEqual(run.finish(), 3)
        run.entry["result"] = "PASS"
        run.stage = "wifi_idle"
        run.entry["result"] = "FAIL"
        self.assertEqual(run.finish(), 1)
        self.assertEqual(run.data["stages"]["pin_fixture"]["result"], "PASS")


class FixtureTests(unittest.TestCase):
    def test_bluetooth_offset_is_only_in_last_octet(self):
        self.assertEqual(ram.c3_lab_bluetooth_address("02:00:00:00:af:ff"), "02:00:00:00:AF:01")

    def test_mac_pin_accepts_one_uuid_and_never_reports_bad_input(self):
        peer = "01234567-89ab-cdef-0123-456789abcdef"
        with TemporaryDirectory() as directory:
            path = Path(directory) / "pin"
            for invalid in (None, "unrelated/private input", peer + " " * 40 + "extra", peer.replace("-", "")):
                with self.subTest(), self.assertRaisesRegex(acc.Stop, "^PRIVATE_MAC_PEER_PIN_UNAVAILABLE$"):
                    if invalid is not None:
                        path.write_text(invalid, encoding="ascii")
                    ram.mac_peer_file(path)
            path.write_text(peer.upper() + "\n", encoding="ascii")
            self.assertEqual(ram.mac_peer_file(path), peer)
