"""Compare periph2 setup-hotspot scans over ESP USB serial and wired ADB."""

import argparse
from contextlib import contextmanager
from dataclasses import dataclass, field
from enum import Enum
import errno
import json
import os
import re
import secrets
import select
import subprocess
import sys
from time import monotonic, sleep

import usb


VERSION_SUFFIX = "-ble-periph2-diag-usb"
BASELINE_SECONDS = 10
RECOVERY_SECONDS = 8
SCAN_TIMEOUT = 20
PHONE_INTERVAL = 0.75
LINE_LIMIT = 4096
ADB = ("adb", "-d", "shell", "cmd", "wifi", "status")
ANSI = re.compile(rb"\x1b\[[0-9;]+m")
TRACE = re.compile(rb"[IWE] \([0-9]+\) (xh_scan_diag|xh_ble_lab): (.*)")
SCAN_TRACE = re.compile(
    rb"(?:wifi-start|wifi-done|http-reply-done) rc=-?[0-9]{1,10} n=[0-9]{1,10}"
    rb"(?: internal=[0-9]{1,10}/[0-9]{1,10}/[0-9]{1,10} http_hwm=[0-9]{1,10})?"
)
AP_TRACE = re.compile(rb"(?:ap-join aid=[0-9]{1,5}|ap-leave aid=[0-9]{1,5} reason=[0-9]{1,5})")
BOOT_TRACE = re.compile(
    rb"boot reset=(?:power-on|software|panic|interrupt-wdt|task-wdt|wdt|brownout|usb|"
    rb"power-glitch|cpu-lockup|other)\([0-9]{1,3}\)"
)


class ScanError(Exception):
    """An error safe to show without raw serial or ADB data."""


def matching_reply(line, ticket):
    parts = line.rstrip(b"\r").split(b" ", 2)
    if parts[:2] != [b"XH1", ticket]:
        return None
    try:
        value = json.loads(parts[2].decode("ascii"))
    except (IndexError, ValueError, RecursionError):
        raise ScanError("Invalid matching USB reply; command will not be repeated.") from None
    if (not isinstance(value, dict) or type(value.get("ok")) is not bool
            or not isinstance(value.get("boot"), str) or not re.fullmatch(r"[0-9a-f]{8}", value["boot"])):
        raise ScanError("Invalid matching USB reply; command will not be repeated.")
    return value


def diagnostic(line):
    match = TRACE.fullmatch(ANSI.sub(b"", line.rstrip(b"\r")))
    if match and match[1] == b"xh_scan_diag":
        body = match[2]
        if any(pattern.fullmatch(body) for pattern in (SCAN_TRACE, AP_TRACE, BOOT_TRACE)):
            return body.decode("ascii")
    elif match:
        if match[2].startswith(b"connected "):
            return "BLE connection observed"
        if re.fullmatch(rb"host reset reason=-?[0-9]{1,10}", match[2]):
            return "BLE host reset observed"
    return None


@dataclass(frozen=True)
class Status:
    version: str
    slot: str
    setup: bool
    ssid: str | None = field(repr=False)
    clients: int


class Board:
    def __init__(self, wire, *, trace=False):
        self.wire, self.trace = wire, trace
        self.started = monotonic()
        self.boot, self.ticket, self.reply = None, None, None
        self.usable = True
        self.partial, self.discard = b"", False
        self.arm_on_reply, self.arm_active, self.arm_event = False, False, None
        self.ap_changed = False

    def line(self, line):
        if self.ticket is not None:
            reply = matching_reply(line, self.ticket)
            if reply is not None:
                if self.boot is not None and reply["boot"] != self.boot:
                    self.usable = False
                    raise ScanError("Board boot changed; stopped without issuing another scan.")
                if self.reply is not None:
                    raise ScanError("Duplicate matching USB reply; command will not be repeated.")
                self.boot, self.reply = reply["boot"], reply
                if self.arm_on_reply and reply["ok"]:
                    self.arm_active, self.arm_event = True, None
                    self.ap_changed = False
                    self.arm_on_reply = False
                return
        event = diagnostic(line)
        if event is not None and self.boot is not None:
            if event.startswith("BLE "):
                if not self.arm_active:
                    return
                self.arm_event = event
            if event.startswith("ap-"):
                self.ap_changed = True
            if self.trace:
                print(f"  +{monotonic() - self.started:.2f}s ESP {event}", flush=True)
            if event.startswith("boot "):
                self.usable = False
                raise ScanError("Board boot marker seen; stopped without issuing another scan.")

    def check_arm(self, *, baseline=False):
        if self.arm_event is not None:
            raise ScanError(f"Advertising-only phase inconclusive: {self.arm_event}.")
        if baseline and self.ap_changed:
            raise ScanError("Setup-hotspot clients changed during baseline; no scan sent for this phase.")

    def poll(self, *, block=True):
        try:
            waiting = self.wire.in_waiting
            if not block and not waiting:
                return False
            data = self.wire.read(max(1, min(LINE_LIMIT, waiting)))
        except OSError:
            self.usable = False
            raise ScanError("ESP USB serial read failed; no reconnect attempted.") from None
        *lines, tail = data.split(b"\n")
        error = None
        for line in lines:
            complete = self.partial + line if not self.discard else None
            self.partial, self.discard = b"", False
            if complete is not None and len(complete) <= LINE_LIMIT:
                try:
                    self.line(complete)
                except ScanError as exc:
                    if not self.usable:
                        raise
                    error = exc  # Still process following lines, including reboot markers.
        if not self.discard:
            if len(self.partial) + len(tail) <= LINE_LIMIT:
                self.partial += tail
            else:
                self.partial, self.discard = b"", True
        if error is not None:
            raise error
        return bool(data)

    def drain(self):
        # Catch queued reboot/contamination evidence before writing or closing an arm.
        # Bound reads even on a noisy port.
        for _ in range(8):
            if not self.poll(block=False):
                break

    def command(self, name, *, timeout=3, during=None, start_arm=False):
        if not self.usable:
            raise ScanError("ESP USB session is no longer usable.")
        self.drain()
        if name == "scan":
            self.check_arm(baseline=True)
        self.ticket, self.reply = secrets.token_hex(4).encode("ascii"), None
        self.arm_on_reply = start_arm
        try:
            message = b"XH1 " + self.ticket + b" " + name.encode("ascii") + b"\n"
            try:
                if self.wire.write(message) != len(message):
                    raise OSError("short write")
            except OSError:
                self.usable = False
                raise ScanError("ESP USB serial write failed; command will not be repeated.") from None
            end = monotonic() + timeout
            while self.reply is None and monotonic() < end:
                if during is not None:
                    during()
                self.poll()
            if self.reply is None:
                raise ScanError(f"No matching USB reply to {name}; command will not be repeated.")
            return self.reply
        finally:
            self.ticket, self.reply = None, None
            self.arm_on_reply = False

    def status(self):
        reply = self.command("status")
        version, slot, setup, clients = (reply.get(k) for k in ("version", "slot", "setup", "clients"))
        if not reply["ok"] or not isinstance(version, str) or not version.endswith(VERSION_SUFFIX):
            raise ScanError("Expected the periph2 USB diagnostic firmware.")
        if (not isinstance(slot, str) or not re.fullmatch(r"(?:factory|ota_[0-9]{1,2})", slot)
                or type(setup) is not bool or type(clients) is not int or clients < -1):
            raise ScanError("Invalid USB status fields.")
        ssid = reply.get("ssid") if setup else None
        if setup and (not isinstance(ssid, str) or not re.fullmatch(r"XuanHui-[A-Fa-f0-9]{4}", ssid)):
            raise ScanError("Board did not report its expected setup hotspot.")
        # Display the known image family if the prefix is not a plain release version.
        if not re.fullmatch(r"[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}" + VERSION_SUFFIX, version):
            version = VERSION_SUFFIX[1:]
        return Status(version, slot, setup, ssid, clients)

    def advertise(self, enabled, *, start_arm=False):
        kind = "on" if enabled else "off"
        reply = self.command(f"adv-{kind}", start_arm=start_arm)
        if not reply["ok"] or reply.get("adv") is not enabled or type(reply.get("links")) is not int or reply["links"] != 0:
            raise ScanError(f"Board did not confirm advertising {kind} with zero BLE links.")


class NativeWire:
    def __init__(self, fd):
        self.fd = fd

    @property
    def in_waiting(self):
        return LINE_LIMIT if select.select([self.fd], [], [], 0)[0] else 0

    def read(self, size):
        if not select.select([self.fd], [], [], 0.08)[0]:
            return b""
        try:
            data = os.read(self.fd, size)
        except BlockingIOError:
            return b""
        if not data:
            raise OSError(errno.EIO, "USB serial disconnected")
        return data

    def write(self, data):
        if not select.select([], [self.fd], [], 1)[1]:
            raise OSError(errno.ETIMEDOUT, "USB serial not writable")
        return os.write(self.fd, data)  # Never retry an ambiguous or short write.


@contextmanager
def open_macos_wire(port):
    import fcntl
    import termios
    import tty

    # pyserial's two modem-control ioctls can reset ESP32-C3 native USB on
    # macOS even when setting both line values to False. Issue neither ioctl.
    fd = os.open(port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        sleep(0.8)  # Let the callout connection settle before the first request.
        try:
            attrs = termios.tcgetattr(fd)
            tty.cfmakeraw(attrs)
            attrs[2] = ((attrs[2] | termios.CLOCAL | termios.CREAD)
                        & ~(termios.HUPCL | getattr(termios, "CRTSCTS", 0)))
            attrs[4] = attrs[5] = termios.B115200
            termios.tcsetattr(fd, termios.TCSANOW, attrs)
        except termios.error:
            raise ScanError("Could not configure ESP USB serial without modem-control requests.") from None
        yield NativeWire(fd)
    finally:
        os.close(fd)


@contextmanager
def open_board(port):
    try:
        if port is None:
            ports = usb.esp_ports()
            if len(ports) != 1:
                raise ScanError("Expected exactly one ESP USB serial port, or pass --port explicitly.")
            port = ports[0]
        usb.validate_port(port)
    except (ValueError, OSError):
        raise ScanError("Expected a connected ESP USB /dev/cu.usbmodem… serial port.") from None
    try:
        if sys.platform == "darwin":
            with open_macos_wire(port) as wire:
                yield wire
            return
        import serial
        ser = serial.Serial(port=None, baudrate=115200, timeout=0.08, write_timeout=1, exclusive=True)
        ser.dtr = ser.rts = False
        ser.port = port
        with ser:
            yield ser
    except ImportError:
        raise ScanError("pyserial is required; use the RAM study Python environment.") from None
    except OSError:
        raise ScanError("Could not use ESP USB serial; close any serial monitor and check the cable.") from None


class Wifi(Enum):
    HOTSPOT = "hotspot"
    DISCONNECTED = "disconnected"
    OTHER = "other-wifi"
    UNKNOWN = "unknown"


def wifi_association(text, ssid):
    def network(name):
        if name.startswith('"') or name.endswith('"'):
            if len(name) < 2 or not (name.startswith('"') and name.endswith('"')):
                return Wifi.UNKNOWN
            name = name[1:-1]
        if name.strip().lower() in ("", "<unknown ssid>", "<none>", "<redacted>", "null", "unknown"):
            return Wifi.UNKNOWN
        return Wifi.HOTSPOT if name == ssid else Wifi.OTHER

    # AOSP reports the primary interface's summary followed by WifiInfo. Also accept
    # WifiInfo-only output, but require a known state before interpreting its SSID.
    summary, info = set(), set()
    for line in text.splitlines():
        line = line.lstrip()
        connected = re.fullmatch(r"Wi-?Fi is connected to(?:\s*:\s*|[ \t])(.*)", line, re.I)
        if connected:
            summary.add(network(connected[1]))
        elif re.fullmatch(r"Wi-?Fi is (?:not connected|disconnected|disabled)\s*", line, re.I):
            summary.add(Wifi.DISCONNECTED)
        elif line.lower().startswith("wifiinfo:"):
            name = re.match(r"WifiInfo:\s*SSID:\s*(.*?),\s*BSSID:", line, re.I)
            state = re.search(r",\s*Supplicant state:\s*([a-z_]+)(?:,|$)", line, re.I)
            if state and state[1].upper() in ("DISCONNECTED", "INACTIVE", "INTERFACE_DISABLED"):
                info.add(Wifi.DISCONNECTED)
            elif state and name and state[1].upper() == "COMPLETED":
                info.add(network(name[1]))
            else:
                info.add(Wifi.UNKNOWN)
    values = summary or info
    return values.pop() if len(values) == 1 else Wifi.UNKNOWN


def adb_wifi(ssid):
    try:
        result = subprocess.run(ADB, capture_output=True, text=True, errors="replace", timeout=1.0, check=False)
    except FileNotFoundError:
        raise ScanError("adb was not found; use Android platform-tools and authorized USB debugging.") from None
    except (OSError, subprocess.TimeoutExpired):
        return Wifi.UNKNOWN
    return wifi_association(result.stdout, ssid) if result.returncode == 0 else Wifi.UNKNOWN


class PhoneMonitor:
    def __init__(self, ssid, started):
        self.ssid, self.started = ssid, started
        self.samples, self.next = [], 0

    def poll(self, *, force=False):
        now = monotonic()
        if force or now >= self.next:
            self.next = now + PHONE_INTERVAL
            state = adb_wifi(self.ssid)
            if not self.samples or state != self.samples[-1]:
                print(f"  +{monotonic() - self.started:.2f}s phone={state.value}", flush=True)
            self.samples.append(state)
            return state
        return None

    def watch(self, board, seconds, *, baseline=False):
        end = monotonic() + seconds
        while True:
            final = monotonic() >= end
            state = self.poll(force=final)
            if baseline:
                board.check_arm(baseline=True)
                if state not in (None, Wifi.HOTSPOT):
                    raise ScanError("No stable setup-hotspot baseline; no scan sent for this phase.")
            if final:
                return
            board.poll()

    def report(self):
        print("  Phone samples: " + ", ".join(f"{state.value}={self.samples.count(state)}" for state in Wifi),
              flush=True)
        lost = max((i for i, state in enumerate(self.samples) if state in (Wifi.DISCONNECTED, Wifi.OTHER)), default=-1)
        if lost >= 0:
            returned = Wifi.HOTSPOT in self.samples[lost + 1:]
            print("  Hotspot association loss observed; " + ("return observed." if returned else "no return observed."),
                  flush=True)
        elif Wifi.UNKNOWN in self.samples:
            print("  No confirmed hotspot loss; unknown samples leave gaps.", flush=True)
        else:
            print("  No hotspot loss observed in the samples; shorter drops may be missed.", flush=True)


def check_setup(status, *, ssid=None, check_clients=True):
    if not status.setup or (ssid is not None and status.ssid != ssid):
        raise ScanError("Board is not on the original unconfigured setup hotspot.")
    if check_clients and status.clients != 1:
        raise ScanError("Could not confirm exactly one setup-hotspot client.")


def client_count(status):
    return str(status.clients) if status.clients != -1 else "unavailable"


def restore_adv(board, ssid):
    try:
        check_setup(board.status(), ssid=ssid, check_clients=False)
        board.advertise(True)
    except ScanError as exc:
        print(f"Advertising restoration not confirmed: {exc}", file=sys.stderr, flush=True)
        return False
    print("Advertising restored to on (zero BLE links).", flush=True)
    return True


def compare(board, initial, phases):
    check_setup(initial)
    if adb_wifi(initial.ssid) != Wifi.HOTSPOT:
        raise ScanError("Use one authorized wired ADB phone and confirm it is on this board's setup hotspot.")
    needs_restore, restored = False, True
    try:
        for number, enabled in enumerate(phases, 1):
            # The switch might take effect even if its reply is lost.
            needs_restore |= not enabled
            board.advertise(enabled, start_arm=True)
            if enabled:
                needs_restore = False
            print(f"Phase {number}: advertising {'on' if enabled else 'off'}, zero BLE links; checking {BASELINE_SECONDS}s baseline.",
                  flush=True)
            phone = PhoneMonitor(initial.ssid, board.started)
            phone.watch(board, BASELINE_SECONDS, baseline=True)
            status = board.status()
            check_setup(status, ssid=initial.ssid)
            if phone.poll(force=True) != Wifi.HOTSPOT:
                raise ScanError("Phone association was not confirmed just before scan; no scan sent for this phase.")
            board.drain()
            board.check_arm(baseline=True)
            print(f"  +{monotonic() - board.started:.2f}s Setup-hotspot clients before scan: "
                  f"{client_count(status)}. Sending one scan.", flush=True)
            phone.samples.clear()
            phone.next = 0
            problem = None
            try:
                reply = board.command("scan", timeout=SCAN_TIMEOUT, during=phone.poll)
                http = reply.get("http")
                if not reply["ok"] or type(http) is not int or http != 200:
                    detail = f" (HTTP {http})" if type(http) is int and 100 <= http <= 599 else ""
                    raise ScanError(f"Board did not confirm a successful scan{detail}; no retry.")
                print("  Scan reply: HTTP 200.", flush=True)
            except ScanError as exc:
                if not board.usable:
                    raise
                problem = exc
            print(f"  Checking {RECOVERY_SECONDS}s recovery.", flush=True)
            phone.watch(board, RECOVERY_SECONDS)
            phone.report()
            board.check_arm()
            if problem is not None:
                raise problem
            status = board.status()
            board.drain()
            board.check_arm()
            board.arm_active = False
            print(f"  Setup-hotspot clients after recovery: {client_count(status)}.", flush=True)
            if phone.samples[-1] != Wifi.HOTSPOT:
                raise ScanError("Phone was not confirmed on the hotspot at the end of recovery; not forcing reconnection.")
            check_setup(status, ssid=initial.ssid)
    finally:
        board.arm_active = False
        if needs_restore:
            restored = restore_adv(board, initial.ssid)
    if not restored:
        raise ScanError("Study ended without confirming advertising restoration.")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    status = commands.add_parser("status", help="Read the ESP USB diagnostic status only")
    study = commands.add_parser("compare", help="Run one scan each with advertising on/off/on")
    for command in (status, study):
        command.add_argument("--port", help="ESP /dev/cu.usbmodem… port (auto-select if there is exactly one)")
    study.add_argument("--adv", choices=("on", "off"), help="Run only this advertising phase")
    args = parser.parse_args(argv)
    try:
        with open_board(args.port) as wire:
            board = Board(wire, trace=args.command == "compare")
            initial = board.status()
            print(f"Board: version={initial.version} slot={initial.slot} boot={board.boot} "
                  f"setup={str(initial.setup).lower()} clients={client_count(initial)}", flush=True)
            if args.command == "compare":
                compare(board, initial, (args.adv == "on",) if args.adv else (True, False, True))
                print("Comparison complete. These observations do not establish the cause of any loss.", flush=True)
    except ScanError as exc:
        print(f"Stopped: {exc}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("Interrupted; no scan retried.", file=sys.stderr)
        return 130
    return 0


if __name__ == "__main__":
    sys.exit(main())
