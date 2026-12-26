#!/usr/bin/env python3
"""Render the fixed bench evidence fields as a shareable Chinese Markdown report."""

import argparse
import json
from pathlib import Path
import re
import sys

import usb


TITLES = {
    "preflight": "台架与固件运行前检",
    "phone_wifi_setup": "Android 经设备热点首次配网并入网",
    "authenticated_lan_read": "Android 从测试 Wi-Fi 登录并回读 LAN 状态",
    "dual_ble_notifications": "Android 与 Mac 同时订阅 BLE、逐条收到通知",
}
LABELS = {"PASS": "通过", "FAIL": "失败", "INCONCLUSIVE": "未能判定", "NOT_RUN": "未执行"}
LOGIN_HTTP_REASON = re.compile(r"ANDROID_AUTH_LOGIN_HTTP(?:_(NO_STATUS|[1-5][0-9]{2}))?")
REASONS = {
    "BOARD_USB_STATUS_UNAVAILABLE": "板载 USB 已打开，但未取得可用的应用 `status` 回复；不能确认应用运行状态。",
    "BOARD_USB_PORT_UNAVAILABLE": "板载 USB 串口无法打开或在验收中不可用。",
    "EXPECTED_ONE_DEDICATED_ESP_USB_DEVICE": "未能唯一识别专板的 USB 接口。",
    "BOARD_VERSION_OR_SLOT_MISMATCH": "运行的版本或应用槽与指定镜像不符。",
    "BOARD_NOT_IN_FIRST_SETUP_NO_RESET_PERFORMED": "板未报告首次配网状态；未重置或清除已有配置。",
    "BOARD_STILL_IN_FIRST_SETUP_NO_WRITE_PERFORMED": "板仍在首次配网；没有进入续测或写入。",
    "USB_CONFIGURED_STATUS_CHANGED": "板载 USB 回读的已配置状态有变化；没有继续 BLE 写入。",
    "USB_POST_BLE_STATUS_CHANGED": "BLE 操作后未能重新核实板载 USB 状态。",
    "BOARD_LAN_NEIGHBOR_UNAVAILABLE": "未在手机的 Wi-Fi 邻居缓存中核对到专板；没有尝试登录。",
    "BOARD_LAN_NEIGHBOR_NOT_UNIQUE": "手机 Wi-Fi 邻居缓存中不能唯一核对专板；没有尝试登录。",
    "ANDROID_NOT_ON_BOARD_SETUP_HOTSPOT": "未确认手机连接到专板开放热点。",
    "SETUP_HOTSPOT_NOT_SINGLE_CLIENT": "未确认专板热点只有手机这一个客户端；未发起配网。",
    "ANDROID_WIFI_PERMISSION": "未获得手机 Wi-Fi 身份核对所需的权限。",
    "ANDROID_LOCATION_DISABLED": "手机定位未打开，探针无法核对当前 Wi-Fi。",
    "ANDROID_AP_UNAVAILABLE": "探针没有从绑定的手机 Wi-Fi 上得到板端状态回复。",
    "ANDROID_AP_IDENTITY": "手机热点上的板端身份与待测镜像不符。",
    "ANDROID_AP_NOT_EMPTY": "手机回读的状态并非空白首次配网；未提交。",
    "ANDROID_OPERATOR_TIMEOUT": "探针已创建表单，但等候操作者提交超时。",
    "ANDROID_SETUP_NO_RESULT": "未取得手机配网结果；是否已提交不能确定，不会重发。",
    "ANDROID_PROBE_UPDATE_REQUIRED": "手机探针未报告本次流程所需的协议能力；未开始该阶段。",
    "ANDROID_SETUP_ACTIVITY_CLOSED": "配网流程中探针界面关闭；不自动重发。",
    "ANDROID_SETUP_PROGRESS_UNAVAILABLE": "探针无法保存配网阶段；不继续该命令。",
    "ANDROID_PROBE_API_UNAVAILABLE": "手机探针所需的系统 API 不可用。",
    "ANDROID_SETUP_NETWORK_ERROR": "板端状态报告入网错误；未重发配网。",
    "NO_VERIFIED_PRIVATE_LAN_IPV4": "未在同次启动的串口记录中确认专板已获得测试网地址。",
    "ANDROID_LAN_UNAVAILABLE": "手机未能经所选 Wi-Fi 访问同网板端。",
    "ANDROID_LAN_IDENTITY": "手机 Wi-Fi 状态回复不满足板端身份或已配置状态要求。",
    "ANDROID_LAN_ASSOCIATION_NOT_CONFIRMED": "未确认手机仍接入指定测试 Wi-Fi。",
    "ANDROID_AUTH_LOGIN_HTTP": "管理登录未取得 HTTP 200；该版探针未保留具体 HTTP 状态，不能据此判断密码是否错误。",
    "ANDROID_AUTH_LOGIN_HTTP_NO_STATUS": "管理登录未取得可解析的 HTTP 状态；未重发，无法判断服务端是否建立会话。",
    "ANDROID_AUTH_TOKEN": "登录回复未提供可供探针使用的会话；未认证回读。",
    "ANDROID_AUTH_STATUS": "使用正常登录会话后，仍未核实同板的已认证状态。",
    "ANDROID_AUTH_LOGOUT_HTTP": "未收到可确认的退出登录应答。",
    "ANDROID_SIGNIN_SKIPPED": "操作者跳过了登录；BLE 验收不依赖登录。",
    "ANDROID_SIGNIN_ACTIVITY_CLOSED": "登录阶段关闭了探针；不自动重发。",
    "LAN_NOT_AUTHENTICATED": "手机未证明状态回复来自已认证会话。",
    "BOARD_USB_LOST_OR_RESET": "测试中失去板载 USB 或检测到板重启，不能把前后的观测合并。",
    "NO_UNIQUE_MAC_LAB_ADVERTISEMENT": "Mac 未唯一识别实验 BLE 广播。",
    "ANDROID_BLE_PERMISSION": "Android 未获得附近设备权限。",
    "ANDROID_BLE_BOND": "Android 未完成受保护读取需要的系统配对。",
    "ANDROID_BLE_PROTECTED_READ": "Android 未完成受保护的基线读取。",
    "ANDROID_BLE_SUBSCRIBE": "Android 未完成 GATT 通知订阅。",
    "BOARD_BLE_LINK_COUNT_NOT_CONFIRMED": "未从板端确认要求的同时在线 BLE 链路数。",
    "MISSING_ONE_OR_BOTH_BLE_NOTIFICATIONS": "同一次写入的时间窗内，一路或两路缺少通知。",
    "BLE_WRITE_ACK_UNAVAILABLE_NOT_REPLAYED": "未确认 BLE 写应答；未重发。",
}
SETUP_PHASES = {
    "verifying": "探针开始核对专板，未取得表单就绪回读。",
    "form_ready": "探针创建了配网表单；表单就绪不证明已点击或发送 HTTP。",
    "submitting": "探针处理了手机上的提交操作；该阶段不证明 HTTP 请求已发出或被板端接收。",
}
SETUP_FOLLOWUPS = {
    "station_connection_failed": "板端报告连接测试网失败；仍未完成配网，没有报告 LAN 地址。",
    "network_save_failed": "板端报告保存网络配置失败；仍未完成配网，没有报告 LAN 地址。",
    "still_empty_no_network_error": "板端仍处于首次配网状态，未报告入网结果，也没有 LAN 地址。",
}


def obj(value):
    return value if isinstance(value, dict) else {}


def bounded_int(value, highest):
    return value if type(value) is int and 0 <= value <= highest else None


def safe_match(value, pattern):
    return value if isinstance(value, str) and re.fullmatch(pattern, value, re.ASCII) else None


def verdict(value):
    if isinstance(value, str) and value in LABELS:
        return f"**{LABELS[value]}**（`{value}`）"
    return "**未能判定**（`INCONCLUSIVE`）"


def reason_text(reason):
    if not isinstance(reason, str):
        return ""
    match = LOGIN_HTTP_REASON.fullmatch(reason)
    if match and match[1] not in (None, "NO_STATUS"):
        return f"登录请求返回 HTTP {match[1]}，未取得认证回读；未重发。"
    return REASONS.get(reason, "")


def started_utc(data):
    stamp = safe_match(data.get("started_utc"), r"20[0-9]{2}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\+00:00")
    return f"{stamp[:10]} {stamp[11:19]} UTC" if stamp else None


def evidence_stages(data):
    mode = data.get("mode")
    if data.get("schema") != 1 or mode not in ("preflight_only", "physical_bench", "configured_followup"):
        raise ValueError("Unknown evidence schema")
    stages = obj(data.get("stages"))
    if mode == "configured_followup" and obj(stages.get("phone_wifi_setup")).get("result") != "NOT_RUN":
        raise ValueError("Configured follow-up must not run setup")
    required = [stage for stage in TITLES if mode != "configured_followup" or stage != "phone_wifi_setup"]
    overall = data.get("result")
    if overall == "PASS" and (mode == "preflight_only" or data.get("fixture_confirmed") is not True
                              or any(obj(stages.get(stage)).get("result") != "PASS" for stage in required)):
        raise ValueError("Inconsistent PASS")
    return stages


def stage_rows(stages, names=TITLES):
    lines = ["| 阶段 | 结果 |", "| --- | --- |"]
    for stage in names:
        evidence = obj(stages.get(stage))
        detail = reason_text(evidence.get("reason"))
        lines.append(f"| {TITLES[stage]} | {verdict(evidence.get('result'))}{f'。{detail}' if detail else ''} |")
    return lines


def authenticated_observed(stage, *, require_logout=False):
    return stage.get("result") == "PASS" and all(stage.get(key) is True for key in (
        "same_http_boot", "same_usb_boot", "same_image_and_slot", "authenticated")) and (
        not require_logout or stage.get("logout_confirmed") is True)


def ble_rounds(ble):
    rounds = ble.get("rounds")
    if not isinstance(rounds, list) or not 0 < len(rounds) <= 3:
        return []
    lines = ["", "### BLE 通知逐轮观测", "",
             "| 轮次 | 状态序号 | 写入应答 | Mac 通知 | Android 通知 |",
             "| --- | --- | --- | --- | --- |"]
    complete = len(rounds) == 3
    for index, raw in enumerate(rounds, 1):
        row = obj(raw)
        seq = bounded_int(row.get("sequence"), 2**32 - 1)
        observed = [bounded_int(row.get(key), 5000) for key in ("mac_callback_ms", "android_callback_observed_ms")]
        callbacks = " | ".join(f"匹配（{ms} ms）" if ms is not None else "未证实" for ms in observed)
        ack = row.get("write_ack") is True
        complete &= ack and all(ms is not None for ms in observed)
        lines.append(f"| {index} | {seq if seq is not None else '—'} | {'已确认' if ack else '未证实'} | {callbacks} |")
    links, tx = bounded_int(ble.get("simultaneous_board_links"), 2), bounded_int(ble.get("board_tx_ok_delta"), 6)
    if (complete and links == 2 and tx == 6 and ble.get("lan_read_while_subscribed") is True
            and ble.get("result") == "PASS"):
        lines += ["", "Android 和 Mac 均完成受保护的基线读取并同时订阅；Mac 逐条写入 3 条 RAM 模拟灯状态。"
                  "两端各收到 3 条匹配完整状态与连续序号的 7 字节通知。板端确认同时有 2 条 BLE 链路，"
                  "成功发送计数增量为 6，发送错误与跳过计数无增长；双订阅期间手机仍可从 Wi-Fi 回读 LAN 状态。"]
    lines += ["", "耗时自 Mac 发起写入算起；Android 列包含主机经 USB 轮询发现回调的时间，不是空口延迟。"]
    return lines


def cleanup_observed(data):
    cleanup = obj(data.get("android_cleanup"))
    return cleanup.get("close_acknowledged") is True and cleanup.get("activity_stopped") is True


def configured_details(data, stages):
    lines = []
    if stamp := started_utc(data):
        lines += [f"续测记录开始：{stamp}。", ""]
    lines += ["这是独立的已配置会话，未发送配网请求；不将两个 USB 会话合并为连续记录。", ""]
    lines += stage_rows(stages, [stage for stage in TITLES if stage != "phone_wifi_setup"])
    preflight = obj(stages.get("preflight"))
    if all(preflight.get(key) is True for key in ("configured_usb", "usb_station_matches_wifi_neighbor",
                                                  "anonymous_lan_verified", "same_image_and_slot")):
        lines += ["", "手机 Wi-Fi 邻居与专板 USB 身份相符；只读 LAN 状态核对了已配置、镜像、运行槽并锁定本次 HTTP 启动标识。"]
    lan = obj(stages.get("authenticated_lan_read"))
    if authenticated_observed(lan, require_logout=True):
        lines += ["", "操作者仅在手机探针内输入管理密码；手机在原 Wi-Fi 上完成登录、回读已认证状态并收到登出应答。"]
    elif lan.get("android_signin_last_phase") == "submitting":
        lines += ["", "探针处理了手机上的独立登录操作；没有自动重发。若没收到可确认的登出应答，不能推定服务端会话已撤销。"]
    lines += ble_rounds(obj(stages.get("dual_ble_notifications")))
    if cleanup_observed(data):
        lines += ["", "续测收尾：Android 探针确认关闭，测试应用已停止；保存的网络和既有配对未被清除。"]
    return lines


def render(data, preparation, followup=None):
    stages = evidence_stages(data)
    overall = data.get("result")
    if followup is not None:
        later = evidence_stages(followup)
        if data["mode"] != "physical_bench" or followup["mode"] != "configured_followup":
            raise ValueError("Expected setup evidence followed by a configured run")
        first_image, later_image = obj(data.get("firmware")), obj(followup.get("firmware"))
        if any(first_image.get(k) != later_image.get(k)
               for k in ("version", "elf_sha256", "slot") if k in first_image and k in later_image):
            raise ValueError("Follow-up evidence is for a different firmware image or slot")
    lines = ["# 玄晖实机验收报告（脱敏）", ""]
    if followup is None:
        lines.append(f"总判定：{verdict(overall)}。")
    else:
        lines += [f"首次配网会话：{verdict(overall)}；已配置续测：{verdict(followup.get('result'))}。",
                  "后续认证与双 BLE 结果单独记录，不回填到首次会话。"]
    if started := started_utc(data):
        lines.append(f"记录开始时间：{started}。")
    if data["mode"] == "preflight_only":
        lines.append("本次只执行前检；没有把主机模拟或有线握手算作空口通过。")
    lines += ["", "## 台架准备证据", ""]
    if preparation.get("usb_backup_verified") is True:
        capacity = bounded_int(preparation.get("usb_backup_bytes"), 32 * 1024**2)
        if capacity:
            lines.append(f"- USB：已校验同板整片备份（{capacity:,} 字节），备份未随报告发布。")
    if preparation.get("app_readback_equal") is True and preparation.get("outside_erase_range_equal") is True:
        slot = safe_match(preparation.get("written_slot"), r"ota_[01]")
        size = bounded_int(preparation.get("app_bytes"), 32 * 1024**2)
        if slot and size:
            lines.append(f"- USB：仅写 `{slot}` 应用（{size:,} 字节），读回逐字节一致；擦写范围外的内容未变。"
                         "这是烧录证据，不证明应用已启动。")
    firmware = obj(data.get("firmware"))
    version = safe_match(firmware.get("version"), r"[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}-ble-periph2-diag-usb")
    digest = safe_match(firmware.get("elf_sha256"), r"[a-f0-9]{64}")
    if version and digest:
        slot = safe_match(firmware.get("slot"), r"ota_[01]")
        runtime = f"板端报告运行槽 `{slot}`" if slot else "本报告未确认运行槽"
        lines.append(f"- 待测固件：`{version}`，ELF SHA-256 前缀 `{digest[:12]}`；{runtime}。")
    preflight = obj(stages.get("preflight"))
    if type(preflight.get("esp_usb_count")) is int and preflight["esp_usb_count"] == 1:
        lines.append("- 本次前检中，Mac 枚举到一块板载 USB Serial/JTAG 设备。")
    if preparation.get("usb_runtime_marker_seen") is True:
        lines.append("- 单独的 USB 被动监听收到过 BLE 运行日志，随后发生串口读取错误；"
                     "未将这段日志作为固件身份或双链通知证据。")
    if preflight.get("board_first_setup_usb") is True:
        lines.append("- 专板应用经 USB 回复了预期版本和运行槽，并报告首次配网状态。")
    if (preflight.get("android_associated_to_board_hotspot") is True
            and bounded_int(preflight.get("usb_hotspot_clients"), 1) == 1):
        lines.append("- 前检确认 Android 已接入专板开放热点，板端仅有这一台热点客户端。")
    if any(type(x) is int and x == 1 for x in (preparation.get("android_probe_protocol"),
                                                preflight.get("android_probe_protocol"))):
        lines.append("- Android：实机探针经有线 ADB 返回协议握手 `1`；此握手未验证 Wi-Fi 或 BLE。")
    if preparation.get("android_probe_same_signer_update_verified") is True:
        lines.append("- 手机探针已用原证书签名原位更新，读取手机上安装的 APK 核实与本轮构建一致；未卸载或清应用数据。")
    if preparation.get("android_target_ssid_from_verified_association") is True:
        lines.append("- 启动本轮前，从 Android 已完成关联且有 IPv4 的测试 Wi-Fi 取得精确网络名，区分大小写。"
                     "手机自身接入仅作为准备证据。")
    if preparation.get("android_readonly_setup_preview_passed") is True:
        lines.append("- 新版探针在同一台手机上回读了只读预览的表单就绪阶段。预览禁止填写和提交，未尝试配网。")
    if preparation.get("mac_bluetooth_ready") is True:
        lines.append("- Mac：CoreBluetooth 返回可用；此检查未扫描、未连板。")
    if data["mode"] == "configured_followup":
        lines += ["", "## 已配置续测", "", *configured_details(data, stages)]
    else:
        lines += ["", "## 实机验收结果", "", *stage_rows(stages)]

    setup = obj(stages.get("phone_wifi_setup"))
    lan = obj(stages.get("authenticated_lan_read"))
    readonly_followup = None
    ssid_mismatch = False
    if setup.get("after_connection_failure_requested") is True or setup.get("post_attempted") is True:
        lines += ["", "### Wi-Fi 与 LAN 观测", ""]
        if setup.get("after_connection_failure_requested") is True:
            lines.append("- 本轮明确要求专板仍处于空白首配、且只保留上次连接错误。"
                         "探针在表单前和提交前都要求核对；这不是自动重发旧请求。")
    phase = setup.get("android_setup_last_phase")
    if isinstance(phase, str) and phase in SETUP_PHASES:
        lines.append("- 最后观测到的手机阶段：" + SETUP_PHASES[phase])
    if setup.get("reason") == "ANDROID_SETUP_NO_RESULT" and preparation.get("readonly_setup_followup") == "prior_error_unchanged":
        lines.append("- 停止后经手机在专板热点上只读核对了镜像和运行槽。板仍未配置、未连接、没有 LAN 地址，"
                     "只报告先前已知的连接失败提示；不能据此判断本轮是否曾有提交，也不能算作本轮入网失败。")
    if setup.get("post_attempted") is True:
        reason = lan.get("reason")
        code = bounded_int(setup.get("post_http"), 599)
        lines.append("- Android 探针在板端开放热点上核对镜像与首次配网状态后，仅尝试提交一次。"
                     + (f"配网请求返回 HTTP {code}（仅表示请求结果）。" if code and code >= 100 else "未取得可解析的 HTTP 状态。"))
        if setup.get("board_reported_wifi_commit") is True:
            lines.append("- 板端在同次 USB 会话中报告取得测试网地址。")
        if authenticated_observed(lan):
            lines.append("- Android 在测试 Wi-Fi 上直连板端，先确认未登录状态，再登录、回读已认证状态并登出。"
                         "回读匹配原启动与镜像，USB 仅用于观测和调度。")
        elif (setup.get("board_reported_wifi_commit") is True and isinstance(reason, str)
              and LOGIN_HTTP_REASON.fullmatch(reason)):
            # This reason is only returned after BoardProbe.lan checks anonymous status.
            lines.append("- 首配后，手机从测试 Wi-Fi 读到了同一启动、同一镜像和运行槽的已配置板端匿名状态，"
                         "与 USB 记录共同证明板端已入网。首次会话未确认管理登录；不能据此判断服务端是否曾建立会话。")
        if setup.get("reason") == "NO_VERIFIED_PRIVATE_LAN_IPV4":
            value = preparation.get("readonly_setup_followup")
            if isinstance(value, str):
                readonly_followup = value if value in SETUP_FOLLOWUPS else None
            if readonly_followup:
                lines.append("- 停止后，Android 经专板热点只读请求 `/api/status`，核对了镜像和运行槽。"
                             + SETUP_FOLLOWUPS[readonly_followup] + "该结果不是测试网的认证 LAN 回读；没有重发配网。")
            if all(preparation.get(key) is True for key in ("android_manual_test_wifi_reentry",
                    "android_test_wifi_association_verified", "android_test_wifi_ipv4_verified")):
                lines.append("- 操作者在 Android 设置中重新输入密码后，已核实手机接入测试网并取得 IPv4。"
                             "这不能验证上一次探针里实际输入的密码，也不代表专板已入网。")
                ssid_mismatch = preparation.get("submitted_ssid_case_mismatch") is True
                if ssid_mismatch:
                    lines.append("- 上一次验收脚本预填的网络名与手机实际连上的测试网名称大小写不同。"
                                 "SSID 区分大小写。尚未用更正后的名称验证专板入网。")

    if data["mode"] != "configured_followup":
        lines += ble_rounds(obj(stages.get("dual_ble_notifications")))
    if followup is not None:
        lines += ["", "## 已配置续测：认证 LAN 与双 BLE", "", *configured_details(followup, later)]

    count = bounded_int(preparation.get("offline_tests_passed"), 10_000)
    if count:
        lines += ["", "## 独立主机回归（非实机证据）", "", f"{count} 项通过。"]
    if data["mode"] != "configured_followup" and cleanup_observed(data):
        lines += ["", "## 首次会话收尾", "", "Android 探针确认关闭请求，随后仅停止本次测试应用。"
                  "不撤销已提交并保存的板端配置，也不清除系统保存的网络或配对。"]
    if preflight.get("reason") in ("BOARD_USB_STATUS_UNAVAILABLE", "BOARD_USB_PORT_UNAVAILABLE"):
        lines += ["", "## 继续验收的条件", "", "松开 SW1，专板 USB 断开后不按键重新插入，手机 USB 保持连接。"
                  "仅在专板回复 `status` 并报告预期版本、槽及首次配网状态后，才进行空口测试。"]
    elif setup.get("reason") == "NO_VERIFIED_PRIVATE_LAN_IPV4":
        if ssid_mismatch:
            step = "先按手机实际连接的网络名称逐字核对大小写，经操作者确认后启动新一轮单次配网。"
        elif readonly_followup == "station_connection_failed":
            step = "先在测试路由器查看本次 2.4 GHz 关联和 DHCP 记录，确定专板卡在接入还是获取地址。"
        elif readonly_followup == "network_save_failed":
            step = "先只读检查专板的网络配置保存错误，不擦除存储。"
        else:
            step = "先在手机保持连接专板热点的情况下，只读核对板端是否仍在首配、是否有入网错误。"
        lines += ["", "## 下一步", "", step + "不重发原配网请求。"]
    lines += ["", "## 范围与限制", "", "- 仅限 USB 供电、灯板断开的专板；BLE 写入仅作用于 RAM 模拟灯。"
              "未验证真实灯光、Android 发起 BLE 写、三链或长期稳定性。",
              "- 报告不包含 SSID、网络地址、设备唯一标识、密码、令牌或原始日志。"
              "不清除 NVS，不删除既有配对；任何主机模拟回归都不计入实机结果。", ""]
    return "\n".join(lines)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("evidence", type=Path, help="JSON report from acceptance.py")
    parser.add_argument("--preparation", type=Path, help="optional verified USB backup/flash and Android hello evidence")
    parser.add_argument("--followup", type=Path, help="append separate --configured-lan evidence without changing first-run results")
    parser.add_argument("--output", type=Path, required=True, help="new Markdown path (never overwrites)")
    args = parser.parse_args(argv)
    try:
        evidence = obj(json.loads(args.evidence.read_text(encoding="utf-8")))
        preparation = obj(json.loads(args.preparation.read_text(encoding="utf-8"))) if args.preparation else {}
        followup = obj(json.loads(args.followup.read_text(encoding="utf-8"))) if args.followup else None
        report = render(evidence, preparation, followup)
        with usb.private_file(args.output) as out:
            out.write(report.encode("utf-8"))
    except (OSError, ValueError, RecursionError):
        print("Could not render a new report; check the evidence schema and output path.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
