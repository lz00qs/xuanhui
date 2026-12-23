# 混光、Gamma 与软开关测试

验证 `main/light.c` 与 `main/power-control.c` 的感知亮度插值、Gamma 2.2、倒色温分光、软开关渐变与中断衔接。调光规格见[硬件指南](../../../docs/hardware-guide.md#调光与驱动规格)。

## 主机回归

在 `firmware/` 目录执行：

```sh
sh tests/light/run.sh
SANITIZE=1 sh tests/light/run.sh
```

覆盖 1%–100% 单调性、2700–5000 K 端点单色与混光分配、低亮最小脉宽校正、开灯 350 ms / 关灯 300 ms / 调节 180 ms 渐变、快速反向衔接、降档限载与故障关断。

实板带载波形检查请使用单次带载固件并按[单次带载台架测试](../load/README.md)中的 `mix`、`sweep`、`reverse` 模式执行。
