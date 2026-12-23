# 玄晖 · XuanHui 固件

面向 [Hub 主控板](../hardware/xuanhui-hub/xuanhui-hub.kicad_pro)（ESP32-C3-FH4，4 MB Flash）的 ESP-IDF 固件工程，内置离线中英文 Web 控制台与本地二维码生成器，支持实体拨轮控制、动态功率限亮、HomeKit 协议（仅用于 Home Assistant 配对，正式接入 Apple 家庭需 Apple IoT 证书）与双分区安全 OTA。

相关文档：[使用与首次点灯指南](../docs/user-guide.md) · [烧录与 OTA 教程](../README.md#三固件编译与烧录教程) · [HTTP API 参考](../docs/http-api.md) · [硬件架构与电气规格](../docs/hardware-guide.md) · [测试套件说明](tests/README.md)

## 目录结构

| 路径 | 职责 |
| --- | --- |
| [main/](main/CMakeLists.txt) | 核心固件源码（板级驱动、CH224Q、PD/功率策略、调光与 PDM、拨轮与 BOOT 按键、NVS、网络/HTTP/OTA、HomeKit） |
| [main/web/](main/web/index.html) | 离线前端页面与 SVG 图标，由 [pack-web.py](main/pack-web.py) 在编译时 gzip 压缩打包进固件 |
| [homekit/](homekit/sdk.cmake) | 固定版本的 Espressif ESP HomeKit SDK 获取脚本、适配补丁与[第三方许可说明](homekit/third-party.md) |
| [ota.py](ota.py) | 应用镜像校验/打包工具，及 macOS 局域网一键 OTA 脚本 |
| [tests/](tests/README.md) | 主机 C 单元测试、Web 逻辑与无头浏览器测试、实机验收脚本 |

## 开发构建

需要 **ESP-IDF 6.1**（首次构建需要 `patch` 工具以及访问 GitHub 与 ESP 组件仓库）。在 `firmware/` 目录激活环境后构建：

```sh
cd firmware
source "$HOME/.espressif/tools/activate_idf_v6.1.sh"
idf.py -B build-8s -DXH_8S_SAMPLE=ON -DXH_MULTI_DEVICE=OFF build size
```

各构建变体共用 `managed_components/` 与 `sdkconfig`，请依次构建：

| 版本 | 构建命令 | 说明 |
| --- | --- | --- |
| **8 串单机版（推荐）** | `idf.py -B build-8s -DXH_8S_SAMPLE=ON -DXH_MULTI_DEVICE=OFF build` | 面向 8 串整灯，支持网页功率配置与 HomeKit，主机名 `xuanhui-hub.local` |
| **8 串多机版** | `idf.py -B build-8s -DXH_8S_SAMPLE=ON -DXH_MULTI_DEVICE=ON build` | 同局域网多台灯共存，主机名与服务实例附加 MAC 末四位（`xuanhui-hub-xxxx.local`） |
| 普通保护版 | `idf.py -B build build` | 默认标定保护（需逐档填入 [main/power.c](main/power.c) 实测表才可点灯），不含 HomeKit |
| 单次带载版 | `idf.py -B build-load -DXH_LOAD_BENCH=ON build` | 台架低占空比排查专用（合计上限 819/8192），不含 HomeKit |

- **变体切换**：单机与多机共用 `build-8s` 目录与版本号，CMake 会缓存上次的 `XH_MULTI_DEVICE` 值，切换时请显式传入 `ON` 或 `OFF`。
- **依赖锁定**：[homekit/sdk.cmake](homekit/sdk.cmake) 锁定 [Espressif ESP HomeKit SDK `613f0a7`](https://github.com/espressif/esp-homekit-sdk/tree/613f0a755eccfe7f1ec8f0163e70f151484e5d9b) 并校验 SHA-256 后应用 [sdk.patch](homekit/sdk.patch)。8 串版本使用 [dependencies.8s.lock](dependencies.8s.lock)，其他版本使用 [dependencies.lock](dependencies.lock)。
- **构建产物**：`build-*/xuanhui-hub.bin` 用于 USB 烧录，`build-*/ota/xuanhui-hub-v<版本>.bin` 为经镜像头校验的浏览器 OTA 应用包。

> VS Code 任务 [tasks.json](.vscode/tasks.json) 默认调用无参数 `./ota.py`（上传普通保护版）；更新 8 串样板请执行 `./ota.py --8s`。

## 运行测试

完整的主机离线回归命令与实机验收说明见 [firmware/tests/README.md](tests/README.md)。先完成三个变体构建，再在 `firmware/` 目录一键运行全部离线回归：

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
