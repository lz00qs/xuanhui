"""USB bring-up and same-device restoration for the XuanHui ESP32-C3 lab kit."""

import argparse
from contextlib import contextmanager
from datetime import datetime, timezone
from hashlib import sha256
from importlib.metadata import PackageNotFoundError, version
import json
import os
from pathlib import Path
import re
import sys


ROOT = Path(__file__).resolve().parent
PROFILES = ("reference", "optimized", "periph2", "periph3", "stock3", "small2", "flash2")
FLASH_BYTES = 0x400000
APP_OFFSET = 0x20000
APP_CAPACITY = 0x1A9000
USB_PORT = re.compile(r"/dev/cu\.usbmodem[\w.-]+", re.ASCII)
USB_ID = (0x303A, 0x1001)  # Espressif USB Serial/JTAG
MAC = re.compile(r"(?:[0-9a-f]{2}:){5}[0-9a-f]{2}")
TOOLS = {"esptool": "5.6.0", "pyserial": "3.5", "bleak": "3.0.2"}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(data):
    return sha256(data).hexdigest()


def utc():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


def plausible_flash(blob):
    require(len(blob) == FLASH_BYTES and blob[:1] == b"\xe9" and blob[12:14] == b"\x05\x00"
            and blob[0x8000:0x8002] == b"\xaa\x50",
            "不是预期的 4 MiB ESP32-C3 Flash 布局，停止。")


def profile_bytes(root, name):
    require(name in PROFILES, "未知实验档位。")
    manifest = json.loads((root / "manifest.json").read_text(encoding="utf-8"))
    entry = manifest["profiles"][name]
    require(manifest["format"] == 1 and manifest["chip"] == "esp32c3"
            and manifest["flash_bytes"] == FLASH_BYTES, "测试包清单不兼容。")
    directory = root / "profiles" / name
    flash = (directory / "factory.bin").read_bytes()
    app = (directory / "app.bin").read_bytes()
    require(digest(flash) == entry["factory_sha256"] and digest(app) == entry["app_sha256"],
            "测试包镜像的 SHA-256 不符。请重新解压，不要刷写。")
    plausible_flash(flash)
    require(320 <= len(app) <= APP_CAPACITY and flash[APP_OFFSET : APP_OFFSET + len(app)] == app,
            "测试包的应用与整片镜像不一致。")
    return flash


def private_file(path):
    # O_EXCL prevents accidentally replacing a previous dump, log or symlink.
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    return os.fdopen(fd, "wb")


def save_backup(directory, data, mac):
    plausible_flash(data)
    require(MAC.fullmatch(mac), "备份需要有效的芯片 MAC。")
    directory.mkdir(mode=0o700)  # New directory only; the parent must already exist.
    with private_file(directory / "flash.bin") as f:
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
    metadata = {"format": 1, "chip": "esp32c3", "bytes": len(data), "base_mac": mac,
                "sha256": digest(data), "captured_utc": utc()}
    with private_file(directory / "backup.json") as f:
        f.write((json.dumps(metadata, indent=2) + "\n").encode())
        f.flush()
        os.fsync(f.fileno())
    read_backup(directory)  # Verify the files written to the Mac before any test flash is allowed.


def read_backup(directory):
    m = json.loads((directory / "backup.json").read_text(encoding="utf-8"))
    require(m["format"] == 1 and m["chip"] == "esp32c3" and m["bytes"] == FLASH_BYTES
            and isinstance(m["base_mac"], str) and MAC.fullmatch(m["base_mac"]), "原机备份清单不兼容。")
    data = (directory / "flash.bin").read_bytes()
    plausible_flash(data)
    require(digest(data) == m["sha256"], "原机备份 SHA-256 不符，禁止继续刷写。")
    return m["base_mac"], data


def esp_ports():
    from serial.tools.list_ports import comports

    return sorted(p.device for p in comports()
                  if (p.vid, p.pid) == USB_ID and USB_PORT.fullmatch(p.device)
                  and Path(p.device).is_char_device())


def validate_port(port):
    require(USB_PORT.fullmatch(port) and port in esp_ports(),
            "需要已连接的 ESP USB /dev/cu.usbmodem… 串口（303a:1001）；先运行 ./xh ports。")


def check_device(esp, tool):
    require(esp.CHIP_NAME == "ESP32-C3", "不是 ESP32-C3。")
    require(esp.uses_usb_jtag_serial(), "不是板载 ESP USB Serial/JTAG 连接。")
    require(not esp.secure_download_mode and not esp.get_secure_boot_enabled()
            and not esp.get_flash_encryption_enabled(),
            "本套件只用于未启用 Secure Boot、Flash 加密或安全下载模式的玄晖，不尝试改动安全配置。")
    tool.attach_flash(esp)
    require(tool.detect_flash_size(esp) == "4MB", "不是预期的 4 MiB Flash。")
    mac = bytes(esp.read_mac()).hex(":")
    require(MAC.fullmatch(mac), "无法读取芯片 MAC。")
    return mac


@contextmanager
def rom_connection(port, *, manual_boot=False):
    import esptool

    validate_port(port)
    require(version("esptool") == TOOLS["esptool"], "请使用 doctor 所列版本的 esptool。")
    # After SW1-strapped boot, only sync with ROM; a reset pulse can drop macOS USB enumeration.
    mode = "no-reset" if manual_boot else "default-reset"
    with esptool.detect_chip(port=port, connect_mode=mode, connect_attempts=4) as rom:
        mac = check_device(rom, esptool)
        yield esptool, rom, mac


def transfer(args, connect=rom_connection, prompt=input):
    if args.command == "backup":
        require(not args.backup.exists() and not args.backup.is_symlink(), "备份目录已存在，不覆盖。")
        require(args.backup.parent.is_dir(), "请先创建备份目录的上一级。")
        expected_mac, data, phrase = None, None, None
    else:
        expected_mac, data = read_backup(args.backup)
        phrase = "RESTORE"
        if args.command == "flash":
            data = profile_bytes(ROOT, args.profile)
            phrase = f"FLASH {args.profile}"

    with connect(args.port, manual_boot=args.manual_boot) as (tool, rom, mac):
        print(f"已连接 ESP32-C3，芯片 MAC {mac}。", flush=True)
        if expected_mac is not None:
            require(mac == expected_mac, "芯片 MAC 与原机备份不符，没有写入。")
            require(sys.stdin.isatty(), "请在交互终端中确认刷写。")
            warning = "将清空当前配置并写入测试镜像" if args.command == "flash" else "将覆盖整片 Flash 并恢复原机备份"
            require(prompt(f"{warning}。确认灯板已断开，输入 {phrase}：").strip() == phrase,
                    "未确认，没有写入。")
        esp = tool.run_stub(rom)
        tool.attach_flash(esp)
        if args.command == "backup":
            print("只读备份 4 MiB，正在等待 USB 读取和校验。", flush=True)
            data = tool.read_flash(esp, 0, FLASH_BYTES)
            plausible_flash(data)
            tool.verify_flash(esp, [(0, data)])
            save_backup(args.backup, data, mac)
            print(f"原机备份已校验：{args.backup}（含设备凭据，请勿分享）", flush=True)
        else:
            # Whole-chip images intentionally replace every sector including both OTA slots and NVS.
            # Keep the on-disk bootloader parameters and never use force/ignore checks.
            tool.write_flash(esp, [(0, data)], compress=True)
            tool.verify_flash(esp, [(0, data)])
            print("整片写入与校验完成。", flush=True)
    # A manual USB power cycle is also reliable for boards strapped into ROM by SW1.
    print("松开 SW1，拔插 USB 线重新上电（不按键）。", flush=True)


def ports():
    found = esp_ports()
    if found:
        for port in found:
            print(port)
    else:
        print("暂未看到 USB Serial/JTAG 串口。先接可传数据的 USB-C 线，再试 ./xh ports。")


def doctor():
    print(f"Python {sys.version.split()[0]} ({sys.executable})")
    require(sys.platform == "darwin", "该套件的 USB 和 BLE 步骤针对 macOS。")
    ok = True
    for name, expected in TOOLS.items():
        try:
            actual = version(name)
        except PackageNotFoundError:
            actual = "未安装"
        match = actual == expected
        print(f"{name}: {actual}" + ("" if match else f"（套件验证版本 {expected}）"))
        ok &= match
    require(ok, "请用 README 的 Python 环境；doctor 未连接硬件。")
    # Imports only: do not construct a Serial port or a CoreBluetooth manager.
    from bleak import BleakClient, BleakScanner
    from esptool import detect_chip, read_flash, verify_flash, write_flash
    from serial import Serial
    from serial.tools.list_ports import comports

    require(all(callable(api) for api in (BleakClient, BleakScanner, Serial, comports, detect_chip,
                                          read_flash, verify_flash, write_flash)), "测试工具依赖不完整。")
    for name in PROFILES:
        profile_bytes(ROOT, name)
    print(f"已校验 {len(PROFILES)} 个档位的整片镜像和应用镜像；未对设备执行操作。")


def monitor(port, output):
    import serial

    validate_port(port)
    # Do not actuate reset/boot lines; power-cycle the board before attaching if needed.
    ser = serial.Serial(baudrate=115200, timeout=0.5, exclusive=True)
    ser.dtr = ser.rts = False
    ser.port = port
    with private_file(output) as log, ser:
        print(f"串口日志 → {output}（Ctrl-C 结束；只保存本机）", flush=True)
        pending = bytearray()
        while True:
            pending.extend(ser.read_until(size=4096))
            if pending.endswith(b"\n") or len(pending) >= 4096:
                line = f"{utc()} | " + pending.decode("utf-8", errors="replace").rstrip("\r\n")
                pending.clear()
                log.write((line + "\n").encode())
                log.flush()
                print(line, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("doctor", help="离线检查依赖和镜像，不连接设备")
    commands.add_parser("ports", help="列出 macOS USB 串口，不打开它们")
    for name, help_text in (("backup", "读取原机 4 MiB 整片备份"),
                            ("flash", "在同一原机上整片写入干净测试镜像"),
                            ("restore", "将整片备份写回同一原机"),
                            ("monitor", "抓取 115200 USB 串口日志")):
        p = commands.add_parser(name, help=help_text)
        p.add_argument("--port", required=True, help="/dev/cu.usbmodem…")
        if name == "monitor":
            p.add_argument("--output", required=True, type=Path)
        else:
            p.add_argument("--backup", required=True, type=Path, help="原机备份目录；备份时不覆盖已有目录")
            p.add_argument("--manual-boot", action="store_true", help="已用 SW1 手动进入下载模式；连接时不再发复位脉冲")
        if name == "flash":
            p.add_argument("profile", choices=PROFILES)
    args = parser.parse_args()
    try:
        if args.command == "doctor":
            doctor()
        elif args.command == "ports":
            ports()
        elif args.command == "monitor":
            monitor(args.port, args.output.expanduser())
        else:
            args.backup = args.backup.expanduser()
            transfer(args)
    except KeyboardInterrupt:
        if args.command == "monitor":
            print("\n采集结束。", file=sys.stderr)
            return 0
        print("\n操作中止。若已开始写入，先保持灯板断开，以同机备份恢复。", file=sys.stderr)
        return 130
    except Exception as exc:
        print(f"停止：{exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
