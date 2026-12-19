# Aureveil Light Hub

ESP32-C3-FH4（4 MB）本地管理页支持 2.4 GHz Wi-Fi 配网、管理密码登录和应用固件 OTA。页面、样式及图标随固件提供，手机直连设备热点时也可使用。

## 灯光与供电验证

**当前 8 串样板用 `./ota.py --sw2`。** [本地 SW2 版](tests/sw2/SAMPLE.md)上电关灯，所选 PD 固定档达到 36 W 且不超过 3 A、供电稳定后，短按中键开关灯，朝 USB-C 拨调暗、反向调亮，按住中键调色温。无需电脑准备试验，开灯后没有 5 秒倒计时。亮度目标 1–100%，双路合计最高 8192/8192（100%）。输入功率和持续温升尚未标定。

阶段 7 已提供受管理会话保护的 [GET /api/light 与 POST /api/light](tests/api/README.md)。按键与接口共用开关、亮度和色温目标。可用版本和回读区分已接收的目标、正在渐变的输出与供电限制。带载测试版未准备时仍禁灯，灯光接口不能准备或启动带载试验。现有配网页、管理页及 OTA 验证流程不变。

阶段 6 已接入[灯光记忆与 SW1 恢复出厂](tests/settings/README.md)。亮度、目标色温和上次中键长按调色方向在停止调节约 2 秒后保存，重启保持关灯。登录后可在 `GET /api/pd` 查看 `memory` 和 `sw1`。

**SW1 是 BOOT 键。正常运行时按住满 8 秒且不足 13 秒再松开，稳定释放 200 ms 后将清除 Wi-Fi、管理员凭据、会话及灯光偏好并重启。** 提前松开、按满 13 秒均取消。供电获准时，5 秒提示一次，8 秒提示两次。没有可用灯光预算时只有日志提示，恢复出厂功能仍然有效。不要在上电时按住 SW1 进行这项操作。

阶段 5 已接入 [SW2 本地控制与验收步骤](tests/sw2/README.md)。中键短按开关，长按交替调冷暖。向 USB-C 拨减亮度，反向拨加亮度。按键识别不依赖网络。当前普通版仍受未标定保护，独立带载版在未准备时仅记录按键及意图，需通过 `local` 单次测试才能带灯验证。登录后在 `GET /api/pd` 的 `sw2` 字段查看手势和松手确认时间。

阶段 4 已在动态功率预算上接入[统一灯控、Gamma、混光和软开关](tests/light/README.md)。普通版出厂关灯，记忆 50% 和 4000 K。持续功率和输入峰值尚未标定，普通版保持 EN 与双路 PWM 关闭。登录后可从 `GET /api/pd` 的 `light` 和 `power` 字段读取目标、中间值、限载原因、计数回读及计算自检。在已绑定的 Mac 上运行 `/usr/bin/python3 -B tests/power/verify.py 5` 可只读复核普通版五次。

[板级验收](tests/board/README.md) · [PD 协商与选档](tests/pd/README.md) · [动态限载、空载记录和带载验收](tests/power/README.md)

8 串灯板使用[独立带载测试版](tests/load/README.md)验证单色、混光、调色和渐变反向。仅 `./ota.py --load-bench` 会构建并上传该版本。普通 `./ota.py` 保持阶段 3 的标定限制。

## 从启动测试固件迁移

首次用 USB 写入 bootloader、双 OTA 分区表、OTA 数据与应用。此前只打印 `hellow world` 的固件使用单应用分区，需要完成这一步才能在网页中更新。

在本目录执行，端口替换为 Hub 实际的 `/dev/cu.usbmodem…`：

```sh
source "$HOME/.espressif/tools/activate_idf_v6.1.sh"
idf.py build
idf.py -p /dev/cu.usbmodemXXXX flash
idf.py -p /dev/cu.usbmodemXXXX monitor --no-reset
```

如果从旧工作副本编译且已有本地 `sdkconfig`，在 menuconfig 中选择 **Two large size OTA partitions** 并启用 **Bootloader app rollback support**。编译输出应包含 `ota_data_initial.bin` 和两个各 1700 KiB 的应用槽。实装 R4、未焊 R3 时，USB-C 直连 ESP32-C3。通常 esptool 能自动进入下载模式；如需手动进入，按住 SW1 给板子上电。手动烧录后松开 SW1，完全断电再上电。

## 首次配网

1. 未配网的 Hub 上电后会广播 `Aureveil-Hub-XXXX`。用手机直接加入，无需密码或串口。如果手机提示此网络无法上网，请选择保持连接。
2. 在浏览器打开 [配网页](http://192.168.4.1)。选择 2.4 GHz Wi-Fi（也可手动输入隐藏 SSID），填写该网络的密码并设置设备管理密码。首次配网使用开放热点和 HTTP，请在可信环境中操作。
3. Hub 连到路由器、获得 IP 并保存配置后会自动关闭热点。手机切回刚配置的 Wi-Fi，打开 [设备管理页](http://aureveil-hub.local) 并用管理密码登录。如果手机无法解析这个地址，可使用配网成功页显示的 IP，也可在路由器的设备列表中查找。
4. 首次配网失败时，热点会保持开放，方便更正设置。已配网的 Hub 在重启或路由器掉线后只重试已保存的 Wi-Fi。要更换网络，请在原网络仍可用时登录管理页修改。修改 Wi-Fi 和上传 OTA 固件均需管理密码登录。

## 后续无线调试

### macOS 一键 OTA

在本目录执行 `./ota.py`，或用 VS Code 打开本目录，选择「终端 → 运行任务 → Aureveil Hub: 编译并通过 Wi-Fi 更新」。脚本运行 `idf.py build`，校验应用镜像，自动登录并上传。设备重启后，脚本会核对启动标识、实际运行分区、镜像哈希和 OTA 确认状态。正常更新应用时只需给板子供电，无需连接 USB 数据线或按 BOOT。

| 场景 | 命令 |
| --- | --- |
| 新电脑首次绑定，或更新钥匙串中的管理密码 | `./ota.py --setup 设备IP` |
| 验证自动登录并退出，保持当前固件运行 | `./ota.py --check` |
| 同一块板子的 IP 有变化，核对 MAC 后更新地址，不烧录 | `./ota.py --ip 新IP` |
| 编译、上传、重启并验证 | `./ota.py` |
| 原 8 串样板，SW2 自主开关和调光，固定 PD 档 ≥36 W、≤3 A | `./ota.py --sw2` |
| 原 8 串样板，单次台架试验，合计占空比限制 10% | `./ota.py --load-bench` |

请将表中的 IP 替换为设备的局域网 IPv4 地址。首次绑定时核对终端显示的 MAC，再按系统提示输入管理密码。脚本通过 macOS 登录钥匙串保存密码，服务名为 `com.aureveil.light-hub.ota`，账户为设备 MAC。可在「钥匙串访问」中搜索服务名管理或删除该条目。本地 `.ota-device.json` 只记录 IP 和 MAC，Git 会忽略它。更换电脑时需要重新绑定。

请让 Mac 和 Hub 位于同一可信局域网。当前管理接口使用 HTTP，登录密码在网络上传输时未加密。脚本登录会使浏览器原有的管理会话失效。脚本优先使用当前环境的 `idf.py`，找不到时自动加载 `~/.espressif/tools/activate_idf_v6.1.sh`。

### 浏览器手动更新

在本目录运行 `idf.py build`，然后在「固件与设备状态」选择 **build/aureveil-light-hub.bin**，点击「安装并重启」。保持供电和网络连接。网页显示上传进度，设备校验镜像后切换备用分区，网页在重启后核对实际运行的固件和分区。同一版本号的调试构建也可以更新。

网页只接受本项目的 ESP32-C3 应用镜像，最大 1700 KiB。上传中断、内容校验失败时不会激活新分区。新固件启动并初始化网络与 HTTP 服务后确认版本，确认前重启可触发 bootloader 回滚。管理密码和 Wi-Fi 参数保存在独立的 NVS 分区。重启后再次操作需要重新登录。后续若变更 bootloader 或分区布局，需要再使用 USB 完整烧录。
