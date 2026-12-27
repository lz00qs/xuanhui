# 玄晖 · XuanHui 固件

面向 [Hub 主控板](../hardware/xuanhui-hub/xuanhui-hub.kicad_pro)（ESP32-C3-FH4，4 MB Flash）的 ESP-IDF 固件工程，内置离线中文 Web 控制台与本地二维码生成器，支持实体拨轮控制、双客户端 BLE 控灯、动态功率限亮、HomeKit 协议（仅用于 Home Assistant 配对，正式接入 Apple 家庭需 Apple IoT 证书）与局域网、蓝牙双分区签名 OTA。

相关文档：[使用与首次点灯指南](../docs/user-guide.md) · [烧录与 OTA 教程](../README.md#三固件编译与烧录教程) · [HTTP API 参考](../docs/http-api.md) · [硬件架构与电气规格](../docs/hardware-guide.md) · [测试套件说明](tests/README.md)

## 目录结构

| 路径 | 职责 |
| --- | --- |
| [main/](main/CMakeLists.txt) | 核心固件源码（板级驱动、CH224Q、PD/功率策略、调光与 PDM、拨轮与 BOOT 按键、NVS、网络/HTTP/OTA、蓝牙、HomeKit） |
| [main/web/](main/web/index.html) | 离线前端页面与 SVG 图标，由 [pack-web.py](main/pack-web.py) 在编译时 gzip 压缩打包进固件 |
| [homekit/](homekit/sdk.cmake) | 固定版本的 Espressif ESP HomeKit SDK 获取脚本、适配补丁与[第三方许可说明](homekit/third-party.md) |
| [ota.py](ota.py) | 应用镜像校验/打包工具，及 macOS 局域网一键 OTA 脚本 |
| [ble_ota_sign.py](ble_ota_sign.py) | 生成 OTA 专用 Ed25519 密钥、公钥头文件，签署和验证两条传输路径共用的 `.xhota` 包 |
| [tests/](tests/README.md) | 主机 C 单元测试、Web 逻辑与无头浏览器测试、实机验收脚本 |

## 开发构建

需要 **ESP-IDF 6.1**（首次构建需要 `patch` 工具以及访问 GitHub 与 ESP 组件仓库）。在 `firmware/` 目录激活环境后构建：

```sh
cd firmware
source "$HOME/.espressif/tools/activate_idf_v6.1.sh"
idf.py build
```

默认固件包含拨轮、网页功率配置、BLE 控灯和 HomeKit。每盏灯通过自己的 `xuanhui-hub-xxxx.local` 地址访问，`xxxx` 为 Wi-Fi STA MAC 的末四位小写十六进制数。

LAN 和蓝牙管理的 `status` 都用完整 Wi-Fi STA MAC 标识灯具，`device_id` 为 12 位小写十六进制字符串。管理员登录后可通过 `manage` 修改 `device_name`，限 1–48 个 UTF-8 字节。自定义名称写入 NVS 的 `xuanhui/xh_device_name`，恢复出厂时清除。未自定义时按原有语言设置使用「玄晖」或「XuanHui」。

改名无需重启，主机名、HomeKit 身份和现有配对保持不变。HomeKit 配件名和 Bonjour 的 `_http._tcp`、`_hap._tcp` 实例名均为完整设备名称加一个 ASCII 空格和 Wi-Fi STA MAC 末四位大写十六进制数。蓝牙 GAP 和扫描响应使用同一后缀，名称部分只取前 24 字节内的完整 UTF-8 字符。两条连接占满时仍可更新 GAP 名称，恢复广播后使用新名称。详见[管理接口](../docs/http-api.md)。

- **固件版本**从仓库根目录的 [VERSION](../VERSION) 读取。设备报告镜像里的版本，OTA 文件名也从镜像读取。
- **依赖锁定**：[homekit/sdk.cmake](homekit/sdk.cmake) 下载 [Espressif ESP HomeKit SDK `613f0a7`](https://github.com/espressif/esp-homekit-sdk/tree/613f0a755eccfe7f1ec8f0163e70f151484e5d9b)，校验后应用 [sdk.patch](homekit/sdk.patch)。组件版本由 [dependencies.lock](dependencies.lock) 锁定。
- **构建产物**　USB 完整烧录用 `idf.py flash`。本地开发构建自动导出 `build/ota/xuanhui-hub-v<版本>.xhota`，供网页、App 与 `./ota.py` 更新。保留同名 `.bin` 用于离线签包、旧设备迁移及开发者模式。使用外部公钥时请[单独签包](#签名和传输)。
- **单次带载台架**：`idf.py -B build-load -DXH_LOAD_BENCH=ON build`。该模式只用于限时低占空比排查（两路合计上限 819/8192），使用独立的 [dependencies.load.lock](dependencies.load.lock)。它沿用工程根目录的 `sdkconfig`，不启用蓝牙或 HomeKit。各档共用 `managed_components/`，请依次构建。
- **占用相关默认值**：[sdkconfig.defaults](sdkconfig.defaults) 选用 size 优化，关闭设备主动 mDNS browse；仍保留 `.local` 解析应答与 `_http._tcp`、`_hap._tcp` 发布。默认固件使用 `build/sdkconfig`，避免沿用启用 BLE 前的工程根目录配置。如有自定义选项，请用 `idf.py menuconfig` 核对。

### CH340 空载开发板

ESP32-C3、4 MiB Flash、未接 CH224Q 的开发板使用独立构建。开发版走 UART0，波特率 115200，版本后缀为 `-dev-no-pd`。不编译 CH224Q 驱动，不启动 PD 任务，`/api/pd` 返回 `no_pd`，没有供电预算。可用 BLE 或 LAN 协议测试工具在关灯时写入亮度和色温预设。开灯会被拒绝。默认固件保留真实 I²C 探测与 USB Serial/JTAG。

```sh
idf.py -B build/ch340 -DXH_DEV_BOARD=ON build
# 首次烧录到专用空载板时指定其串口
idf.py -B build/ch340 -DXH_DEV_BOARD=ON -p "$PORT" flash
```

两个构建沿用同一分区表、工程名和 OTA 机制。空载构建的 OTA 文件在 `build/ch340/ota/`，只用于这类开发板。给灯具更新请选 `build/ota/` 中的默认镜像。

### CH340 App 测试板

<!-- app-test-kit:start -->

只需一块带 **4 MiB Flash、CH340 和 UART0** 的 ESP32-C3 裸板。请勿连接灯板、驱动电路或实际负载。测试版通过串口模拟 SW1、SW2、CH224Q 供电与 EN、PWM、PDM 回读，不初始化这些外设。手机或电脑使用正常的玄晖控制台，BLE 加密与绑定、Wi-Fi、Web、HomeKit、NVS、OTA 写入和启动回滚都在芯片上运行。默认名为「玄晖 测试板 XXXX」，以串口 `status` 的完整 `id` 核对目标。测试板仅限可信环境，能操作串口的人也能确认配对、确认开发者模式或清空本板。

**使用预编译套件**　解压到同一目录，安装 Python 3，在解压目录运行 `python -m pip install pyserial esptool`。将 `PORT` 换成实际 CH340 端口，例如 macOS 的 `/dev/cu.usbserial-1130` 或 Windows 的 `COM5`。

仅在首次初始化专用裸板时执行以下命令。**合并镜像会覆盖起始区域、分区表和 NVS**。USB 烧录不检查目标板型，请先核对端口。

```sh
python -m esptool --chip esp32c3 -p PORT write-flash 0x0 xuanhui-app-test-usb-a.bin
```

已初始化的测试板只需 `pyserial`，运行 `python console.py --port PORT` 即可。控制台默认 115200 波特。只有一个 CH340 时可省略 `--port`。可用 `--id` 指定串口返回的 12 位小写设备 ID。部分转接板在打开串口时自动复位，请保持交互会话，在同一会话内完成确认和观察。**OTA 期间保持供电，避免重新打开串口。** 输入 `help` 查看命令，`quit` 退出。

1. 输入 `pair`，等待约 4 秒，`status` 显示 `pair="open"`。在 App 扫描并选择测试板，等 `pair="pending"` 后输入 `accept` 或 `reject`。若手机出现系统配对框，也需在手机确认。`secure` 和 `bonds` 可核对加密连接和已保存绑定。
2. 用 App 设置独立管理员密码、虚拟功率和亮度范围。示例为满亮 24 W、待机 0.8 W、1–100%。可在 BLE 下直接控灯和升级。测试 LAN 与 HomeKit 时再通过 App 连接可互访的 2.4 GHz Wi-Fi。串口不接收凭据。
3. 按需使用下表命令。`warm` / `cool` 为控制值，`read_warm` / `read_cool` 为虚拟寄存器瞬时读数。低亮 PDM 下两者可不同。`image` 为运行镜像的 ELF SHA-256，`valid` 表示已确认启动。

| 交互命令 | 作用 |
| --- | --- |
| `status`、`watch` | 单次或连续读取状态，Ctrl+C 结束连续读取。普通串口终端可直接发送 `XHT status` 等带换行的单条板端命令 |
| `smoke` | 控制台自检。关灯、退出配对后依次检查十种供电输入并恢复原档。已设功率时还模拟开关、核对输出回读并关灯 |
| `pair`、`accept`、`reject` | SW1 按住 3.6 秒，或对当前配对申请模拟 SW2 中键、左键。不会自动授权 |
| `key left 150`、`key right 150`、`key middle 150` | 模拟 SW2 调暗、调亮、开关。时长 80–8000 ms，松开后间隔至少 250 ms。长按中键可调色温 |
| `stop`、`confirm` | 短按 SW1 关灯或退出配对。开发者模式须由管理员先申请，再单独输入 `confirm` |
| `pd 5`、`pd 9`、`pd 12`、`pd 15`、`pd 20`、`pd low` | 依次为 5 V/1 A、9 V/2 A、12 V/2.5 A、15 V/3 A（启动默认）、20 V/3 A、12 V/1.5 A。前两档仅维护，`low` 用于验证限亮 |
| `pd none`、`pd bad`、`pd over`、`pd io` | 模拟无 PD、能力帧校验失败、可用电流超过 3 A、I²C 读取失败。用 `pd 15` 恢复 |
| `fault`、`restart` | 注入一次输出回读错误。仅当 `output="board_fault"` 时可模拟 SW1 长按重启 |
| `reset 设备ID` | **不可撤回**。核对本板完整 ID、关灯并退出配对后，模拟 SW1 长按恢复出厂，清空实际配置与绑定 |

**升级选择**　使用新版控制台和 `X.Y.Z-app-test-a`、`-b` 交替升级。`-r` 专门验证失败路径，有可回退镜像时在 OTA 首次启动确认前主动报错。预期回到上一个有效槽，`other_invalid=1`。不要用 R 初始化。测试版、`-dev-no-pd` 空载版和正式版 OTA 互相拒绝。虚拟读数无法验收真实功率、发光、按键手感或电气保护。

<!-- app-test-kit:end -->

**从源码构建**　在 `firmware/` 激活 ESP-IDF 后执行下列命令，先把 `PORT` 设为专用裸板串口。

```sh
tests/app-test/build.sh
# 首次 USB 完整烧录，之后用 App 或命令行 OTA
idf.py -B build/app-test -DXH_APP_TEST=a -p "$PORT" flash
python -B tests/app-test/console.py --port "$PORT"
```

构建脚本按 B、R、A 顺序编译并校验，最后保留 A。默认使用本地开发密钥，`build/app-test/ota/` 包含三个独立的签名包。`build/app-test/xuanhui-app-test-kit.zip` 只收录 A 版 USB 合并镜像、三份已验签的 `.xhota`、串口工具、使用说明和 SHA-256 校验清单。使用外部公钥时须按[签名说明](#签名和传输)分别提供各版对应的包。分区烧录可能保留原来的设置和绑定。详见[实板验收](tests/README.md#ch340-app-测试板)。

## BLE 控灯协议

[配对步骤](../docs/user-guide.md#蓝牙控灯) · [Flutter 客户端](../app/README.md) · [管理 API](../docs/http-api.md#get--post-apible) · [macOS 测试工具](tests/ble/README.md) · [Android 与双连接测试](tests/ble/android/README.md)

默认固件、CH340 空载版和 App 测试板使用 NimBLE 外设角色，保留 Wi-Fi 共存、2 条连接、3 个控制器活动位、2 个并发安全过程和 4096 B Host 栈。最多保存 5 份绑定。灯具使用 **LE Secure Connections Just Works**，由 SW1 开启配对、SW2 确认本次申请。无需配对码，Just Works 不提供中间人攻击防护。仅在可信环境中操作，并确认请求来自本人当前选择的设备。

控灯、版本、管理和 OTA 特征仅接受已绑定、使用 16 字节密钥的加密连接。修改[管理设置](../docs/http-api.md#蓝牙设备管理特征-45e70108)另需管理员登录，蓝牙管理会话仅对当前连接有效。已绑定设备可离线重连。连接已满、没有绑定且未开放配对、换网、OTA 或恢复出厂期间暂停广播。恢复出厂同时清除 NimBLE 的 `nimble_bond` 命名空间。

服务 UUID 为 `45e70101-a18b-4c70-b0c3-719a2211550f`。各特征只替换 UUID 第一段，所有多字节整数均为无符号小端序。控灯使用 ATT MTU 23 即可。固件首选 MTU 247，蓝牙升级要求至少协商到 104。

| 特征首段 | 操作 | 数据 |
| --- | --- | --- |
| `45e70102` | 公开读取 | ASCII `XH-HUB-01/1`，不带末尾 NUL |
| `45e70103` | 受保护的有应答写入，支持时可读 | 读取返回与 `45e70104` 相同的 12 字节状态，供客户端保持通知订阅时独立回读。写入 4 字节。开关 1 字节（0 关、1 开、255 保持），亮度 1 字节（1–100），色温 2 字节（2700–5000 K）。亮度或色温为 0 时保持原值，至少指定一项 |
| `45e70104` | 受保护的读取与通知 | 12 字节。开关 1 字节，亮度 1 字节，色温 2 字节，本次启动的目标版本号 8 字节 |
| `45e70107` | 受保护的只读特征，可选 | 当前运行的应用版本，取自 `esp_app_get_description()->version`，ASCII 文本，不含末尾 NUL。例如 `1.0.0-dev-no-pd` |
| `45e70108` | 受保护的有应答写入与读取，可选 | [设备管理分帧协议](../docs/http-api.md#蓝牙设备管理特征-45e70108)，支持状态、上报客户端名称、登录、配网和管理设置 |
| `45e70109` | 公开读取、有应答写入 | [按键配对](#按键配对特征-45e70109)。读本连接的 1 字节状态，写单字节 `01` 申请 |

例如写入 `ff 25 ac 0d` 会把目标调为 37%、3500 K，保持原开关。长度不符返回 ATT `0x0d`，字段无效返回 `0x13`，供电、按键等条件不允许时返回应用错误 `0x80`。与 [HTTP 灯光接口](../docs/http-api.md#get--post-apilight) 共用供电准入、亮度范围、偏好保存与原子更新。写应答表示已接收目标，不能证明实际光输出。

玄晖桌面和 Android App 仅在开灯时允许调节亮度与色温。BLE 和 HTTP 协议仍支持关灯时写入预设，网页和测试工具可继续使用。

客户端在连接后读取基线、订阅状态，再按需回读。`45e70104` 中的目标版本号只在目标变化时递增，重连后重新读取。BLE 写入触发发布，其他来源的变化在有连接时约每 100 ms 检查。快速连续更新可合并为最新状态。每条连接独立订阅。订阅前或暂停通知期间成功读取状态后，若另一端又改变了目标，固件会在订阅生效后补发最新状态。通知无应用层回执，漏掉变化时以最新读取为准。

应用版本特征 `45e70107` 追加在升级特征之后，保留原有特征与 CCCD 句柄顺序。客户端应兼容缺少该特征的旧固件。升级确认仍以运行槽、ELF SHA-256 与启动确认位为准。

### 按键配对特征 45e70109

上电满 3 秒后按住 SW1 **3–5 秒**再松开，灯具开启配对窗口并按认领状态临时开放 Wi-Fi 热点。关灯后，管理员也可通过 [`/api/ble`](../docs/http-api.md#get--post-apible) 或蓝牙管理端点 `ble` 发送 `{"pair":true}`，只开启蓝牙配对窗口，保持热点关闭。旧固件未返回 `remote_pairing=true` 时使用 SW1。

两种窗口最长 **180 秒**，供电允许时主灯呼吸。短按 SW1 或发送 `{"pair":false}` 可提前退出。退出后不会自动开灯。每台新客户端都需 SW2 确认。`-dev-no-pd` 空载版也需使用相应按键。仅 [App 测试板](#ch340-app-测试板)提供串口模拟按键。

绑定记录完整且绑定数小于 5 时，窗口内为新设备预留 1 条连接，最多接受 1 台已绑定客户端。开窗时若两台已连接，断开本次连接较早的一台，保留其绑定。只有一台已连接则保持连接。窗口内拒绝超出限额的已绑定客户端重连。退出后恢复 2 条连接的上限，新绑定的设备继续占用其连接，旧设备重连须等空位。绑定数已达 5 或绑定记录不完整时，管理接口拒绝启动配对。此时用 SW1 开窗不预留连接，也不主动断开现有设备。

先核对 `45e70102` 身份，再读取 `45e70109-a18b-4c70-b0c3-719a2211550f`。读取无副作用。新特征追加在原有服务末尾，旧版固件可能缺少该特征。

| 状态值 | 含义与客户端操作 |
| --- | --- |
| `0` | 未开放申请或绑定已满。不要主动发起系统配对 |
| `1` | 当前可申请。仅在用户点选灯具添加新绑定时写一次 `01`，不在扫描、重连或升级后发出 |
| `2` | 本连接正在等待灯具确认。主灯三闪后保持提示亮度，释放拨轮再按 SW2 中键同意，朝 Type-C 口拨动拒绝 |
| `3` | SW2 已同意，主灯提示结束，临时热点关闭。灯具发起系统配对与加密，最长 30 秒，截止时间不超过原配对窗口 |
| `4` | 已绑定且加密，可订阅状态并访问受保护特征 |
| `5` | 另一条连接正在申请，稍后再试 |
| `6` | 已有绑定，正在恢复加密。等待完成，无需再次申请 |

**验证已有绑定**　App 自动重连时只读本连接的配对状态。读到 `4` 即确认绑定，读到 `6` 时等待加密恢复。私有地址可能延迟解析，首次读到 `0` 或 `1` 时需复查。只有在灯具持续未识别该绑定时才提示重新配对。离线、超时或其他设备正在配对都不足以判定绑定已失效。

绑定记录不完整或无法确认存储结果时，已识别的有效绑定仍可恢复加密。未知客户端读取配对状态可能收到 ATT `0x85`，此时保留本地记录，稍后再验证。灯具在此期间拒绝新增绑定。

写入 `01` 的应答只表示收到申请。客户端可每 500 ms 读取一次配对状态，直到收到 `4`。拒绝或超时会断开申请连接，客户端可主动断开以取消。申请冲突或窗口关闭时写入可返回 ATT `0x85`。断线后先重新读取状态，避免自动重发。若旧固件缺少 `45e70109`，按原固件说明进行系统配对。

SW2 同意后，[`/api/ble`](../docs/http-api.md#get--post-apible) 的 `pair_mode` 为 `false`，`securing` 为 `true`，此时仍可取消。固件只接受本次申请连接，在授权期限内核对加密状态和双方绑定记录。等待按键或系统配对时拒绝换网，配对和清除绑定期间拒绝 OTA。

**客户端身份**　通过已绑定、已加密的 `45e70108` 读取 `status` 时，无需登录管理员即可获得当前客户端的 `ble_peer_id`。该标识包含蓝牙地址类型和身份 MAC，与配对列表中的 `devices[].id` 一致。灯具的 `device_id` 仍使用完整 Wi-Fi STA MAC。详见[设备管理分帧协议](../docs/http-api.md#蓝牙设备管理特征-45e70108)。

**客户端名称和备注**　已绑定的客户端通过加密蓝牙连接上报本机系统名称，只允许更新自身名称。管理员通过 LAN 或蓝牙管理端点 `ble` 读取 `devices` 列表，按 `id` 为客户端设置备注。名称与备注各限 48 个 UTF-8 字节，独立保存在灯具 NVS 中。详见[蓝牙管理接口](../docs/http-api.md#get--post-apible)。

**解除蓝牙配对**　通过已启用的 LAN 登录后，可将该客户端的 `id` 填入 `remove` 字段并确认删除，也可确认解除全部配对。删除单台设备前须先退出配对、完成或取消加密绑定。解除配对会清除对应的客户端名称和备注，恢复出厂会清除全部记录。重新配对前，在被删除客户端的系统蓝牙设置中忽略这盏灯。

支持 `local_bond_clear` 的固件在绑定已满或检测到单侧绑定残留时，还可按[本地清除步骤](../docs/user-guide.md#解除蓝牙配对)操作。配对窗口内无待确认申请时，向远离 USB-C 口的一侧拨住 SW2 至少 6 秒，松开约半秒，从第一次松开起 10 秒内再向同侧拨满 2 秒。操作结束后须重新开窗配对。若删除未能持久化，固件报告 `incomplete_bonds` 并暂停新增和再次清除，请重启后核对。清除蓝牙绑定保留其他设置。

**热点和连接开关**　仅在 SW1 开启的窗口内临时开放热点。固件确认双方绑定记录均为空且没有管理员后，才开放 `XuanHui-XXXX`。其余情况使用 WPA2 `XuanHui-Recovery-XXXX`。已绑定但未设管理员时，先退出配对，再通过已绑定的蓝牙客户端创建管理员。即使 LAN 或 BLE 已关闭，按键仍可临时开启配对入口。成功配网后持久启用 LAN，成功绑定后持久启用 BLE。开机和长期断网都不会自动开热点。详见[首次配网](../docs/user-guide.md#1-首次配网)。

**灯效与恢复出厂**　没有配置灯具功率时只允许提示灯效，临时按满亮 36 W、待机 1 W 计算预算，提示亮度上限 10%。供电不足或空载版不点亮，常规开灯仍需有效功率配置。要恢复出厂，先关灯并松开 SW1，再按住至少 10 秒，五闪后松手。用来急停关灯的按压不会触发恢复出厂。

### 启动与故障恢复

蓝牙同步时，固件会核对 Flash 与内存中的本端、对端记录数及存储长度。遇到读取失败、格式不符或漏载，禁止首次认领，保留原记录。新机若在启动蓝牙主机前就已核实两侧均为空，蓝牙初始化重试仍失败时也能按 SW1 开窗配网。蓝牙主机一旦启动，后续判断只使用重新核对的结果。

| 条件 | 固件行为与恢复方式 |
| --- | --- |
| [NVS 或设置加载](main/settings.c)失败 | 每轮最多 3 次，间隔 250 ms。若仍失败或网络初始化失败，待验证镜像先尝试回滚。无法回滚或当前镜像已确认时，暂停启动。按键初始化成功时可用 [SW1 恢复出厂](../docs/user-guide.md#启动或恢复出厂失败)，此时没有灯效 |
| [控制任务未启动](main/main.c) | 存储和网络初始化成功，但按键日志、设置或控制任务启动失败时保留 Web 维护入口。若未回滚且 GPIO 已初始化，设备空闲时可在上电满 3 秒后单独按住 SW1 1.5–2.5 秒并松开。EN 回读为低才会重启。此路径不执行恢复出厂 |
| [恢复出厂](main/settings-store.c)中断 | 先提交 `xh_reset=1`，再清理指定配置和蓝牙、HomeKit 记录，最后移除标记。掉电后先完成已授权的清理。每轮失败 3 次后，须重新长按 SW1 授权。清理成功且松开稳定 200 ms 后重启。不会擦除整个 NVS 分区。按键或存储持续故障时需外部检修 |
| [蓝牙初始化或断链](main/ble-control.c)异常 | 可重试的初始化错误最多重试 2 次，再次按 SW1 开窗可额外重试 1 次。断开请求发出后立即撤销访问，若 5 秒内仍未收到断开事件，固件请求重置蓝牙协议栈，其他蓝牙连接也可能暂时中断 |
| [PD 调档](main/pd.c)前关断未确认 | 100 ms 内未确认本次请求对应的 EN 和两路 PWM 均已关闭时，报告 `board_error` 并跳过写入。至少 2 秒后，设备空闲且收到新的关断回读，才重新采样、协商并再次校验关断 |
| [输出保护](main/power.c)锁定 | `/api/light` 的 `output.state` 为 `board_fault` 时禁止自行恢复点灯。[排除故障](../docs/user-guide.md#供电与输出故障)后，避开配对、更新与换网，上电满 3 秒后单独按住 SW1 1.5–2.5 秒并松开。仅当 EN 回读为低才重启，保留配置并保持关灯 |

## 局域网 OTA 与命令行

默认版、CH340 空载版和 App 测试板共用一套签名和板型检查。网页和局域网客户端登录后向 [`POST /api/ota`](../docs/http-api.md#post-apiota) 发送完整 `.xhota`。蓝牙分开发送包头和镜像。设备先用固件内的 Ed25519 公钥验证包头，再核对芯片、工程名和版本类型，写备用槽时计算 SHA-256。签名错误、摘要错误或板型不符都会拒绝更新。空载版仅接受 `X.Y.Z-dev-no-pd`，标准版仅接受 `X.Y.Z`，App 测试板仅接受 `X.Y.Z-app-test-[abr]`。

LAN 与 BLE 共用 **10 分钟**接收总时限。LAN 从进入上传处理开始计时，包含包头。BLE 从进入接收阶段开始计时，还设有 **20 秒**无数据超时。接收失败时保留当前启动槽，解除更新占用。待验证镜像通过板级检查后启动蓝牙。若 `xh_ble_start()` 返回后 5 秒内 GATT 仍不可用，固件会尝试回滚。

在 macOS 的可信局域网内，从 `firmware/` 运行以下命令。首次绑定时按系统提示输入管理密码。后续使用钥匙串登录，并按 MAC 地址核对设备。

| 命令 | 用途 |
| --- | --- |
| `./ota.py --setup 设备IP` | 首次绑定或更新本机钥匙串保存的管理密码，不烧录 |
| `./ota.py --check` / `./ota.py --ip 新IP` | 验证登录，或核对同一设备后更新 IP |
| `./ota.py` | 编译标准版，核验对应签名包并上传，重启后验证运行槽、版本、ELF SHA-256 和启动确认位 |
| `./ota.py --dev-board` | 使用 `build/ch340/` 构建并更新空载开发板 |
| `./ota.py --app-test a IP 设备ID` | 仅更新 App 测试板，可选 `a` 或 `b`。指定串口状态中的 IPv4 地址和完整 ID，单次输入管理员密码，独立于正式灯具的绑定记录 |
| `./ota.py --legacy-bin` | 仅用于缺少 `signed_ota` 字段的旧设备，明确允许传原始镜像完成迁移。旧空载板另加 `--dev-board` |
| `./ota.py --developer-bin` | 仅在新版设备已确认开启开发者模式时传原始镜像。空载板另加 `--dev-board` |
| `./ota.py --load-bench` | 单次带载试验，沿用台架专用的原始镜像流程 |

**开发者模式与空载板构建相互独立。** 开启前退出配对并关灯，登录后[申请开发者模式](../docs/http-api.md#post-apimanage)，在 60 秒内短按并松开 SW1，再确认 `developer=true`。进入配对模式会取消待确认的申请。开启后允许未签名代码在设备上运行，测试结束请主动关闭。两条 OTA 路径始终检查项目、芯片、板型和镜像完整性。收到损坏的签名包时始终拒绝，CLI 也不会自动改传 `.bin`。签名保护更新包来源和内容，HTTP 仍为明文。本配置未启用硬件 Secure Boot 或 eFuse 防降级，已签名的旧版固件仍可能被安装。

## BLE OTA

同一板型的 BLE 和 LAN 升级共用一份签名应用包。不同板型分别生成签名包，不能混刷。旧设备缺少升级特征时，通过 USB 或[局域网迁移](#局域网-ota-与命令行)。已绑定后，使用 [Flutter 客户端](../app/README.md)（Android、iOS、macOS、Windows）即可[升级和确认重启](../docs/user-guide.md#蓝牙固件升级)，无需路由器或 ADB。台架自动化另提供 [Android 探针与上传工具](tests/ble/android/README.md)。

### 签名和传输

默认在首次构建时创建本地开发密钥对 `.ble-ota-keys/{private,public}.pem`，两个构建共用，Git 忽略该目录。私钥仅用于签包，权限为 `0600`，请单独备份。保留与设备对应的密钥，换机重新生成的签名不能用于原设备。发布构建可传入 `idf.py -DXH_BLE_OTA_PUBLIC_KEY=/absolute/path/public.pem build` 固定受信的 Ed25519 公钥，发布私钥由签名方离线保管。使用单独的 OTA 密钥，不复用 HomeKit 或其他用途的密钥。

从旧版 PIN 配对固件增量构建时，请先备份自定义配置。对默认版执行 `idf.py fullclean` 后重新构建，开发板对应 `idf.py -B build/ch340 fullclean`。若保留原配置，请按 [sdkconfig.ble-control](sdkconfig.ble-control) 同步 `CONFIG_BT_NIMBLE_SM_SC_ONLY=0`、`CONFIG_BT_NIMBLE_SM_LVL=2` 和 MTU 247。仍须开启 Secure Connections 并禁用 Legacy Pairing。

在 `firmware/` 下激活 ESP-IDF 6.1 并编译后，可复验自动生成的本地签名包。示例使用默认固件。空载板请将 `BUILD` 改为 `build/ch340`。

```sh
BUILD=build
APP="$BUILD/xuanhui-hub.bin"
LABEL="$(cat ../VERSION)"
if [ "$BUILD" = build/ch340 ]; then LABEL="$LABEL-dev-no-pd"; fi
PACK="$BUILD/ota/xuanhui-hub-v$LABEL.xhota"
python -B ble_ota_sign.py verify --public .ble-ota-keys/public.pem --package "$PACK" --image "$APP"
```

指定外部公钥的构建仅导出应用镜像。将镜像交给签名方，在离线环境中设置和上例对应的 `APP`、`PACK` 路径，使用与内置公钥匹配的专用密钥。验签后将 `.xhota` 放回构建目录的 `ota/` 下，保留版本化文件名。

```sh
python -B ble_ota_sign.py sign --private "$PRIVATE_PEM" --image "$APP" --output "$PACK"
python -B ble_ota_sign.py verify --public "$PUBLIC_PEM" --package "$PACK" --image "$APP"
```

Flutter 客户端读取 `.xhota` 后检查镜像摘要、项目、芯片、版本格式和板型。可在编译应用时用 `--dart-define=XH_BLE_OTA_PUBLIC_KEY=...` 额外启用[应用内验签](../app/README.md#应用内验签)，参数为 32 字节原始公钥的 Base64 字符串。设备始终独立验签。App 从设备读取当前 ELF SHA-256，使用 Android 探针脚本时还需提供升级前的原始应用 `.bin`。

蓝牙升级前关灯、停止配对、断开另一台客户端。默认发送签名包。只有状态字节 62 的低两位均为 1 时，才允许显式选择原始 `.bin`。

### 协议与失败处理

沿用控灯服务的加密和绑定要求，新增两个特征。多字节数字为小端序，写入使用 ATT 有应答写。升级时独占一条连接，停止广播和控灯，复用 HTTP 的升级互斥、PD 暂停、输出关闭、设置保存和启动回滚。

| 特征首段 | 操作 | 内容 |
| --- | --- | --- |
| `45e70105` | 写 | 签名包启动帧 101 B。首字节 `01`，随后为 4 B 原始镜像长度、32 B 原始镜像 SHA-256、64 B Ed25519 签名（签名前 37 B） |
| `45e70105` | 写 | 开发者模式 BIN 启动帧 37 B。首字节 `02`，随后为 4 B 原始镜像长度和 32 B 原始镜像 SHA-256 |
| `45e70105` | 写 | 单字节 `02` 提交，单字节 `03` 取消。按帧长度区分提交和开发者模式启动 |
| `45e70106` | 写 | 4 B 绝对偏移，随后 1 至 `min(MTU-7, 240)` B 应用数据，从 0 连续递增。偏移不含包头 |
| `45e70105` | 读 | 64 B 状态，格式见下表 |

| 字节偏移 | 含义 |
| --- | --- |
| 0–3 | 协议版本 1、阶段、错误、运行槽（16 或 17），各 1 B |
| 4–27 | 6 个 uint32，依次为已处理字节、总字节、空闲堆、历史堆低水位、最大连续空闲块、升级任务栈最小余量 |
| 28–59 | 当前运行镜像的 ELF SHA-256 |
| 60 / 61 | 当前槽已确认、板型，各 1 B。板型 0 为默认版、1 为 CH340 空载版、2 为 App 测试板 |
| 62 | 位 0 表示开发者模式已开启，位 1 表示支持开发者模式。旧版返回 0 |
| 63 | 保留为 0 |

阶段 0 空闲、1 验签和准备、2 接收、3 校验中、4 已选启动分区、5 失败。错误 0 无、1 取消或断链、2 超时、3 签名、4 设备忙或未能安全停灯、5 镜像头或构建类型、6 写入、7 完整性、8 选槽、9 资源不足。ATT 应用错误 `0x81` 至 `0x84` 分别表示忙、偏移或范围、报文格式或未收齐、资源不足。

启动帧通过校验后，等待阶段 2 再传数据。写应答只说明已进入有界队列。通过状态读核对进度，收齐后才提交。板端先核对芯片、项目和版本类型，拒绝空载与正式镜像混用。仅把原始应用写入备用槽。收到提交后比较摘要并调用 ESP-IDF 镜像校验，成功才选择新槽，约 1.8 秒后重启。提交前断链、取消、20 秒没有数据或传输累计达到 10 分钟，终止本次更新，保留当前启动槽。从头重新上传，不能续传。若提交时丢失应答，先重连检查运行槽、ELF 和启动确认位，避免重复提交。新镜像需通过板级自检并启动 GATT 才会确认。

## NimBLE 实验构建

`XH_BLE_LAB=off` 使用上述正式控灯服务。选择以下实验档位时，仅提供另一套 **RAM 模拟灯** GATT 服务，Wi-Fi/LAN、PD/灯控和 HomeKit 保留。实验服务与正式服务的 UUID、授权和数据格式不同。实验版使用专属构建目录及其中的 `sdkconfig`，不能与 `XH_LOAD_BENCH` 同时启用。

```sh
# 在 firmware/ 目录，激活相同的 ESP-IDF 环境后执行
for p in stock3 periph3 periph2 small2 flash2; do
    idf.py -B "build-ble-$p" -DXH_BLE_LAB="$p" build || exit
done
```

| 档位 | Host 连接 / 控制器活动上限 | 对照目的 |
| --- | ---: | --- |
| `stock3` | 3 / 6 | 保留 Central/Observer、GATT Client 和 BLE 5 功能，TinyCrypt、首选 MTU 256、prepare 队列 64；接入实验服务的宽配置对照 |
| `periph3` | 3 / 4 | 仅保留所需 Peripheral/Broadcaster 和 GATT Server，关闭 Host BLE 5 扩展，以 mbedTLS 为 Host 加密后端、首选 MTU 23、prepare 队列 4；保留控制器连接与安全能力 |
| `periph2` | 2 / 3 | 同 `periph3`，减少连接和活动上限；优先上台架 |
| `small2` | 2 / 3 | 同 `periph2`，仅缩小 MSYS2/ACL-from-LL/EVT/discard 池（24/24/30/8 → 12/16/16/4）；待验证突发流量与重连 |
| `flash2` | 2 / 3 | 同 `periph2`，将 BLE 控制器代码移至 Flash；仅用于评估省 IRAM 的代价，擦写 Flash 时 BLE 可能异常 |

所有档位保留 Wi‑Fi/BLE 共存、LE Secure Connections 与 NVS bond store，配置 5 个 bond、12 个 CCCD 记录和 4096 B Host 任务栈。**仅用于隔离台架**：LESC Just Works 没有 MITM 防护，不是生产授权。实验项目 `xuanhui-ble-lab` 带 `-ble-<档位>` 版本后缀，不生成正式 OTA 包，生产 CLI 和生产固件拒绝实验项目镜像；不同实验档位之间没有项目名隔离，且实验版仍共用正常固件的 LAN 发现方式和应用 NVS 空间。不要连生产 LAN、复用其凭据或在现网灯上试验。详见[台架验收](tests/README.md#资源占用与-nimble-实机验收)。

### periph2 扫描诊断构建

`XH_SCAN_DIAG` 默认关闭，只能与 `XH_BLE_LAB=periph2` 一起在独立的 `build-ble-periph2-diag` 目录构建。工程名仍为 `xuanhui-ble-lab`，版本追加 `-diag`，例如 `1.0.0-ble-periph2-diag`。不改变 Wi-Fi/BLE 配置、分区或 OTA 准入条件。

```sh
# 在 firmware/ 目录，激活 ESP-IDF 6.1 后执行
idf.py -B build-ble-periph2-diag -DXH_BLE_LAB=periph2 -DXH_SCAN_DIAG=ON \
    merge-bin --format raw --pad-to-size 4MB -o xuanhui-ble-periph2-diag-factory.bin
```

构建目录下的 `xuanhui-ble-periph2-diag-factory.bin` **仅用于专用板 USB 整片写入**；`xuanhui-ble-lab.bin` **仅用于已联网实验板的网页 OTA**；同次构建的 `xuanhui-ble-lab.elf` 留作解析崩溃地址。参见[扫描诊断步骤](tests/README.md#periph2-扫描诊断首轮-usb后续-ota)。

需单独验证 BLE 广播是否影响手机连接时，再加 `-DXH_SCAN_AB=ON`，使用独立目录，保留普通诊断镜像：

```sh
idf.py -B build/scan-ab/build-ble-periph2-diag-ab -DXH_BLE_LAB=periph2 \
    -DXH_SCAN_DIAG=ON -DXH_SCAN_AB=ON build
```

版本后缀为 `-diag-ab`。广播开关仅在这个构建的未配网热点生效、不写 NVS，重启后默认广播；Wi-Fi 扫描参数及 BLE 初始化不变。参见[不配网的 BLE 广播对照](tests/README.md#periph2-配网热点ble-广播-ab)。

如果 Mac 不能离开当前网络，改用专用 `-diag-usb` 构建（与 `XH_SCAN_AB` 互斥）：

```sh
idf.py -B build/scan-usb/build-ble-periph2-diag-usb -DXH_BLE_LAB=periph2 \
    -DXH_SCAN_DIAG=ON -DXH_SCAN_USB=ON build
```

该实验版通过板载 USB Serial/JTAG 查询状态、切换 BLE 广播及触发扫描，不开放 HTTP 广播开关。扫描由板内回环向原 `/api/scan` 发起一次请求，不发送扫描列表到串口。广播开关和扫描限未配网台架；产物是实验室应用镜像，不用于生产 OTA。见[串口广播对照](tests/README.md#periph2-配网热点串口触发-ble-广播对照)。

## Flash 与静态 SRAM 测量

2026-12-26 整机带载验收的默认版 `1.0.0`（ELF 前缀 `1fabc4b568ab`）应用镜像为 1,347,808 B。每个 OTA 槽容量 1,740,800 B，剩余 392,992 B（22.6%），签名包额外的 101 B 仅用于传输。`idf.py size` 报告静态 DRAM 用量 127,521 B、链接余量 193,775 B。运行时堆和任务栈另见[整机带载实测](tests/README.md#flutter-双端长时间压力测试)。

下表记录早期统一管理改动前后的构建对照，单位为字节。两者版本号均为 `1.0.0`，改动前已支持双连接控灯和蓝牙签名升级。

| 构建 | 应用镜像 | 相比统一管理前 | 单槽剩余 | 静态主 SRAM | 静态增量 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 灯具默认版 | 1,339,504 | +10,416 | 401,296 | 127,425 | +136 |
| CH340 空载版 | 1,319,696 | +10,416 | 421,104 | 126,455 | +128 |

固件复用 HomeKit 已链接的 Ed25519 实现。升级时动态创建 7,168 B 任务栈和 4 个 244 B 分片队列项，另有队列、任务控制块及校验等开销。失败退出或重启后释放。空载版没有 PD 任务，串口配置也不同，实测运行堆只适用于该台架。详见[升级验收](tests/README.md#蓝牙固件升级)。

### 启用正式控灯前的历史对照

同一 ESP32-C3 工具链的**构建测量**：ESP-IDF 6.1 `fff9895`、GCC 15.2.0，默认版本 `1.0.0`。对照为 `46e4888` 的干净构建（debug 优化、mDNS browse 开启），优化后使用 size / 无 browse；台架版不是完整功能对照。单位均为字节。

| 构建 | 应用镜像 Flash | 单 OTA 槽余量 | IRAM `.iram0.text` | DRAM `.data` | DRAM `.bss` | 静态主 SRAM | 相对优化默认 Δ Flash / Δ SRAM |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 原默认 | 1,250,800 | 490,000 | 75,608 | 16,128 | 24,184 | 115,920 | — |
| 优化默认 | 1,121,392 | 619,408 | 67,784 | 15,840 | 24,144 | 107,768 | — |
| 单次带载 | 972,928 | 767,872 | 66,800 | 13,528 | 22,512 | 102,840 | — |
| `stock3` | 1,368,368 | 372,432 | 92,542 | 16,941 | 25,128 | 134,611 | +246,976 / +26,843 |
| `periph3` | 1,318,832 | 421,968 | 84,356 | 16,941 | 25,088 | 126,385 | +197,440 / +18,617 |
| `periph2` | 1,318,848 | 421,952 | 84,356 | 16,941 | 25,088 | 126,385 | +197,456 / +18,617 |
| `small2` | 1,318,848 | 421,952 | 84,356 | 16,941 | 25,088 | 126,385 | +197,456 / +18,617 |
| `flash2` | 1,412,640 | 328,160 | 70,282 | 16,965 | 25,112 | 112,359 | +291,248 / +4,591 |

- **Flash** 是应用 `.bin` 文件大小，不含 bootloader、分区表、NVS；两个 OTA 槽各 1,740,800 B，大小不变。默认镜像减少 **129,408 B（10.35%）**。
- **静态主 SRAM** 是 ELF 的 `.iram0.text + .dram0.data + .dram0.bss`，不重复计算物理别名 `.dram0.dummy`，不含对齐空洞、RTC RAM 或运行时分配。默认减少 **8,152 B（7.03%）**。`flash2` 比 `periph2` 少 14,026 B 静态 SRAM，但镜像大 93,792 B。
- **运行堆与栈余量**不能用表中数字推算。`small2` 的池在运行时分配，静态数据相同不代表可用堆相同。默认版的 Wi-Fi 空闲堆 A/B 结果及 `periph2` 扫描异常见[首轮实机记录](tests/README.md#资源占用与-nimble-实机验收)；正式 BLE 版本的实测范围见[双连接验收](tests/README.md#蓝牙控灯与双连接)。

- **链接归因**：启用 size 优化与关闭 browse 后，mDNS archive 的链接贡献合计从 48,199 B 降至 32,081 B；这不是单测关闭 browse 的结果。默认与带载镜像均无 BT archive 链接贡献。
- **Web 栈**：把 1024 B JSON 请求体缓冲与 OTA 上传分离。反汇编中 `post` 自身栈帧从 1,072 B 降至 112 B；不是 OTA 调用链总峰值，HTTP 任务栈仍为 10,240 B。
- **应用堆**：灯控响应的 JSON 键改为引用常量，避免逐个复制。Wi‑Fi 扫描原先固定分配 `20 × 92 B` 完整记录，现在按 `min(结果数, 20) × 92 B` 分配，最坏仍为 1,840 B，但会在构造 JSON 前释放；紧凑记录用既有 Web 栈空间。仍先取最强 20 条再滤空 SSID，不限制驱动搜索和保存的结果数，也不是已测得的扫描总堆峰值。

**复现：**在独立干净源码树构建 `46e4888`（可用 detached worktree）；优化版需使用当时未引入正式蓝牙控灯的源码，重新生成配置，不沿用对照或旧版 `sdkconfig`。两边都从 `firmware/` 运行 `idf.py build`，保持相同 IDF 与锁定依赖。台架及实验镜像按上面的独立目录依次构建。以默认构建为例：

```sh
wc -c < build/xuanhui-hub.bin
idf.py size
riscv32-esp-elf-size -A build/xuanhui-hub.elf
python3 -m esp_idf_size --archives --format csv build/xuanhui-hub.map
```

## 运行测试

完整的主机离线回归命令与实机验收说明见 [firmware/tests/README.md](tests/README.md)。先完成默认与台架构建，再在 `firmware/` 目录运行离线回归。

```sh
(set -e
for suite in tests/*/run.sh; do
    sh "$suite"
done
)
node --test tests/web/*.test.mjs
node tests/web/browser.mjs
python3 -B tests/ota/test-image.py build/xuanhui-hub.bin build-load/xuanhui-hub.bin
```
