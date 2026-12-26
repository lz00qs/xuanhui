"""USB ADB driver for the XuanHui Android test APK. One context per test."""
import base64
import json
import re
import socket
import struct
import subprocess
import time


PACKAGE = "org.xuanhui.bleprobe"
OTA_BATCH = 16 * 1024


def _adb(*args):
    return subprocess.run(["adb", "-d", *args], capture_output=True, check=True,
                          timeout=8, text=True).stdout.strip()


def _exact(sock, count):
    parts = bytearray()
    while len(parts) < count:
        data = sock.recv(count - len(parts))
        if not data:
            raise ConnectionError("Android probe closed")
        parts.extend(data)
    return bytes(parts)


def _state(raw):
    value = bytes.fromhex(raw)
    if (len(value) != 12 or value[0] > 1 or not 1 <= value[1] <= 100
            or not 2700 <= int.from_bytes(value[2:4], "little") <= 5000):
        raise ValueError("invalid Android GATT state")
    return value


class Probe:
    """A synchronous driver. Only the initial local handshake may be retried."""

    def __init__(self):
        self.port = self.sock = None

    def __enter__(self):
        until = time.monotonic() + 6
        while True:
            try:
                endpoint = _adb("exec-out", "run-as", PACKAGE, "cat", "files/endpoint")
                if not re.fullmatch(r"xh-ble-[0-9a-f-]{36} [0-9a-f-]{36}", endpoint):
                    raise ConnectionError("start the BLE probe activity first")
                name, token = endpoint.split()
                self.port = int(_adb("forward", "tcp:0", "localabstract:" + name))
                self.sock = socket.create_connection(("127.0.0.1", self.port), timeout=4)
                if self._call(token=token) != {"ready": True}:
                    raise ConnectionError("probe handshake failed")
                self.sock.settimeout(165)
                return self
            except (OSError, subprocess.CalledProcessError):
                self._detach()
                if time.monotonic() >= until:
                    raise
                time.sleep(0.25)
            except BaseException:
                self._detach()
                raise

    def _detach(self):
        if self.sock is not None:
            self.sock.close()
            self.sock = None
        if self.port is not None:
            port, self.port = self.port, None
            _adb("forward", "--remove", f"tcp:{port}")

    def __exit__(self, *exc):
        self._detach()  # The Android worker disconnects GATT when the driver exits.

    def _call(self, **command):
        request = json.dumps(command, separators=(",", ":"), ensure_ascii=False).encode()
        if len(request) > (22 * 1024 if command.get("op") == "ota_data" else 4096):
            raise ValueError("oversized probe command")
        self.sock.sendall(struct.pack("!I", len(request)) + request)
        size, = struct.unpack("!I", _exact(self.sock, 4))
        if not 2 <= size <= 131072:
            raise ConnectionError("invalid probe message")
        answer = json.loads(_exact(self.sock, size))
        if "failure" in answer:
            raise RuntimeError(answer["failure"])
        return answer

    def open(self, address):
        """Read and subscribe on an existing bond. Pair in the XuanHui app first."""
        # Explicit false also keeps older probe APKs from requesting pairing.
        return _state(self._call(op="open", address=address.upper(), pair=False)["state"])

    def read(self):
        return _state(self._call(op="read")["state"])

    def write(self, value):
        """Submit one 4-byte control patch and wait for the GATT write response."""
        self._call(op="write", value=value.hex())

    def ota_mtu(self) -> int:
        """Negotiate the OTA MTU and request a high-priority connection."""
        mtu = self._call(op="ota_mtu")["mtu"]
        if type(mtu) is not int or not 104 <= mtu <= 517:
            raise RuntimeError("ota_bad_mtu")
        return mtu

    def ota_status(self) -> bytes:
        return bytes.fromhex(self._call(op="ota_status")["value"])

    def ota_command(self, value: bytes):
        """Send one acknowledged command. A disconnect alone is not success."""
        if not 1 <= len(value) <= 512:
            raise ValueError("invalid OTA command length")
        self._call(op="ota_command", value=base64.b64encode(value).decode("ascii"))

    def ota_data(self, offset: int, data: bytes):
        """Android fragments each batch and waits for every ATT write response."""
        if type(offset) is not int or not data or not 0 <= offset <= (1 << 32) - len(data):
            raise ValueError("invalid OTA byte range")
        for pos in range(0, len(data), OTA_BATCH):
            batch = base64.b64encode(data[pos:pos + OTA_BATCH]).decode("ascii")
            self._call(op="ota_data", offset=offset + pos, value=batch)

    def poll(self):
        """Drain actual notifications since the previous poll, in callback order."""
        return [_state(raw) for raw in self._call(op="poll")["notifications"]]

    def close(self):
        """Wait for the disconnect callback. The local driver remains available."""
        self._call(op="close")

    def http(self, ip, path, body=None, token=None):
        """HTTP over the phone's on-link Wi-Fi. Pass a dict for POST, None for GET."""
        fields = {}
        if body is not None:
            fields["body"] = body
        if token is not None:
            fields["token"] = token
        reply = self._call(op="http", ip=ip, path=path, **fields)
        code, text = reply["status"], reply["text"]
        return code, json.loads(text) if code == 200 else {"error": text}
