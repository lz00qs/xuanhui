# 阶段 9 · 设备网页和验收

[手机灯控稿](https://www.figma.com/design/nzkECTQTH3OIPZijbMHmBt/aureveil-light-hub-web?node-id=57-453) · [桌面灯控稿](https://www.figma.com/design/nzkECTQTH3OIPZijbMHmBt/aureveil-light-hub-web?node-id=57-3538) · [设备管理](https://www.figma.com/design/nzkECTQTH3OIPZijbMHmBt/aureveil-light-hub-web?node-id=58-1803)

## 交互与接口

| 页面 | 接口与行为 |
| --- | --- |
| 登录和初次配网 | 先查 `/api/status`。未配置时走 `/api/scan`、`/api/setup`。已配置时使用 `/api/login`，登录后进入灯光控制，401 回到登录页。 |
| 灯光控制 | [GET / POST /api/light](../api/README.md) 共用 SW2 目标。圆弧支持触控、鼠标和键盘，亮度 1–100%，色温 2700–5000 K。关灯时仅调预设。样板的 `local_start` 要求短按 SW2 中键开灯，页面只提供关灯操作。 |
| 供电详情 | 显示 `power.protocol`、`requested_mv`、`available_ma` 和固件返回的 `input_budget_mw`。供电不满足、故障、配置缺失和连接中断会提示原因。 |
| 设备管理 | `/api/status` 提供网络、运行固件和样板的 `lamp_power`。换灯时在「灯具功率」填写整机输入，`/api/lamp-power` 使用整数 mW。保留维护热点密码显隐、换网和退出登录。 |
| 固件更新 | [POST /api/ota](../ota/README.md) 上传应用镜像。重启后检查新 boot、目标槽、镜像标识和 valid。浏览器刷新时可恢复检查。 |

[light-state.js](../../main/web/light-state.js) 让读写串行。在拖动期间通常每 120 ms 最多发一批，逐字段保留最新编辑，松手和离页时尽快提交。空闲时每秒同步一次，渐变或等待执行时每 240 ms 同步。超时后丢弃未确认的写入并重新读取，避免重连后再次开关灯。离开调光与供电页时停止轮询。

[light.js](../../main/web/light.js) 按实时亮度、色温和预算绘制圆弧。样板按 [light.c](../../main/light.c) 的 Gamma 曲线和 [sw2_sample.h](../../main/sw2_sample.h) 的起始计数，从 PWM 上限反推等效亮度上限。若以后修改曲线，应同步更新反算与测试。瓦数和等效亮度均为估算，不能用于判断实测 VBUS、照度或实际色温。示例中满亮 36 W、待机 1 W、15 V × 2 A 对应 27 W 预算，目标 100% 时预计上限约 84%。9 V × 3 A 在此 8 串样板上仅允许维护。

## 可重复验证

在固件目录运行。浏览器测试需要支持内置 WebSocket 的 Node.js 和本机 Chrome 或 Chromium，可用 `CHROME_BIN` 指定程序路径。脚本只连接本机回环地址，不读取绑定或钥匙串。

```sh
node --test tests/web/light-state.test.mjs
node tests/web/browser.mjs
for suite in board api light load pd power settings sw2; do sh "tests/$suite/run.sh" || exit 1; done
sh tests/sw2/run_sample.sh
source "$HOME/.espressif/tools/activate_idf_v6.1.sh"
idf.py build
idf.py -B build-load -DHUB_LOAD_BENCH=ON build
idf.py -B build-sw2 -DHUB_SW2_SAMPLE=ON build
```

本次 6 组状态测试、27 项浏览器检查及上述 9 组主机回归全部通过。浏览器测试在临时目录保留 `report.json` 和 49 张截图。手机 390 × 844、桌面 1440 × 900 的 `mobile-home.png` 和 `desktop-home.png` 均模拟 53%、3286 K。另测 320 像素窄屏，已修复画布超出视口。模拟延迟时 39 次连续输入合并为 2 次写入，最多 1 次在途，最终为 92%。同时覆盖预设、模拟按键、供电限制、断线、重新登录、未配置功率、首次配网、换网、OTA 成功、失败和回退。

对照 Figma，手机和桌面正常亮灯卡片分别为 358 × 594、480 × 610。使用本地可用字体，字重和换行会随平台变化。色温和亮度均可连续拖动。切档时保留灯控卡片显示等待提示，确保仍可取消点亮意图。资源由 [pack_web.py](../../main/pack_web.py) 压缩，不加载外网字体或脚本。本次逐项解压比对 HTML、CSS、3 份 JS 和图标包，全部与源文件一致，共 21,475 字节。

| 本次构建 | 应用字节数 | 单槽剩余字节 |
| --- | ---: | ---: |
| 普通版 | 1,050,080 | 690,720 |
| 单次带载版 | 1,055,712 | 685,088 |
| SW2 样板 sw2-8s-1.11 | 1,058,240 | 682,560 |

## 样板记录与待测项

- 灯板断开。样板已获得原 DHCP 地址，Mac 与手机均未能打开网页。首次 OTA 在状态查询阶段超时，未上传。经确认改用 USB，仅写入备用 `ota_0` 及对应的启动记录。保留 `ota_1` 的 `sw2-8s-1.10`、原启动记录、引导程序、分区表和 NVS。新槽序号 47，状态 VALID，启动日志版本 `sw2-8s-1.11`，ELF 标识前缀 `bb44736b9c9f`。整份应用镜像回读与构建产物逐字节一致。
- Mac USB-C 供电下用 USB-JTAG 抽读灯控快照。请求 5 V，可用电流 3 A，预算 0，目标关灯，反馈有效，EN 低，暖冷计数均为 0。存储偏好有效，读到 100%、3286 K，灯具功率 36 W、待机 1 W，本次启动偏好写入计数为 0。升级前无法通过接口读取偏好，未做前后逐项对比。调试器连接时遇到复位及暂停，退出后已硬复位，串口确认重新接入 Wi-Fi 并获取 IP。
- 网络恢复后先运行 `./ota.py --check`。保持灯板断开，核对网页登录、弱电维护状态、管理入口和设置回显。完整 OTA 会覆盖当前存放旧版的备用槽，可在测试前备份原版镜像。使用「设备管理 → 固件更新」上传匹配的 SW2 应用，检查重启、镜像、分区、偏好和输出。配网和换网的本轮验证使用模拟接口，未重置样板。
- 带载联调须遵照[接线要求](../power/README.md)，断电并确认 C34 放电后接灯板。使用合适的 PD 电源，短按 SW2 中键一次，核对网页同步、调光调温、受限显示及恢复。最后网页关灯，还原原亮度和色温，确认 EN 低、两路 PWM 为零。以上联网与带载步骤尚待实机验证。
