#!/usr/bin/env python3
"""Control only the local UART of an XH_APP_TEST fixture. No network or BLE credentials."""

import argparse
import json
import re
import sys
import time

import serial
from serial.tools import list_ports

HELP = """status                         状态、供电、目标值和输出
pair                           长按 SW1 3.6 秒，开启配对窗口
accept / reject                有申请时点按 SW2 中键或左键
stop                           短按 SW1，关灯或退出配对
confirm                        仅确认已申请的开发者模式
key left|middle|right 毫秒      SW2，80–8000 毫秒，松开后间隔至少 250 毫秒
pd 5|9|12|15|20|low            切换供电档，默认 15 V 3 A，low 为 12 V 1.5 A
pd none|bad|over|io            无 PD、坏帧、超流、读失败
smoke                          关灯时逐档核对供电，已配置功率时测试开关并关灯
fault / restart                注入输出回读故障 / 故障锁定后按 SW1 重启
reset 12位设备ID               关灯并退出配对后模拟 SW1 长按，清空本板设置及绑定
watch                          连续读状态，Ctrl+C 返回
quit                           退出串口会话"""

# Values from the virtual PDOs and the actual lamp policy (10% headroom,
# at least 12 V). These are predictions, never electrical measurements.
PROFILES = {
    "5": ("inferred", 5000, 1000, 0), "9": ("inferred", 9000, 2000, 0),
    "12": ("inferred", 12000, 2500, 27000), "15": ("inferred", 15000, 3000, 40500),
    "20": ("inferred", 20000, 3000, 54000), "low": ("inferred", 12000, 1500, 16200),
    "none": ("no_pd", 0, 0, 0), "bad": ("bad_caps", 0, 1000, 0),
    "io": ("i2c_error", 0, 0, 0), "over": ("over_limit", 15000, 3500, 0),
}


def find_port():
    ports = [p.device for p in list_ports.comports() if (p.vid, p.pid) == (0x1A86, 0x7523)]
    if len(ports) != 1:
        raise RuntimeError("请用 --port 指定唯一的 CH340 端口。")
    return ports[0]


class Fixture:
    def __init__(self, port=None, device=None):
        self.port = serial.Serial(port=None, baudrate=115200, timeout=.25, write_timeout=1)
        self.port.port = port or find_port()
        self.port.dtr = self.port.rts = False
        self.port.open()
        try:
            self.port.reset_input_buffer()
            self.device = device
            self.info = self.status(timeout=6)
            self.device = self.info["id"]
        except BaseException:
            self.close()
            raise

    def close(self):
        self.port.close()

    def send(self, command, timeout=2):
        if not re.fullmatch(r"[a-z0-9 ]{1,59}", command):
            raise ValueError("命令只能包含小写字母、数字和空格。")
        # Only the read-only query may be repeated after a lost reply.
        deadline = time.monotonic() + timeout
        retry = 0
        while time.monotonic() < deadline:
            now = time.monotonic()
            if now >= retry:
                self.port.write(("\nXHT " + command + "\n").encode("ascii"))
                retry = now + .75 if command == "status" else deadline
            data = self.port.read_until(b"\n", 1536)
            if not data.startswith(b"XHT "):
                continue
            try:
                reply = json.loads(data[4:])
            except (ValueError, UnicodeError):
                continue
            if isinstance(reply, dict) and ("result" in reply) != (command == "status"):
                return reply
        raise RuntimeError("测试板未应答。请核对端口、固件和启动状态，写命令不会自动重发。")

    def status(self, timeout=2):
        data = self.send("status", timeout)
        if not (isinstance(data.get("version"), str) and isinstance(data.get("id"), str)
                and re.fullmatch(r"\d+\.\d+\.\d+-app-test-[abr]", data["version"])
                and re.fullmatch(r"[0-9a-f]{12}", data["id"])
                and (not self.device or self.device == data["id"])):
            raise RuntimeError("串口未返回预期的 App 测试板身份。")
        return data

    def wait_for(self, predicate, label, timeout=7):
        deadline = time.monotonic() + timeout
        while True:
            state = self.status()
            if predicate(state):
                return state
            if time.monotonic() >= deadline:
                raise RuntimeError(f"等待{label}超时，请用 status 核对当前状态。")
            time.sleep(.15)

    def command(self, command):
        if command == "status":
            return self.status()
        if command == "smoke":
            return self.smoke()
        # Some CH340 adapters reset the C3 on open, even with DTR/RTS low.
        # Observe the power-on guard before sending a single key edge.
        if command.split(" ", 1)[0] in ("pair", "stop", "key", "restart", "reset"):
            self.wait_for(lambda s: s["ms"] >= 3100, "按键启动保护结束")
        reply = self.send(command)
        if reply["result"] not in ("selected", "pressed", "injected"):
            raise RuntimeError("命令未执行，" + str(reply["result"]))
        return reply

    def smoke(self):
        def off(s):
            return (not s["on"] and s["output"] == "idle" and s["read_ok"]
                    and not any(s[k] for k in ("en", "warm", "cool", "read_warm", "read_cool")))

        def idle(s):
            if (s["pair"] != "idle" or s["confirm"] or s["updating"] or not s["valid"]
                    or s["busy"] or not off(s)):
                raise RuntimeError("自检需要已确认启动、关灯且没有配对、按键、升级或待确认申请。")

        def check(profile):
            self.command("pd " + profile)
            return self.wait_for(lambda s: s["profile"] == profile and off(s) and
                                 (s["pd"], s["mv"], s["ma"], s["budget_mw"]) == PROFILES[profile],
                                 "供电档 " + profile)

        initial = self.wait_for(lambda s: s["ms"] >= 3100, "启动稳定")
        if not {"read_ok", "updating"} <= initial.keys() or initial["profile"] not in PROFILES:
            raise RuntimeError("请先更新至支持输出回读的 App 测试固件。")
        idle(initial)
        original = initial["profile"]
        switched = False
        try:
            for profile in PROFILES:
                idle(self.status())
                check(profile)
            # Maximum supply makes this independent of the starting profile.
            state = check("20")
            idle(state)
            if state["full_mw"]:
                self.wait_for(lambda s: s["ready"], "允许开灯")
                try:
                    self.command("key middle 160")
                    state = self.wait_for(lambda s: s["on"] and s["output"] == "running"
                                          and s["en"] and s["read_ok"] and s["applied"]
                                          and 0 < s["read_warm"] + s["read_cool"] <= s["pwm_cap"],
                                          "虚拟输出稳定")
                    switched = True
                finally:
                    if self.wait_for(lambda s: not s["busy"], "松键")["on"]:
                        self.command("stop")
                    self.wait_for(lambda s: not s["busy"] and off(s), "关灯")
        finally:
            check(original)
        return {"result": "passed", "id": initial["id"], "profiles": len(PROFILES),
                "switch": "passed" if switched else "skipped_unconfigured", "restored": original}


def display(data):
    print(json.dumps(data, ensure_ascii=False, separators=(",", ":")), flush=True)


def interactive(board):
    print(HELP)
    display(board.info)
    while True:
        try:
            cmd = input("XHT> ").strip()
            if cmd in ("quit", "exit"):
                return
            if cmd in ("help", "?"):
                print(HELP)
            elif cmd == "watch":
                while True:
                    display(board.status())
                    time.sleep(.5)
            elif cmd:
                display(board.command(cmd))
        except (ValueError, RuntimeError) as error:
            print(error, file=sys.stderr)
        except KeyboardInterrupt:
            print()
        except EOFError:
            return


def main():
    parser = argparse.ArgumentParser(description=__doc__, epilog=HELP,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--port", help="默认查找唯一的 1a86:7523 CH340")
    parser.add_argument("--id", help="校验设备 ID，避免选错串口")
    parser.add_argument("command", nargs="*", help="不指定则进入交互模式")
    args = parser.parse_args()
    board = Fixture(args.port, args.id)
    try:
        if args.command:
            display(board.info if args.command == ["status"] else board.command(" ".join(args.command)))
        else:
            interactive(board)
    finally:
        board.close()


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError) as error:
        sys.exit(str(error))
