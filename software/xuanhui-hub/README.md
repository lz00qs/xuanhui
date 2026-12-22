# 玄晖 · XuanHui 固件

[Hub 控制板](../../hardware/xuanhui-hub/xuanhui-hub.kicad_pro)使用 ESP32-C3-FH4（4 MB）。应用内置中英文控制台、图标和配对二维码生成器，手机直接连接设备热点即可配网。8 串 SW2 样板支持按键调光、网页灯控和 HomeKit。

**第一次从改名前的工程迁移，请先用 USB 完整烧录。** 新旧工程的 OTA 身份、配置和配对存储不同。已有玄晖固件的同一块样板可直接查看[后续无线调试](#后续无线调试)。

## 开发构建

在仓库根目录打开终端，进入固件目录。本文后续命令都从该目录执行。使用 ESP-IDF 6.1，以下为本机 macOS 的环境激活路径。首次构建还需要 `patch`、GitHub 和 ESP 组件仓库访问。

```sh
cd software/xuanhui-hub
source "$HOME/.espressif/tools/activate_idf_v6.1.sh"
idf.py -B build-sw2 -DXH_SW2_SAMPLE=ON -DXH_MULTI_DEVICE=OFF build size
```

按用途选择构建，各版本共用 `managed_components` 和 `sdkconfig`，请依次执行。

| 版本 | 构建命令 | 使用范围 |
| --- | --- | --- |
| SW2 单机 | `idf.py -B build-sw2 -DXH_SW2_SAMPLE=ON -DXH_MULTI_DEVICE=OFF build` | 8 串样板，支持 HomeKit，默认地址 `xuanhui-hub.local` |
| SW2 多机 | `idf.py -B build-sw2 -DXH_SW2_SAMPLE=ON -DXH_MULTI_DEVICE=ON build` | 多台共用局域网，主机名为 `xuanhui-hub-xxxx.local` |
| 普通 | `idf.py -B build build` | 标定保护，保持升压和两路 PWM 关闭 |
| 单次带载 | `idf.py -B build-load -DXH_LOAD_BENCH=ON build` | 仅按[带载试验步骤](tests/load/README.md)操作 |

单机与多机共用 `build-sw2` 和版本号。CMake 会记住上一次的 `XH_MULTI_DEVICE` 设置，切换模式时显式指定 ON 或 OFF。多机后缀取 STA MAC 最后四位十六进制数，HTTP 和 HAP 实例名也会附加这四位。配件名称本身始终为「玄晖」或「XuanHui」。

[构建脚本](homekit/sdk.cmake)固定 [Espressif ESP HomeKit SDK 613f0a7](https://github.com/espressif/esp-homekit-sdk/tree/613f0a755eccfe7f1ec8f0163e70f151484e5d9b)，校验归档 SHA-256 后在构建目录应用[适配补丁](homekit/sdk.patch)。SW2 使用 [dependencies.sw2.lock](dependencies.sw2.lock)，普通版和带载版使用 [dependencies.lock](dependencies.lock)，后两者不提供 HomeKit。另见[第三方组件说明](homekit/third-party.md)。

## 首次烧录与旧设备迁移

1. 记录灯具满亮和待机输入功率、亮度范围、常用预设和自动化。在苹果“家庭”或 Home Assistant 移除旧配件。需要清理原配置时，在旧固件运行期间先执行其恢复出厂流程。
2. 核对 [sdkconfig.defaults](sdkconfig.defaults) 中的 4 MB Flash、双大容量 OTA 分区、回滚、端口和 socket 配置。旧的本地 `sdkconfig` 需同步核对。单槽为 1700 KiB，完整烧录包含 bootloader、分区表、`ota_data_initial.bin` 和应用。原单应用启动测试固件也需要这一步。
3. 对上节已构建的 8 串 SW2 样板执行下列命令，替换实际串口。普通版使用 `-B build`。当前实装 R4 已焊、R3 未焊时，USB-C 直连 ESP32-C3。自动下载失败时按住 SW1 上电进入下载模式，烧录后松开 SW1，完全断电再上电。

```sh
idf.py -B build-sw2 -p /dev/cu.usbmodemXXXX flash
idf.py -B build-sw2 -p /dev/cu.usbmodemXXXX monitor --no-reset
```

4. 完成[首次配网](#首次配网)，重新填写实测功率、设置亮度、绑定 OTA 和配对 HomeKit。新固件只读取 `xuanhui`、`xh_homekit`、`xh_hap_main` 和 `xh_hap_ctrl` 等当前配置。常规烧录不会擦除旧命名空间，如需彻底清除请先备份、核实分区和校准数据。

## 首次配网

1. 未配网设备广播开放热点 `XuanHui-XXXX`。手机加入后若提示无法访问互联网，选择保持连接。
2. 打开 [192.168.4.1](http://192.168.4.1)，选择 2.4 GHz Wi-Fi 或手动输入隐藏 SSID，填写网络密码并设置管理密码。热点和控制台使用 HTTP，请在可信环境操作。
3. 成功获取 IP 并保存配置后，设备自动关闭配网热点。手机切回同一 Wi-Fi，打开[玄晖控制台](http://xuanhui-hub.local)。多机版按配网页显示的地址访问。无法解析时使用成功页或路由器列出的局域网 IP。
4. 首次配网失败时热点保持开放。已配网后可在「设备管理 → 离线维护热点」查看专属的 `XuanHui-Recovery-XXXX` 名称和密码。路由器持续不可达时设备会开启 WPA2 维护热点。连入后访问 [本地控制台](http://192.168.4.1)，使用原管理密码换网或更新固件。有维护客户端时暂停回连，客户端离开后继续。

## 网页和配件语言

- **网页**初次跟随浏览器语言。右上角切换「中文」或「English」，标题随之显示「玄晖控制台」或「XuanHui Console」。偏好保存在当前浏览器的 `xh-language`，也可用地址片段 `#zh` 或 `#en` 指定。切换网页语言无需重启设备。
- **配件**默认显示「玄晖」。在「设备管理 → 智能家居 → 配件名称」或「Settings → Smart home → Accessory name」切换为「XuanHui」或切回中文。取消操作应保持原名，确认后会关灯并重启。重新登录可检查新名称。此操作保留现有配对、设置码和灯光设置。控制器上自定义的名称可能与广播名不同。

## 接入 Home Assistant 或 Apple 家庭

8 串 SW2 样板从 `sw2-8s-1.17` 起支持 HomeKit。完成配网后默认发布 `_hap._tcp`。让手机、控制器和设备位于能互通 mDNS 的局域网。登录控制台，打开「设备管理 → 智能家居」，检查「等待配对」和设备名称。多机环境可用 IP 和服务实例后缀区分。

- **Home Assistant**　进入[设置 → 设备与服务](https://my.home-assistant.io/redirect/integrations/)，找到「玄晖」或「XuanHui」，按 [HomeKit Device](https://www.home-assistant.io/integrations/homekit_controller/) 提示配置，输入控制台显示的八位配对码。浏览器禁用剪贴板时可长按选中的数字复制。
- **Apple 家庭**　在「添加配件」中扫描控制台本地生成的二维码，或手动输入配对码。此 SDK 不支持通过配对码首次配置 Wi-Fi（WAC），可能出现未认证配件提示。

先选择一个平台直接配对。已绑定后控制台隐藏配对码和二维码，显示是否有已验证的控制器连接。配对资料保存在本机 NVS，默认未启用 Flash 加密。请勿公开配对码和二维码。

未发现设备时检查客户端隔离、跨网段组播及 HA 的 Zeroconf。停用 HomeKit 会撤销广播并断开会话，重新启用保留绑定。更换平台时优先从原平台移除设备。原控制器不可用时，在「智能家居」确认「解除 HomeKit 配对」，设备会关灯重启，移除全部控制器，保留设置码、网络、管理员密码、功率和灯光偏好。转交设备前请执行 SW1 恢复出厂。

## 灯光与供电验证

- **首次点灯**　按[SW2 样板说明](tests/sw2/sample.md)在「设备管理 → 功率与亮度」填写满亮和待机时的 USB 输入功率。未设置时保持关灯。默认亮度范围 1%–100%。固件按 12、15、20 V 固定档请求和可用电流估算输出上限。点击[网页灯控](tests/web/README.md)底部供电状态查看预算和限亮原因。
- **按键和远程控制**　[SW2](tests/sw2/README.md) 中键短按切换开关，长按交替调冷暖，朝 USB-C 拨动调暗、反向调亮。按键、网页、HomeKit 与[灯光 API](tests/api/README.md)共用目标。关灯时调节亮度和色温只更新预设。HomeKit 亮度 0 表示关灯并保留上次非零值。重启保持关灯。
- **记忆和诊断**　停止调节约 2 秒后保存亮度、色温及下次调色所需的方向。登录后通过 `GET /api/pd` 查看 `memory`、`sw1`、`sw2`、`light` 和 `power`。普通版默认记忆 50% 和 4000 K，持续功率与输入峰值尚待标定。
- **恢复出厂**　[SW1 是 BOOT 键](tests/settings/README.md)。正常运行时按住满 8 秒且不足 13 秒松开，稳定释放 200 ms 后会清除当前 Wi-Fi、管理员凭据、灯光设置、HomeKit 身份和配对等并重启。提前松开或按满 13 秒会取消。供电获准时 5 秒提示一次，8 秒提示两次。无可用灯光预算时仅有日志提示。不要按住 SW1 上电来执行恢复出厂。

[板级验收](tests/board/README.md) · [PD 协商与选档](tests/pd/README.md) · [动态功率预算](tests/power/README.md) · [混光、Gamma 和软开关](tests/light/README.md)

## 后续无线调试

### macOS 一键 OTA

请让 Mac 和设备处于同一可信局域网。控制台使用 HTTP，脚本登录会替换原管理会话。脚本优先使用当前环境的 `idf.py`，找不到时加载 `~/.espressif/tools/activate_idf_v6.1.sh`。

| 场景 | 命令 |
| --- | --- |
| 首次绑定或更新管理密码 | `./ota.py --setup 设备IP` |
| 验证登录后退出，保持当前固件 | `./ota.py --check` |
| 同一设备换 IP，核对 MAC 后更新地址 | `./ota.py --ip 新IP` |
| 8 串 SW2 样板，保留 HomeKit 功能 | `./ota.py --sw2` |
| 普通版，保持未标定保护 | `./ota.py` |
| 8 串样板单次带载试验 | `./ota.py --load-bench` |

请将 IP 替换为设备的局域网 IPv4 地址。首次绑定时核对 MAC，再输入管理密码。macOS 登录钥匙串的服务名为 `com.xuanhui.hub.ota`，账户为设备 MAC。本地 `.ota-device.json` 只记录 IP 和 MAC，Git 已忽略该文件。更换电脑或首次跨工程迁移后需要重新绑定。

VS Code 的「玄晖: 编译并通过 Wi-Fi 更新」任务调用不带参数的 `./ota.py`，会上传普通版。**正在使用 HomeKit 的样板应运行 `./ota.py --sw2`。** 脚本检查设备工程和型号、镜像及 OTA 包一致性，上传后核对启动标识、分区、版本、镜像哈希和确认状态。

### 浏览器手动更新

按[开发构建](#开发构建)选择版本。构建目录中的 `xuanhui-hub.bin` 用于 ESP-IDF 烧录，`ota/xuanhui-hub-v<版本>.bin` 为按镜像实际版本导出的应用包。当前 SW2 包为 `build-sw2/ota/xuanhui-hub-vsw2-8s-1.17.bin`。普通版沿用实际 Git 版本标识。单机和多机请分别保存对应的包。

登录「设备管理 → 固件更新」，选中匹配的应用包并点击「安装并重启」。设备工程为 `xuanhui-hub`，型号为 `XH-HUB-01`。网页检查设备身份、ESP32-C3 镜像头、工程名和版本，最大 1700 KiB。相同版本号也能更新。上传后保持供电和网络连接，等待网页核对分区和实际启动镜像，再重新登录。

更新前先渐灭、确认升压和两路 PWM 关闭并保存偏好。写入失败后仅在供电持续有效且未急停时恢复原灯态。新固件启动自检通过后确认版本，失败时回滚到可启动的旧分区。正常应用更新保留网络、灯光配置和配对。变更 bootloader 或分区布局时需再次 USB 完整烧录。详见 [OTA 联调](tests/ota/README.md)。

## 主机与实机验收

先构建普通、带载及 SW2 三种版本，准备 cJSON 和已应用补丁的 HomeKit SDK。以下命令不访问实机。浏览器模拟需要 Node.js 22.4 以上和 Chrome 或 Chromium。

```sh
(set -e
for suite in tests/*/run.sh tests/sw2/run-sample.sh; do
    sh "$suite"
done
)
node --test tests/web/*.test.mjs
node tests/web/browser.mjs
python3 -B tests/ota/test-image.py build/xuanhui-hub.bin build-load/xuanhui-hub.bin build-sw2/xuanhui-hub.bin
```

实机先绑定 OTA，启用 HomeKit，按[发现与配对验收](tests/homekit/README.md)准备装有 aiohomekit 的 Python 环境。核对 `_http._tcp` 和 `_hap._tcp` 的主机、实例和型号。以下两条命令之间需在控制台将配件名从「玄晖」改为「XuanHui」，等设备重启。仅切换网页语言时配件名应保持不变。

```sh
python3 -B tests/homekit/device.py --discover --expect-language zh
python3 -B tests/homekit/device.py --discover --expect-language en
```

在已配对的平台中检查开关、亮度、色温和重启后的配对状态，再按[网页验收](tests/web/README.md)和[OTA 联调](tests/ota/README.md)检查更新、断线恢复与回滚。各测试目录中改名前的实机记录仅供对照，当前固件需重新上板验收。
