"use strict";

function confirmBluetoothOff() {
    return confirm("停用蓝牙连接？所有蓝牙客户端将断开，配对记录会保留。可通过局域网重新启用蓝牙。");
}

function bleClients(s) {
    const clients = new Map();
    if (!Array.isArray(s.devices)) return clients;
    for (const row of s.devices) {
        if (typeof row?.id !== "string" || !/^[0-3]-[0-9a-f]{12}$/.test(row.id) ||
            typeof row.connected !== "boolean") continue;
        const id = row.id;
        const address = id.slice(2).toUpperCase().match(/../g).join(":");
        const type = ["公共地址", "随机地址", "公共身份地址", "随机身份地址"][id[0]];
        const name = (typeof row.name === "string" && row.name.trim()) || "未知设备";
        const note = typeof row.note === "string" ? row.note.trim() : "";
        clients.set(id, {id, address, type, name, note, error:row.labels_error,
            display:row.labels_error ? "名称读取失败，请刷新" : note || name,
            online:row.connected && s.ble_enabled !== false});
    }
    return clients;
}

function completeBleList(s, clients) {
    return !s.incomplete_bonds && clients.size === s.bonds && clients.size === s.devices?.length;
}

function bleHint(s) {
    if (s.securing) return "已同意，正在完成加密绑定。请在原时限内完成系统配对，最多 30 秒。";
    if (s.pending) return "主灯三闪后，请核对申请。按 SW2 中键同意，向 Type-C 口拨动拒绝。确认后最多 30 秒完成配对。";
    if (!s.available) return "蓝牙服务尚未就绪，请稍后刷新。";
    if (s.incomplete_bonds || s.bonds >= 5) {
        const problem = s.incomplete_bonds ? "蓝牙绑定记录不完整，请核对设备列表。" :
            "已配对 5 台设备。" + (s.devices ? "请先删除一台，再启动配对。" : "请先解除配对，再添加新设备。");
        return problem + (s.local_bond_clear ?
            "若无法通过局域网解除配对，可用 SW1 开启配对窗口。无待确认申请时，将 SW2 向远离 Type-C 口的一侧拨住 6 秒，松开半秒，10 秒内再向同侧拨住 2 秒，可清除全部蓝牙绑定。" : "");
    }
    if (s.pair_mode) return "在玄晖 App 中选择上方灯具。主灯三闪后，按 SW2 中键确认。短按 SW1 可取消。";
    const hint = s.remote_pairing ?
        "启动后，请在 3 分钟内用玄晖 App 连接上方灯具。主灯三闪后，按 SW2 中键确认。" : enterPairing();
    return hint + (s.connections < 2 ? "" : s.pairing_slot ?
        "启动时会暂时断开较早连接的一台设备。" : "连接已满，请先断开一台设备。");
}

function showBluetooth() {
    const symbol = '<svg aria-hidden="true" viewBox="0 0 24 24"><path d="m6 6 12 12-6 4V2l6 5L6 18"/></svg>';
    render("bluetooth", section("蓝牙控灯") + `
        <section class="panel" id="ble-status">
            <div id="ble-connection" class="tools" hidden>
                <div class="copy"><strong>蓝牙连接</strong><p class="sub" id="ble-policy"></p></div>
                <button type="button" id="ble_enabled" role="switch" aria-label="蓝牙连接" aria-checked="false"></button>
            </div>
            <div id="ble-summary" class="tools" hidden>
                <span class="row">${symbol}<bdi id="ble-name" aria-label="蓝牙名称"></bdi></span>
                <span class="sub" id="ble-links"></span>
            </div>
            <div class="tools">
                <strong>蓝牙配对</strong>
                <button type="button" id="ble-pair" class="primary row" hidden>${symbol}启动配对</button>
                <button type="button" id="ble-cancel" hidden>停止配对</button>
            </div>
            <div id="ble-window" class="row" hidden><span id="ble-label"></span><span id="ble-time"></span></div>
            <p id="ble-hint" role="status" class="sub">正在读取蓝牙状态…</p>
        </section>
        <section class="panel">
            <div class="tools"><strong>已配对设备 <span id="ble-count" class="sub"></span></strong>
                <button type="button" id="ble-refresh" class="ghost row">
                    <svg aria-hidden="true" viewBox="0 0 24 24"><path d="M20 4v6h-6M20 10a8 8 0 1 0-.5 6"/></svg>刷新
                </button>
            </div>
            <div id="ble-devices"></div>
            <p id="ble-lan" class="sub" hidden>请先启用局域网，再解除蓝牙配对。</p>
            <button type="button" id="ble-clear" class="ghost danger" hidden>解除全部配对</button>
        </section>
        <dialog id="ble-editor" aria-labelledby="ble-title">
            <form>
                <h2 id="ble-title">编辑设备备注</h2>
                <div><bdi id="ble-system"></bdi><p id="ble-address" class="sub mono"></p></div>
                <div class="field">
                    <div class="tools"><label for="ble-note">备注</label><span id="ble-bytes" class="sub"></span></div>
                    <div class="fieldbox"><input id="ble-note" placeholder="例如，书房电脑" autocomplete="off" autofocus aria-describedby="ble-help"></div>
                    <p class="sub" id="ble-help" role="status"></p>
                </div>
                <div class="row"><button type="button" id="ble-dismiss">取消</button>
                    <button class="primary" id="ble-save">保存备注</button></div>
            </form>
        </dialog>`);
    const panel = byId("ble-status"), list = byId("ble-devices"), toggle = byId("ble_enabled");
    const start = byId("ble-pair"), stop = byId("ble-cancel"), clear = byId("ble-clear");
    const refresh = byId("ble-refresh"), editor = byId("ble-editor"), note = byId("ble-note");
    const save = byId("ble-save"), dismiss = byId("ble-dismiss"), help = byId("ble-help");
    let timer, expiry, epoch = 0, writing = false, editing, lastList;
    const active = s => !!(s.pair_mode || s.pending || s.securing);
    const full = s => s.bonds >= 5 || s.incomplete_bonds;

    function drawList(s, locked) {
        const lan = state.lan_enabled !== false;
        const key = JSON.stringify([s.devices, s.bonds, s.ble_enabled, s.peer_labels, s.incomplete_bonds, lan, locked]);
        if (lastList === key) return;
        lastList = key;
        byId("ble-count").textContent = s.bonds + " / 5";
        clear.hidden = !s.bonds && !s.incomplete_bonds;
        clear.disabled = locked || !lan;
        byId("ble-lan").hidden = lan || clear.hidden;
        const clients = bleClients(s);
        const complete = completeBleList(s, clients);
        list.replaceChildren();
        for (const client of clients.values()) {
            const {name, display, address, type, online} = client;
            const row = document.createElement("div");
            row.className = "ble-peer";
            row.innerHTML = `<div class="row copy">${symbol}<div class="copy">
                <div class="row"><bdi title="${enc(name)}">${enc(display)}</bdi>
                    <span class="sub ble-link${online ? " online" : ""}">${online ? "已连接" : "未连接"}</span></div>
                <div class="sub"><span class="mono">${address}</span> &nbsp;${type}</div>
            </div></div><div class="row"></div>`;
            function action(label, cls, disabled, run) {
                const button = document.createElement("button");
                button.className = "ghost " + cls;
                button.textContent = label;
                button.disabled = locked || disabled;
                button.onclick = run;
                row.lastElementChild.append(button);
            }
            if (s.peer_labels) action("备注", "ble-edit", client.error || !complete, () => edit(client));
            if (lan) action("删除设备", "danger ble-remove", false, () => {
                if (confirm(`解除「${display}」${address}（${type}）与灯具的配对？将断开该设备并删除名称和备注。再次配对前，请在该设备的系统蓝牙设置中忽略这盏灯。`))
                    update({remove:client.id, confirm:true});
            });
            list.append(row);
        }
        const text = !Array.isArray(s.devices) ? "当前固件仅提供设备数量。更新固件后可查看和管理单台设备。" :
            !complete || !s.available ? "设备列表可能不完整，请稍后刷新。" :
            !clients.size ? "暂无已配对设备。" : !s.peer_labels ? "更新固件后可显示设备名称和编辑备注。" : "";
        if (text) list.insertAdjacentHTML("beforeend", `<p class="sub">${text}</p>`);
    }

    function draw(s, elapsed) {
        panel.inert = list.inert = false;
        const busy = active(s);
        state.pair_mode = s.pair_mode;
        state.pair_ap = s.pair_ap ?? (s.pair_mode && state.pair_ap);
        state.ble_bonds = s.bonds;
        state.ble_enabled = s.ble_enabled ?? state.ble_enabled;
        byId("ble-connection").hidden = typeof state.ble_enabled !== "boolean";
        toggle.setAttribute("aria-checked", state.ble_enabled);
        const restricted = state.ble_enabled && (!state.configured || state.lan_enabled === false);
        toggle.disabled = busy || restricted;
        byId("ble-policy").textContent = busy ? "配对期间蓝牙保持开启。" : restricted ?
            "请先完成配网并启用局域网，再停用蓝牙。" : "启用后，已配对设备可通过蓝牙控灯。";
        byId("ble-summary").hidden = false;
        byId("ble-name").textContent = s.name;
        byId("ble-links").textContent = "当前连接 " + s.connections + " / 2";
        start.hidden = busy || !s.remote_pairing;
        start.disabled = !s.available || full(s) || (s.connections >= 2 && !s.pairing_slot);
        stop.hidden = !busy;
        const left = s.remaining_s * 1000 - elapsed;
        clearTimeout(expiry);
        const windowInfo = byId("ble-window");
        windowInfo.hidden = !s.pair_mode || !(left > 0);
        if (!windowInfo.hidden) {
            byId("ble-label").textContent = s.pending ? "等待按键确认" : "配对窗口已开启";
            byId("ble-time").textContent = "剩余 " + Math.ceil(left / 1000) + " 秒";
            expiry = setTimeout(() => { windowInfo.hidden = true; }, left);
        }
        const hint = byId("ble-hint"), text = bleHint(s);
        if (hint.textContent !== text) hint.textContent = text;
        drawList(s, busy || !s.available);
    }

    function validateNote(error = "") {
        const value = note.value.trim(), bytes = new TextEncoder().encode(value).length;
        byId("ble-bytes").textContent = bytes + " / 48 字节";
        const problem = bytes > 48 ? "备注不能超过 48 字节（约 16 个汉字）。" :
            /[\x00-\x1f\x7f-\x9f\u2028\u2029\ud800-\udfff]/u.test(note.value) ? "备注不能包含换行或控制字符。" :
            value && !value.replaceAll("\u200b","").trim() ? "请输入有效备注。" : "";
        help.textContent = problem || error || "备注保存在灯具上，留空保存可恢复显示系统名称。";
        help.classList.toggle("danger", !!(problem || error));
        save.disabled = !!problem || value === editing.note;
    }
    function edit(client) {
        editing = client;
        byId("ble-system").textContent = client.name;
        byId("ble-address").textContent = client.address + " · " + client.type;
        note.value = client.note;
        validateNote();
        editor.showModal();
    }
    note.oninput = () => validateNote();
    dismiss.onclick = () => editor.close();
    editor.oncancel = e => { if (writing) e.preventDefault(); };
    editor.querySelector("form").onsubmit = e => {
        e.preventDefault();
        if (!save.disabled && !writing) update({id:editing.id, note:note.value.trim()});
    };

    async function preparePairing(s) {
        if (!s.remote_pairing || !s.available || active(s) || full(s)) return false;
        const light = await api("light");
        if (light.boot !== state.boot) throw new Error("灯具已重启，请重新登录。");
        const warnings = [];
        if (light.on) warnings.push("灯具会关闭照明并显示配对提示。配对结束后保持关灯。");
        if (s.connections >= 2) {
            if (!s.pairing_slot) return false;
            warnings.push("为新设备预留连接，较早连接的一台设备将暂时断开，已有绑定会保留。");
        }
        if (warnings.length && !confirm((light.on ? "关灯并启动配对？" : "启动蓝牙配对？") + "\n" + warnings.join("\n"))) return false;
        if (light.on) await api("light", {on:false});
        if (!await confirmLampOff(state.boot)) throw new Error("未确认灯已关闭，请检查灯光状态后重试。");
        return true;
    }

    async function change(body) {
        if (Object.hasOwn(body, "ble_enabled")) {
            const status = await api("manage", body);
            if (!status.authenticated) throw Object.assign(new Error("请登录"), {status:401});
            state = status;
            return api("ble");
        }
        // The lamp or another client can change pairing while a dialog is open.
        if (body.pair || body.id) {
            const current = await api("ble");
            if (body.pair && !await preparePairing(current)) return current;
            if (body.id) {
                const clients = bleClients(current), target = clients.get(body.id);
                if (!current.available || active(current) || !completeBleList(current, clients) ||
                    !current.peer_labels || !target || target.error || target.note !== editing.note)
                    throw new Error("配对状态或备注已变化，请关闭后刷新列表。");
            }
        }
        let result;
        try {
            result = await api("ble", body);
        } catch (error) {
            // A missing reply (or 404 after removal) does not tell us whether
            // the change took effect. Inspect the lamp without resending it.
            const uncertain = !error.status || error.status === 503 || (body.remove && error.status === 404);
            if (!uncertain || body.pair !== undefined) throw error;
            result = await api("ble");
        }
        if (body.id || body.remove || body.clear) {
            const clients = bleClients(result), target = clients.get(body.id);
            if (!result.available || (!body.clear && !completeBleList(result, clients)) ||
                (body.id && (!target || target.error || target.note !== body.note)) ||
                (body.remove && clients.has(body.remove)) ||
                (body.clear && (result.bonds || result.incomplete_bonds || clients.size)))
                throw new Error("未确认更改结果，请刷新设备列表。");
        }
        return result;
    }

    function lockControls() {
        panel.inert = list.inert = clear.disabled = true;
        lastList = null;
    }
    function pause() {
        clearTimeout(timer);
        clearTimeout(expiry);
        if (!writing) ++epoch;
    }
    function leave() {
        pause();
        document.removeEventListener("visibilitychange", visibility);
    }
    function visibility() {
        if (document.hidden) {
            pause();
            lockControls();
            byId("ble-window").hidden = true;
        } else if (!writing) update();
    }
    async function update(body) {
        if (writing || !panel.isConnected) return;
        clearTimeout(timer);
        const id = ++epoch, began = performance.now();
        const back = byId("back");
        if (body) {
            writing = back.disabled = true;
            lockControls();
            byId("feedback")?.remove();
        }
        if (body?.id) {
            note.disabled = dismiss.disabled = save.disabled = true;
            save.textContent = "保存中…";
        }
        refresh.disabled = true;
        let wait = 3000;
        try {
            const s = await (body ? change(body) : api("ble", undefined, 6000));
            if (id !== epoch || !panel.isConnected) return;
            if (body?.id) editor.close();
            draw(s, body ? 0 : performance.now() - began);
            if (active(s)) wait = 1000;
        } catch (error) {
            if (id !== epoch || !panel.isConnected) return;
            if (error.status === 401) { leave(); return requestError(error); }
            const text = error.status || error.name === "Error" ? error.message : "未收到设备回复，请刷新核对操作结果。";
            if (body?.id) validateNote(text);
            else if (body) message(text);
            else {
                byId("ble-hint").textContent = "无法读取蓝牙状态，正在重试…";
                byId("ble-window").hidden = true;
                lockControls();
            }
            if (body) wait = 0;
        } finally {
            if (id === epoch && panel.isConnected) {
                writing = back.disabled = refresh.disabled = false;
                if (body?.id) {
                    note.disabled = dismiss.disabled = false;
                    save.textContent = "保存备注";
                }
                if (!document.hidden) timer = setTimeout(update, wait);
            }
        }
    }
    toggle.onclick = () => {
        if (!state.ble_enabled || confirmBluetoothOff()) update({ble_enabled:!state.ble_enabled});
    };
    start.onclick = () => update({pair:true});
    stop.onclick = () => update({pair:false});
    clear.onclick = () => {
        if (confirm("解除全部蓝牙配对？所有蓝牙连接将断开。再次配对前，请在各设备的系统蓝牙设置中忽略这盏灯。"))
            update({clear:true, confirm:true});
    };
    refresh.onclick = () => { byId("feedback")?.remove(); update(); };
    byId("back").onclick = () => { leave(); showManagement(); };
    document.addEventListener("visibilitychange", visibility);
    update();
}
