#!/usr/bin/python3
"""Run the web light client on the bound XuanHui. Only switch can request power-on."""

import argparse
import gzip
import http.client
import json
from pathlib import Path
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
import ota


def check(ok, message):
    if not ok:
        raise RuntimeError(message)


def assets(ip, client_only=False):
    root = ROOT / "main/web"
    files = {("/" if p.name == "index.html" else "/" + p.name): p.read_bytes()
             for p in root.iterdir() if p.is_file()}
    icons = {p.stem: p.read_text() for p in sorted((root / "icons").glob("*.svg"))}
    files["/icons.json"] = json.dumps(icons).encode()
    if client_only:
        files = {"/light-state.js": files["/light-state.js"]}
    total = 0
    for path, expected in files.items():
        conn = http.client.HTTPConnection(ip, timeout=8)
        try:
            conn.request("GET", path, headers={"Accept-Encoding": "gzip", "Connection": "close"})
            response = conn.getresponse()
            check(response.status == 200 and response.getheader("Content-Encoding") == "gzip", path)
            data = response.read()
            check(gzip.decompress(data) == expected, "board asset differs: " + path)
            total += len(data)
        finally:
            conn.close()
    print("PASS matching device assets", len(files), total, "gzip bytes", flush=True)


def bounds(cfg):
    # Older 8S images expose no custom range.
    if "min_pct" not in cfg and "max_pct" not in cfg:
        return 1, 100
    lo, hi = cfg["min_pct"], cfg["max_pct"]
    check(type(lo) is int and type(hi) is int and 1 <= lo < hi <= 100, "invalid brightness range")
    return lo, hi


def switch_ready(view, status):
    p = view["power"]
    cfg = status["lamp_power"]
    lo, hi = bounds(cfg)
    check(bounds(p) == (lo, hi) and lo <= 15 <= hi, "switch requires 15% within the configured range")
    check(view["boot"] == status["boot"] and dark(view) and not view["output"]["fixture"]
          and p["local_start"] is False and p["web_start_ready"] and p["sample_source_ready"]
          and p["requested_mv"] in (12000, 15000, 20000)
          and cfg["full_mw"] > cfg["idle_mw"] >= 0 and p["input_budget_mw"] > cfg["idle_mw"]
          and p["pwm_cap_counts"] >= 784,  # 15% on the lamp curve
          "switch requires a configured, dark sample with stable PD and enough budget for 15%")


def client(mode, api, status):
    preset = {"brightness": 15, "cct_k": 4000}
    expected = [preset, {"on": True}, {"on": False}] if mode == "switch" else []
    with subprocess.Popen(["node", str(Path(__file__).with_suffix(".mjs")), mode],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as proc:
        try:
            for line in proc.stdout:
                patch = json.loads(line)
                if patch is not None and mode == "switch":
                    check(expected and patch == expected[0], "unexpected switch command")
                    expected.pop(0)
                    if patch.get("on"):
                        check(api("status")["lamp_power"] == status["lamp_power"], "lamp power changed")
                        before = api("light")
                        switch_ready(before, status)
                        check(all(before[k] == v for k, v in preset.items()), "preset changed")
                elif patch is not None:
                    check(mode != "weak" and set(patch) <= {"brightness", "cct_k", "on"} and
                          patch.get("on", False) is False, "unexpected light command")
                view = api("light", patch)
                check(view["boot"] == status["boot"], "boot changed")
                print(json.dumps(view), file=proc.stdin, flush=True)
            check(proc.wait(timeout=5) == 0 and not expected, "client test failed")
        finally:
            if proc.poll() is None:
                proc.terminate()


def dark(view):
    o = view["output"]
    return (not view["on"] and not view["pending"] and view["fading"] is False and
            o["source"] == "gpio_ledc" and o["applied_version"] == view["version"] and
            o["active"] is False and o["en"] is False and o["warm_count"] == o["cool_count"] == 0)


def wait_dark(api):
    for _ in range(25):
        view = api("light")
        if dark(view):
            return view
        time.sleep(0.15)
    raise RuntimeError("output did not switch off")


def verify_prefs(api, status, prefs):
    after = api("status")
    pd = api("pd")
    mem = pd["memory"]
    check(after["boot"] == status["boot"] and after["lamp_power"] == status["lamp_power"],
          "unexpected reboot or power configuration")
    check(not mem["pending"] and mem["pct"] == prefs["brightness"] and mem["k"] == prefs["cct_k"],
          "preset did not persist")
    for _ in range(3):
        v = api("light")
        check(v["boot"] == status["boot"] and dark(v) and all(v[k] == n for k, n in prefs.items())
              and bounds(v["power"]) == bounds(status["lamp_power"]),
              "check output and preset")
        time.sleep(0.2)
    print("PASS preferences, lamp power, EN low and PWM 0/0 x3", flush=True)


def test_ranges(api, status, prefs):
    cfg = status["lamp_power"]
    watts = {k: cfg[k] for k in ("full_mw", "idle_mw")}
    for invalid in ({"min_pct": 15}, {"max_pct": 80},
                    {"min_pct": 0, "max_pct": 80}, {"min_pct": 15, "max_pct": 101},
                    {"min_pct": 80, "max_pct": 80}, {"min_pct": 80, "max_pct": 15},
                    {"min_pct": 15.5, "max_pct": 80}, {"min_pct": 15, "max_pct": 80.5}):
        try:
            api("lamp-power", {**watts, **invalid})
        except RuntimeError as error:
            if not str(error).endswith("HTTP 400"):
                raise
        else:
            raise RuntimeError(f"invalid range accepted: {invalid}")
    unchanged = api("light")
    check(api("status")["lamp_power"] == cfg and dark(unchanged)
          and all(unchanged[k] == n for k, n in prefs.items()), "invalid request changed settings")
    print("PASS partial, out-of-bounds, equal, reversed and fractional ranges rejected", flush=True)

    trial = {**watts, "min_pct": 15, "max_pct": 80}
    expected = max(15, min(80, prefs["brightness"]))
    # A legacy power-only update must preserve both ends of the custom range.
    for patch in (trial, watts):
        check(api("lamp-power", patch) == trial and api("status")["lamp_power"] == trial,
              "range missing after lamp settings update")
        view = wait_dark(api)
        check(view["boot"] == status["boot"] and bounds(view["power"]) == (15, 80)
              and view["brightness"] == expected and view["cct_k"] == prefs["cct_k"],
              "saved range did not constrain the previous preset")
    print("PASS saved 15–80%, previous preset now", expected, "and power-only compatibility", flush=True)
    for requested, expected in ((1, 15), (100, 80), (53, 53)):
        # Raw API writes deliberately bypass any browser-side slider clamping.
        reply = api("light", {"brightness": requested})
        check(not reply["on"] and reply["output"]["en"] is False and reply["brightness"] == expected,
              "unexpected brightness response")
        view = wait_dark(api)
        check(view["boot"] == status["boot"] and bounds(view["power"]) == (15, 80)
              and view["brightness"] == expected and view["cct_k"] == prefs["cct_k"],
              "unexpected applied brightness or CCT")
        print("PASS off", requested, "->", expected, "EN low, PWM 0/0", flush=True)


def exercise(mode, api, status):
    start = api("light")
    cfg = status["lamp_power"]
    prefs = {k: start[k] for k in ("brightness", "cct_k")}
    p = start["power"]
    check(p["local_start"] is False and start["boot"] == status["boot"], "not the expected lamp firmware")
    lo, hi = bounds(cfg)
    check(bounds(p) == (lo, hi) and lo <= prefs["brightness"] <= hi, "inconsistent brightness range")
    print(status["version"], status["slot"], cfg, prefs, p["requested_mv"], p["available_ma"],
          p["input_budget_mw"], "on", start["on"], flush=True)
    if mode == "weak":
        check(dark(start) and not p["web_start_ready"], "weak test requires disabled start and lamp off")
        client(mode, api, status)
        verify_prefs(api, status, prefs)
        return
    if mode == "ranges":
        check("min_pct" in cfg and "min_pct" in p and dark(start) and not start["output"]["fixture"],
              "ranges needs a dark lamp with range support")
    else:
        check(p["sample_source_ready"] and not start["pending"] and not start["fading"],
              "wait for stable PD and light")
    if mode in ("lit", "limited"):
        top = 100 if mode == "limited" else 53
        check(lo <= 15 and hi >= top, f"{mode} needs the range to include 15–{top}%")
    limited = mode == "limited"
    if mode == "switch":
        switch_ready(start, status)
    elif limited:
        # A higher declared load only lowers the cap. Never increase the board's
        # previous allowance. Low rails and unconfigured lamps are excluded.
        check(dark(start) and 0 < cfg["full_mw"] < 80000 and cfg["idle_mw"] < p["input_budget_mw"],
              "limited needs a configured, dark lamp below 80 W")
        cap = 8192 * (p["input_budget_mw"] - cfg["idle_mw"]) // (80000 - cfg["idle_mw"])
        check(3100 <= cap < 7600, "test requires a cap between the two test levels")
    elif mode == "lit":
        check(start["on"] and start["output"]["active"] and p["pwm_cap_counts"] == 8192,
              "lit needs an already lit sample with full allowance")
    taps = api("pd")["sw2"]["taps"]
    try:
        if mode == "ranges":
            test_ranges(api, status, prefs)
            check(api("pd")["sw2"]["taps"] == taps, "unexpected physical wheel tap")
            return
        if limited:
            api("lamp-power", {**cfg, "full_mw": 80000})
            api("light", {"brightness": 100, "cct_k": 4000})
            time.sleep(2)
            check(api("light")["power"]["pwm_cap_counts"] == cap, "unexpected limit")
        client(mode, api, status)
        if limited:
            check(api("pd")["sw2"]["taps"] == taps + 1, "expected one physical wheel tap")
        elif mode == "switch":
            check(api("pd")["sw2"]["taps"] == taps, "unexpected physical wheel tap")
            print("PASS Web switch without wheel taps", flush=True)
    finally:
        api("light", {"on": False})
        wait_dark(api)
        if limited or mode == "ranges":
            api("lamp-power", cfg)
        api("light", prefs)
        time.sleep(2.6)
        verify_prefs(api, status, prefs)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=["assets", "weak", "lit", "limited", "switch", "ranges"],
                        help="lit turns off after testing, limited temporarily sets 80 W and waits for a wheel press, "
                             "switch turns a connected lamp on at 15%% and back off, "
                             "ranges temporarily sets 15–80%% while off and restores the preset and limits")
    parser.add_argument("--lamp-connected", action="store_true", help="confirm the original lamp is connected")
    args = parser.parse_args()
    mode = args.mode
    if mode == "switch" and not args.lamp_connected:
        parser.error("switch requires --lamp-connected after confirming the lamp connection")
    binding = json.loads(ota.DEVICE.read_text())
    ip = binding["ip"]
    before = ota.api(ip, "status")
    check(before["configured"] and before["valid"] and not before["connecting"] and
          before["ip"] == ip and not before["version"].startswith("load-bench-") and
          ota.mac_at(ip) == binding["mac"], "device, firmware or binding mismatch")
    assets(ip, client_only=mode != "assets")
    if mode == "assets":
        return
    token = ota.api(ip, "login", {"password": ota.keychain(binding["mac"], False)}, timeout=15)["token"]
    try:
        def api(path, body=None):
            return ota.api(ip, path, body, token)
        status = api("status")
        check(status["authenticated"] and status["boot"] == before["boot"] and
              "lamp_power" in status, "login, boot or firmware mismatch")
        exercise(mode, api, status)
    finally:
        ota.api(ip, "logout", {}, token)
    signed_out = ota.api(ip, "status", token=token)
    check(not signed_out["authenticated"] and "lamp_power" not in signed_out, "logout failed")
    print("PASS logout invalidates the session")


if __name__ == "__main__":
    main()
