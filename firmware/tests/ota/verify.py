#!/usr/bin/python3
"""Acceptance checks on the locally bound XuanHui."""

import argparse
import http.client
import json
from pathlib import Path
import socket
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
import ota


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def post(ip, image, token, expected, *, header=True, length=None):
    conn = http.client.HTTPConnection(ip, timeout=30)
    try:
        conn.putrequest("POST", "/api/ota")
        conn.putheader("Connection", "close")
        conn.putheader("Content-Type", "application/octet-stream")
        conn.putheader("Content-Length", str(len(image) if length is None else length))
        if token:
            conn.putheader("X-XH-Session", token)
        if header:
            conn.putheader("X-XH-Request", "1")
        conn.endheaders(image)
        if length is not None:
            # End the write half early and still read the device's response.
            conn.sock.shutdown(socket.SHUT_WR)
        reply = conn.getresponse()
        require(reply.status == expected, f"expected HTTP {expected}, received {reply.status}")
        return reply.read(2048)
    finally:
        conn.close()


def verify_same_boot(ip, boot, token):
    status = ota.api(ip, "status", token=token)
    for name in ("boot", "image", "slot", "target", "valid"):
        require(status[name] == boot[name], f"{name} changed after a rejected upload")
    require(status["authenticated"], "management session did not recover")


def verify_light(ip, token, before):
    fields = ("on", "brightness", "cct_k")
    for _ in range(20):
        current = ota.api(ip, "light", token=token)
        if (all(current[key] == before[key] for key in fields) and
                current["output"]["active"] == before["output"]["active"] and
                not current["fading"] and not current["pending"]):
            return
        time.sleep(0.2)
    raise RuntimeError("lighting target or output did not recover")


def contract(ip, boot, token, image, *, interrupted_only=False):
    before = ota.api(ip, "light", token=token)
    if interrupted_only:
        require(before["on"] and before["output"]["active"] and not before["fading"],
                "wait for the sample to be lit and stable")
    else:
        require(not before["on"] and not before["output"]["active"],
                "run the full contract with the lamp off")
        post(ip, image[:288], "", 401)
        post(ip, image[:288], token, 403, header=False)
        wrong_chip = bytearray(image[:288])
        wrong_chip[12] ^= 1
        post(ip, wrong_chip, token, 400)
        wrong_project = bytearray(image[:288])
        wrong_project[80] ^= 1
        post(ip, wrong_project, token, 400)
        wrong_version = bytearray(image[:288])
        wrong_version[48] = ord("/")
        post(ip, wrong_version, token, 400)
        post(ip, image[:288], token, 413, length=boot["capacity"] + 1)
        corrupt = image[:-1] + bytes([image[-1] ^ 1])
        post(ip, corrupt, token, 400)
        verify_same_boot(ip, boot, token)
        print("PASS anonymous, missing request header, chip, project, version, capacity and image integrity")

    # Send enough to reach esp_ota_begin/write, then intentionally withhold the rest.
    for _ in range(1 if interrupted_only else 2):
        post(ip, image[:8192], token, 408, length=len(image))
        verify_same_boot(ip, boot, token)
        verify_light(ip, token, before)
    print("PASS interrupted upload, lock release, boot and lighting state")


def lit_interrupt(ip, boot, token, image):
    started_off = not ota.api(ip, "light", token=token)["on"]
    observed_on = False
    try:
        if started_off:
            print("Waiting up to 60 seconds for one local wheel press", flush=True)
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline:
            state = ota.api(ip, "light", token=token)
            observed_on |= state["on"]
            if state["on"] and state["output"]["active"] and not state["fading"]:
                return contract(ip, boot, token, image, interrupted_only=True)
            time.sleep(0.4)
        raise RuntimeError("no stable live output observed while waiting for a wheel press")
    finally:
        if started_off and observed_on:
            ota.api(ip, "light", {"on": False}, token)


def rollback(ip, mac, before, token, image):
    require(not ota.api(ip, "light", token=token)["on"], "run rollback with the lamp off")
    require(json.loads(post(ip, image, token, 200))["accepted"], "fault image was not accepted")
    post(ip, image[:288], token, 409)
    print("PASS duplicate upload during pending restart")
    deadline = time.monotonic() + 90
    while time.monotonic() < deadline:
        time.sleep(1)
        try:
            after = ota.api(ip, "status", timeout=3)
        except ota.NETWORK_ERRORS:
            continue
        if after["boot"] == before["boot"] or not after["valid"]:
            continue
        require(ota.mac_at(ip) == mac and after["slot"] == before["slot"] and
                after["image"] == before["image"], "device did not boot the previous image")
        print(f"PASS rollback into verified {after['slot']} ({after['version']})")
        return
    raise RuntimeError("previous image did not confirm after rollback")


def dark_lamp_preferences(ip, token):
    state = ota.api(ip, "light", token=token)
    output = state["output"]
    require(not state["on"] and not output["en"] and not output["active"] and
            output["warm_count"] == output["cool_count"] == 0, "lamp outputs are not fully off")
    return state["brightness"], state["cct_k"]


def no_lamp(ip, mac, boot, token, password, image):
    preferences = dark_lamp_preferences(ip, token)
    lamp_power = ota.api(ip, "status", token=token)["lamp_power"]
    require(json.loads(post(ip, image, token, 200))["accepted"], "update was not accepted")
    ota.verify_boot(ip, mac, boot, image)
    token = ota.api(ip, "login", {"password": password}, timeout=15)["token"]
    try:
        require(ota.api(ip, "status", token=token)["lamp_power"] == lamp_power,
                "lamp power preferences changed after update")
        for _ in range(3):
            require(dark_lamp_preferences(ip, token) == preferences, "lighting preferences changed after update")
            time.sleep(0.25)
        print("PASS verified OTA boot, retained preferences, EN low, PWM 0/0")
    finally:
        ota.api(ip, "logout", {}, token, timeout=3)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("case", choices=("contract", "lit-interrupt", "rollback", "no-lamp"),
                        help="no-lamp requires the operator to physically disconnect the lamp board before running")
    parser.add_argument("image", type=Path, help="built application image; for rollback use an isolated failing build")
    args = parser.parse_args()
    image = args.image.read_bytes()
    require(len(image) > 8192 and ota.image_version(image), "invalid XuanHui image")
    bound = json.loads(ota.DEVICE.read_text())
    ip = bound["ip"]
    boot = ota.api(ip, "status")
    require(boot["configured"] and boot["valid"] and not boot["connecting"] and
            len(image) <= boot["capacity"] and ota.mac_at(ip) == bound["mac"], "Hub binding or slot mismatch")
    password = ota.keychain(bound["mac"], False)
    token = ota.api(ip, "login", {"password": password}, timeout=15)["token"]
    try:
        if args.case == "rollback":
            require(boot["image"] != image[176:208].hex(), "fault image must differ from the running image")
            rollback(ip, bound["mac"], boot, token, image)
        elif args.case == "lit-interrupt":
            lit_interrupt(ip, boot, token, image)
        elif args.case == "no-lamp":
            no_lamp(ip, bound["mac"], boot, token, password, image)
        else:
            contract(ip, boot, token, image)
    finally:
        try:
            ota.api(ip, "logout", {}, token, timeout=3)
        except (RuntimeError, *ota.NETWORK_ERRORS):
            pass


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, http.client.HTTPException, ValueError, KeyError) as error:
        sys.exit(f"OTA verification failed: {error}")
