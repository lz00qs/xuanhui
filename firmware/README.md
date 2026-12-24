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
idf.py build
```

默认固件包含拨轮、网页功率配置和 HomeKit。主机名和 mDNS 服务实例都附加 Wi-Fi STA MAC 末四位，每盏灯通过自己的 `xuanhui-hub-xxxx.local` 地址访问。

- **固件版本**从仓库根目录的 [VERSION](../VERSION) 读取。设备报告镜像里的版本，OTA 文件名也从镜像读取。
- **依赖锁定**：[homekit/sdk.cmake](homekit/sdk.cmake) 下载 [Espressif ESP HomeKit SDK `613f0a7`](https://github.com/espressif/esp-homekit-sdk/tree/613f0a755eccfe7f1ec8f0163e70f151484e5d9b)，校验后应用 [sdk.patch](homekit/sdk.patch)。组件版本由 [dependencies.lock](dependencies.lock) 锁定。
- **构建产物**：USB 完整烧录用 `idf.py flash`。`build/ota/xuanhui-hub-v<版本>.bin` 是经校验的浏览器 OTA 应用包。VS Code 更新任务与 `./ota.py` 都使用默认构建。
- **单次带载台架**：`idf.py -B build-load -DXH_LOAD_BENCH=ON build`。该模式只用于限时低占空比排查（两路合计上限 819/8192），使用独立的 [dependencies.load.lock](dependencies.load.lock)。它与默认构建共用 `managed_components/` 和 `sdkconfig`，请依次构建。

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
