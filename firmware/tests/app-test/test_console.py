"""Offline checks for the UART driver. Never opens a real port."""
import unittest
from unittest.mock import Mock, patch

from console import Fixture, PROFILES, find_port


def idle_status(profile):
    return dict(ms=8000, profile=profile, pair="idle", read_ok=True, updating=False,
                valid=True, busy=False, confirm=False, on=False, output="idle",
                en=0, warm=0, cool=0, read_warm=0, read_cool=0)


class TestConsole(unittest.TestCase):
    def setUp(self):
        self.board = Fixture.__new__(Fixture)
        self.board.device = "010203040506"
        self.board.port = Mock()

    def test_require_one_port(self):
        with patch("console.list_ports.comports") as ports:
            ports.return_value = [Mock(vid=1, pid=2)]
            with self.assertRaises(RuntimeError):
                find_port()
            ports.return_value.append(Mock(vid=0x1a86, pid=0x7523, device="test"))
            self.assertEqual(find_port(), "test")
            ports.return_value *= 2
            with self.assertRaises(RuntimeError):
                find_port()

    def test_reject_wrong_identity_and_normal_build(self):
        self.board.port.read_until.side_effect = [
            b'XHT {"id":"010203040507","version":"1.0.0-app-test-a"}\n',
            b'XHT {"id":"010203040506","version":"1.0.0"}\n',
            b'XHT {"id":"010203040506","version":"1.0.0-dev-no-pd"}\n',
        ]
        for _ in range(3):
            with self.assertRaisesRegex(RuntimeError, "身份"):
                self.board.status()

    def test_ignore_logs_and_stale_frames(self):
        self.board.port.read_until.side_effect = [
            b'log\n', b'XHT! pending: accept / reject\n', b'XHT {not-json\n',
            b'XHT {"result":"pressed"}\n',
            b'XHT {"id":"010203040506","version":"1.0.0-app-test-b"}\n',
            b'XHT {"id":"010203040506"}\n', b'XHT {"result":"no_request"}\n',
        ]
        self.assertEqual(self.board.status()["id"], self.board.device)
        with self.assertRaisesRegex(RuntimeError, "no_request"):
            self.board.command("accept")

    def test_reject_command_injection_and_never_repeat_a_write(self):
        with self.assertRaises(ValueError):
            self.board.command("accept\nXHT reset 010203040506")
        self.board.port.write.assert_not_called()
        self.board.port.read_until.return_value = b""
        with patch("console.time.monotonic", side_effect=[0, 0, 0, 1, 1, 2.1]):
            with self.assertRaisesRegex(RuntimeError, "未应答"):
                self.board.command("reject")
        self.board.port.write.assert_called_once_with(b"\nXHT reject\n")

    def test_wait_for_boot_before_key(self):
        self.board.status = Mock(side_effect=[{"ms": 425}, {"ms": 3110}])
        self.board.port.read_until.return_value = b'XHT {"result":"pressed"}\n'
        with patch("console.time.sleep"):
            self.board.command("pair")
        self.assertEqual(self.board.status.call_count, 2)
        self.board.port.write.assert_called_once_with(b"\nXHT pair\n")

    def test_smoke_declines_in_use_board(self):
        state = idle_status("15")
        for key in ("updating", "busy", "on", "confirm", "en", "read_warm", "pair"):
            self.board.status = Mock(return_value={**state, key: True})
            with self.assertRaisesRegex(RuntimeError, "自检"):
                self.board.smoke()
        self.board.port.write.assert_not_called()

    def test_restore_supply_on_interrupted_smoke(self):
        state = idle_status("9")

        def select(command):
            profile = command.split()[1]
            if profile == "12":
                raise KeyboardInterrupt
            state["profile"] = profile
            state["pd"], state["mv"], state["ma"], state["budget_mw"] = PROFILES[profile]

        self.board.status = Mock(side_effect=state.copy)
        self.board.command = Mock(side_effect=select)
        with self.assertRaises(KeyboardInterrupt):
            self.board.smoke()
        self.board.command.assert_called_with("pd 9")


if __name__ == "__main__":
    unittest.main()
