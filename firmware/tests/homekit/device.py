"""Bound XuanHui hardware only. Never print setup material, tokens or controller keys."""
import argparse
import asyncio
import base64
import hashlib
import http.client
from contextlib import asynccontextmanager
import json
import logging
from pathlib import Path
import os
import re
import subprocess
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
import ota

XH_NAMES = {"zh": "玄晖", "en": "XuanHui"}
XH_MANUFACTURER = "XuanHui"
XH_MODEL = "XH-HUB-01"


def check(condition, why):
    if not condition:
        raise RuntimeError(why)


# macOS may expose the LAN ARP table only to the system Python. Let that
# process verify MAC and handle Keychain. Use anonymous pipes for the short
# lived session, never argv, environment variables or a credentials file.
def run_controller(python, app_test):
    request, write = os.pipe()
    with os.fdopen(request) as commands, subprocess.Popen(
        [python, "-Bu", __file__, *sys.argv[3:], "--control-fd", str(write)],
        pass_fds=(write,), stdin=subprocess.PIPE, text=True
    ) as proc:
        os.close(write)
        for command in commands:
            if command.strip() == "login":
                h = Hub(app_test=app_test)
                h.login()
                proc.stdin.write(json.dumps([h.boot, h.token]) + "\n")
            elif command.strip() == "reconnect" and "--reconnect" in sys.argv:
                try:
                    h.reconnect()
                    proc.stdin.write("ok\n")
                except (RuntimeError, OSError):
                    proc.stdin.write("failed\n")
            elif command.strip() == "ota" and "--ota" in sys.argv:
                try:
                    update_firmware()
                    proc.stdin.write("ok\n")
                except subprocess.CalledProcessError:
                    proc.stdin.write("failed\n")
            else:
                raise RuntimeError("invalid controller command")
            proc.stdin.flush()
    raise SystemExit(proc.returncode)


def update_firmware():
    subprocess.run([str(ota.ROOT / "ota.py")], check=True, cwd=ota.ROOT,
                   stdout=subprocess.DEVNULL)


class Hub:
    def __init__(self, control=None, app_test=None):
        self.control = control
        self.token = ""
        self.fixture_id = None
        self.unicast = False
        if app_test:
            d = ota.fixture_binding(*app_test)
            self.fixture_id = app_test[1]
        else:
            d = json.loads(ota.DEVICE.read_text())
        self.ip, self.mac = d["ip"], d["mac"]

    def api(self, path, body=None):
        return ota.api(self.ip, path, body, self.token)

    def login(self):
        self.token = ""
        status = self.api("status")
        if self.fixture_id:
            check(status.get("app_test") is True and status["device_id"] == self.fixture_id and
                  ota.board_type(status["version"]) == "app-test", "wrong App test fixture")
        else:
            check(re.fullmatch(r"\d+\.\d+(?:\.\d+)?", status["version"]), "wrong device version")
        check(self.ip == status["ip"] and
              status["project"] == "xuanhui-hub" and status["model"] == XH_MODEL and
              status["valid"] and
              status["configured"] and not status["connecting"], "wrong device, version or network")
        self.revision = status["version"]
        self.serial = self.mac.replace(":", "").lower()
        suffix = self.serial[-4:]
        self.hostname = status["hostname"]
        check(self.hostname == f"xuanhui-hub-{suffix}.local", "wrong hostname")
        if self.control:
            os.write(self.control, b"login\n")
            verified, self.token = json.loads(input())
            check(status["boot"] == verified, "verified boot changed")
        else:
            check(ota.mac_at(self.ip) == self.mac, "MAC mismatch")
            if self.fixture_id:
                password = ota.fixture_password()
            else:
                password = ota.keychain(self.mac, False)
            self.token = ota.api(self.ip, "login", {"password": password}, timeout=15)["token"]
        current = self.api("status")
        check(current["authenticated"] and current["boot"] == status["boot"], "session changed")
        self.boot = status["boot"]
        self.lamp = current["lamp_power"]
        self.homekit = current.get("homekit")
        check(self.homekit, "HomeKit not available on this firmware")
        info = self.api("homekit")
        self.language = info["language"]
        check(self.language in XH_NAMES, "invalid accessory language")
        if current.get("name_sync"):
            base = current["device_name"]
            self.name = self.instance = f"{base} {suffix.upper()}"
            prefix = base.encode("utf-8")[:24].decode("utf-8", errors="ignore")
            broadcast = f"{prefix} {suffix.upper()}"
            check(current["instance_name"] == self.instance and
                  current["ble_name"] == self.api("ble")["name"] == broadcast,
                  "advertised names do not match the configured device name")
        else:
            self.name = XH_NAMES[self.language]
            self.instance = f"{self.name} {suffix}"
        check(info["name"] == self.name and info["instance"] == self.instance,
              "accessory name or instance mismatch")
        print("XuanHui", status["version"], status["slot"], "valid", status["valid"], "lamp", self.lamp)

    def reconnect(self):
        if self.control:
            os.write(self.control, b"reconnect\n")
            check(input() == "ok", "Wi-Fi restore failed")
            return
        # Use the existing failed-switch probe, including its post-DHCP MAC check.
        from runpy import run_path
        reconnect = run_path(str(ota.ROOT / "tests/api/verify.py"))["reconnect"]
        self.idle()
        reconnect(self.ip, {"mac":self.mac}, self.api("status"), self.token, self.light, self.light())

    def logout(self):
        if self.token:
            self.api("logout", {})
            self.token = ""

    def light(self, body=None):
        light = self.api("light", body)
        check(light["boot"] == self.boot, "device rebooted")
        return light

    def idle(self):
        state = self.light()
        out = state["output"]
        check(not state["on"] and not state["pending"] and not state["fading"] and
              out["en"] is False and out["warm_count"] == out["cool_count"] == 0, "lamp not idle")
        return {k: state[k] for k in ("brightness", "cct_k")}

    def report(self):
        print("off, EN low, warm/cool 0/0", self.idle(), "ready", self.light()["power"]["web_start_ready"])
        if self.homekit:
            h = self.api("homekit")
            print("HAP", {k: h[k] for k in ("language", "name", "enabled", "online", "failed", "controllers", "sessions",
                           "start_heap", "pairing_min", "free_heap", "min_heap", "largest", "http_stack", "worker_stack", "loop_stack") if k in h})


@asynccontextmanager
async def discover(h, info):
    from aiohomekit.characteristic_cache import CharacteristicCacheMemory
    from aiohomekit.controller.ip.controller import IpController
    from aiohomekit.controller.ip.discovery import IpDiscovery
    from aiohomekit.zeroconf import HAP_TYPE_TCP, HomeKitService, ZeroconfServiceListener
    from zeroconf.asyncio import AsyncServiceBrowser, AsyncServiceInfo, AsyncZeroconf
    from zeroconf import DNSQuestionType, IPVersion

    # A fresh cache on each check, so rediscovery cannot pass on stale TXT.
    zc = AsyncZeroconf(ip_version=IPVersion.V4Only, unicast=h.unicast)
    browser = AsyncServiceBrowser(zc.zeroconf, HAP_TYPE_TCP, listener=ZeroconfServiceListener())
    c = IpController(CharacteristicCacheMemory(), zc)
    await c.async_start()
    try:
        query = {"addr": h.ip, "question_type": DNSQuestionType.QU} if h.unicast else {}
        service = AsyncServiceInfo(HAP_TYPE_TCP, info["instance"] + "." + HAP_TYPE_TCP)
        if h.unicast:
            check(await service.async_request(zc.zeroconf, 5000, **query), "direct HAP lookup failed")
            d = IpDiscovery(c, HomeKitService.from_service_info(service))
        else:
            d = await c.async_find(info["id"], timeout=15)
        s = d.description
        check(s.id.lower() == info["id"].lower() and info["name"] == h.name and info["language"] == h.language and
              info["manufacturer"] == XH_MANUFACTURER and 1 <= s.config_num <= 65535 and
              s.name == info["instance"] == h.instance and s.model == info["model"] == XH_MODEL and
              s.address == h.ip and s.port == 5556 and
              int(s.category) == 5 and int(s.status_flags) == int(not info["paired"]),
              "discovery did not match bound device")
        check((h.unicast or await service.async_request(zc.zeroconf, 3000)) and
              service.server == h.hostname + "." and h.ip in service.parsed_addresses() and
              service.properties.get(b"md") == XH_MODEL.encode() and
              service.properties.get(b"id") == info["id"].encode(), "HAP mDNS or TXT mismatch")
        web_type = "_http._tcp.local."
        web = AsyncServiceInfo(web_type, s.name + "." + web_type)
        check(await web.async_request(zc.zeroconf, 3000, **query) and web.port == 80 and
              h.ip in web.parsed_addresses() and web.server == service.server and
              web.properties.get(b"model") == XH_MODEL.encode() and
              web.properties.get(b"path") == b"/", "Web mDNS mismatch")
        if not info["paired"]:
            expected = hashlib.sha512((info["payload"][-4:] + info["id"]).encode()).digest()[:4]
            check(service.properties[b"sh"] == base64.b64encode(expected), "setup hash mismatch")
        print("PASS", "unicast DNS-SD" if h.unicast else "mDNS", "_http._tcp", web.port, "_hap._tcp", s.port,
              "c#", s.config_num, "sf", int(s.status_flags))
        yield c, d
    finally:
        await c.async_stop()
        await browser.async_cancel()
        await zc.async_close()


def credentials(h, *, discover_only=False):
    info = h.api("homekit")
    if discover_only and info["paired"]:
        check(info["enabled"] and info["online"] and not info["failed"] and info["controllers"] > 0 and
              "code" not in info and "payload" not in info, "paired status or redaction mismatch")
        return info
    check(info["online"] and not info["paired"] and not info["controllers"],
          "offline or already paired, skipping")
    uri = info["payload"]
    pin = int(info["code"].replace("-", ""))
    check(len(uri) == 20 and uri.startswith("X-HM://") and
          int(uri[7:-4], 36) == ((5 << 31) | (1 << 28) | pin), "invalid QR")
    print("PASS local setup payload, HAP over IP without WAC")
    return info


async def wait_for(test, reason, seconds=6):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        if test():
            return
        await asyncio.sleep(0.2)
    raise RuntimeError(reason)


async def enumerate_light(h, p):
    db = await p.list_accessories_and_characteristics()
    info = [s for a in db for s in a["services"] if s["type"].startswith("0000003E-")]
    check(len(db) == len(info) == 1, "expected one accessory information service")
    values = {int(x["type"][:8], 16): x.get("value") for x in info[0]["characteristics"]}
    check(values.get(0x20) == XH_MANUFACTURER and values.get(0x21) == XH_MODEL and
          values.get(0x23) == h.name and values.get(0x30) == h.serial and
          values.get(0x52) == h.revision, "wrong HomeKit identity or firmware revision")
    lights = [(a["aid"], s) for a in db for s in a["services"] if s["type"].startswith("00000043-")]
    check(len(lights) == 1, "expected a single lightbulb")
    aid, light = lights[0]
    chars = {int(x["type"][:8], 16): x for x in light["characteristics"]}
    check(set(chars) == {0x25, 8, 0xce}, "wrong light profile")
    ct = chars[0xce]
    check((ct["minValue"], ct["maxValue"], ct["minStep"]) == (200, 370, 1), "wrong temperature range")
    check(all({"pr", "pw", "ev"} <= set(x["perms"]) for x in chars.values()), "missing permissions")
    print("PASS one light, On/Brightness/ColorTemperature 200–370 mired")
    return [(aid, chars[i]["iid"]) for i in (0x25, 8, 0xce)]


async def exercise(h, p, original, illuminate):
    fields = await enumerate_light(h, p)
    on, level, temp = fields
    events = {}
    p.dispatcher_connect(events.update)
    check(not await p.subscribe(fields), "event subscription failed")
    await asyncio.sleep(.4)
    status = h.api("homekit")
    check(status["paired"] and "code" not in status and "payload" not in status, "paired credentials visible")
    h.report()
    low, high = h.lamp["min_pct"], h.lamp["max_pct"]
    before = h.light()["version"]
    check(not await p.put_characteristics([(*temp, 370), (*level, low), (*on, False)]), "preset rejected")
    state = h.light()
    check(not state["on"] and state["brightness"] == low and state["cct_k"] == 2700 and
          state["version"] == before + int(original != {"brightness":low, "cct_k":2700}), "non-atomic preset")
    await p.put_characteristics([(*on, False), (*level, low), (*temp, 370)])
    check(h.light()["version"] == state["version"], "duplicate changed version")
    bad = await p.put_characteristics([(*level, high), (*temp, 371)])
    check(bad and h.light()["version"] == state["version"], "invalid sibling partially committed")
    print("PASS atomic off preset, duplicate, invalid sibling")
    events.clear()
    h.light({"brightness": high, "cct_k": 5000})
    await wait_for(lambda: events.get(level, {}).get("value") == high and
                   events.get(temp, {}).get("value") == 200, "Web event missing")
    print("PASS Web to HAP subscribed events")
    if high < 100:
        events.clear()
        await p.put_characteristics([(*level, 100)])
        await wait_for(lambda: events.get(level, {}).get("value") == high, "clamp correction missing")
        print("PASS unchanged clamp sent to writing controller")
    for m in range(210, 311, 10):
        check(not await p.put_characteristics([(*temp, m)]), "slider rejected")
    check(h.light()["cct_k"] == (1000000+155)//310, "slider lost final update")
    print("PASS continuous temperature changes")
    if illuminate:
        check(low <= 10 and h.light()["power"]["web_start_ready"], "no low-brightness admission")
        # Set and verify a safe preset independently before even attempting ON.
        h.light({"on": False, "brightness": low, "cct_k": 4000})
        await asyncio.sleep(.4)
        check(h.idle()["brightness"] == low, "unsafe preset")
        try:
            async with asyncio.timeout(5):
                check(not await p.put_characteristics([(*level, low), (*on, True), (*temp, 250)]), "ON rejected")
                await asyncio.sleep(1.15)
                lit = h.light()
                out = lit["output"]
                check(lit["on"] and lit["brightness"] == low and out["active"], "did not light")
                print("PASS lit", low, "% warm/cool", out["warm_count"], out["cool_count"])
                check(not await p.put_characteristics([(*level, 0)]), "zero rejected")
                await asyncio.sleep(.65)
                check(h.idle()["brightness"] == low, "zero did not preserve preset")
                print("PASS zero off, EN low")
        finally:
            h.light({"on": False})
    values = await p.get_characteristics(fields)
    check(not values[on]["value"], "unexpected ON")
    h.report()


def contract(h):
    for method, session, body, code in [
        ("GET", "", None, 401), ("POST", "", {"enabled":False}, 401),
        ("POST", h.token, {"enabled":False}, 403),
        ("POST", h.token, {"unpair":True}, 400),
        ("POST", h.token, {"language":"invalid"}, 400),
        ("POST", h.token, {"language":h.language, "unpair":True}, 400),
    ]:
        conn = http.client.HTTPConnection(h.ip, 80, timeout=5)
        try:
            headers = {"X-XH-Session":session, "Connection":"close"}
            if code != 403:
                headers["X-XH-Request"] = "1"
            conn.request(method, "/api/homekit", json.dumps(body) if body else None, headers)
            response = conn.getresponse()
            check(response.status == code, "unexpected HomeKit HTTP guard")
            response.read()
        finally:
            conn.close()
    print("PASS admin session, request header, language validation and explicit unpair confirmation")


async def verify(h, args):
    original = h.idle()
    discover_only = args.discover and not (args.pair or args.toggle)
    info = credentials(h, discover_only=discover_only)
    if not discover_only:
        contract(h)
    if args.toggle:
        import socket
        try:
            h.api("homekit", {"enabled":False})
            await asyncio.sleep(.6)
            off = h.api("homekit")
            check(not off["online"] and "code" not in off and "payload" not in off, "disabled credentials")
            check(socket.gethostbyname(h.hostname) == h.ip, "Web mDNS unavailable")
        finally:
            h.api("homekit", {"enabled":True})
        await wait_for(lambda: h.api("homekit")["online"], "HAP did not restart")
        check(h.api("homekit")["payload"] == info["payload"], "toggle changed code")
        print("PASS disable, Web remains up, re-enable")
    async with discover(h, info) as (c, d):
        if not args.pair:
            return
        finish = await d.async_start_pairing("temporary")
        p = await finish(info["code"])
        print("PASS pair setup")
        own = p.pairing_data["iOSPairingId"]
        try:
            check(p.id.lower() == info["id"].lower(), "unexpected accessory")
            await exercise(h, p, original, args.light)
            h.light({"on":False, **original})
            await asyncio.sleep(.7)
            check(h.idle() == original, "preferences not restored")
            data = p.pairing_data.copy()
            await p.close()
            p = c.load_pairing("temporary", data)
            fields = await enumerate_light(h, p)
            check(not (await p.get_characteristics(fields))[fields[0]]["value"], "replayed ON")
            print("PASS fresh encrypted session")
            if args.ota:
                await p.close()
                h.logout()
                if h.control:
                    os.write(h.control, b"ota\n")
                    check(await asyncio.to_thread(input) == "ok", "OTA failed")
                else:
                    await asyncio.to_thread(update_firmware)
                await asyncio.sleep(5)
                h.login()
                check(h.idle() == original, "OTA changed preset")
                check(h.api("homekit")["id"] == info["id"] and h.language == info["language"],
                      "OTA changed HAP identity or language")
                p = c.load_pairing("temporary", data)
                await enumerate_light(h, p)
                print("PASS OTA and pair verify with same controller")
            if args.reconnect:
                await p.close()
                await asyncio.to_thread(h.reconnect)
                await wait_for(lambda: h.api("homekit")["online"], "HAP not back online")
                check(h.idle() == original, "reconnect changed preset")
                async with discover(h, h.api("homekit")):
                    p = c.load_pairing("temporary", data)
                    fields = await enumerate_light(h, p)
                    print("PASS persistent pairing across Wi-Fi recovery")
            if args.hold:
                await asyncio.sleep(.5)
                end = time.monotonic() + args.hold
                reads = 0
                free = []
                while time.monotonic() < end:
                    check(not (await p.get_characteristics(fields))[fields[0]]["value"], "unexpected ON")
                    check(h.idle() == original, "preset changed")
                    status = h.api("homekit")
                    check(status["sessions"] >= 1, "session lost")
                    free.append(status["free_heap"])
                    reads += 1
                    await asyncio.sleep(1)
                print("PASS concurrent HAP and Web reads", reads, "over", args.hold,
                      "seconds, free heap min/max", min(free), max(free))
                h.report()
        finally:
            closed = False
            try:
                if h.token:
                    h.light({"on":False, **original})
                else:
                    h.login()
                await asyncio.sleep(.8)
                # Never call the admin endpoint on an unrecognized binding.
                if not p.is_connected:
                    p = c.load_pairing("cleanup", p.pairing_data.copy())
                bindings = await p.list_pairings()
                check([b["pairingId"] for b in bindings] == [own], "controller set changed, cleanup stopped")
                if args.unpair:
                    # Stop aiohomekit's automatic reconnect before the admin
                    # endpoint revokes this controller and reboots the board.
                    await p.close()
                    closed = True
                    check(h.api("homekit")["controllers"] == 1, "unexpected binding")
                    check(h.api("homekit", {"unpair":True, "confirm":True})["restarting"], "unpair failed")
                    old = h.boot
                    h.token = ""
                    await asyncio.sleep(8)
                    h.login()
                    check(h.boot != old, "no unpair reboot")
                else:
                    await p.remove_pairing(own)
                print("PASS test controller removed")
            finally:
                if not closed:
                    await p.close()
    await asyncio.sleep(1.5)
    after = credentials(h)
    check(info["code"] == after["code"] and info["payload"] == after["payload"], "setup changed")
    check(h.idle() == original, "preset changed")
    async with discover(h, after):
        print("PASS rediscovered, setup stable, original off preset restored")
    h.report()


def main():
    separate = sys.argv[1:2] == ["--controller-python"]
    parser = argparse.ArgumentParser()
    parser.add_argument("--app-test", nargs=2, metavar=("IP", "ID"),
                        help="use an App test board verified by UART identity instead of the saved OTA target")
    parser.add_argument("--unicast", action="store_true", help="query the App test board directly, skip multicast discovery")
    parser.add_argument("--control-fd", type=int, help=argparse.SUPPRESS)
    parser.add_argument("--toggle", action="store_true")
    parser.add_argument("--discover", action="store_true", help="check mDNS, also works alone on paired devices")
    parser.add_argument("--expect-language", choices=XH_NAMES, help="check accessory language without changing it")
    parser.add_argument("--pair", action="store_true", help="pair only an unpaired device, restore and remove")
    parser.add_argument("--light", action="store_true", help="attended low output test")
    parser.add_argument("--ota", action="store_true", help="update the firmware while paired")
    parser.add_argument("--reconnect", action="store_true", help="try a nonexistent SSID, verify fallback")
    parser.add_argument("--hold", type=int, default=0, help="seconds of concurrent HAP and Web reads")
    parser.add_argument("--unpair", action="store_true", help="use Web unpair and safe reboot for cleanup")
    args = parser.parse_args(sys.argv[3:] if separate else None)
    if args.unicast and not args.app_test:
        parser.error("--unicast requires --app-test")
    if args.app_test and args.ota:
        parser.error("use the App test packages for OTA, not the saved lamp target")
    if args.hold < 0:
        parser.error("--hold must be nonnegative")
    if not args.pair and (args.light or args.ota or args.unpair or args.reconnect or args.hold):
        parser.error("these tests require --pair")
    if separate:
        run_controller(sys.argv[2], args.app_test)
    logging.disable(logging.CRITICAL)
    h = Hub(args.control_fd, args.app_test)
    h.unicast = args.unicast
    h.login()
    try:
        if args.expect_language:
            check(h.language == args.expect_language, "unexpected accessory language")
        h.report()
        if args.pair or args.discover or args.toggle:
            asyncio.run(verify(h, args))
    finally:
        h.logout()


if __name__ == "__main__":
    main()
