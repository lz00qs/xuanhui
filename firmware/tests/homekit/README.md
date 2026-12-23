# HomeKit 发现与配对测试

验证 8 串 SW2 样板的 HomeKit Lightbulb 特征映射、NVS 命名空间隔离、中英文配件名切换以及 mDNS 发现。用户接入流程见[使用指南](../../../docs/user-guide.md#5-接入-homekit)。

## 主机回归

在 `firmware/` 目录执行（需先构建 `build-sw2` 以准备打过补丁的 HomeKit SDK，否则自动跳过 SDK 配对用例）：

```sh
sh tests/homekit/run.sh
SANITIZE=1 sh tests/homekit/run.sh
```

覆盖 171 档 mired ↔ K 换算、冲突/越界写入拒绝、Identify 临时提示、`xh_homekit` / `xh_hap_main` / `xh_hap_ctrl` 存储隔离、34 处恢复出厂故障注入，以及双语名称切换后保留配对。

## 局域网实机验收

在已绑定 OTA 且启用 HomeKit 的 SW2 样板所在可信局域网内，先准备 `aiohomekit` 虚拟环境：

```sh
python3 -m venv /tmp/xh-hk-venv
/tmp/xh-hk-venv/bin/pip install aiohomekit==4.0.1
controller=/tmp/xh-hk-venv/bin/python
```

### 只读发现核对（适用于已正式配对设备）

```sh
python3 -Bu tests/homekit/device.py --controller-python "$controller" --discover --expect-language zh
# 在控制台切换配件名为 XuanHui 并等重启后：
python3 -Bu tests/homekit/device.py --controller-python "$controller" --discover --expect-language en
```

核对 `_http._tcp`（80）与 `_hap._tcp`（5556）共享主机、型号 `XH-HUB-01`、配件名与实例后缀，以及改名后 `c#` 递增且保留绑定。

### 临时配对测试（仅限未正式绑定的测试样板）

```sh
python3 -Bu tests/homekit/device.py --controller-python "$controller" --pair --toggle --hold 120
```

- 加 `--light` 才会执行短时低亮点灯（需现场看护且最低亮度 ≤10%）。
- 加 `--ota --reconnect --unpair` 会调用 `./ota.py --sw2` 并验证换网回退与解除配对（会重启，勿在正式配对设备上运行）。
