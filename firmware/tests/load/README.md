# 单次带载台架测试

面向受控 8 串灯板样板的限时带载试验工具（通过 `-DXH_LOAD_BENCH=ON` 构建，普通版与 SW2 样板版不含 `/api/bench`）。硬件接线与母线安全规范见[硬件指南](../../../docs/hardware-guide.md#板级调试安全须知)。

## 主机回归与构建

在 `firmware/` 目录执行：

```sh
sh tests/load/run.sh
SANITIZE=1 sh tests/load/run.sh
idf.py -B build-load -DXH_LOAD_BENCH=ON build
```

## 实机操作步骤

1. **断电接线与安全检查**：拔掉全部电源并确认 C34 正端对 GND 接近 0 V 后再接灯板或仪表；示波器地夹仅接板上 GND。上电不按键时灯应全暗、EN 低、C34 接近 VBUS（约 20 V）。C34 达 38 V 或出现异响、异常发热立即断电。
2. **部署并核对空闲状态**：
   ```sh
   ./ota.py --check
   ./ota.py --load-bench
   python3 -B tests/load/bench.py check --samples 5
   ```
3. **逐项准备与触发**：记录本次 `check` 返回的 `boot` 与万用表实测 C34 毫伏值 `C34_MV`（重启后须重新获取）：
   ```sh
   python3 -B tests/load/bench.py boost --boot "$BOOT" --standby-mv "$C34_MV"
   python3 -B tests/load/bench.py status
   ```
   确认 `state=armed` 后在 2 分钟内现场触发；运行中按任意键急停（`local` 模式由 SW1 急停，`hints` 演练由 SW2 急停）。每项结束后等待 C34 回到待机电压至少 5 秒再准备下一项。

| 模式 | 前置要求 | 行为说明（合计占空比硬上限 819/8192） |
| --- | --- | --- |
| `boost` | 无 | 仅释放 EN 约 5 秒，两路 PWM 为 0 |
| `cool2` / `warm2` | 同次启动已完成 `boost` | 单路 163/8192（约 2%）短亮 1 秒 |
| `cool10` / `warm10` | 已完成同色 `2%` | 单路 819/8192（约 10%）点亮 5 秒 |
| `mix` | 已完成 `boost` | 25% 感知亮度、4000 K 混光渐亮/保持/渐暗（峰值 699/8192） |
| `sweep` / `reverse` | 已完成 `mix` | 2700→4000→5000 K 扫色 / 渐暗中途两次反向 |
| `local` | 已完成 `boost` | 最多 5 秒接受 SW2 本地控灯手势（SW1 急停） |
| `hints` | 已完成 `boost` | 非破坏性 SW1 闪灯提示演练（锁定 `reset_inhibited=true` 禁止真实清配置） |

4. **试验结束清理**：如需取消待触发窗口，运行 `python3 -B tests/load/bench.py stop`。全部结束后断电拆下灯板，再刷回正式固件。
