#!/usr/bin/python3
"""Operate one fixed local-button test on the bound 8S Hub, or read it without arming."""
import argparse
import hashlib
import http.client
import ipaddress
import json
from pathlib import Path
import sys
import time

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
import ota


def require(ok, reason):
    if not ok:
        raise RuntimeError(reason)


def summary(data):
    power, bench = data["power"], data["bench"]
    print(f'boot={data["boot"]} PD={data["state"]} request_mV={data["requested_mv"]} '
          f'available_mA={data["available_ma"]} writes={data["writes"]} errors={data["io_errors"]} '
          f'EN={power["en"]} PWM={power["warm_count"]}/{power["cool_count"]} '
          f'age_ms={power["age_ms"]} memory={json.dumps(data["memory"], separators=(",", ":"))} '
          f'sw1={json.dumps(data["sw1"], separators=(",", ":"))} '
          f'sw2={json.dumps(data["sw2"], separators=(",", ":"))} '
          f'light={json.dumps(data["light"], separators=(",", ":"))} '
          f'bench={json.dumps(bench, separators=(",", ":"))}', flush=True)


def require_idle(data):
    p, b = data["power"], data["bench"]
    light = data["light"]
    require(light["selftest"] and not light["target_on"] and 1 <= light["target_pct"] <= 100
            and 2700 <= light["target_k"] <= 5000 and not light["level_pct"] and not light["fading"]
            and not light["raw_warm"] and not light["raw_cool"], "灯光自检或默认状态异常")
    require(b["state"] == "idle" and p["state"] == "idle" and not b["arm_left_ms"] and
            p["age_ms"] < 80 and p["en"] is False and data["load_enabled"] is False and
            not p["calibrated"] and not p["requested_on"] and p["selftest"]["passed"] and
            all(p[key] == 0 for key in ("warm_count", "cool_count", "commanded_warm",
                "commanded_cool", "led_budget_mw", "input_budget_mw")), "未通过禁灯待机检查")


def run(args):
    device = json.loads(ota.DEVICE.read_text())
    ip = str(ipaddress.IPv4Address(device["ip"]))
    first = ota.api(ip, "status")
    require(first["ip"] == ip and ota.mac_at(ip) == device["mac"], "绑定设备不符，未登录")
    require(first["version"] == "load-bench-7" and first["valid"], "运行镜像不是已确认的测试版")
    if args.mode != "stop":
        image = ota.LOAD_IMAGE.read_bytes()
        require(first["image"] == image[176:208].hex() and hashlib.sha256(image[:-32]).digest()
                == image[-32:], "镜像哈希或校验值不符")
    if args.mode == "check":
        for endpoint, body in (("pd", None), ("bench", b"{}")):
            conn = http.client.HTTPConnection(ip, timeout=5)
            try:
                conn.request("GET" if body is None else "POST", "/api/" + endpoint, body,
                             {"X-Hub-Request": "1", "Content-Type": "application/json"})
                require(conn.getresponse().status == 401, "未拒绝匿名请求")
            finally:
                conn.close()
        print(f'slot={first["slot"]} image={first["image"][:12]} valid=true anonymous=401')
    password = ota.keychain(device["mac"], False)
    token = ota.api(ip, "login", {"password": password}, timeout=15)["token"]
    try:
        def read():
            state = ota.api(ip, "pd", token=token)
            require(state["boot"] == first["boot"], "设备重启，请重新检查")
            return state

        if args.mode in ("status", "check"):
            for i in range(args.samples):
                if i:
                    time.sleep(1)
                state = read()
                summary(state)
                if args.mode == "check":
                    require_idle(state)
            return
        command = {"mode": args.mode, "boot": first["boot"]}
        if args.mode != "stop":
            require(args.boot == first["boot"], "请用本次启动标识及待机实测读数重新准备")
            state = read()
            require_idle(state)
            require(state["bench"]["ready"], "供电或按键未稳定，或仍处于冷却期")
            command["standby_mv"] = args.standby_mv
        require(ota.api(ip, "bench", command, token)["queued"], "命令未排队")
        time.sleep(0.15)
        state = read()
        summary(state)
        if args.mode == "stop":
            require_idle(state)
        else:
            b = state["bench"]
            if args.mode == "hints":
                require(b["reset_inhibited"], "演练保护未锁定，禁止操作 SW1")
            require(b["mode"] == args.mode and b["state"] == "armed" and b["arm_left_ms"] > 0
                    and b["operator_standby_mv"] == args.standby_mv and state["power"]["en"] is False
                    and state["load_enabled"] is False,
                    "未进入等待按键状态，请核对前置步骤")
            print("已准备 SW1 演练，开始后按 SW2 可中止。本次启动内不再执行真实清除。" if args.mode == "hints" else
                  "已等待本次 SW2 操作，SW1 可停止。两分钟未触发将取消。" if args.mode == "local" else
                  "已等待本次短按 SW2 中键。未按键将在两分钟内自动取消。")
    finally:
        try:
            ota.api(ip, "logout", {}, token, timeout=3)
        except (*ota.NETWORK_ERRORS, RuntimeError):
            pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    modes = ("boost", "cool2", "warm2", "cool10", "warm10", "mix", "sweep", "reverse", "local", "hints")
    parser.add_argument("mode", nargs="?", choices=("status", "check", "stop", *modes), default="status")
    parser.add_argument("--samples", type=int, default=1)
    parser.add_argument("--boot", help="同一次启动下 status 打印的启动标识")
    parser.add_argument("--standby-mv", type=int, help="本次 EN 低时 C34 实测毫伏值")
    args = parser.parse_args()
    if not 1 <= args.samples <= 300:
        parser.error("采样次数范围 1–300")
    if args.mode in modes and (not args.boot or not 19000 <= (args.standby_mv or 0) <= 21000):
        parser.error("请提供 --boot 和 --standby-mv，实测不在 19–21 V 内禁止准备")
    try:
        run(args)
    except (*ota.NETWORK_ERRORS, RuntimeError, ValueError, KeyError) as error:
        sys.exit(f"操作未确认，先不要按键。{error}")
