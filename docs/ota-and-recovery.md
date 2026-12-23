# 烧录、OTA 与故障恢复

本文说明玄晖控制板的首次 USB 完整烧录、网页手动 OTA、macOS 命令行一键 OTA、离线维护热点以及启动自检回滚机制。构建命令见 [firmware/README.md](../firmware/README.md)。

## 1. 首次 USB 完整烧录

新板首次烧录、或修改了 bootloader / 分区表布局时，必须通过 USB 完整烧录（含 bootloader、分区表、`ota_data_initial.bin` 与应用镜像）。

- **分区规格**：4 MB Flash，双大容量 OTA 应用槽（每槽 1700 KiB = 1,740,800 字节），启用回滚保护（见 [firmware/sdkconfig.defaults](../firmware/sdkconfig.defaults)）。
- **USB 通路**：当前实装 **R4 已焊、R3 未焊**，USB-C 默认直连 ESP32-C3 USB Serial/JTAG。
- **首次检查**　先在断电且 C34 已放电时断开灯板。完成烧录后按[板级检查](../firmware/tests/board/README.md)核对 EN 与 DIM，再按[首次标定流程](calibration.md)接回灯板。复用旧 Hub 时先核对或清除旧功率设置，完整烧录不保证清空 NVS。
- **烧录命令**　在 `firmware/` 目录执行，替换为实际串口。普通版改用 `-B build` 并省略 `-DXH_8S_SAMPLE=ON`。

```sh
idf.py -B build-8s -DXH_8S_SAMPLE=ON -p /dev/cu.usbmodemXXXX flash
idf.py -B build-8s -p /dev/cu.usbmodemXXXX monitor --no-reset
```

若无法自动进入下载模式，请**按住 SW1（BOOT）再上电**，切勿同时将拨轮拨向 USB-C 接口。烧录完成后松开 SW1，完全断电再重新上电。

## 2. 浏览器手动 OTA

每次编译除了保留 `build-*/xuanhui-hub.bin`（供 ESP-IDF 烧录）外，还会在对应构建目录的 `ota/` 下自动导出按镜像实际版本命名的应用包，例如：

- 8 串样板使用 `firmware/build-8s/ota/xuanhui-hub-v8s-1.17.bin`
- 普通版使用 `firmware/build/ota/xuanhui-hub-v<版本>.bin`

也可以离线校验并打包已有镜像：

```sh
python3 firmware/ota.py --package firmware/build-8s/xuanhui-hub.bin
```

更新步骤：

1. 登录玄晖控制台，进入 **「设备管理 → 固件更新」**。
2. 选择与当前硬件和固件模式匹配的 `xuanhui-hub-v*.bin`（最大 1700 KiB，支持同版本号不同构建覆盖升级）。
3. 点击 **「安装并重启」**。上传期间请保持供电与网络稳定。
4. 网页与固件会自动核对设备身份（`project=xuanhui-hub`、`model=XH-HUB-01`）、ESP32-C3 镜像头与校验和；设备重启后页面自动核验新 `boot`、目标分区 `slot`、版本号 `version`、ELF SHA-256 与 `valid=true`。

> 正常应用 OTA 保留 Wi-Fi、管理密码、灯光偏好、功率配置与 HomeKit 配对。8 串样板的单机版和多机版使用相同的版本号及文件名，请分目录归档，升级后同时核对 `image` 和 `hostname`。镜像校验通过不代表新装灯具已完成标定。

## 3. macOS 命令行一键 OTA（`firmware/ota.py`）

在 `firmware/` 目录下可使用 [ota.py](../firmware/ota.py) 在同一可信局域网内完成自动构建、上传与重启校验。脚本优先使用当前环境中的 `idf.py`，否则自动尝试加载 `~/.espressif/tools/activate_idf_v6.1.sh`。

| 场景 | 命令 |
| --- | --- |
| 首次绑定设备并在钥匙串保存管理密码 | `./ota.py --setup <设备IP>` |
| 仅验证设备身份与登录，不写入固件 | `./ota.py --check` |
| 设备 DHCP 换 IP 后核对 MAC 并更新记录 | `./ota.py --ip <新IP>` |
| 编译并 OTA 更新 8 串样板固件 | `./ota.py --8s` |
| 编译并 OTA 更新普通保护版固件 | `./ota.py` |
| 编译并 OTA 更新单次带载试验固件 | `./ota.py --load-bench` |

- 管理员密码保存在 macOS 登录钥匙串（服务名 `com.xuanhui.hub.ota`，账户为设备 MAC），不会出现在命令行参数或仓库文件中。
- 本地绑定记录保存于 `firmware/.ota-device.json`（仅含 IP 与 MAC，已由 `.gitignore` 忽略）。
- 登录会自动替换浏览器已有的管理会话。

## 4. 安全联动、自检与回滚机制

- **更新前安全撤载**：接收并校验镜像头后，OTA 锁会阻止换网、恢复出厂和新的灯光写入；灯具按原曲线渐灭，回读确认 EN 低与两路 PWM 归零后保存待写偏好，再开始写备用分区。写入期间暂停主动切换 PD 档位，但外部掉档或急停保护依然有效。
- **失败恢复**　上传中断、写入或校验失败会自动释放更新锁。8 串样板在供电持续有效且未触发急停时恢复更新前的灯态。
- **启动自检与自动回滚**：新镜像首次启动处于 `PENDING_VERIFY` 状态，完成板级安全输出、NVS、灯控任务与网络/HTTP 初始化自检后才标记为有效；任意关键步骤失败会自动回滚到上一个可启动的旧分区。自检不依赖外网、路由器在线或灯板点亮，5 V USB 供电即可完成维护升级。
- **离线维护热点**：已配网设备持续无法连上路由器时自动开启 WPA2 维护热点 `XuanHui-Recovery-XXXX`，客户端连接期间暂停后台回连，可在 [http://192.168.4.1](http://192.168.4.1) 换网或上传新固件。
- **存储命名空间**：固件使用 `xuanhui`（网络、管理员凭据、灯光偏好、功率与亮度范围、维护热点）、`xh_homekit`（HomeKit 设置码、启用状态、配件语言）、`xh_hap_main` 与 `xh_hap_ctrl` 四个 NVS 命名空间；SW1 恢复出厂通过持久化标记 `xh_reset` 保证掉电可续清，不擦除固件与 OTA 元数据。
