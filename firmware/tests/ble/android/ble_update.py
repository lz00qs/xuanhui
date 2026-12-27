#!/usr/bin/env python3
"""Upload one signed XuanHui image via a bonded Android BLE probe, then verify boot."""

import argparse
from dataclasses import dataclass
import json
from pathlib import Path
import re
import struct
import sys
import time

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent), str(HERE.parents[2])]
import ota
from probe import OTA_BATCH, Probe
from xh_ble import State


STATUS = struct.Struct("<BBBB6I32s4B")
IDLE, STARTING, RECEIVING, VERIFYING, ACCEPTED, FAILED = range(6)
ERRORS = ("none", "cancelled", "timeout", "signature", "busy", "image_header",
          "write", "integrity", "boot_partition", "resources")
SLOT_BYTES = 1740800
SAMPLE_STEP = 128 * 1024


class Failure(Exception):
    """Only fixed diagnostic codes, never device addresses, credentials or paths."""


class BoardRejected(Failure):
    """An explicit error from the OTA worker, distinct from a lost response."""


def require(ok, reason):
    if not ok:
        raise Failure(reason)


def reason(exc):
    if isinstance(exc, Failure):
        return str(exc)
    if isinstance(exc, RuntimeError) and re.fullmatch(
            r"(?:ota_[a-z_]+(?:[0-9]+)?|not_bonded|bond_restore_timeout|bad_bond_state|"
            r"wrong_peer|wrong_identity|service_missing|"
            r"service_changed_reconnect|disconnected|bluetooth_disabled|link_indeterminate)", str(exc)):
        return str(exc)
    return type(exc).__name__


@dataclass(frozen=True)
class Status:
    state: int
    error: int
    slot: int
    processed: int
    total: int
    free_heap: int
    min_heap: int
    largest: int
    stack_free: int
    elf: bytes
    valid: int
    dev: int

    @classmethod
    def decode(cls, raw):
        require(len(raw) == STATUS.size, "status_length")
        protocol, *fields, r1, r2 = STATUS.unpack(raw)
        s = cls(*fields)
        require(protocol == 1 and r1 in (0, 2, 3) and not r2 and s.state <= FAILED
                and s.error < len(ERRORS) and (s.state == FAILED) == bool(s.error)
                and s.slot in (16, 17)
                and s.valid <= 1 and s.dev <= 2 and s.processed <= s.total <= SLOT_BYTES,
                "invalid_status")
        return s

    def check_error(self):
        if self.state == FAILED:
            raise BoardRejected("board_" + ERRORS[self.error])


def image_metadata(image):
    version = ota.image_version(image)
    try:
        kind = ota.board_type(version)
    except RuntimeError as error:
        raise Failure("unsupported_build") from error
    elf = image[176:208]
    require(len(image) <= SLOT_BYTES and elf not in (bytes(32), b"\xff" * 32), "bad_image")
    return {"lamp": 0, "dev": 1, "app-test": 2}[kind], elf


class Upload:
    def __init__(self, address, phone_factory, verbose):
        self.address, self.phone_factory, self.verbose = address, phone_factory, verbose
        self.start = time.monotonic()
        self.report = {"pass": False, "stage": "files", "samples": [], "confirmed_bytes": 0,
                       "commit_sent": False, "commit_ack": False, "accepted": False}

    def elapsed(self):
        return round(time.monotonic() - self.start, 3)

    def sample(self, s):
        row = {"elapsed_s": self.elapsed(), "stage": self.report["stage"], "state": s.state,
               "error": s.error, "processed": s.processed, "total": s.total,
               "free_heap": s.free_heap, "min_heap": s.min_heap, "largest": s.largest,
               "stack_free": s.stack_free}
        self.report["samples"].append(row)
        if self.verbose:
            print(json.dumps(row), file=sys.stderr, flush=True)

    def connect(self, phone):
        require(not State.decode(phone.open(self.address)).on, "light_on")
        mtu = phone.ota_mtu()
        require(type(mtu) is int and 104 <= mtu <= 517, "invalid_mtu")
        s = Status.decode(phone.ota_status())
        self.sample(s)
        require(s.dev == self.dev, "device_build_mismatch")
        return s, mtu

    def wait(self, phone, expected, *, commit=False):
        # An ATT acknowledgement can precede the worker's actual flash write.
        deadline = time.monotonic() + 30
        previous = self.report["confirmed_bytes"]
        while True:
            s = Status.decode(phone.ota_status())
            if s.state == FAILED:
                self.sample(s)
                s.check_error()
            require(s.elf == self.before.elf and s.slot == self.before.slot and s.dev == self.dev,
                    "running_image_changed")
            require(s.total == self.size or (s.state == STARTING and not s.total), "size_mismatch")
            require(previous <= s.processed <= expected, "unexpected_progress")
            previous = s.processed
            if commit:
                if s.state == ACCEPTED:
                    return s
                require(s.state in (RECEIVING, VERIFYING), "unexpected_commit_state")
            else:
                if s.state == RECEIVING and s.processed == expected:
                    return s
                require(s.state == RECEIVING or (not expected and s.state == STARTING),
                        "unexpected_transfer_state")
            require(time.monotonic() < deadline, "worker_timeout")
            time.sleep(0.1)

    def transfer(self, phone, header, image):
        r = self.report
        r["stage"] = "connect"
        self.before, r["mtu"] = self.connect(phone)
        require(self.before.elf == self.current, "current_elf_mismatch")
        require(self.before.state in (IDLE, FAILED), "already_updating")
        # A USB-provisioned slot can lack OTA metadata. The new slot must be valid.
        r["from_valid"] = bool(self.before.valid)
        r["from_slot"] = self.before.slot - 16
        r["stage"] = "start"
        phone.ota_command(header)
        try:
            self.sample(self.wait(phone, 0))
            r["stage"] = "transfer"
            started = time.monotonic()
            for offset in range(0, self.size, OTA_BATCH):
                batch = image[offset:offset + OTA_BATCH]
                phone.ota_data(offset, batch)
                end = offset + len(batch)
                s = self.wait(phone, end)
                r["confirmed_bytes"] = end
                if end == self.size or end % SAMPLE_STEP == 0:
                    self.sample(s)
            r["transfer_s"] = round(time.monotonic() - started, 3)
        except (Failure, RuntimeError):
            # Cancel only our acknowledged upload, on this still-connected peer.
            # A broken USB stream is closed instead of writing into an uncertain frame.
            try:
                s = Status.decode(phone.ota_status())
                if (s.elf == self.current and s.slot == self.before.slot and s.total == self.size
                        and s.state in (STARTING, RECEIVING)):
                    phone.ota_command(b"\x03")
                    r["cancel_ack"] = True
            except Exception:
                r["cancel_ack"] = False
            raise
        r["stage"] = "commit"
        r["commit_sent"] = True
        phone.ota_command(b"\x02")
        r["commit_ack"] = True
        self.sample(self.wait(phone, self.size, commit=True))
        r["accepted"] = True

    def verify_boot(self):
        r = self.report
        r["stage"] = "reconnect"
        deadline = time.monotonic() + 90
        # The board schedules a reset after accepting the image. Reconnect
        # to the same bonded public address, never re-issue the transfer.
        time.sleep(3)
        while time.monotonic() < deadline:
            try:
                with self.phone_factory() as phone:
                    after, mtu = self.connect(phone)
            except Failure:
                raise
            except Exception as exc:
                r["last_reconnect_error"] = reason(exc)
                time.sleep(1.2)
                continue
            if after.elf == self.current and after.slot == self.before.slot:
                after.check_error()
                require(after.state != IDLE, "old_image_running")
            else:
                require(after.elf == self.target, "unexpected_boot_elf")
                require(after.slot != self.before.slot, "slot_unchanged")
                after.check_error()
                require(after.state == IDLE, "unexpected_boot_state")
                if after.valid:
                    r.update({"pass": True, "stage": "verified", "to_slot": after.slot - 16,
                              "verified_mtu": mtu, "valid": True})
                    return
            time.sleep(1.2)
        raise Failure("boot_not_confirmed")

    def run(self, current_path, package_path, public_path):
        import ble_ota_sign

        require(re.fullmatch(r"(?i)(?:[0-9a-f]{2}:){5}[0-9a-f]{2}", self.address)
                and self.address.upper() not in ("00:00:00:00:00:00", "FF:FF:FF:FF:FF:FF"),
                "invalid_address")
        self.dev, self.current = image_metadata(Path(current_path).read_bytes())
        package = Path(package_path).read_bytes()
        public = ble_ota_sign.load_public(Path(public_path))
        self.report["stage"] = "verify_signature"
        image = ble_ota_sign.verify(package, public)
        dev, self.target = image_metadata(image)
        require(dev == self.dev, "package_build_mismatch")
        require(self.target != self.current, "identical_elf")
        self.size = len(image)
        self.report.update({"image_bytes": self.size, "dev_no_pd": dev == 1, "app_test": dev == 2})
        self.report["stage"] = "probe"
        try:
            with self.phone_factory() as phone:
                self.transfer(phone, package[:ble_ota_sign.MANIFEST_SIZE], image)
                # Keep the authenticated owner connected until the scheduled reset.
                time.sleep(2)
        except Exception as exc:
            if not self.report["commit_sent"] or isinstance(exc, BoardRejected):
                raise
            self.report["commit_warning"] = reason(exc)
        self.verify_boot()


def update(address, current_path, package_path, public_path, *, phone_factory=Probe, verbose=False):
    """Return a redacted report. Only a verified boot sets report['pass']."""
    job = Upload(address, phone_factory, verbose)
    try:
        job.run(current_path, package_path, public_path)
    except Exception as exc:
        job.report["failure"] = reason(exc)
    job.report["elapsed_s"] = job.elapsed()
    return job.report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--android", required=True, help="已配对目标板的公开 BLE 地址")
    parser.add_argument("--current", required=True, type=Path, help="当前运行的原始应用 .bin")
    parser.add_argument("--package", required=True, type=Path, help="目标应用的签名 .xhota 包")
    parser.add_argument("--public", required=True, type=Path, help="可信 Ed25519 公钥 PEM")
    parser.add_argument("--output", type=Path, help="保存到新的脱敏 JSON 文件，默认输出到标准输出")
    args = parser.parse_args()
    try:
        output = args.output.open("x", encoding="utf-8") if args.output else None
    except OSError:
        parser.error("无法创建结果文件，请使用可写的新路径")
    try:
        report = update(args.android, args.current, args.package, args.public, verbose=True)
        print(json.dumps(report, indent=2), file=output or sys.stdout)
    finally:
        if output:
            output.close()
    if report["pass"]:
        print("BLE OTA 换槽、镜像与启动确认通过。", file=sys.stderr)
        return 0
    print(f"BLE OTA 未通过（{report['stage']}，{report['failure']}）。请先核对运行镜像，勿重复上传。", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
