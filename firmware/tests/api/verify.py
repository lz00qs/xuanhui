#!/usr/bin/python3
"""Stage 7 integration checks. Only operate on the pinned, unarmed bench build."""
import argparse
import hashlib
import http.client
import ipaddress
import json
from pathlib import Path
import secrets
import socket
import sys
import time

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
import ota


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def target(r):
    return {key: r[key] for key in ("on", "brightness", "cct_k")}


def validate(r, boot):
    p, o = r["power"], r["output"]
    require(r["boot"] == boot and o["fixture"] and o["state"] == "idle"
            and o["active"] is False and o["en"] is False
            and o["warm_count"] == o["cool_count"] == 0, "未能确认空闲禁灯")
    require(p["led_budget_mw"] == p["input_budget_mw"] == p["scale_ppm"] == 0
            and p["confidence"] == "none" and p["reason"] not in ("ok", "off")
            and all(p[k] is None for k in ("measured_vbus_mv", "measured_input_ma",
                                           "measured_input_mw", "estimated_led_mw")), "供电回读异常")
    require(o["applied_version"] <= r["version"]
            and r["pending"] == (o["applied_version"] != r["version"]), "版本不一致")


def expect(ip, code, token="", data=None, request="1"):
    conn = http.client.HTTPConnection(ip, timeout=6)
    headers = {"Content-Type": "application/json"}
    if token:
        headers["X-XH-Session"] = token
    if request:
        headers["X-XH-Request"] = request
    try:
        conn.request("GET" if data is None else "POST", "/api/light", data, headers)
        response = conn.getresponse()
        response.read()
        require(response.status == code, f"预期 {code}，实际 {response.status}")
    except ota.NETWORK_ERRORS as error:
        raise RuntimeError(f"预期 {code}，请求长度 {len(data or b'')}，{error}") from error
    finally:
        conn.close()


def contract(ip, token, read, initial):
    body = b'{"on":true}'
    expect(ip, 401)
    expect(ip, 401, data=body)
    expect(ip, 403, token, body, "")
    expect(ip, 403, token, body, "0")
    wrong = [b"{}", b"[]", b'{"on":0}', b'{"on":"true"}', b'{"brightness":null}',
             b'{"on":true,"brightness":0}', b'{"brightness":101}', b'{"brightness":1.2}',
             b'{"cct_k":2699}', b'{"cct_k":5001}', b'{"on":true,"on":false}',
             b'{"on":true,"foo":2}', b'{"on":true}\x00x', b'{"on":true}[]']
    for invalid in wrong:
        expect(ip, 400, token, invalid)
    expect(ip, 413, token, body.ljust(193))
    start = read()
    require(start["version"] == initial["version"] and target(start) == target(initial),
            "无效请求后目标有变化，确认没有同时按键")
    print("PASS 401/403/400/413, unchanged version after rejected writes", flush=True)
    try:
        updated = read({"brightness": 60, "cct_k": 3500})
        require(target(updated) == {"on": initial["on"], "brightness": 60, "cct_k": 3500},
                "部分写入改变了开关")
        new = read({"on": not initial["on"]})
        require(new["on"] != initial["on"] and new["version"] == updated["version"] + 1,
                "开关或版本不符")
        require(read(target(new))["version"] == new["version"], "重复写入改变了版本")
        for b in (1, 100, 89, 65, 12, 42, 71, 58, 44, 41, 62, 63):
            last = read({"brightness": b})
        time.sleep(.15)
        r = read()
        require(target(r) == {"on": new["on"], "brightness": 63, "cct_k": 3500}
                and r["version"] == last["version"] and not r["pending"], "连续写入末值不符")
        print("PASS partial, idempotent, burst final", target(r), "version", r["version"])
    finally:
        read(target(initial))
    time.sleep(.3)
    require(target(read()) == target(initial), "原目标未恢复")


def reconnect(ip, device, first, token, read, initial):
    # This opt-in check causes one short outage. Do not print Wi-Fi identities.
    start = time.monotonic()
    try:
        ota.api(ip, "setup", {"ssid": "HubAbsent-" + secrets.token_hex(9),
                              "wifi": secrets.token_hex(16)}, token, timeout=1)
    except ota.NETWORK_ERRORS:
        pass  # The station can disconnect before returning the response.
    lost = connecting = False
    while time.monotonic() - start < 60:
        time.sleep(.5)
        try:
            state = ota.api(ip, "status", timeout=1)
        except ota.NETWORK_ERRORS:
            lost = True
            continue
        if state["connecting"] or not state["ip"]:
            connecting = True
            continue
        if not state["error"] or not (lost or connecting or not first["error"]):
            continue
        require(state["boot"] == first["boot"] and state["configured"]
                and state["ssid"] == first["ssid"] and state["image"] == first["image"]
                and ota.mac_at(ip) == device["mac"], "重连设备或网络不符")
        r = read()
        require(target(r) == target(initial) and r["version"] == initial["version"],
                "断网期间意图发生变化")
        print("PASS failed change, original network, session and target retained",
              "offline_observed", lost, "elapsed_s", round(time.monotonic()-start, 1))
        return
    raise RuntimeError("未确认换网回退，请检查原网络及 DHCP 地址")


def run(mode):
    device = json.loads(ota.DEVICE.read_text())
    ip = str(ipaddress.IPv4Address(device["ip"]))
    first = ota.api(ip, "status")
    image = ota.LOAD_IMAGE.read_bytes()
    require(first["configured"] and first["valid"] and not first["connecting"]
            and first["ip"] == ip and first["version"] == "load-bench-7"
            and first["image"] == image[176:208].hex()
            and hashlib.sha256(image[:-32]).digest() == image[-32:]
            and ota.mac_at(ip) == device["mac"], "未确认绑定设备及测试固件")
    try:
        hostname = first["hostname"]
        suffix = device["mac"].replace(":", "")[-4:].lower()
        require(hostname in ("xuanhui-hub.local", f"xuanhui-hub-{suffix}.local"), "mDNS hostname mismatch")
        mdns = ip in socket.gethostbyname_ex(hostname)[2]
    except OSError:
        mdns = False
    require(mdns, "mDNS did not resolve to the bound device")
    print("slot", first["slot"], "image", first["image"][:12], "mDNS", mdns)
    token = ota.api(ip, "login", {"password": ota.keychain(device["mac"], False)}, timeout=15)["token"]

    def read(update=None):
        r = ota.api(ip, "light", update, token)
        validate(r, first["boot"])
        return r

    try:
        pd = ota.api(ip, "pd", token=token)
        require(pd["bench"]["state"] == "idle" and not pd["sw2"]["key"] and
                pd["load_enabled"] is False, "请先结束试验、松开按键")
        initial = read()
        print(target(initial), "version", initial["version"], "power", initial["power"], flush=True)
        if mode == "contract":
            contract(ip, token, read, initial)
        elif mode == "reconnect":
            reconnect(ip, device, first, token, read, initial)
        final = ota.api(ip, "pd", token=token)
        print("EN", final["power"]["en"], "PWM", final["power"]["warm_count"],
              final["power"]["cool_count"], "memory", final["memory"])
    finally:
        try:
            if mode != "reconnect" or (ota.api(ip, "status")["boot"] == first["boot"]
                                      and ota.mac_at(ip) == device["mac"]):
                ota.api(ip, "logout", {}, token)
        except ota.NETWORK_ERRORS:
            pass  # Keep the original failure if the station is still offline.
    expect(ip, 401, token)
    expect(ip, 401, token, b'{"on":true}')
    print("PASS logged-out GET/POST rejected")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", nargs="?", choices=("read", "contract", "reconnect"), default="read",
                        help="contract 暂改目标后还原，reconnect 会短暂断网")
    try:
        run(parser.parse_args().mode)
    except (*ota.NETWORK_ERRORS, RuntimeError, KeyError, ValueError) as error:
        sys.exit(f"操作未确认，{error}")
