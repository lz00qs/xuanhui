# 玄晖固件

适用于 Hub 主控板上的 ESP32-C3-FH4（4 MB Flash）。制作整灯只需[下载发布文件](https://github.com/lz00qs/xuanhui/releases/tag/v2.0.0)，无需安装开发环境。

| 现在的状态 | 选哪个文件 | 操作 |
| --- | --- | --- |
| 新主控板，或分区表发生变化 | `xuanhui-hub-v2.0.0-factory.bin` | [USB 完整烧录](#首次-usb-烧录) |
| 运行 v1.0.0 制作包的 `8s-1.17` | `xuanhui-hub-v2.0.0.bin` | [通过旧版网页迁移](#从制作包固件升级) |
| 已装 v2 发布固件 | 后续版本的 `.xhota` | [网页或 App 升级](../docs/user-guide.md#固件更新) |

**不要把 `*-factory.bin` 上传到灯具网页或 App。** 完整镜像含启动程序、分区表和应用，从地址 0 写入会覆盖已有配置。自行编译或 Actions 构建的固件可能使用不同的签名密钥，见[签名和传输](#签名和传输)。

## 首次 USB 烧录

1. 断开所有电源，用万用表确认主控板 **C34 正端对 GND 接近 0 V**，再拔下灯板。烧录时只接主控板。
2. 用 USB-C **数据线**把主控板连到电脑。在 Chrome 或 Edge 打开乐鑫的 [ESP Tool](https://espressif.github.io/esptool-js/)，点 **Connect**，选择对应的 USB JTAG/serial 串口。
3. 在 **Flash Address** 填 `0x0`，只选一份 `*-factory.bin`。点 **Program**，等待写入和校验完成。
4. 拔掉 USB，确认 C34 已放电，再[装好灯头和控制盒](../mechanical/lamp-400/README.md)。正常上电时松开所有按键，继续[配网和点灯](../docs/user-guide.md)。

连不上时，先换一根能传数据的线，关闭占用串口的软件。仍不能进入下载模式时，拔掉 USB，按住 SW1（BOOT）再插入 USB，**不要同时把拨轮拨向 USB-C**。烧录完成后松开 SW1，再断电。

<details>
<summary>改用命令行烧录</summary>

在完整镜像所在目录运行。把串口名换成自己的端口。以下使用 esptool 5。

```sh
python -m esptool --chip esp32c3 --port /dev/cu.usbmodemXXXX --baud 460800 \
  write-flash 0x0 xuanhui-hub-v2.0.0-factory.bin
```

使用旧版 esptool 时，可继续使用 `esptool.py` 和 `write_flash`。出现传输错误可将波特率降至 `115200`。

</details>

## 从制作包固件升级

这里适用于 v1.0.0 制作包自带的单机固件 `8s-1.17`。先记下灯具 IP、功率设置和管理密码。若用自定义分区表，请先核对布局。分区变化时必须用 USB 完整烧录。

1. 从 [v2.0.0 发布页](https://github.com/lz00qs/xuanhui/releases/tag/v2.0.0)下载应用镜像 **`xuanhui-hub-v2.0.0.bin`**，用同页的 `SHA256SUMS.txt` 校验文件。仅在可信局域网操作。
2. 关灯。用灯具的**局域网 IP** 打开旧版网页并登录，进入「设备管理 → 固件更新」，选上面的应用镜像，点「安装并重启」。全程保持供电。
3. 重启后用 IP 重新打开控制台，核对版本 **2.0.0** 和功率设置。新的地址是 `xuanhui-hub-xxxx.local`，末四位取自 Wi-Fi MAC。更新旧书签和自动化配置。若网页没有确认升级，先核对运行版本，避免重复上传。

升级后网页只显示中文。热点改成[按键开启](../docs/user-guide.md#1-首次配网)，[恢复出厂](../docs/user-guide.md#恢复出厂)改为关灯后按住 SW1 至少 10 秒。以后从发布页选签名包 `.xhota`。旧版构建参数 `XH_8S_SAMPLE`、`XH_MULTI_DEVICE` 和 `./ota.py --8s` 已移除。

## 开发构建

使用 ESP-IDF 6.1。首次构建需要 `patch`，并能访问 GitHub 和 ESP 组件仓库。从仓库根目录开始，激活命令按本机安装方式调整。

```sh
cd firmware
source "$HOME/.espressif/tools/activate_idf_v6.1.sh"
idf.py build
```

首次写入或更换分区前，按[USB 烧录](#首次-usb-烧录)的安全步骤断开灯板。替换下面的串口名。

```sh
idf.py -p /dev/cu.usbmodemXXXX flash
idf.py -p /dev/cu.usbmodemXXXX monitor --no-reset
```

启动时应看到 `xh_board: EN=0, warm=0, cool=0, PWM=2000 Hz`。版本取自 [VERSION](../VERSION)。默认构建将配置保存在 `build/sdkconfig`，输出应用镜像 `build/xuanhui-hub.bin`，开发用升级文件在 `build/ota/`。

- [主程序](main/main.c) · [设备身份](main/identity.h) · [网页](main/web/index.html) · [网页打包脚本](main/pack-web.py)
- [锁定依赖](dependencies.lock) · [HomeKit SDK](homekit/sdk.cmake) · [补丁](homekit/sdk.patch) · [第三方许可](homekit/third-party.md)
- [电路与引脚](../docs/hardware-guide.md) · [HTTP API](../docs/http-api.md) · [BLE 控灯协议](#ble-控灯协议) · [测试套件](tests/README.md)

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

**开发者模式**　开启前退出配对并关灯，登录后[申请开发者模式](../docs/http-api.md#post-apimanage)，在 60 秒内短按并松开 SW1，再确认 `developer=true`。进入配对模式会取消待确认的申请。开启后允许未签名代码在设备上运行，测试结束请主动关闭。两条 OTA 路径始终检查项目、芯片、板型和镜像完整性。收到损坏的签名包时始终拒绝，CLI 也不会自动改传 `.bin`。签名保护更新包来源和内容，HTTP 仍为明文。本配置未启用硬件 Secure Boot 或 eFuse 防降级，已签名的旧版固件仍可能被安装。

### 签名和传输

正式发布的固件和安装包使用[玄晖发布公钥](xuanhui-ota-public.pem)。用 [ble_ota_sign.py](ble_ota_sign.py) 可同时验证发布包签名及其与应用镜像的一致性。在 `firmware/` 激活 ESP-IDF，设置 `DIR` 为下载目录后运行。

```sh
python -B ble_ota_sign.py verify --public xuanhui-ota-public.pem \
  --package "$DIR/xuanhui-hub-v2.0.0.xhota" --image "$DIR/xuanhui-hub-v2.0.0.bin"
```

**本地构建**　首次在 `.ble-ota-keys/` 生成独立的开发密钥。请备份并保护私钥，勿提交。后续升级需沿用同一把密钥。GitHub Actions 的 [Build](https://github.com/lz00qs/xuanhui/actions/workflows/build.yml) 每次使用新的临时密钥，产物仅适合同次构建测试。用本地构建替换正式固件后，灯具信任的公钥也会随之改变。

**自行发行**时，用 `idf.py -DXH_BLE_OTA_PUBLIC_KEY=/absolute/path/public.pem build` 指定 Ed25519 公钥。该构建只导出应用镜像，交给签名方离线签包。不要把私钥交给构建程序。以下示例将 `PRIVATE_PEM` 和 `PUBLIC_PEM` 设为同一密钥对的文件路径，空载板将 `BUILD` 改为 `build/ch340`。

```sh
BUILD=build
APP="$BUILD/xuanhui-hub.bin"
LABEL="$(cat ../VERSION)"
if [ "$BUILD" = build/ch340 ]; then LABEL="$LABEL-dev-no-pd"; fi
PACK="$BUILD/ota/xuanhui-hub-v$LABEL.xhota"
python -B ble_ota_sign.py sign --private "$PRIVATE_PEM" --image "$APP" --output "$PACK"
python -B ble_ota_sign.py verify --public "$PUBLIC_PEM" --package "$PACK" --image "$APP"
```

将已验证的签名包放回构建目录的 `ota/` 下，保留文件名。自行构建 App 时可启用[应用内验签](../app/README.md#应用内验签)。

## BLE 控灯协议

[配对步骤](../docs/user-guide.md#蓝牙控灯) · [Flutter 客户端](../app/README.md) · [管理 API](../docs/http-api.md#get--post-apible) · [macOS 测试工具](tests/ble/README.md) · [Android 与双连接测试](tests/ble/android/README.md)

默认固件、CH340 空载版和 App 测试板使用 NimBLE，支持同时连接 2 台，最多绑定 5 台。灯具使用 **LE Secure Connections Just Works**，由 SW1 开启配对、SW2 确认本次申请。无需配对码，Just Works 不提供中间人攻击防护。仅在可信环境中操作，并确认请求来自本人当前选择的设备。

控灯、版本、管理和 OTA 特征仅接受已绑定、使用 16 字节密钥的加密连接。修改[管理设置](../docs/http-api.md#蓝牙设备管理特征-45e70108)另需管理员登录，蓝牙管理会话仅对当前连接有效。已绑定设备可离线重连。连接已满、没有绑定且未开放配对、换网、OTA 或恢复出厂期间暂停广播。恢复出厂同时清除 NimBLE 的 `nimble_bond` 命名空间。

服务 UUID 为 `45e70101-a18b-4c70-b0c3-719a2211550f`。各特征只替换 UUID 第一段，所有多字节整数均为无符号小端序。控灯使用 ATT MTU 23 即可。固件首选 MTU 247，蓝牙升级要求至少协商到 104。

| 特征首段 | 操作 | 数据 |
| --- | --- | --- |
| `45e70102` | 公开读取 | ASCII `XH-HUB-01/1`，不带末尾 NUL |
| `45e70103` | 受保护的有应答写入，支持时可读 | 读取返回与 `45e70104` 相同的 12 字节状态，供客户端保持通知订阅时独立回读。写入 4 字节。开关 1 字节（0 关、1 开、255 保持），亮度 1 字节（1–100），色温 2 字节（2700–5000 K）。亮度或色温为 0 时保持原值，至少指定一项 |
| `45e70104` | 受保护的读取与通知 | 12 字节。开关 1 字节，亮度 1 字节，色温 2 字节，本次启动的目标版本号 8 字节 |
| `45e70107` | 受保护的只读特征，可选 | 当前运行的应用版本，取自 `esp_app_get_description()->version`，ASCII 文本，不含末尾 NUL。例如 `2.0.0-dev-no-pd` |
| `45e70108` | 受保护的有应答写入与读取，可选 | [设备管理分帧协议](../docs/http-api.md#蓝牙设备管理特征-45e70108)，支持状态、上报客户端名称、登录、配网和管理设置 |
| `45e70109` | 公开读取、有应答写入 | [按键配对](#按键配对特征-45e70109)。读本连接的 1 字节状态，写单字节 `01` 申请 |

例如写入 `ff 25 ac 0d` 会把目标调为 37%、3500 K，保持原开关。长度不符返回 ATT `0x0d`，字段无效返回 `0x13`，供电、按键等条件不允许时返回应用错误 `0x80`。与 [HTTP 灯光接口](../docs/http-api.md#get--post-apilight) 共用供电准入、亮度范围、偏好保存与原子更新。写应答表示已接收目标，不能证明实际光输出。

客户端在连接后读取基线、订阅状态，再按需回读。`45e70104` 中的目标版本号只在目标变化时递增，重连后重新读取。BLE 写入触发发布，其他来源的变化在有连接时约每 100 ms 检查。快速连续更新可合并为最新状态。每条连接独立订阅。订阅前或暂停通知期间成功读取状态后，若另一端又改变了目标，固件会在订阅生效后补发最新状态。通知无应用层回执，漏掉变化时以最新读取为准。

应用版本特征 `45e70107` 追加在升级特征之后，保留原有特征与 CCCD 句柄顺序。客户端应兼容缺少该特征的旧固件。升级确认仍以运行槽、ELF SHA-256 与启动确认位为准。

### 按键配对特征 45e70109

上电满 3 秒后按住 SW1 **3–5 秒**再松开，灯具开启配对窗口并按认领状态临时开放 Wi-Fi 热点。关灯后，管理员也可通过 [`/api/ble`](../docs/http-api.md#get--post-apible) 或蓝牙管理端点 `ble` 发送 `{"pair":true}`，只开启蓝牙配对窗口，保持热点关闭。旧固件未返回 `remote_pairing=true` 时使用 SW1。

两种窗口最长 **180 秒**，供电允许时主灯呼吸。短按 SW1 或发送 `{"pair":false}` 可提前退出。退出后不会自动开灯。每台新客户端都需 SW2 确认。`-dev-no-pd` 空载版也需使用相应按键。仅 [App 测试板](#ch340-app-测试板)提供串口模拟按键。

配对时的连接名额和管理限制见[蓝牙管理接口](../docs/http-api.md#get--post-apible)。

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

客户端名称、备注与删除操作见[蓝牙管理接口](../docs/http-api.md#get--post-apible)。本地清除绑定见[解除蓝牙配对](../docs/user-guide.md#解除蓝牙配对)。

## BLE OTA

已配对的 [App](../app/README.md) 可以[通过蓝牙升级](../docs/user-guide.md#蓝牙固件升级)。旧设备缺少升级特征时，通过 USB 或[旧版网页](#从制作包固件升级)迁移。自动化测试见 [Android 探针](tests/ble/android/README.md)。升级前关灯、停止配对并断开另一台客户端。只有状态字节 62 的低两位均为 1 时才允许原始 `.bin`。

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

## 测试板与故障排查

以下构建仅用于开发。灯具请用默认固件。不同构建共用 `managed_components/`，按顺序编译。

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

## 运行测试

[主机回归与实机验收](tests/README.md)分别说明了测试依赖、命令及实际覆盖范围。低占空比带载测试请使用[专用台架](tests/README.md#单次带载台架测试)。

### Flash 与静态 SRAM 测量

每个 OTA 应用分区为 1,740,800 字节，101 字节签名包头仅用于传输。运行时堆和任务栈需要在目标板上实测。默认构建可用以下命令查看镜像和链接占用。

```sh
wc -c < build/xuanhui-hub.bin
idf.py size
riscv32-esp-elf-size -A build/xuanhui-hub.elf
python3 -m esp_idf_size --archives --format csv build/xuanhui-hub.map
```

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
| `periph2` | 2 / 3 | 同 `periph3`，减少连接和活动上限 |
| `small2` | 2 / 3 | 同 `periph2`，仅缩小 MSYS2/ACL-from-LL/EVT/discard 池（24/24/30/8 → 12/16/16/4）；待验证突发流量与重连 |
| `flash2` | 2 / 3 | 同 `periph2`，将 BLE 控制器代码移至 Flash；仅用于评估省 IRAM 的代价，擦写 Flash 时 BLE 可能异常 |

所有档位保留 Wi‑Fi/BLE 共存、LE Secure Connections 与 NVS bond store，配置 5 个 bond、12 个 CCCD 记录和 4096 B Host 任务栈。**仅用于隔离台架**：LESC Just Works 没有 MITM 防护，不是生产授权。实验项目 `xuanhui-ble-lab` 带 `-ble-<档位>` 版本后缀，不生成正式 OTA 包，生产 CLI 和生产固件拒绝实验项目镜像；不同实验档位之间没有项目名隔离，且实验版仍共用正常固件的 LAN 发现方式和应用 NVS 空间。不要连生产 LAN、复用其凭据或在现网灯上试验。详见[台架验收](tests/README.md#资源占用与-nimble-实机验收)。

### periph2 扫描诊断构建

`XH_SCAN_DIAG` 默认关闭，只能与 `XH_BLE_LAB=periph2` 一起在独立的 `build-ble-periph2-diag` 目录构建。工程名仍为 `xuanhui-ble-lab`，版本追加 `-diag`，例如 `2.0.0-ble-periph2-diag`。不改变 Wi-Fi/BLE 配置、分区或 OTA 准入条件。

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
