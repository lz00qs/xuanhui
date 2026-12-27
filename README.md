# 玄晖 · XuanHui

玄晖是一套可自行 DIY 制作的开源冷暖双色温（2700 K–5000 K）桌面灯具，完整提供 **KiCad 电路与生产文件**、**SOLIDWORKS 整机结构与 3D 打印件**，以及基于 **ESP32-C3 / ESP-IDF** 的嵌入式固件。

整机采用双 400 mm 2611 铝型材与 170° 桥架组成 8 串双色温灯体（冷暖各 120 颗高显指 2835 灯珠），默认实测满亮功率约 **24 W**；可通过调整恒流驱动采样电阻（PT4115E `Rcs`）提升至 **36 W**（实机散热已验证）。首台元器件及结构线束造价估算约 **¥104**（详见 [xuanhui-bom.xlsx](hardware/xuanhui-bom.xlsx)）。

> **免编译一站式制作包**：无需克隆源码或搭建 ESP-IDF，直接前往 [GitHub Releases](https://github.com/lz00qs/xuanhui/releases/latest) 下载 `xuanhui-v1.0.0-diy-kit.zip`（含全部 PCB Gerber/BOM/iBOM、3D 打印件、预编译直刷与 OTA 固件及离线教程）。

| 桌面点亮实拍 | SOLIDWORKS 整灯总装 |
| --- | --- |
| ![玄晖整灯桌面点亮实拍](docs/images/lamp-installed.jpg) | ![双 400 mm 整灯总装渲染图](mechanical/lamp-400/xuanhui-lamp-400.png) |

## 主要特性

- **USB-C PD 供电与动态限亮**：CH224Q 协商 5 / 9 / 12 / 15 / 20 V 固定档位，严格遵循整机 **3 A** 输入红线，根据可用供电预算同比自动限亮。
- **无频闪高精调光**：2 kHz 13-bit 错相 PWM + 16 周期低亮 PDM，Gamma 2.2 感知亮度曲线与倒色温平滑混光。
- **多端协同控灯**：实体拨轮按键、内置离线中文 Web 控制台与 HomeKit 协议接入（**仅用于 Home Assistant 本地配对**；正式接入 Apple 家庭需 Apple IoT / MFi 证书），多端目标状态实时同步。
- **[蓝牙控灯](docs/user-guide.md#蓝牙控灯)**　当前源码支持两台 BLE 客户端同时连接，最多记住五台。绑定未满时，开启配对窗口会为新设备预留一个连接名额。[玄晖控制台 App](app/README.md) 支持 Android、iOS、macOS 和 Windows，配对后可离线控灯，登录后可通过蓝牙配网和管理灯具。手机「设备 → 蓝牙」、桌面端「设备设置 → 蓝牙」和网页「设备管理 → 蓝牙控灯」都可开关蓝牙、启动或停止配对、查看设备名称和 MAC 地址、添加备注。通过局域网登录后还能逐台删除或全部解除。
- **[设备名称](docs/user-guide.md#桌面-app-的设备设置)**　在手机 App 的「设备 → 通用」或桌面端的「设备设置 → 通用」改名，蓝牙广播名、HomeKit 配件名和 Bonjour 实例名随之更新，均保留 Wi-Fi MAC 后四位。无需重启或重新配对。
- **双分区 OTA 与恢复**　当前源码支持[局域网和蓝牙签名升级](firmware/README.md#签名和传输)、启动自检异常自动回滚、离线维护热点与 SW1 按键恢复出厂。

---

## 一、备料与打板

完整采购清单、参考单价与链接见 [hardware/xuanhui-bom.xlsx](hardware/xuanhui-bom.xlsx)，PCB Gerber / BOM / CPL / iBOM 见 [hardware/README.md](hardware/README.md)。

### 整机核心清单

| 类别 | 物料与规格 | 单台用量 | 备注 |
| --- | --- | ---: | --- |
| **PCB 板卡** | Hub 主控板 1.0（4 层） / Bar 2.0 灯板（2 层白油） / Plug 转接板（2 层） | 1 / 8 / 3 块 | 拼板每拼含 3 Bar + 2 Plug，做 3 拼可得 9 Bar + 6 Plug，Hub 另做 |
| **LED 灯珠** | 2835 高显指 Ra ≥ 95（2700 K 暖白 / 5000 K 冷白，3 V） | 各 120 颗 | 每块 Bar 冷暖各 15 颗并联，备损另计 |
| **灯体与支架** | 2611 铝型材（1 m 切两段 400 mm）+ 配套扩散罩、出线堵头×3、实心堵头×1 | 1 套 | 搭配 32×65 L 形角码、NB-35 双节桌夹支架、1/4″-20 螺母 |
| **3D 打印件** | [170° 桥架](mechanical/bridge-170/README.md) + [Hub 控制板外壳](mechanical/hub-enclosure/README.md)（推荐 `lid-posts`） | 各 1 套 | 建议透明 PETG 打印外壳，PETG 等耐温耗材打印桥架 |
| **紧固件与散热** | M6×6 CM 扁平头螺丝 + 方螺母（各 5 颗）、M2×14 螺丝（8 颗）、M2×8 螺钉（4 颗）、20×20×10 铝散热片（2 片）+ 绝缘导热垫 | 1 套 | 桥架 4 套 M6、角码 1 套 M6、4 个堵头共 8 颗 M2×14、控制盒 4 颗 M2×8 |
| **成品线束** | PH2.0 4P 26# 硅胶线：**50 cm 双头反向**×1、**10 cm 双头同向**×1 + 8 mm 橙色编织套管 1 m | 1 套 | 50 cm 接控制盒与右外端，10 cm 用于双臂中央跨接 |

### PCB 投板工艺（嘉立创参考）

| 板卡 | 尺寸 / 层数 / 板厚 | 铜厚与层压阻抗 | 阻焊与字符 | 过孔与表面处理 |
| --- | --- | --- | --- | --- |
| **Hub 主控板 1.0** | 84.5 × 23 mm · 4 层 · 1.6 mm FR-4 | 外层 1 oz / 内层 0.5 oz；`JLC04161H-7628`（±20% 免费阻抗） | 绿油白字 | 过孔塞油墨（按 Gerber 属性）、无铅 OSP |
| **Panelization 拼板**（3 Bar + 2 Plug） | 99.5 × 99 mm · 2 层 · 1.6 mm FR-4 | 外层 1 oz | 白油黑字 | 过孔盖油（按 Gerber 属性）、无铅 OSP |

> 完整投板参数与全部 Gerber / BOM / CPL / iBOM 索引见 [hardware/README.md](hardware/README.md#推荐投板工艺)。

### 2835 灯珠选购与极性核对

可在淘宝分别搜索 `2835 高显指 Ra95 2700K 3V` 和 `2835 高显指 Ra95 5000K 3V`。建议选择 **Ra ≥ 95、正向压降 2.6–3.0 V、单颗额定功率 ≥ 0.2 W**（计划改装 36 W 建议 ≥ 0.5 W）的同批次、同分档灯珠。下单前核对背面电极尺寸，确保 **大焊盘为阴极（负）**：

| [Bar PCB](hardware/xuanhui-bar/xuanhui-bar.kicad_pcb) 焊盘 | 极性 | 焊盘尺寸 |
| --- | --- | --- |
| 1 脚（大焊盘） | 阴极 K（负） | 2.35 × 2.30 mm |
| 2 脚（小焊盘） | 阳极 A（正） | 1.15 × 2.30 mm |

### Hub 关键贴装与功率扩展（24 W → 36 W）

打板或手工焊接 Hub 时，请重点核对以下位号（详细料号见 [hardware/parts.csv](hardware/parts.csv)）：

- **R1、R3 不装（DNP）**；**R2 = 0 Ω**、**R4 = 4.7 kΩ**、**Q1 = AO3400** 必须贴装；**R19 = 261 kΩ**、**R20 = 10 kΩ**（升压母线典型约 33.31 V）。
- **耐压核对**：输入与母线侧电容（C6、C15、C24、C30、C34 等）务必使用 **50 V** 耐压器件。
- **功率扩展**：默认采样电阻 `R13 = R18 = 0.2 Ω`（PT4115E 单路约 1 A），8 串灯板实测满亮约 **24 W**。如需更高亮度，可通过减小 `R13 / R18`（约 0.13 Ω）将整机功率提升至约 **36 W**（实机散热已验证无问题；需搭配支持 15 V / 20 V 的 PD 电源并在控制台同步更新满亮功率设置）。

---

## 二、焊接与接线教程

### 1. 整机串联路径与 J2 板座定义

整机 8 块 Bar 2.0 组成单串 8 节电路，完整走线路径为：

> **控制盒（Hub J2）** → `50 cm 双头反向线` → **右外端 Plug** → **右臂 4 块 Bar（#1→#4）** → **右内端 Plug** → `10 cm 双头同向线` → **左内端 Plug** → **左臂 4 块 Bar（#5→#8）** → **左外端（第 8 块 Bar）回接**

![J2 板座插口端视与同向串段跳线图](docs/images/xuanhui-wiring.svg)

Hub 与 Plug 均使用 `WAFER-PH2.0-4PWB` 四针板座，两者 1–4 脚信号顺序恰好相反，因此控制盒到右外端 Plug 直接使用 **50 cm 双头反向线**即可一一对应：

| 信号 | Hub J2 脚位 | Plug J2 脚位 | Plug 焊线端 |
| --- | ---: | ---: | --- |
| 暖正 `WLED+` | 4 | 1 | TP4 |
| 暖负 `WLED−` | 3 | 2 | TP3 |
| 冷正 `CLED+` | 2 | 3 | TP2 |
| 冷负 `CLED−` | 1 | 4 | TP1 |

- **Plug 辨认**：元件面朝上、J2 插口朝左时，右侧焊盘由上到下依次为 `TP4 / TP3 / TP2 / TP1`（拼板中两块 Plug 方向相反，分板后请先认清插口朝向）。
- **电气注意**：J2 的 5、6 脚仅为固定脚，不接信号；冷暖两路负端独立返回驱动，切勿并接或短接到 GND / 铝型材。

### 2. 灯板焊接与跨臂连接

从进线端（右外端 Plug）向远端（左外端第 8 块 Bar）依次编号 `#1–#8`。每块 Bar 灯珠面朝上、`WB+` 在上沿、`CB−` 在下沿（奇数位号为 2700 K 暖白，偶数位号为 5000 K 冷白）。

![相邻 Bar 2.0 灯板实拍焊接示例](docs/images/bar-solder.jpg)

| 通道 | 右外端 Plug → Bar #1 | 相邻 Bar（前板右端 → 后板左端） | 末板（Bar #8）回接 |
| --- | --- | --- | --- |
| 暖正直通 `WB+` | TP4 → TP1 | TP4 → TP1（短导线跳接） | `TP4` 接 `TP2` |
| 暖白灯组 | TP3 → TP3 | TP2 → TP3（靠内可直接锡桥/短线） | 同上 |
| 冷白灯组 | TP2 → TP6 | TP7 → TP6（靠内可直接锡桥/短线） | `TP7` 接 `TP8` |
| 冷负直通 `CB−` | TP1 → TP5 | TP8 → TP5（短导线跳接） | 同上 |

- **跨臂连接（Bar #4 → Bar #5）**：Bar #4 右端（`TP4 / TP2 / TP7 / TP8`）焊至右内端 Plug，经 **10 cm 双头同向线**连接到左内端 Plug，再焊至 Bar #5 左端（`TP1 / TP3 / TP6 / TP5`）。焊线前请用万用表核对插上线束后的 4 路通断，确保 `WB+`、暖白串联、冷白串联、`CB−` 一一对应。
- **旧板丝印提示**：早期 Bar 2.0 右端 `TP2` 可能误印为 `W−`（见上方实拍图），其实际为暖白阳极 `W+`，按焊盘位置和网络焊接即可。
- **焊后必检**：逐条核对通断且确认无连锡、无对铝型材短路，所有灯珠极性一致后再通电。

---

## 三、固件编译与烧录教程

固件面向 ESP32-C3-FH4（4 MB Flash，双 1700 KiB OTA 分区 + 自动回滚保护）。普通制作直接用预编译固件即可；如需自行修改源码，再使用 ESP-IDF 6.1 编译（详见 [firmware/README.md](firmware/README.md)）。

> **安全准备**：首次 USB 烧录前务必**断电、确认 C34 放电至接近 0 V 并断开灯板**。因实装 R4 已焊、R3 未焊，USB-C 默认直连 ESP32-C3 USB Serial/JTAG。若无法自动进入下载模式，请**按住 SW1（BOOT）再插电**（切勿同时将拨轮拨向 USB-C），烧录完成后松开 SW1 并重新上电。

### 1. 免编译直接烧录（推荐）

从 [GitHub Releases](https://github.com/lz00qs/xuanhui/releases/latest) 下载 `*-factory.bin`，任选以下方式写入。已发布的 v1.0.0 制作包使用历史文件名 `xuanhui-v1.0.0-firmware-8s-factory.bin`，固件位于 `03-firmware-8s/`。

- **浏览器一键烧录（最简单，免装软件）**：
  1. 用 Chrome / Edge 打开乐鑫官方网页烧录工具 [ESP Tool JS](https://espressif.github.io/esptool-js/)；
  2. 用数据线连接 Hub，点击 **Connect** 选择对应的 `USB JTAG/serial debug unit` 串口（波特率选 `460800` 或 `115200`）；
  3. **Flash Address** 填 `0x0`，选择下载的 `*-factory.bin`，点击 **Program** 等待完成并重新上电。
- **esptool 命令行直刷**：
  ```sh
  esptool.py --chip esp32c3 --port <串口> --baud 460800 \
    write_flash --flash_mode dio --flash_freq 80m --flash_size 4MB \
    0x0 xuanhui-v1.0.0-firmware-8s-factory.bin
  ```

### 2. 自行编译与 USB 烧录（ESP-IDF 6.1）

在仓库根目录执行。请将串口路径替换为本机实际端口。

```sh
cd firmware
source "$HOME/.espressif/tools/activate_idf_v6.1.sh"

# 编译固件（支持多台灯具共存、BLE 控灯、网页功率配置与 HomeKit）
idf.py build

# 首次 USB 完整烧录（含 bootloader、分区表与 ota_data）并查看串口日志
idf.py -p /dev/cu.usbmodemXXXX flash
idf.py -p /dev/cu.usbmodemXXXX monitor --no-reset
```

烧录后串口应输出 `xh_board: EN=0, warm=0, cool=0, PWM=2000 Hz`。

### 3. 后续升级（浏览器、命令行或蓝牙 OTA）

当前默认固件的网页、App 和命令行共用 `.xhota` 签名包。自行编译时使用 `firmware/build/ota/` 中的 `xuanhui-hub-v<版本>.xhota`，并备份[本机签名密钥](firmware/README.md#签名和传输)。选择与灯具内置公钥及板型匹配的包。勿上传 `*-factory.bin` 或带 `-dev-no-pd` 后缀的空载开发板固件。

- **网页**　登录「设备管理 → 固件更新」，选择签名包，点「安装并重启」。保持供电，等待页面确认新固件启动。
- **[蓝牙 OTA](docs/user-guide.md#蓝牙固件升级)**　已绑定的手机或电脑可用 [App](app/README.md) 直接升级，无需路由器。升级前停止配对并断开其他蓝牙客户端。灯亮时，确认安装后自动关灯。
- **[macOS 命令行](firmware/README.md#局域网-ota-与命令行)**　在 `firmware/` 目录首次执行 `./ota.py --setup <设备IP>`，将管理密码保存到钥匙串。后续执行 `./ota.py` 即可编译、上传并核验重启。
- **旧版迁移**　旧固件仅接受原始镜像时，可通过旧版网页上传对应的应用 `.bin`，或通过命令行显式使用 `./ota.py --legacy-bin`，也可用 USB 更新。若旧地址为 `xuanhui-hub.local`，请通过灯具的局域网 IP 打开网页，便于主机名改变后核验重启。新版固件仅在[开发者模式](docs/user-guide.md#开发者模式)开启时接受未签名应用。
- **升级保护与恢复**　写入前固件检查输出已关闭。新镜像首次启动通过板级输出、NVS、灯控、HTTP 和蓝牙服务自检后才标记有效。自检失败会自动回滚。连不上路由器时可用 SW1 开启[维护热点](docs/user-guide.md#6-离线维护热点与恢复出厂)换网，断网不会自动开放热点。

---

## 四、结构打印与组装教程

### 爆炸组装总览

![玄晖双 400 mm 整灯与 Hub 控制盒爆炸组装图](docs/images/xuanhui-exploded.svg)

### 1. 打印 3D 结构件

- **170° 桥架**（[mechanical/bridge-170/](mechanical/bridge-170/README.md)）：先打印单孔试装件确认定位筋入槽，再打印完整桥架。保持 3MF 原有侧放姿态（水滴孔尖端朝上），**关闭支撑**，推荐 PETG、0.20 mm 层高、5 道墙、30% 填充。
- **Hub 控制板外壳**（[mechanical/hub-enclosure/](mechanical/hub-enclosure/README.md)）：整灯推荐 **`lid-posts`（上盖螺柱）**方案，上下盖外表面贴热床、**关闭支撑**，推荐使用透明 PETG（0.20 mm 层高、4 道墙、0.05 mm 象脚补偿），让 D2 传感器与通风槽清晰透光。

| 170° 桥架与螺丝装配 | 控制盒正面（通风槽 / SW1 孔） | 控制盒背面（双 20×20 散热片 / SW2 拨轮） |
| --- | --- | --- |
| ![170° 桥架装配示意](mechanical/bridge-170/xuanhui-bridge-170.png) | ![Hub 控制盒正面实拍](docs/images/hub-front.jpg) | ![Hub 控制盒背面实拍](docs/images/hub-back.jpg) |

### 2. 组装灯头与控制盒

1. **灯板入槽与绝缘**：清除两段 400 mm 2611 铝型材内毛刺；用导热双面胶或电绝缘导热垫将焊好的左右两段灯条（各 4 块 Bar + 对应 Plug）贴入型材内底面，装入后复测四条线路对铝型材完全绝缘；卡入扩散罩，装好 3 个出线堵头（两中央端 + 右外端）与 1 个实心堵头（左外端），每个堵头用 **2 颗 M2×14 螺丝**（共 8 颗）锁入型材端面螺孔固定。
2. **锁紧 170° 桥架**：每段型材顶槽先滑入 2 颗 M6 方螺母（**右臂再多预装 1 颗**用于 L 形角码），装上 170° 桥架与 4 颗 M6×6 CM 扁平头螺丝（不加垫圈），量准两段型材内端顶面间距为 **100 mm** 后交替锁紧。插上穿好橙色编织套管的 **10 cm 同向跨接线**。
3. **组装 Hub 控制盒**：
   - 断电确认 C34 放电至接近 0 V，将 Hub 元件面朝上放进 `lid-posts` 底盖支座，对齐 USB-C 与 PH2.0 开口后合上上盖。
   - 从底面四角沉孔拧入 **4 颗 M2×8 螺钉**对角手拧至贴合（保留约 0.2 mm 接缝），拨动 SW2 确认顺畅回弹。
   - 在底盖 `40.6 × 20.6 mm` 开窗处紧贴板背铺好**电绝缘导热垫**（散热片距板背 `TP1 / TP2` 仅约 0.55 mm，严禁直接接触金属），再将 **2 片 20 × 20 × 10 mm 铝散热片**鳍片朝外独立粘接固定。

---

## 五、桌面安装与首次点灯

![桥架、跨接线、L 形角码与 NB-35 支架末端装配图](mechanical/lamp-400/xuanhui-bracket-l65.png)

### 1. 支架挂装与连线

1. 将 NB-35 桌夹固定在桌沿；在右臂距内端 **80 mm** 处，用预装的 M6 方螺母与 1 颗 M6×6 螺丝固定 32×65 L 形角码（长边向左前方伸出约 50°）。
2. 将 NB-35 末端 1/4″-20 螺柱穿过角码立边并用 1/4″-20 不锈钢螺母锁紧。
3. 将控制盒通过背胶/扎带固定在支架下臂侧，用穿好橙色编织套管的 **50 cm 双头反向线**连接右外端 Plug 与控制盒 Hub J2。

### 2. 首次配网与功率配置

1. **[首次配网](docs/user-guide.md#1-首次配网)**　上电先等 3 秒，再按住 SW1 **3–5 秒**并松开。主灯开始呼吸，进入 **180 秒**配对窗口。短按 SW1 可提前退出。仅在窗口内开放热点。
   - 尚无管理员且没有蓝牙绑定时，连接开放热点 `XuanHui-XXXX` 后访问 `http://192.168.4.1`，设置 2.4 GHz Wi-Fi 与管理密码。入网后打开配网页给出的 `xuanhui-hub-xxxx.local` 地址或局域网 IP。已有管理员或蓝牙绑定时改用 WPA2 [维护热点](docs/user-guide.md#6-离线维护热点与恢复出厂)。
   - 也可先[配对蓝牙](docs/user-guide.md#蓝牙控灯)。在 App 点选灯具，看到主灯三闪并核对请求后，按 SW2 中键同意，朝 Type-C 口拨动可拒绝。首次绑定后若还没有管理员，请先通过已绑定的 App 设置管理密码。
2. **功率配置（首次必做）**　未设功率时只允许提示灯效，按满亮 36 W 保守计算预算，提示亮度上限 10%。常规开灯仍被禁止。接入支持 12 / 15 / 20 V 固定档（≤ 3 A）的 PD 电源与功率计，登录后打开 **「功率与亮度」**。网页入口在「设备管理」，[手机 App](app/README.md) 在「设备」，桌面端在「设备设置」。
   - 按默认 `R13 = R18 = 0.2 Ω` 实测满亮约 **24 W**（调整 `Rcs` 可做到 **36 W**）；
   - 先测联网关灯待机功率（约 0.5–1.0 W），暂填偏保守的满亮上限并将亮度范围设为 `1%–10%` 试亮核对冷暖方向与温升；
   - 正常后放开至 100% 测得纯暖/混光/纯冷的最大入口功率并保存正式值（建议向上取整至 0.1 W）。
3. **日常操控与智能家居**　短按拨轮中键开关灯、长按中键交替调色温、左右拨调亮度、亮灯时短按 SW1 急停关灯。在网页控制台或 App 的 **「智能家居」** 中可查看 8 位配对码用于 **Home Assistant**（HomeKit Device 集成）本地配对（HomeKit 仅作 HA 配对用途，正式使用 Apple 家庭需 Apple IoT 证书）。完整操作见[玄晖使用指南](docs/user-guide.md)。

---

## GitHub Actions 构建与检查

在 [Actions → Build](https://github.com/lz00qs/xuanhui/actions/workflows/build.yml) 点 **Run workflow**，选择分支，勾选一个或多个目标。默认全选，各目标独立构建。完成后在该次运行的 **Artifacts** 下载。手动构建不会创建标签或 Release。

| 选项 | 产物 | 使用范围 |
| --- | --- | --- |
| `android` | Android 通用 APK | Release 构建沿用工程的调试签名。不同运行的签名可能不同，无法直接覆盖安装 |
| `macos` | 同时支持 Apple 芯片和 Intel 的 DMG | 打开镜像，将 `XuanHui.app` 拖入 `Applications`。应用使用临时签名，镜像未签名、未公证 |
| `esp32c3` | 默认灯具固件 ZIP，含 USB 完整镜像 `*-factory.bin`、应用 `.bin`、签名包 `.xhota` 和 `SHA256SUMS` | 每次构建使用独立的临时开发密钥，签名包仅匹配同次构建的固件。需要持续 OTA 时请[固定公钥并离线签包](firmware/README.md#签名和传输) |

若 macOS 因运行器不足而被取消，可在本次运行页面选择 **Re-run failed jobs**。首次重跑改用 Intel 运行器，已成功的其他平台无需重编。

也可在仓库根目录用 `gh` 触发。将不需要的目标设为 `false`，至少保留一项。

```sh
gh workflow run build.yml --ref main -f android=true -f macos=true -f esp32c3=true
```

分支推送和拉取请求按目录自动检查。改动 `app/` 触发 [App CI](https://github.com/lz00qs/xuanhui/actions/workflows/app-ci.yml)，改动 `firmware/` 触发 [Firmware CI](https://github.com/lz00qs/xuanhui/actions/workflows/firmware-ci.yml)。同时改动两个目录时两项都运行。自动检查不生成安装包或可烧录固件。

## 安全须知

- **3 A 输入红线**：USB-C 整机输入上限为 **3 A**，切勿接入超规格灯串或绕过固件功率限亮保护。
- **母线残压**：即使升压关闭，VBUS 仍可通过 `L4 → D4 → C34` 到达母线与灯板端子；接拔灯板、焊接或移动探头前务必完全断电并确认 C34 放电至接近 0 V（详见[硬件架构与电气规格](docs/hardware-guide.md#板级调试安全须知)）。

## 目录结构与延伸文档

| 路径 | 内容说明 |
| --- | --- |
| [hardware/](hardware/README.md) | 4 套 KiCad 工程（Hub / Bar / Plug / 拼板）、生产文件、[采购 BOM](hardware/xuanhui-bom.xlsx) 与 [料号选型表](hardware/parts.csv) |
| [mechanical/](mechanical/README.md) | [双 400 mm 整灯总装](mechanical/lamp-400/README.md)、[170° 桥架](mechanical/bridge-170/README.md)、[Hub 控制板外壳](mechanical/hub-enclosure/README.md)与 [NB-35 参考模型](mechanical/nb-35/README.md) |
| [firmware/](firmware/README.md) | ESP32-C3 固件源码、离线中文 Web 控制台、HomeKit 补丁、局域网与蓝牙 OTA 签名工具、[测试套件说明](firmware/tests/README.md) |
| [app/](app/README.md) | Flutter 控制台，支持 Android、iOS、macOS 菜单栏和 Windows 托盘，提供 BLE 与 LAN 控灯、自动切换、设备管理和固件升级 |
| [docs/user-guide.md](docs/user-guide.md) | 详细使用手册：首次配网、功率配置、拨轮操作、Web 控制台、HomeKit 接入与 SW1 恢复出厂 |
| [docs/hardware-guide.md](docs/hardware-guide.md) | 硬件系统链路、引脚与实装约束、USB PD 选档策略、2 kHz 错相调光/PDM 规格与器件手册 |
| [docs/http-api.md](docs/http-api.md) | 局域网 HTTP API 接口契约、字段说明与客户端集成建议 |
| [scripts/](scripts/export-production.py) | KiCad 生产文件导出与一致性校验脚本 |

## 致谢与参考

本项目在设计过程中参考了开源项目 [AXinsLab/desktop_smart_lamp](https://github.com/AXinsLab/desktop_smart_lamp)，特此致谢。

## 开源协议

本项目基于 [BSD-3-Clause](LICENSE) 协议开源。固件中使用的第三方组件（Espressif ESP HomeKit SDK 与 `qrcode-generator`）遵循其各自原有许可协议，详见 [firmware/homekit/third-party.md](firmware/homekit/third-party.md)。
