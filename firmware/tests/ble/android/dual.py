#!/usr/bin/env python3
"""Verify Android + Mac BLE notifications and LAN state on a paired unloaded board."""
import argparse
import asyncio
from contextlib import asynccontextmanager
from dataclasses import replace
import getpass
import json
import os
from pathlib import Path
import re
import stat
import sys
import time

from probe import Probe

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from xh_ble import State, VERSION_MASK, cb_uuid, connect, encode_patch


class CheckFailed(Exception):
    """Only fixed, non-sensitive diagnostics are used in the report."""


def require(condition, message):
    if not condition:
        raise CheckFailed(message)


def password(path):
    if path is None:
        return getpass.getpass("测试板管理密码：")
    info = path.lstat()
    require(stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid()
            and not info.st_mode & 0o077 and info.st_size <= 66, "管理密码文件应为当前用户的私有文件")
    raw = path.read_bytes().removesuffix(b"\n").removesuffix(b"\r")
    require(8 <= len(raw) <= 64 and b"\n" not in raw and b"\0" not in raw, "请检查管理密码文件")
    return raw.decode()


def hostname(address):
    require(re.fullmatch(r"(?i)([0-9a-f]{2}:){5}[0-9a-f]{2}", address), "请提供板端公开 BLE 地址")
    # ESP32-C3 default allocation: public BLE = station MAC + 2.
    sta = int(address.replace(":", ""), 16) - 2
    return f"xuanhui-hub-{sta & 0xffff:04x}.local"


def target(light, boot):
    output = light["output"]
    require(light["boot"] == boot and light["on"] is False and output["fixture"] is False
            and output["active"] is False and output["en"] is False, "启动标识改变或输出未确认关闭")
    return State(False, light["brightness"], light["cct_k"], light["version"])


class Check:
    def __init__(self, args, phone):
        self.args, self.phone = args, phone
        self.hostname = hostname(args.android)
        self.token = self.boot = None
        self.report = {"pass": False, "samples": [], "writes": [], "scheduled_reads": 0}

    def stage(self, name):
        self.report["stage"] = name
        print(name, flush=True)

    async def http(self, route, body=None, *, anonymous=False):
        code, data = await asyncio.to_thread(self.phone.http, self.args.ip, "/api/" + route,
                                             body, None if anonymous else self.token)
        require(code == 200, f"{route} 返回 HTTP {code}")
        return data

    async def identity(self, *, anonymous):
        view = await self.http("status", anonymous=anonymous)
        require(view["configured"] and view["project"] == "xuanhui-hub" and view["model"] == "XH-HUB-01"
                and view["hostname"] == self.hostname and view["ip"] == self.args.ip
                and not view["connecting"] and not view["recovery_ap"] and not view["error"]
                and view["authenticated"] is (not anonymous), "板端身份、网络或会话不符")
        if self.boot is None:
            self.boot = view["boot"]
        require(view["boot"] == self.boot, "启动标识改变")
        if not anonymous:
            require(view.get("ble") is True, "当前固件没有启用 BLE 控灯")

    async def sample(self, links, *, wait=False):
        deadline = time.monotonic() + 14
        while True:
            ble = await self.http("ble")
            require(ble["available"] and ble["bonds"] >= 2 and ble["remaining_s"] == 0
                    and not ble.get("pair_mode") and not ble.get("pending"),
                    "请先分别在手机与 Mac 上通过玄晖 App 完成按键配对，断开 App 连接并退出配对模式")
            if ble["connections"] == links:
                break
            require(wait and time.monotonic() < deadline, f"未确认 {links} 条 BLE 连接")
            await asyncio.sleep(0.4)
        heap = await self.http("homekit")
        metrics = {k: int(heap[k]) for k in ("free_heap", "min_heap", "largest")}
        self.report["samples"].append({"links": links, "stack_free": int(ble["stack_free"]), **metrics})

    async def readback(self):
        require(target(await self.http("light"), self.boot) == self.current, "LAN 目标不符")
        require(State.decode(await asyncio.to_thread(self.phone.read)) == self.current, "手机回读不符")

    @asynccontextmanager
    async def dual(self):
        async with connect(self.args.mac) as mac:
            require(await mac.read() == self.current, "Mac 目标不符")
            await mac.subscribe()
            await self.sample(2, wait=True)
            await self.readback()
            yield mac
            await self.readback()
            require(mac.inbox.empty() and not await asyncio.to_thread(self.phone.poll), "额外状态通知")
            await mac.unsubscribe()
            require(await mac.read() == self.current, "Mac 断开前回读不符")
        await self.sample(1, wait=True)
        await self.readback()

    async def write(self, mac, source, patch):
        # Each operation changes the target once. No retry on uncertain completion.
        expected = replace(self.current, **patch, version=(self.current.version + 1) & VERSION_MASK)
        require(not await asyncio.to_thread(self.phone.poll) and mac.inbox.empty(), "写入前已有其他通知")
        row = {"source": source, "ack": False, "mac": False, "android": False, "lan": False}
        self.report["writes"].append(row)
        if source == "android":
            await asyncio.to_thread(self.phone.write, encode_patch(**patch))
        elif source == "mac":
            await mac.write(**patch)
        else:
            require(target(await self.http("light", patch), self.boot) == expected, "LAN 写应答不符")
        row["ack"] = True
        require(await mac.wait_notification() == expected, "Mac 通知不符")
        row["mac"] = True
        async with asyncio.timeout(8):
            while not (incoming := await asyncio.to_thread(self.phone.poll)):
                await asyncio.sleep(0.1)
        require([State.decode(value) for value in incoming] == [expected], "手机通知不符")
        row["android"] = True
        require(target(await self.http("light"), self.boot) == expected, "LAN 回读不符")
        row["lan"] = True
        self.current = expected
        print(f"{source} 写入、双端通知与 LAN 回读通过", flush=True)

    async def exercise(self):
        await self.sample(0, wait=True)
        view = await self.http("light")
        self.current = initial = target(view, self.boot)
        low, high = view["power"]["min_pct"], view["power"]["max_pct"]
        require(low <= initial.brightness <= high and low < high, "需要可调亮度区间")
        pct = initial.brightness + (1 if initial.brightness < high else -1)
        step = 1 if initial.cct_k < 4999 else -1
        commands = [
            ("android", {"brightness": pct}),
            ("mac", {"cct_k": initial.cct_k + step}),
            ("lan", {"brightness": initial.brightness}),
            ("android", {"cct_k": initial.cct_k + 2 * step}),
            ("lan", {"brightness": pct}),
        ]
        self.stage("恢复手机单链并订阅")
        android = await asyncio.to_thread(self.phone.open, self.args.android)
        try:
            require(State.decode(android) == initial, "手机初始状态不符")
            await self.sample(1, wait=True)
            self.stage("双端订阅、交替写入与 Wi-Fi 共存")
            async with self.dual() as mac:
                start = time.monotonic()
                count = max(len(commands), (self.args.seconds + 29) // 30)
                for index in range(count):
                    await asyncio.sleep(max(0, start + index * self.args.seconds / count - time.monotonic()))
                    await self.identity(anonymous=True)
                    self.report["scheduled_reads"] += 1
                    await self.sample(2)
                    for n, (source, patch) in enumerate(commands):
                        if n * count // len(commands) == index:
                            await self.write(mac, source, patch)
                await asyncio.sleep(max(0, start + self.args.seconds - time.monotonic()))
                self.report["coexist_s"] = round(time.monotonic() - start, 3)
            self.stage("保持手机连接，Mac 重连并恢复原亮度和色温")
            async with self.dual() as mac:
                await self.write(mac, "mac", {"brightness": initial.brightness, "cct_k": initial.cct_k})
                self.report["restored"] = True
        finally:
            await asyncio.to_thread(self.phone.close)
        self.stage("检查双端退出与同次启动")
        await self.sample(0, wait=True)
        await self.identity(anonymous=False)
        require(target(await self.http("light"), self.boot) == self.current, "末次状态不符")

    async def run(self):
        self.stage("核对 LAN 身份并登录")
        await self.identity(anonymous=True)
        login = await self.http("login", {"password": password(self.args.admin_file)})
        self.token = login["token"]
        try:
            await self.identity(anonymous=False)
            await self.exercise()
        finally:
            await self.http("logout", {})
        self.report["pass"] = True
        self.stage("双连接验收通过")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--android", required=True, help="已绑定手机的目标板公开 BLE 地址")
    parser.add_argument("--mac", required=True, type=cb_uuid, help="已绑定 Mac 上同板的 CoreBluetooth UUID")
    parser.add_argument("--ip", required=True, help="手机 Wi-Fi 可直达的目标板 IPv4")
    parser.add_argument("--admin-file", type=Path, help="私有的 UTF-8 单行测试板管理密码文件")
    parser.add_argument("--seconds", type=int, default=0, help="双链共存窗口，默认连续执行")
    parser.add_argument("--output", type=Path, help="写入新的脱敏结果 JSON")
    args = parser.parse_args()
    if args.seconds < 0:
        parser.error("--seconds 不能为负数")
    with Probe() as phone:
        check = Check(args, phone)
        output = args.output.open("x", encoding="utf-8") if args.output else None
        try:
            asyncio.run(check.run())
        except Exception as exc:
            failure = str(exc) if isinstance(exc, CheckFailed) else type(exc).__name__
            if isinstance(exc, RuntimeError) and re.fullmatch("[a-z_0-9]{1,64}", str(exc)):
                failure = str(exc)
            check.report["failure"] = failure
            print(f"验收未通过，{failure}。请核对目标状态和连接，未重发写入。", file=sys.stderr)
        finally:
            if output:
                with output:
                    json.dump(check.report, output, ensure_ascii=False, indent=2)
        return 0 if check.report["pass"] else 1


if __name__ == "__main__":
    sys.exit(main())
