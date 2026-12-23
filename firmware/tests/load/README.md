# 单次带载台架测试

面向受控 8 串灯板样板的限时带载试验工具（通过 `-DXH_LOAD_BENCH=ON` 构建，普通保护版和 8 串样板固件不含 `/api/bench`）。硬件接线与母线安全规范见[硬件指南](../../../docs/hardware-guide.md#板级调试安全须知)。

**本版不能测满亮功率。** 两路合计占空比最高为 819/8192。可检查升压、冷暖接线、低占空比发光和急停，完整功率标定见[8 串样板首次点灯](../../../docs/calibration.md)。

## 主机回归与构建

在 `firmware/` 目录执行：

```sh
sh tests/load/run.sh
SANITIZE=1 sh tests/load/run.sh
idf.py -B build-load -DXH_LOAD_BENCH=ON build
```

## 实机操作步骤

以下命令在 `firmware/` 目录执行，需先[绑定 OTA 设备](../../../docs/ota-and-recovery.md)。[测试版准入逻辑](../../main/bench.c)限定 CH224Q 地址为 `0x22`，前四个 PDO 依次为 5、9、15、20 V 且均为 3 A，其后只允许非固定 PDO。必须请求第 4 档并回读 3000 mA。请用仪表另行核对实际供电，电源不匹配时不要改写读数或跳过检查。

1. **断电接线与安全检查**：拔掉全部电源并确认 C34 正端对 GND 接近 0 V 后再接灯板或仪表；示波器地夹仅接板上 GND。上电不按键时灯应全暗、EN 低、C34 接近 VBUS（约 20 V）。C34 达 38 V 或出现异响、异常发热立即断电。
2. **部署并核对空闲状态**：
   ```sh
   ./ota.py --check
   ./ota.py --load-bench
   python3 -B tests/load/bench.py check --samples 5
   ```
3. **逐项准备与触发**　把本次 `check` 返回的 `boot` 赋给 shell 变量 `BOOT`，把万用表在 EN 低时测得的 C34 毫伏整数赋给 `C34_MV`。实测不在 19000–21000 mV 内时停止。每次准备前重新测量，重启后还须重新获取 `boot`。
   ```sh
   python3 -B tests/load/bench.py boost --boot "$BOOT" --standby-mv "$C34_MV"
   python3 -B tests/load/bench.py status
   ```
   确认 `state=armed` 后在 2 分钟内短按拨轮中键触发。常规项目运行中按任意键急停。`local` 模式用拨轮控灯、SW1 急停。`hints` 仅在确认 `reset_inhibited=true` 后按住 SW1 演练，拨轮急停。每项结束后读取 `status`，核对结果、EN 和双路计数。等待 C34 回到待机电压且冷却满 5 秒，再将命令中的 `boost` 替换为下一项模式。

| 模式 | 前置要求 | 行为说明（合计占空比硬上限 819/8192） |
| --- | --- | --- |
| `boost` | 无 | 仅释放 EN 约 5 秒，两路 PWM 为 0 |
| `cool2` / `warm2` | 同次启动已完成 `boost` | 单路 163/8192（约 2%）短亮 1 秒 |
| `cool10` / `warm10` | 已完成同色 `2%` | 单路 819/8192（约 10%）点亮 5 秒 |
| `mix` | 已完成 `boost` | 25% 感知亮度、4000 K 混光渐亮/保持/渐暗（峰值 699/8192） |
| `sweep` / `reverse` | 已完成 `mix` | 2700→4000→5000 K 扫色 / 渐暗中途两次反向 |
| `local` | 已完成 `boost` | 用拨轮本地控灯，最长 5 秒（SW1 急停） |
| `hints` | 已完成 `boost` | 非破坏性 SW1 闪灯提示演练（锁定 `reset_inhibited=true` 禁止真实清配置） |

4. **试验结束清理**　如需取消待触发窗口，运行 `python3 -B tests/load/bench.py stop`。全部结束后断电，确认 C34 对 GND 接近 0 V 后拆下灯板。刷回 8 串样板固件，核对保存的灯具功率和亮度上限后再按[标定流程](../../../docs/calibration.md)接回。
