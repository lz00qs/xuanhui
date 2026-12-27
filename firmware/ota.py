#!/usr/bin/python3
"""Build and deploy a XuanHui application over a trusted local network."""

import argparse
import getpass
import hashlib
import http.client
import ipaddress
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parent
DEVICE = ROOT / ".ota-device.json"
PROJECT = "xuanhui-hub"
MODEL = "XH-HUB-01"
IMAGE = ROOT / "build" / f"{PROJECT}.bin"
LOAD_IMAGE = ROOT / "build-load" / IMAGE.name
DEV_IMAGE = ROOT / "build" / "ch340" / IMAGE.name
APP_TEST_IMAGE = ROOT / "build" / "app-test" / IMAGE.name
KEYS = ROOT / ".ble-ota-keys"
SERVICE = "com.xuanhui.hub.ota"
NETWORK_ERRORS = (OSError, http.client.HTTPException)


def api(ip, path, body=None, token="", timeout=8):
    # Contact the pinned IP directly. Never follow redirects or use an HTTP proxy.
    conn = http.client.HTTPConnection(ip, 80, timeout=timeout)
    headers = {"Connection": "close", "X-XH-Request": "1", "X-XH-Session": token}
    if isinstance(body, bytes):
        headers["Content-Type"] = "application/octet-stream"
    elif body is not None:
        headers["Content-Type"] = "application/json"
        body = json.dumps(body).encode()
    try:
        conn.request("GET" if body is None else "POST", "/api/" + path, body, headers)
        response = conn.getresponse()
        data = response.read(8192)
        if response.status == 401:
            raise RuntimeError("登录失败或会话过期。测试板请重新输入管理密码，已绑定灯具请用 --setup IP 更新密码。")
        if response.status != 200:
            if path == "bench" and response.status in (400, 409):
                raise RuntimeError(f"测试请求被拒绝，{data[:200].decode('utf-8', errors='replace')}")
            raise RuntimeError(f"{path} 请求失败，HTTP {response.status}")
        result = json.loads(data)
        if path == "status" and (result.get("project") != PROJECT or result.get("model") != MODEL):
            raise RuntimeError("设备项目或型号不匹配。首次迁移请通过 USB 烧录玄晖固件。")
        return result
    finally:
        conn.close()


def mac_at(ip):
    # A successful /status request populates the local ARP cache. DHCP can reuse IPs.
    arp = subprocess.run(["/usr/sbin/arp", "-n", ip], capture_output=True, text=True)
    match = re.search(r"\bat ((?:[0-9a-f]{1,2}:){5}[0-9a-f]{1,2})\b", arp.stdout, re.I)
    if not match:
        raise RuntimeError("无法确认设备的 MAC 地址。请检查 Mac 与设备是否在同一局域网。")
    return ":".join(part.lower().zfill(2) for part in match[1].split(":"))


def keychain(mac, setup):
    attrs = ["-s", SERVICE, "-a", mac]
    if setup:
        if not sys.stdin.isatty():
            raise RuntimeError("请在交互式终端中运行 --setup。")
        print(f"正在绑定设备 {mac}。请在系统提示中输入设备管理密码。", flush=True)
        # A trailing -w prompts without echo. Never put the secret in argv or the environment.
        subprocess.run(["/usr/bin/security", "add-generic-password", *attrs,
                        "-U", "-l", "XuanHui OTA " + mac, "-w"], check=True)
    result = subprocess.run(["/usr/bin/security", "find-generic-password", *attrs, "-w"],
                            stdout=subprocess.PIPE)
    if result.returncode or not result.stdout:
        raise RuntimeError("无法读取登录钥匙串。请检查访问权限或重新运行 --setup IP。")
    return result.stdout.decode().removesuffix("\n")


def build(load_bench=False, dev_board=False, app_test=None):
    if load_bench:
        args, source = ["-B", "build-load", "-DXH_LOAD_BENCH=ON"], LOAD_IMAGE
    elif dev_board:
        args, source = ["-B", "build/ch340", "-DXH_DEV_BOARD=ON"], DEV_IMAGE
    elif app_test:
        args, source = ["-B", "build/app-test", f"-DXH_APP_TEST={app_test}"], APP_TEST_IMAGE
    else:
        args, source = [], IMAGE
    if shutil.which("idf.py"):
        command = ["idf.py", *args, "build"]
    else:
        command = ["/bin/zsh", "-c",
                   'source "$HOME/.espressif/tools/activate_idf_v6.1.sh" >/dev/null; idf.py "$@" build',
                   "ota", *args]
    subprocess.run(command, check=True, cwd=ROOT)
    image = source.read_bytes()
    version = image_version(image)
    expected = "app-test" if app_test else "dev" if dev_board else "lamp"
    if ((load_bench and not version.startswith("load-bench-")) or
            (not load_bench and board_type(version) != expected) or
            (app_test and not version.endswith(f"-app-test-{app_test}"))):
        raise RuntimeError("镜像与指定的测试模式不符，已停止上传。")
    if package_path(source, version).read_bytes() != image:
        raise RuntimeError("OTA 包与本次构建不符，已停止上传。")
    return image


def board_type(version):
    if not re.fullmatch(r"(?:0|[1-9][0-9]*)(?:[.](?:0|[1-9][0-9]*)){2}(?:-dev-no-pd|-app-test-[abr])?", version):
        raise RuntimeError("固件版本无法识别为标准版、空载开发版或 App 测试版。")
    return "app-test" if "-app-test-" in version else "dev" if version.endswith("-dev-no-pd") else "lamp"


def matches_board(status, version):
    kind = board_type(version)
    return (status.get("dev_board") is (kind == "dev") and
            status.get("app_test", False) is (kind == "app-test"))


def fixture_binding(address, identity):
    if not re.fullmatch(r"[0-9a-f]{12}", identity):
        raise RuntimeError("请使用测试板串口返回的 12 位设备 ID。")
    return {"ip": str(ipaddress.IPv4Address(address)),
            "mac": ":".join(identity[i:i+2] for i in range(0, 12, 2))}


def fixture_password():
    return getpass.getpass("测试板管理密码：") if sys.stdin.isatty() else input()


def image_version(image):
    version = image[48:80].split(b"\0", 1)[0]
    if (len(image) < 320 or image[0] != 0xE9 or image[12:14] != b"\x05\x00"
            or image[32:36] != b"\x32\x54\xcd\xab"
            or image[80:112].split(b"\0", 1)[0] != PROJECT.encode()
            or not re.fullmatch(rb"[a-zA-Z0-9][a-zA-Z0-9.+-]{0,30}", version)
            or hashlib.sha256(image[:-32]).digest() != image[-32:]):
        raise RuntimeError("ESP32-C3 应用镜像的项目名、版本、格式或校验值不正确。")
    return version.decode("ascii")


def package_path(source, version):
    # Keep historical and bench image versions intact.
    label = version[1:] if re.match(r"v[0-9]", version) else version
    return source.parent / "ota" / f"{PROJECT}-v{label}.bin"


def package_image(source, sign_local=False):
    image = source.read_bytes()
    version = image_version(image)
    target = package_path(source, version)
    target.parent.mkdir(exist_ok=True)
    if sign_local:
        board_type(version)
        # Only ESP-IDF's Python needs cryptography. A release build uses
        # a pinned external public key and is signed separately offline.
        try:
            import ble_ota_sign as signer
        except ImportError as error:
            raise RuntimeError("请使用已安装 cryptography 的 ESP-IDF Python 签包。") from error
        private, public = KEYS / "private.pem", KEYS / "public.pem"
        signed = signer.sign(image, signer.load_private(private))
        signer.verify(signed, signer.load_public(public))
        signer.write_output(target.with_suffix(".xhota"), signed, private, public, source)
        print(f"OTA 签名包 {target.with_suffix('.xhota')}")
    target.write_bytes(image)
    print(f"OTA 应用镜像 {target}")


def signed_image(package):
    # Structural check for CLI callers without cryptography. The firmware
    # independently verifies the Ed25519 signature before any writes.
    image = package[101:]
    if (len(package) < 101 or package[0] != 1 or int.from_bytes(package[1:5], "little") != len(image)
            or package[5:37] != hashlib.sha256(image).digest()):
        raise RuntimeError("签名包格式、长度或摘要错误。")
    board_type(image_version(image))
    return image


def signing_config(build):
    # Use the configured IDF interpreter even when ./ota.py uses macOS Python.
    cache = (build / "CMakeCache.txt").read_text()
    python = re.search(r"^PYTHON:[^=]+=(.+)$", cache, re.M)
    pinned = re.search(r"^XH_BLE_OTA_PUBLIC_KEY:[^=]+=(.+)$", cache, re.M)
    return (python[1] if python else sys.executable,
            Path(pinned[1]) if pinned else KEYS / "public.pem")


def signed_package(source, image):
    package = package_path(source, image_version(image)).with_suffix(".xhota")
    if not package.is_file():
        raise RuntimeError(f"缺少 {package.name}，请检查本地构建或用固定公钥对应的私钥离线签包。")
    data = package.read_bytes()
    if signed_image(data) != image:
        raise RuntimeError("签名包与本次构建不符，已停止上传。")
    python, public = signing_config(source.parent)
    subprocess.run([python, "-B", ROOT / "ble_ota_sign.py",
                    "verify", "--public", public, "--package", package, "--image", source],
                   check=True)
    return data


def upload_body(image, status, *, legacy_bin=False, developer_bin=False, load_bench=False):
    version = image_version(image)
    if len(image) > status["capacity"]:
        raise RuntimeError("固件超过备用分区容量。")
    if load_bench:
        if (not version.startswith("load-bench-") or "signed_ota" in status
                or status["version"].endswith("-dev-no-pd")):
            raise RuntimeError("带载试验版仅支持旧版试验板 OTA。")
        return image
    kind = board_type(version)
    if "signed_ota" not in status:
        if not legacy_bin or developer_bin:
            raise RuntimeError("旧设备不支持签名包。确认板型后仅首次迁移可显式指定 --legacy-bin。")
        if (kind == "app-test" or status.get("app_test") or "-app-test-" in status["version"]
                or status["version"].endswith("-dev-no-pd") != (kind == "dev")):
            raise RuntimeError("旧设备板型与应用镜像不匹配。")
        return image
    if status["signed_ota"] is not True or legacy_bin:
        raise RuntimeError("新版设备禁止旧版迁移模式。")
    if not matches_board(status, version):
        raise RuntimeError("目标板型与应用镜像不匹配，请核对 --dev-board 或 --app-test。")
    if developer_bin:
        if status.get("authenticated") is not True or status.get("developer") is not True:
            raise RuntimeError("上传原始 BIN 需要登录并开启开发者模式。")
        return image
    return signed_package({"lamp": IMAGE, "dev": DEV_IMAGE, "app-test": APP_TEST_IMAGE}[kind], image)


def verify_boot(ip, mac, before, image):
    deadline = time.monotonic() + 90
    while time.monotonic() < deadline:
        time.sleep(1.2)
        try:
            after = api(ip, "status", timeout=3)
        except NETWORK_ERRORS:
            continue
        if after["boot"] == before["boot"] or not after["valid"]:
            continue
        if (mac_at(ip) != mac or after["slot"] != before["target"] or after["version"] != image_version(image)
                or after["image"] != image[176:208].hex()):
            raise RuntimeError("重启后设备、运行分区或固件哈希与预期不符，请检查是否回滚。")
        print(f"OTA 成功，{before['slot']} → {after['slot']}，版本 {after['version']}，镜像已确认。")
        return
    raise RuntimeError("90 秒内未确认目标固件启动。请先检查设备 IP 和运行状态，避免重复写入。")


def main():
    parser = argparse.ArgumentParser(description="默认编译并通过 Wi-Fi 更新玄晖固件，随后验证启动。")
    action = parser.add_mutually_exclusive_group()
    action.add_argument("--package", type=Path, metavar="BIN", help="校验并导出带版本号的 OTA 包，不连接设备")
    parser.add_argument("--sign-local", action="store_true", help="配合 --package 使用本地开发密钥生成 .xhota")
    action.add_argument("--setup", metavar="IP", help="绑定设备并在 macOS 钥匙串中保存或更新管理密码")
    action.add_argument("--check", action="store_true", help="仅检查设备和钥匙串登录，不烧录")
    action.add_argument("--load-bench", action="store_true", help="仅用于 8 串试验灯板，构建并上传单次带载试验版")
    action.add_argument("--dev-board", action="store_true", help="编译并上传 CH340 空载开发板固件")
    action.add_argument("--app-test", nargs=3, metavar=("VARIANT", "IP", "ID"),
                        help="向串口确认的测试板上传 a 或 b 版，不使用已保存的灯具记录")
    raw = parser.add_mutually_exclusive_group()
    raw.add_argument("--legacy-bin", action="store_true", help="仅用于迁移尚不支持签名 OTA 的旧设备")
    raw.add_argument("--developer-bin", action="store_true", help="仅在已开启开发者模式的新版设备上传原始 BIN")
    action.add_argument("--ip", help="同一台设备更换 IP 后验证并更新本机记录，不烧录")
    args = parser.parse_args()
    if (args.legacy_bin or args.developer_bin) and (args.setup or args.check or args.ip or
                                                    args.package or args.load_bench):
        parser.error("BIN 上传参数不可用于此操作")
    if args.package:
        package_image(args.package, args.sign_local)
        return
    if args.sign_local:
        parser.error("--sign-local 仅可配合 --package 使用")
    if args.app_test:
        variant, address, identity = args.app_test
        if variant not in ("a", "b") or not re.fullmatch("[0-9a-f]{12}", identity) or args.legacy_bin:
            parser.error("--app-test 需要 a 或 b、IP 和串口回读的 12 位设备 ID，不支持旧版迁移")
        saved = fixture_binding(address, identity)
        ip = saved["ip"]
        image = build(app_test=variant)
    elif not args.setup and not DEVICE.exists():
        parser.error("请先运行 ./ota.py --setup 设备IP")
    else:
        saved = {} if args.setup else json.loads(DEVICE.read_text())
        ip = str(ipaddress.IPv4Address(args.setup or args.ip or saved["ip"]))
        image = None if args.setup or args.check or args.ip else build(args.load_bench, args.dev_board)
    try:
        before = api(ip, "status")
    except NETWORK_ERRORS as error:
        raise RuntimeError(f"无法连接 {ip}。请检查网络，地址改变时运行 ./ota.py --ip 新IP。") from error
    if (before["ip"] != ip or not before["configured"] or before["connecting"]
            or {before["slot"], before["target"]} != {"ota_0", "ota_1"}):
        raise RuntimeError("目标设备未完成配网或 OTA 分区不匹配。")
    mac = mac_at(ip)
    if args.app_test:
        if (before.get("device_id") != identity or before.get("app_test") is not True or
                not matches_board(before, image_version(image))):
            raise RuntimeError("串口和网络的测试板身份不符，未发送密码。")
    elif before.get("app_test"):
        raise RuntimeError("App 测试板请直接使用 --app-test 参数，不需要绑定到正式灯具记录。")
    if not args.setup and mac != saved["mac"]:
        raise RuntimeError("设备 MAC 地址与绑定记录不符，已停止，未发送密码。")
    if image and len(image) > before["capacity"]:
        raise RuntimeError("固件超过备用分区容量。")
    print(f"玄晖 {ip}  {mac}  {before['slot']}  {before['version']}", flush=True)
    password = fixture_password() if args.app_test else keychain(mac, args.setup)
    token = api(ip, "login", {"password": password}, timeout=15)["token"]
    try:
        current = api(ip, "status", token=token)
        if (not current["authenticated"] or current["boot"] != before["boot"]
                or current["target"] != before["target"]
                or any(before.get(k) != current.get(k) for k in ("signed_ota", "dev_board", "app_test"))):
            raise RuntimeError("设备状态已改变，请重试。")
        if args.setup or args.ip:
            DEVICE.write_text(json.dumps({"ip": ip, "mac": mac}, indent=2) + "\n")
        if image is None:
            print("钥匙串登录验证通过，未更新固件。")
            return
        body = upload_body(image, current, legacy_bin=args.legacy_bin, developer_bin=args.developer_bin,
                           load_bench=args.load_bench)
        kind = "原始 BIN" if body is image else "签名包"
        print(f"正在上传{kind} {len(body)} 字节至 {before['target']}，请保持供电。", flush=True)
        try:
            if not api(ip, "ota", body, token, timeout=180).get("accepted"):
                raise RuntimeError("设备未接受固件。")
        except NETWORK_ERRORS:
            # A reset can interrupt the acknowledgement. Never automatically re-upload.
            print("上传连接中断，正在核对实际启动结果。")
        verify_boot(ip, mac, before, image)
        token = ""  # Reboot invalidated the session.
    finally:
        if token:
            try:
                api(ip, "logout", {}, token, timeout=3)
            except (OSError, http.client.HTTPException, RuntimeError, ValueError):
                pass


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, http.client.HTTPException, subprocess.CalledProcessError,
            ValueError, KeyError) as error:
        sys.exit(f"OTA 操作未完成，{error}")
