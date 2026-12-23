#!/usr/bin/python3
"""Read the bound Hub's PD snapshot over Wi-Fi. Does not build or upload."""
import ipaddress
import json
from pathlib import Path
import sys
import time

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
import ota


def read(count):
    device = json.loads(ota.DEVICE.read_text())
    ip = str(ipaddress.IPv4Address(device["ip"]))
    before = ota.api(ip, "status")
    if before["ip"] != ip or ota.mac_at(ip) != device["mac"]:
        raise RuntimeError("设备地址与绑定记录不符，未登录")
    password = ota.keychain(device["mac"], False)
    token = ota.api(ip, "login", {"password": password}, timeout=15)["token"]
    try:
        for i in range(count):
            if i:
                time.sleep(1)
            state = ota.api(ip, "pd", token=token)
            if state["boot"] != before["boot"]:
                raise RuntimeError("设备已重启，请重新读取")
            print(json.dumps(state, ensure_ascii=False), flush=True)
    finally:
        try:
            ota.api(ip, "logout", {}, token, timeout=3)
        except (*ota.NETWORK_ERRORS, RuntimeError):
            pass


if __name__ == "__main__":
    try:
        count = int(sys.argv[1]) if len(sys.argv) > 1 else 1
        if not 1 <= count <= 300:
            raise ValueError("采样次数应为 1–300")
        read(count)
    except (*ota.NETWORK_ERRORS, RuntimeError, ValueError, KeyError) as error:
        sys.exit(str(error))
