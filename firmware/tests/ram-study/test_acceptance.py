"""Offline acceptance evidence tests; fakes do not represent physical observations."""

import asyncio
from contextlib import redirect_stdout
from io import StringIO
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest import IsolatedAsyncioTestCase, TestCase, mock

import acceptance as check
import acceptance_report
import ble
import scan_usb


BOOT = "0123456789abcdef"
HOTSPOT = "XuanHui-0012"
IP = "192.168.99.50"
REDACT = "private-input-do-not-publish"
EMPTY = ble.MockState(0, 50, 0, 0)


class EvidenceTests(TestCase):
    def test_allow_private_space_but_not_the_hotspot_or_public_hosts(self):
        for good in (IP, "192.168.4.100", "172.16.1.1", "10.204.0.3"):
            self.assertEqual(check.lan_ip(good), good)
        for bad in (None, 167772161, "192.168.4.1", "127.0.0.1", "192.0.2.1", "169.254.11.9", "192.168.1.01", "1.1.1.1"):
            with self.subTest(bad=bad), self.assertRaises(check.Stop):
                check.lan_ip(bad)

    def test_setup_lost_http_response_is_not_a_pass_or_a_replay(self):
        self.assertEqual(check.setup_result(dict(boot=BOOT, http=0)), (BOOT, 0))
        with self.assertRaisesRegex(check.Stop, "SETUP_POST_REJECTED"):
            check.setup_result(dict(boot=BOOT, http=409))
        report = check.Report(check_only=False, dedicated=True)
        report.begin("phone_wifi_setup")
        report.evidence.update(post_http=None)
        self.assertEqual(report.finish(), 3)

    def test_lan_neighbor_is_private_and_exactly_matches_one_usb_station(self):
        mac = "001122334455"
        wrong = b"192.168.99.49 lladdr 00:11:22:33:44:5a REACHABLE\n"
        stale = b"192.168.99.50 lladdr 00:11:22:33:44:55 STALE\n"
        no_match = b"192.168.99.51 lladdr 00:11:22:33:44:55 FAILED\n"
        self.assertIsNone(check.lan_neighbor(wrong + no_match, mac))
        self.assertEqual(check.lan_neighbor(wrong + stale + no_match, mac), IP)
        with self.assertRaisesRegex(check.Stop, "BOARD_LAN_NEIGHBOR_NOT_UNIQUE"):
            check.lan_neighbor(stale + stale.replace(b".50 ", b".51 "), mac)
        with self.assertRaisesRegex(check.Stop, "NO_VERIFIED_PRIVATE_LAN_IPV4"):
            check.lan_neighbor(stale.replace(b"192.168.99.50", b"192.168.4.1"), mac)

    def test_configured_summary_keeps_setup_unrun_and_authentication_needs_logout(self):
        report = check.Report(check_only=False, dedicated=True, configured=True)
        for stage in ("preflight", "authenticated_lan_read", "dual_ble_notifications"):
            report.begin(stage)
            report.passed()
        self.assertEqual(report.finish(), 0)
        self.assertEqual(report.data["stages"]["phone_wifi_setup"]["result"], "NOT_RUN")
        reply = {"boot": BOOT, "http": 200, "authenticated": True}
        with self.assertRaisesRegex(check.Stop, "ANDROID_AUTH_LOGOUT_HTTP"):
            check.require_auth(reply, BOOT)
        check.require_auth(dict(reply, logout_confirmed=True), BOOT)

    def test_lan_requires_same_boot_and_real_authenticated_flag(self):
        check.require_lan(dict(boot=BOOT, http=200, authenticated=True), BOOT, authenticated=True)
        check.require_lan(dict(boot=BOOT, http=200), BOOT, authenticated=False)
        with self.assertRaisesRegex(check.Stop, "LAN_STATUS_WAS_NOT_ANONYMOUS"):
            check.require_lan(dict(boot=BOOT, http=200, authenticated=True), BOOT, authenticated=False)
        for updates in (dict(boot="fedcba9876543210"), dict(authenticated=1), dict(http=0), dict(authenticated=False)):
            reply = dict(boot=BOOT, http=200, authenticated=True)
            reply.update(updates)
            with self.subTest(updates=updates), self.assertRaises(check.Stop):
                check.require_lan(reply, BOOT, authenticated=True)

    def test_android_failure_mapping_never_publishes_unknown_fields(self):
        failed = check.phone_error("setup", {"reason": "setup_network_error", "http": 200, "ssid": REDACT})
        self.assertEqual((failed.status, failed.reason), ("FAIL", "ANDROID_SETUP_NETWORK_ERROR"))
        invalid = check.phone_error("lan", {"reason": REDACT, "boot": BOOT})
        self.assertEqual((invalid.status, invalid.reason), ("INCONCLUSIVE", "ANDROID_LAN_REJECTED"))
        self.assertNotIn(REDACT, str(invalid))
        for value, expected in ((0, "_NO_STATUS"), (401, "_401"), (True, ""), (REDACT, "")):
            reason = check.phone_error("lan_signin", {"reason": "auth_login_http", "http": value})
            self.assertEqual(reason.reason, "ANDROID_AUTH_LOGIN_HTTP" + expected)

    def test_report_does_not_merge_a_configured_followup_into_one_usb_session(self):
        first = check.Report(check_only=False, dedicated=True)
        first.begin("phone_wifi_setup")
        first.evidence.update(post_attempted=True, board_reported_wifi_commit=True)
        first.stopped(check.Stop("SETUP_NOT_FULLY_VERIFIED"))
        first.begin("authenticated_lan_read")
        first.stopped(check.Stop("ANDROID_AUTH_LOGIN_HTTP"))
        first.finish()
        first.data["firmware"] = {"version": "1.0.0-ble-periph2-diag-usb", "elf_sha256": "a" * 64, "slot": "ota_0"}
        later = check.Report(check_only=False, dedicated=True, configured=True)
        later.begin("preflight")
        later.passed()
        later.begin("authenticated_lan_read")
        later.stopped(check.Stop("ANDROID_AUTH_LOGIN_HTTP_401"))
        later.begin("dual_ble_notifications")
        later.passed()
        later.finish()
        later.data["firmware"] = dict(first.data["firmware"])
        report = acceptance_report.render(first.data, {}, later.data)
        self.assertIn("共同证明板端已入网", report)
        self.assertIn("不将两个 USB 会话合并", report)
        self.assertIn("HTTP 401", report)
        self.assertIn("逐条收到通知 | **未执行**", report)
        self.assertIn("逐条收到通知 | **通过**", report)
        later.data["firmware"]["elf_sha256"] = "b" * 64
        with self.assertRaisesRegex(ValueError, "different firmware"):
            acceptance_report.render(first.data, {}, later.data)
        later.data["firmware"] = dict(first.data["firmware"])
        later.data["stages"]["phone_wifi_setup"]["result"] = "PASS"
        with self.assertRaises(ValueError):
            acceptance_report.render(first.data, {}, later.data)

    def test_markdown_uses_only_known_evidence_and_does_not_promote_preflight(self):
        report = check.Report(check_only=True, dedicated=True)
        report.begin("preflight")
        report.stopped(check.Stop("BOARD_USB_STATUS_UNAVAILABLE"))
        report.evidence.update(raw_log=REDACT, esp_usb_count=1)
        report.data["firmware"] = {"version": REDACT, "elf_sha256": REDACT, "slot": REDACT}
        report.finish()
        markdown = acceptance_report.render(report.data, {"unknown": REDACT})
        self.assertNotIn(REDACT, markdown)
        self.assertIn("未取得可用的应用", markdown)
        self.assertEqual(markdown.count("`NOT_RUN`"), 3)
        report.data["result"] = "PASS"
        with self.assertRaises(ValueError):
            acceptance_report.render(report.data, {})

    def test_markdown_reports_all_callback_pairs_and_authenticated_lan(self):
        report = check.Report(check_only=False, dedicated=True)
        for stage in check.STAGES:
            report.begin(stage)
            report.passed()
        stages = report.data["stages"]
        stages["phone_wifi_setup"].update(post_attempted=True, post_http=200, board_reported_wifi_commit=True)
        stages["authenticated_lan_read"].update(authenticated=True, same_http_boot=True, same_usb_boot=True,
                                                 same_image_and_slot=True, ip=IP, boot=BOOT, ssid=HOTSPOT)
        report.evidence.update(rounds=[dict(sequence=i, write_ack=True, mac_callback_ms=i,
                                            android_callback_observed_ms=20 + i, junk=REDACT) for i in range(1, 4)],
                               simultaneous_board_links=2, board_tx_ok_delta=6, lan_read_while_subscribed=True)
        self.assertEqual(report.finish(), 0)
        markdown = acceptance_report.render(report.data, {"offline_tests_passed": 4})
        self.assertIn("登录、回读已认证状态并登出", markdown)
        self.assertIn("两端各收到 3 条匹配", markdown)
        self.assertEqual(markdown.count("匹配（"), 6)
        for private in (IP, BOOT, HOTSPOT, REDACT):
            self.assertNotIn(private, markdown)

    def test_markdown_keeps_post_run_hotspot_diagnosis_separate(self):
        report = check.Report(check_only=False, dedicated=True)
        report.begin("preflight")
        report.passed()
        report.begin("phone_wifi_setup")
        report.evidence.update(post_attempted=True, post_http=None)
        report.stopped(check.Stop("NO_VERIFIED_PRIVATE_LAN_IPV4"))
        self.assertEqual(report.finish(), 3)
        markdown = acceptance_report.render(report.data, {"readonly_setup_followup": "station_connection_failed"})
        self.assertIn("未取得可解析的 HTTP 状态", markdown)
        self.assertIn("板端报告连接测试网失败", markdown)
        self.assertIn("2.4 GHz 关联和 DHCP 记录", markdown)
        self.assertEqual(markdown.count("`NOT_RUN`"), 2)
        self.assertNotIn(REDACT, acceptance_report.render(report.data, {"readonly_setup_followup": REDACT}))

    def test_markdown_reports_ssid_case_mismatch_without_rendering_names_or_promoting_stages(self):
        report = check.Report(check_only=False, dedicated=True)
        report.begin("phone_wifi_setup")
        report.evidence["post_attempted"] = True
        report.stopped(check.Stop("NO_VERIFIED_PRIVATE_LAN_IPV4"))
        self.assertEqual(report.finish(), 3)
        preparation = dict(android_manual_test_wifi_reentry=True, android_test_wifi_association_verified=True,
                           android_test_wifi_ipv4_verified=True, submitted_ssid_case_mismatch=True,
                           ssid=REDACT, android_ipv4=IP)
        markdown = acceptance_report.render(report.data, preparation)
        self.assertIn("不能验证上一次探针里实际输入的密码", markdown)
        self.assertIn("SSID 区分大小写", markdown)
        self.assertIn("启动新一轮单次配网", markdown)
        self.assertEqual(markdown.count("`NOT_RUN`"), 3)
        self.assertNotIn(REDACT, markdown)
        self.assertNotIn(IP, markdown)
        preparation["android_test_wifi_ipv4_verified"] = 1
        self.assertNotIn("SSID 区分大小写", acceptance_report.render(report.data, preparation))

    def test_prior_error_mode_and_verified_android_preparation_are_not_a_submission(self):
        report = check.Report(check_only=False, dedicated=True)
        report.begin("phone_wifi_setup")
        report.evidence.update(after_connection_failure_requested=True, ssid=REDACT)
        report.stopped(check.Stop("ANDROID_AP_NOT_EMPTY"))
        report.finish()
        report.data["android_cleanup"] = {"close_acknowledged": True, "activity_stopped": True}
        markdown = acceptance_report.render(report.data, {
            "android_target_ssid_from_verified_association": True,
            "android_probe_same_signer_update_verified": True,
            "ssid": REDACT,
        })
        self.assertIn("精确网络名", markdown)
        self.assertIn("原位更新", markdown)
        self.assertIn("不是自动重发旧请求", markdown)
        self.assertIn("确认关闭请求", markdown)
        self.assertNotIn("尝试提交一次", markdown)
        self.assertNotIn(REDACT, markdown)

    def test_setup_stage_and_disabled_preview_do_not_prove_http_or_lan(self):
        report = check.Report(check_only=False, dedicated=True)
        report.begin("phone_wifi_setup")
        report.evidence.update(after_connection_failure_requested=True, android_setup_last_phase="submitting")
        report.stopped(check.Stop("ANDROID_SETUP_NO_RESULT"))
        report.finish()
        prep = {"android_readonly_setup_preview_passed": True, "readonly_setup_followup": "prior_error_unchanged"}
        markdown = acceptance_report.render(report.data, prep)
        self.assertIn("预览禁止填写和提交", markdown)
        self.assertIn("不证明 HTTP 请求已发出", markdown)
        self.assertIn("不能算作本轮入网失败", markdown)
        self.assertNotIn("尝试提交一次", markdown)
        self.assertEqual(markdown.count("`NOT_RUN`"), 3)
        report.evidence["android_setup_last_phase"] = REDACT
        self.assertNotIn(REDACT, acceptance_report.render(report.data, prep))

    def test_serial_parses_only_pinned_boot_board_events(self):
        board = check.Board(None)
        line = b"I (422) xh_network: LAN address: http://192.168.99.50\r"
        board.line(line)
        self.assertIsNone(board.lan)
        board.boot = "aabbccdd"
        board.line(line + b" raw credentials")
        self.assertIsNone(board.lan)
        board.line(b"\x1b[32m" + line.rstrip(b"\r") + b"\x1b[0m\r")
        self.assertEqual(board.lan, IP)
        board.line(b"I (443) xh_ble_lab: op=0 sync=1 adv=0 links=2 writes=3 tx_ok=6 tx_error=0 tx_skip=0 store_refused=0")
        self.assertEqual((board.sample.links, board.sample.writes, board.sample.tx_ok), (2, 3, 6))
        board.line(b"I (444) xh_ble_lab: connected internal=1/2/3 dma=4/5/6 host_hwm=7")
        board.line(b"I (445) xh_ble_lab: disconnect reason=42 links=1")
        self.assertEqual((board.connects, board.disconnects), (1, 1))
        with self.assertRaises(scan_usb.ScanError):
            board.line(b"I (620) xh_scan_diag: boot reset=usb(7)")

    def test_report_is_fresh_private_and_sanitized_on_local_abort(self):
        async def abort(_args, report):
            report.begin("authenticated_lan_read")
            raise OSError(REDACT)

        with TemporaryDirectory() as tmp, mock.patch.object(check, "run", abort), redirect_stdout(StringIO()):
            output = Path(tmp) / "report.json"
            cli = ["--dedicated", "--ssid", REDACT, "--image", "example.bin", "--output", str(output)]
            self.assertEqual(check.main(cli), 3)
            contents = output.read_text()
            self.assertNotIn(REDACT, contents)
            self.assertEqual(output.stat().st_mode & 0o777, 0o600)
            report = json.loads(contents)
            self.assertEqual(report["stages"]["authenticated_lan_read"]["result"], "INCONCLUSIVE")
            self.assertEqual(report["stages"]["dual_ble_notifications"]["result"], "NOT_RUN")
            with mock.patch("sys.stderr", StringIO()):
                self.assertEqual(check.main(cli), 1)
            self.assertEqual(output.read_text(), contents)


def state_bytes(state):
    return ble.STATE_FORMAT.pack(state.on, state.brightness, state.preset, state.seq)


class NotificationTests(IsolatedAsyncioTestCase):
    async def test_one_of_each_callback_and_clock_window(self):
        sent = check.monotonic()
        android = SimpleNamespace(exchange=mock.AsyncMock(return_value={
            "connected": True, "notifications": [state_bytes(EMPTY).hex()],
        }))
        row = {}
        await check.both_notifications(check.PhoneNotifications(android), [(state_bytes(EMPTY), check.monotonic())],
                                       lambda: True, EMPTY, sent, row)
        self.assertEqual(set(row), {"mac_callback_ms", "android_callback_observed_ms"})

    async def test_each_missing_recipient_stops(self):
        for mac_missing in (True, False):
            with self.subTest(mac_missing=mac_missing):
                sent = check.monotonic()
                mac = [] if mac_missing else [(state_bytes(EMPTY), sent)]
                android = SimpleNamespace(exchange=mock.AsyncMock(side_effect=[
                    {"connected": True, "notifications": [state_bytes(EMPTY).hex()] if mac_missing else []},
                ]))
                with self.assertRaisesRegex(check.Stop, "MISSING_ONE_OR_BOTH"):
                    await check.both_notifications(check.PhoneNotifications(android), mac, lambda: True,
                                                   EMPTY, sent, {}, seconds=.06)

    async def test_old_duplicate_or_wrong_payload_is_not_evidence(self):
        for batch in ([ble.MockState(0, 50, 0, 0)], [ble.MockState(0, 50, 0, 1)],
                      [ble.MockState(1, 37, 2, 1)] * 2):
            expected = ble.MockState(1, 37, 2, 1)
            android = SimpleNamespace(exchange=mock.AsyncMock(return_value={
                "connected": True, "notifications": [state_bytes(state).hex() for state in batch],
            }))
            with self.subTest(batch=batch), self.assertRaisesRegex(check.Stop, "UNEXPECTED_BLE_NOTIFICATION_SEQUENCE"):
                sent = check.monotonic()
                await check.both_notifications(check.PhoneNotifications(android), [(state_bytes(expected), sent)],
                                               lambda: True, expected, sent, {})

    async def test_only_read_new_entries_from_append_only_android_history(self):
        first, second = ble.MockState(1, 37, 2, 1), ble.MockState(0, 72, 0, 2)
        android = SimpleNamespace(exchange=mock.AsyncMock(side_effect=[
            {"connected": True, "notifications": [state_bytes(entry).hex() for entry in entries]}
            for entries in ([first], [first], [first, second], [second])
        ]))
        inbox = check.PhoneNotifications(android)
        self.assertEqual(await inbox.poll(), [first])
        self.assertEqual(await inbox.poll(), [])
        self.assertEqual(await inbox.poll(), [second])
        with self.assertRaisesRegex(check.Stop, "ANDROID_BLE_CALLBACK_HISTORY_CHANGED"):
            await inbox.poll()

    async def test_gatt_write_failure_is_not_replayed(self):
        def sample(links, writes, tx_ok):
            return check.Sample(check.monotonic(), 0, 1, 1, links, writes, tx_ok, 0, 0)

        board = SimpleNamespace(connects=0, disconnects=0, monitor=mock.AsyncMock(side_effect=[
            sample(0, 0, 0), sample(1, 0, 0), sample(2, 0, 0),
        ]))

        async def exchange(op, **_kwargs):
            if op == "ble_open":
                board.connects += 1
                return {"state": state_bytes(EMPTY).hex()}
            self.assertEqual(op, "ble_poll")
            return {"connected": True, "notifications": []}

        class FailClient:
            is_connected = True
            services = SimpleNamespace(get_service=lambda k: SimpleNamespace(get_characteristic=lambda k: k))
            start_notify = mock.AsyncMock()
            stop_notify = mock.AsyncMock()
            read_gatt_char = mock.AsyncMock(side_effect=[ble.IDENTITY, state_bytes(EMPTY)])
            write_gatt_char = mock.AsyncMock(side_effect=TimeoutError)
            disconnect = mock.AsyncMock()

            async def connect(self):
                board.connects += 1

        report = check.Report(check_only=False, dedicated=True)
        report.begin("dual_ble_notifications")
        matches = {"tag": SimpleNamespace(device=object())}
        with mock.patch.object(ble, "scan", mock.AsyncMock(return_value=matches)), redirect_stdout(StringIO()):
            with self.assertRaisesRegex(check.Stop, "BLE_WRITE_ACK_UNAVAILABLE_NOT_REPLAYED"):
                await check.check_ble(board, SimpleNamespace(exchange=exchange), report, IP, BOOT, object(),
                                      lambda *args, **kwargs: FailClient())
        FailClient.write_gatt_char.assert_awaited_once_with(ble.CONTROL, check.ROUNDS[0], response=True)
        self.assertFalse(report.evidence["rounds"][0]["write_ack"])


class ConfiguredFollowupTests(IsolatedAsyncioTestCase):
    async def test_login_error_does_not_block_pinned_dual_ble_or_replay_login(self):
        state = scan_usb.Status("1.0.0-ble-periph2-diag-usb", "ota_0", False, None, -1)
        board = SimpleNamespace(read_status=lambda: state, usable=True)
        phone = SimpleNamespace(configured_followup=True, associated=mock.AsyncMock(return_value=True),
                                exchange=mock.AsyncMock(return_value={"boot": BOOT, "http": 200}),
                                send=mock.AsyncMock(return_value="id"),
                                result=mock.AsyncMock(side_effect=check.Stop("ANDROID_AUTH_LOGIN_HTTP_NO_STATUS")))
        report = check.Report(check_only=False, dedicated=True, configured=True)
        report.data["firmware"] = {"elf_sha256": "a" * 64}
        with (mock.patch.object(check, "locate_configured_board", mock.AsyncMock(return_value=("board", IP))),
              mock.patch.object(check, "check_ble", mock.AsyncMock()) as check_ble):
            await check.configured_exercise(board, state, phone, SimpleNamespace(ssid=REDACT), report, "usb", None, None)
        check_ble.assert_awaited_once()
        phone.send.assert_awaited_once_with("lan_signin")
        self.assertEqual([call.args[0] for call in phone.exchange.await_args_list], ["lan_attach", "lan_status"])
        self.assertEqual(report.data["stages"]["authenticated_lan_read"]["result"], "INCONCLUSIVE")
        self.assertEqual(report.data["stages"]["dual_ble_notifications"]["result"], "PASS")
        self.assertNotIn(REDACT, json.dumps(report.data))

    async def test_dual_ble_does_not_start_after_usb_identity_check_fails(self):
        state = scan_usb.Status("1.0.0-ble-periph2-diag-usb", "ota_0", False, None, -1)
        board = SimpleNamespace(read_status=mock.Mock(side_effect=[state, check.Stop("BOARD_USB_STATUS_UNAVAILABLE")]),
                                usable=True)
        phone = SimpleNamespace(configured_followup=True, associated=mock.AsyncMock(return_value=True),
                                exchange=mock.AsyncMock(return_value={"boot": BOOT, "http": 200}),
                                send=mock.AsyncMock(return_value="id"),
                                result=mock.AsyncMock(side_effect=check.Stop("ANDROID_SIGNIN_SKIPPED")))
        report = check.Report(check_only=False, dedicated=True, configured=True)
        report.data["firmware"] = {"elf_sha256": "a" * 64}
        with (mock.patch.object(check, "locate_configured_board", mock.AsyncMock(return_value=("board", IP))),
              mock.patch.object(check, "check_ble", mock.AsyncMock()) as check_ble,
              self.assertRaisesRegex(check.Stop, "BOARD_USB_STATUS_UNAVAILABLE")):
            await check.configured_exercise(board, state, phone, SimpleNamespace(ssid=REDACT), report, "usb", None, None)
        check_ble.assert_not_awaited()


class AndroidTransportTests(IsolatedAsyncioTestCase):
    async def test_mutating_command_written_once_and_old_result_ignored(self):
        ident = "fedcba9876543210" * 2
        incoming = [None, {"id": "a-different-id", "ok": True}, {"id": ident, "ok": True, "http": 200, "boot": BOOT}]

        async def adb(*args, data=None, **_kwargs):
            self.assertEqual(args[:2], ("shell", "-T"))
            if data is None:
                self.assertTrue(args[2].endswith("cat files/result.json"))
                reply = incoming.pop(0)
                return json.dumps(reply).encode() if reply else None
            self.assertNotIn(HOTSPOT, args[2])
            self.assertEqual(json.loads(data), {"id": ident, "op": "setup", "hotspot": HOTSPOT})
            self.assertTrue(data.endswith(b"\n"))
            return b""

        phone = check.Phone()
        with mock.patch.object(check, "uuid4", return_value=SimpleNamespace(hex=ident)), mock.patch.object(
            phone, "adb", mock.AsyncMock(side_effect=adb),
        ) as calls:
            result = await phone.exchange("setup", hotspot=HOTSPOT)
        self.assertEqual(result["boot"], BOOT)
        self.assertEqual(["data" in call.kwargs for call in calls.call_args_list], [True, False, False, False])

    async def test_setup_phase_only_returns_current_id_and_known_phases(self):
        phone = check.Phone()
        rows = [b"not json", b'{"id":"wanted","id":"wanted","phase":"submitting"}',
                b'{"id":"older","phase":"submitting"}', b'{"id":"wanted","phase":["verifying"]}',
                b'{"id":"wanted","phase":"form_ready"}']
        with mock.patch.object(phone, "adb", mock.AsyncMock(side_effect=rows)):
            self.assertEqual([await phone.setup_phase("wanted") for _ in rows], [None] * 4 + ["form_ready"])

    async def test_setup_phase_reports_progress_without_replaying_a_command(self):
        phone = check.Phone()
        phases = ["verifying", "form_ready", "verifying", "form_ready", "submitting"]
        result = b'{"id":"wanted","ok":true,"http":200}'
        progress = []
        with (mock.patch.object(phone, "adb", mock.AsyncMock(side_effect=[None] * 5 + [result])) as calls,
              mock.patch.object(phone, "setup_phase", mock.AsyncMock(side_effect=phases)),
              mock.patch.object(check.asyncio, "sleep", mock.AsyncMock())):
            reply = await phone.result("wanted", "setup", seconds=1, on_setup_phase=progress.append)
        self.assertEqual(reply["http"], 200)
        self.assertEqual(progress, ["verifying", "form_ready", "submitting"])
        self.assertTrue(all(call.args[2].endswith("cat files/result.json") for call in calls.call_args_list))

    async def test_start_replaces_stale_command_before_starting_activity(self):
        phone = check.Phone()
        with mock.patch.object(phone, "adb", mock.AsyncMock(side_effect=[b"10324\n", b"", b""])) as adb, mock.patch.object(
            phone, "send", mock.AsyncMock(return_value="fake-id"),
        ) as send, mock.patch.object(phone, "result", mock.AsyncMock(return_value={"protocol": True})):
            with self.assertRaisesRegex(check.Stop, "PROTOCOL_MISMATCH"):
                await phone.start()
        self.assertEqual([call.args[1] for call in adb.call_args_list], ["run-as", "am", "am"])
        self.assertEqual(adb.call_args_list[1].args[2], "force-stop")
        send.assert_awaited_once_with("hello")

    async def test_start_refuses_a_probe_without_the_setup_phase_journal(self):
        phone = check.Phone()
        with (mock.patch.object(phone, "adb", mock.AsyncMock(side_effect=[b"10324\n", b"", b""])),
              mock.patch.object(phone, "send", mock.AsyncMock(return_value="fake-id")) as send,
              mock.patch.object(phone, "result", mock.AsyncMock(return_value={"protocol": 1}))):
            with self.assertRaisesRegex(check.Stop, "PROBE_UPDATE_REQUIRED"):
                await phone.start()
        send.assert_awaited_once_with("hello")


if __name__ == "__main__":
    import unittest
    unittest.main()
