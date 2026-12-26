"""Protocol and CLI tests, without Bleak, radio access or a physical lamp."""

import argparse
import asyncio
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import AsyncMock, Mock, patch

import xh_ble as ble


ADDRESS = "cafebabe-1234-4321-8134-000000000001"
OTHER = "cafebabe-1234-4321-8134-000000000002"
INITIAL = ble.State(False, 50, 4000, 1)


class ProtocolTest(unittest.TestCase):
    def test_sparse_and_complete_patch(self):
        self.assertEqual(ble.encode_patch(on=False), bytes.fromhex("00000000"))
        self.assertEqual(ble.encode_patch(brightness=100), bytes.fromhex("ff640000"))
        self.assertEqual(ble.encode_patch(cct_k=2700), bytes.fromhex("ff008c0a"))
        self.assertEqual(ble.encode_patch(on=1, brightness=1, cct_k=5000), bytes.fromhex("01018813"))

    def test_reject_empty_or_invalid_patch(self):
        for fields in ({}, {"on": -1}, {"on": 255}, {"on": 1.0}, {"brightness": True},
                       {"brightness": 0}, {"brightness": 101}, {"cct_k": 2699}, {"cct_k": 5001}):
            with self.subTest(fields=fields), self.assertRaises(ValueError):
                ble.encode_patch(**fields)

    def test_state_and_version_wrap(self):
        self.assertEqual(ble.State.decode(bytes.fromhex("016488130807060504030201")),
                         ble.State(True, 100, 5000, 0x0102030405060708))
        self.assertTrue(ble.newer(0, ble.VERSION_MASK))
        self.assertFalse(ble.newer(ble.VERSION_MASK, 0))
        self.assertFalse(ble.newer(1, 1))

    def test_reject_malformed_state(self):
        for bad in (b"", bytes(11), bytes(13), bytes(12), *(bytes.fromhex(header) + bytes(8)
                    for header in ("02328c0a", "00008c0a", "00658c0a", "01328b0a", "01328913"))):
            with self.subTest(bad=bad), self.assertRaises(ble.ProbeError):
                ble.State.decode(bad)


class FakeClient:
    def __init__(self):
        self.services = SimpleNamespace(get_service={ble.SERVICE: self}.get)
        self.chars = {uuid: uuid for uuid in (ble.PUBLIC_ID, ble.CONTROL, ble.STATE, ble.PAIRING)}
        self.get_characteristic = self.chars.get
        self.identity = ble.IDENTITY
        self.bond_status = [b"\x04"]
        self.reads = []
        self.is_connected = False
        self.callback = None
        self.state = INITIAL
        self.writes = []
        self.skip_notify = self.interleave = self.lost_ack = False

    async def connect(self):
        self.is_connected = True

    async def disconnect(self):
        self.is_connected = False

    def packet(self):
        s = self.state
        return ble.STATE_FORMAT.pack(s.on, s.brightness, s.cct_k, s.version)

    async def read_gatt_char(self, char, *, use_cached):
        assert not use_cached and self.callback is None
        self.reads.append(char)
        if char == ble.PUBLIC_ID:
            return self.identity
        if char == ble.PAIRING:
            return self.bond_status.pop(0) if len(self.bond_status) > 1 else self.bond_status[0]
        assert char == ble.STATE
        return self.packet()

    async def start_notify(self, char, callback):
        assert char == ble.STATE and self.callback is None
        self.callback = callback

    async def stop_notify(self, char):
        assert char == ble.STATE and self.callback is not None
        self.callback = None

    async def write_gatt_char(self, char, data, *, response):
        assert char == ble.CONTROL and response
        self.writes.append(data)
        self.callback(ble.STATE, self.packet())  # Old notification in flight.
        if data[1] != self.state.brightness:
            self.state = ble.State(False, data[1], 4000, (self.state.version + 1) & ble.VERSION_MASK)
            if self.interleave:
                self.state = ble.State(True, 72, 3500, self.state.version + 1)
            if not self.skip_notify:
                self.callback(ble.STATE, self.packet())  # Can precede ATT write response.
        if self.lost_ack:
            raise TimeoutError


class ProbeTest(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.client = FakeClient()
        self.construct = Mock(return_value=self.client)
        self.device = SimpleNamespace(address=ADDRESS.upper())
        self.discover = AsyncMock(return_value={
            ADDRESS: (self.device, SimpleNamespace(local_name="玄晖", service_uuids=[ble.SERVICE.upper()])),
            OTHER: (SimpleNamespace(address=OTHER),
                    SimpleNamespace(local_name="玄晖", service_uuids=[ble.SERVICE.replace("0101", "0001")])),
        })
        self.enterContext(patch.dict(sys.modules, bleak=SimpleNamespace(
            BleakScanner=SimpleNamespace(discover=self.discover), BleakClient=self.construct)))
        self.log = self.enterContext(patch.object(ble, "log"))
        self.enterContext(patch.object(ble.asyncio, "sleep", new_callable=AsyncMock))

    async def test_service_and_explicit_address_required(self):
        self.assertEqual(await ble.scan(), {ADDRESS: "玄晖"})
        self.discover.assert_awaited_once_with(timeout=5, return_adv=True, service_uuids=[ble.SERVICE])
        for address, error in ((OTHER, ble.ProbeError), ("AA:BB:CC:DD:EE:FF", ValueError)):
            with self.assertRaises(error):
                async with ble.connect(address):
                    self.fail()
        self.construct.assert_not_called()

    async def test_reject_unknown_identity_and_missing_characteristic(self):
        self.client.identity = ble.IDENTITY + b"\x00"
        with self.assertRaisesRegex(ble.ProbeError, "协议版本"):
            async with ble.connect(ADDRESS):
                self.fail()
        self.assertFalse(self.client.is_connected)
        del self.client.chars[ble.CONTROL]
        with self.assertRaisesRegex(ble.ProbeError, "特征"):
            async with ble.connect(ADDRESS):
                self.fail()
        self.assertFalse(self.client.is_connected)

    async def test_read_only_default(self):
        args = argparse.Namespace(command="check", address=ADDRESS, on=None, brightness=None,
                                  cct_k=None, hold=0)
        self.assertEqual(await ble.run(args), ble.PASS)
        self.assertIs(self.construct.call_args.args[0], self.device)
        self.assertFalse(self.client.is_connected)
        self.assertFalse(self.client.writes)

    async def test_bond_restoration_before_protected_read(self):
        self.client.bond_status = [b"\x06", b"\x04"]
        async with ble.connect(ADDRESS) as lamp:
            self.assertEqual(await lamp.read(), INITIAL)
        self.assertEqual(self.client.reads, [ble.PUBLIC_ID, ble.PAIRING, ble.PAIRING, ble.STATE])
        self.assertFalse(self.client.writes)

    async def test_never_request_or_approve_pairing(self):
        for status in (b"", b"\x04\x00", b"\x00", b"\x01", b"\x02", b"\x03", b"\x05", b"\x06", b"\xff"):
            self.client.bond_status = [status]
            with self.subTest(status=status), self.assertRaises(ble.ProbeError):
                async with ble.connect(ADDRESS):
                    self.fail()
            self.assertFalse(self.client.is_connected)
            self.assertNotIn(ble.STATE, self.client.reads)
            self.assertFalse(self.client.writes)

    async def test_old_firmware_uses_existing_bond_and_warns(self):
        del self.client.chars[ble.PAIRING]
        async with ble.connect(ADDRESS) as lamp:
            self.assertEqual(await lamp.read(), INITIAL)
        self.assertEqual(self.client.reads, [ble.PUBLIC_ID, ble.STATE])
        self.assertIn("旧版固件", self.log.call_args.args[0])
        self.assertFalse(self.client.writes)

    async def test_first_read_timeout_stops_before_control(self):
        args = argparse.Namespace(command="check", address=ADDRESS, on=None, brightness=37,
                                  cct_k=None, hold=0)
        self.client.read_gatt_char = AsyncMock(side_effect=[ble.IDENTITY, b"\x04", TimeoutError()])
        with self.assertRaises(TimeoutError):
            await ble.run(args)
        self.assertEqual(self.client.read_gatt_char.await_count, 3)
        self.assertFalse(self.client.writes)
        self.assertFalse(self.client.is_connected)

    async def test_final_read_timeout_does_not_retry_write(self):
        args = argparse.Namespace(command="check", address=ADDRESS, on=None, brightness=37,
                                  cct_k=None, hold=0)
        self.client.read_gatt_char = AsyncMock(
            side_effect=[ble.IDENTITY, b"\x04", self.client.packet(), TimeoutError()])
        with self.assertRaises(TimeoutError):
            await ble.run(args)
        self.assertEqual(self.client.read_gatt_char.await_count, 4)
        self.assertEqual(self.client.writes, [bytes.fromhex("ff250000")])
        self.assertFalse(self.client.is_connected)

    async def verify(self, brightness=37):
        async with ble.connect(ADDRESS.upper()) as lamp:
            return await ble.verify_write(lamp, await lamp.read(), {"brightness": brightness}, timeout=0.02)

    async def test_notification_and_readback_match_across_wrap(self):
        self.client.state = ble.State(False, 50, 4000, ble.VERSION_MASK)
        self.assertEqual(await self.verify(), ble.PASS)
        self.assertEqual(self.client.state, ble.State(False, 37, 4000, 0))
        self.assertEqual(self.client.writes, [bytes.fromhex("ff250000")])

    async def test_no_op_does_not_require_notification(self):
        self.assertEqual(await self.verify(50), ble.PASS)
        self.assertEqual(self.client.state, INITIAL)

    async def test_do_not_substitute_readback_or_replay(self):
        self.client.skip_notify = True
        with self.assertRaisesRegex(ble.ProbeError, "实收通知"):
            await self.verify()
        self.assertEqual(len(self.client.writes), 1)
        self.assertIsNone(self.client.callback)

    async def test_lost_write_response_does_not_trigger_retry(self):
        self.client.lost_ack = True
        with self.assertRaises(TimeoutError):
            await self.verify()
        self.assertEqual(len(self.client.writes), 1)
        self.assertFalse(self.client.is_connected)

    async def test_interleaving_is_inconclusive(self):
        self.client.interleave = True
        self.assertEqual(await self.verify(), ble.INCONCLUSIVE)
        self.assertEqual(len(self.client.writes), 1)

    async def test_other_controller_notification_without_read(self):
        async with ble.connect(ADDRESS) as lamp:
            await lamp.subscribe()
            with self.assertRaisesRegex(ble.ProbeError, "结束订阅"):
                await lamp.read()
            with self.assertRaises(TimeoutError):
                await lamp.wait_notification(timeout=0)
            self.client.callback(ble.STATE, self.client.packet())
            self.assertEqual(await lamp.wait_notification(), INITIAL)
            await lamp.unsubscribe()
            await lamp.subscribe()
            with self.assertRaises(TimeoutError):
                await lamp.wait_notification(timeout=0)
        self.assertFalse(self.client.writes)

    async def test_hold_processes_external_notification(self):
        async with ble.connect(ADDRESS) as lamp:
            def deliver():
                self.client.callback(ble.STATE, self.client.packet())
            asyncio.get_running_loop().call_soon(deliver)
            await ble.hold(lamp, 0.02)
        self.log.assert_any_call(f"通知 {INITIAL}")
        self.assertFalse(self.client.writes)
        self.assertIsNone(self.client.callback)

    async def test_malformed_and_overflowing_notifications_are_reported(self):
        async with ble.connect(ADDRESS) as lamp:
            await lamp.subscribe()
            self.client.callback(ble.STATE, b"")
            with self.assertRaisesRegex(ble.ProbeError, "长度"):
                await lamp.wait_notification()
            for _ in range(65):
                self.client.callback(ble.STATE, self.client.packet())
            with self.assertRaisesRegex(ble.ProbeError, "积压"):
                await lamp.wait_notification()

    async def test_hold_reports_disconnect(self):
        async with ble.connect(ADDRESS) as lamp:
            self.client.is_connected = False
            with self.assertRaisesRegex(ble.ProbeError, "断开"):
                await ble.hold(lamp, 1)


if __name__ == "__main__":
    unittest.main()
