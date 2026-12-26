"use strict";
const projectId = "xuanhui-hub", deviceModel = "XH-HUB-01";
class DeviceMismatch extends Error {}
const card = document.querySelector("#card");
const byId = id => document.getElementById(id);
let lightClient;
let imageVersion;
let state, token = sessionStorage.getItem("xh-session") || "", file, imageHash, scanEpoch = 0;
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
const enc = s => String(s ?? "").replace(/[&<>"']/g, c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"})[c]);
const icons = new Map();
async function loadIcons() {
    if (icons.size) return;
    const response = await fetch("/icons.json");
    if (!response.ok) throw new Error(tr("无法加载界面图标", "Could not load icons"));
    const files = await response.json();
    for (const [name, svg] of Object.entries(files)) {
        icons.set(name, URL.createObjectURL(new Blob([svg], {type:"image/svg+xml"})));
    }
    document.documentElement.style.setProperty("--focus-icon", `url("${icons.get("lock-focus")}")`);
}
const icon = (name, cls="") => icons.has(name) ? `<img alt="" class="${cls}" src="${icons.get(name)}">` : "";
const btn = (id, label, cls="") => `<button type="button" id="${id}" class="${cls}">${label}</button>`;
const notice = (kind, title, detail="") => `<aside role="status" class="notice ${kind}">${icon(({bad:"error",warn:"warning",good:"check"})[kind] || "info")}<div><strong>${enc(title)}</strong><small>${enc(detail)}</small></div></aside>`;
const hero = (name, title, sub) => `<header class="hero"><div class="badge">${icon(name)}</div><h1>${enc(title)}</h1><p class="sub">${enc(sub)}</p></header>`;
const heading = (title, dot="dot", action="") => `<header class="heading"><div class="row">${icon(dot)}<h2>${title}</h2></div>${action}</header>`;
const section = title => heading(title,"dot",btn("back",tr("返回", "Back"),"ghost"));
const pair = (label,value,cls="mono") => `<div class="line"><span>${label}</span><span class="${cls}">${enc(value)}</span></div>`;
const field = (id,label,help,secret=true,auto="off") => `<div class="field"><label for="${id}">${label}</label><div class="fieldbox">${secret?icon("lock","lock"):""}<input id="${id}" autocomplete="${auto}" type="${secret?"password":"text"}">${secret?`<button type="button" data-toggle="${id}" aria-label="${tr("显示", "Show ")}${label}">${icon("eye")}</button>`:""}</div><small>${help}</small></div>`;
function render(cls, html, busy=false) {
    lightClient?.stop();
    lightClient = null;
    card.className = cls;
    byId("language").disabled = busy;
    card.innerHTML = html;
    card.querySelectorAll("[data-toggle]").forEach(button => {
        button.onclick = () => {
            const input = document.getElementById(button.dataset.toggle);
            input.type = input.type === "text" ? "password" : "text";
            button.innerHTML = icon(input.type === "text" ? "eye-off" : "eye");
            button.setAttribute("aria-label", input.type === "text" ? tr("隐藏密码", "Hide password") : tr("显示密码", "Show password"));
        };
    });
    const exit = document.querySelector("#logout");
    if (exit) exit.onclick = async () => {
        try { await api("logout", {}); } catch (e) { if(e.status !== 401) return message(e.message); }
        clearSession(); showLogin();
    };
}
function message(text, kind="bad") {
    let el = document.querySelector("#feedback");
    if (!el) { el = document.createElement("div"); el.id="feedback"; card.append(el); }
    el.innerHTML = notice(kind, text);
}
function clearSession() {
    token = ""; sessionStorage.removeItem("xh-session"); file = null;
}
async function api(path, body, timeout=15000) {
    const options = {cache:"no-store",headers:{"X-XH-Session":token,"X-XH-Language":language},signal:AbortSignal.timeout(timeout)};
    if (body !== undefined) {
        options.method="POST";options.headers["X-XH-Request"]="1";
        options.headers["Content-Type"]="application/json";options.body=JSON.stringify(body);
    }
    const response = await fetch("/api/"+path, options);
    if (!response.ok) {
        const e = new Error(await response.text() || tr("设备请求失败", "Device request failed")); e.status=response.status; throw e;
    }
    const result=await response.json();
    if ((path==="status" || path==="manage") && (result.project!==projectId || result.model!==deviceModel))
        throw new DeviceMismatch(tr("设备项目或型号不匹配", "Unexpected device project or model"));
    return result;
}
const hasAdmin = s => s.admin_set ?? s.configured;
const enterPairing = () => tr("上电 3 秒后，按住 SW1 3–5 秒再松开，进入 3 分钟配对模式。短按 SW1 可取消。",
    "Wait 3 seconds after power-on. Hold SW1 for 3–5 seconds and release to enter pairing mode for 3 minutes. Press SW1 briefly to cancel.");
function showSetupBlocked() {
    const paired=state.pair_ap || state.pair_mode;
    render("setup",hero("lock-cyan",tr("暂时无法在网页配网", "Web setup unavailable"),
        paired?tr("若灯具已绑定蓝牙，请用已配对的蓝牙客户端设置管理密码，再返回此处登录。",
            "If the light is paired, set the admin password from a paired Bluetooth client, then return here to sign in."):enterPairing())+
        (paired?notice("",tr("正在申请蓝牙配对？", "Bluetooth pairing in progress?"),
            tr("请先在灯具上处理申请，再重新检查状态。", "Respond to the request on the light, then check again.")):"")+
        btn("retry",tr("重新检查", "Check again"),"primary"));
    byId("retry").onclick=start;
}
function showLogin() {
    render("login", hero("lock-cyan",tr("玄晖", "XuanHui"),tr("输入管理密码以调节灯光和管理设备", "Sign in to control your light and manage settings."))+
        `<form>${field("admin",tr("管理密码", "Admin password"),tr("点击右侧眼睛可显示明文密码", "Tap the eye to show your password."),true,"current-password")}<button class="primary">${tr("登录 →", "Sign in →")}</button></form>`);
    const form = card.querySelector("form");
    form.onsubmit = async event => {
        event.preventDefault();
        const submit = form.querySelector(".primary"); submit.disabled=true;
        try {
            const data = await api("login",{password:form.querySelector("input").value});
            token=data.token;sessionStorage.setItem("xh-session",token);
            state=await api("status");showLights();
        } catch(e) { message(e.message); } finally { submit.disabled=false; }
    };
}
async function showSetup() {
    const epoch = ++scanEpoch;
    const existing = hasAdmin(state);
    const autoScan = state.configured && !state.recovery_ap && !state.pair_ap;
    let selected, manual=!autoScan;
    render("setup",(existing?section(state.configured?tr("修改 Wi-Fi", "Change Wi-Fi"):tr("连接 Wi-Fi", "Connect Wi-Fi")):
        hero("wifi",tr("玄晖配网", "Set up XuanHui"),tr("连接 2.4 GHz Wi-Fi 并设置设备管理密码（无需用户名）", "Join a 2.4 GHz Wi-Fi network and set an admin password. No username needed.")))+
        (state.pair_ap?notice("",tr("热点仅在 3 分钟配对期间开放", "Hotspot available during the 3-minute pairing window"),
            tr("配网成功后，灯具会启用局域网并关闭热点。", "After setup, the light enables LAN and closes the hotspot.")):"")+
        `<div class="group"><div class="tools"><strong>2.4 GHz Wi-Fi</strong>${btn("rescan",tr("扫描网络", "Scan networks"),"ghost")}${btn("hidden",tr("手动输入", "Enter manually"),"ghost")}</div><div id="networks" class="list"></div></div>
        <form><div id="manual" hidden>${field("ssid",tr("网络名称（SSID）", "Network name (SSID)"),tr("区分大小写，仅支持 2.4 GHz", "Case-sensitive. 2.4 GHz only."),false)}</div>
        <div id="wifiField">${field("wifi",tr("Wi-Fi 密码", "Wi-Fi password"),tr("开放网络可留空", "Leave blank for an open network."),true)}</div>
        ${existing?"":field("admin",tr("设置管理密码", "Set admin password"),tr("8–64 字节，用于后续登录设备与升级固件", "Use 8–64 bytes. You’ll need this password to sign in and update firmware."),true,"new-password")}
        ${state.configured?notice("",tr("换网时连接会短暂中断", "Wi-Fi will disconnect briefly"),tr("请将手机或电脑连接到新 Wi-Fi，再打开管理页。", "Join the new network on your phone or computer, then open the console.")):""}
        <button class="primary">${tr("保存并连接 →", "Save and connect →")}</button></form>`);
    const list=card.querySelector("#networks"), form=card.querySelector("form"), ssid=card.querySelector("#ssid");
    const rescan=byId("rescan"), hidden=byId("hidden"), wifi=byId("wifi"), wifiField=byId("wifiField");
    let networks=[], scanning=false, scanned=false, scanError="";
    function draw() {
        list.innerHTML=scanning?`<div class="row" role="status">${icon("loader","spinner")}${tr("正在扫描 2.4 GHz Wi-Fi…", "Scanning for 2.4 GHz networks…")}</div>`:
            scanError?notice("bad",tr("扫描失败", "Scan failed"),scanError):
            !scanned?notice("",tr("尚未扫描附近网络", "Nearby networks not scanned"),tr("可以直接填写网络名称。", "You can enter the network name directly.")):
            !networks.length?notice("",tr("暂未找到 2.4 GHz 网络", "No 2.4 GHz networks found"),tr("可以重新扫描或手动输入 SSID。", "Scan again or enter the SSID manually.")):"";
        for (const ap of networks) {
            const row=document.createElement("button"); row.type="button";row.className="network";
            const active=!manual && ap===selected;
            row.setAttribute("aria-pressed",active);
            const level=ap.rssi>=-60?"strong":ap.rssi>=-75?"medium":"weak";
            row.innerHTML=icon("wifi-"+level)+`<span class="copy"><strong>${enc(ap.ssid)}</strong><small>${state.ip && ap.ssid===state.ssid?tr("已连接", "Connected"):"2.4 GHz"} · ${ap.locked?tr("加密", "Secured"):tr("开放", "Open")} · ${tr("信号", "")}${({strong:tr("强", "Strong signal"),medium:tr("中", "Fair signal"),weak:tr("弱", "Weak signal")})[level]}</small></span>`+icon(ap.locked?"lock":"unlock")+icon(active?"check":"chevron");
            row.onclick=()=>{if(manual || selected!==ap) wifi.value="";selected=ap;manual=false;draw();};
            list.append(row);
        }
        byId("manual").hidden=!manual;
        hidden.hidden=manual && !selected;
        hidden.textContent=manual?tr("使用所选网络", "Use selected network"):tr("手动输入", "Enter manually");
        wifiField.querySelector("small").textContent=manual?tr("开放网络可留空", "Leave blank for an open network."):tr("输入所选网络的密码。", "Enter the network password.");
        wifiField.hidden=!manual && (!selected || !selected.locked);
        wifi.required=!manual && !!selected?.locked;
        ssid.required=manual;
    }
    async function scan() {
        if (scanning) return;
        scanning=rescan.disabled=true;
        scanError="";
        draw();
        try {
            const aps=await api("scan");
            if (epoch!==scanEpoch || !list.isConnected) return;
            const seen=new Set(); networks=aps.filter(ap=>!seen.has(ap.ssid) && seen.add(ap.ssid));
            const previous=selected;
            selected=networks.find(ap=>ap.ssid===previous?.ssid);
            // Only auto-select on the LAN form, not while someone is typing a SSID.
            if (!selected && !manual) {
                if (!previous) selected=networks[0];
                else wifi.value="";
                if (!selected) manual=true;
            }
            scanned=true;
        } catch(e) {
            if (epoch!==scanEpoch || !list.isConnected) return;
            if(e.status===401){clearSession();showLogin();return;}
            scanError=e.message;
            if (!selected) manual=true;
        } finally {
            scanning=rescan.disabled=false;
            if (epoch===scanEpoch && list.isConnected) draw();
        }
    }
    hidden.onclick=()=>{wifi.value="";manual=!manual || !selected;draw();if(manual) ssid.focus();};
    rescan.onclick=scan;
    if (byId("back")) byId("back").onclick=showManagement;
    form.onsubmit=async event=>{
        event.preventDefault();
        const network=manual?ssid.value:selected?.ssid;
        if (!network) return message(tr("请选择网络或输入网络名称", "Choose a network or enter its name."));
        const data={ssid:network,wifi:manual||selected.locked?wifi.value:""};
        if (!existing) data.admin=byId("admin").value;
        const before=state, oldView=before.configured;
        const handoff=oldView?tr("请将手机连到所选 Wi-Fi，再打开设备管理页。", "Join the selected Wi-Fi network, then open the console."):tr("配网成功后热点会自动关闭。请将手机连到所选 Wi-Fi，再打开设备管理页。", "The hotspot will close after setup. Join the selected Wi-Fi network and open the console.");
        const host=/^xuanhui-hub(?:-[0-9a-f]{4})?\.local$/.test(before.hostname) ? before.hostname : "";
        const address=host ? tr("设备管理地址为 ", "Device address: ")+host :
            tr("可在路由器中查看灯具的局域网 IP", "Find the lamp's LAN IP on your router");
        const lanLink=host ? `<a class="button primary" href="http://${host}">${tr("打开", "Open")} ${host} →</a>` : "";
        if (byId("back")) byId("back").disabled=true;
        form.querySelector(".primary").disabled=true;
        let accepted=false;
        try {await api("setup",data);accepted=true;}
        catch(e){
            // A channel change can disconnect the phone before the reply arrives.
            if(e.status){
                if (byId("back")) byId("back").disabled=false;
                form.querySelector(".primary").disabled=false;
                if(e.status===401){clearSession();return showLogin();}
                return message(e.message);
            }
        }
        render("connect",hero("wifi",tr("正在连接 Wi-Fi…", "Connecting to Wi-Fi…"),tr("设备正在接入 ", "Joining ")+network)+`<progress aria-label="${tr("正在连接", "Connecting")}"></progress>`+
            notice("",address,handoff));
        let failure="";
        for(let i=0;i<32;i++){
            await delay(1000);
            try {state=await api("status");} catch (e) {
                if (e instanceof DeviceMismatch) {failure=e.message;break;}
                if (i<2) continue;
                break;
            }
            if (!before.boot || state.boot!==before.boot) break;
            if (state.connecting) {accepted=true;continue;}
            if (state.error) {failure=state.error;break;}
            if (state.configured && state.ip) {
                // Without an acknowledgement, the old connection cannot prove a
                // password change. A new SSID or first setup can still confirm it.
                const changed=!oldView || (before.ssid && before.ssid!==network);
                if (state.ssid!==network || (!accepted && !changed)) {
                    if (i<2) continue;
                    break;
                }
                const link="http://"+state.ip;
                render("setup",hero("check",tr("Wi-Fi 配网成功", "Wi-Fi connected"),tr("已连接到 ", "Connected to ")+state.ssid)+
                    `<div class="group"><span class="label">${tr("新设备访问地址", "Device address")}</span><div class="readout">${host ? `<a href="http://${host}">http://${host}</a>` : ""}<small>${tr("局域网 IP", "Local IP")} · <a href="${enc(link)}">${enc(state.ip)}</a></small></div></div>`+
                    notice("",tr("使用管理密码登录", "Sign in with your admin password"),handoff)+
                    `<a class="button primary" href="${enc(link)}">${tr("前往登录 →", "Sign in →")}</a>`);
                return;
            }
        }
        const retryHint=oldView?tr("若连接失败，设备会重试原先保存的 Wi-Fi。", "If this fails, the device will try its previous Wi-Fi network."):
            (before.pair_ap?tr("若热点已关闭，请重新进入配对模式。", "If the hotspot has closed, re-enter pairing mode. "):"")+
            tr("连接热点后打开 192.168.4.1 重试。", "Join the hotspot and open 192.168.4.1 to retry.");
        render("connect",hero("wifi",failure?tr("未能完成配网", "Wi-Fi setup failed"):tr("请确认设备连接", "Check the connection"),network)+
            notice(failure?"bad":"",failure||tr("当前页面未收到最终结果", "Connection status unknown"),failure?retryHint:[handoff, retryHint, host?"":address].filter(Boolean).join(" "))+
            (failure?"":lanLink)+btn("retry",tr("重新检查当前连接", "Check connection again"),failure?"primary":"ghost"));
        document.querySelector("#retry").onclick=start;
    };
    if (autoScan) await scan();
    else draw();
}
function showManagement() {
    const item = (id, name, detail="") => btn(id,
        `<span>${name}</span><span class="row">${enc(detail)}${icon("chevron")}</span>`,"line");
    const lamp=state.lamp_power;
    const access=state.authenticated && typeof state.ble_enabled==="boolean";
    const pairing=state.ble && (state.ble_enabled!==false || state.pair_mode);
    render("management",section(tr("设备管理", "Settings"))+
        '<div class="panel">'+pair(tr("设备", "Device"),tr("玄晖", "XuanHui"),"name")+
        pair("Wi-Fi",state.ip?state.ssid:state.recovery_ap||state.pair_ap?tr("维护热点", "Recovery hotspot"):tr("等待连接", "Waiting to connect"))+
        pair(tr("本地地址", "Local address"),state.ip || location.hostname)+'</div>'+
        '<div class="panel">'+(lamp?item("lamp-power",tr("功率与亮度", "Power and brightness"),lamp.full_mw?
            lamp.full_mw/1000+" W · "+rangeText(lamp):tr("待设置", "Not set")):"")+
        (state.homekit?item("homekit",tr("智能家居", "Smart home"),"HomeKit"):"")+
        (pairing?item("ble",tr("蓝牙控灯", "Bluetooth control"),"BLE"):"")+
        (access?item("access",tr("连接与开发者模式", "Connections & developer mode")):"")+
        item("maintenance",tr("维护热点", "Recovery hotspot"))+item("edit",state.configured?tr("修改 Wi-Fi", "Change Wi-Fi"):tr("连接 Wi-Fi", "Connect Wi-Fi"))+item("firmware",tr("固件更新", "Firmware update"),state.version)+
        '</div>'+btn("logout",tr("退出登录", "Sign out"),"ghost"));
    byId("back").onclick=()=>showLights();
    byId("edit").onclick=showSetup;
    if (state.homekit) byId("homekit").onclick=showHomeKit;
    if (pairing) byId("ble").onclick=showBluetooth;
    if (access) byId("access").onclick=showAccess;
    byId("maintenance").onclick=event=>showMaintenance(event.currentTarget);
    byId("firmware").onclick=async event=>{
        if (!state.signed_ota) return showFirmware();
        // A pending button press or a second client may have changed the policy.
        const button=event.currentTarget;
        button.disabled=true;
        try {
            const current=await api("status",undefined,6000);
            if (!button.isConnected) return;
            if (!current.authenticated) return requestError({status:401});
            state=current;
            showFirmware();
        } catch(e) { if (button.isConnected) requestError(e); }
        finally { button.disabled=false; }
    };
    if (lamp) byId("lamp-power").onclick=()=>showLampPower(showManagement);
}
function showAccess() {
    const title=tr("连接与开发者模式", "Connections & developer mode");
    const risk=tr("开发者模式允许安装未经签名的 .bin 固件，可能损坏设备。设置在重启后仍然有效，请在测试后关闭。",
        "Developer mode allows unsigned .bin firmware that could damage the device. This setting survives restarts. Turn it off after testing.");
    const restore=tr("可用已配对的蓝牙客户端恢复局域网，也可进入配对模式，连接维护热点重新配网。",
        "Restore LAN from a paired Bluetooth client, or enter pairing mode and join the recovery hotspot to set up Wi-Fi again.");
    render("access",section(title)+'<div id="access-status" class="stack">'+tr("正在读取状态…", "Reading status…")+'</div>');
    const panel=byId("access-status");
    let timer, epoch=0, previous="";
    byId("back").onclick=()=>{clearTimeout(timer);showManagement();};
    function draw(s) {
        const key=JSON.stringify([s.ble_enabled,s.ble_bonds,s.lan_enabled,s.configured,s.developer,s.developer_pending]);
        if (key===previous) return;
        previous=key;
        const toggle=(id,label,disabled=false)=>`<div class="line"><span>${label}</span><button type="button" id="${id}" role="switch" aria-label="${label}" aria-checked="${s[id]}" ${disabled?"disabled":""}></button></div>`;
        const pending=s.developer_pending;
        panel.innerHTML='<div class="panel">'+
            toggle("ble_enabled",tr("蓝牙控灯", "Bluetooth control"),!s.lan_enabled || !s.configured)+
            toggle("lan_enabled",tr("局域网", "LAN"),s.lan_enabled && !(s.ble_enabled && s.ble_bonds>0))+'</div>'+
            '<p class="sub">'+tr("停用局域网前，请先配对并连接蓝牙客户端。", "Pair and connect a Bluetooth client before turning off LAN. ")+restore+'</p>'+
            '<div class="panel">'+toggle("developer",tr("开发者模式", "Developer mode"),pending)+'</div>'+
            (pending?notice("warn",tr("等待按键确认", "Waiting for confirmation"),
                tr("保持关灯，在申请后 60 秒内短按 SW1 确认。请勿长按。", "Keep the light off and briefly press SW1 within 60 seconds of your request. Do not hold it down."))+
                btn("cancel-dev",tr("取消申请", "Cancel request")):
                notice("warn",s.developer?tr("已允许未签名固件", "Unsigned firmware allowed"):tr("开启前请关灯", "Turn off the light before enabling"),risk));
        byId("ble_enabled").onclick=()=>update({ble_enabled:!s.ble_enabled});
        byId("lan_enabled").onclick=()=>{
            if (!s.lan_enabled || confirm(tr("停用局域网将断开网页控制台。确认已连接蓝牙客户端并继续？", "Turning off LAN disconnects this console. Is a paired Bluetooth client connected? Continue?")+"\n"+restore))
                update({lan_enabled:!s.lan_enabled});
        };
        byId("developer").onclick=()=>{
            if (s.developer || confirm(risk+"\n"+tr("关灯后申请开启，并在 60 秒内短按 SW1 确认？", "Request activation with the light off and briefly press SW1 within 60 seconds to confirm?")))
                update({developer:!s.developer});
        };
        if (pending) byId("cancel-dev").onclick=()=>update({developer:false});
    }
    function lanOff(confirmed) {
        clearSession();
        render("access",heading(title)+notice(confirmed?"":"warn",confirmed?tr("局域网已停用", "LAN disabled"):
            tr("未收到回复，局域网可能已停用", "No reply. LAN may be disabled."),restore)+btn("retry",tr("重新连接", "Reconnect"),"primary"));
        byId("retry").onclick=start;
    }
    async function update(body) {
        if (!panel.isConnected) return;
        const id=++epoch;
        clearTimeout(timer);
        if (body) {
            previous="";
            card.querySelectorAll("button").forEach(b=>b.disabled=true);
        }
        try {
            const s=await api(body?"manage":"status",body,6000);
            if (!panel.isConnected || id!==epoch) return;
            if (!s.authenticated) return requestError({status:401});
            if (body?.lan_enabled===false && !s.lan_enabled) return lanOff(true);
            const expired=state.developer_pending && !s.developer_pending && !s.developer && !body;
            state=s;
            byId("feedback")?.remove();
            draw(s);
            if (expired) message(tr("未确认开启，开发者模式保持关闭。", "Activation was not confirmed. Developer mode is off."),"warn");
            if (s.developer_pending) timer=setTimeout(()=>update(),1500);
        } catch (e) {
            if (!panel.isConnected || id!==epoch) return;
            if (body?.lan_enabled===false && !e.status) return lanOff(false);
            draw(state);
            requestError(e);
            if (state.developer_pending && e.status!==401) timer=setTimeout(()=>update(),2000);
        } finally {
            if (panel.isConnected && body) byId("back").disabled=false;
        }
    }
    update();
}
function showBluetooth() {
    render("bluetooth",section(tr("蓝牙控灯", "Bluetooth control"))+
        `<div id="ble-status" class="panel">${tr("正在读取状态…", "Reading status…")}</div>
        <div id="ble-window" class="line" hidden>
            <strong id="ble-label"></strong><span id="ble-time" class="mono"></span>
        </div>
        <div id="ble-hint" role="status" class="sub"></div>
        <button type="button" id="ble-cancel" hidden>${tr("退出配对模式", "Exit pairing mode")}</button>
        <div id="ble-lan" class="sub" hidden>${tr("请先启用局域网，再解除蓝牙配对。","Enable LAN before removing Bluetooth pairings.")}</div>
        <button type="button" id="ble-clear" hidden>${tr("解除所有蓝牙配对", "Remove all Bluetooth pairings")}</button>`);
    const panel=byId("ble-status"), pairing=byId("ble-window"), hint=byId("ble-hint");
    const cancel=byId("ble-cancel"), clear=byId("ble-clear");
    let timer, expiry, epoch=0;
    function hideWindow() {
        clearTimeout(expiry);
        pairing.hidden=cancel.hidden=true;
        hint.textContent="";
    }
    function pause() {
        ++epoch;
        clearTimeout(timer);
        hideWindow();
        clear.disabled=true;
    }
    function visibility() {
        if (document.hidden) pause();
        else update();
    }
    function leave() {
        pause();
        document.removeEventListener("visibilitychange",visibility);
    }
    function draw(s, elapsed) {
        panel.innerHTML=pair(tr("蓝牙名称","Bluetooth name"),s.name,"name")+
            pair(tr("当前连接","Connected"),s.connections+" / 2")+
            pair(tr("已配对","Paired"),s.bonds+" / 5");
        clear.hidden=!s.bonds && !s.incomplete_bonds;
        clear.disabled=!s.available || s.securing===true || state.lan_enabled===false;
        byId("ble-lan").hidden=clear.hidden || state.lan_enabled!==false;
        hideWindow();
        const left=s.remaining_s*1000-elapsed;
        const open=s.physical_pairing && s.pair_mode && left>0;
        if (open) {
            byId("ble-label").textContent=s.pending?tr("等待按键确认", "Awaiting confirmation"):tr("配对模式", "Pairing mode");
            byId("ble-time").textContent=Math.ceil(left/1000)+tr(" 秒"," s");
            pairing.hidden=cancel.hidden=false;
            expiry=setTimeout(hideWindow,left);
        }
        if (s.securing) cancel.hidden=false;
        hint.textContent=!s.available?tr("蓝牙暂不可用。请用 SW1 重新开启配对窗口重试。","Bluetooth unavailable. Reopen the pairing window with SW1 to retry."):
            s.securing?tr("已同意，正在完成加密绑定。请在原时限内完成系统配对，最多 30 秒。","Approved. Finish system pairing within 30 seconds and before the original window expires."):
            open && s.pending?tr("灯具三闪后常亮。仅确认自己发起的申请。按下 SW2 中键同意，向 Type-C 接口拨动拒绝。请在剩余时间内完成配对，确认后最多 30 秒。",
                "After three flashes the light stays on. Approve only your own request. Press the center of SW2 to accept or move it toward USB-C to reject. Finish within 30 seconds of approval and before the timer ends."):
            s.local_bond_clear && (s.bonds>=5 || s.incomplete_bonds)?
                (s.incomplete_bonds?tr("蓝牙绑定记录不完整。","Incomplete Bluetooth records. "):tr("已配对 5 台设备。","Five devices are paired. "))+
                tr("若无法从局域网解除全部配对，可在配对窗口内将 SW2 向远离 Type-C 口的一侧拨住 6 秒，松开半秒，10 秒内再向同侧拨住 2 秒。将清除所有蓝牙绑定，保留其他设置。",
                   "If LAN is unavailable, open the pairing window. Hold SW2 away from USB-C for 6 s, release for half a second, then hold the same way for 2 s within 10 s. This clears all Bluetooth pairings and keeps other settings."):
            s.bonds>=5?tr("已配对 5 台设备。添加新设备前需解除所有蓝牙配对。","Five devices are paired. Remove all Bluetooth pairings before adding another device."):
            open?tr("在玄晖 App 中通过蓝牙添加上方灯具。灯具三闪后，按下 SW2 中键同意。短按 SW1 可取消。",
                "Add this light over Bluetooth in the XuanHui app. After three flashes, press the center of SW2 to accept. Press SW1 briefly to cancel."):
            s.connections>=2?enterPairing()+tr("开启时会断开较早连接的一台，为新设备预留名额。"," The earlier connection will be dropped to make room for the new device."):
            enterPairing();
    }
    async function update(body) {
        clearTimeout(timer);
        const id=++epoch, start=performance.now();
        if (body) {
            hideWindow();
            clear.disabled=true;
        }
        try {
            const s=await api("ble",body,6000);
            if (id!==epoch || !panel.isConnected) return;
            draw(s,performance.now()-start);
        } catch(e) {
            if (id!==epoch || !panel.isConnected) return;
            pause();
            if (e.status===401) {leave();return requestError(e);}
            panel.textContent=tr("状态未知","Status unknown");
            hint.textContent=e.status?e.message:tr("未收到设备回复，正在重新读取状态…","No response. Checking status again…");
        }
        timer=setTimeout(()=>update(),cancel.hidden?3000:1000);
    }
    cancel.onclick=()=>update({pair:false});
    clear.onclick=()=>{
        if (confirm(tr("断开所有蓝牙连接并解除配对？再次配对前，还需在各设备的系统蓝牙设置中忽略这盏灯。",
            "Disconnect all Bluetooth devices and remove all pairings? Before pairing again, forget this light in each device’s Bluetooth settings.")))
            update({clear:true,confirm:true});
    };
    byId("back").onclick=()=>{leave();showManagement();};
    document.addEventListener("visibilitychange",visibility);
    update();
}
function showHomeKit() {
    render("homekit",section("HomeKit")+`<div id="hk" class="stack" aria-live="polite">${tr("正在读取状态…", "Reading status…")}</div>`);
    const panel=byId("hk");
    byId("back").onclick=showManagement;
    let epoch=0, previous="", timer;
    function draw(h) {
        const key=JSON.stringify([h.name,h.instance,h.language,h.enabled,h.failed,h.online,h.paired,!!h.sessions,h.code,h.payload]);
        if (key===previous) return;
        previous=key;
        const ready=h.enabled && h.online && !h.failed;
        const status=h.failed?tr("服务启动异常", "Startup failed"):!h.enabled?tr("已停用", "Disabled"):!ready?tr("等待连接 Wi-Fi", "Waiting for Wi-Fi"):h.paired?tr("已配对", "Paired"):tr("等待配对", "Ready to pair");
        panel.innerHTML=`<div class="panel"><div class="line"><span>${tr("启用 HomeKit", "Enable HomeKit")}</span>`+
            `<button id="hk-toggle" role="switch" aria-label="${tr("启用 HomeKit", "Enable HomeKit")}" aria-checked="${h.enabled}"></button></div>`+
            pair(tr("配件名称", "Accessory name"),h.instance || h.name,"name")+pair(tr("状态", "Status"),status,h.failed?"amber":"cyan")+
            (ready && h.paired?pair(tr("控制器", "Controller"),h.sessions?tr("已连接", "Connected"):tr("未连接", "Disconnected"),"name"):"")+'</div>';
        if (!state.name_sync) {
            const nextLanguage=h.language==="en"?"zh":"en";
            const nextName=nextLanguage==="zh"?"玄晖":"XuanHui";
            panel.querySelector(".panel").insertAdjacentHTML("beforeend",
                `<div class="line"><span>${tr("配件名称", "Accessory name")}</span>`+
                btn("hk-language",tr("切换为 ", "Change to ")+nextName)+"</div>");
            byId("hk-language").onclick=()=>{
                const prompt=tr(`将配件名改为“${nextName}”？设备会关灯并重启，保留现有配对。`,
                    `Change the accessory name to “${nextName}”? The light will turn off and restart. Pairings will be kept.`);
                if (confirm(prompt)) update({language:nextLanguage});
            };
        }
        if (h.failed) panel.insertAdjacentHTML("beforeend",notice("warn",tr("HomeKit 暂不可用", "HomeKit is unavailable"),tr("请尝试重启设备，仍可使用网页管理和更新固件。", "Try restarting the device. The console and firmware updates are still available.")));
        else if (!h.enabled) panel.insertAdjacentHTML("beforeend",notice("",tr("已停止发现和控制", "Discovery and control are off"),tr("重新启用后会保留原有配对。", "Turning HomeKit back on will restore access for paired controllers.")));
        else if (h.paired) {
            panel.insertAdjacentHTML("beforeend",notice("good",tr("HomeKit 已配对", "HomeKit paired"),tr("如需更换控制平台，先在原平台移除这台灯具。", "To switch platforms, remove this light from the current platform first."))+
                btn("hk-unpair",tr("解除 HomeKit 配对", "Unpair HomeKit")));
            byId("hk-unpair").onclick=()=>{
                if (confirm(tr("解除所有 HomeKit 控制器的配对并关灯重启？Wi-Fi、管理密码和灯光设置将保留。", "Unpair all HomeKit controllers, turn off the light and restart? Wi-Fi, the admin password and lighting settings will be kept.")))
                    update({unpair:true,confirm:true});
            };
        } else if (ready && h.code && h.payload) {
            panel.insertAdjacentHTML("beforeend",
                `<div class="field"><label for="hk-code">${tr("HomeKit 配对码", "HomeKit setup code")}</label><div class="fieldbox">`+
                '<input id="hk-code" class="mono" readonly autocomplete="off">'+btn("hk-copy",tr("复制配对码", "Copy code"),"ghost")+'</div>'+
                `<small id="hk-hint">${tr("仅与可信控制器分享配对码和二维码。", "Share the setup code and QR code only with trusted controllers.")}</small></div>`+
                `<div class="group"><strong>Home Assistant</strong><p class="sub">${tr("在「设置 → 设备与服务」中找到上方设备，选择 HomeKit Device，输入配对码。", "Go to Settings → Devices & services. Select HomeKit Device for the light shown above and enter the code.")}</p></div>`+
                `<a class="button primary" href="https://my.home-assistant.io/redirect/integrations/" target="_blank" rel="noopener noreferrer">${tr("打开设备与服务 ↗", "Open Devices & services ↗")}</a>`+
                `<div class="group"><strong>${tr("Apple 家庭", "Apple Home")}</strong><p class="sub">${tr("如选择直接接入 Apple 家庭，点「添加配件」扫描下方二维码。两个平台请先选一个配对。", "To pair directly with Apple Home, tap Add Accessory and scan this code. Choose one platform for initial pairing.")}</p></div>`+
                `<canvas id="hk-qr" role="img" aria-label="${tr("Apple 家庭配对二维码", "Apple Home pairing QR code")}"></canvas>`);
            const input=byId("hk-code"), hint=byId("hk-hint");
            input.value=h.code;
            byId("hk-copy").onclick=async()=>{
                try {
                    await navigator.clipboard.writeText(input.value);
                    hint.textContent=tr("配对码已复制", "Code copied");
                } catch {
                    input.focus();input.select();input.setSelectionRange(0,input.value.length);
                    let copied=false;
                    try { copied=document.execCommand("copy"); } catch {}
                    hint.textContent=copied?tr("配对码已复制", "Code copied"):tr("已选中配对码，请长按或按 Ctrl / ⌘ + C 复制。", "Code selected. Touch and hold or press Ctrl / ⌘ + C to copy.");
                }
            };
            const qr=qrcode(0,"M");
            qr.addData(h.payload,"Alphanumeric");
            qr.make();
            const canvas=byId("hk-qr"), n=qr.getModuleCount(), pixel=6;
            canvas.width=canvas.height=(n+8)*pixel;
            const ctx=canvas.getContext("2d");
            ctx.fillStyle="white";ctx.fillRect(0,0,canvas.width,canvas.height);
            ctx.fillStyle="black";
            for (let y=0;y<n;y++) for (let x=0;x<n;x++)
                if(qr.isDark(y,x)) ctx.fillRect((x+4)*pixel,(y+4)*pixel,pixel,pixel);
        }
        byId("hk-toggle").onclick=()=>update({enabled:!h.enabled});
    }
    async function update(body) {
        if (!panel.isConnected) return;
        clearTimeout(timer);
        const id=++epoch;
        if (body) panel.querySelectorAll("button").forEach(b=>b.disabled=true);
        try {
            const h=await api("homekit",body,6000);
            if (id!==epoch || !panel.isConnected) return;
            if (h.restarting) {
                clearSession();
                render("connect",hero("check",body?.language?tr("配件名称已保存", "Accessory name saved"):tr("已解除配对", "Unpaired"),tr("设备正在关灯重启，稍后请重新登录。", "The light is turning off and restarting. Sign in again in a moment."))+btn("retry",tr("重新连接", "Reconnect"),"primary"));
                byId("retry").onclick=start;
                return;
            }
            if (body) previous="";
            draw(h);
        } catch(e) {
            if (id!==epoch || !panel.isConnected) return;
            previous="";
            panel.replaceChildren();
            if(e.status===401) return requestError(e);
            panel.innerHTML=notice("warn",e.status?e.message:tr("暂时无法读取 HomeKit 状态，正在重试…", "Unable to read HomeKit status. Retrying…"));
        }
        timer=setTimeout(()=>update(),2000);
    }
    update();
}
function requestError(e) {
    if (e.status===401) {
        clearSession();
        showLogin();
        return message(tr("登录已过期，请重新登录。", "Session expired. Sign in again."));
    }
    message(e.status?e.message:tr("未收到设备的回复，请检查连接后重试。", "No response. Check the connection and try again."));
}
async function showMaintenance(button) {
    button.disabled=true;
    try {
        const ap=await api("maintenance");
        if (!button.isConnected) return;
        render("maintenance",section(tr("维护热点", "Recovery hotspot"))+
            (typeof state.pair_mode==="boolean"?`<p class="sub">${enterPairing()}</p>`+
                notice("",tr("请提前保存 WPA2 热点信息", "Save the WPA2 hotspot details"),
                    tr("即使局域网已停用，也可在配对模式下连接维护热点。", "The recovery hotspot is available during pairing even when LAN is disabled.")):
                notice("",tr("请提前保存热点信息", "Save the hotspot details in advance.")))+
            `<div class="field"><span class="label">${tr("热点名称", "Hotspot name")}</span><div class="readout mono">${enc(ap.ssid)}</div></div>
            <div class="field"><label for="secret">${tr("热点密码", "Hotspot password")}</label><div class="fieldbox">
            <input class="mono" type="password" readonly autocomplete="off" id="secret">
            <button type="button" data-toggle="secret" aria-label="${tr("显示热点密码", "Show hotspot password")}">${icon("eye")}</button></div></div>
            <div class="field"><span class="label">${tr("管理地址", "Console address")}</span><div class="readout mono">http://${enc(ap.ip)}</div></div>`+
            notice("",tr("连上热点后，打开管理地址", "Join the hotspot and open the console"),tr("使用原管理密码登录，即可换网或升级固件。", "Sign in with your admin password to change Wi-Fi or update firmware.")));
        byId("secret").value=ap.password;
        byId("back").onclick=showManagement;
    } catch (e) {
        if (button.isConnected) requestError(e);
    } finally {
        button.disabled=false;
    }
}
async function confirmLampOff(boot) {
    // A command acknowledgement can precede the fade and the final EN/PWM readback.
    const deadline=performance.now()+2500;
    for (;;) {
        const remaining=Math.floor(deadline-performance.now());
        if (remaining<=0) return false;
        let view;
        try { view=await api("light",undefined,remaining); }
        catch (e) {
            if (e.status===401) throw e;
            return false;
        }
        if (view.boot!==boot || view.on!==false) return false;
        const out=view.output;
        if (view.pending===false && view.fading===false && out?.source==="gpio_ledc" &&
            out.applied_version===view.version && out.en===false && out.active===false &&
            out.warm_count===0 && out.cool_count===0) return true;
        await delay(100);
    }
}
function showLampPower(back) {
    const config=state.lamp_power;
    const {min,max}=brightnessBounds(config);
    const watts=(id,name,min,value,help)=>`<div class="field"><label for="${id}">${name}${tr("输入功率（W）", " power (W)")}</label>
        <div class="fieldbox"><input id="${id}" inputmode="decimal" type="number" min="${min}" max="1000" step="0.1" required value="${config.full_mw?value/1000:""}"></div>
        <small>${help}</small></div>`;
    const limit=(id,name,value)=>`<div class="field"><label for="${id}">${name}${tr("亮度", " brightness")}</label>
        <div class="fieldbox"><input id="${id}" inputmode="numeric" type="number" min="1" max="100" step="1"
            required value="${value}" aria-describedby="range-info"><span class="sub">%</span></div></div>`;
    render("config",section(tr("灯具功率与亮度", "Power and brightness"))+
        `<p class="sub">${tr("更换灯具后，请更新 USB 端的输入功率。", "Update the USB input power values when you change lights.")}</p><form>`+
        watts("lamp-full",tr("满亮", "Full brightness"),0.1,config.full_mw,tr("取 100% 亮度下纯暖、混光、纯冷的最大值。", "Use the highest reading at 100% brightness across warm, mixed and cool light."))+
        watts("lamp-idle",tr("待机", "Standby"),0,config.idle_mw,tr("填写关灯时的功率，须小于满亮功率。", "Enter power use with the light off. It must be below full power."))+
        `<div class="limits group"><div class="tools"><strong>${tr("亮度范围", "Brightness range")}</strong>`+
        btn("reset-range",tr("恢复 1%–100%", "Reset to 1%–100%"),"ghost")+'</div><div class="limit-fields">'+
        limit("lamp-min",tr("最低", "Min."),min)+limit("lamp-max",tr("最高", "Max."),max)+'</div>'+
        '<small id="range-info" role="status"></small></div>'+
        notice("",tr("保存时会先关灯", "Saving will turn off the light"),tr("用首页开关或拨轮中键重新开灯。", "Use the main switch on screen or press the center of the wheel to turn it back on."))+
        `<button class="primary">${tr("保存并关灯", "Save and turn off")}</button></form>`);
    const form=card.querySelector("form");
    const low=byId("lamp-min"), high=byId("lamp-max"), hint=byId("range-info");
    const reset=byId("reset-range"), submit=form.querySelector(".primary");
    function checkRange() {
        const error=!low.validity.valid || !high.validity.valid?tr("请输入 1 到 100 之间的整数。", "Enter whole numbers from 1 to 100."):
            low.valueAsNumber>=high.valueAsNumber?tr("最低亮度须小于最高亮度。", "Minimum brightness must be below maximum brightness."):"";
        hint.textContent=error || tr("网页和拨轮共用，供电不足时会自动限亮。", "Applies to the console and the wheel. Brightness may be limited by available power.");
        hint.classList.toggle("invalid",!!error);
        for (const input of [low,high]) input.setAttribute("aria-invalid",!!error);
        submit.disabled=!!error;
        return !error;
    }
    low.oninput=high.oninput=checkRange;
    reset.onclick=()=>{
        low.value=1;
        high.value=100;
        checkRange();
    };
    checkRange();
    byId("back").onclick=()=>back();
    form.onsubmit=async event=>{
        event.preventDefault();
        const full=Math.round(byId("lamp-full").valueAsNumber*1000);
        const idle=Math.round(byId("lamp-idle").valueAsNumber*1000);
        if (!form.reportValidity() || !checkRange()) return;
        if (idle>=full) return message(tr("待机功率须小于满亮功率", "Standby power must be below full power."));
        const next={full_mw:full,idle_mw:idle,min_pct:low.valueAsNumber,max_pct:high.valueAsNumber};
        for (const control of form.elements) control.disabled=true;
        byId("back").disabled=true;
        try {
            // The power endpoint only shuts down the lamp for a changed setting.
            if (Object.keys(next).every(key=>next[key]===config[key])) await api("light",{on:false});
            state.lamp_power=await api("lamp-power",next);
            const off=await confirmLampOff(state.boot);
            render("config",heading(tr("灯具功率与亮度", "Power and brightness"))+notice(off?"good":"warn",tr("灯具设置已保存", "Lighting settings saved"),
                tr("亮度范围为 ", "Brightness range: ")+rangeText(state.lamp_power)+(off?tr("，灯已关闭。", ". The light is off."):tr("。未确认灯已关闭，请返回查看灯光状态。", ". Could not confirm shutdown. Check the light on the main screen.")))+
                btn("back",tr("返回灯光控制", "Back to light controls"),"primary"));
            byId("back").onclick=()=>showLights();
        } catch(e) {
            if (form.isConnected) {
                for (const control of form.elements) control.disabled=false;
                byId("back").disabled=false;
            }
            requestError(e);
        }
    };
}
function firmwareReadout() {
    return `<div class="group"><p class="label">${tr("当前运行固件", "Running firmware")}</p><div class="readout"><span class="mono">${enc(state.version)}</span><small>ESP32-C3 · ${tr("玄晖", "XuanHui")}</small></div></div>`;
}
async function inspectFirmware(next) {
    const signed=/\.xhota$/i.test(next.name);
    if (state.signed_ota && !signed && !state.developer)
        throw new Error(tr("请选择已签名的 .xhota 固件包。", "Choose a signed .xhota package."));
    if (signed ? !state.signed_ota : !/\.bin$/i.test(next.name))
        throw new Error(tr("固件文件类型不受支持。", "Unsupported firmware file type."));
    // A signed upload includes a 101-byte manifest outside the OTA partition.
    const offset=signed?101:0, length=next.size-offset;
    if (length>state.capacity || length<320)
        throw new Error(tr("固件不完整或超过分区容量。", "The firmware is incomplete or exceeds the partition size."));
    const bytes=new Uint8Array(await next.slice(0,offset+288).arrayBuffer());
    if (signed && (bytes[0]!==1 || new DataView(bytes.buffer).getUint32(1,true)!==length))
        throw new Error(tr("签名包格式或长度错误。", "Invalid package format or length."));
    const header=bytes.subarray(offset), view=new DataView(bytes.buffer,offset), text=new TextDecoder();
    const project=text.decode(header.slice(80,112)).split("\0")[0];
    const version=text.decode(header.slice(48,80)).split("\0")[0];
    if (header[0]!==0xe9 || view.getUint16(12,true)!==5 || view.getUint32(32,true)!==0xabcd5432 ||
        project!==projectId || project!==state.project || state.model!==deviceModel ||
        !/^[a-zA-Z0-9][a-zA-Z0-9.+-]{0,30}$/.test(version))
        throw new Error(tr("请选择 xuanhui-hub-v<版本> 对应的 ESP32-C3 应用固件。", "Choose ESP32-C3 application firmware for xuanhui-hub-v<version>."));
    if (state.signed_ota && (!/^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(-dev-no-pd)?$/.test(version) ||
        version.endsWith("-dev-no-pd")!==state.dev_board))
        throw new Error(state.dev_board?tr("请选择版本以 -dev-no-pd 结尾的开发板固件。", "Choose a development board build ending in -dev-no-pd."):
            tr("请选择正式版固件。", "Choose a production build."));
    // Plain LAN HTTP may lack Web Crypto. The device always verifies signed uploads.
    if (signed && globalThis.crypto?.subtle) {
        const hash=await crypto.subtle.digest("SHA-256",await next.slice(offset).arrayBuffer());
        if (!new Uint8Array(hash).every((v,i)=>bytes[5+i]===v))
            throw new Error(tr("固件摘要不符，请重新下载。", "Digest mismatch. Download the package again."));
    }
    return {version, image:Array.from(header.slice(176,208),v=>v.toString(16).padStart(2,"0")).join("")};
}
function showFirmware() {
    const selected=!!file, signed=state.signed_ota;
    const accept=signed?(state.developer?".xhota,.bin":".xhota"):".bin";
    const unsigned=signed && selected && /\.bin$/i.test(file.name);
    const hint=signed?tr("建议使用 .xhota 签名包，设备将验证签名。", "Use a signed .xhota package. The device verifies its signature.")+
        (state.developer?tr(" 开发者模式也允许 .bin。", " Developer mode also allows .bin files."):""):
        tr("更新时灯光会渐灭，重启后保持关灯。", "The light will fade out during the update and stay off after restart.");
    render("ota",section(tr("固件更新", "Firmware update"))+firmwareReadout()+
        `<div class="group"><button class="filebox" type="button" id="picker">${icon(selected?"file":"upload")}<span class="copy"><strong>${enc(file?.name || tr("未选择固件文件", "No firmware selected"))}</strong><small>${selected?enc(imageVersion)+" · "+(file.size/1024).toFixed(1)+" KiB":tr("ESP32-C3 应用镜像，最大 ", "ESP32-C3 application, up to ")+Math.floor(state.capacity/1024)+" KiB"}</small></span></button><small>${selected?tr("目标分区：", "Target partition: ")+enc(state.target):hint}</small><input type="file" id="file" accept="${accept}" hidden></div>`+
        (unsigned?notice("warn",tr("即将安装未签名的 .bin 固件", "Installing unsigned .bin firmware"),tr("请确认文件来源可信。", "Only proceed if you trust the source.")):"")+
        (selected?notice("warn",tr("更新期间请保持设备供电", "Keep power connected"),tr("设备会先关灯，再写入备用分区并重启。", "The light will turn off before the device writes the spare partition and restarts.")):"")+
        `<div class="actions">${btn("choose",selected?tr("更换固件", "Change file"):tr("选择 ", "Choose ")+(signed?".xhota":".bin"))}${btn("install",tr("安装并重启", "Install and restart"),selected?"primary":"")}</div>`);
    const input=byId("file");
    byId("choose").onclick=byId("picker").onclick=()=>input.click();
    byId("back").onclick=()=>{file=null;showManagement();};
    byId("install").disabled=!selected;
    byId("install").onclick=upload;
    input.onchange=async()=>{
        const next=input.files[0]; if(!next) return;
        file=null;
        byId("install").disabled=byId("choose").disabled=byId("picker").disabled=true;
        try {
            const target=await inspectFirmware(next);
            if (!input.isConnected) return;
            imageVersion=target.version;
            imageHash=target.image;
            file=next;showFirmware();
        } catch(e){if(input.isConnected){showFirmware();message(e.message);}}
    };
}
function phase(title, dot, step, detail, kind, label, bar=true) {
    render("ota",heading(title,dot)+`<div class="group"><div class="line"><span>${step}</span><span id="percent"></span></div>${bar?'<progress id="progress" max="100"></progress>':""}<small>${enc(detail)}</small></div>`+notice(kind,label)+
        `<button disabled class="primary">${icon("loader-dark","spinner")} ${title}…</button>`,true);
}
function upload() {
    if (!file) return;
    const selected=file;
    const pending={image:imageHash,version:imageVersion,boot:state.boot,slot:state.target,previous:state.version,
        previousImage:state.image,previousSlot:state.slot};
    const xhr=new XMLHttpRequest();
    xhr.open("POST","/api/ota");xhr.timeout=180000;
    xhr.setRequestHeader("X-XH-Request","1");xhr.setRequestHeader("X-XH-Session",token);
    xhr.setRequestHeader("X-XH-Language",language);
    xhr.setRequestHeader("Content-Type","application/octet-stream");
    phase(tr("正在上传固件", "Uploading firmware"),"dot",tr("1 / 3 · 正在上传固件", "1 / 3 · Uploading firmware"),selected.name,"warn",tr("请保持设备供电且勿关闭页面", "Keep power connected and leave this page open."));
    xhr.upload.onprogress=e=>{
        if(e.lengthComputable){const p=Math.round(e.loaded/e.total*100);document.querySelector("#progress").value=p;document.querySelector("#percent").textContent=p+"%";}
    };
    xhr.upload.onload=()=>phase(tr("设备正在安装固件", "Installing firmware"),"dot-wait",tr("2 / 3 · 正在校验固件", "2 / 3 · Checking firmware"),selected.name,"warn",tr("关键写入阶段，请保持设备供电", "Writing firmware. Keep power connected."));
    // Keep enough information to resume verification if the tab reloads during restart.
    sessionStorage.setItem("xh-update",JSON.stringify(pending));
    xhr.onload=()=>{
        if(xhr.status===200) return verifyBoot(pending);
        sessionStorage.removeItem("xh-update");
        if(xhr.status===401){clearSession();showLogin();return message(tr("登录已过期，请重新选择固件", "Session expired. Select the firmware again."));}
        showFailure(xhr.responseText || tr("固件写入失败", "Could not write firmware"));
    };
    xhr.onerror=xhr.ontimeout=()=>verifyBoot(pending);
    xhr.send(selected);
}
async function verifyBoot(pending) {
    phase(tr("等待设备重启上线", "Waiting for restart"),"dot-wait",tr("3 / 3 · 正在重新连接设备", "3 / 3 · Reconnecting"),tr("设备恢复网络后将核对实际运行的固件。", "The console will verify the running firmware once the device reconnects."),"",tr("请保持设备供电并连接到同一局域网", "Keep power connected and stay on the same network."));
    const until=Date.now()+90000;
    while(Date.now()<until){
        await delay(1200);
        try {state=await api("status");} catch (e) {
            if (!(e instanceof DeviceMismatch)) continue;
            sessionStorage.removeItem("xh-update");
            clearSession();
            return showFailure(e.message);
        }
        if(state.boot===pending.boot) continue;
        if (!state.valid) continue;
        sessionStorage.removeItem("xh-update");
        if(state.image!==pending.image || state.slot!==pending.slot || state.version!==pending.version) {
            clearSession();
            return showFailure(state.image===pending.previousImage && state.slot===pending.previousSlot
                ? tr("设备已回退到更新前的固件。", "The device rolled back to the previous firmware.") : tr("设备已重新上线，当前运行的镜像与本次目标不符。", "The device is online, but the running image does not match the update."));
        }
        clearSession();
        render("ota",heading(tr("固件更新成功", "Firmware updated"),"dot-success")+firmwareReadout()+
            notice("good",tr("设备已重新上线并验证运行固件", "Device online and firmware verified"),pending.previous+" → "+state.version+tr(" · 分区 ", " · Partition ")+state.slot+tr(" 已激活", " active"))+
            btn("back",tr("返回设备管理", "Back to settings"),"primary"));
        document.querySelector("#back").onclick=start;
        return;
    }
    showFailure(tr("暂未确认设备运行目标固件。请检查 Wi-Fi、电源和新分配的 IP，再检查设备状态。", "The update is unconfirmed. Check Wi-Fi, power and the new IP address, then check the device status."),pending);
}
function showFailure(reason,pending) {
    render("ota",heading(tr("固件更新失败或未确认", "Update failed or unconfirmed"),"dot-error")+notice("bad",reason)+
        (pending?btn("again",tr("再次检查更新结果", "Check update again"),"primary"):"")+btn("back",tr("返回设备状态", "Back to device status")));
    if(pending) document.querySelector("#again").onclick=()=>verifyBoot(pending);
    document.querySelector("#back").onclick=()=>{sessionStorage.removeItem("xh-update");file=null;start();};
}
async function start(){
    try{
        await loadIcons();
        const pending=JSON.parse(sessionStorage.getItem("xh-update") || "null");
        if(pending) return verifyBoot(pending);
        state=await api("status");
        if(state.authenticated) return showLights();
        clearSession();
        if(hasAdmin(state)) return showLogin();
        if(state.setup_allowed===false) return showSetupBlocked();
        return showSetup();
    }catch(e){
        if (e instanceof DeviceMismatch) {
            clearSession();
            render("",heading(e.message,"dot-error")+btn("retry",tr("重新连接", "Reconnect"),"primary"));
            byId("retry").onclick=start;
            return;
        }
        render("",heading(tr("无法连接到设备", "Cannot connect"),"dot-error")+notice("bad",tr("设备暂不可达", "Device unavailable"),tr("请确认当前 Wi-Fi 和设备地址。", "Check your Wi-Fi network and the device address."))+btn("retry",tr("重新连接", "Reconnect"),"primary"));
        document.querySelector("#retry").onclick=start;
    }
}
start();
