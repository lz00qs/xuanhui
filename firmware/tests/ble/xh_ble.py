#!/usr/bin/env python3
"""检查已绑定的玄晖灯具。请先在这台 Mac 上使用玄晖 App 完成按键配对，并断开 App 连接。"""

from __future__ import annotations

import argparse
import asyncio
from contextlib import asynccontextmanager
from dataclasses import dataclass, replace
import math
import struct
import sys
from uuid import UUID


SERVICE, PUBLIC_ID, CONTROL, STATE = (
    f"45e701{i:02x}-a18b-4c70-b0c3-719a2211550f" for i in range(1, 5)
)
PAIRING = "45e70109-a18b-4c70-b0c3-719a2211550f"
IDENTITY = b"XH-HUB-01/1"
STATE_FORMAT = struct.Struct("<BBHQ")
VERSION_MASK = (1 << 64) - 1
PASS, FAIL, INCONCLUSIVE = 0, 1, 3


class ProbeError(Exception):
    pass


@dataclass(frozen=True)
class State:
    on: bool
    brightness: int
    cct_k: int
    version: int

    @classmethod
    def decode(cls, data: bytes) -> State:
        if len(data) != STATE_FORMAT.size:
            raise ProbeError("状态长度不是 12 字节")
        on, brightness, cct_k, version = STATE_FORMAT.unpack(data)
        if on > 1 or not 1 <= brightness <= 100 or not 2700 <= cct_k <= 5000:
            raise ProbeError("状态字段越界")
        return cls(bool(on), brightness, cct_k, version)


def encode_patch(*, on=None, brightness=None, cct_k=None) -> bytes:
    if on is None and brightness is None and cct_k is None:
        raise ValueError("至少指定一项控制参数")
    if on is not None and (type(on) not in (bool, int) or on not in (0, 1)):
        raise ValueError("开关只允许 0 或 1")
    if brightness is not None and (type(brightness) is not int or not 1 <= brightness <= 100):
        raise ValueError("亮度须为 1–100 的整数")
    if cct_k is not None and (type(cct_k) is not int or not 2700 <= cct_k <= 5000):
        raise ValueError("色温须为 2700–5000 K 的整数")
    return struct.pack("<BBH", 255 if on is None else on, brightness or 0, cct_k or 0)


def cb_uuid(text: str) -> str:
    value = str(UUID(text))
    if text.lower() != value:
        raise ValueError("请使用 scan 列出的完整 CoreBluetooth UUID")
    return value


def newer(version: int, reference: int) -> bool:
    return 0 < ((version - reference) & VERSION_MASK) < (1 << 63)


async def _discover(timeout):
    from bleak import BleakScanner

    async with asyncio.timeout(timeout + 10):
        found = await BleakScanner.discover(timeout=timeout, return_adv=True, service_uuids=[SERVICE])
    return {cb_uuid(device.address): (device, ad.local_name or "")
            for device, ad in found.values()
            if any(service.lower() == SERVICE for service in ad.service_uuids)}


async def scan(timeout=5) -> dict[str, str]:
    return {address: name for address, (_, name) in (await _discover(timeout)).items()}


class Lamp:
    def __init__(self, client):
        self.client = client
        service = client.services.get_service(SERVICE)
        if service is None:
            raise ProbeError("缺少玄晖控灯服务")
        self.identity, self.control, self.state = (
            service.get_characteristic(uuid) for uuid in (PUBLIC_ID, CONTROL, STATE)
        )
        if any(item is None for item in (self.identity, self.control, self.state)):
            raise ProbeError("控灯服务的特征不完整")
        self.pairing = service.get_characteristic(PAIRING)
        self.inbox = None

    async def check_bond(self):
        # CoreBluetooth does not expose a bond query. Never write 09 or
        # touch a protected characteristic while pairing is pending.
        if self.pairing is None:
            log("未发现 09，按旧版固件读取已绑定设备。若系统提示新配对，请取消并核对设备。")
            return
        for _ in range(30):
            status = await self.client.read_gatt_char(self.pairing, use_cached=False)
            if status == b"\x04":
                return
            if status != b"\x06":
                raise ProbeError("连接未受信任，请先在这台 Mac 上通过玄晖 App 完成按键配对，再断开 App 连接")
            await asyncio.sleep(0.5)
        raise ProbeError("已绑定连接未能恢复加密，请核对设备和系统绑定状态")

    async def read(self) -> State:
        # CoreBluetooth uses the same callback for reads and notifications.
        if self.inbox is not None:
            raise ProbeError("请先结束订阅再读取状态")
        async with asyncio.timeout(25):
            return State.decode(await self.client.read_gatt_char(self.state, use_cached=False))

    async def write(self, *, on=None, brightness=None, cct_k=None):
        command = encode_patch(on=on, brightness=brightness, cct_k=cct_k)
        async with asyncio.timeout(10):
            await self.client.write_gatt_char(self.control, command, response=True)

    async def subscribe(self):
        if self.inbox is not None:
            raise ProbeError("请勿重复订阅")
        inbox = asyncio.Queue(maxsize=64)

        def receive(_sender, data):
            if inbox.full():
                while not inbox.empty():
                    inbox.get_nowait()
                inbox.put_nowait(None)
            inbox.put_nowait(bytes(data))

        async with asyncio.timeout(10):
            await self.client.start_notify(self.state, receive)
        self.inbox = inbox

    async def unsubscribe(self):
        if self.inbox is not None:
            async with asyncio.timeout(10):
                await self.client.stop_notify(self.state)
            self.inbox = None

    async def wait_notification(self, timeout=8) -> State:
        if self.inbox is None:
            raise ProbeError("请先订阅状态")
        async with asyncio.timeout(timeout):
            data = await self.inbox.get()
        if data is None:
            raise ProbeError("通知积压，部分数据已丢失")
        return State.decode(data)


@asynccontextmanager
async def connect(address: str, *, scan_timeout=5):
    """Select only a fresh service advertisement for the specified macOS UUID."""
    from bleak import BleakClient

    address = cb_uuid(address)
    found = await _discover(scan_timeout)
    if address not in found:
        raise ProbeError("指定设备未广播控灯服务，请核对系统绑定、蓝牙开关和空闲连接数")
    client = BleakClient(found[address][0], services=[SERVICE], timeout=15)
    try:
        async with asyncio.timeout(30):
            await client.connect()
            # Cached CoreBluetooth discovery can finish before the peripheral
            # has received CONNECT and restored encryption on a bonded link.
            await asyncio.sleep(1.0)
            lamp = Lamp(client)
            if await client.read_gatt_char(lamp.identity, use_cached=False) != IDENTITY:
                raise ProbeError("设备型号或协议版本不匹配")
            await lamp.check_bond()
        yield lamp
    finally:
        if client.is_connected:
            async with asyncio.timeout(8):
                await client.disconnect()


def log(message):
    print(message, flush=True)


async def verify_write(lamp, before, patch, *, timeout=8):
    """Require a real notification for a changed target and check a separate read."""
    desired = replace(before, **patch)
    changed = desired != before
    if changed:
        desired = replace(desired, version=(before.version + 1) & VERSION_MASK)
    await lamp.subscribe()
    try:
        await lamp.write(**patch)
        seen = False
        if changed:
            try:
                async with asyncio.timeout(timeout):
                    while True:
                        update = await lamp.wait_notification(timeout)
                        log(f"通知 {update}")
                        if update == desired:
                            seen = True
                            break
                        if newer(update.version, before.version):
                            break
            except TimeoutError:
                pass
    finally:
        await lamp.unsubscribe()
    after = await lamp.read()
    log(f"回读 {after}")
    if after != desired:
        if newer(after.version, desired.version):
            log("目标版本已被其他更新推进，无法独立确认本次写入")
            return INCONCLUSIVE
        raise ProbeError(f"目标与请求不符，请检查亮度上下限。期望 {desired}")
    if changed and not seen:
        raise ProbeError("回读正确，但缺少对应的实收通知")
    if not changed:
        log("目标未变，仅核对写应答和回读")
    return PASS


async def hold(lamp, seconds):
    await lamp.subscribe()
    log(f"已订阅 {seconds:g} 秒，可从另一台客户端操作")
    end = asyncio.get_running_loop().time() + seconds
    try:
        while True:
            if not lamp.client.is_connected:
                raise ProbeError("订阅期间断开连接")
            remaining = end - asyncio.get_running_loop().time()
            if remaining <= 0:
                break
            try:
                log(f"通知 {await lamp.wait_notification(min(1, remaining))}")
            except TimeoutError:
                continue
    finally:
        if lamp.client.is_connected:
            await lamp.unsubscribe()


async def run(args):
    if args.command == "scan":
        devices = await scan()
        for address, name in sorted(devices.items()):
            log(f"{address}  {name}")
        if not devices:
            log("未发现广播控灯服务的设备")
        return PASS

    patch = {key: value for key in ("on", "brightness", "cct_k")
             if (value := getattr(args, key)) is not None}
    if patch:
        encode_patch(**patch)  # Reject invalid input before connecting.
    async with connect(args.address) as lamp:
        before = await lamp.read()
        log(f"当前 {before}")
        result = await verify_write(lamp, before, patch) if patch else PASS
        if args.hold:
            await hold(lamp, args.hold)
        return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("scan", help="列出正在广播的控灯服务")
    check = commands.add_parser("check", help="仅检查已绑定设备，默认只读，指定控制参数时写入一次")
    check.add_argument("--address", type=cb_uuid, required=True, metavar="UUID")
    check.add_argument("--on", type=int, choices=(0, 1))
    check.add_argument("--brightness", type=int, metavar="1–100")
    check.add_argument("--cct-k", type=int, metavar="2700–5000")
    check.add_argument("--hold", type=float, default=0, metavar="SECONDS")
    args = parser.parse_args(argv)
    if args.command == "check" and (not math.isfinite(args.hold) or args.hold < 0):
        parser.error("--hold 须为非负有限秒数")
    if sys.platform != "darwin":
        parser.error("本工具只支持 macOS CoreBluetooth")
    try:
        from bleak.exc import BleakError
    except ImportError:
        parser.error("需要安装 bleak==3.0.2")
    try:
        return asyncio.run(run(args))
    except KeyboardInterrupt:
        return 130
    except TimeoutError:
        print("操作超时，未重发写入", file=sys.stderr)
    except (ProbeError, ValueError, BleakError, OSError) as exc:
        print(f"检查失败，未重发写入。{exc}", file=sys.stderr)
    return FAIL


if __name__ == "__main__":
    sys.exit(main())
