#!/usr/bin/python3
"""Build and deploy a XuanHui application over a trusted local network."""

import argparse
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
SAMPLE_8S_IMAGE = ROOT / "build-8s" / IMAGE.name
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
            raise RuntimeError("登录失败或会话过期。管理密码已变更时请重新运行 --setup IP。")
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


def build(load_bench=False, sample_8s=False):
    args = ["-B", "build-load", "-DXH_LOAD_BENCH=ON"] if load_bench else []
    if sample_8s:
        args = ["-B", "build-8s", "-DXH_8S_SAMPLE=ON"]
    if shutil.which("idf.py"):
        command = ["idf.py", *args, "build"]
    else:
        command = ["/bin/zsh", "-c",
                   'source "$HOME/.espressif/tools/activate_idf_v6.1.sh" >/dev/null; idf.py "$@" build',
                   "ota", *args]
    subprocess.run(command, check=True, cwd=ROOT)
    source = SAMPLE_8S_IMAGE if sample_8s else LOAD_IMAGE if load_bench else IMAGE
    image = source.read_bytes()
    version = image_version(image)
    if version.startswith("load-bench-") != load_bench or version.startswith("8s-") != sample_8s:
        raise RuntimeError("镜像与指定的测试模式不符，已停止上传。")
    if package_path(source, version).read_bytes() != image:
        raise RuntimeError("OTA 包与本次构建不符，已停止上传。")
    return image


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
    # Keep non-release build identities (Git, 8S and load bench) intact.
    label = version[1:] if re.match(r"v[0-9]", version) else version
    return source.parent / "ota" / f"{PROJECT}-v{label}.bin"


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
    action.add_argument("--setup", metavar="IP", help="绑定设备并在 macOS 钥匙串中保存或更新管理密码")
    action.add_argument("--check", action="store_true", help="仅检查设备和钥匙串登录，不烧录")
    action.add_argument("--load-bench", action="store_true", help="仅限 8 串样板，构建并上传单次带载试验版")
    action.add_argument("--8s", dest="sample_8s", action="store_true", help="8 串样板，拨轮和网页灯控，支持网页设置灯具输入功率")
    action.add_argument("--ip", help="同一台设备更换 IP 后验证并更新本机记录，不烧录")
    args = parser.parse_args()
    if args.package:
        image = args.package.read_bytes()
        target = package_path(args.package, image_version(image))
        target.parent.mkdir(exist_ok=True)
        target.write_bytes(image)
        print(f"OTA 包 {target}")
        return
    if not args.setup and not DEVICE.exists():
        parser.error("请先运行 ./ota.py --setup 设备IP")
    saved = {} if args.setup else json.loads(DEVICE.read_text())
    ip = str(ipaddress.IPv4Address(args.setup or args.ip or saved["ip"]))
    image = None if args.setup or args.check or args.ip else build(args.load_bench, args.sample_8s)
    try:
        before = api(ip, "status")
    except NETWORK_ERRORS as error:
        raise RuntimeError(f"无法连接 {ip}。请检查网络，地址改变时运行 ./ota.py --ip 新IP。") from error
    if (before["ip"] != ip or not before["configured"] or before["connecting"]
            or {before["slot"], before["target"]} != {"ota_0", "ota_1"}):
        raise RuntimeError("目标设备未完成配网或 OTA 分区不匹配。")
    mac = mac_at(ip)
    if not args.setup and mac != saved["mac"]:
        raise RuntimeError("设备 MAC 地址与绑定记录不符，已停止，未发送密码。")
    if image and len(image) > before["capacity"]:
        raise RuntimeError("固件超过备用分区容量。")
    print(f"玄晖 {ip}  {mac}  {before['slot']}  {before['version']}", flush=True)
    password = keychain(mac, args.setup)
    token = api(ip, "login", {"password": password}, timeout=15)["token"]
    try:
        current = api(ip, "status", token=token)
        if (not current["authenticated"] or current["boot"] != before["boot"]
                or current["target"] != before["target"]):
            raise RuntimeError("设备状态已改变，请重试。")
        if args.setup or args.ip:
            DEVICE.write_text(json.dumps({"ip": ip, "mac": mac}, indent=2) + "\n")
        if image is None:
            print("钥匙串登录验证通过，未更新固件。")
            return
        print(f"正在上传 {len(image)} 字节至 {before['target']}，请保持供电。", flush=True)
        try:
            if not api(ip, "ota", image, token, timeout=180).get("accepted"):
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
