# Aureveil Light Hub

ESP32-C3-FH4（4 MB）本地管理页支持 2.4 GHz Wi-Fi 配网、管理密码登录和应用固件 OTA。页面、样式及图标随固件提供，手机直连设备热点时也可使用。

## 接入 Home Assistant 或 Apple 家庭

8 串 SW2 样板从 `sw2-8s-1.17` 起支持 HomeKit。先完成下方的[首次配网](#首次配网)。设备接入路由器后默认发布 `_hap._tcp`，无需设置服务器或安装插件。已有 Wi-Fi 配置的设备升级后直接进入等待配对状态。首次点灯还需按下节填写灯具功率。

1. 让 Home Assistant 与 Hub 在能互通 mDNS 的同一局域网。登录 [Hub 管理页](http://aureveil-hub.local)，打开「设备管理 → 智能家居」，核对设备名末尾的六位标识，复制专属配对码。手机浏览器禁用剪贴板时，可长按选中的数字复制。
2. 在 Home Assistant 打开[设置 → 设备与服务](https://my.home-assistant.io/redirect/integrations/)，找到已发现的 **Aureveil Light Hub XXXXXX**，选择「配置」，按 [HomeKit Device](https://www.home-assistant.io/integrations/homekit_controller/) 的提示输入八位配对码。可直接在此配对，无需先添加到 Apple 家庭。
3. 打开灯实体即可开关、调亮度和色温。关灯时调整亮度或色温只更新预设，亮度 0 表示关灯并记住上次非零亮度。设置范围和供电限制仍然有效。重启后保持关灯，正常 OTA、换网或重连会保留配对。

如果选择直接使用 **Apple 家庭**，在「添加配件」中扫描管理页本地生成的二维码，也可以手动输入配对码。开源 SDK 不支持用此码首次配置 Wi-Fi（WAC），可能出现未认证配件提示。请先选择一个平台直接配对。已有绑定时管理页会隐藏配对码，并显示是否有已验证的控制器连接。

未发现设备时先看管理页是否显示「等待配对」，检查无线客户端隔离、跨网段组播和 HA 的 Zeroconf。多台 Hub 同网时也可用路由器分配的地址登录。停用 HomeKit 会撤销广播并断开会话，重新启用后保留绑定。更换平台优先从原平台移除设备。原控制器不可用时，可在「智能家居」确认 **解除 HomeKit 配对**，Hub 会关灯重启，移除全部控制器，保留原配对码、网络、管理员密码、功率和灯光偏好。转交设备时请按下节执行 SW1 恢复出厂，同时清除 HomeKit 身份、控制器和配对码。

管理页使用局域网 HTTP，配对码和二维码均属敏感信息。请在可信网络中操作，不要转发或公开截图。配对码与设备密钥保存在本机 NVS，本项目默认未启用 Flash 加密。

### 开发构建

在本目录使用 ESP-IDF 6.1，首次构建需要联网访问 GitHub 和 ESP 组件仓库，主机需要提供 `patch`。

```sh
source "$HOME/.espressif/tools/activate_idf_v6.1.sh"
idf.py -B build-sw2 -DHUB_SW2_SAMPLE=ON build size
```

[构建脚本](homekit/sdk.cmake)固定 [Espressif ESP HomeKit SDK 613f0a7](https://github.com/espressif/esp-homekit-sdk/tree/613f0a755eccfe7f1ec8f0163e70f151484e5d9b)，校验归档 SHA-256，在构建目录应用[适配补丁](homekit/sdk.patch)。SW2 的组件依赖单独锁在 `dependencies.sw2.lock`。普通版与带载版沿用 `dependencies.lock` 和原有输出限制，不启动 HAP。三种构建共用工作区的 `managed_components` 和 `sdkconfig`，请依次构建。旧配置需核对 `sdkconfig.defaults` 中的端口和 socket 数量。

已绑定的 8 串样板仅使用 `./ota.py --sw2` 更新。详见[协议设计、测试命令和实测结果](tests/homekit/README.md)及[第三方组件说明](homekit/THIRD_PARTY.md)。

## 灯光与供电验证

阶段 9 的[网页灯控](tests/web/README.md)在登录后打开。用圆盘内的开关或短按 SW2 中键开关灯。拖动圆弧调亮度，滑动色温条或选择暖光、自然光、冷光。关灯时调节只更新预设。点击底部供电状态可查看请求电压、可用电流和预计输入预算，限亮时仍保留用户设定。右上角「设备管理」提供功率与亮度、维护热点、换网、固件更新和退出登录。

阶段 8 的 [OTA 联调](tests/ota/README.md)会在写入前渐灭并确认升压和两路 PWM 都已关闭，保存本次亮度和色温。上传失败后，样板只有在供电证据持续有效且没有急停时才恢复原灯态。更新成功后仍关灯启动。

**当前 8 串样板用 `./ota.py --sw2`。** [本地 SW2 版](tests/sw2/SAMPLE.md)上电关灯。初次使用或换灯后，在「设备管理 → 功率与亮度」填写 100% 亮度和待机时的 USB 输入功率。固件按请求的 12、15、20 V 固定档和可用电流估算占空比上限。供电稳定后，短按中键开关灯，朝 USB-C 拨调暗、反向调亮，按住中键调色温。功率未设置时保持关灯。自 `sw2-8s-1.15` 起可在同一页设置最低和最高亮度，默认 1%–100%。网页与按键共用设置，供电不足时仍会自动限亮。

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
4. 首次配网失败时，配网热点会保持开放。已配网后，登录管理页的「离线维护热点」可查看设备专属热点名称和密码。路由器持续不可达时，Hub 会开启这个 WPA2 热点。连接后访问 [本地管理页](http://192.168.4.1) 并使用原管理密码，可以修改 Wi-Fi 或上传固件。维护热点有客户端时暂停后台回连，客户端离开后继续尝试已保存的网络。

## 后续无线调试

### macOS 一键 OTA

在本目录执行 `./ota.py`，或用 VS Code 打开本目录，选择「终端 → 运行任务 → Aureveil Hub: 编译并通过 Wi-Fi 更新」。脚本运行 `idf.py build`，校验应用镜像，自动登录并上传。设备重启后，脚本会核对启动标识、实际运行分区、镜像哈希和 OTA 确认状态。正常更新应用时只需给板子供电，无需连接 USB 数据线或按 BOOT。

| 场景 | 命令 |
| --- | --- |
| 新电脑首次绑定，或更新钥匙串中的管理密码 | `./ota.py --setup 设备IP` |
| 验证自动登录并退出，保持当前固件运行 | `./ota.py --check` |
| 同一块板子的 IP 有变化，核对 MAC 后更新地址，不烧录 | `./ota.py --ip 新IP` |
| 编译、上传、重启并验证 | `./ota.py` |
| 8 串样板，SW2 自主开关和调光，在 Web 设置灯具输入功率 | `./ota.py --sw2` |
| 原 8 串样板，单次台架试验，合计占空比限制 10% | `./ota.py --load-bench` |

请将表中的 IP 替换为设备的局域网 IPv4 地址。首次绑定时核对终端显示的 MAC，再按系统提示输入管理密码。脚本通过 macOS 登录钥匙串保存密码，服务名为 `com.aureveil.light-hub.ota`，账户为设备 MAC。可在「钥匙串访问」中搜索服务名管理或删除该条目。本地 `.ota-device.json` 只记录 IP 和 MAC，Git 会忽略它。更换电脑时需要重新绑定。

请让 Mac 和 Hub 位于同一可信局域网。当前管理接口使用 HTTP，登录密码在网络上传输时未加密。脚本登录会使浏览器原有的管理会话失效。脚本优先使用当前环境的 `idf.py`，找不到时自动加载 `~/.espressif/tools/activate_idf_v6.1.sh`。

### 浏览器手动更新

在本目录编译与硬件匹配的版本。8 串样板运行 `idf.py -B build-sw2 -DHUB_SW2_SAMPLE=ON build`，选择 **build-sw2/aureveil-light-hub.bin**。普通版运行 `idf.py build`，选择 **build/aureveil-light-hub.bin**。登录后进入「设备管理 → 固件更新」，选择应用镜像并点击「安装并重启」。保持供电和网络连接。网页显示上传进度，设备校验镜像后切换备用分区，网页在重启后核对实际运行的固件和分区。同一版本号的调试构建也可以更新。

网页只接受本项目的 ESP32-C3 应用镜像，最大 1700 KiB。上传中断、内容校验失败时保留原分区。新固件验证安全输出、控制任务和配置读写所需的 NVS，并启动网络与 HTTP 后才确认版本。启动自检失败时回滚到可启动的旧分区。管理密码和 Wi-Fi 参数保存在应用槽之外的共享 NVS 分区。重启后再次操作需要重新登录。后续若变更 bootloader 或分区布局，需要再使用 USB 完整烧录。
