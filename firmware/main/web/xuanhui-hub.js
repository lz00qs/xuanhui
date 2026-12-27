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
    if (!response.ok) throw new Error("无法加载界面图标");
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
const section = title => heading(title,"dot",btn("back","返回","ghost"));
const pair = (label,value,cls="mono") => `<div class="line"><span>${label}</span><span class="${cls}">${enc(value)}</span></div>`;
const field = (id,label,help,secret=true,auto="off") => `<div class="field"><label for="${id}">${label}</label><div class="fieldbox">${secret?icon("lock","lock"):""}<input id="${id}" autocomplete="${auto}" type="${secret?"password":"text"}">${secret?`<button type="button" data-toggle="${id}" aria-label="显示${label}">${icon("eye")}</button>`:""}</div><small>${help}</small></div>`;
function render(cls, html) {
    lightClient?.stop();
    lightClient = null;
    card.className = cls;
    card.innerHTML = html;
    card.querySelectorAll("[data-toggle]").forEach(button => {
        button.onclick = () => {
            const input = document.getElementById(button.dataset.toggle);
            input.type = input.type === "text" ? "password" : "text";
            button.innerHTML = icon(input.type === "text" ? "eye-off" : "eye");
            button.setAttribute("aria-label", input.type === "text" ? "隐藏密码" : "显示密码");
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
    const options = {cache:"no-store",headers:{"X-XH-Session":token,"X-XH-Language":"zh"},signal:AbortSignal.timeout(timeout)};
    if (body !== undefined) {
        options.method="POST";options.headers["X-XH-Request"]="1";
        options.headers["Content-Type"]="application/json";options.body=JSON.stringify(body);
    }
    const response = await fetch("/api/"+path, options);
    if (!response.ok) {
        const e = new Error(await response.text() || "设备请求失败"); e.status=response.status; throw e;
    }
    const result=await response.json();
    if ((path==="status" || path==="manage") && (result.project!==projectId || result.model!==deviceModel))
        throw new DeviceMismatch("设备项目或型号不匹配");
    return result;
}
const hasAdmin = s => s.admin_set ?? s.configured;
const enterPairing = () => "上电 3 秒后，按住 SW1 3–5 秒再松开，进入 3 分钟配对模式。短按 SW1 可取消。";
function showSetupBlocked() {
    const paired=state.pair_ap || state.pair_mode;
    render("setup",hero("lock-cyan","暂时无法在网页配网",
        paired?"若灯具已绑定蓝牙，请用已配对的蓝牙客户端设置管理密码，再返回此处登录。":enterPairing())+
        (paired?notice("","正在申请蓝牙配对？",
            "请先在灯具上处理申请，再重新检查状态。"):"")+
        btn("retry","重新检查","primary"));
    byId("retry").onclick=start;
}
function showLogin() {
    render("login", hero("lock-cyan","玄晖","输入管理密码以调节灯光和管理设备")+
        `<form>${field("admin","管理密码","点击右侧眼睛可显示明文密码",true,"current-password")}<button class="primary">登录 →</button></form>`);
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
    render("setup",(existing?section(state.configured?"修改 Wi-Fi":"连接 Wi-Fi"):
        hero("wifi","玄晖配网","连接 2.4 GHz Wi-Fi 并设置设备管理密码（无需用户名）"))+
        (state.pair_ap?notice("","热点仅在 3 分钟配对期间开放",
            "配网成功后，灯具会启用局域网并关闭热点。"):"")+
        `<div class="group"><div class="tools"><strong>2.4 GHz Wi-Fi</strong>${btn("rescan","扫描网络","ghost")}${btn("hidden","手动输入","ghost")}</div><div id="networks" class="list"></div></div>
        <form><div id="manual" hidden>${field("ssid","网络名称（SSID）","区分大小写，仅支持 2.4 GHz",false)}</div>
        <div id="wifiField">${field("wifi","Wi-Fi 密码","开放网络可留空",true)}</div>
        ${existing?"":field("admin","设置管理密码","8–64 字节，用于后续登录设备与升级固件",true,"new-password")}
        ${state.configured?notice("","换网时连接会短暂中断","请将手机或电脑连接到新 Wi-Fi，再打开管理页。"):""}
        <button class="primary">保存并连接 →</button></form>`);
    const list=card.querySelector("#networks"), form=card.querySelector("form"), ssid=card.querySelector("#ssid");
    const rescan=byId("rescan"), hidden=byId("hidden"), wifi=byId("wifi"), wifiField=byId("wifiField");
    let networks=[], scanning=false, scanned=false, scanError="";
    function draw() {
        list.innerHTML=scanning?`<div class="row" role="status">${icon("loader","spinner")}正在扫描 2.4 GHz Wi-Fi…</div>`:
            scanError?notice("bad","扫描失败",scanError):
            !scanned?notice("","尚未扫描附近网络","可以直接填写网络名称。"):
            !networks.length?notice("","暂未找到 2.4 GHz 网络","可以重新扫描或手动输入 SSID。"):"";
        for (const ap of networks) {
            const row=document.createElement("button"); row.type="button";row.className="network";
            const active=!manual && ap===selected;
            row.setAttribute("aria-pressed",active);
            const level=ap.rssi>=-60?"strong":ap.rssi>=-75?"medium":"weak";
            row.innerHTML=icon("wifi-"+level)+`<span class="copy"><strong>${enc(ap.ssid)}</strong><small>${state.ip && ap.ssid===state.ssid?"已连接":"2.4 GHz"} · ${ap.locked?"加密":"开放"} · 信号${({strong:"强",medium:"中",weak:"弱"})[level]}</small></span>`+icon(ap.locked?"lock":"unlock")+icon(active?"check":"chevron");
            row.onclick=()=>{if(manual || selected!==ap) wifi.value="";selected=ap;manual=false;draw();};
            list.append(row);
        }
        byId("manual").hidden=!manual;
        hidden.hidden=manual && !selected;
        hidden.textContent=manual?"使用所选网络":"手动输入";
        wifiField.querySelector("small").textContent=manual?"开放网络可留空":"输入所选网络的密码。";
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
        if (!network) return message("请选择网络或输入网络名称");
        const data={ssid:network,wifi:manual||selected.locked?wifi.value:""};
        if (!existing) data.admin=byId("admin").value;
        const before=state, oldView=before.configured;
        const handoff=oldView?"请将手机连到所选 Wi-Fi，再打开设备管理页。":"配网成功后热点会自动关闭。请将手机连到所选 Wi-Fi，再打开设备管理页。";
        const host=/^xuanhui-hub(?:-[0-9a-f]{4})?\.local$/.test(before.hostname) ? before.hostname : "";
        const address=host ? "设备管理地址为 "+host :
            "可在路由器中查看灯具的局域网 IP";
        const lanLink=host ? `<a class="button primary" href="http://${host}">打开 ${host} →</a>` : "";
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
        render("connect",hero("wifi","正在连接 Wi-Fi…","设备正在接入 "+network)+`<progress aria-label="正在连接"></progress>`+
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
                render("setup",hero("check","Wi-Fi 配网成功","已连接到 "+state.ssid)+
                    `<div class="group"><span class="label">新设备访问地址</span><div class="readout">${host ? `<a href="http://${host}">http://${host}</a>` : ""}<small>局域网 IP · <a href="${enc(link)}">${enc(state.ip)}</a></small></div></div>`+
                    notice("","使用管理密码登录",handoff)+
                    `<a class="button primary" href="${enc(link)}">前往登录 →</a>`);
                return;
            }
        }
        const retryHint=oldView?"若连接失败，设备会重试原先保存的 Wi-Fi。":
            (before.pair_ap?"若热点已关闭，请重新进入配对模式。":"")+
            "连接热点后打开 192.168.4.1 重试。";
        render("connect",hero("wifi",failure?"未能完成配网":"请确认设备连接",network)+
            notice(failure?"bad":"",failure||"当前页面未收到最终结果",failure?retryHint:[handoff, retryHint, host?"":address].filter(Boolean).join(" "))+
            (failure?"":lanLink)+btn("retry","重新检查当前连接",failure?"primary":"ghost"));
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
    render("management",section("设备管理")+
        '<div class="panel">'+pair("设备","玄晖","name")+
        pair("Wi-Fi",state.ip?state.ssid:state.recovery_ap||state.pair_ap?"维护热点":"等待连接")+
        pair("本地地址",state.ip || location.hostname)+'</div>'+
        '<div class="panel">'+(lamp?item("lamp-power","功率与亮度",lamp.full_mw?
            lamp.full_mw/1000+" W · "+rangeText(lamp):"待设置"):"")+
        (state.homekit?item("homekit","智能家居","HomeKit"):"")+
        (state.ble?item("ble","蓝牙控灯","BLE"):"")+
        (access?item("access","连接与开发者模式"):"")+
        item("maintenance","维护热点")+item("edit",state.configured?"修改 Wi-Fi":"连接 Wi-Fi")+item("firmware","固件更新",state.version)+
        '</div>'+btn("logout","退出登录","ghost"));
    byId("back").onclick=()=>showLights();
    byId("edit").onclick=showSetup;
    if (state.homekit) byId("homekit").onclick=showHomeKit;
    if (state.ble) byId("ble").onclick=showBluetooth;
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
    const title="连接与开发者模式";
    const risk="开发者模式允许安装未经签名的 .bin 固件，可能损坏设备。设置在重启后仍然有效，请在测试后关闭。";
    const restore="可用已配对的蓝牙客户端恢复局域网，也可进入配对模式，连接维护热点重新配网。";
    render("access",section(title)+'<div id="access-status" class="stack">正在读取状态…</div>');
    const panel=byId("access-status");
    let timer, epoch=0, previous="";
    byId("back").onclick=()=>{clearTimeout(timer);showManagement();};
    function draw(s) {
        const key=JSON.stringify([s.ble_enabled,s.ble_bonds,s.pair_mode,s.lan_enabled,s.configured,s.developer,s.developer_pending]);
        if (key===previous) return;
        previous=key;
        const toggle=(id,label,disabled=false)=>`<div class="line"><span>${label}</span><button type="button" id="${id}" role="switch" aria-label="${label}" aria-checked="${s[id]}" ${disabled?"disabled":""}></button></div>`;
        const pending=s.developer_pending;
        panel.innerHTML='<div class="panel">'+
            toggle("ble_enabled","蓝牙控灯",s.pair_mode || (s.ble_enabled && (!s.lan_enabled || !s.configured)))+
            toggle("lan_enabled","局域网",s.lan_enabled && !(s.ble_enabled && s.ble_bonds>0))+'</div>'+
            '<p class="sub">停用局域网前，请先配对并连接蓝牙客户端。'+restore+'</p>'+
            '<div class="panel">'+toggle("developer","开发者模式",pending)+'</div>'+
            (pending?notice("warn","等待按键确认",
                "保持关灯，在申请后 60 秒内短按 SW1 确认。请勿长按。")+
                btn("cancel-dev","取消申请"):
                notice("warn",s.developer?"已允许未签名固件":"开启前请关灯",risk));
        byId("ble_enabled").onclick=()=>{
            if (!s.ble_enabled || confirmBluetoothOff()) update({ble_enabled:!s.ble_enabled});
        };
        byId("lan_enabled").onclick=()=>{
            if (!s.lan_enabled || confirm("停用局域网将断开网页控制台。确认已连接蓝牙客户端并继续？\n"+restore))
                update({lan_enabled:!s.lan_enabled});
        };
        byId("developer").onclick=()=>{
            if (s.developer || confirm(risk+"\n关灯后申请开启，并在 60 秒内短按 SW1 确认？"))
                update({developer:!s.developer});
        };
        if (pending) byId("cancel-dev").onclick=()=>update({developer:false});
    }
    function lanOff(confirmed) {
        clearSession();
        render("access",heading(title)+notice(confirmed?"":"warn",confirmed?"局域网已停用":
            "未收到回复，局域网可能已停用",restore)+btn("retry","重新连接","primary"));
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
            if (expired) message("未确认开启，开发者模式保持关闭。","warn");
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
function showHomeKit() {
    render("homekit",section("HomeKit")+`<div id="hk" class="stack" aria-live="polite">正在读取状态…</div>`);
    const panel=byId("hk");
    byId("back").onclick=showManagement;
    let epoch=0, previous="", timer;
    function draw(h) {
        const key=JSON.stringify([h.name,h.instance,h.language,h.enabled,h.failed,h.online,h.paired,!!h.sessions,h.code,h.payload]);
        if (key===previous) return;
        previous=key;
        const ready=h.enabled && h.online && !h.failed;
        const status=h.failed?"服务启动异常":!h.enabled?"已停用":!ready?"等待连接 Wi-Fi":h.paired?"已配对":"等待配对";
        panel.innerHTML=`<div class="panel"><div class="line"><span>启用 HomeKit</span>`+
            `<button id="hk-toggle" role="switch" aria-label="启用 HomeKit" aria-checked="${h.enabled}"></button></div>`+
            pair("配件名称",h.instance || h.name,"name")+pair("状态",status,h.failed?"amber":"cyan")+
            (ready && h.paired?pair("控制器",h.sessions?"已连接":"未连接","name"):"")+'</div>';
        if (!state.name_sync) {
            const nextLanguage=h.language==="en"?"zh":"en";
            const nextName=nextLanguage==="zh"?"玄晖":"XuanHui";
            panel.querySelector(".panel").insertAdjacentHTML("beforeend",
                `<div class="line"><span>配件名称</span>`+
                btn("hk-language","切换为 "+nextName)+"</div>");
            byId("hk-language").onclick=()=>{
                const prompt=`将配件名改为“${nextName}”？设备会关灯并重启，保留现有配对。`;
                if (confirm(prompt)) update({language:nextLanguage});
            };
        }
        if (h.failed) panel.insertAdjacentHTML("beforeend",notice("warn","HomeKit 暂不可用","请尝试重启设备，仍可使用网页管理和更新固件。"));
        else if (!h.enabled) panel.insertAdjacentHTML("beforeend",notice("","已停止发现和控制","重新启用后会保留原有配对。"));
        else if (h.paired) {
            panel.insertAdjacentHTML("beforeend",notice("good","HomeKit 已配对","如需更换控制平台，先在原平台移除这台灯具。")+
                btn("hk-unpair","解除 HomeKit 配对"));
            byId("hk-unpair").onclick=()=>{
                if (confirm("解除所有 HomeKit 控制器的配对并关灯重启？Wi-Fi、管理密码和灯光设置将保留。"))
                    update({unpair:true,confirm:true});
            };
        } else if (ready && h.code && h.payload) {
            panel.insertAdjacentHTML("beforeend",
                `<div class="field"><label for="hk-code">HomeKit 配对码</label><div class="fieldbox">`+
                '<input id="hk-code" class="mono" readonly autocomplete="off">'+btn("hk-copy","复制配对码","ghost")+'</div>'+
                `<small id="hk-hint">仅与可信控制器分享配对码和二维码。</small></div>`+
                `<div class="group"><strong>Home Assistant</strong><p class="sub">在「设置 → 设备与服务」中找到上方设备，选择 HomeKit Device，输入配对码。</p></div>`+
                `<a class="button primary" href="https://my.home-assistant.io/redirect/integrations/" target="_blank" rel="noopener noreferrer">打开设备与服务 ↗</a>`+
                `<div class="group"><strong>Apple 家庭</strong><p class="sub">如选择直接接入 Apple 家庭，点「添加配件」扫描下方二维码。两个平台请先选一个配对。</p></div>`+
                `<canvas id="hk-qr" role="img" aria-label="Apple 家庭配对二维码"></canvas>`);
            const input=byId("hk-code"), hint=byId("hk-hint");
            input.value=h.code;
            byId("hk-copy").onclick=async()=>{
                try {
                    await navigator.clipboard.writeText(input.value);
                    hint.textContent="配对码已复制";
                } catch {
                    input.focus();input.select();input.setSelectionRange(0,input.value.length);
                    let copied=false;
                    try { copied=document.execCommand("copy"); } catch {}
                    hint.textContent=copied?"配对码已复制":"已选中配对码，请长按或按 Ctrl / ⌘ + C 复制。";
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
                render("connect",hero("check",body?.language?"配件名称已保存":"已解除配对","设备正在关灯重启，稍后请重新登录。")+btn("retry","重新连接","primary"));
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
            panel.innerHTML=notice("warn",e.status?e.message:"暂时无法读取 HomeKit 状态，正在重试…");
        }
        timer=setTimeout(()=>update(),2000);
    }
    update();
}
function requestError(e) {
    if (e.status===401) {
        clearSession();
        showLogin();
        return message("登录已过期，请重新登录。");
    }
    message(e.status?e.message:"未收到设备的回复，请检查连接后重试。");
}
async function showMaintenance(button) {
    button.disabled=true;
    try {
        const ap=await api("maintenance");
        if (!button.isConnected) return;
        render("maintenance",section("维护热点")+
            (typeof state.pair_mode==="boolean"?`<p class="sub">${enterPairing()}</p>`+
                notice("","请提前保存 WPA2 热点信息",
                    "即使局域网已停用，也可在配对模式下连接维护热点。"):
                notice("","请提前保存热点信息"))+
            `<div class="field"><span class="label">热点名称</span><div class="readout mono">${enc(ap.ssid)}</div></div>
            <div class="field"><label for="secret">热点密码</label><div class="fieldbox">
            <input class="mono" type="password" readonly autocomplete="off" id="secret">
            <button type="button" data-toggle="secret" aria-label="显示热点密码">${icon("eye")}</button></div></div>
            <div class="field"><span class="label">管理地址</span><div class="readout mono">http://${enc(ap.ip)}</div></div>`+
            notice("","连上热点后，打开管理地址","使用原管理密码登录，即可换网或升级固件。"));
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
        const source=state.app_test===true?"simulated":"gpio_ledc";
        if (view.pending===false && view.fading===false && out?.source===source &&
            out.applied_version===view.version && out.en===false && out.active===false &&
            out.warm_count===0 && out.cool_count===0) return true;
        await delay(100);
    }
}
function showLampPower(back) {
    const config=state.lamp_power;
    const {min,max}=brightnessBounds(config);
    const watts=(id,name,min,value,help)=>`<div class="field"><label for="${id}">${name}输入功率（W）</label>
        <div class="fieldbox"><input id="${id}" inputmode="decimal" type="number" min="${min}" max="1000" step="0.1" required value="${config.full_mw?value/1000:""}"></div>
        <small>${help}</small></div>`;
    const limit=(id,name,value)=>`<div class="field"><label for="${id}">${name}亮度</label>
        <div class="fieldbox"><input id="${id}" inputmode="numeric" type="number" min="1" max="100" step="1"
            required value="${value}" aria-describedby="range-info"><span class="sub">%</span></div></div>`;
    render("config",section("灯具功率与亮度")+
        `<p class="sub">更换灯具后，请更新 USB 端的输入功率。</p><form>`+
        watts("lamp-full","满亮",0.1,config.full_mw,"取 100% 亮度下纯暖、混光、纯冷的最大值。")+
        watts("lamp-idle","待机",0,config.idle_mw,"填写关灯时的功率，须小于满亮功率。")+
        `<div class="limits group"><div class="tools"><strong>亮度范围</strong>`+
        btn("reset-range","恢复 1%–100%","ghost")+'</div><div class="limit-fields">'+
        limit("lamp-min","最低",min)+limit("lamp-max","最高",max)+'</div>'+
        '<small id="range-info" role="status"></small></div>'+
        notice("","保存时会先关灯","用首页开关或拨轮中键重新开灯。")+
        `<button class="primary">保存并关灯</button></form>`);
    const form=card.querySelector("form");
    const low=byId("lamp-min"), high=byId("lamp-max"), hint=byId("range-info");
    const reset=byId("reset-range"), submit=form.querySelector(".primary");
    function checkRange() {
        const error=!low.validity.valid || !high.validity.valid?"请输入 1 到 100 之间的整数。":
            low.valueAsNumber>=high.valueAsNumber?"最低亮度须小于最高亮度。":"";
        hint.textContent=error || "网页和拨轮共用，供电不足时会自动限亮。";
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
        if (idle>=full) return message("待机功率须小于满亮功率");
        const next={full_mw:full,idle_mw:idle,min_pct:low.valueAsNumber,max_pct:high.valueAsNumber};
        for (const control of form.elements) control.disabled=true;
        byId("back").disabled=true;
        try {
            // The power endpoint only shuts down the lamp for a changed setting.
            if (Object.keys(next).every(key=>next[key]===config[key])) await api("light",{on:false});
            state.lamp_power=await api("lamp-power",next);
            const off=await confirmLampOff(state.boot);
            render("config",heading("灯具功率与亮度")+notice(off?"good":"warn","灯具设置已保存",
                "亮度范围为 "+rangeText(state.lamp_power)+(off?"，灯已关闭。":"。未确认灯已关闭，请返回查看灯光状态。"))+
                btn("back","返回灯光控制","primary"));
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
    return `<div class="group"><p class="label">当前运行固件</p><div class="readout"><span class="mono">${enc(state.version)}</span><small>ESP32-C3 · 玄晖</small></div></div>`;
}
async function inspectFirmware(next) {
    const signed=/\.xhota$/i.test(next.name);
    if (state.signed_ota && !signed && !state.developer)
        throw new Error("请选择已签名的 .xhota 固件包。");
    if (signed ? !state.signed_ota : !/\.bin$/i.test(next.name))
        throw new Error("固件文件类型不受支持。");
    // A signed upload includes a 101-byte manifest outside the OTA partition.
    const offset=signed?101:0, length=next.size-offset;
    if (length>state.capacity || length<320)
        throw new Error("固件不完整或超过分区容量。");
    const bytes=new Uint8Array(await next.slice(0,offset+288).arrayBuffer());
    if (signed && (bytes[0]!==1 || new DataView(bytes.buffer).getUint32(1,true)!==length))
        throw new Error("签名包格式或长度错误。");
    const header=bytes.subarray(offset), view=new DataView(bytes.buffer,offset), text=new TextDecoder();
    const project=text.decode(header.slice(80,112)).split("\0")[0];
    const version=text.decode(header.slice(48,80)).split("\0")[0];
    if (header[0]!==0xe9 || view.getUint16(12,true)!==5 || view.getUint32(32,true)!==0xabcd5432 ||
        project!==projectId || project!==state.project || state.model!==deviceModel ||
        !/^[a-zA-Z0-9][a-zA-Z0-9.+-]{0,30}$/.test(version))
        throw new Error("请选择 xuanhui-hub-v<版本> 对应的 ESP32-C3 应用固件。");
    if (version.includes("-app-test-") !== (state.app_test===true) ||
        (state.app_test && !state.signed_ota))
        throw new Error("App 测试固件仅适用于 App 测试板。");
    if (state.signed_ota && (!/^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(-dev-no-pd|-app-test-[abr])?$/.test(version) ||
        version.endsWith("-dev-no-pd")!==state.dev_board))
        throw new Error(state.dev_board?"请选择版本以 -dev-no-pd 结尾的开发板固件。":
            "请选择正式版固件。");
    // Plain LAN HTTP may lack Web Crypto. The device always verifies signed uploads.
    if (signed && globalThis.crypto?.subtle) {
        const hash=await crypto.subtle.digest("SHA-256",await next.slice(offset).arrayBuffer());
        if (!new Uint8Array(hash).every((v,i)=>bytes[5+i]===v))
            throw new Error("固件摘要不符，请重新下载。");
    }
    return {version, image:Array.from(header.slice(176,208),v=>v.toString(16).padStart(2,"0")).join("")};
}
function showFirmware() {
    const selected=!!file, signed=state.signed_ota;
    const accept=signed?(state.developer?".xhota,.bin":".xhota"):".bin";
    const unsigned=signed && selected && /\.bin$/i.test(file.name);
    const hint=signed?"建议使用 .xhota 签名包，设备将验证签名。"+
        (state.developer?" 开发者模式也允许 .bin。":""):
        "更新时灯光会渐灭，重启后保持关灯。";
    render("ota",section("固件更新")+firmwareReadout()+
        `<div class="group"><button class="filebox" type="button" id="picker">${icon(selected?"file":"upload")}<span class="copy"><strong>${enc(file?.name || "未选择固件文件")}</strong><small>${selected?enc(imageVersion)+" · "+(file.size/1024).toFixed(1)+" KiB":"ESP32-C3 应用镜像，最大 "+Math.floor(state.capacity/1024)+" KiB"}</small></span></button><small>${selected?"目标分区："+enc(state.target):hint}</small><input type="file" id="file" accept="${accept}" hidden></div>`+
        (unsigned?notice("warn","即将安装未签名的 .bin 固件","请确认文件来源可信。"):"")+
        (selected && imageVersion.endsWith("-app-test-r")?
            notice("warn","回滚测试包","写入后会故意触发启动失败，预期自动恢复当前固件。"):"")+
        (selected?notice("warn","更新期间请保持设备供电","设备会先关灯，再写入备用分区并重启。"):"")+
        `<div class="actions">${btn("choose",selected?"更换固件":"选择 "+(signed?".xhota":".bin"))}${btn("install","安装并重启",selected?"primary":"")}</div>`);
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
        `<button disabled class="primary">${icon("loader-dark","spinner")} ${title}…</button>`);
}
function upload() {
    if (!file) return;
    const selected=file;
    const pending={image:imageHash,version:imageVersion,boot:state.boot,slot:state.target,previous:state.version,
        previousImage:state.image,previousSlot:state.slot};
    const xhr=new XMLHttpRequest();
    xhr.open("POST","/api/ota");xhr.timeout=180000;
    xhr.setRequestHeader("X-XH-Request","1");xhr.setRequestHeader("X-XH-Session",token);
    xhr.setRequestHeader("X-XH-Language","zh");
    xhr.setRequestHeader("Content-Type","application/octet-stream");
    phase("正在上传固件","dot","1 / 3 · 正在上传固件",selected.name,"warn","请保持设备供电且勿关闭页面");
    xhr.upload.onprogress=e=>{
        if(e.lengthComputable){const p=Math.round(e.loaded/e.total*100);document.querySelector("#progress").value=p;document.querySelector("#percent").textContent=p+"%";}
    };
    xhr.upload.onload=()=>phase("设备正在安装固件","dot-wait","2 / 3 · 正在校验固件",selected.name,"warn","关键写入阶段，请保持设备供电");
    // Keep enough information to resume verification if the tab reloads during restart.
    sessionStorage.setItem("xh-update",JSON.stringify(pending));
    xhr.onload=()=>{
        if(xhr.status===200) return verifyBoot(pending);
        sessionStorage.removeItem("xh-update");
        if(xhr.status===401){clearSession();showLogin();return message("登录已过期，请重新选择固件");}
        showFailure(xhr.responseText || "固件写入失败");
    };
    xhr.onerror=xhr.ontimeout=()=>verifyBoot(pending);
    xhr.send(selected);
}
async function verifyBoot(pending) {
    phase("等待设备重启上线","dot-wait","3 / 3 · 正在重新连接设备","设备恢复网络后将核对实际运行的固件。","","请保持设备供电并连接到同一局域网");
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
                ? "设备已回退到更新前的固件。" : "设备已重新上线，当前运行的镜像与本次目标不符。");
        }
        clearSession();
        render("ota",heading("固件更新成功","dot-success")+firmwareReadout()+
            notice("good","设备已重新上线并验证运行固件",pending.previous+" → "+state.version+" · 分区 "+state.slot+" 已激活")+
            btn("back","返回设备管理","primary"));
        document.querySelector("#back").onclick=start;
        return;
    }
    showFailure("暂未确认设备运行目标固件。请检查 Wi-Fi、电源和新分配的 IP，再检查设备状态。",pending);
}
function showFailure(reason,pending) {
    render("ota",heading("固件更新失败或未确认","dot-error")+notice("bad",reason)+
        (pending?btn("again","再次检查更新结果","primary"):"")+btn("back","返回设备状态"));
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
            render("",heading(e.message,"dot-error")+btn("retry","重新连接","primary"));
            byId("retry").onclick=start;
            return;
        }
        render("",heading("无法连接到设备","dot-error")+notice("bad","设备暂不可达","请确认当前 Wi-Fi 和设备地址。")+btn("retry","重新连接","primary"));
        document.querySelector("#retry").onclick=start;
    }
}
start();
