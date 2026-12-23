# 玄晖 · XuanHui 固件

面向 [Hub 主控板](../hardware/xuanhui-hub/xuanhui-hub.kicad_pro)（ESP32-C3-FH4，4 MB Flash）的 ESP-IDF 固件工程。内置离线中英文 Web 控制台、图标与本地二维码生成器。8 串样板支持实体按键调光、网页灯控、动态供电限亮、HomeKit（Apple 家庭 / Home Assistant）及双分区安全 OTA。

- 日常配网、按键、功率配置与 HomeKit 接入见[使用指南](../docs/user-guide.md)。
- 新装 8 串样板先看[首次标定与实测表](../docs/calibration.md)。样板固件默认未设功率，单次带载版最高只到 819/8192 占空比，普通版默认未核准各档功率。三者的准入条件不同。
- USB 完整烧录、网页 OTA、macOS 一键 OTA 与回滚机制见[烧录、OTA 与故障恢复](../docs/ota-and-recovery.md)。
- 接口字段与硬件约束见 [HTTP API 参考](../docs/http-api.md)与[硬件指南](../docs/hardware-guide.md)。

## 目录结构

| 路径 | 职责 |
| --- | --- |
| [main/](main/CMakeLists.txt) | 核心固件源码（板级驱动、CH224Q、PD/功率策略、调光与 PDM、拨轮与 BOOT 按键、NVS 存储、网络/HTTP/OTA、HomeKit） |
| [main/web/](main/web/index.html) | 离线前端页面与 SVG 图标，由 [pack-web.py](main/pack-web.py) 在构建时 gzip 压缩打包进固件 |
| [homekit/](homekit/sdk.cmake) | 固定版本的 Espressif ESP HomeKit SDK 获取脚本、适配补丁与[第三方许可说明](homekit/third-party.md) |
| [ota.py](ota.py) | 应用镜像校验/打包工具，及 macOS 局域网一键 OTA 脚本 |
| [tests/](tests/) | 主机 C 单元测试、网页逻辑与无头浏览器测试、实机验收脚本 |

## 开发构建

需要 **ESP-IDF 6.1**；首次构建需要 `patch` 工具以及访问 GitHub 与 ESP 组件仓库。在仓库根目录进入 `firmware/` 后激活环境并执行构建：

```sh
cd firmware
source "$HOME/.espressif/tools/activate_idf_v6.1.sh"
idf.py -B build-8s -DXH_8S_SAMPLE=ON -DXH_MULTI_DEVICE=OFF build size
```

各构建变体共用 `managed_components/` 与 `sdkconfig`，请依次执行：

| 版本 | 构建命令 | 适用范围 |
| --- | --- | --- |
| 8 串单机版 | `idf.py -B build-8s -DXH_8S_SAMPLE=ON -DXH_MULTI_DEVICE=OFF build` | 8 串样板，支持 HomeKit，默认主机名 `xuanhui-hub.local` |
| 8 串多机版 | `idf.py -B build-8s -DXH_8S_SAMPLE=ON -DXH_MULTI_DEVICE=ON build` | 多台共存局域网，主机名与服务实例附加 STA MAC 末四位（`xuanhui-hub-xxxx.local`） |
| 普通保护版 | `idf.py -B build build` | 默认标定保护，未填入实测标定前保持升压与 PWM 关闭，不含 HomeKit |
| 单次带载版 | `idf.py -B build-load -DXH_LOAD_BENCH=ON build` | 仅用于按[带载测试说明](tests/load/README.md)执行受控台架试验，不含 HomeKit |

- 单机与多机共用 `build-8s` 与版本号。CMake 会缓存上次的 `XH_MULTI_DEVICE` 值，切换模式时请显式传入 `ON` 或 `OFF`。
- 构建脚本 [homekit/sdk.cmake](homekit/sdk.cmake) 固定 [Espressif ESP HomeKit SDK 613f0a7](https://github.com/espressif/esp-homekit-sdk/tree/613f0a755eccfe7f1ec8f0163e70f151484e5d9b)，校验 SHA-256 后在构建目录应用 [sdk.patch](homekit/sdk.patch)。8 串样板固件使用 [dependencies.8s.lock](dependencies.8s.lock)，普通版与带载版使用 [dependencies.lock](dependencies.lock)。
- 构建产物中 `build-*/xuanhui-hub.bin` 用于 USB 烧录，`build-*/ota/xuanhui-hub-v<版本>.bin` 为经镜像头校验的 OTA 应用包。

> VS Code 任务 [tasks.json](.vscode/tasks.json) 默认调用无参数 `./ota.py`（上传普通保护版）。升级 8 串样板固件请在终端执行 `./ota.py --8s`。

## 主机与实机验收

### 主机离线回归

先构建普通版、带载版与 8 串样板固件，准备好 `managed_components/` 中的 cJSON 和已打补丁的 HomeKit SDK。浏览器模拟需要 Node.js 22.4+ 及 Chrome / Chromium（可用 `CHROME_BIN` 指定）。以下全部命令均在 `firmware/` 执行，不连接实机：

```sh
(set -e
for suite in tests/*/run.sh tests/wheel/run-sample.sh; do
    sh "$suite"
done
)
node --test tests/web/*.test.mjs
node tests/web/browser.mjs
python3 -B tests/ota/test-image.py build/xuanhui-hub.bin build-load/xuanhui-hub.bin build-8s/xuanhui-hub.bin
```

其中 `power`、`light`、`wheel`、`settings`、`load`、`api`、`homekit` 与 `tests/wheel/run-sample.sh` 支持 `SANITIZE=1` 启用 ASan / UBSan 复测。

### 实机验收套件

各测试目录均包含对应的独立运行说明与实机脚本：

- [板级驱动](tests/board/README.md) · [CH224Q PD 协商](tests/pd/README.md) · [动态功率预算](tests/power/README.md) · [混光与软开关](tests/light/README.md)
- [拨轮本地控制](tests/wheel/README.md) · [记忆与恢复出厂](tests/settings/README.md) · [单次带载台架](tests/load/README.md)
- [灯光 HTTP API](tests/api/README.md) · [Web 控制台](tests/web/README.md) · [OTA 联调](tests/ota/README.md) · [HomeKit 发现与配对](tests/homekit/README.md)
