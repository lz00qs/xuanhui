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
    if (path==="status" && (result.project!==projectId || result.model!==deviceModel))
        throw new DeviceMismatch(tr("设备项目或型号不匹配", "Unexpected device project or model"));
    return result;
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
    let selected, manual=false;
    render("setup",(state.configured?section(tr("修改 Wi-Fi", "Change Wi-Fi")):
        hero("wifi",tr("玄晖配网", "Set up XuanHui"),tr("选择 2.4 GHz Wi-Fi 并设置设备管理密码（无需用户名）", "Choose a 2.4 GHz Wi-Fi network and set an admin password. No username needed.")))+
        `<div class="group"><div class="tools"><strong>2.4 GHz Wi-Fi</strong>${btn("rescan",tr("重扫", "Rescan"),"ghost")}${btn("hidden",tr("隐藏网络", "Hidden network"),"ghost")}</div><div id="networks" class="list"></div></div>
        <form><div id="manual" hidden>${field("ssid",tr("隐藏网络名称（SSID）", "Hidden network name (SSID)"),tr("区分大小写，仅支持 2.4 GHz", "Case-sensitive. 2.4 GHz only."),false)}</div>
        <div id="wifiField">${field("wifi",tr("Wi-Fi 密码", "Wi-Fi password"),tr("隐藏网络若为开放网络可留空", "Leave blank for an open network."),true)}</div>
        ${state.configured?"":field("admin",tr("设置管理密码", "Set admin password"),tr("8–64 字节，用于后续登录设备与升级固件", "Use 8–64 bytes. You’ll need this password to sign in and update firmware."),true,"new-password")}
        ${state.configured?notice("",tr("换网时连接会短暂中断", "Wi-Fi will disconnect briefly"),tr("请将手机或电脑连接到新 Wi-Fi，再打开管理页。", "Join the new network on your phone or computer, then open the console.")):""}
        <button class="primary">${tr("保存并连接 →", "Save and connect →")}</button></form>`);
    const list=card.querySelector("#networks"), form=card.querySelector("form"), ssid=card.querySelector("#ssid");
    const rescan=card.querySelector("#rescan"), hidden=card.querySelector("#hidden");
    let networks=[];
    function draw() {
        list.replaceChildren();
        for (const ap of networks) {
            const row=document.createElement("button"); row.type="button";row.className="network";
            const active=!manual && ap===selected;
            row.setAttribute("aria-pressed",active);
            const level=ap.rssi>=-60?"strong":ap.rssi>=-75?"medium":"weak";
            row.innerHTML=icon("wifi-"+level)+`<span class="copy"><strong>${enc(ap.ssid)}</strong><small>${state.ip && ap.ssid===state.ssid?tr("已连接", "Connected"):"2.4 GHz"} · ${ap.locked?tr("加密", "Secured"):tr("开放", "Open")} · ${tr("信号", "")}${({strong:tr("强", "Strong signal"),medium:tr("中", "Fair signal"),weak:tr("弱", "Weak signal")})[level]}</small></span>`+icon(ap.locked?"lock":"unlock")+icon(active?"check":"chevron");
            row.onclick=()=>{if(selected!==ap) form.querySelector("#wifi").value="";selected=ap;manual=false;draw();};
            list.append(row);
        }
        if (!networks.length) list.innerHTML=notice("",tr("暂未找到 2.4 GHz 网络", "No 2.4 GHz networks found"),tr("可以重新扫描或手动输入 SSID。", "Rescan or enter the SSID manually."));
        document.querySelector("#manual").hidden=!manual;
        hidden.textContent=manual && selected?tr("返回列表", "Show networks"):tr("隐藏网络", "Hidden network");
        byId("wifiField").querySelector("small").textContent=manual?tr("开放网络可留空", "Leave blank for an open network."):tr("输入所选网络的密码。", "Enter the network password.");
        document.querySelector("#wifiField").hidden=!manual && selected && !selected.locked;
        const wifiPassword = form.querySelector("#wifi");
        wifiPassword.required = !manual && !!selected?.locked;
        ssid.required=manual;
    }
    async function scan() {
        rescan.disabled=true;list.innerHTML=`<div class="row">${icon("loader","spinner")}${tr("正在扫描 2.4 GHz Wi-Fi…", "Scanning for 2.4 GHz networks…")}</div>`;
        try {
            const aps=await api("scan");
            if (epoch!==scanEpoch || !list.isConnected) return;
            const seen=new Set(); networks=aps.filter(ap=>!seen.has(ap.ssid) && seen.add(ap.ssid));
            selected=networks.find(ap=>ap.ssid===selected?.ssid) || networks[0];
            if (!selected) manual=true;
            draw();
        } catch(e) {
            if (!list.isConnected) return;
            if(e.status===401){clearSession();showLogin();return;}
            manual=true;draw();message(e.message);
        } finally {rescan.disabled=false;}
    }
    hidden.onclick=()=>{manual=!manual || !selected;draw();if(manual) ssid.focus();};
    rescan.onclick=scan;
    if (byId("back")) byId("back").onclick=showManagement;
    form.onsubmit=async event=>{
        event.preventDefault();
        const network=manual?ssid.value:selected?.ssid;
        if (!network) return message(tr("请选择网络或输入隐藏网络名称", "Choose a network or enter a hidden network name."));
        const data={ssid:network,wifi:manual||selected.locked?document.querySelector("#wifi").value:"",
            admin:document.querySelector("#admin")?.value || ""};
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
        const retryHint=oldView?tr("若连接失败，设备会重试原先保存的 Wi-Fi。", "If this fails, the device will try its previous Wi-Fi network."):tr("若仍能看到 XuanHui-XXXX 热点，请重新连接热点并打开 192.168.4.1 重试。", "If XuanHui-XXXX is still available, reconnect to it and open 192.168.4.1 to try again.");
        render("connect",hero("wifi",failure?tr("未能完成配网", "Wi-Fi setup failed"):tr("请确认设备连接", "Check the connection"),network)+
            notice(failure?"bad":"",failure||tr("当前页面未收到最终结果", "Connection status unknown"),failure?retryHint:[handoff, retryHint, host?"":address].filter(Boolean).join(" "))+
            (failure?"":lanLink)+btn("retry",tr("重新检查当前连接", "Check connection again"),failure?"primary":"ghost"));
        document.querySelector("#retry").onclick=start;
    };
    await scan();
}
function showManagement() {
    const item = (id, name, detail="") => btn(id,
        `<span>${name}</span><span class="row">${enc(detail)}${icon("chevron")}</span>`,"line");
    const lamp=state.lamp_power;
    render("management",section(tr("设备管理", "Settings"))+
        '<div class="panel">'+pair(tr("设备", "Device"),tr("玄晖", "XuanHui"),"name")+
        pair("Wi-Fi",state.ip?state.ssid:state.recovery_ap?tr("维护热点", "Recovery hotspot"):tr("等待连接", "Waiting to connect"))+
        pair(tr("本地地址", "Local address"),state.ip || location.hostname)+'</div>'+
        '<div class="panel">'+(lamp?item("lamp-power",tr("功率与亮度", "Power and brightness"),lamp.full_mw?
            lamp.full_mw/1000+" W · "+rangeText(lamp):tr("待设置", "Not set")):"")+
        (state.homekit?item("homekit",tr("智能家居", "Smart home"),"HomeKit"):"")+
        item("maintenance",tr("离线维护热点", "Recovery hotspot"))+item("edit",tr("修改 Wi-Fi", "Change Wi-Fi"))+item("firmware",tr("固件更新", "Firmware update"),state.version)+
        '</div>'+btn("logout",tr("退出登录", "Sign out"),"ghost"));
    byId("back").onclick=()=>showLights();
    byId("edit").onclick=showSetup;
    if (state.homekit) byId("homekit").onclick=showHomeKit;
    byId("maintenance").onclick=event=>showMaintenance(event.currentTarget);
    byId("firmware").onclick=showFirmware;
    if (lamp) byId("lamp-power").onclick=()=>showLampPower(showManagement);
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
            pair(tr("设备", "Device"),h.instance || h.name,"name")+pair(tr("状态", "Status"),status,h.failed?"amber":"cyan")+
            (ready && h.paired?pair(tr("控制器", "Controller"),h.sessions?tr("已连接", "Connected"):tr("未连接", "Disconnected"),"name"):"")+'</div>';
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
        render("maintenance",section(tr("离线维护热点", "Recovery hotspot"))+
            `<p class="sub">${tr("设备持续连不上路由器时，会自动开启维护热点。请提前记下连接信息。", "If the router stays unreachable, the device starts this recovery hotspot. Save the details in advance.")}</p>`+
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
function showFirmware() {
    const selected=!!file;
    render("ota",section(tr("固件更新", "Firmware update"))+firmwareReadout()+
        `<div class="group"><button class="filebox" type="button" id="picker">${icon(selected?"file":"upload")}<span class="copy"><strong>${enc(file?.name || tr("未选择 .bin 固件文件", "No .bin file selected"))}</strong><small>${selected?(file.size/1024).toFixed(1)+tr(" KiB · ESP32-C3 应用镜像", " KiB · ESP32-C3 application"):tr("ESP32-C3 应用镜像，最大 ", "ESP32-C3 application, up to ")+Math.floor(state.capacity/1024)+" KiB"}</small></span></button><small>${selected?tr("目标分区：", "Target partition: ")+enc(state.target):tr("更新时灯光会渐灭，重启后保持关灯。", "The light will fade out during the update and stay off after restart.")}</small><input type="file" id="file" accept=".bin" hidden></div>`+
        (selected?notice("warn",tr("更新期间请保持设备供电", "Keep power connected"),tr("设备会先关灯，再写入备用分区并重启。", "The light will turn off before the device writes the spare partition and restarts.")):"")+
        `<div class="actions">${btn("choose",selected?tr("更换 .bin 文件", "Change .bin file"):tr("选择 .bin 文件", "Choose .bin file"))}${btn("install",tr("安装并重启", "Install and restart"),selected?"primary":"")}</div>`);
    const input=byId("file");
    byId("choose").onclick=byId("picker").onclick=()=>input.click();
    byId("back").onclick=()=>{file=null;showManagement();};
    document.querySelector("#install").disabled=!selected;
    document.querySelector("#install").onclick=upload;
    input.onchange=async()=>{
        const next=input.files[0]; if(!next) return;
        file=null;
        byId("install").disabled=byId("choose").disabled=byId("picker").disabled=true;
        try {
            if (!/\.bin$/i.test(next.name) || next.size>state.capacity || next.size<320)
                throw new Error(tr("请选择不超过分区容量的应用 .bin 文件", "Choose a .bin application that fits the partition."));
            const header=new Uint8Array(await next.slice(0,288).arrayBuffer());
            if (!input.isConnected) return;
            const view=new DataView(header.buffer);
            const text=new TextDecoder();
            const project=text.decode(header.slice(80,112)).split("\0")[0];
            imageVersion=text.decode(header.slice(48,80)).split("\0")[0];
            if(header[0]!==0xe9 || view.getUint16(12,true)!==5 || view.getUint32(32,true)!==0xabcd5432 ||
                project!==projectId || project!==state.project || state.model!==deviceModel ||
                !/^[a-zA-Z0-9][a-zA-Z0-9.+-]{0,30}$/.test(imageVersion))
                throw new Error(tr("请选择 xuanhui-hub-v<版本>.bin 应用镜像", "Choose a xuanhui-hub-v<version>.bin application image."));
            imageHash=Array.from(header.slice(176,208),v=>v.toString(16).padStart(2,"0")).join("");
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
    phase(tr("正在上传固件", "Uploading firmware"),"dot",tr("1 / 3 · 正在上传 .bin 固件", "1 / 3 · Uploading .bin file"),selected.name,"warn",tr("请保持设备供电且勿关闭页面", "Keep power connected and leave this page open."));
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
        if(!state.configured) return showSetup();
        if(state.authenticated) return showLights();
        clearSession();showLogin();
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
