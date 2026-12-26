#!/usr/bin/env python3
"""Dedicated-board checks: first setup or configured follow-up, LAN, and dual BLE."""

import argparse
import asyncio
from contextlib import suppress
from dataclasses import dataclass
from datetime import datetime, timezone
from ipaddress import IPv4Address, IPv4Network
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
from time import monotonic
from uuid import uuid4

import ble
import heap
import scan_usb
import usb


APP = "org.xuanhui.labprobe"
ACTIVITY = f"{APP}/.MainActivity"
STAGES = ("preflight", "phone_wifi_setup", "authenticated_lan_read", "dual_ble_notifications")
ROUNDS = (*ble.COMMANDS, bytes((1, 61, 1)))
BOOT_ID = re.compile(r"[0-9a-f]{16}")
PRIVATE_LAN = tuple(map(IPv4Network, ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")))
LAN_TRACE = re.compile(rb"I \([0-9]+\) xh_network: LAN address: http://([0-9.]{7,15})")
MONITOR = re.compile(
    rb"op=([0-3]) sync=([01]) adv=([01]) links=([0-9]{1,2}) writes=([0-9]{1,10}) "
    rb"tx_ok=([0-9]{1,10}) tx_error=([0-9]{1,10}) tx_skip=([0-9]{1,10}) store_refused=[0-9]{1,10}"
)
INBOX_LIMIT = 16
SETUP_PHASES = ("verifying", "form_ready", "submitting")
USB_MAC = re.compile(r"(?:[0-9a-f]{2}:){5}[0-9a-f]{2}|[0-9a-f]{12}", re.IGNORECASE | re.ASCII)
# A fixed protocol allowlist avoids publishing unexpected strings from device files.
PHONE_REASONS = frozenset({
    "bad_command", "bad_input", "command_claim", "command_limit", "cancelled", "operator_timeout",
    "wifi_permission", "location_disabled", "wifi_ambiguous",
    "setup_activity_closed", "setup_progress_unavailable", "probe_api_unavailable",
    "ap_unavailable", "ap_http", "ap_identity", "ap_not_empty", "ap_recheck",
    "setup_http", "setup_network_error", "setup_status_mismatch", "setup_required", "lan_required",
    "lan_unavailable", "lan_http", "lan_identity", "lan_changed",
    "auth_login_http", "auth_token", "auth_status", "auth_logout_http", "signin_skipped", "signin_activity_closed",
    "ble_permission", "ble_disabled", "ble_scan_failed", "ble_scan_ambiguous", "ble_not_found",
    "ble_not_connectable", "ble_connect", "ble_disconnected", "ble_discover", "ble_service",
    "ble_fixture_peer", "ble_fixture_address_type", "ble_fixture_not_bonded", "ble_identity_request", "ble_identity_timeout",
    "ble_identity_gatt_request_not_supported", "ble_identity_gatt_status", "ble_identity_value",
    "ble_identity", "ble_protected_read", "ble_bond", "ble_subscribe", "ble_already_open",
    "ble_not_open", "ble_notify_malformed", "ble_notify_overflow", "ble_close", "ble_close_timeout",
})


class Stop(Exception):
    """Only tool-owned reason codes may be published."""

    def __init__(self, reason, *, fail=False):
        super().__init__(reason)
        self.status, self.reason = ("FAIL" if fail else "INCONCLUSIVE"), reason


class Report:
    def __init__(self, *, check_only, dedicated, configured=False):
        self.start = monotonic()
        self.stage = STAGES[0]
        self.data = {
            "schema": 1, "mode": "preflight_only" if check_only else "configured_followup" if configured else "physical_bench",
            "started_utc": datetime.now(timezone.utc).isoformat(timespec="seconds"),
            "fixture_confirmed": dedicated,
            "stages": {name: {"result": "NOT_RUN"} for name in STAGES},
        }

    @property
    def evidence(self):
        return self.data["stages"][self.stage]

    def begin(self, stage):
        self.stage = stage
        self.evidence["result"] = "IN_PROGRESS"

    def passed(self):
        self.evidence["result"] = "PASS"

    def stopped(self, error):
        self.evidence.update(result=error.status, reason=error.reason)

    def finish(self):
        results = [entry["result"] for name, entry in self.data["stages"].items()
                   if not (self.data["mode"] == "configured_followup" and name == "phone_wifi_setup")]
        result = "PASS" if all(r == "PASS" for r in results) else (
            "FAIL" if "FAIL" in results else "INCONCLUSIVE")
        self.data.update(result=result, seconds=round(monotonic() - self.start, 2))
        return {"PASS": 0, "FAIL": 1, "INCONCLUSIVE": 3}[result]


def lan_ip(value):
    try:
        if not isinstance(value, str):
            raise ValueError
        ip = IPv4Address(value)
        if value != "192.168.4.1" and any(ip in subnet for subnet in PRIVATE_LAN):
            return str(ip)
    except ValueError:
        pass
    raise Stop("NO_VERIFIED_PRIVATE_LAN_IPV4")


def lan_neighbor(raw, usb_mac):
    candidates = set()
    for line in (raw or b"").decode("ascii", errors="replace").splitlines():
        row = line.split()
        if (len(row) == 4 and row[1] == "lladdr" and USB_MAC.fullmatch(row[2])
                and row[2].lower().replace(":", "") == usb_mac
                and row[3] in {"REACHABLE", "STALE", "DELAY", "PROBE"}):
            candidates.add(lan_ip(row[0]))
    if len(candidates) > 1:
        raise Stop("BOARD_LAN_NEIGHBOR_NOT_UNIQUE")
    return next(iter(candidates), None)


async def locate_configured_board(phone, port):
    from serial.tools.list_ports import comports

    serials = [p.serial_number for p in comports() if p.device == port]
    if len(serials) != 1 or not isinstance(serials[0], str) or not USB_MAC.fullmatch(serials[0]):
        raise Stop("EXPECTED_USB_STATION_MAC")
    usb_mac = serials[0].replace(":", "").lower()
    hostname = f"xuanhui-hub-{usb_mac[-4:]}.local"
    command = ("shell", "ip", "-4", "neigh", "show", "dev", "wlan0")
    ip = lan_neighbor(await phone.adb(*command), usb_mac)
    if ip is None:
        # Refresh one known device, not a discovery sweep. A resolved hostname
        # is not enough; require the station MAC in the Wi-Fi cache afterwards.
        await phone.adb("shell", "ping", "-4", "-I", "wlan0", "-c", "1", "-W", "2", hostname,
                        seconds=6, required=False)
        ip = lan_neighbor(await phone.adb(*command), usb_mac)
    if ip is None:
        raise Stop("BOARD_LAN_NEIGHBOR_UNAVAILABLE")
    return hostname, ip


@dataclass(frozen=True)
class Sample:
    at: float
    op: int
    sync: int
    adv: int
    links: int
    writes: int
    tx_ok: int
    tx_error: int
    tx_skip: int


class Board(scan_usb.Board):
    def __init__(self, wire):
        super().__init__(wire)
        self.lan = None
        self.sample = None
        self.connects = self.disconnects = 0

    def line(self, line):
        super().line(line)
        if self.boot is None:
            return  # No pre-session evidence from an earlier boot.
        clean = scan_usb.ANSI.sub(b"", line.rstrip(b"\r"))
        if match := LAN_TRACE.fullmatch(clean):
            self.lan = match[1].decode("ascii")
        elif (trace := scan_usb.TRACE.fullmatch(clean)) and trace[1] == b"xh_ble_lab":
            if match := MONITOR.fullmatch(trace[2]):
                self.sample = Sample(monotonic(), *map(int, match.groups()))
            elif trace[2].startswith(b"connected internal="):
                self.connects += 1
            elif trace[2].startswith(b"disconnect reason="):
                self.disconnects += 1
            elif trace[2].startswith(b"host reset reason="):
                self.usable = False
                raise scan_usb.ScanError("BLE host reset during test.")

    def read_status(self):
        try:
            return self.status()
        except scan_usb.ScanError:
            raise Stop("BOARD_USB_STATUS_UNAVAILABLE") from None

    async def monitor(self, links, after, *, seconds=14):
        end = monotonic() + seconds
        while monotonic() < end:
            sample = self.sample
            if sample and sample.at >= after:
                if sample.op == 0 and sample.sync == 1 and sample.links == links:
                    return sample
                if sample.links > links:
                    raise Stop("UNEXPECTED_BOARD_BLE_LINKS")
            await asyncio.sleep(0.1)
        raise Stop("BOARD_BLE_LINK_COUNT_NOT_CONFIRMED")


async def watch_usb(board, operation):
    task = asyncio.create_task(operation)
    try:
        while not task.done():
            board.drain()
            await asyncio.wait((task,), timeout=0.06)
        board.drain()
        return task.result()
    except scan_usb.ScanError:
        raise Stop("BOARD_USB_LOST_OR_RESET") from None
    finally:
        if not task.done():
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)
        elif not task.cancelled():
            task.exception()


class Phone:
    """Wired ADB transports commands/results only; the APK owns all RF operations."""

    app_started = False
    configured_followup = False
    ble_pinned_bonded = False

    async def adb(self, *args, data=None, seconds=6, required=True):
        # to_thread keeps draining board USB while ADB runs; subprocess imposes its
        # own timeout so a cancelled run cannot leave a hanging control command.
        try:
            proc = await asyncio.to_thread(
                subprocess.run, ("adb", "-d", *args), capture_output=True, input=data, timeout=seconds,
            )
            if proc.returncode == 0 and len(proc.stdout) <= 8192:
                return proc.stdout
        except (OSError, subprocess.TimeoutExpired):
            pass
        if required:
            raise Stop("WIRED_ADB_UNAVAILABLE")
        return None

    async def ping(self):
        if (await self.adb("get-state")).strip() != b"device":
            raise Stop("WIRED_ADB_UNAVAILABLE")
        sdk = (await self.adb("shell", "getprop", "ro.build.version.sdk")).strip()
        if not re.fullmatch(rb"[0-9]{2,3}", sdk) or int(sdk) < 34:
            raise Stop("ANDROID_API_34_REQUIRED")

    async def associated(self, ssid, *, seconds):
        until = monotonic() + seconds
        while monotonic() < until:
            text = await self.adb("shell", "cmd", "wifi", "status", seconds=2, required=False)
            if text and scan_usb.wifi_association(text.decode("utf-8", "replace"), ssid) is scan_usb.Wifi.HOTSPOT:
                return True
            await asyncio.sleep(0.6)
        return False

    async def select_hotspot(self, hotspot):
        # The only automatic OS network change is an operator-authorized join to
        # the exact board USB status SSID. Nothing changes an existing LAN profile.
        if not re.fullmatch(r"XuanHui-[A-Fa-f0-9]{4}", hotspot):
            raise Stop("INVALID_SETUP_HOTSPOT")
        await self.adb("shell", "cmd", "wifi", "connect-network", hotspot, "open", required=False)

    async def send(self, op, **fields):
        ident = uuid4().hex
        body = json.dumps(dict(fields, id=ident, op=op), ensure_ascii=True).encode("ascii") + b"\n"
        command = "umask 077; mkdir -p files && cat > files/command.tmp && mv -f files/command.tmp files/command.json"
        await self.adb("shell", "-T", shlex.join(("run-as", APP, "sh", "-c", command)), data=body)
        return ident

    async def setup_phase(self, ident):
        read_phase = shlex.join(("run-as", APP, "cat", "files/setup-phase.json"))
        raw = await self.adb("shell", "-T", read_phase, seconds=3, required=False)
        if not raw:
            return None
        try:
            data = json.loads(raw, object_pairs_hook=heap.json_object)
        except (ValueError, RecursionError):
            return None
        if isinstance(data, dict) and data.get("id") == ident:
            phase = data.get("phase")
            if phase in SETUP_PHASES:
                return phase
        return None

    async def result(self, ident, op, *, seconds, on_setup_phase=None):
        until = monotonic() + seconds
        # exec-out may merge stderr and exit zero if the first result doesn't
        # exist yet. A no-PTY shell preserves stdout and remote exit status.
        read_result = shlex.join(("run-as", APP, "cat", "files/result.json"))
        last_phase = -1
        while monotonic() < until:
            raw = await self.adb("shell", "-T", read_result, seconds=3, required=False)
            if on_setup_phase is not None and last_phase < len(SETUP_PHASES) - 1:
                phase = await self.setup_phase(ident)
                if phase is not None and SETUP_PHASES.index(phase) > last_phase:
                    last_phase = SETUP_PHASES.index(phase)
                    on_setup_phase(phase)
            if raw:
                try:
                    reply = json.loads(raw, object_pairs_hook=heap.json_object)
                except (ValueError, RecursionError):
                    raise Stop("ANDROID_PROBE_REPLY_INVALID") from None
                if not isinstance(reply, dict):
                    raise Stop("ANDROID_PROBE_REPLY_INVALID")
                if reply.get("id") == ident:
                    if reply.get("ok") is True:
                        return reply
                    if reply.get("ok") is not False:
                        raise Stop("ANDROID_PROBE_REPLY_INVALID")
                    raise phone_error(op, reply)
            await asyncio.sleep(0.22)
        raise Stop(f"ANDROID_{op.upper()}_NO_RESULT")

    async def exchange(self, op, *, seconds=8, **fields):
        return await self.result(await self.send(op, **fields), op, seconds=seconds)

    async def start(self):
        # Stop only this test app. Replace any pending command with a non-mutating
        # hello before launching it, so restarting the runner never replays setup.
        uid = (await self.adb("shell", "run-as", APP, "id", "-u", required=False) or b"").strip()
        if not re.fullmatch(rb"[0-9]{4,8}", uid) or int(uid) < 10000:
            raise Stop("INSTALL_DEBUGGABLE_ANDROID_PROBE")
        await self.adb("shell", "am", "force-stop", APP)
        ident = await self.send("hello")
        self.app_started = True  # Even if ADB loses the launch reply, stop this app on exit.
        await self.adb("shell", "am", "start", "-n", ACTIVITY)
        reply = await self.result(ident, "hello", seconds=12)
        if type(reply.get("protocol")) is not int or reply["protocol"] != 1:
            raise Stop("ANDROID_PROBE_PROTOCOL_MISMATCH")
        if reply.get("setup_progress") is not True:
            raise Stop("ANDROID_PROBE_UPDATE_REQUIRED")
        self.configured_followup = reply.get("configured_followup") is True
        self.ble_pinned_bonded = reply.get("ble_pinned_bonded") is True

    async def close(self):
        acknowledged = False
        with suppress(Stop):
            await self.exchange("close", seconds=6)
            acknowledged = True
        stopped = await self.adb("shell", "am", "force-stop", APP, required=False) is not None
        return {"close_acknowledged": acknowledged, "activity_stopped": stopped}


def phone_error(op, reply):
    # Don't copy arbitrary Android/HTTP text into the report.
    reason = reply.get("reason")
    http = reply.get("http")
    if isinstance(reason, str) and reason in PHONE_REASONS:
        code = f"ANDROID_{reason.upper()}"
        if reason in {"setup_http", "auth_login_http"} and type(http) is int and 100 <= http <= 599:
            code += f"_{http}"
        if reason == "auth_login_http" and type(http) is int and http == 0:
            code += "_NO_STATUS"
        return Stop(code, fail=reason in {"setup_http", "setup_network_error", "auth_status",
                                         "ble_disconnected", "ble_notify_malformed"})
    return Stop(f"ANDROID_{op.upper()}_REJECTED")


def setup_result(reply):
    boot, code = reply.get("boot"), reply.get("http")
    if not isinstance(boot, str) or not BOOT_ID.fullmatch(boot) or type(code) is not int:
        raise Stop("NO_PINNED_SETUP_RESULT")
    if code not in (0, 200):
        raise Stop("SETUP_POST_REJECTED", fail=True)
    return boot, code


def require_lan(reply, boot, *, authenticated):
    if reply.get("boot") != boot:
        raise Stop("HTTP_BOOT_CHANGED")
    if type(reply.get("http")) is not int or reply["http"] != 200:
        raise Stop("NO_PINNED_LAN_READ")
    if authenticated and reply.get("authenticated") is not True:
        raise Stop("LAN_NOT_AUTHENTICATED", fail=True)
    if not authenticated and reply.get("authenticated", False) is not False:
        raise Stop("LAN_STATUS_WAS_NOT_ANONYMOUS")


def require_auth(reply, boot):
    require_lan(reply, boot, authenticated=True)
    if reply.get("logout_confirmed") is not True:
        raise Stop("ANDROID_AUTH_LOGOUT_HTTP")


def decode_state(value):
    if not isinstance(value, str) or not re.fullmatch(r"[0-9a-f]{14}", value):
        raise Stop("INVALID_ANDROID_BLE_STATE", fail=True)
    try:
        return ble.parse_state(bytes.fromhex(value))
    except ble.LabError:
        raise Stop("INVALID_ANDROID_BLE_STATE", fail=True) from None


class PhoneNotifications:
    def __init__(self, phone):
        self.phone = phone
        self.history = []

    async def poll(self, *, seconds=8):
        reply = await self.phone.exchange("ble_poll", seconds=seconds)
        if reply.get("connected") is not True:
            raise Stop("ANDROID_BLE_DISCONNECTED", fail=True)
        values = reply.get("notifications")
        if not isinstance(values, list) or len(values) > INBOX_LIMIT:
            raise Stop("INVALID_ANDROID_NOTIFY_BATCH", fail=True)
        history = [decode_state(value) for value in values]
        if history[:len(self.history)] != self.history:
            raise Stop("ANDROID_BLE_CALLBACK_HISTORY_CHANGED")
        delta, self.history = history[len(self.history):], history
        return delta


def require_one(states, expected):
    if states and states != [expected]:
        raise Stop("UNEXPECTED_BLE_NOTIFICATION_SEQUENCE")
    return bool(states)


async def both_notifications(phone_inbox, mac_inbox, mac_connected, expected, sent, row, seconds=5):
    end = sent + seconds
    while monotonic() < end:
        if not mac_connected():
            raise Stop("MAC_BLE_DISCONNECTED", fail=True)
        mac = mac_inbox[:]
        mac_inbox.clear()
        try:
            values = [ble.parse_state(data) for data, _ in mac]
        except ble.LabError:
            raise Stop("INVALID_MAC_BLE_NOTIFICATION", fail=True) from None
        if require_one(values, expected):
            if "mac_callback_ms" in row or not sent <= mac[0][1] <= end:
                raise Stop("MAC_CALLBACK_OUTSIDE_WRITE_WINDOW")
            row["mac_callback_ms"] = round((mac[0][1] - sent) * 1000)
        android = await phone_inbox.poll(seconds=max(.01, end - monotonic()))
        if require_one(android, expected):
            if "android_callback_observed_ms" in row or monotonic() > end:
                raise Stop("ANDROID_CALLBACK_OUTSIDE_WRITE_WINDOW")
            # Host observation includes ADB polling delay, not BLE latency.
            row["android_callback_observed_ms"] = round((monotonic() - sent) * 1000)
        if "mac_callback_ms" in row and "android_callback_observed_ms" in row:
            return
        await asyncio.sleep(0.08)
    raise Stop("MISSING_ONE_OR_BOTH_BLE_NOTIFICATIONS", fail=True)


async def check_ble(board, phone, report, ip, boot, scanner, client_type):
    now = monotonic()
    idle = await board.monitor(0, now)
    if idle.adv != 1:
        raise Stop("BOARD_BLE_NOT_ADVERTISING")
    connects, disconnects = board.connects, board.disconnects
    report.evidence.update(writer="macos", receivers=["macos", "android"], rounds=[])
    matches = await ble.scan(scanner)
    if len(matches) != 1:
        raise Stop("NO_UNIQUE_MAC_LAB_ADVERTISEMENT")
    print("请在手机或 Mac 出现测试 BLE 配对提示时确认。", flush=True)
    android = decode_state((await phone.exchange("ble_open", seconds=150)).get("state"))
    phone_sample = await board.monitor(1, now)
    if phone_sample.writes != idle.writes or board.connects != connects + 1 or board.disconnects != disconnects:
        raise Stop("ANDROID_BLE_LINK_NOT_ATTRIBUTED_TO_BOARD")
    disconnected = asyncio.Event()
    client = client_type(next(iter(matches.values())).device, services=[ble.SERVICE], timeout=ble.CONNECT_SECONDS,
                         disconnected_callback=lambda _client: disconnected.set())
    try:
        start = monotonic()
        await ble.timed("connect", client.connect(), ble.CONNECT_SECONDS + ble.CLEANUP_SECONDS)
        service = client.services.get_service(ble.SERVICE)
        if service is None:
            raise Stop("MAC_LAB_SERVICE_MISSING")
        identity, control, state = (service.get_characteristic(key) for key in (ble.PUBLIC_ID, ble.CONTROL, ble.STATE))
        if any(characteristic is None for characteristic in (identity, control, state)):
            raise Stop("MAC_LAB_CHARACTERISTIC_MISSING")
        if await ble.timed("read identity", client.read_gatt_char(identity, use_cached=False)) != ble.IDENTITY:
            raise Stop("MAC_LAB_IDENTITY_MISMATCH")
        baseline = ble.parse_state(await ble.timed("read protected baseline", client.read_gatt_char(state, use_cached=False)))
        two = await board.monitor(2, start)
        if (baseline != android or baseline.seq != two.writes or two.writes != idle.writes
                or board.connects != connects + 2 or board.disconnects != disconnects):
            raise Stop("DUAL_BLE_BASELINES_OR_BOARD_LINKS_DISAGREE")
        report.evidence.update(baseline_sequence=baseline.seq, simultaneous_board_links=2)
        inbox = []

        def on_notify(_sender, data):
            if len(inbox) <= INBOX_LIMIT:
                inbox.append((bytes(data), monotonic()))

        phone_inbox = PhoneNotifications(phone)
        async with ble.subscribed(client, state, on_notify):
            if await phone_inbox.poll() or inbox:
                raise Stop("UNSOLICITED_BLE_NOTIFICATION_BEFORE_WRITES")
            for index, command in enumerate(ROUNDS, 1):
                expected = ble.MockState(*command, (baseline.seq + index) & ble.SEQ_MASK)
                row = {"sequence": expected.seq, "state": list(command), "write_ack": False}
                report.evidence["rounds"].append(row)
                sent = monotonic()
                try:
                    await ble.timed("write once", client.write_gatt_char(control, command, response=True), 4)
                except Exception:
                    raise Stop("BLE_WRITE_ACK_UNAVAILABLE_NOT_REPLAYED") from None
                row["write_ack"] = True
                await both_notifications(phone_inbox, inbox, lambda: client.is_connected and not disconnected.is_set(),
                                         expected, sent, row)
            require_lan(await phone.exchange("lan_status", seconds=15, ip=ip), boot, authenticated=False)
            final = await board.monitor(2, monotonic())
            tx_count = (final.tx_ok - two.tx_ok) & ble.SEQ_MASK
            if (final.writes != expected.seq or board.connects != connects + 2 or board.disconnects != disconnects
                    or tx_count != 2 * len(ROUNDS) or final.tx_error != two.tx_error or final.tx_skip != two.tx_skip
                    or await phone_inbox.poll() or inbox or disconnected.is_set() or not client.is_connected):
                raise Stop("BLE_LINK_OR_WRITE_COUNT_CHANGED")
            report.evidence.update(lan_read_while_subscribed=True, board_final_sequence=final.writes,
                                   board_tx_ok_delta=tx_count, notifications_per_client=len(ROUNDS))
    finally:
        if client.is_connected:
            with suppress(ble.LabError, OSError):
                await ble.timed("disconnect", client.disconnect(), ble.CLEANUP_SECONDS)


async def exercise(board, state, phone, args, report, scanner, client_type):
    if args.join_hotspot and not await phone.associated(state.ssid, seconds=2):
        await phone.select_hotspot(state.ssid)
    print("请确认手机留在玄晖开放热点；如提示无互联网，选择保持连接。", flush=True)
    if not await phone.associated(state.ssid, seconds=120):
        raise Stop("ANDROID_NOT_ON_BOARD_SETUP_HOTSPOT")
    current = board.read_status()
    if current != scan_usb.Status(state.version, state.slot, True, state.ssid, 1):
        raise Stop("SETUP_HOTSPOT_NOT_SINGLE_CLIENT")
    report.evidence.update(usb_hotspot_clients=1, android_associated_to_board_hotspot=True)
    report.passed()

    report.begin("phone_wifi_setup")
    board.lan = None
    setup = dict(hotspot=state.ssid, target=args.ssid, image=report.data["firmware"]["elf_sha256"],
                 version=state.version, slot=state.slot)
    if args.after_connection_failure:
        setup["after_connection_failure"] = True
        report.evidence["after_connection_failure_requested"] = True
    setup_id = await phone.send("setup", **setup)
    report.evidence["operator_setup_requested"] = True

    def observe_setup(phase):
        report.evidence["android_setup_last_phase"] = phase
        if phase == "form_ready":
            print("探针表单已就绪：请在手机输入测试凭据并点一次 Send once。", flush=True)
        elif phase == "submitting":
            print("探针已接收手机上的提交操作；请勿再点，保持热点连接等待板端证据。", flush=True)

    reply = await phone.result(setup_id, "setup", seconds=290, on_setup_phase=observe_setup)
    boot, code = setup_result(reply)
    report.evidence.update(post_attempted=True, post_http=code or None, path="android_wifi_to_setup_ap")
    until = monotonic() + 25
    while board.lan is None and monotonic() < until:
        await asyncio.sleep(0.1)
    ip = lan_ip(board.lan)  # Not a scan or an arbitrary IP provided by the phone.
    report.evidence["board_reported_wifi_commit"] = True
    # A 200 is admission only; a lost ACK can still be proven by same-boot LAN.
    report.evidence["result"] = "INCONCLUSIVE"

    report.begin("authenticated_lan_read")
    print("热点关闭后，请将手机切到测试 Wi-Fi，再返回玄晖探针；随后自动核对 LAN。", flush=True)
    require_auth(await phone.exchange("lan", ip=ip, seconds=90), boot)
    if not await phone.associated(args.ssid, seconds=5):
        raise Stop("ANDROID_LAN_ASSOCIATION_NOT_CONFIRMED")
    current = board.read_status()
    if current.setup or current.slot != state.slot or current.version != state.version:
        raise Stop("USB_SETUP_DID_NOT_TRANSITION_TO_LAN")
    report.data["stages"]["phone_wifi_setup"]["result"] = "PASS"
    report.evidence.update(same_http_boot=True, same_usb_boot=True, same_image_and_slot=True,
                           authenticated=True, logout_confirmed=True, path="android_wifi_to_board_lan")
    report.passed()

    report.begin("dual_ble_notifications")
    await check_ble(board, phone, report, ip, boot, scanner, client_type)
    final = board.read_status()
    if final != current:
        raise Stop("USB_POST_BLE_STATUS_CHANGED")
    report.passed()


async def configured_exercise(board, state, phone, args, report, port, scanner, client_type):
    if not phone.configured_followup:
        raise Stop("ANDROID_PROBE_UPDATE_REQUIRED")
    if not await phone.associated(args.ssid, seconds=12):
        raise Stop("ANDROID_LAN_ASSOCIATION_NOT_CONFIRMED")
    hostname, ip = await locate_configured_board(phone, port)
    reply = await phone.exchange("lan_attach", seconds=45, hostname=hostname, ip=ip, target=args.ssid,
                                 image=report.data["firmware"]["elf_sha256"], version=state.version, slot=state.slot)
    boot = reply.get("boot")
    if not isinstance(boot, str) or not BOOT_ID.fullmatch(boot):
        raise Stop("NO_PINNED_LAN_READ")
    require_lan(reply, boot, authenticated=False)
    if board.read_status() != state:
        raise Stop("USB_CONFIGURED_STATUS_CHANGED")
    report.evidence.update(configured_usb=True, usb_station_matches_wifi_neighbor=True,
                           anonymous_lan_verified=True, same_image_and_slot=True)
    report.passed()

    report.begin("authenticated_lan_read")
    signed_in = False
    try:
        ident = await phone.send("lan_signin")

        def observe_signin(phase):
            report.evidence["android_signin_last_phase"] = phase
            if phase == "form_ready":
                print("如记得刚设置的管理密码，仅在手机探针输入并点一次 Sign in once；不知道则点 Skip。", flush=True)
            elif phase == "submitting":
                print("探针已接收登录操作；不要再点，稍后会自动转入 BLE。", flush=True)

        auth = await phone.result(ident, "lan_signin", seconds=230, on_setup_phase=observe_signin)
        require_auth(auth, boot)
        signed_in = True
    except Stop as error:
        report.stopped(error)
        if not board.usable or error.reason in {"HTTP_BOOT_CHANGED", "ANDROID_LAN_IDENTITY"}:
            raise
    if board.read_status() != state:
        raise Stop("USB_CONFIGURED_STATUS_CHANGED")
    if signed_in:
        report.evidence.update(same_http_boot=True, same_usb_boot=True, same_image_and_slot=True,
                               authenticated=True, logout_confirmed=True, path="android_wifi_to_board_lan")
        report.passed()
    # No dependency on the login result. Still require the same anonymous LAN
    # boot plus the board-attributed, genuinely protected BLE links and state.
    report.begin("dual_ble_notifications")
    require_lan(await phone.exchange("lan_status", seconds=15, ip=ip), boot, authenticated=False)
    await check_ble(board, phone, report, ip, boot, scanner, client_type)
    if board.read_status() != state:
        raise Stop("USB_POST_BLE_STATUS_CHANGED")
    report.passed()


async def run(args, report):
    report.begin("preflight")
    image = heap.read_image(args.image)
    if image.project != "xuanhui-ble-lab" or not image.version.endswith(scan_usb.VERSION_SUFFIX):
        raise Stop("EXPECTED_PERIPH2_DIAG_USB_IMAGE")
    report.data["firmware"] = {"project": image.project, "version": image.version, "elf_sha256": image.elf_hash}
    ports = usb.esp_ports()
    report.evidence["esp_usb_count"] = len(ports)
    phone = Phone()
    await phone.ping()
    report.evidence["authorized_wired_android"] = True
    if len(ports) != 1:
        raise Stop("EXPECTED_ONE_DEDICATED_ESP_USB_DEVICE")
    if args.check_only and not args.dedicated:
        raise Stop("PHYSICAL_FIXTURE_OR_DOWNLOAD_MODE_NOT_VERIFIED")
    try:
        with scan_usb.open_board(ports[0]) as wire:
            board = Board(wire)
            state = board.read_status()
            if state.version != image.version or state.slot != args.slot:
                raise Stop("BOARD_VERSION_OR_SLOT_MISMATCH")
            report.data["firmware"]["slot"] = state.slot
            if args.configured_lan:
                if state.setup:
                    raise Stop("BOARD_STILL_IN_FIRST_SETUP_NO_WRITE_PERFORMED")
            elif not state.setup:
                raise Stop("BOARD_NOT_IN_FIRST_SETUP_NO_RESET_PERFORMED")
            else:
                report.evidence["board_first_setup_usb"] = True
            if args.check_only:
                report.passed()
                return
            from bleak import BleakClient, BleakScanner

            try:
                await watch_usb(board, phone.start())
                report.evidence["android_probe_protocol"] = 1
                operation = (configured_exercise(board, state, phone, args, report, ports[0], BleakScanner, BleakClient)
                             if args.configured_lan else exercise(board, state, phone, args, report, BleakScanner, BleakClient))
                await watch_usb(board, operation)
            finally:
                if phone.app_started:
                    report.data["android_cleanup"] = await phone.close()
    except scan_usb.ScanError:
        raise Stop("BOARD_USB_PORT_UNAVAILABLE") from None


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--image", type=Path, required=True, help="periph2-diag-usb application .bin")
    parser.add_argument("--output", type=Path, required=True, help="new JSON report (never overwrites)")
    parser.add_argument("--slot", choices=("ota_0", "ota_1"), default="ota_0", help="expected running slot")
    parser.add_argument("--ssid", help="isolated test Wi-Fi name (not included in report)")
    parser.add_argument("--dedicated", action="store_true", help="one dedicated board, USB only, lamp disconnected")
    parser.add_argument("--check-only", action="store_true", help="no Android state change, setup or BLE writes")
    parser.add_argument("--join-hotspot", action="store_true", help="allow ADB to join board's open Wi-Fi on Android")
    parser.add_argument("--after-connection-failure", action="store_true",
                        help="one new setup only if the idle blank board reports a prior station connection failure")
    parser.add_argument("--configured-lan", action="store_true",
                        help="separate follow-up for an already configured board: one operator login and independent BLE")
    args = parser.parse_args(argv)
    if args.after_connection_failure and args.check_only:
        parser.error("--after-connection-failure requires a live run")
    if args.configured_lan and (args.check_only or args.after_connection_failure or args.join_hotspot):
        parser.error("--configured-lan must not be combined with setup options or --check-only")
    if not args.check_only and (not args.dedicated or not args.ssid or not 1 <= len(args.ssid.encode()) <= 32
                                or any(c in args.ssid for c in "\x00\r\n")):
        parser.error("live run requires --dedicated and a valid test --ssid of 1–32 bytes")
    report = Report(check_only=args.check_only, dedicated=args.dedicated, configured=args.configured_lan)
    try:
        with usb.private_file(args.output) as out:
            try:
                asyncio.run(run(args, report))
            except Stop as error:
                report.stopped(error)
            except KeyboardInterrupt:
                report.stopped(Stop("OPERATOR_INTERRUPTED_NOT_REPLAYED"))
            except heap.SampleError:
                report.stopped(Stop("LOCAL_IMAGE_VALIDATION_FAILED"))
            except (ble.LabError, OSError, ImportError):
                report.stopped(Stop("LOCAL_DEPENDENCY_OR_OPERATION_FAILED"))
            except Exception:
                report.stopped(Stop("UNEXPECTED_LOCAL_PROBE_ERROR"))
            result = report.finish()
            out.write((json.dumps(report.data, indent=2) + "\n").encode("utf-8"))
            out.flush()
            os.fsync(out.fileno())
    except OSError:
        print("Cannot create a new private report; check output path and permissions.", file=sys.stderr)
        return 1
    print(f"Acceptance: {report.data['result']} ({report.stage}: {report.evidence.get('reason', report.evidence['result'])})")
    return result


if __name__ == "__main__":
    sys.exit(main())
