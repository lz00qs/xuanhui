#!/usr/bin/env python3
"""Compare runtime heap/Host stack on an already configured periph2 USB-only lab board."""

import argparse
import asyncio
from contextlib import asynccontextmanager
from dataclasses import dataclass
from datetime import datetime, timezone
import json
from pathlib import Path
import re
from time import monotonic

import acceptance as acc
import ble
import heap
import scan_usb
import usb


STAGES = ("pin_fixture", "wifi_idle", "android_only", "dual_quiet", "dual_proof", "coexist",
          "android_after_mac_disconnect", "dual_reconnected", "wifi_recovered", "verify_same_boot")
PERIOD_SECONDS = 30
MAX_PERIODS = 20
COUNTERS = ("writes", "tx_ok", "tx_error", "tx_skip", "store_refused")
MONITOR_MS = (8000, 14000)  # Nominal 10 s; never bridge a missing 10 s sample.
PAIR_MS = 100  # Both lines are emitted consecutively on the same NimBLE Host task.
GAP_CONFIRM_SECONDS = 14  # Central completion and the board's GAP callback are asynchronous.
TRACE = re.compile(rb"[IWE] \(([0-9]{1,10})\) xh_ble_lab: (.*)")
METRICS = re.compile(
    rb"monitor internal=([0-9]{1,10})/([0-9]{1,10})/([0-9]{1,10}) "
    rb"dma=([0-9]{1,10})/([0-9]{1,10})/([0-9]{1,10}) host_hwm=([0-9]{1,10})"
)
ALLOC_FAILURE = re.compile(rb"failed to allocat|alloc(?:ation)? failed|out of memory|esp_err_no_mem", re.I)


@dataclass(frozen=True)
class Frame:
    tick: int
    internal: tuple[int, int, int]  # current free, boot historical minimum, largest free block
    dma: tuple[int, int, int]
    host_hwm: int
    adv: int
    links: int
    counters: tuple[int, int, int, int, int]

    def row(self, origin):
        return dict(t_ms=self.tick - origin, internal=self.internal, dma=self.dma, host_hwm=self.host_hwm,
                    adv=self.adv, links=self.links, **dict(zip(COUNTERS, self.counters)))


class Board(acc.Board):
    def __init__(self, wire):
        super().__init__(wire)
        self.pending = self.last = self.origin = None
        self.capture = None
        self.alloc_failure_lines = 0

    @property
    def events(self):
        return self.connects, self.disconnects

    def line(self, line):
        super().line(line)
        if self.boot is None:
            return
        clean = scan_usb.ANSI.sub(b"", line.rstrip(b"\r"))
        if self.capture and self.events != self.capture[1]:
            raise acc.Stop("UNEXPECTED_BLE_CONNECTION_TRANSITION", fail=True)
        if clean.startswith(b"XH1 "):
            return  # Control replies are not log diagnostics.
        if ALLOC_FAILURE.search(clean) and re.match(rb"[IWE] \([0-9]+\) [^:]+:", clean):
            self.alloc_failure_lines += 1
        trace = TRACE.fullmatch(clean)
        if not trace:
            return
        tick, body = int(trace[1]), trace[2]
        if body.startswith(b"monitor "):
            metrics = METRICS.fullmatch(body)
            if not metrics or self.pending is not None:
                raise acc.Stop("MISSING_OR_INVALID_RAM_MONITOR_PAIR")
            self.pending = tick, tuple(map(int, metrics.groups()))
        elif body.startswith(b"op="):
            self.combine(tick, body)

    def combine(self, tick, body):
        match = acc.MONITOR.fullmatch(body)
        if not match:
            raise acc.Stop("INVALID_RAM_MONITOR_COUNTERS")
        if self.pending is None:
            if self.last is not None or self.capture is not None:
                raise acc.Stop("ORPHANED_RAM_MONITOR_COUNTERS")
            return  # Can open USB or receive the first status mid-pair.
        start, values = self.pending
        self.pending = None
        if not 0 <= tick - start <= PAIR_MS:
            raise acc.Stop("MISALIGNED_RAM_MONITOR_PAIR")
        op, sync, adv, links, *counters = map(int, match.groups())
        counters.append(int(body.rsplit(b"=", 1)[1]))  # store_refused, also validated by acc.MONITOR
        if any(v > ble.SEQ_MASK for v in counters) or links > 2:
            raise acc.Stop("INVALID_RAM_MONITOR_COUNTERS")
        a, b, c, d, e, f, host_hwm = values
        if not (0 <= b <= a and 0 <= c <= a and 0 <= e <= d and 0 <= f <= d
                and all(v <= 400 * 1024 for v in values)):
            raise acc.Stop("INVALID_RAM_METRIC_VALUES")
        frame = Frame(start, (a, b, c), (d, e, f), host_hwm, adv, links, tuple(counters))
        if not host_hwm or op != 0 or sync != 1:
            raise acc.Stop("BOARD_LEFT_NORMAL_SYNCED_HOST_STATE", fail=True)
        if self.last:
            previous = self.last
            gap = start - previous.tick
            if not MONITOR_MS[0] <= gap <= MONITOR_MS[1]:
                raise acc.Stop("RAM_TELEMETRY_GAP_OR_UPTIME_REGRESSION")
            if (b > previous.internal[1] or e > previous.dma[1] or host_hwm > previous.host_hwm
                    or any(x < y for x, y in zip(frame.counters, previous.counters))):
                raise acc.Stop("RAM_HISTORY_OR_COUNTER_REGRESSION")
        if self.origin is None:
            self.origin = start
        self.last = frame
        if self.capture:
            expected_links, _, entry, edge = self.capture
            if start != edge:  # Don't use the RAM half of a pair from before the boundary.
                if links != expected_links:
                    raise acc.Stop("BOARD_BLE_LINK_COUNT_CHANGED", fail=True)
                entry["samples"].append(frame.row(self.origin))

    def arm(self, links, events, entry):
        if self.events != events:
            raise acc.Stop("BLE_LINK_NOT_ATTRIBUTED_TO_TEST_CENTRALS")
        self.capture = (links, events, entry, self.pending[0] if self.pending else None)

    def disarm(self):
        self.drain()  # Apply the outgoing guard to evidence already waiting on USB.
        self.capture = None


class Run:
    def __init__(self, periods):
        self.stage = STAGES[0]
        self.start = monotonic()
        self.data = dict(schema=1, started_utc=datetime.now(timezone.utc).isoformat(timespec="seconds"),
                         plan=dict(periods=periods, period_seconds=PERIOD_SECONDS), stages={
                             name: dict(result="NOT_RUN") for name in STAGES})

    @property
    def entry(self):
        return self.data["stages"][self.stage]

    def begin(self, stage, **fields):
        self.stage = stage
        self.entry.update(result="IN_PROGRESS", **fields)
        print(stage, flush=True)
        return self.entry

    def passed(self):
        self.entry["result"] = "PASS"

    def finish(self):
        results = [entry["result"] for entry in self.data["stages"].values()]
        result = "PASS" if results == ["PASS"] * len(STAGES) else "FAIL" if "FAIL" in results else "INCONCLUSIVE"
        self.data.update(result=result, seconds=round(monotonic() - self.start, 2))
        return {"PASS": 0, "FAIL": 1, "INCONCLUSIVE": 3}[result]


def require_counts(before, after, writes):
    delta = tuple(after[k] - before[k] for k in COUNTERS)
    if delta != (writes, 2 * writes, 0, 0, 0):
        raise acc.Stop("UNEXPECTED_WRITE_TX_OR_STORE_COUNTER_DELTA", fail=True)
    return dict(zip(COUNTERS, delta))


async def samples(entry, n, *, seconds):
    try:
        async with asyncio.timeout(seconds):
            while len(entry["samples"]) < n:
                await asyncio.sleep(.1)
    except TimeoutError:
        raise acc.Stop("RAM_MONITOR_SAMPLE_TIMEOUT") from None
    return entry["samples"][-1]


def begin_capture(board, run, name, links, events):
    board.disarm()
    entry = run.entry if run.stage == name and run.entry["result"] == "IN_PROGRESS" else run.begin(name)
    entry.update(expected_links=links, samples=[])
    board.arm(links, events, entry)
    return entry


async def confirm_gap(board, entry, before, expected, *, seconds=GAP_CONFIRM_SECONDS):
    """Allow only the deliberate GAP changes before taking fresh stable-phase samples."""
    deadline = monotonic() + seconds
    while True:
        observed = board.events  # watch_usb continues draining while this task is suspended.
        entry["gap_confirmation"] = dict(expected=list(expected), observed=list(observed))
        if observed == expected:
            return
        if any(not lo <= value <= hi for lo, value, hi in zip(before, observed, expected)):
            raise acc.Stop("UNEXPECTED_BLE_CONNECTION_TRANSITION", fail=True)
        remaining = deadline - monotonic()
        if remaining <= 0:
            raise acc.Stop("EXPECTED_BOARD_GAP_TRANSITION_NOT_CONFIRMED")
        await asyncio.sleep(min(.05, remaining))


async def quiet_phase(board, run, name, links, events, *, n=4, before=None, baseline=None):
    entry = begin_capture(board, run, name, links, events)
    last = await samples(entry, n, seconds=n * 12 + 3)
    if before is not None:
        require_counts(before, last, 0)
    if baseline is not None and last["writes"] != baseline.seq:
        raise acc.Stop("BLE_PROTECTED_BASELINE_SEQUENCE_MISMATCH")
    entry["counter_delta"] = require_counts(entry["samples"][0], last, 0)
    run.passed()
    return last


async def unique_device(scanner, expected):
    matches = await ble.scan(scanner)
    if len(matches) != 1 or expected not in matches:
        raise acc.Stop("NO_UNIQUE_PINNED_MAC_LAB_ADVERTISEMENT")
    return matches[expected].device


@asynccontextmanager
async def mac_link(client_type, device, baseline):
    disconnected = asyncio.Event()
    client = client_type(device, services=[ble.SERVICE], timeout=ble.CONNECT_SECONDS,
                         disconnected_callback=lambda _: disconnected.set())
    inbox = []

    def connected():
        return client.is_connected and not disconnected.is_set()

    def notify(_, data):
        if len(inbox) <= acc.INBOX_LIMIT:
            inbox.append((bytes(data), monotonic()))

    completed = False
    try:
        await ble.timed("connect", client.connect(), ble.CONNECT_SECONDS + ble.CLEANUP_SECONDS)
        service = client.services.get_service(ble.SERVICE)
        if service is None:
            raise acc.Stop("MAC_LAB_SERVICE_MISSING")
        identity, control, state = (service.get_characteristic(key) for key in (ble.PUBLIC_ID, ble.CONTROL, ble.STATE))
        if any(gatt is None for gatt in (identity, control, state)):
            raise acc.Stop("MAC_LAB_CHARACTERISTIC_MISSING")
        if await ble.timed("id", client.read_gatt_char(identity, use_cached=False)) != ble.IDENTITY:
            raise acc.Stop("MAC_LAB_IDENTITY_MISMATCH")
        protected = ble.parse_state(await ble.timed("protected state", client.read_gatt_char(state, use_cached=False)))
        if protected != baseline:
            raise acc.Stop("MAC_PROTECTED_STATE_DISAGREES")
        async with ble.subscribed(client, state, notify):
            yield client, control, inbox, connected
        completed = True
    finally:
        if client.is_connected:
            try:
                await ble.timed("disconnect", client.disconnect(), ble.CLEANUP_SECONDS)
            except Exception:
                if completed:
                    raise acc.Stop("MAC_DISCONNECT_NOT_CONFIRMED") from None


async def require_clean(mac, android):
    _, _, inbox, connected = mac
    if not connected():
        raise acc.Stop("MAC_BLE_DISCONNECTED", fail=True)
    if inbox or await android.poll() or inbox or not connected():
        raise acc.Stop("UNEXPECTED_BLE_CALLBACK_OR_DISCONNECT", fail=True)


async def mock_write(mac, android, baseline, command, rows):
    await require_clean(mac, android)
    client, control, inbox, connected = mac
    expected = ble.MockState(*command, (baseline.seq + 1) & ble.SEQ_MASK)
    row = dict(write_ack=False)
    rows.append(row)
    sent = monotonic()
    try:
        await ble.timed("write once", client.write_gatt_char(control, command, response=True), 4)
    except Exception:
        raise acc.Stop("BLE_WRITE_ACK_UNAVAILABLE_NOT_REPLAYED") from None
    row["write_ack"] = True
    await acc.both_notifications(android, inbox, connected, expected, sent, row)
    return expected


async def coexist(board, run, mac, android, lan_status, state, before):
    entry = begin_capture(board, run, "coexist", 2, (2, 0))
    entry.update(lan_reads=[], notifications=[])
    periods = run.data["plan"]["periods"]
    start = monotonic()
    for i in range(periods):
        now = monotonic()
        if now > start + (i + 1) * PERIOD_SECONDS - 15:
            raise acc.Stop("COEXIST_TRAFFIC_SCHEDULE_MISSED")
        attempt = dict(at_s=round(now - start, 3), verified=False)
        entry["lan_reads"].append(attempt)
        await lan_status()
        attempt.update(verified=True, observed_s=round(monotonic() - start, 3))
        if i == 0 or (i + 1) % 5 == 0:
            state = await mock_write(mac, android, state, ble.COMMANDS[(i // 5 + 1) % 2], entry["notifications"])
        else:
            await require_clean(mac, android)
        await asyncio.sleep(max(0, start + (i + 1) * PERIOD_SECONDS - monotonic()))
    entry["duration_s"] = round(monotonic() - start, 3)
    count = len(entry["samples"])
    # Require packets across the whole hold, plus one fresh tick after the final client check.
    if count < periods * PERIOD_SECONDS // 10 - 1:
        raise acc.Stop("COEXIST_RAM_SAMPLE_COVERAGE_INSUFFICIENT")
    await require_clean(mac, android)
    final = await samples(entry, len(entry["samples"]) + 1, seconds=15)
    entry["counter_delta"] = require_counts(before, final, len(entry["notifications"]))
    run.passed()
    return state, final


async def exercise(board, phone, port, usb_state, args, run, scanner, client_type, mac_peer, android_peer):
    if not phone.configured_followup or not phone.ble_pinned_bonded:
        raise acc.Stop("ANDROID_PROBE_UPDATE_REQUIRED")
    if not await phone.associated(args.ssid, seconds=8):
        raise acc.Stop("ANDROID_LAN_ASSOCIATION_NOT_CONFIRMED")
    hostname, ip = await acc.locate_configured_board(phone, port)

    async def attach():
        return await phone.exchange("lan_attach", seconds=35, hostname=hostname, ip=ip, target=args.ssid,
                                    image=run.data["firmware"]["elf_sha256"], version=usb_state.version,
                                    slot=usb_state.slot)

    reply = await attach()
    boot = reply.get("boot")
    if not isinstance(boot, str) or not acc.BOOT_ID.fullmatch(boot):
        raise acc.Stop("NO_PINNED_LAN_READ")
    acc.require_lan(reply, boot, authenticated=False)
    if board.read_status() != usb_state:
        raise acc.Stop("USB_CONFIGURED_STATUS_CHANGED")
    run.entry.update(usb_station_matches_wifi_neighbor=True, anonymous_lan_verified=True, same_image_and_slot=True)
    run.passed()

    async def lan_status():
        acc.require_lan(await phone.exchange("lan_status", seconds=15, ip=ip), boot, authenticated=False)

    idle = await quiet_phase(board, run, "wifi_idle", 0, (0, 0))
    if idle["adv"] != 1:
        raise acc.Stop("BOARD_BLE_NOT_ADVERTISING")
    board.disarm()
    run.begin("android_only", samples=[], expected_links=1)
    mock_state = acc.decode_state((await phone.exchange("ble_pinned_open", seconds=105, peer=android_peer)).get("state"))
    run.entry["public_peer_and_existing_bond_verified"] = True
    await confirm_gap(board, run.entry, (0, 0), (1, 0))
    android = acc.PhoneNotifications(phone)
    one = await quiet_phase(board, run, "android_only", 1, (1, 0), before=idle, baseline=mock_state)
    if await android.poll():
        raise acc.Stop("UNSOLICITED_BLE_NOTIFICATION_BEFORE_WRITES")

    board.disarm()
    run.begin("dual_quiet", samples=[], expected_links=2)
    device = await unique_device(scanner, expected=mac_peer)
    run.entry["macos_pinned_advertisement_matched"] = True
    async with mac_link(client_type, device, mock_state) as mac:
        await confirm_gap(board, run.entry, (1, 0), (2, 0))
        await require_clean(mac, android)
        dual = await quiet_phase(board, run, "dual_quiet", 2, (2, 0), before=one, baseline=mock_state)
        entry = begin_capture(board, run, "dual_proof", 2, (2, 0))
        entry["notifications"] = []
        mock_state = await mock_write(mac, android, mock_state, ble.COMMANDS[0], entry["notifications"])
        proof = await samples(entry, len(entry["samples"]) + 1, seconds=15)
        entry["counter_delta"] = require_counts(dual, proof, 1)
        run.passed()
        mock_state, loaded = await coexist(board, run, mac, android, lan_status, mock_state, proof)
        board.disarm()

    run.begin("android_after_mac_disconnect", samples=[], expected_links=1)
    await confirm_gap(board, run.entry, (2, 0), (2, 1))
    retained = await quiet_phase(board, run, "android_after_mac_disconnect", 1, (2, 1), before=loaded)
    if await android.poll():
        raise acc.Stop("UNSOLICITED_BLE_NOTIFICATION_DURING_DISCONNECT")
    board.disarm()
    run.begin("dual_reconnected", samples=[], expected_links=2)
    device = await unique_device(scanner, expected=mac_peer)
    run.entry["macos_pinned_advertisement_matched"] = True
    async with mac_link(client_type, device, mock_state) as mac:
        await confirm_gap(board, run.entry, (2, 1), (3, 1))
        entry = begin_capture(board, run, "dual_reconnected", 2, (3, 1))
        entry["notifications"] = []
        mock_state = await mock_write(mac, android, mock_state, bytes((1, 61, 1)), entry["notifications"])
        reconnected = await samples(entry, len(entry["samples"]) + 4, seconds=51)
        entry["counter_delta"] = require_counts(retained, reconnected, 1)
        await require_clean(mac, android)
        await lan_status()
        entry["same_boot_anonymous_lan"] = True
        run.passed()
        board.disarm()

    run.begin("wifi_recovered", samples=[], expected_links=0)
    await phone.exchange("close", seconds=6)  # Drops Android BLE and only the probe's in-memory LAN pin.
    run.data["android_close_acknowledged"] = True
    await confirm_gap(board, run.entry, (3, 1), (3, 3))
    recovered = await quiet_phase(board, run, "wifi_recovered", 0, (3, 3), n=5, before=reconnected)
    if recovered["adv"] != 1:
        raise acc.Stop("BOARD_BLE_ADVERTISING_DID_NOT_RECOVER")
    entry = begin_capture(board, run, "verify_same_boot", 0, (3, 3))
    acc.require_lan(await attach(), boot, authenticated=False)  # Repin after the zero-link quiet window.
    final = await samples(entry, len(entry["samples"]) + 1, seconds=15)
    require_counts(recovered, final, 0)
    if board.read_status() != usb_state:
        raise acc.Stop("USB_CONFIGURED_STATUS_CHANGED")
    run.entry.update(same_http_boot=True, same_usb_boot=True, same_image_and_slot=True,
                     ble_connects=board.connects, ble_disconnects=board.disconnects,
                     counter_delta=require_counts(idle, final, 2 + len(run.data["stages"]["coexist"]["notifications"])))
    if board.alloc_failure_lines:
        raise acc.Stop("BOARD_ALLOCATION_FAILURE_LOG_OBSERVED", fail=True)
    run.passed()


def mac_peer_file(path):
    try:
        with path.open(encoding="ascii") as src:
            value = src.read(64)
        if len(value) >= 64:
            raise ValueError
        return ble.cb_uuid(value.strip())
    except (OSError, ValueError):
        raise acc.Stop("PRIVATE_MAC_PEER_PIN_UNAVAILABLE") from None


def c3_lab_bluetooth_address(base_mac):
    # The periph2 C3 diagnostic build reserves four universal MACs. ESP_MAC_BT
    # adds 2 to the last octet only. Android checks the actual public address
    # and an existing bond before connecting; there is no name-only fallback.
    return f"{base_mac[:-2]}{(int(base_mac[-2:], 16) + 2) & 255:02x}".upper()


def verified_fixture(backup):
    from serial.tools.list_ports import comports

    ports = usb.esp_ports()
    if len(ports) != 1:
        raise acc.Stop("EXPECTED_ONE_DEDICATED_ESP_USB_DEVICE")
    expected, _ = usb.read_backup(backup)
    serials = [p.serial_number for p in comports() if p.device == ports[0]]
    if (len(serials) != 1 or not isinstance(serials[0], str) or not acc.USB_MAC.fullmatch(serials[0])
            or serials[0].replace(":", "").lower() != expected.replace(":", "")):
        raise acc.Stop("USB_NOT_THE_PINNED_DEDICATED_BOARD")
    return ports[0], c3_lab_bluetooth_address(expected)


async def run_bench(args, run):
    from bleak import BleakClient, BleakScanner

    run.begin("pin_fixture")
    image = heap.read_image(args.image)
    if image.project != "xuanhui-ble-lab" or not image.version.endswith(scan_usb.VERSION_SUFFIX):
        raise acc.Stop("EXPECTED_PERIPH2_DIAG_USB_IMAGE")
    mac_peer = mac_peer_file(args.mac_peer_file)
    port, android_peer = verified_fixture(args.lab_backup)
    phone = acc.Phone()
    await phone.ping()
    run.entry.update(verified_lab_usb=True, authorized_wired_android=True)
    cleanup = None
    with scan_usb.open_board(port) as wire:
        board = Board(wire)
        try:
            usb_state = board.read_status()
            if usb_state.setup or (usb_state.version, usb_state.slot) != (image.version, args.slot):
                raise acc.Stop("EXPECTED_CONFIGURED_BOARD_IMAGE_AND_SLOT")
            run.data["firmware"] = dict(version=usb_state.version, slot=usb_state.slot, elf_sha256=image.elf_hash)
            await acc.watch_usb(board, phone.start())
            await acc.watch_usb(board, asyncio.wait_for(
                exercise(board, phone, port, usb_state, args, run, BleakScanner, BleakClient, mac_peer, android_peer),
                args.periods * PERIOD_SECONDS + 480))
        finally:
            run.data["allocation_failure_log_lines"] = board.alloc_failure_lines
            if phone.app_started:
                if run.data.get("android_close_acknowledged"):
                    result = await phone.adb("shell", "am", "force-stop", acc.APP, required=False)
                    cleanup = dict(close_acknowledged=True, activity_stopped=result is not None)
                else:
                    cleanup = await phone.close()
                run.data["android_cleanup"] = cleanup
    if not cleanup or not cleanup["activity_stopped"]:
        raise acc.Stop("ANDROID_PROBE_CLEANUP_NOT_CONFIRMED")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--image", required=True, type=Path)
    parser.add_argument("--lab-backup", required=True, type=Path, help="verified backup of this dedicated fixture")
    parser.add_argument("--mac-peer-file", required=True, type=Path,
                        help="private file containing this fixture's previously verified macOS BLE UUID")
    parser.add_argument("--output", required=True, type=Path, help="new private JSON evidence, never overwritten")
    parser.add_argument("--ssid", required=True, help="exact isolated test Wi-Fi name (kept out of evidence)")
    parser.add_argument("--slot", choices=("ota_0", "ota_1"), default="ota_0")
    parser.add_argument("--dedicated", action="store_true", help="board USB-only, mains and lamp disconnected")
    parser.add_argument("--periods", type=int, choices=range(2, MAX_PERIODS + 1), default=MAX_PERIODS)
    args = parser.parse_args(argv)
    if not args.dedicated or not 1 <= len(args.ssid.encode()) <= 32 or any(c in args.ssid for c in "\x00\r\n"):
        parser.error("requires --dedicated and a valid isolated Wi-Fi name")
    run = Run(args.periods)
    try:
        with usb.private_file(args.output) as out:
            try:
                asyncio.run(run_bench(args, run))
            except acc.Stop as error:
                run.entry.update(result=error.status, reason=error.reason)
            except (scan_usb.ScanError, heap.SampleError, ble.LabError, TimeoutError) as error:
                reason = {scan_usb.ScanError: "USB_WIRE_UNAVAILABLE", heap.SampleError: "IMAGE_UNAVAILABLE",
                          ble.LabError: "MAC_BLE_NOT_CONFIRMED", TimeoutError: "BENCH_TIME_BOUND_EXCEEDED"}
                run.entry.update(result="INCONCLUSIVE", reason=reason.get(type(error), "BENCH_UNAVAILABLE"))
            except KeyboardInterrupt:
                run.entry.update(result="INCONCLUSIVE", reason="INTERRUPTED_NO_REPLAY")
            except Exception as error:
                # Never print device paths or Bleak/ADB backend exception text.
                run.entry.update(result="INCONCLUSIVE", reason="LOCAL_RUNNER_OR_BACKEND_ERROR")
                print(f"Runner exception class: {type(error).__name__}", flush=True)
            code = run.finish()
            out.write((json.dumps(run.data, indent=2) + "\n").encode("ascii"))
        print(run.data["result"], run.entry.get("reason", ""), flush=True)
        return code
    except OSError:
        print("Could not create/write new private JSON evidence; no run is retried.", flush=True)
        return 3


if __name__ == "__main__":
    raise SystemExit(main())
