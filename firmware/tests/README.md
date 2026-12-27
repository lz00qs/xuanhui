# 固件测试

在 `firmware/` 目录运行。日常制作和点灯见[使用指南](../../docs/user-guide.md)。发布前分别检查主机回归、实际构建的镜像和实机表现。下列实机命令可能修改灯具设置、写入固件或清除绑定，先核对目标设备。

| 目的 | 从哪里开始 |
| --- | --- |
| 修改固件、网页或准备发布 | [主机回归与镜像校验](#一主机离线回归) |
| 只有 ESP32-C3 和 CH340 | [App 测试板](#ch340-app-测试板)，可模拟按键和供电 |
| 验证正式灯具 | [首次认领](#首次认领与设备管理) · [蓝牙](#蓝牙控灯与双连接) · [升级](#蓝牙固件升级) · [脚本](#常用实机脚本速查) |
| 硬件调试 | [驱动](#板级驱动测试) · [低占空比带载](#单次带载台架测试) |
| 查看已有测试的覆盖范围 | [以往实测](#以往实测) · [隔离实验](#资源占用与-nimble-实机验收) |

## 一、主机离线回归

改动 `firmware/` 的分支推送和拉取请求会触发 [Firmware CI](https://github.com/lz00qs/xuanhui/actions/workflows/firmware-ci.yml)。CI 用 `idf.py reconfigure` 准备组件和 HomeKit 补丁，并行运行主机回归和 Web 控制台测试。自动检查使用模拟 OTA 数据，手动构建时另行验证生成的 ESP32-C3 镜像和签名包。两者都不连接实机。

BLE OTA 主机测试需要 libsodium 开发库，非标准位置可设置 `SODIUM_PREFIX`。Python 签名测试使用带 `cryptography` 的 ESP-IDF Python 环境。

先运行 `idf.py build`，准备好 `managed_components/` 中的 cJSON 与已打补丁的 HomeKit SDK。按需另建 [CH340 空载版](../README.md#ch340-空载开发板)和单次带载版（`build-load`）。使用外部公钥时先[补齐对应签名包](../README.md#签名和传输)。无头浏览器测试需 Node.js 22.4+ 及 Chrome / Chromium（可用 `CHROME_BIN` 指定路径）。

```sh
# 1. C 单元测试（支持在命令前加 SANITIZE=1 启用 ASan / UBSan）
(set -e
for suite in tests/*/run.sh; do
    sh "$suite"
done
)

# Python 3.11+，使用带 cryptography 的 ESP-IDF 环境
for suite in tests/ble tests/ble/android tests/app-test tests/ram-study; do
    python -B -m unittest discover -s "$suite" || exit 1
done

# 2. Web 前端逻辑与无头浏览器测试（支持 --mobile-only / --desktop-only / --skip-ota）
node --test tests/web/*.test.mjs
node tests/web/browser.mjs

# 核验此次构建的应用镜像、上传策略和签名包
python -B tests/ota/test-image.py build/xuanhui-hub.bin
python -B tests/ota/test-ble-sign.py build/xuanhui-hub.bin
```

`test-image.py` 支持追加空载版和带载版镜像路径。完整烧录包需另行核对，按 `build/flasher_args.json` 的偏移逐段比较 bootloader、分区表、初始 OTA 数据和应用镜像。核对 [VERSION](../../VERSION)、应用描述符、升级包和发布标签的版本一致。

构建 [NimBLE 实验档位](../README.md#nimble-实验构建)后，可额外核对真实实验镜像的 ESP32-C3 镜像头、校验值、版本和工程名，确认不会被生产 CLI 作为正式包接受：

```sh
python3 -B tests/ota/test-image.py build/xuanhui-hub.bin build-load/xuanhui-hub.bin \
    --ble-lab build-ble-*/xuanhui-ble-lab.bin
```

C 测试可单独运行，例如 `sh tests/power/run.sh`。主机测试使用替身或模拟数据，不能验收灯珠、供电、蓝牙射频、真实分区切换和回滚。Android 探针的主机测试需要 JDK。

## 二、实机验收指南

使用专用设备和可信网络。需要绑定脚本的测试先在 macOS 上执行 [`./ota.py --setup 设备IP`](../README.md#局域网-ota-与命令行)。连接灯板前先读[调试安全须知](../../docs/hardware-guide.md#板级调试安全须知)。

### CH340 App 测试板

按[构建与操作说明](../README.md#ch340-app-测试板)准备专用裸板。保持串口会话，依次验证 `pair` 后拒绝与同意、手机或桌面端添加设备、管理员设置、功率设置、BLE 控灯、配网和自动重连。关灯后运行 `smoke`。使用 24 W / 0.8 W 配置时，调至 100% 再切 `pd low`，核对 16200 mW 预算和 `pwm_cap` 限制。`pd none` 应关闭虚拟输出。恢复 `pd 15` 后用 `fault` 检查锁定，`restart` 重启并核对管理员、功率、绑定和关灯状态。

从串口读取 `IP` 和 `ID`，无需改动 `./ota.py --setup` 保存的正式灯具。以下电脑端 LAN 脚本在 macOS 上通过系统 ARP 表核对测试板身份并提示输入管理员密码。如果虚拟环境无法读取 ARP 表，使用 `/usr/bin/python3` 启动脚本。选与当前运行镜像不同的 `GOOD`，先关灯。`contract` 测试错误包和中断，`no-lamp` 会写入并验证新槽，`rollback` 会写入 R 并核对回退。另可在开灯时运行 `lit-interrupt` 检查中断后的灯光状态。不要并行执行多条升级。

```sh
GOOD="build/app-test/ota/xuanhui-hub-v$(cat ../VERSION)-app-test-b.xhota"
ROLLBACK="build/app-test/ota/xuanhui-hub-v$(cat ../VERSION)-app-test-r.xhota"
python -B tests/ota/verify.py contract "$GOOD" --app-test "$IP" "$ID"
python -B tests/ota/verify.py no-lamp "$GOOD" --app-test "$IP" "$ID"
python -B tests/ota/verify.py rollback "$ROLLBACK" --app-test "$IP" "$ID"
```

按 [HomeKit 测试](#homekit-实机发现与配对测试)准备 `controller`。以下命令使用真实 HAP 控制器临时配对、控灯、重连，最后移除本次配对。组播不可靠时可加 `--unicast` 向指定测试板发定向 DNS-SD 查询，此结果只能证明定向发现与 HAP 通信，不能计入组播发现通过。

```sh
python -B tests/homekit/device.py --controller-python "$controller" --app-test "$IP" "$ID" --pair --light --hold 8
```

加 `--reconnect` 可模拟一次连接不存在的网络，检查原 Wi-Fi 和临时配对能否恢复。加 `--unpair` 会在确认只有本次临时控制器后调用设备端解除配对并重启，重启后需重新登录。仅在专用测试板上组合使用这些参数。

### 首次认领与设备管理

- **首次上电**　确认没有自动热点。按[首次配网步骤](../../docs/user-guide.md#1-首次配网)开窗，核对开放热点、短按退出、超时关闭和 2.4 GHz 配网。长期掉线不应自行开热点。
- **先配蓝牙**　核对拒绝、超时、SW2 授权和加密重连。已绑定但没有管理员时，应仅开放加密维护热点。经已绑定客户端创建管理员后再配网。
- **管理员操作**　分别用 LAN 和 BLE 测试改名、备注、配对开关和网络切换。远程开启配对不应开放热点。切换网络失败应恢复原连接。仅允许从 LAN 删除绑定。
- **连接保护**　没有已绑定的在线蓝牙客户端时不能关闭 LAN。停用蓝牙前应完成 Wi-Fi 配置。关灯后申请开发者模式，分别核对取消、60 秒超时和 SW1 短按确认，测试后关闭。
- **实灯提示**　合格供电下分别观察呼吸、请求三闪、等待确认时的稳定亮度。未设功率时仅允许提示，常规开灯必须失败。

### 蓝牙控灯与双连接

[默认固件与 CH340 空载构建](../README.md#ch340-空载开发板)采用相同的正式 GATT 服务。按[配对步骤](../../docs/user-guide.md#蓝牙控灯)分别绑定 Android 和 Mac。使用 [macOS 客户端](ble/README.md)核对读写，用 [Android 探针与双端脚本](ble/android/README.md)验证两个独立客户端同时收取通知、LAN 状态、Mac 断开补位和退出恢复。此流程只在灯灭时调整预设。配对和控灯测试请勿使用下文 `ram-study` 的模拟灯客户端。

另在桌面和 Android App 上分别用 BLE、LAN 验证关灯时禁用亮度和色温调节。通过其他客户端关灯后，确认收到关灯状态的 App 不再提交排队中的调节指令。协议测试工具仍可写入关灯预设。

在无 CH224Q 的空载构建中，还应核对 `/api/pd` 的 `state=no_pd`、`io_errors=0`、`writes=0` 和 `/api/light` 的 `output.en=false`。开灯尝试应被拒绝，整条命令不改变目标。切换 OTA 槽后确认镜像标识及两个绑定，检查两端能否免输入重连。

另核对两台同时在线时启动配对会暂时断开较早连接的一台，退出后允许重连。绑定满 5 台或记录不完整时禁止新增绑定。仅在允许清除记录的测试板上验证[本地清除](../../docs/user-guide.md#解除蓝牙配对)。

### 蓝牙固件升级

先关灯，停止配对并断开其他蓝牙客户端。按[签名说明](../README.md#签名和传输)准备与板型及内置公钥匹配的 `.xhota`，使用 [Android 探针](ble/android/README.md#已配对-android-的-ble-固件更新)从已知运行镜像升级。探针通过 BLE 读状态，既核验写入前的目标，也核验重启后的 ELF SHA-256、另一启动槽和镜像确认位。若启动状态不明，先回读再决定是否重新传输。

同时检查错误签名、跨板型、错误偏移、未收齐提交和双连接时的拒绝行为。分别测试提交前中断和提交后丢失应答。先核对运行槽和镜像，再决定是否重新发送。

### 板级驱动测试

断开全部电源，确认 C34 正端对地接近 0 V，再断开灯板。使用 10× 探头，地夹只接板上 GND。分别检查冷启动、软硬复位、按住 SW1 上电下载及运行中按键。

- 串口应打印 `xh_board: EN=0, warm=0, cool=0, PWM=2000 Hz`，用示波器确认两路 DIM 无异常高脉冲。
- 低亮混光需在同一载波周期核对占空比和 DIM。可复测 3%、4655 K，观察 `/api/pd` 的 `power.dim_retries`、`dim_faults` 和两路计数。寄存器读数不能代替波形。

### 常用实机脚本速查

| 脚本与命令 | 适用固件 | 用途 |
| --- | --- | --- |
| `python3 -B tests/pd/read.py 3` | 任意 | 连续读取 `GET /api/pd` 快照（例如每秒 1 次共 3 次）；核对实际 RDO 电流需配合被动 PD 分析仪 |
| `python3 -B tests/power/verify.py 12` | 默认固件（空载且未配置灯具功率） | 连续读取 12 次快照，核对自检通过、`state=idle`、EN 低且输出与预算均为 0 |
| `python3 -B tests/api/verify.py read\|contract\|reconnect` | 单次带载版（空闲） | 分别验证身份/注销、HTTP 错误码与写入契约、错误 Wi-Fi 换网回退 |
| `python3 -B tests/web/device.py assets\|weak\|ranges\|switch\|lit\|limited` | 默认固件 | 逐字节比对离线资源，或分工况验证 5 V 维护、亮度边界、开关、限亮（`switch` 需加 `--lamp-connected` 并现场看护） |
| `python3 -B tests/web/browser-device.py` | 默认固件 | Playwright + Chromium 测试登录与首页。加 `--install <包.xhota>` 执行网页升级并核对启动槽和镜像。仅旧设备或已开启开发者模式时可显式选择应用 `.bin` |
| `python3 -B tests/ota/verify.py contract\|lit-interrupt\|no-lamp\|rollback <包.xhota>` | 支持签名 OTA 的固件 | 验证坏包拒绝、带灯中断恢复、无灯完整升级或自检失败自动回滚。`rollback` 需使用签名有效且启动自检会失败的专用镜像 |

### 单次带载台架测试

`-DXH_LOAD_BENCH=ON` 构建的 `build-load` 固件提供 `/api/bench` 限时试验接口（两路合计占空比硬上限 **819/8192**，仅用于低占空比排查升压、极性与急停，不能用于测满亮功率）。

在 `firmware/` 激活 ESP-IDF，运行 `idf.py -B build-load -DXH_LOAD_BENCH=ON build`。该固件不启用蓝牙或 HomeKit。

- **供电准入要求**：CH224Q 地址 `0x22`，前 4 个固定 PDO 依次为 5 / 9 / 15 / 20 V（均为 3 A），请求第 4 档且回读 3000 mA。
- **执行流程**
  1. 在断开灯板时部署专用台架固件。`./ota.py --load-bench` 仅支持旧版试验板。已支持签名 OTA 的设备请通过 USB 部署。
  2. 断电放电后接灯板与万用表，确认 C34 空闲电压在 19000–21000 mV 之间（C34 达 38 V 或异常发热立即断电）。核对空闲状态，记下返回的 `boot` 与实测 `C34_MV`。
     ```sh
     python3 -B tests/load/bench.py check --samples 5
     ```
  3. 按顺序准备并触发（`state=armed` 后 2 分钟内短按拨轮中键启动，运行中按任意键急停，可用 `bench.py stop` 取消）：
     ```sh
     python3 -B tests/load/bench.py boost --boot "$BOOT" --standby-mv "$C34_MV"
     python3 -B tests/load/bench.py status
     ```
  4. 可用模式：`boost`（仅释放 EN 5 s）→ `cool2` / `warm2`（2% 亮 1 s）→ `cool10` / `warm10`（10% 亮 5 s）→ `mix`（25% 混光渐变）→ `sweep` / `reverse`（扫色与反向）→ `local`（拨轮控灯 5 s，SW1 急停）→ `hints`（非破坏性 SW1 闪灯演练，`reset_inhibited=true` 不清除配置）。
  5. 全部结束后断电放电拆下灯板，通过 USB 刷回默认固件。

### HomeKit 实机发现与配对测试

先在本地准备 `aiohomekit` 虚拟环境：

```sh
python3 -m venv /tmp/xh-hk-venv
/tmp/xh-hk-venv/bin/pip install aiohomekit==4.0.1
controller=/tmp/xh-hk-venv/bin/python
```

- **只读发现核对（适用于已配对设备）**　核对当前配件名和 Bonjour 实例名。
  ```sh
  python3 -Bu tests/homekit/device.py --controller-python "$controller" --discover
  ```
- **在线改名**　在测试灯具上记录 `boot`、`device_id`、`hostname`、HomeKit 身份和已有连接。通过桌面 App「设备设置 → 通用」保存超过 24 字节的中英文混合名称，再次运行发现核对。检查 `_http._tcp`、`_hap._tcp` 与 HomeKit 配件名均与 `status.instance_name` 一致。核对 GAP 和实际蓝牙扫描响应与 `status.ble_name` 一致，截短处字符完整，均保留大写 MAC 后四位。确认启动标识、身份、连接和配对保持不变。
- **临时配对测试（仅限未正式绑定的测试样板）**：
  ```sh
  python3 -Bu tests/homekit/device.py --controller-python "$controller" --pair --toggle --hold 120
  ```
  可附加 `--light`（需现场看护且最低亮度 ≤ 10%）或 `--ota --reconnect --unpair`（会重启并解除配对，勿用于正式配对设备）。

### 恢复出厂核查

- **非破坏演练**　使用单次带载版的 `hints` 模式，确认 `reset_inhibited=true` 后再按 SW1，核对按满 10 秒触发连续五闪，松手后演练不清除设置。
- **真实清配置**　仅在允许擦除配置的试验设备上操作。记录原有功率并在原平台移除 HomeKit 配件。先关灯并完全松开 SW1，再按住 SW1 至少 10 秒，五闪后松开。核对重启后管理员、蓝牙绑定和开发者模式设置已清除，并且默认没有热点。重新按键开启窗口后，应出现首次配网热点。

### 以往实测

以下是旧构建的覆盖记录。新发布版本的验收范围以对应 Release 为准。

#### Flutter 双端长时间压力测试

- **2026-12-26 整灯**　开发固件 `1.0.0`（ELF 前缀 `1fabc4b568ab`），20 V 供电，改装灯板满亮表显约 36 W。压力测试在 **3%–7% 亮度**下运行 1,801 秒，Mac、Android 和 LAN 各调节 424 次，两个蓝牙客户端各收到 1,272 条匹配通知，网页 1,789 次请求无 HTTP 错误。未测灯板温度或引脚波形。
- **同日整灯升级与恢复**　通过 Mac、Android 分别执行 BLE OTA，通过网页和命令行执行 LAN OTA。覆盖上传中断、启动自检失败回滚、HomeKit 临时控制器重新认证、恢复出厂、重新绑定和错误换网回退。未验证第三台真实客户端加入。
- **2026-12-27 App 测试板**　验证实际蓝牙配对、Wi-Fi、存储、A/B 升级和 R 回退。按键、供电和输出为模拟值，HAP 控制器使用 `aiohomekit`，不计入灯具电气验收或 Home Assistant 实测。

### 资源占用与 NimBLE 实机验收

以下工具只供[隔离实验固件](../README.md#nimble-实验构建)使用。正式灯具按上面的蓝牙和 OTA 步骤验收。使用专用测试板和独立网络，断开电源、确认 C34 已放电再断开灯板。整片写入会覆盖配置，先核对端口和备份。

记录固件版本、镜像标识、冷启动、联网、配对、并发、断开、扫描和 OTA 时的堆栈数据。比较相同工况的当前空闲堆、历史最低值和最大连续块。实验串口的 `internal` 与 `dma` 有重叠，不能相加。[镜像与静态占用](../README.md#flash-与静态-sram-测量)

#### periph2 扫描诊断：首轮 USB，后续 OTA

用于排查空配置热点在扫描时的掉线或重启。配网热点没有可登录的管理员，现有网页 OTA 也保留 NVS，不更新引导程序或分区表，**不能代替空 NVS 首测**。已经连入隔离 Wi-Fi、能登录的 `xuanhui-ble-lab` 专用板可直接走第 3 步，但只覆盖已配网状态。

**只用专用 ESP32-C3 / 4 MiB 实验板，不动日常灯和生产 OTA 绑定。** 断开原供电，确认 C34 接近 0 V 后断开灯板；用数据线连接 Mac，只接这一块板。不配对 HomeKit，使用独立的 2.4 GHz Wi-Fi 和测试管理密码。整片镜像会覆盖两个 OTA 槽并清除配置；若实验板上有要保留的数据，须先完成同板整片备份并通过校验（可复用下节 `xh backup`），否则停止。不要使用旧预编译包的 `xh flash periph2`，它不含诊断版。

**1. 首轮 USB 整刷。** 准备[诊断产物](../README.md#periph2-扫描诊断构建)，关闭串口监听。拔掉 USB，按住 SW1 再插线，等枚举后松开 SW1，不动拨轮。使用 esptool 5.6.0，在 `firmware/` 中先检查端口、芯片 MAC、Flash 容量和安全状态：

```sh
tests/ram-study/xh ports
PORT=/dev/cu.usbmodemXXXX         # 换成专用板当前端口
PY=${XH_PYTHON:-"$HOME/.espressif/tools/python/v6.1/venv/bin/python"}
rom_esptool() {
    "$PY" -B -m esptool --chip esp32c3 --port "$PORT" --before no-reset --after no-reset "$@"
}
rom_esptool --no-stub get-security-info && rom_esptool --no-stub flash-id
```

只在已确认是这块可整片覆盖或已验证备份的实验板、容量为 4 MiB、未启用 Secure Boot／Flash 加密／安全下载模式时，才在同一终端执行下面的写入。容量、MAC 或安全状态不符就停，不用 `--force`，也不需要另行擦除。

```sh
B=build-ble-periph2-diag   # 或改成诊断产物所在目录
BIN="$B/xuanhui-ble-periph2-diag-factory.bin"
rom_esptool write-flash --flash-mode keep --flash-freq keep --flash-size keep 0x0 "$BIN"
```

等待写入成功并显示 `Hash of data verified.`，再拔插 USB 冷启动（不按键）。写入或校验失败则停止，不继续配网。

**2. 只触发一次扫描，先录串口。** 冷启动后重查端口，尽早在本机私有、非同步目录开始记录 115200 串口，再让 Mac 接入 `XuanHui-XXXX`，打开 `http://192.168.4.1`。配网页默认手输 SSID；测试扫描时只点一次「扫描网络」。旧诊断镜像打开页面即自动扫，不要再点「重扫」。

```sh
umask 077
LOG="$HOME/xh-ram-study/logs"
mkdir -p "$LOG"
tests/ram-study/xh monitor --port "$PORT" --output "$LOG/periph2-diag-$(date +%Y%m%d-%H%M%S).serial.log"
```

保留 `xh_scan_diag` 最后阶段、panic/看门狗/欠压输出和重启后的 `boot reset=…`。若串口随重启断开，重新核对 `$PORT` 并另开日志；不要反复刷新网页。`rc` 是返回码，`n` 是该阶段计数；`internal` 依次是内部 8 位堆的当前空闲量、各堆历史最低空闲量之和、最大连续空闲块；`http_hwm` 是 HTTPD 任务曾经最少剩余的栈空间，均以字节计。日志可能影响时序，未复现不等于修好。有程序地址时可用同次构建的 ELF 和 `riscv32-esp-elf-addr2line -pfiaC -e "$B/xuanhui-ble-lab.elf"` 解析；只分享核对并脱敏后的日志。

**3. 后续从网页 OTA。** 页面稳定时可直接手输测试网络 SSID 完成配网；配网成功不等于扫描通过。Mac 和实验板都回到同一隔离局域网，确认是 `xuanhui-ble-lab`，保留串口记录，登录控制台 →「设备管理」→「固件更新」，选择诊断应用 `xuanhui-ble-lab.bin`，**不是整片镜像**。保持供电，等页面核对新启动 ID、活动槽、版本、镜像指纹及有效状态。若显示「未确认」，先查 Wi-Fi、当前 IP 和串口，再点「再次检查更新结果」，不要立即重传。设备若拒绝更新（如未能确认输出关闭），不要跳过检查。

如果设备反复重启、无法上线或需要再从空 NVS 开始，停下并用专用板的 USB 流程。固件在启动时确认镜像早于 BLE 初始化和扫描，后续扫描崩溃不一定会自动回滚。**HTTP 200 只证明扫描接口返回成功**，必须另看热点客户端掉线和启动 ID，不能拿它作为配网或网页 OTA 的通过依据。

#### periph2 配网热点：BLE 广播 A/B

仅用于隔离台架、USB 单独供电。板上仍是未配网的 `xuanhui-ble-lab` 时，不提交 Wi-Fi 配置，不走网页 OTA。

只有当前运行 `ota_0`，且有已校验的同板原机备份，才考虑用 USB 只写 `ota_0`。先按上文核对板子和安全状态，用 `rom_esptool verify-flash` 核对板上分区表、原诊断应用；确认新应用的 `app-flash_args` 偏移相同、镜像不超过槽容量。只写 `-diag-ab` 应用镜像 `xuanhui-ble-lab.bin`，不写其他分区；任一项不符就停止。写入校验后冷启动，以 `/api/status` 确认项目、`-diag-ab` 版本和 `configured: false`。

Mac 和测试手机同时连接热点，手机停在系统 Wi-Fi 设置页；不打开配网页，不连接 BLE 服务，两台设备的位置和设置保持不变。Mac 用下面的命令切换板端广播，依次传 `true`、`false`、`true`：

```sh
ble_adv() {
    curl -q --noproxy '*' -fsS --max-time 5 -H 'X-XH-Request: 1' \
        -H 'Content-Type: application/json' --data '{"advertising":'"$1"'}' \
        http://192.168.4.1/api/scan-diag/ble && printf '\n'
}
```

每轮先确认返回的 `adv` 与请求相同、`links` 为 `0`。等约 10 秒，确认两台设备还连着热点，再从 Mac **只触发一次**扫描；没确认这些前置条件就先不扫：

```sh
curl -q --noproxy '*' -fsS --max-time 15 -o /dev/null \
    -w 'scan: HTTP %{http_code}, %{time_total}s\n' http://192.168.4.1/api/scan
```

记录每轮测试手机是否掉线及 Mac 是否收到 HTTP 200。若已有串口记录，对照 `adv-ab`、`ap-leave aid=… reason=…`、`wifi-start`、`wifi-done`，确认没有新启动或 BLE 连入；只分享脱敏的结果。`掉 / 不掉 / 掉` 支持板端广播参与触发；若关闭仍掉，只能说**停广播没解决**，不能排除 NimBLE 初始化开销或 Wi-Fi 扫描本身。测完按下节恢复原备份。

#### periph2 配网热点：串口触发 BLE 广播对照

仅用于[专用 `-diag-usb` 构建](../README.md#periph2-扫描诊断构建)。如果尚未部署，先按上节验证同板原机备份、安全状态、分区表、活动槽及应用容量，再单独确认是否写入实验应用；不要整片写入、走生产 OTA 或重置配网。使用板载 USB-C 单独供电，原电源及灯板断开，插线前确认 C34 已放电至接近 0 V。

Mac 保持现有网络，不加入玄晖热点。只让测试手机连接未配网的玄晖热点，留在系统 Wi-Fi 设置页，不打开配网页或连接 BLE 服务。用另一条数据线把测试手机接到 Mac，确认手机只授权这台受信任的 Mac 进行 USB 调试；不启用无线 ADB。脚本仅通过 `adb -d shell cmd wifi status` 读取当前 Wi-Fi 状态，不修改手机设置。结束后可撤销这台 Mac 的调试授权。

在 `firmware/` 激活 ESP-IDF 环境（Python 需有 `pyserial`），关闭占用该串口的监视器，再执行：

```sh
python -B tests/ram-study/scan_usb.py status
python -B tests/ram-study/scan_usb.py compare
```

有多个板载串口时，给命令指定 `--port /dev/cu.usbmodem…`；扫描前须确认测试手机连着目标热点、板端恰好有一个 Wi-Fi 客户端，且没有 BLE 连接。默认按广播「开 → 关 → 开」对照，每轮先观察 10 秒，只扫描一次，再观察 8 秒；`compare --adv on` 或 `compare --adv off` 只跑一轮。脚本输出筛选后的板端事件和手机连接状态，不输出 SSID、MAC 或原始串口日志。若串口超时、板重启或 BLE 有连接，不把当轮当成有效对照，也不盲目重扫。广播设置不写 NVS，正常冷启动会恢复开启。

串口触发板内回环，仍执行 HTTP 处理、Wi-Fi 扫描和 JSON 响应，但 **Mac 不是第二个 Wi-Fi 客户端**，也没有空口上的 HTTP 流量。短于 ADB 采样间隔的掉线可能漏检，应同时核对板端 `ap-leave`。本台架常规打开串口曾触发复位；启动 ID 一旦变化，不把它归因于 Wi-Fi 扫描，也不计入同一轮对照。

#### periph2 首次配网、手机 LAN 和双 BLE 通知验收

只用 USB 单独供电、灯板已断开的专板；只连一台授权 USB 调试的 Android 14+ 手机和一块 ESP32-C3。刷写前按上文验证同板备份和分区。用最新版 [`-diag-usb` 应用镜像](../README.md#periph2-扫描诊断构建)，板端须已处于首次配网状态；脚本不刷写、不清 NVS、不删除配对。准备允许同网客户端互通的隔离 2.4 GHz 测试 Wi-Fi（控制台使用明文 HTTP），关闭其他同名实验板，不做 HomeKit 配对。Android 需要允许探针在使用期间访问精确位置（验证当前 Wi-Fi）和附近设备（BLE）；Mac 需要允许终端使用蓝牙。

在 `firmware/` 中构建并安装临时探针，再执行验收。需要 JDK 21、Android SDK Platform 35、Build Tools 35.0.0、USB ADB 和前述 ESP-IDF Python 环境（含 `pyserial`、`bleak`）。测试签名和产物保存在仓库外的私有目录；若同包名已安装且签名不同，先核对，不自动卸载或清数据。

```sh
umask 077
WORK=$(mktemp -d)
PY=${XH_PYTHON:-"$HOME/.espressif/tools/python/v6.1/venv/bin/python"}
B=build/scan-usb/build-ble-periph2-diag-usb
bash tests/ram-study/android/build.sh "$WORK"
adb -d install "$WORK/labprobe.apk"
"$PY" -B tests/ram-study/acceptance.py --dedicated --join-hotspot \
  --image "$B/xuanhui-ble-lab.bin" --ssid '隔离测试网名称' --output "$WORK/physical.json"
"$PY" -B tests/ram-study/acceptance_report.py "$WORK/physical.json" --output "$WORK/physical.md"
```

`--ssid` 必须与手机 Wi-Fi 设置里显示的测试网名称完全一致（区分大小写）；脚本会预填并锁定该名称。默认期望 `ota_0`；若确认应用确在另一槽运行，可指定 `--slot ota_1`。`--join-hotspot` 只让手机接入板通过 USB 报出的开放热点，可能在手机上保存该热点条目；省略时手动连接。保持热点连接（无互联网时也选「保持」），在探针里输入测试 Wi-Fi 和专用管理密码。只提交一次；等脚本核实板端已入网并提示切换后，再将手机切到同一个测试 Wi-Fi 并返回探针。若没有入网证据，先只读定位故障，不重发。系统弹出测试 BLE 配对时确认。不把密码传给 Mac，USB 调试只传控制指令和读回证据，不代理网络流量。手动加入测试 Wi-Fi 也可能由系统保存该网络。测试结束按需要卸载探针、撤销 USB 调试授权或忘记本次测试网络；不要清理其他设备的配对。

如果只读核对确认上一轮已结束、板仍未配置，且唯一错误是上次连接测试 Wi-Fi 失败，操作者确认更正后可用最新版探针和 `--after-connection-failure` 启动新一轮。探针只接受这一种旧错误，显示表单前、提交前均核对板端状态和身份。其他错误（包括保存失败）、已配置或仍在连接的板均不接受。旧错误、HTTP 应答或手机自身入网均不能代替板端入网证据；脚本仍只提交一次。

`Android Wi-Fi settings` 是常驻按钮，不表示表单已出现。以主机提示「探针表单已就绪」为准；手机只回报校验、表单就绪和处理点击三个阶段，不回传所填数据。「处理点击」不证明 HTTP 已发出。若缺最终结果，先核对阶段和板端状态，不按超时自动重试。

如果板已入网，但首配会话没完成认证或双 BLE，保持现有配置，让手机留在原测试 Wi-Fi，且原脚本已关闭串口。用新版同签名探针执行独立的 `--configured-lan` 续测，不加 `--join-hotspot` 或 `--after-connection-failure`。脚本只接受手机 Wi-Fi 邻居中与专板 USB 标识匹配的地址，并核对已配置状态、固件、运行槽和 HTTP 启动标识。操作者可在手机上使用现有管理密码进行一次新登录，或选择跳过；之后独立检查双 BLE，仍要求受保护读取、两路订阅和双订阅期间的同板 LAN 回读。不明登录结果不自动重试。

```sh
"$PY" -B tests/ram-study/acceptance.py --dedicated --configured-lan \
  --image "$B/xuanhui-ble-lab.bin" --ssid '隔离测试网名称' --output "$WORK/followup.json"
"$PY" -B tests/ram-study/acceptance_report.py "$WORK/physical.json" \
  --followup "$WORK/followup.json" --output "$WORK/physical-with-followup.md"
```

macOS 上前检和验收用原始串口读取状态，不发 DTR/RTS 控制请求；这些请求可能使运行中的 ESP32-C3 USB 串口掉线。不要同时打开串口监视器。若仍无有效 `status`，先确认板正常上电而非下载模式，再检查线材或 USB 口，不靠重刷或清配置恢复通信。

报告逐项区分 `PASS`、`FAIL`、`INCONCLUSIVE`、`NOT_RUN`。首次入网以**同次启动**的板端入网证据和手机已认证 LAN 回读为准，单独的 `/api/setup` HTTP 200 不算通过。两路 BLE 都订阅后 Mac 逐次写三条 RAM 模拟灯指令，要求手机和 Mac 各收到三条对应完整状态和连续序号的通知；订阅期间不以特征读回代替通知。USB 的链路数和 TX 计数只作佐证，另在双订阅期间从手机验证 LAN 在线。报告不含 SSID、地址、启动 ID、密码、令牌或原始日志；手机回调观测耗时含 USB 轮询，不是空口延迟。脚本不重发结果不明的配网提交或写入。不覆盖 Android 发起 BLE 写、三链、物理灯光或长期稳定性。`--check-only` 只读板和 ADB，不能判整项通过；`python -B -m unittest discover -s tests/ram-study` 是主机模拟回归，不是实机验收。

#### 已配网 periph2：运行 RAM 与双 BLE / LAN 共存

仍只用 USB 供电、断开原电源和灯板的专板。保持原测试网和两端已有 BLE 配对，关闭两端无线范围内其他同款实验板；隔离 Wi-Fi 不必然隔离 BLE。用上文的 `-diag-usb` 镜像和最新版同签名探针（该项需 Android 35+）。先在单板环境确认 Mac 的 CoreBluetooth UUID 确属这块专板（例如核对同一配对事件中与该板对应的公开 BLE 地址）；不要根据名称或 RSSI 猜测。将该 UUID 单独写入仓库外的私有文本文件。脚本核对 USB 与备份；Android 只连接公开地址匹配且已有配对的设备。如果系统出现新配对提示，不确认，停止测试并核对台架。不要在这项测试中重刷、重建配对或切换网络。

```sh
"$PY" -B tests/ram-study/runtime_ram.py --dedicated --image "$B/xuanhui-ble-lab.bin" \
  --lab-backup "$BACKUP" --mac-peer-file "$WORK/mac-peer.txt" \
  --ssid '隔离测试网名称' --output "$WORK/runtime.json"
```

默认约 10 分钟的共存窗口（每 30 秒从手机匿名回读一次 LAN，5 次 RAM 模拟灯写入在相应回读后执行），前后采样 Wi-Fi 空闲、Android 单链、双链、Mac 断开 / 重连和零链恢复。连接切换时等待至多 14 秒确认板端的预期 GAP 事件，再取新样本；异常链路转换不会计作稳定工况。运行结果不证明 Wi-Fi 全程无短暂掉线，也不是吞吐或内存余量验收。RAM 以约 10 秒的板端样本为准：当前值与最大连续空闲块是离散读数；堆的启动历史低水位为匹配区域各自最低值之和，不一定同一时刻；两类堆范围有重叠，不能相加；栈只测 NimBLE Host。只发布脱敏汇总，不发私有预登记、备份和日志。

#### 历史试验包的构建来源

[制包脚本](ram-study/package.py) 读取下表七档已有的 `1.0.0` 系列构建产物，校验分区和镜像后生成离线包。复现历史对照需要保留当时各档的构建目录。当前默认固件已经包含 BLE，不能用它替代原来的无 BLE 基线。

#### macOS 预编译试验包：备份、A/B、BLE、恢复

本包用于 **ESP32-C3 / 4 MiB 玄晖，Mac 走板载 USB Serial/JTAG 空载试验**。包内已有镜像和客户端，不需编译，不走 OTA。`factory.bin` 是从地址 `0x0` 写入的 4 MiB **干净试验镜像**，会清除原机 NVS（Wi-Fi、管理密码、功率配置和 HomeKit 配对等）及第二个 OTA 槽。`app.bin` 仅供采样工具核对固件身份。**两者都不要上传到日常设备的 OTA 页面。恢复用原机备份，不是 `reference`。**

| 档位 | 用途 | 应用镜像 / 静态主 SRAM（字节） |
| --- | --- | ---: |
| `reference` | 原默认 `46e4888`，无 BLE | 1,250,800 / 115,920 |
| `optimized` | 优化默认，无 BLE；与原默认同为 `1.0.0`，以 ELF 哈希区分 | 1,121,392 / 107,768 |
| `periph2` | 优化默认加 NimBLE RAM 模拟灯，最多 2 条连接 | 1,318,848 / 126,385 |
| `periph3` | 复测 3 条连接 | 1,318,832 / 126,385 |
| `stock3` / `small2` / `flash2` | 宽配置对照 / 缩小运行池 / 控制器代码移入 Flash；留到专项复测 | — |

上表是链接占用，不是实机堆、栈余量。**首轮只测 `reference → optimized → periph2`**；手边没有额外中心设备，也可先跑通单链路。

**1. 离线检查与备份**

在 macOS「终端」进入解压后的 `xuanhui-ram-study-mac` 目录，执行 `./xh doctor`。默认使用 `~/.espressif/tools/python/v6.1/venv/bin/python`。验证版本为 Python 3.14、esptool 5.6.0、pyserial 3.5、Bleak 3.0.2；`doctor` 只检查依赖和镜像，不访问设备。若换到没有此环境的 Mac，可提前用 `python3.14 -m venv "$HOME/.venvs/xh-ram-study"`、`"$HOME/.venvs/xh-ram-study/bin/python" -m pip install -r requirements.txt` 准备依赖（安装需软件源或本地缓存），然后 `export XH_PYTHON="$HOME/.venvs/xh-ram-study/bin/python"` 再检查。

断开原供电，确认 **C34 放电至接近 0 V，拔掉灯板**；用能传数据的 USB-C 线直接连板载 USB-C。Mac 上只连接这一个 Espressif USB Serial/JTAG 设备。测试全程不接灯板、不开灯、不用 Mac USB 给灯供电。准备独立的 2.4 GHz Wi-Fi（不通家庭 LAN 或互联网，允许同网客户端互通）和专用测试密码。不要在 Apple「家庭」里移除、重置或重新添加原设备。

```sh
./xh ports
PORT=/dev/cu.usbmodemXXXX       # 换成实际端口；插拔后若有变化，重新设置
umask 077
mkdir -p "$HOME/xh-ram-study/logs"
BACKUP="$HOME/xh-ram-study/original-$(date +%Y%m%d-%H%M%S)"
LOG="$HOME/xh-ram-study/logs"
./xh backup --port "$PORT" --backup "$BACKUP"
```

只在原固件还在板上时做这份备份。**看到「原机备份已校验」才继续**。命令读取 4 MiB，校验板上内容与本地文件；记录同板 eFuse MAC 和 SHA-256，不改 eFuse。若自动进下载模式失败（例如 macOS 报 `Device not configured`），拔线后**按住 SW1 再插线**，枚举后松开 SW1，用 `ports` 核对端口，再给 `backup` 加 `--manual-boot`，避免软件再次发复位脉冲。`flash` 和 `restore` 手动进下载模式后也可加此参数。**不要同时把拨轮拨向 USB-C**，也不要在正常运行时长按 SW1。备份失败、USB 不稳、容量或安全状态不符就停。请保留终端给出的备份目录路径；备份含密钥，仅置于本机私有、非同步目录，不发给他人，也不要在试验固件已写入后重做「原机备份」。

**2. 每档刷写、配网、采样**

```sh
PROFILE=reference               # 首轮依次换成 optimized、periph2；每次只跑一档
./xh flash "$PROFILE" --port "$PORT" --backup "$BACKUP"
```

只有在同板且原机备份完整时才会提示确认，输入提示的 `FLASH reference`（随后用对应档名）。等到「整片写入与校验完成」，松开 SW1，不按任何键拔插 USB 冷启动。不要把测试镜像带回日常网络。需要串口记录时，在另一终端尽早监听，先核对 `$PORT` 并设置 `$PROFILE` 和 `$LOG`；端口重枚举可能漏掉最早的启动输出：

```sh
./xh monitor --port "$PORT" --output "$LOG/$PROFILE-$(date +%Y%m%d-%H%M%S).serial.log"
```

如果捕获到启动日志，记录 `xh_board: EN=0, warm=0, cool=0, PWM=2000 Hz` 是否出现；看见不符的输出、反复重启或异常发热就停。每档 NVS 都从空开始。用 Mac 连 `XuanHui-XXXX` 开放配网热点，访问 `http://192.168.4.1`，只输入隔离 Wi-Fi 和测试管理密码。让 Mac 回到同一隔离 Wi-Fi，从配网页或 AP 的地址列表确认 Hub 的局域网 IPv4，再访问控制台。首轮保持 HomeKit 未配对、灯板断开；相同冷启动、相同 AP/信号、相同等待时间和负载下采样：

```sh
IP=192.168.10.40                # 换成该档配网后实际 IPv4
./xh heap --ip "$IP" --image "profiles/$PROFILE/app.bin" \
  --stage "$PROFILE-wifi-idle" --samples 10 --interval 2 \
  --output "$LOG/$PROFILE-wifi-idle-$(date +%Y%m%d-%H%M%S).csv"
```

只在可信隔离网使用此工具（控制台是明文 HTTP）。输入提示里的**测试**管理密码；它核对镜像和当前启动，不保存密码、令牌或 HomeKit 配对码。有四个管理会话；满时采样登录可能挤掉一个已有会话。`ota_valid=1` 不代表测过 OTA 或 BLE 启动；`0` 要记录为异常。比较 `free_heap`、`min_heap`、`largest` 和栈余量；`pairing_min` 未触发时不代表实际配对数据，`http_stack` 是 HomeKit 任务而非 Web HTTPD 栈。保留串口中的 `xh_ble_lab` 行（堆的当前值/历史最低/最大块，internal 与 DMA 有重叠，不相加）。每次换档前用 **Ctrl-C** 退出串口监听，释放端口。

**3. 只在 BLE 实验档运行**

```sh
./xh ble scan
./xh ble check
```

允许终端使用 macOS 蓝牙并在提示时配对 `XH-BLE-Lab`。多个样板时用 `./xh ble check --address <scan-输出的-UUID>`，不要填 Wi-Fi MAC。脚本先核对实验服务和公开身份，再验证受保护读、模拟灯写入、实收通知和序号回读。`PASS` 只覆盖本机单链路；并行写导致核对不了会标 `NOT TESTED`（退出码 3），不会重发。BLE 写入的是 RAM 模拟灯，**不会驱动物理灯板**；Just Works 不防中间人。换档整刷会清 BLE bond；如果旧 bond 残留，只清理测试 Mac 上对应的 `XH-BLE-Lab` 记录，不操作真实 Apple 家庭。

选测双链时用 `./xh ble check --hold 60`，等 Mac 显示正在保持订阅，再让 **另一台**中心设备连接、订阅、逐次写入并核对各端的通知序号；保持期间可用 `heap` 采 `periph2-ble` 工况。三链需 `periph3` 和 **另外两台**中心设备。串口可佐证连接数和补位，`tx_ok` 不证明通知送达；Mac 单机也不能验证五个 bond 的容量。验证 bond 持久性应在同一实验档完成冷启动回连，不能换档整刷；记录客户端是否重配与串口 NVS 日志。

**4. 恢复日常状态**

退出监视、采样和 BLE 客户端，保持灯板断开。仍接同一块板，重新核对串口，写回**第一步原机备份**：

```sh
./xh restore --port "$PORT" --backup "$BACKUP"
```

输入 `RESTORE`，等待「整片写入与校验完成」。恢复成功才松开 SW1 拔插冷启动，再回正常网络核对原固件、Wi-Fi、控制台和配置；断电、确认 C34 接近 0 V 后按原接线复装灯板，用正常供电验证灯和原 Apple 家庭入口，不要先删除或重配配件。整片校验只覆盖板上字节，仍需单独验证 Apple「家庭」侧的控制。遇到刷写或校验失败，不要继续换档、执行擦除命令或重配家庭；保留原始备份和错误，确认线材/下载模式后再做同板恢复。
