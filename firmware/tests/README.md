# 玄晖固件测试套件

本目录包含固件的**主机离线回归测试**与**实机验收脚本**。所有命令默认在 `firmware/` 目录下执行。

## 一、主机离线回归

先依次构建普通保护版（`build`）、单次带载版（`build-load`）与 8 串样板（`build-8s`），以准备好 `managed_components/` 中的 cJSON 与已打补丁的 HomeKit SDK。无头浏览器测试需 Node.js 22.4+ 及 Chrome / Chromium（可用 `CHROME_BIN` 指定路径）。

```sh
# 1. C 单元测试（支持在命令前加 SANITIZE=1 启用 ASan / UBSan）
(set -e
for suite in tests/*/run.sh tests/wheel/run-sample.sh; do
    sh "$suite"
done
)

# 2. Web 前端逻辑与无头浏览器测试（支持 --mobile-only / --desktop-only / --skip-ota）
node --test tests/web/*.test.mjs
node tests/web/browser.mjs

# 3. OTA 镜像头与版本包一致性测试
python3 -B tests/ota/test-image.py build/xuanhui-hub.bin build-load/xuanhui-hub.bin build-8s/xuanhui-hub.bin
```

### 测试模块一览

| 目录 | 主机命令 | ASan/UBSan | 覆盖内容 |
| --- | --- | :---: | --- |
| `board/` | `sh tests/board/run.sh` | — | GPIO/LEDC 安全初值、GPIO6 开漏约束、占空比越界拒绝、BOOT/拨轮映射与去抖 |
| `pd/` | `sh tests/pd/run.sh` | — | CH224Q 能力帧与 CRC-32 解析、3 A / ≥ 30 W 选档策略、证据等级与 I²C 退避恢复 |
| `power/` | `sh tests/power/run.sh` | 支持 | 功率预算、10 万组浮点对照、同比限亮、错相防重叠、降档即时压低与滞回恢复 |
| `light/` | `sh tests/light/run.sh` | 支持 | Gamma 2.2、倒色温分光、低亮最小脉宽、软开关渐变与快速反向衔接 |
| `wheel/` | `sh tests/wheel/run.sh` 及 `run-sample.sh` | 支持 | 拨轮短按/长按/连续步进状态机；8 串样板 16 周期低亮 PDM 与全色温遍历 |
| `settings/` | `sh tests/settings/run.sh` | 支持 | NVS 压缩记录与 CRC、延迟合并写入、SW1 8–13 s 恢复出厂窗口及 34 处掉电注入 |
| `load/` | `sh tests/load/run.sh` | 支持 | 单次带载台架准入、急停与占空比硬上限（819/8192）状态机 |
| `api/` | `sh tests/api/run.sh` | 支持 | JSON 严格解析、会话鉴权、部分更新合并与 8 串网页开灯互斥逻辑 |
| `web/` | `node --test tests/web/*.test.mjs` & `browser.mjs` | — | 前端状态合并、双语切换、配网/换网、供电详情、HomeKit 设置与 OTA 提示 |
| `ota/` | `python3 -B tests/ota/test-image.py <bins...>` | — | 原始镜像与 `ota/*.bin` 一致性，及错误芯片/工程/版本/截断/校验失败用例 |
| `homekit/` | `sh tests/homekit/run.sh` | 支持 | Lightbulb 特征与 mired ↔ K 换算、NVS 命名空间隔离、改名保配对与故障注入 |

---

## 二、实机验收指南

多数实机脚本依赖先在 `firmware/` 目录通过 `./ota.py --setup <设备IP>` 绑定目标设备（见[烧录与 OTA](../../docs/ota-and-recovery.md)）。调用登录接口的脚本会替换浏览器现有的管理会话。

### 板级驱动测试

断开灯板且确认 C34 放电至接近 0 V 后，用 10× 探头（地夹仅接板上 `GND`）复核冷启动、软/硬复位、按住 SW1 上电下载及运行期按键：

- 串口应打印 `xh_board: EN=0, warm=0, cool=0, PWM=2000 Hz`，两路 DIM 全程无异常高脉冲。

### 常用实机脚本速查

| 脚本与命令 | 适用固件 | 用途 |
| --- | --- | --- |
| `python3 -B tests/pd/read.py 3` | 任意 | 连续读取 `GET /api/pd` 快照（例如每秒 1 次共 3 次）；核对实际 RDO 电流需配合被动 PD 分析仪 |
| `python3 -B tests/power/verify.py 12` | 普通保护版（空载） | 连续读取 12 次快照，核对自检通过、`state=idle`、EN 低且输出与预算均为 0 |
| `python3 -B tests/api/verify.py read\|contract\|reconnect` | 单次带载版（空闲） | 分别验证身份/注销、HTTP 错误码与写入契约、错误 Wi-Fi 换网回退 |
| `python3 -B tests/web/device.py assets\|weak\|ranges\|switch\|lit\|limited` | 8 串样板 | 逐字节比对离线资源，或分工况验证 5 V 维护、亮度边界、开关、限亮（`switch` 需加 `--lamp-connected` 并现场看护） |
| `python3 -B tests/web/browser-device.py` | 8 串样板 | 使用 Playwright + Chromium 真机测试登录与首页（加 `--install <bin>` 测试网页 OTA） |
| `python3 -B tests/ota/verify.py contract\|lit-interrupt\|no-lamp\|rollback <bin>` | 8 串样板 | 验证坏包拒绝、带灯中断恢复、无灯完整升级或自检失败自动回滚（`rollback` 需专用失败镜像） |

### 单次带载台架测试

`-DXH_LOAD_BENCH=ON` 构建的 `build-load` 固件提供 `/api/bench` 限时试验接口（两路合计占空比硬上限 **819/8192**，仅用于低占空比排查升压、极性与急停，不能用于测满亮功率）。

- **供电准入要求**：CH224Q 地址 `0x22`，前 4 个固定 PDO 依次为 5 / 9 / 15 / 20 V（均为 3 A），请求第 4 档且回读 3000 mA。
- **执行流程**：
  1. 断电放电后接灯板与万用表，确认 C34 空闲电压在 19000–21000 mV 之间（C34 达 38 V 或异常发热立即断电）。
  2. 部署并核对空闲状态，记下返回的 `boot` 与实测 `C34_MV`：
     ```sh
     ./ota.py --load-bench
     python3 -B tests/load/bench.py check --samples 5
     ```
  3. 按顺序准备并触发（`state=armed` 后 2 分钟内短按拨轮中键启动，运行中按任意键急停，可用 `bench.py stop` 取消）：
     ```sh
     python3 -B tests/load/bench.py boost --boot "$BOOT" --standby-mv "$C34_MV"
     python3 -B tests/load/bench.py status
     ```
  4. 可用模式：`boost`（仅释放 EN 5 s）→ `cool2` / `warm2`（2% 亮 1 s）→ `cool10` / `warm10`（10% 亮 5 s）→ `mix`（25% 混光渐变）→ `sweep` / `reverse`（扫色与反向）→ `local`（拨轮控灯 5 s，SW1 急停）→ `hints`（非破坏性 SW1 闪灯演练，`reset_inhibited=true` 不清除配置）。
  5. 全部结束后断电放电拆下灯板，刷回 8 串样板固件。

### HomeKit 实机发现与配对测试

先在本地准备 `aiohomekit` 虚拟环境：

```sh
python3 -m venv /tmp/xh-hk-venv
/tmp/xh-hk-venv/bin/pip install aiohomekit==4.0.1
controller=/tmp/xh-hk-venv/bin/python
```

- **只读发现核对（适用于已配对设备）**：
  ```sh
  python3 -Bu tests/homekit/device.py --controller-python "$controller" --discover --expect-language zh
  # 在控制台将配件名切换为 XuanHui 并重启后：
  python3 -Bu tests/homekit/device.py --controller-python "$controller" --discover --expect-language en
  ```
- **临时配对测试（仅限未正式绑定的测试样板）**：
  ```sh
  python3 -Bu tests/homekit/device.py --controller-python "$controller" --pair --toggle --hold 120
  ```
  可附加 `--light`（需现场看护且最低亮度 ≤ 10%）或 `--ota --reconnect --unpair`（会重启并解除配对，勿用于正式配对设备）。

### 恢复出厂核查

- **非破坏演练**：使用单次带载版的 `hints` 模式确认 SW1 按满 5 s 单闪、8 s 双闪提示。
- **真实清配置**：记录原有功率并在原平台移除 HomeKit 配件后，正常运行时按住 SW1 8–13 s 后松开，确认旧凭据失效并重新广播 `XuanHui-XXXX`。
