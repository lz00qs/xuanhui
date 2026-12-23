#!/usr/bin/python3
"""Stage 3 no-load acceptance. Read the bound Hub without changing its outputs."""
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


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def verify(count):
    device = json.loads(ota.DEVICE.read_text())
    ip = str(ipaddress.IPv4Address(device["ip"]))
    first = ota.api(ip, "status")
    require(first["ip"] == ip and ota.mac_at(ip) == device["mac"], "绑定的设备不符")
    image = ota.IMAGE.read_bytes()
    require(first["valid"] and first["image"] == image[176:208].hex()
            and hashlib.sha256(image[:-32]).digest() == image[-32:], "镜像未确认或与本地构建不符")
    conn = http.client.HTTPConnection(ip, timeout=5)
    try:
        conn.request("GET", "/api/pd")
        require(conn.getresponse().status == 401, "诊断接口未拒绝匿名请求")
    finally:
        conn.close()
    print(f"slot={first['slot']} image={first['image'][:12]} valid=true anonymous=401", flush=True)
    password = ota.keychain(device["mac"], False)
    token = ota.api(ip, "login", {"password": password}, timeout=15)["token"]
    try:
        for i in range(count):
            if i:
                time.sleep(1)
            s = ota.api(ip, "pd", token=token)
            p = s["power"]
            require(s["boot"] == first["boot"], "采样期间设备重启")
            require(p["selftest"] == {"passed": True, "led_budget_mw": 15680, "scale_ppm": 505806,
                                      "warm_count": 2071, "cool_count": 2071}, "计算自检不符")
            require(p["state"] == "idle" and p["age_ms"] < 800 and p["en"] is False
                    and s["load_enabled"] is False and p["calibrated"] is False
                    and p["requested_on"] is False and p["confidence"] == "none"
                    and all(p[k] == 0 for k in ("warm_count", "cool_count", "input_budget_mw",
                        "led_budget_mw", "allowed_warm", "allowed_cool", "commanded_warm",
                        "commanded_cool", "commanded_mw", "scale_ppm")), "输出或预算未安全归零")
            print(f"{i+1} pd={s['state']} request_mV={s['requested_mv']} available_mA={s['available_ma']} "
                  f"writes={s['writes']} io_errors={s['io_errors']} reason={p['reason']} "
                  f"age_ms={p['age_ms']} EN=0 PWM=0/0 selftest=pass", flush=True)
        require(ota.api(ip, "status")["boot"] == first["boot"], "设备已重启")
    finally:
        try:
            ota.api(ip, "logout", {}, token, timeout=3)
        except (*ota.NETWORK_ERRORS, RuntimeError):
            pass


if __name__ == "__main__":
    try:
        samples = int(sys.argv[1]) if len(sys.argv) > 1 else 5
        require(1 <= samples <= 300, "采样次数应为 1–300")
        verify(samples)
    except (*ota.NETWORK_ERRORS, RuntimeError, ValueError, KeyError) as error:
        sys.exit(str(error))
