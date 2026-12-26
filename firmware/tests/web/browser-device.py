#!/usr/bin/python3
"""Browser smoke test on the bound XuanHui. OTA requires --install."""
import argparse
from contextlib import suppress
import json
from pathlib import Path
import re
import tempfile

from device import check, dark, ota


def identify():
    binding = json.loads(ota.DEVICE.read_text())
    ip = binding["ip"]
    state = ota.api(ip, "status")
    check(state["ip"] == ip and state["configured"] and state["valid"] and not state["connecting"]
          and {state["slot"], state["target"]} == {"ota_0", "ota_1"}
          and not state["version"].startswith("load-bench-") and ota.mac_at(ip) == binding["mac"],
          "binding/firmware mismatch")
    return ip, binding["mac"], state


def login(browser, viewport, report):
    ip, mac, before = identify()
    origin = "http://" + ip
    ctx = browser.new_context(viewport=viewport, service_workers="block")
    # Do not submit the password to redirects or to any other origin.
    ctx.route("**/*", lambda route: route.continue_() if route.request.url.startswith(origin + "/")
              else route.abort())
    page = ctx.new_page()
    page.set_default_timeout(15000)
    page.goto(origin + "/")
    page.locator("#admin").wait_for()
    check(page.title() in ("玄晖控制台", "XuanHui Console"), "console title mismatch")
    check(page.url == origin + "/" and ota.mac_at(ip) == mac, "address changed")
    page.locator("#admin").focus()
    focus = page.locator("#admin").evaluate(
        "e=>[getComputedStyle(e).outlineStyle,getComputedStyle(e.closest('.fieldbox')).outlineStyle]")
    check(focus == ["none", "solid"], "unexpected password focus")
    page.screenshot(path=report / "login-focus.png")
    page.fill("#admin", ota.keychain(mac, False))
    page.click("form .primary")
    page.locator("#brightness").wait_for()
    session = page.evaluate("sessionStorage.getItem('xh-session')")
    check(session and ota.mac_at(ip) == mac, "login or binding mismatch")

    def api(path, body=None):
        return ota.api(ip, path, body, session)

    status = api("status")
    check(status["authenticated"] and status["boot"] == before["boot"] and
          "lamp_power" in status, "boot or firmware mismatch")
    view = api("light")
    check(view["boot"] == status["boot"] and not view["output"]["fixture"], "unexpected sample")
    page.wait_for_function("v=>document.querySelector('#brightness').valueAsNumber===v", arg=view["brightness"])
    page.screenshot(path=report / "home.png")
    print("PASS login, focus and home", status["version"], status["slot"],
          status["lamp_power"], view["on"], view["brightness"], view["cct_k"], flush=True)
    return page, api, status


def installation_target(path, data, status):
    check(status["authenticated"], "administrator session required")
    if path.suffix.lower() == ".xhota":
        image = ota.signed_image(data)
        check(status.get("signed_ota") is True and
              status.get("dev_board") is ota.board_type(ota.image_version(image)),
              "signed OTA unavailable or board mismatch")
    else:
        check(path.suffix.lower() == ".bin", "select a .xhota package or a permitted .bin image")
        # A raw file must be chosen explicitly. Never strip a failed signed package.
        legacy = "signed_ota" not in status
        image = ota.upload_body(data, status, legacy_bin=legacy, developer_bin=not legacy)
    check(len(image) <= status["capacity"] and image[176:208].hex() != status["image"],
          "oversized or duplicate image")
    return image


def install(page, before, path, report):
    data = path.read_bytes()
    image = installation_target(path, data, before)
    version = ota.image_version(image)
    page.click("#manage")
    page.click("#firmware")
    with page.expect_file_chooser() as selected:
        page.click("#choose")
    selected.value.set_files({"name": path.name, "buffer": data, "mimeType": "application/octet-stream"})
    page.locator("#install:enabled").wait_for()
    page.screenshot(path=report / "selected.png")
    ip, mac, active = identify()
    check(page.url == "http://" + ip + "/" and
          all(active[key] == before[key] for key in ("ip", "boot", "image", "slot", "target")),
          "device or running image changed")
    print("Starting browser OTA", version, len(data), "bytes", before["target"], flush=True)
    page.click("#install")
    page.get_by_text(re.compile(r"^(固件更新成功|Firmware updated)$")).wait_for(timeout=275000)
    page.screenshot(path=report / "success.png")
    result_ip, result_mac, after = identify()
    check(ip == result_ip and mac == result_mac and after["version"] == version
          and after["boot"] != before["boot"] and after["slot"] == before["target"]
          and after["image"] == image[176:208].hex(), "post-OTA identity mismatch")
    print("PASS browser OTA + boot, MAC, slot, version and image", after["slot"], version,
          after["image"][:12], flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--install", type=Path, help="upload .xhota or an explicitly permitted .bin via the firmware page")
    parser.add_argument("--desktop", action="store_true")
    args = parser.parse_args()
    from playwright.sync_api import sync_playwright

    report = Path(tempfile.mkdtemp(prefix="xuanhui-board-"))
    print("XuanHui screenshots:", report, flush=True)
    viewport = dict(width=1440, height=900) if args.desktop else dict(width=390, height=844)
    with sync_playwright() as automation:
        browser = automation.chromium.launch(args=["--no-proxy-server"])
        api = None
        try:
            page, api, before = login(browser, viewport, report)
            if args.install:
                install(page, before, args.install, report)
                api = None  # Reboot invalidates the old session.
                page.context.close()
                page, api, after = login(browser, viewport, report)
                check(after["lamp_power"] == before["lamp_power"] and dark(api("light")),
                      "check power settings or lamp output after restart")
                print("PASS retained lamp settings, EN low and PWM 0/0")
        finally:
            if api:
                with suppress(*ota.NETWORK_ERRORS, RuntimeError):
                    api("logout", {})
            browser.close()


if __name__ == "__main__":
    main()
