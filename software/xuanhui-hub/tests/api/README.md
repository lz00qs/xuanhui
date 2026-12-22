# 阶段 7 · Wi-Fi 和灯光接口

以下命令在 `software/xuanhui-hub` 执行。首次从旧工程迁移，先按[固件说明](../../README.md)通过 USB 完整烧录。新的 `xuanhui` 命名空间不读取旧网络、登录和灯光配置，需重新配网并恢复灯具设置。

在可信网络连接开放热点 `XuanHui-XXXX`，访问 [192.168.4.1](http://192.168.4.1) 配网。STA 获取 IP 并提交配置后，首次设置热点关闭。可通过 [xuanhui-hub.local](http://xuanhui-hub.local) 或 DHCP 分配的 IP 地址访问。启用 `-DXH_MULTI_DEVICE=ON` 时使用 `xuanhui-hub-xxxx.local`，后缀是 STA MAC 最后两字节的小写十六进制。换网失败保留上次成功的网络并立即安排回连，后续失败按约 5 秒间隔再试。失去 IP 时也重连，续租改变 IP 后更新状态。网络任务不驱动灯光。

## 接口

- `GET /api/light` 需要 `X-XH-Session`。用 `POST /api/login` 获取当前管理会话。新登录替换旧会话，退出、重启或登录满 1 小时失效。所有 POST 均需 `X-XH-Request: 1`。可选请求头 `X-XH-Language: en` 选择英文错误提示和配网状态说明，省略或传 `zh` 使用中文。这个请求头不会改变 HomeKit 配件名。
- `GET /api/status` 无需登录即可核对 `project=xuanhui-hub`、`model=XH-HUB-01` 和带 `.local` 的 `hostname`。其中 `version` 为固件版本，`image` 为应用描述符中的 ELF SHA-256，`boot` 为本次启动标识。已登录的 SW2 样板还返回 `lamp_power` 和 `homekit=true`。HomeKit 状态、名称切换和重新配对见[配件验收](../homekit/README.md)。
- `POST /api/light` 还需有效的 `X-XH-Session`。发送非空 JSON 对象，最多 192 字节，允许 JSON 空白。字段名按下表字面拼写，区分大小写，不使用转义。只接受布尔和十进制正整数字面量，不接受字符串数字、小数、指数、前导零、null、重复或额外字段。任一项无效，整次不写。GET 和 POST 成功均返回 HTTP 200 及相同格式的 JSON。
- 空闲时写入目标后，由独立的灯控任务每约 10 ms 取一次最新合并值。客户端拖动滑杆时建议保持至多一个在途写入，等待期间逐字段保留最新值，松手后发送最后一批。超时后先 GET 核对，避免覆盖他人的新输入。
- 8 串样板自 `sw2-8s-1.14` 起支持登录后发送 `{"on":true}` 开灯、`{"on":false}` 关灯。开始前检查 `power.web_start_ready`。固件会在写入和下一个控制周期复核，若供电或操作条件变化，可能拒绝写入或在释放 EN 前清除目标。HTTP 200 只代表已接收，需结合 `on`、`pending` 和 `output` 确认执行结果。勿自动重试开灯。
- HTTP 400 表示参数或格式错误，401 表示未登录或会话失效，403 表示请求标头错误，409 表示正在试验、更新、恢复出厂或控制器不可写，413 表示灯光请求超长。恢复出厂期间读接口可能返回 503。错误为纯文本，内存不足或连接中断后需重新读状态。

| 字段 | 含义 |
|---|---|
| `on` | 布尔目标。只写亮度或色温会保持当前开关 |
| `brightness` | 1–100 的整数百分比。自 1.15 起，样板对超出用户范围的合法请求返回调整后的值。关灯用 `on=false` |
| `power.min_pct/max_pct` | 样板上允许的亮度目标范围，开关、按键和网页共用。最低目标不限制渐灭或供电保护 |
| `cct_k` | 2700–5000 的整数 K |
| `boot`、`version` | 启动标识和本次启动的目标版本，从 1 开始。按键与接口共用。一次写多字段只增一次，相同目标重复提交不变 |
| `pending`、`output.applied_version` | 控制任务是否尚未采纳最新目标和上次处理的目标版本。已采纳仍可因供电、渐变或试验保护而不亮 |
| `fading`、`output.sample_ms` | 控制周期内是否渐变、开机以来的采样毫秒数。供电和渐变独立更新，同一版本仍需看采样时间。启动标识变化后重新读状态 |
| `output.state/source/fixture` | 控制状态、反馈来源、是否带载测试版。后者空闲时禁灯，准备及执行固定试验时不接受远程目标 |
| `output.en/active/warm_count/cool_count/period` | 该周期发指令前的 EN 与 LEDC 寄存器回读。EN 高且有非零 PWM 才记录 active。计数周期 8192。无反馈或过期时回读为 null。无光度计，`measured_brightness` 为 null |
| `power.protocol/pd_state` | 协议和 CH224Q 证据状态。相同电流多档时可能为 ambiguous，证据不足时为 unproven |
| `power.local_start/web_start_ready` | 样板专用。旧版 `local_start=true` 要求本地开灯。自 1.14 起返回 false，且仅当允许从关灯新启动时 `web_start_ready=true`。关灯不依赖此标志，PD 暂停期间也能取消恢复 |
| `power.requested_position/requested_mv/advertised_mw/available_ma` | 请求的固定档位置、请求电压、对应 PDO 标称能力、0x50 可用电流。都不能作为输入实测值 |
| `power.inferred_mv/nominal_floor_mv` | 推定电压、协议证据支持的标称下界。未知为 null。无板载实测，`measured_vbus_mv/measured_input_ma/measured_input_mw` 一律为 null |
| `power.input_budget_mw/led_budget_mw/estimated_led_mw` | 允许的整机输入和 LED 预算、依据已标定模型对指令的估算。没有模型时估算为 null。SW2 样板的 LED 预算为 null，输入预算无效时也为 null |
| `power.sample_offer_mw/sample_source_ready/pwm_cap_counts` | SW2 样板固定档的标称功率、供电就绪状态和两路 PWM 合计上限 |
| `power.scale_ppm/reason/confidence` | 线性占空比缩放，1000000 为全额。限载原因与预算可信度，见[功率策略](../power/README.md)。无下界时为 no_voltage_floor，未标定时为 uncalibrated。预算为零时不会由接口放行 |

## 样板功率和亮度范围

SW2 样板登录后，`GET /api/status` 的 `lamp_power` 和 `POST /api/lamp-power` 的响应包含 `full_mw`、`idle_mw`、`min_pct`、`max_pct`。例如提交 `{"full_mw":36000,"idle_mw":1000,"min_pct":15,"max_pct":80}`，用 100% 亮度时的功率计算预算，并将调光目标限制在 15%–80%。功率改变或范围改变时，固件先关灯再一起保存。省略两个亮度字段会保留已存范围。只给一个端点、非整数或不满足 `1 ≤ min_pct < max_pct ≤ 100` 的值均返回 HTTP 400，不改变配置。亮度接口仍拒绝 0 和大于 100 的值。

## 可复制示例

先按下节准备 `load-bench-7` 样板并完成 Mac 绑定。例子从钥匙串读取管理密码，避免将密码或令牌写入命令行。HTTP 请求会在局域网明文传输。示例只在已核对的空闲测试版执行，会短暂修改目标，最后还原。

```sh
/usr/bin/python3 -B - <<'PY'
import json, ota
d = json.loads(ota.DEVICE.read_text())
ip = d["ip"]
s = ota.api(ip, "status")
if ota.mac_at(ip) != d["mac"] or s["version"] != "load-bench-7" or not s["valid"]:
    raise SystemExit("请先核对绑定及测试版")
# ota.api 有请求体时自动使用 POST、application/json 和 X-XH-Request: 1
token = ota.api(ip, "login", {"password": ota.keychain(d["mac"], False)}, timeout=15)["token"]
try:
    if ota.api(ip, "pd", token=token)["bench"]["state"] != "idle":
        raise SystemExit("请先结束带载试验")
    state = ota.api(ip, "light", token=token)
    print(state)
    restore = {k: state[k] for k in ("on", "brightness", "cct_k")}
    try:
        print(ota.api(ip, "light", {"on": True, "brightness": 60, "cct_k": 3500}, token))
        print(ota.api(ip, "light", {"brightness": 52}, token))
        try:
            ota.api(ip, "light", {"on": False, "brightness": 101}, token)
        except RuntimeError as error:
            print(error)  # HTTP 400，整次写入拒绝
        print(ota.api(ip, "light", token=token))
    finally:
        ota.api(ip, "light", restore, token)
finally:
    ota.api(ip, "logout", {}, token)
PY
```

## 复测

先构建并运行主机测试，这一步不会写入设备。

```sh
source "$HOME/.espressif/tools/activate_idf_v6.1.sh"
idf.py build
idf.py -B build-load -DXH_LOAD_BENCH=ON build
for suite in board pd power light sw2 settings load api; do
    sh "tests/$suite/run.sh" || exit 1
done
for suite in power light sw2 settings load api; do
    SANITIZE=1 sh "tests/$suite/run.sh" || exit 1
done
```

以下验收限[单次带载版](../load/README.md)的 8 串测试样板。已运行玄晖固件并完成配网后，在 Mac 上运行 `./ota.py --setup 设备IP` 绑定，随后运行 `./ota.py --check`。若需要更新到本次带载镜像，单独运行 `./ota.py --load-bench`，这会写入备用槽并重启。此版不含 HomeKit。

确认带载试验空闲、按键松开，且本地 `build-load/xuanhui-hub.bin` 对应当前运行镜像。逐项执行以下命令。

```sh
/usr/bin/python3 -B tests/api/verify.py read
/usr/bin/python3 -B tests/api/verify.py contract
```

`read` 核对绑定、固件、mDNS 主机名与 IP 一致、登录、空闲禁灯和退出后拒绝访问。`contract` 另测试无会话、缺请求头、坏请求、越界、部分更新、幂等和连续写入，正常结束还原原目标。期间请勿同时操作按键或登录网页。

单独运行 `/usr/bin/python3 -B tests/api/verify.py reconnect` 会让样板短暂断网。使用随机生成的不存在的网络检查换网失败，核对回到原网络后启动标识、凭据、同一会话和目标保持。此项依赖 DHCP 仍分配原 IP，地址变化时先核对设备并使用 `./ota.py --ip 新IP`。该错误会保留到下一次配网尝试或重启。不会让路由器或 Mac 断网。

## 验收记录

下列构建、自测和实机数据来自改名前的阶段 7。保留当时的版本、测量值和镜像标识。新工程的主机名、认证请求头、配网持久化及实机控制需按上面的命令重新验收。

- ESP-IDF 6.1 普通版 1,033,920 字节，单槽余 706,880 字节。带载测试版 1,039,472 字节，单槽余 701,328 字节。两份应用校验通过，普通版不含带载试验路由。
- 8 组主机测试、其中 6 组 ASan 和 UBSan 检查通过。包括模拟会话满 3600 秒失效、旧会话替换、请求截断和重复键、按键与连续 10000 次部分更新。模拟标定下目标保持 90%、3500 K，从 20 V / 3 A 切到 5 V / 2 A 再恢复。LED 预算依次为 41600、5600、41600 mW，线性比例为 1000000、227749、1000000 ppm。模拟数值不用于样板标定。
- 通过 Wi-Fi OTA 从 `load-bench-6.1` 更新到 `load-bench-7`。首版实测超限 1 字节时连接可能提前关闭。修正为让 HTTP 服务排空有界请求体并发送错误响应，重新 OTA 至 `ota_1`，ELF SHA-256 前缀 `7b4531a89156` 已确认。两次升级均保留 51%、4060 K、上次向冷调，启动时关灯。mDNS 解析与绑定地址相符。
- 修正版实机验收通过匿名及退出后 401、缺少或错误写请求头 403、14 个非法输入 400、193 字节 413，拒绝前后目标版本不变。部分更新保持开关，重复提交版本不增。连续写入 12 个亮度值后读到最后的 63%、3500 K。恢复原值后写入计数仍为 0。
- 尝试不存在的网络后约 8.7 秒确认已回原网络，读到换网失败状态。启动标识、登录会话、开灯意图和版本 17 均保持。EN 低、PWM 为 0/0。首次测试的轮询未单独捕获离线时刻。
- 后续新启动读到版本 1，关灯、51%、4060 K、方向 +1。朝 USB-C 拨一次，SW2 记录 340 ms、松手确认 30 ms，接口变为版本 2、开灯目标、46%、4060 K，用户确认 8 块灯板全暗。写入一次。随后接口只改亮度至 51%，版本 3，开灯目标及色温保持不变，稳定后累计写两次，无待写。PD 请求第 4 档 20 V，0x50 报告 3 A，状态 ambiguous，协议下界 5 V，限亮原因 uncalibrated，EN 及 PWM 均为零。
- 再短按 SW2 中键一次，实机记录 350 ms，松手确认 30 ms。接口版本 4、关灯、51%、4060 K，中键短按计数 1，写入次数仍为 2，EN 低且两路 PWM 为零。用户确认全暗。

### 更换电源

使用同一组 8 块灯板，保持试验未准备。每次更换前断电并等待 C34 放电，再单独接一种电源。使用同一目标 51%、4060 K，先读关灯状态，仅设置 `{"on":true}`，等控制任务采纳，连续三次检查输出和预算，最后写回 `{"on":false}`。C34 为用户外部仪表读数，接口不提供实测电压。以下功率均为相应固定档的标称能力。

| 供电 | C34 | 请求位置 | 标称能力 | 协议证据 | 限亮原因 | EN / 暖 / 冷 |
|---|---|---|---|---|---|---|
| Mac USB-C | 约 5 V | 1 | 5 V / 3 A，15 W | inferred，推定 5 V | uncalibrated | 0 / 0 / 0 |
| 多档 PD 充电器 | 约 20 V | 4 | 20 V / 3 A，60 W | ambiguous，多档 3 A，协议下界 5 V，推定电压未知 | uncalibrated | 0 / 0 / 0 |

两个新启动均自动联网、钥匙串登录成功，目标版本按关 → 开 → 关依次为 1、2、3。两轮均无偏好写入、无待写、I²C 错误为 0，限亮比例和预算为 0。两种电源下用户均确认 8 块全暗。最后保持原 PD 充电器、关灯、51%、4060 K、方向 +1。

### 覆盖范围

本轮验证了已配网设备的升级、登录、失败换网后重连、两种供电冷启动及实体按键与 HTTP 写入交替。第七阶段没有再次清除配置重跑首次配网，没有单独中断路由器来观察离线按键。会话到时失效使用主机模拟时钟验证，实机检查退出失效。两种真实电源均受未标定保护，带载非零限亮比例只用主机向量验证。未将外部万用表或 PDO 标称功率用作实机放行依据。
