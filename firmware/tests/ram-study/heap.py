#!/usr/bin/env python3
"""Sample XuanHui HomeKit heap and task stack metrics on an isolated lab LAN.

The console uses plain HTTP. Use only a dedicated, configured lab device whose
IPv4 you have checked. Login can replace an existing browser admin session.
"""

import argparse
from contextlib import contextmanager, nullcontext
import csv
from dataclasses import dataclass
import getpass
import hashlib
import http.client
import ipaddress
import json
import math
from pathlib import Path
import re
import sys
import time
import warnings


MODEL = "XH-HUB-01"
PROJECTS = {b"xuanhui-hub", b"xuanhui-ble-lab"}
LAB_NETWORKS = tuple(ipaddress.IPv4Network(cidr) for cidr in (
    "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16",
))
MAX_IMAGE = 4 * 1024 * 1024
MAX_REPLY = 8192
METHODS = {"status": "GET", "login": "POST", "homekit": "GET", "logout": "POST"}
METRICS = ("start_heap", "pairing_min", "free_heap", "min_heap", "largest",
           "http_stack", "worker_stack", "loop_stack", "controllers", "sessions")


class SampleError(RuntimeError):
    pass


class PinError(SampleError):
    pass


@dataclass(frozen=True)
class ImageIdentity:
    project: str
    version: str
    elf_hash: str


@dataclass(frozen=True)
class BootIdentity:
    boot_id: str
    slot: str
    ota_valid: bool


def image_identity(data):
    """Validate a standard ESP32-C3 app image and read its app descriptor."""
    invalid = SampleError("Invalid ESP32-C3 application .bin or image checksum.")
    if (not 320 <= len(data) <= MAX_IMAGE or data[0] != 0xE9 or not 1 <= data[1] <= 16
            or data[12:14] != b"\x05\x00" or data[23] != 1):
        raise invalid

    view = memoryview(data)
    end = len(data) - 32  # End of the aligned image, before the appended SHA-256.
    if hashlib.sha256(view[:end]).digest() != data[end:]:
        raise invalid
    offset, checksum = 24, 0xEF
    for index in range(data[1]):
        if offset + 8 > end:
            raise invalid
        size = int.from_bytes(data[offset + 4:offset + 8], "little")
        offset += 8
        if size % 4 or offset + size > end or (index == 0 and size < 256):
            raise invalid
        for value in view[offset:offset + size]:
            checksum ^= value
        offset += size
    checksum_offset = offset | 15
    if (checksum_offset + 1 != end or any(view[offset:checksum_offset])
            or data[checksum_offset] != checksum or data[32:36] != b"\x32\x54\xcd\xab"):
        raise invalid

    project = data[80:112].split(b"\0", 1)[0]
    version = data[48:80].split(b"\0", 1)[0]
    if (project not in PROJECTS or not re.fullmatch(rb"[a-zA-Z0-9][a-zA-Z0-9.+-]{0,30}", version)
            or version.startswith(b"load-bench-") or not any(view[176:208])):
        raise SampleError("The application .bin is not a supported XuanHui HomeKit build.")
    # /api/status reports esp_app_desc_t.app_elf_sha256, not the appended SHA-256.
    return ImageIdentity(project.decode("ascii"), version.decode("ascii"), data[176:208].hex())


def read_image(path):
    try:
        source = path.resolve(strict=True)
        if path.suffix.lower() != ".bin" or source.suffix.lower() != ".bin" or not source.is_file():
            raise SampleError("Select the application .bin file from the lab package.")
        with source.open("rb") as stream:
            data = stream.read(MAX_IMAGE + 1)
    except OSError:
        raise SampleError("Could not read the selected application .bin.") from None
    return image_identity(data)


def verify_status(status, ip, image):
    if (status.get("ip") != ip or status.get("model") != MODEL
            or status.get("project") != image.project or status.get("version") != image.version
            or status.get("image") != image.elf_hash):
        raise PinError("Device address, model or running firmware does not match the selected image.")
    if (status.get("configured") is not True or status.get("connecting") is not False
            or status.get("recovery_ap") is not False):
        raise PinError("The device is not online on its configured lab network.")
    boot = status.get("boot")
    slots = (status.get("slot"), status.get("target"))
    valid = status.get("valid")
    if (not isinstance(boot, str) or not re.fullmatch(r"[0-9a-f]{16}", boot)
            or slots not in (("ota_0", "ota_1"), ("ota_1", "ota_0")) or type(valid) is not bool):
        raise PinError("Could not verify the device boot, OTA slots or OTA state.")
    return BootIdentity(boot, slots[0], valid)


@contextmanager
def direct_http(ip):
    # Numeric IP, direct port 80, no proxy or redirect handling. Pin the TCP
    # connection as well as the boot: HTTPConnection must never reconnect and
    # then send a password/token without a new status check on that socket.
    conn = http.client.HTTPConnection(ip, 80, timeout=8)
    conn.auto_open = False
    try:
        conn.connect()
        if conn.sock.getpeername() != (ip, 80):
            raise PinError("Direct HTTP peer does not match the approved IPv4.")
        yield conn
    except (OSError, http.client.HTTPException):
        raise SampleError("The direct HTTP request timed out or failed.") from None
    finally:
        conn.close()


def json_object(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError("duplicate JSON key")
    return obj


def request(conn, endpoint, *, body=None, token=None, keep_open=False):
    headers = {"X-XH-Request": "1", "Connection": "keep-alive" if keep_open else "close"}
    if token is not None:
        headers["X-XH-Session"] = token
    if body is not None:
        headers["Content-Type"] = "application/json"
        body = json.dumps(body).encode("ascii")
    path = "/api/" + endpoint
    conn.request(METHODS[endpoint], path, body, headers)
    with conn.getresponse() as response:
        if response.status != 200:
            raise SampleError(f"{path} failed with HTTP {response.status} (no redirect or retry).")
        length = response.length
        data = response.read(MAX_REPLY + 1)
        if len(data) > MAX_REPLY or (length is not None and len(data) != length):
            raise SampleError(f"{path} returned an oversized or incomplete reply.")
    try:
        obj = json.loads(data, object_pairs_hook=json_object)
    except (ValueError, RecursionError):
        raise SampleError(f"{path} returned invalid JSON.") from None
    if not isinstance(obj, dict):
        raise SampleError(f"{path} did not return a JSON object.")
    return obj


@dataclass(frozen=True)
class Device:
    ip: str
    image: ImageIdentity
    pin: BootIdentity

    @classmethod
    def probe(cls, ip, image):
        with direct_http(ip) as conn:
            pin = verify_status(request(conn, "status"), ip, image)
        return cls(ip, image, pin)

    def call(self, endpoint, **kwargs):
        with direct_http(self.ip) as conn:
            sock = conn.sock
            pin = verify_status(request(conn, "status", keep_open=True), self.ip, self.image)
            if pin != self.pin or conn.sock is not sock:
                raise PinError("The pinned boot, slot, OTA state or HTTP connection changed.")
            return request(conn, endpoint, **kwargs)


def login(device):
    print("Use lab credentials only: login may replace a browser admin session.", file=sys.stderr)
    try:
        with warnings.catch_warnings():
            # Never accept getpass falling back to echoed stdin.
            warnings.simplefilter("error", getpass.GetPassWarning)
            password = getpass.getpass(f"Admin password for {device.ip}: ")
    except (EOFError, getpass.GetPassWarning, OSError):
        raise SampleError("An interactive terminal with a hidden password prompt is required.") from None
    if "\0" in password or not 8 <= len(password.encode("utf-8")) <= 64:
        raise SampleError("The admin password must be 8–64 UTF-8 bytes, without NUL.")
    token = device.call("login", body={"password": password}).get("token")
    if not isinstance(token, str) or not re.fullmatch(r"[0-9a-f]{48}", token):
        raise SampleError("Login did not return a valid session token.")
    return token


def metrics(reply):
    row = {}
    for key in METRICS:
        if key == "loop_stack" and key not in reply:
            # Firmware omits it when the task is absent; a blank is not zero.
            row[key] = ""
            continue
        value = reply.get(key)
        if type(value) is not int or not 0 <= value <= 0xFFFFFFFF:
            raise SampleError(f"HomeKit metric {key} is missing or not an unsigned integer.")
        row[key] = value
    return row


def collect(device, stage, samples, interval, output):
    token = login(device)
    logout = True
    try:
        fields = ("stage", "sample", "elapsed_s", "ota_valid", *METRICS)
        writer = csv.DictWriter(output, fields, lineterminator="\n")
        writer.writeheader()
        start = time.monotonic()
        for number in range(1, samples + 1):
            if number > 1:
                time.sleep(interval)
            row = metrics(device.call("homekit", token=token))
            writer.writerow(dict(stage=stage, sample=number,
                                 elapsed_s=f"{time.monotonic() - start:.3f}",
                                 ota_valid=int(device.pin.ota_valid), **row))
            output.flush()
    except PinError:
        logout = False
        print("Skipped logout after losing the device pin.", file=sys.stderr)
        raise
    finally:
        if logout:
            try:
                device.call("logout", body={}, token=token)
            except SampleError:
                print("Warning: could not confirm logout on the pinned device.", file=sys.stderr)


class CliParser(argparse.ArgumentParser):
    def error(self, _message):
        # argparse otherwise echoes invalid arguments, which may contain secrets.
        self.print_usage(sys.stderr)
        self.exit(2, "Invalid command line; use --help. Enter credentials only at the prompt.\n")


def main(argv=None):
    parser = CliParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--ip", required=True, metavar="IPv4", help="approved RFC1918 or link-local lab IPv4")
    parser.add_argument("--image", required=True, type=Path, metavar="APP.bin", help="app .bin from the lab package")
    parser.add_argument("--stage", required=True, metavar="LABEL", help="1–48 ASCII letters, digits, ., _, or -; starts with a letter or digit")
    parser.add_argument("--samples", type=int, default=10, metavar="N", help="positive sample count (default: 10)")
    parser.add_argument("--interval", type=float, default=2, metavar="SECONDS", help="delay between samples, 0–3600 s (default: 2)")
    parser.add_argument("--output", type=Path, metavar="CSV", help="new .csv file (default: stdout)")
    args = parser.parse_args(argv)
    try:
        address = ipaddress.IPv4Address(args.ip)
    except ipaddress.AddressValueError:
        address = None
    if address is None or not any(net.network_address < address < net.broadcast_address for net in LAB_NETWORKS):
        parser.error("IPv4 is outside the lab address ranges")
    if (not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._-]{0,47}", args.stage)
            or args.samples < 1 or not math.isfinite(args.interval) or not 0 <= args.interval <= 3600
            or (args.output is not None and args.output.suffix.lower() != ".csv")):
        parser.error("Invalid sampling or output settings")

    try:
        image = read_image(args.image)
        device = Device.probe(str(address), image)
        if not device.pin.ota_valid:
            print("Warning: OTA valid=false is unexpected for the A/B USB kit; "
                  "these samples do not establish a valid OTA boot.", file=sys.stderr)
        sink = (args.output.open("x", encoding="utf-8", newline="") if args.output is not None
                else nullcontext(sys.stdout))
        with sink as output:
            collect(device, args.stage, args.samples, args.interval, output)
    except SampleError as error:
        print(f"Sampling stopped: {error}", file=sys.stderr)
        return 1
    except (OSError, ValueError, RuntimeError):
        print("Sampling stopped: local input or output failed.", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("Sampling stopped: interrupted.", file=sys.stderr)
        return 130
    return 0


if __name__ == "__main__":
    sys.exit(main())
