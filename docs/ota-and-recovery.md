# 烧录、OTA 与故障恢复

本文说明玄晖控制板的首次 USB 完整烧录、浏览器手动 OTA、命令行一键 OTA 以及启动自检回滚机制。构建命令见 [firmware/README.md](../firmware/README.md)。

## 1. 首次 USB 完整烧录

新板首次烧录，或修改 bootloader / 分区表布局时，必须通过 USB 完整烧录（含 bootloader、分区表、`ota_data_initial.bin` 与应用镜像）。

- **分区规格**：4 MB Flash，双大容量 OTA 应用槽（每槽 1700 KiB = 1,740,800 字节），启用回滚保护（见 [firmware/sdkconfig.defaults](../firmware/sdkconfig.defaults)）。
- **USB 通路**：当前实装 **R4 已焊、R3 未焊**，USB-C 默认直连 ESP32-C3 USB Serial/JTAG。
- **安全准备**：先断电并确认 C34 放电至接近 0 V，断开灯板后再插上 USB 烧录。首次烧录后可按[板级驱动测试](../firmware/tests/README.md#板级驱动测试)核对 EN 与两路 DIM，再按[使用指南](user-guide.md#2-首次点灯与功率配置)接回灯板与配置功率（完整烧录不保证清空旧 NVS，复用旧板时请留意原有功率配置）。
- **烧录命令**：在 `firmware/` 目录执行，并将串口替换为实际设备端口（普通保护版改用 `-B build` 并省略 `-DXH_8S_SAMPLE=ON`）：

```sh
idf.py -B build-8s -DXH_8S_SAMPLE=ON -p /dev/cu.usbmodemXXXX flash
idf.py -B build-8s -p /dev/cu.usbmodemXXXX monitor --no-reset
```

若无法自动进入下载模式，请**按住 SW1（BOOT）再上电**（切勿同时将拨轮拨向 USB-C）。烧录完成后松开 SW1，完全断电再重新上电。

## 2. 浏览器手动 OTA（通用方式）

每次构建除生成 `build-*/xuanhui-hub.bin`（供 USB 烧录）外，还会在 `ota/` 子目录自动导出带版本号的 OTA 应用包，例如：

- 8 串样板：`firmware/build-8s/ota/xuanhui-hub-v8s-1.17.bin`
- 普通保护版：`firmware/build/ota/xuanhui-hub-v<版本>.bin`

也可以离线校验并打包已有镜像：

```sh
python3 firmware/ota.py --package firmware/build-8s/xuanhui-hub.bin
```

升级步骤：

1. 登录玄晖控制台，进入 **「设备管理 → 固件更新」**。
2. 选择与当前硬件匹配的 `xuanhui-hub-v*.bin`（最大 1700 KiB，支持同版本号不同构建覆盖升级）。
3. 点击 **「安装并重启」**，上传期间保持供电与网络稳定。
4. 网页与固件会自动核对设备身份（`project=xuanhui-hub`、`model=XH-HUB-01`）、ESP32-C3 镜像头与校验和；设备重启后自动核验新 `boot`、目标分区 `slot`、版本号 `version`、ELF SHA-256 与 `valid=true`。

> 常规应用 OTA 保留 Wi-Fi、管理密码、灯光偏好、功率配置与 HomeKit 配对。8 串单机版与多机版共用版本号和文件名，请分目录归档，升级后核对 `image` 与 `hostname`。

## 3. 命令行一键 OTA（可选，macOS）

在 macOS 的同一可信局域网内，可在 `firmware/` 目录下使用 [ota.py](../firmware/ota.py) 自动完成编译、上传与重启核验（优先使用当前环境的 `idf.py`，否则自动尝试加载 `~/.espressif/tools/activate_idf_v6.1.sh`）：

| 场景 | 命令 |
| --- | --- |
| 首次绑定设备并在钥匙串保存管理密码 | `./ota.py --setup <设备IP>` |
| 仅验证设备身份与登录，不写入固件 | `./ota.py --check` |
| 设备 DHCP 换 IP 后核对 MAC 并更新记录 | `./ota.py --ip <新IP>` |
| 编译并 OTA 更新 8 串样板固件 | `./ota.py --8s` |
| 编译并 OTA 更新普通保护版固件 | `./ota.py` |
| 编译并 OTA 更新单次带载试验固件 | `./ota.py --load-bench` |

- 管理密码保存在 macOS 登录钥匙串（服务名 `com.xuanhui.hub.ota`，账户为设备 MAC），本地绑定信息存放在已忽略的 `firmware/.ota-device.json` 中。
- 命令行登录会自动替换浏览器中现有的管理会话。

## 4. 安全联动、自检与回滚机制

- **更新前安全撤载**：接收并校验镜像头后，OTA 锁会阻止换网、恢复出厂与新的灯光写入；灯具按原曲线渐灭，回读确认 EN 低且两路 PWM 归零后保存待写偏好，再开始写入备用分区。写入期间暂停主动切换 PD 档位，外部掉档或急停保护依然生效。
- **失败恢复**：上传中断、写入或校验失败时自动释放更新锁；8 串样板在供电有效且未触发急停时会恢复更新前的灯态。
- **启动自检与自动回滚**：新镜像首次启动处于 `PENDING_VERIFY` 状态，完成板级安全输出、NVS、灯控任务与网络/HTTP 初始化自检后才标记为有效；关键步骤失败会自动回滚至上一个有效分区。自检不依赖外网、路由器在线或灯板点亮，5 V USB 供电即可维护升级。
- **离线维护热点**：已配网设备持续无法连上路由器时自动开启 WPA2 维护热点 `XuanHui-Recovery-XXXX`，客户端连接期间暂停后台回连，可在 `http://192.168.4.1` 换网或上传固件。
- **NVS 命名空间**：固件使用 `xuanhui`（网络、管理员凭据、灯光偏好、功率与亮度范围、维护热点）、`xh_homekit`（HomeKit 设置码、启用状态、配件语言）、`xh_hap_main` 与 `xh_hap_ctrl` 四个命名空间；SW1 恢复出厂通过持久化标记 `xh_reset` 确保掉电可续清，不会擦除固件与 OTA 元数据。
