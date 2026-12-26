#!/usr/bin/env python3
"""Probe the USB-flashed XuanHui RAM mock over BLE on macOS (Bleak 3.0.2)."""

from __future__ import annotations

import argparse
import asyncio
from contextlib import asynccontextmanager
from dataclasses import dataclass
import math
import struct
import sys
from typing import TYPE_CHECKING
from uuid import UUID

if TYPE_CHECKING:
    from bleak.backends.device import BLEDevice
    from bleak.backends.scanner import AdvertisementData


NAME = "XH-BLE-Lab"
IDENTITY = b"XH-HUB-01 LAB"
SERVICE, PUBLIC_ID, CONTROL, STATE = (
    f"45e700{i:02x}-a18b-4c70-b0c3-719a2211550f" for i in range(1, 5)
)
STATE_FORMAT = struct.Struct("<BBBI")
SEQ_MASK = (1 << 32) - 1
COMMANDS = (bytes((1, 37, 2)), bytes((0, 72, 0)))  # on / brightness % / CCT preset
SCAN_SECONDS = 5
CONNECT_SECONDS = 12
IO_SECONDS = 20
CLEANUP_SECONDS = 5
NOTIFY_SECONDS = 3

PASS, FAIL, INCONCLUSIVE = 0, 1, 3


class LabError(Exception):
    """A failed probe or unsafe device selection; no operation is retried."""


@dataclass(frozen=True)
class MockState:
    on: int
    brightness: int
    preset: int
    seq: int

    def __str__(self):
        return f"seq={self.seq} on={self.on} brightness={self.brightness}% cct={self.preset}"


def parse_state(data: bytes | bytearray) -> MockState:
    if len(data) != STATE_FORMAT.size:
        raise LabError(f"mock state must be {STATE_FORMAT.size} bytes, got {len(data)}")
    state = MockState(*STATE_FORMAT.unpack(data))
    if state.on > 1 or not 1 <= state.brightness <= 100 or state.preset > 2:
        raise LabError("mock state fields are out of range")
    return state


def seq_after(seq: int, baseline: int) -> bool:
    delta = (seq - baseline) & SEQ_MASK
    return 0 < delta < (1 << 31)


def cb_uuid(text: str) -> str:
    normalized = str(UUID(text))
    if normalized != text.lower():
        raise ValueError("expected a hyphenated macOS CoreBluetooth UUID")
    return normalized


@dataclass
class Advertiser:
    device: BLEDevice
    rssi: int
    name: str | None = None
    lab_service: bool = False


async def timed(label, operation, seconds=IO_SECONDS):
    try:
        async with asyncio.timeout(seconds):
            return await operation
    except TimeoutError:
        raise LabError(f"{label} timed out; check the lab and macOS Bluetooth before retrying") from None


async def scan(scanner_type, seconds=SCAN_SECONDS) -> dict[str, Advertiser]:
    seen: dict[str, Advertiser] = {}

    def on_advertisement(device: BLEDevice, ad: AdvertisementData):
        try:
            address = cb_uuid(device.address)
        except ValueError:
            return
        lab_service = any(uuid.lower() == SERVICE for uuid in ad.service_uuids)
        if address not in seen:
            if ad.local_name != NAME and not lab_service:
                return
            seen[address] = Advertiser(device, ad.rssi)
        current = seen[address]
        current.device, current.rssi = device, ad.rssi
        if ad.local_name is not None:
            current.name = ad.local_name  # Never fall back to the OS-cached device name.
        current.lab_service |= lab_service

    # The firmware advertises the service and sends the name in the scan response.
    # A Bleak service filter can discard a name-only callback. Join evidence only
    # for the same CoreBluetooth UUID and only within this active scan window.
    scanner = scanner_type(detection_callback=on_advertisement)
    await timed("start active scan", scanner.start())
    try:
        await asyncio.sleep(seconds)
    finally:
        await timed("stop active scan", scanner.stop(), CLEANUP_SECONDS)
    return {addr: ad for addr, ad in seen.items() if ad.name == NAME and ad.lab_service}


def select_device(matches: dict[str, Advertiser], address: str | None = None) -> BLEDevice:
    if address is not None:
        match = matches.get(cb_uuid(address))
        if match is None:
            raise LabError(f"{address} did not advertise both the lab service and exact name {NAME}; not connecting")
        return match.device
    if not matches:
        raise LabError(f"no {NAME} advertising the lab service; ensure the RAM mock is advertising with a free slot")
    if len(matches) != 1:
        raise LabError("multiple matching labs; choose --address from scan: " + ", ".join(sorted(matches)))
    return next(iter(matches.values())).device


def log(message: str):
    print(message, flush=True)


async def wait_for_state(inbox, expected: MockState, seconds: float) -> bool:
    try:
        async with asyncio.timeout(seconds):
            while parse_state(await inbox.get()) != expected:
                # Shared sequence: other writes and duplicate/stale samples are not ours.
                pass
    except TimeoutError:
        return False
    return True


@asynccontextmanager
async def subscribed(client, characteristic, callback):
    await timed("subscribe to protected state", client.start_notify(characteristic, callback))
    try:
        yield
    finally:
        if client.is_connected:
            await timed("stop state subscription", client.stop_notify(characteristic), CLEANUP_SECONDS)


async def hold_subscription(client, characteristic, seconds, disconnected, baseline, emit):
    last_seq, updates, malformed = baseline.seq, 0, 0

    def on_notify(_sender, data):
        nonlocal last_seq, updates, malformed
        try:
            state = parse_state(data)
        except LabError:
            malformed += 1
            return
        if seq_after(state.seq, last_seq):
            last_seq = state.seq
            updates += 1
            emit(f"Hold notification (writer not identified): {state}")

    async with subscribed(client, characteristic, on_notify):
        emit(f"Holding a subscribed connection for {seconds:g}s without writes; other centrals may now check/write.")
        try:
            async with asyncio.timeout(seconds):
                await disconnected.wait()
        except TimeoutError:
            if not client.is_connected:
                raise LabError("peripheral disconnected during hold") from None
        else:
            raise LabError("peripheral disconnected during hold")

    emit("Hold complete; CoreBluetooth does not report the peripheral's other connections.")
    if not updates:
        emit("NOT TESTED: cross-central notification delivery (no newer generation received during hold).")
    if malformed:
        raise LabError(f"received {malformed} malformed state notification(s) during hold")


async def check_gatt(client, *, disconnected, hold=0, emit=log, notify_seconds=NOTIFY_SECONDS) -> int:
    service = client.services.get_service(SERVICE)
    if service is None:
        raise LabError("lab GATT service missing; not writing")
    identity, control, state = (service.get_characteristic(uuid) for uuid in (PUBLIC_ID, CONTROL, STATE))
    if any(char is None for char in (identity, control, state)):
        raise LabError("expected lab characteristics missing; not writing")

    actual_id = await timed("public identity read", client.read_gatt_char(identity, use_cached=False))
    if actual_id != IDENTITY:
        raise LabError("public identity does not exactly match XH-HUB-01 LAB; not writing")
    emit(f"Public identity verified: {IDENTITY.decode('ascii')}")

    async def read_state(label):
        return parse_state(await timed(label, client.read_gatt_char(state, use_cached=False)))

    emit("Reading protected state; approve macOS pairing if prompted. No explicit pair/unpair is available.")
    baseline = await read_state("protected state read")
    emit(f"Protected read authorized: {baseline} (cannot tell new pairing from bond reuse).")
    result = PASS

    for number, command in enumerate(COMMANDS, 1):
        expected = MockState(*command, (baseline.seq + 1) & SEQ_MASK)
        inbox = asyncio.Queue(maxsize=32)

        def on_notify(_sender, data, inbox=inbox):
            if inbox.full():
                inbox.get_nowait()
            inbox.put_nowait(bytes(data))

        # CoreBluetooth cannot distinguish a read response from a notification
        # with the same payload. End the subscription before reading back.
        async with subscribed(client, state, on_notify):
            await timed(f"mock write {number} (not replayed if response is lost)",
                        client.write_gatt_char(control, command, response=True))
            received = await wait_for_state(inbox, expected, notify_seconds)
        readback = await read_state("protected state readback")
        if readback == expected and received:
            emit(f"PASS write {number}: notification matched uncached readback ({readback}).")
        elif seq_after(readback.seq, expected.seq):
            emit(f"NOT TESTED write {number}: expected seq={expected.seq}, readback at seq={readback.seq}; "
                 "other writes advanced the shared sequence before verification. No replay.")
            if result == PASS:
                result = INCONCLUSIVE
        elif readback == expected:
            emit(f"FAIL write {number}: uncached readback matched seq={expected.seq}, but no matching "
                 "notification arrived before the deadline. No replay.")
            result = FAIL
        else:
            raise LabError(f"write {number}: unexpected readback ({readback}); expected {expected}")
        baseline = readback

    if hold:
        await hold_subscription(client, state, hold, disconnected, baseline, emit)
    else:
        emit("NOT TESTED: simultaneous connections and cross-central delivery (--hold not requested).")
    return result


async def run(args, scanner_type, client_type) -> int:
    log(f"Scanning for {NAME} ({SERVICE}) for {SCAN_SECONDS}s…")
    matches = await scan(scanner_type)
    if args.command == "scan":
        if not matches:
            log("No exact lab advertisements found.")
        for address, advertiser in sorted(matches.items()):
            log(f"{address}  {NAME}  RSSI {advertiser.rssi} dBm")
        return PASS

    device = select_device(matches, args.address)
    log(f"Connecting to {NAME} at {device.address} (macOS CoreBluetooth UUID).")
    disconnected = asyncio.Event()
    client = client_type(device, services=[SERVICE], timeout=CONNECT_SECONDS,
                         disconnected_callback=lambda _client: disconnected.set())
    try:
        await timed("connect and discover lab service", client.connect(), CONNECT_SECONDS + CLEANUP_SECONDS)
        return await check_gatt(client, disconnected=disconnected, hold=args.hold)
    finally:
        if client.is_connected:
            await timed("disconnect", client.disconnect(), CLEANUP_SECONDS)


def hold_seconds(text: str) -> float:
    seconds = float(text)
    if not math.isfinite(seconds) or seconds < 0:
        raise argparse.ArgumentTypeError("hold must be a finite, nonnegative number of seconds")
    return seconds


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, epilog="Use the ESP-IDF 6.1 Python with Bleak installed.")
    subparsers = parser.add_subparsers(dest="command", required=True)
    subparsers.add_parser("scan", help="list exact RAM-lab advertisements and their macOS UUIDs")
    check = subparsers.add_parser(
        "check", help="verify protected mock writes, notifications and readback",
        epilog="Exit 0: local checks passed; 1: failed; 3: shared writes made verification inconclusive.",
    )
    check.add_argument("--address", type=cb_uuid, metavar="MAC-CB-UUID",
                       help="select this UUID from a fresh lab scan; required if multiple labs match")
    check.add_argument("--hold", type=hold_seconds, default=0, metavar="SECONDS",
                       help="stay subscribed after writes so other centrals can exercise the shared mock")
    args = parser.parse_args(argv)
    if sys.platform != "darwin":
        print("FAIL: this probe targets macOS CoreBluetooth.", file=sys.stderr)
        return FAIL
    try:
        from bleak import BleakClient, BleakScanner
        from bleak.exc import BleakError
    except ImportError:
        print("FAIL: use the ESP-IDF 6.1 Python environment with Bleak 3.0.2.", file=sys.stderr)
        return FAIL

    try:
        return asyncio.run(run(args, BleakScanner, BleakClient))
    except KeyboardInterrupt:
        print("Interrupted; no write was replayed.", file=sys.stderr)
        return 130
    except LabError as error:
        print(f"FAIL: {error}", file=sys.stderr)
    except (BleakError, OSError) as error:
        print(f"FAIL: Bluetooth operation failed ({type(error).__name__}). Confirm Bluetooth permission, "
              "lab availability and any macOS pairing prompt; no write was replayed.", file=sys.stderr)
    return FAIL


if __name__ == "__main__":
    sys.exit(main())
