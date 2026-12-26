#!/usr/bin/env python3
"""离线创建和校验玄晖局域网与蓝牙通用 OTA 包。请用 ESP-IDF Python 和单独保管的专用 Ed25519 密钥。"""

import argparse
import hashlib
import os
from pathlib import Path
import stat
import struct
import sys
import tempfile

from cryptography.exceptions import InvalidSignature, UnsupportedAlgorithm
from cryptography.hazmat.primitives import serialization as pem
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey

import ota


# Ed25519 signs exactly these 37 bytes. The following 64-byte signature and
# complete ESP application make up the remainder of the .xhota file.
PREFIX = struct.Struct("<BI32s")
FORMAT = 1
MANIFEST_SIZE = PREFIX.size + 64


def keygen(private: Path, public: Path):
    if private.resolve() == public.resolve():
        raise ValueError("公钥和私钥需要不同的文件")
    key = Ed25519PrivateKey.generate()
    secret = key.private_bytes(pem.Encoding.PEM, pem.PrivateFormat.PKCS8, pem.NoEncryption())
    pub = key.public_key().public_bytes(pem.Encoding.PEM, pem.PublicFormat.SubjectPublicKeyInfo)
    # Use exclusive creation for both. Never write a secret to a file that
    # existed before this command or briefly grant group/world permissions.
    with public.open("xb") as pub_file:
        try:
            fd = os.open(private, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        except OSError:
            public.unlink()
            raise
        with os.fdopen(fd, "wb") as priv_file:
            if os.name == "posix":
                os.fchmod(fd, 0o600)
            priv_file.write(secret)
        pub_file.write(pub)


def load_private(path: Path) -> Ed25519PrivateKey:
    with path.open("rb") as f:
        if os.name == "posix" and os.fstat(f.fileno()).st_mode & (stat.S_IRWXG | stat.S_IRWXO):
            raise ValueError("私钥禁止对组或其他用户开放，请设置文件权限 0600")
        key = pem.load_pem_private_key(f.read(), password=None)
    if not isinstance(key, Ed25519PrivateKey):
        raise ValueError("需要 Ed25519 私钥")
    return key


def load_public(path: Path) -> Ed25519PublicKey:
    key = pem.load_pem_public_key(path.read_bytes())
    if not isinstance(key, Ed25519PublicKey):
        raise ValueError("需要 Ed25519 公钥")
    return key


def header(public_key: Ed25519PublicKey) -> bytes:
    raw = public_key.public_bytes(pem.Encoding.Raw, pem.PublicFormat.Raw)
    lines = ["#pragma once", "#include <stdint.h>", "", "static const uint8_t xh_ota_public_key[32] = {"]
    for i in range(0, len(raw), 8):
        lines.append("    " + ", ".join(f"0x{b:02x}" for b in raw[i:i + 8]) + ",")
    return ("\n".join(lines) + "\n};\n").encode("ascii")


def sign(image: bytes, private_key: Ed25519PrivateKey) -> bytes:
    ota.image_version(image)
    prefix = PREFIX.pack(FORMAT, len(image), hashlib.sha256(image).digest())
    return prefix + private_key.sign(prefix) + image


def verify(package: bytes, public_key: Ed25519PublicKey) -> bytes:
    if len(package) < MANIFEST_SIZE:
        raise ValueError("OTA 包头不完整")
    version, length, digest = PREFIX.unpack_from(package)
    image = package[MANIFEST_SIZE:]
    if version != FORMAT or length != len(image):
        raise ValueError("OTA 包格式或镜像长度不符")
    try:
        public_key.verify(package[PREFIX.size:MANIFEST_SIZE], package[:PREFIX.size])
    except InvalidSignature:
        raise ValueError("OTA 签名验证失败") from None
    if hashlib.sha256(image).digest() != digest:
        raise ValueError("OTA 镜像摘要不符")
    ota.image_version(image)
    return image


def write_output(output: Path, content: bytes, *inputs: Path):
    if output.resolve() in (path.resolve() for path in inputs):
        raise ValueError("输出文件不能覆盖输入")
    # Replace only a complete artifact, including during incremental builds.
    fd, name = tempfile.mkstemp(dir=output.parent)
    temp = Path(name)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(content)
        temp.replace(output)
    finally:
        temp.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    cmds = parser.add_subparsers(dest="command", required=True)
    gen = cmds.add_parser("keygen", help="创建专用密钥对，不覆盖现有文件")
    gen.add_argument("--private", type=Path, required=True)
    gen.add_argument("--public", type=Path, required=True)
    hdr = cmds.add_parser("header", help="生成固件嵌入的公钥头文件")
    hdr.add_argument("--public", type=Path, required=True)
    hdr.add_argument("--output", type=Path, required=True)
    pack = cmds.add_parser("sign", help="校验应用镜像并生成 .xhota")
    pack.add_argument("--private", type=Path, required=True)
    pack.add_argument("--image", type=Path, required=True)
    pack.add_argument("--output", type=Path, help="默认将 .bin 后缀替换为 .xhota")
    check = cmds.add_parser("verify", help="验证签名、摘要和应用镜像")
    check.add_argument("--public", type=Path, required=True)
    check.add_argument("--package", type=Path, required=True)
    check.add_argument("--image", type=Path, help="同时核对原始应用镜像")
    args = parser.parse_args()
    if args.command == "keygen":
        keygen(args.private, args.public)
    elif args.command == "header":
        write_output(args.output, header(load_public(args.public)), args.public)
    elif args.command == "sign":
        output = args.output or args.image.with_suffix(".xhota")
        package = sign(args.image.read_bytes(), load_private(args.private))
        ota.signed_image(package)
        write_output(output, package, args.private, args.image)
        print(f"OTA 签名包 {output}")
    else:
        image = verify(args.package.read_bytes(), load_public(args.public))
        if args.image and args.image.read_bytes() != image:
            raise ValueError("签名包与指定应用镜像不一致")
        version = ota.image_version(image)
        ota.board_type(version)
        print(f"OTA 验证通过，版本 {version}，镜像 {len(image)} 字节")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, TypeError, ValueError, UnsupportedAlgorithm) as exc:
        sys.exit(f"OTA 操作未完成，{exc}")
