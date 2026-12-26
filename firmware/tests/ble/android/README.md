# Android USB 测试探针

探针用于正式固件的空载台架。Android 与 macOS 各占一条 BLE 连接。HTTP 从手机当前 Wi-Fi 直达指定 IPv4，Mac 可以留在原网络。使用独立测试网，确认手机和板能互通。不要在生产局域网传输明文测试凭据。

## 安装与配对

在 `firmware/` 目录运行。需要 JDK 21、Android SDK Platform 35、Build Tools 35.0.0、USB ADB、Android 14 及以上手机，以及安装了 Bleak 3.0.2 的 Python 3.11+。只连接一台授权手机，保持屏幕解锁、蓝牙开启。脚本将带调试签名的探针安装到这台手机，授予附近设备连接权限并启动。省略 `--install` 时只编译和验签。

```sh
umask 077
WORK=$(mktemp -d)
bash tests/ble/android/build.sh "$WORK" --install
PY="$HOME/.espressif/tools/python/v6.1/venv/bin/python"
```

再次安装使用同一个私有目录，保留签名。遇到签名冲突先核对原应用。探针不扫描附近设备，按开发板的公开 BLE 地址直连，校验控灯服务和协议标识，再读取受保护状态并订阅。默认 ESP32-C3 的 BLE 地址是 Wi-Fi STA MAC 加 2。用串口核对目标，保持其他同款试验设备关闭。

首次使用时，分别在 Android 和 [Mac](../README.md) 上通过 [App 完成按键配对](../../../../docs/user-guide.md#蓝牙控灯)。每台客户端单独开启一次窗口，确认灯具收到本机申请后按 SW2 中键同意。断开两端 App 的蓝牙连接，保留系统绑定。在 Mac 上扫描并记下目标板的 CoreBluetooth UUID。以下命令检查已绑定手机能否读取受保护状态。

```sh
BLE_ADDR='替换为板的公开 BLE 地址'
PYTHONPATH=tests/ble/android "$PY" -B - "$BLE_ADDR" <<'PY'
import sys
from probe import Probe

with Probe() as phone:
    print(phone.open(sys.argv[1]).hex())
    phone.close()
PY
```

## 双连接与 LAN 验收

在灯板断开、目标与输出均关闭、配对窗口关闭、两端已绑定的条件下运行。测试中暂停其他写入。以下命令会提示输入**板端管理密码**。自动化可改用 `--admin-file` 指定当前用户私有的单行 UTF-8 密码文件，权限设为 `0600`。不要把密码写入命令行。

```sh
MAC_UUID='替换为同一块板在 Mac 上的 UUID'
IP='替换为板的局域网 IPv4'
"$PY" -B tests/ble/android/dual.py --android "$BLE_ADDR" --mac "$MAC_UUID" \
    --ip "$IP" --seconds 600 --output "$WORK/dual.json"
adb -d shell am force-stop org.xuanhui.bleprobe
```

- 默认连续测试。指定 600 秒时，双链阶段每 30 秒安排一次匿名状态回读，另有已认证的连接数、堆和栈采样。检查开启双链前后与 Mac 断开、重连、双端退出各阶段的连接数。脚本检查同一启动和目标主机名，无法证明采样间从未掉线。
- 双链期间 Android、Mac 和 LAN 轮流修改真实亮度与色温目标共 5 次。每次都核对写应答、双方独立收到的通知、版本号和 LAN 状态。Mac 重连后第 6 次写入恢复原始目标，确认两端退出并注销测试登录。脚本不发送开灯指令。若中途失败，可能留下修改后的目标，先核对当前值再决定如何恢复。
- 报告的 `free_heap`、`min_heap` 和 `largest` 取自已认证的 `/api/homekit`，`stack_free` 是 NimBLE Host 历史最小剩余栈。单位为字节。HTTP 采样本身有开销，和串口测量的 Internal 或 DMA 堆口径不同。
- 单独调试可在 `with Probe() as phone` 内调用 `open(address)`、`write(bytes)`、`poll()`、`read()`、`close()`。写入使用 4 字节控灯帧，`poll()` 取出自上次调用以来的通知列表，每帧 12 字节。`http(ip, path, body=None, token=None)` 返回状态码和解析后的对象，传字典时发 POST。该工具仅适用于已授权的专用 USB 调试环境，退出上下文自动释放本地 ADB 转发。

## 已配对 Android 的 BLE 固件更新

更新会写入备用分区并重启开发板。先关闭灯光与配对窗口，断开其他 BLE 客户端并暂停其他控制。手机与板须已配对，探针保持运行。电脑通过有线 ADB 传输，手机通过 BLE 更新设备并核对启动结果。此流程无需 Wi-Fi 或管理密码。

当前固件与目标固件都应支持 BLE OTA。使用 ESP-IDF Python（含 `cryptography`），预先留存与当前运行镜像对应的原始应用 `.bin`，准备由[签名工具](../../../ble_ota_sign.py)生成的目标 `.xhota` 以及当前设备信任的 Ed25519 公钥（SPKI PEM）。私钥仅用于离线签名。

```sh
"$PY" -B tests/ble/android/ble_update.py --android "$BLE_ADDR" \
    --current "$CURRENT_BIN" --package "$SIGNED_XHOTA" --public "$PUBLIC_PEM" \
    --output "$WORK/ble-update.json"
```

- 工具先验证签名、镜像校验值、项目和版本，拒绝混用开发版 `-dev-no-pd` 与正式版。目标和当前应用的 ELF SHA-256 必须不同。连接后检查灯光目标为关、ATT MTU 至少 104、当前运行槽和 ELF 与预期一致，才发送一次签名包头。
- 每批最多 16 KiB，手机按协商 MTU 切成最多 240 字节的数据片段并逐片等候写入应答。工具每批核对板端已处理的累计字节数，全部完成后提交。传输中止或提交应答丢失时不会重发。提交结果不明时只重新连接并读取启动结果。
- 首次 USB 烧录的镜像可能还没有 OTA 确认记录，报告会保留原槽的 `from_valid`。仅当同一已配对地址重新上线、切换到另一运行槽、目标 ELF 匹配且新镜像已确认时，`pass` 才为 `true`，退出码为 0。失败后先核对实际运行镜像与设备状态。遇到 `ota_service_missing_or_cached` 时检查当前固件及手机的服务发现结果。
- `--output` 要求新文件，省略时结果输出到标准输出。报告中 `elapsed_s` 为总耗时，`transfer_s` 为应用数据传输耗时，`confirmed_bytes` 为已核对的累计字节。每约 128 KiB 及关键阶段记录 `free_heap`、`min_heap`、`largest` 和 OTA 工作任务的 `stack_free`，单位均为字节。重启后堆和栈低水位重新统计。

主机模拟回归使用 `"$PY" -B -m unittest discover -s tests/ble/android`，不访问手机或开发板。缺少 `cryptography` 时将跳过签名更新测试。
