"""Radio-free protocol, device selection and probe checks for the Mac BLE lab."""

import asyncio
from functools import partial
from types import SimpleNamespace
import unittest
from unittest.mock import AsyncMock, Mock, patch

import ble


ADDRESS_A = "cafebabe-1234-4321-8134-000000000001"
ADDRESS_B = "cafebabe-1234-4321-8134-000000000002"
ADDRESS_C = "cafebabe-1234-4321-8134-000000000003"
ADDRESS_D = "cafebabe-1234-4321-8134-000000000004"


def device(address):
    # The OS-cached display name is not advertisement evidence.
    return SimpleNamespace(address=address, name=ble.NAME)


def advertisement(device, name=None, services=(), rssi=-51):
    return device, SimpleNamespace(local_name=name, service_uuids=services, rssi=rssi)


class FakeScanner:
    def __init__(self, advertisements, *, detection_callback):
        self.advertisements = advertisements
        self.callback = detection_callback

    async def start(self):
        for device, advertisement in self.advertisements:
            self.callback(device, advertisement)

    async def stop(self):
        pass


class FakeClient:
    def __init__(self, *, identity=ble.IDENTITY, seq=0, coalesce_first=False, omit_notification=False):
        self.identity = identity
        self.value = b"\x00\x32\x01" + seq.to_bytes(4, "little")
        self.coalesce_first = coalesce_first
        self.omit_notification = omit_notification
        self.is_connected = True
        self.notify = None
        self.writes = []
        self.calls = []
        self.characteristics = {uuid: object() for uuid in (ble.PUBLIC_ID, ble.STATE, ble.CONTROL)}
        self.service = SimpleNamespace(get_characteristic=self.characteristics.get)
        self.services = SimpleNamespace(get_service={ble.SERVICE: self.service}.get)

    async def read_gatt_char(self, characteristic, *, use_cached):
        assert not use_cached and self.notify is None
        if characteristic is self.characteristics[ble.PUBLIC_ID]:
            self.calls.append("identity")
            return bytearray(self.identity)
        assert characteristic is self.characteristics[ble.STATE]
        self.calls.append("read")
        return bytearray(self.value)

    async def start_notify(self, characteristic, callback):
        assert characteristic is self.characteristics[ble.STATE] and self.notify is None
        self.calls.append("subscribe")
        self.notify = callback

    async def stop_notify(self, characteristic):
        assert characteristic is self.characteristics[ble.STATE] and self.notify is not None
        self.calls.append("unsubscribe")
        self.notify = None

    def change_state(self, command):
        seq = (int.from_bytes(self.value[3:], "little") + 1) & 0xffffffff
        self.value = command + seq.to_bytes(4, "little")

    def deliver(self):
        self.notify(self.characteristics[ble.STATE], bytearray(self.value))

    async def write_gatt_char(self, characteristic, command, *, response):
        assert characteristic is self.characteristics[ble.CONTROL] and response and self.notify is not None
        self.calls.append("write")
        self.writes.append(command)
        self.deliver()  # An unrelated old sequence must not be accepted or cause failure.
        self.change_state(command)
        if self.coalesce_first and len(self.writes) == 1:
            self.change_state(b"\x01\x14\x00")  # A concurrent central wins the pending publication.
        if not self.omit_notification:
            self.deliver()  # Callback may arrive before the write await returns.


class ParsingTest(unittest.TestCase):
    def test_little_endian_state_and_validation(self):
        self.assertEqual(ble.parse_state(bytes.fromhex("01640278563412")), ble.MockState(1, 100, 2, 0x12345678))
        for bad in ("", "003201000000", "0032010000000000", "02320100000000",
                    "00000100000000", "00650100000000", "00320300000000"):
            with self.subTest(bad=bad), self.assertRaises(ble.LabError):
                ble.parse_state(bytes.fromhex(bad))

    def test_wrap_and_mac_addresses(self):
        self.assertTrue(ble.seq_after(0, 0xffffffff))
        self.assertFalse(ble.seq_after(0xffffffff, 0))
        self.assertFalse(ble.seq_after(42, 42))
        self.assertEqual(ble.cb_uuid(ADDRESS_A.upper()), ADDRESS_A)
        with self.assertRaises(ValueError):
            ble.cb_uuid("AA:BB:CC:DD:EE:FF")


class SelectionTest(unittest.IsolatedAsyncioTestCase):
    async def test_same_scan_accumulates_advertisement_and_scan_response(self):
        a, b, c, d = map(device, (ADDRESS_A.upper(), ADDRESS_B, ADDRESS_C, ADDRESS_D))
        scanner = partial(FakeScanner, [
            advertisement(a, services=(ble.SERVICE.upper(),)), advertisement(a, ble.NAME, rssi=-45),
            advertisement(b, services=(ble.SERVICE,)),  # Only the cached name matches.
            advertisement(c, "XH-BLE-Lab-old", (ble.SERVICE,)),
            advertisement(d, ble.NAME, (ble.PUBLIC_ID,)),
        ])
        matches = await ble.scan(scanner, seconds=0)
        self.assertEqual(list(matches), [ADDRESS_A])
        self.assertEqual(matches[ADDRESS_A].rssi, -45)
        self.assertIs(ble.select_device(matches), a)
        self.assertIs(ble.select_device(matches, ADDRESS_A.upper()), a)
        with self.assertRaisesRegex(ble.LabError, "not connecting"):
            ble.select_device(matches, ADDRESS_B)

    async def test_ambiguous_selection_requires_explicit_matching_uuid(self):
        a, b = device(ADDRESS_A), device(ADDRESS_B)
        scanner = partial(FakeScanner, [advertisement(dev, ble.NAME, (ble.SERVICE,)) for dev in (a, b)])
        matches = await ble.scan(scanner, seconds=0)
        with self.assertRaisesRegex(ble.LabError, "choose --address"):
            ble.select_device(matches)
        self.assertIs(ble.select_device(matches, ADDRESS_B), b)

    async def test_check_does_not_construct_client_for_unadvertised_address(self):
        constructor = Mock()
        args = SimpleNamespace(command="check", address=ADDRESS_A, hold=0)
        with patch.object(ble, "scan", AsyncMock(return_value={})), patch.object(ble, "log"):
            with self.assertRaisesRegex(ble.LabError, "not connecting"):
                await ble.run(args, None, constructor)
        constructor.assert_not_called()

    async def test_check_uses_discovered_device_and_disconnects_on_error(self):
        lab = device(ADDRESS_A)
        matches = {ADDRESS_A: ble.Advertiser(lab, -50, ble.NAME, True)}
        client = SimpleNamespace(connect=AsyncMock(), disconnect=AsyncMock(), is_connected=True)
        constructor = Mock(return_value=client)
        args = SimpleNamespace(command="check", address=ADDRESS_A, hold=0)
        with (patch.object(ble, "scan", AsyncMock(return_value=matches)), patch.object(ble, "log"),
              patch.object(ble, "check_gatt", AsyncMock(side_effect=ble.LabError("test failure")))):
            with self.assertRaisesRegex(ble.LabError, "test failure"):
                await ble.run(args, None, constructor)
        self.assertIs(constructor.call_args.args[0], lab)
        client.connect.assert_awaited_once()
        client.disconnect.assert_awaited_once()


class CheckTest(unittest.IsolatedAsyncioTestCase):
    async def check(self, client, *, hold=0, emit=None):
        self.lines = []
        return await ble.check_gatt(client, disconnected=asyncio.Event(), hold=hold,
                                    emit=emit or self.lines.append, notify_seconds=0)

    async def test_reject_identity_before_any_protected_operation(self):
        client = FakeClient(identity=ble.IDENTITY + b"\x00")
        with self.assertRaisesRegex(ble.LabError, "does not exactly match"):
            await self.check(client)
        self.assertEqual(client.calls, ["identity"])

    async def test_two_sequential_writes_verify_actual_notifications_and_wrap(self):
        client = FakeClient(seq=0xffffffff)
        self.assertEqual(await self.check(client), ble.PASS)
        self.assertEqual(client.calls, ["identity", "read"] + ["subscribe", "write", "unsubscribe", "read"] * 2)
        self.assertEqual(client.writes, list(ble.COMMANDS))
        self.assertTrue(any("PASS write 1" in line and "seq=0" in line for line in self.lines))
        self.assertTrue(any("PASS write 2" in line and "seq=1" in line for line in self.lines))
        self.assertTrue(any("NOT TESTED: simultaneous connections" in line for line in self.lines))

    async def test_readback_cannot_substitute_for_a_missing_notification(self):
        client = FakeClient(omit_notification=True)
        self.assertEqual(await self.check(client), ble.FAIL)
        self.assertEqual(client.writes, list(ble.COMMANDS))  # No retry/replay.
        self.assertEqual(sum("no matching notification" in line for line in self.lines), 2)

    async def test_interleaved_write_is_inconclusive_then_next_write_can_match(self):
        client = FakeClient(coalesce_first=True)
        self.assertEqual(await self.check(client), ble.INCONCLUSIVE)
        self.assertTrue(any("NOT TESTED write 1" in line for line in self.lines))
        self.assertTrue(any("PASS write 2" in line and "seq=3" in line for line in self.lines))

    async def test_hold_receives_another_write_without_polling_or_writing(self):
        client = FakeClient()
        lines = []

        def emit(line):
            lines.append(line)
            if line.startswith("Holding"):
                client.change_state(b"\x01\x5a\x01")
                client.deliver()
                client.deliver()  # Duplicate sequence, not a second update.

        self.assertEqual(await self.check(client, hold=0.01, emit=emit), ble.PASS)
        self.assertEqual(client.writes, list(ble.COMMANDS))
        self.assertEqual(client.calls[-2:], ["subscribe", "unsubscribe"])
        self.assertEqual(sum("Hold notification" in line and "seq=3" in line for line in lines), 1)
        self.assertFalse(any("NOT TESTED: cross-central" in line for line in lines))

    async def test_quiet_hold_does_not_claim_cross_central_delivery(self):
        client = FakeClient()
        self.assertEqual(await self.check(client, hold=0.001), ble.PASS)
        self.assertTrue(any("NOT TESTED: cross-central" in line for line in self.lines))

    async def test_timeout_is_bounded(self):
        with self.assertRaisesRegex(ble.LabError, "lab operation timed out"):
            await ble.timed("lab operation", asyncio.Event().wait(), seconds=0)


if __name__ == "__main__":
    unittest.main()
