"use strict";
const card = document.querySelector("#card");
let state, token = sessionStorage.getItem("hub-session") || "", file, imageHash, scanEpoch = 0;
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
const heading = (title, dot="dot", logout=false) => `<header class="heading"><div class="row">${icon(dot)}<h2>${title}</h2></div>${logout ? btn("logout",'退出<span class="desktop">登录</span>',"ghost") : ""}</header>`;
const field = (id,label,help,secret=true,auto="off") => `<div class="field"><label for="${id}">${label}</label><div class="fieldbox">${secret?icon("lock","lock"):""}<input id="${id}" autocomplete="${auto}" type="${secret?"password":"text"}">${secret?`<button type="button" data-toggle="${id}" aria-label="显示${label}">${icon("eye")}</button>`:""}</div><small>${help}</small></div>`;
function render(cls, html) {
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
    token = ""; sessionStorage.removeItem("hub-session"); file = null;
}
async function api(path, body) {
    const options = {cache:"no-store",headers:{"X-Hub-Session":token},signal:AbortSignal.timeout(15000)};
    if (body !== undefined) {
        options.method="POST";options.headers["X-Hub-Request"]="1";
        options.headers["Content-Type"]="application/json";options.body=JSON.stringify(body);
    }
    const response = await fetch("/api/"+path, options);
    if (!response.ok) {
        const e = new Error(await response.text() || "设备请求失败"); e.status=response.status; throw e;
    }
    return response.json();
}
function showLogin() {
    render("login", hero("lock-cyan","Aureveil Light Hub","输入管理密码以访问设备状态与固件更新")+
        `<form>${field("admin","管理密码","点击右侧眼睛可显示明文密码",true,"current-password")}<button class="primary">登录 →</button></form>`);
    const form = card.querySelector("form");
    form.onsubmit = async event => {
        event.preventDefault();
        const submit = form.querySelector(".primary"); submit.disabled=true;
        try {
            const data = await api("login",{password:form.querySelector("input").value});
            token=data.token;sessionStorage.setItem("hub-session",token);
            state=await api("status");showFirmware();
        } catch(e) { message(e.message); } finally { submit.disabled=false; }
    };
}
async function showSetup() {
    const epoch = ++scanEpoch;
    let selected, manual=false;
    render("setup",hero("wifi",state.configured?"修改 Wi-Fi 配置":"Aureveil Light Hub 配网",
        state.configured?"选择新的 2.4 GHz Wi-Fi 网络":"选择 2.4 GHz Wi-Fi 并设置设备管理密码（无需用户名）")+
        `<div class="group"><div class="tools"><strong>附近的 2.4 GHz Wi-Fi</strong>${btn("rescan","重新扫描","ghost")}${btn("hidden","隐藏网络","ghost")}</div><div id="networks" class="list"></div></div>
        <form><div id="manual" hidden>${field("ssid","隐藏网络名称（SSID）","区分大小写，仅支持 2.4 GHz",false)}</div>
        <div id="wifiField">${field("wifi","Wi-Fi 密码","隐藏网络若为开放网络可留空",true)}</div>
        ${state.configured?"":field("admin","设置管理密码","8–64 字节，用于后续登录设备与升级固件",true,"new-password")}
        <button class="primary">保存并连接 →</button></form>`+
        (state.authenticated?btn("back","返回固件状态","ghost"):""));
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
            row.innerHTML=icon("wifi-"+level)+`<span class="copy"><strong>${enc(ap.ssid)}</strong><small>2.4 GHz · ${ap.locked?"加密":"开放"} · 信号${({strong:"强",medium:"中",weak:"弱"})[level]}</small></span>`+icon(ap.locked?"lock":"unlock")+icon(active?"check":"chevron");
            row.onclick=()=>{if(selected!==ap) form.querySelector("#wifi").value="";selected=ap;manual=false;draw();};
            list.append(row);
        }
        if (!networks.length) list.innerHTML=notice("","暂未找到 2.4 GHz 网络","可以重新扫描或手动输入 SSID。");
        document.querySelector("#manual").hidden=!manual;
        document.querySelector("#wifiField").hidden=!manual && selected && !selected.locked;
        const wifiPassword = form.querySelector("#wifi");
        wifiPassword.required = !manual && !!selected?.locked;
        ssid.required=manual;
    }
    async function scan() {
        rescan.disabled=true;list.innerHTML=`<div class="row">${icon("loader","spinner")}正在扫描 2.4 GHz Wi-Fi…</div>`;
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
    if (document.querySelector("#back")) document.querySelector("#back").onclick=showFirmware;
    form.onsubmit=async event=>{
        event.preventDefault();
        const network=manual?ssid.value:selected?.ssid;
        if (!network) return message("请选择网络或输入隐藏网络名称");
        const data={ssid:network,wifi:manual||selected.locked?document.querySelector("#wifi").value:"",
            admin:document.querySelector("#admin")?.value || ""};
        const oldView=state.configured;
        const handoff=oldView?"请将手机连到所选 Wi-Fi，再打开设备管理页。":"配网成功后热点会自动关闭。请将手机连到所选 Wi-Fi，再打开设备管理页。";
        const lanLink='<a class="button primary" href="http://aureveil-hub.local">打开 aureveil-hub.local →</a>';
        form.querySelector(".primary").disabled=true;
        try {await api("setup",data);}
        catch(e){
            // A channel change can disconnect the phone before the reply arrives.
            if(e.status){form.querySelector(".primary").disabled=false;if(e.status===401){clearSession();return showLogin();}return message(e.message);}
        }
        render("connect",hero("wifi","正在连接 Wi-Fi…","Hub 正在接入 "+network)+`<progress aria-label="正在连接"></progress>`+
            notice("","设备管理地址为 aureveil-hub.local",handoff));
        let failure="";
        for(let i=0;i<32;i++){
            await delay(1000);
            try {state=await api("status");} catch {if(i<2) continue;break;}
            if (state.connecting) continue;
            if (state.error) {failure=state.error;break;}
            if (state.configured && state.ip) {
                const link="http://"+state.ip;
                render("setup",hero("check","Wi-Fi 配网成功","已连接到 "+state.ssid)+
                    `<div class="group"><span class="label">新设备访问地址</span><div class="readout"><a href="http://aureveil-hub.local">http://aureveil-hub.local</a><small>局域网 IP · <a href="${enc(link)}">${enc(state.ip)}</a></small></div></div>`+
                    notice("","使用管理密码登录",handoff)+
                    `<a class="button primary" href="${enc(link)}">前往登录以升级固件 →</a>`);
                return;
            }
        }
        const retryHint=oldView?"若连接失败，设备会重试原先保存的 Wi-Fi。":"若仍能看到 Aureveil-Hub 热点，请重新连接热点并打开 192.168.4.1 重试。";
        render("connect",hero("wifi",failure?"未能完成配网":"请确认设备连接",network)+
            notice(failure?"bad":"",failure||"当前页面未收到最终结果",failure?retryHint:handoff+retryHint)+
            (failure?"":lanLink)+btn("retry","重新检查当前连接",failure?"primary":"ghost"));
        document.querySelector("#retry").onclick=start;
    };
    await scan();
}
function firmwareReadout() {
    const network=state.ip?"已连接 "+enc(state.ssid)+" · "+enc(state.ip):state.recovery_ap?"维护热点已开启":"等待局域网连接";
    return `<div class="group"><p class="label">当前运行固件</p><div class="readout"><span class="mono">${enc(state.version)} (ESP32-C3 Aureveil Light Hub)</span><small>${network}</small></div></div>`;
}
async function showMaintenance(button) {
    button.disabled=true;
    try {
        const ap=await api("maintenance");
        if (!button.isConnected) return;
        render("ota",heading("离线维护热点")+
            `<div class="group"><div class="readout"><span>热点名称</span><strong class="mono">${enc(ap.ssid)}</strong></div>`+
            `<div class="readout"><span>热点密码</span><strong class="mono">${enc(ap.password)}</strong></div></div>`+
            notice("","路由器断开时使用","连接此热点后访问 http://"+ap.ip+"，然后使用原管理密码登录。")+
            btn("back","返回设备状态","ghost"));
        document.querySelector("#back").onclick=showFirmware;
    } catch (e) {
        if (button.isConnected) message(e.message);
    } finally {
        button.disabled=false;
    }
}
function showLampPower() {
    const config=state.lamp_power;
    render("ota",heading("灯具功率")+
        `<form><div class="field"><label for="lamp-full">满亮输入功率（W）</label>`+
        `<div class="fieldbox"><input id="lamp-full" type="number" min="0.1" max="1000" step="0.1" required value="${config.full_mw?config.full_mw/1000:""}"></div>`+
        `<small>填 USB 端满亮输入功率，取纯暖、混光、纯冷中的较大值。</small></div>`+
        `<div class="field"><label for="lamp-idle">待机输入功率（W）</label>`+
        `<div class="fieldbox"><input id="lamp-idle" type="number" min="0" max="1000" step="0.1" required value="${config.full_mw?config.idle_mw/1000:""}"></div>`+
        `<small>填同一套连接在关灯时的功率。保存时会先关灯。</small></div>`+
        `<button class="primary">保存</button></form>`+btn("back","返回设备状态","ghost"));
    const form=card.querySelector("form");
    document.querySelector("#back").onclick=showFirmware;
    form.onsubmit=async event=>{
        event.preventDefault();
        const submit=form.querySelector("button");
        const full=Math.round(form.querySelector("#lamp-full").valueAsNumber*1000);
        const idle=Math.round(form.querySelector("#lamp-idle").valueAsNumber*1000);
        if (!form.reportValidity()) return;
        if (idle>=full) return message("待机功率须小于满亮功率");
        submit.disabled=true;
        document.querySelector("#back").disabled=true;
        try {
            state.lamp_power=await api("lamp-power",{full_mw:full,idle_mw:idle});
            showFirmware();
            message("灯具功率已保存，按 SW2 开灯", "good");
        } catch(e) {
            if (e.status===401) {clearSession();showLogin();}
            message(e.message);
        } finally {
            if (form.isConnected) {
                submit.disabled=false;
                document.querySelector("#back").disabled=false;
            }
        }
    };
}
function showFirmware() {
    const selected=!!file;
    render("ota",heading("固件与设备状态","dot",true)+firmwareReadout()+
        `<div class="group"><button class="filebox" type="button" id="picker">${icon(selected?"file":"upload")}<span class="copy"><strong>${enc(file?.name || "未选择 .bin 固件文件")}</strong><small>${selected?(file.size/1024).toFixed(1)+" KiB · ESP32-C3 固件镜像":"支持 ESP32-C3 本地 .bin 固件（最大 "+Math.floor(state.capacity/1024)+" KiB）"}</small></span></button><small>${selected?"目标分区："+enc(state.target):"选择文件后将展示文件名，确认后即可安装并重启"}</small><input type="file" id="file" accept=".bin" hidden></div>`+
        (selected?notice("warn","更新期间请保持 Hub 供电","设备会先关灯，再写入备用分区并重启。"):"")+
        `<div class="actions">${btn("choose",selected?"更换 .bin 文件":"选择 .bin 文件")}${btn("install","安装并重启",selected?"primary":"")}</div>`+
        (state.lamp_power?btn("lamp-power",state.lamp_power.full_mw?`灯具功率 · ${state.lamp_power.full_mw/1000} W`:"设置灯具功率","ghost"):"")+
        btn("maintenance","离线维护热点","ghost")+
        btn("edit","修改 Wi-Fi 配置","ghost"));
    const input=document.querySelector("#file");
    document.querySelector("#choose").onclick=document.querySelector("#picker").onclick=()=>input.click();
    document.querySelector("#edit").onclick=showSetup;
    document.querySelector("#maintenance").onclick=event=>showMaintenance(event.currentTarget);
    if (state.lamp_power) document.querySelector("#lamp-power").onclick=showLampPower;
    document.querySelector("#install").disabled=!selected;
    document.querySelector("#install").onclick=upload;
    input.onchange=async()=>{
        const next=input.files[0]; if(!next) return;
        file=null;
        try {
            if (!/\.bin$/i.test(next.name) || next.size>state.capacity || next.size<288)
                throw new Error("请选择不超过分区容量的应用 .bin 文件");
            const header=new Uint8Array(await next.slice(0,288).arrayBuffer());
            const view=new DataView(header.buffer);
            const project=new TextDecoder().decode(header.slice(80,112)).split("\0")[0];
            if(header[0]!==0xe9 || view.getUint16(12,true)!==5 || view.getUint32(32,true)!==0xabcd5432 || project!=="aureveil-light-hub")
                throw new Error("请选择 aureveil-light-hub.bin 应用镜像");
            imageHash=Array.from(header.slice(176,208),v=>v.toString(16).padStart(2,"0")).join("");
            file=next;showFirmware();
        } catch(e){showFirmware();message(e.message);}
    };
}
function phase(title, dot, step, detail, kind, label, bar=true) {
    render("ota",heading(title,dot)+`<div class="group"><div class="line"><span>${step}</span><span id="percent"></span></div>${bar?'<progress id="progress" max="100"></progress>':""}<small>${enc(detail)}</small></div>`+notice(kind,label)+
        `<button disabled class="primary">${icon("loader-dark","spinner")} ${title}…</button>`);
}
function upload() {
    const selected=file;
    const pending={image:imageHash,boot:state.boot,slot:state.target,previous:state.version,
        previousImage:state.image,previousSlot:state.slot};
    const xhr=new XMLHttpRequest();
    xhr.open("POST","/api/ota");xhr.timeout=180000;
    xhr.setRequestHeader("X-Hub-Request","1");xhr.setRequestHeader("X-Hub-Session",token);
    xhr.setRequestHeader("Content-Type","application/octet-stream");
    phase("正在上传固件","dot","1 / 3 · 正在上传 .bin 固件",selected.name,"warn","请保持 Hub 供电且勿关闭页面");
    xhr.upload.onprogress=e=>{
        if(e.lengthComputable){const p=Math.round(e.loaded/e.total*100);document.querySelector("#progress").value=p;document.querySelector("#percent").textContent=p+"%";}
    };
    xhr.upload.onload=()=>phase("设备正在安装固件","dot-wait","2 / 3 · 正在校验固件",selected.name,"warn","关键写入阶段，请保持设备供电");
    // Keep enough information to resume verification if the tab reloads during restart.
    sessionStorage.setItem("hub-update",JSON.stringify(pending));
    xhr.onload=()=>{
        if(xhr.status===200) return verifyBoot(pending);
        sessionStorage.removeItem("hub-update");
        if(xhr.status===401){clearSession();showLogin();return message("登录已过期，请重新选择固件");}
        showFailure(xhr.responseText || "固件写入失败");
    };
    xhr.onerror=xhr.ontimeout=()=>verifyBoot(pending);
    xhr.send(selected);
}
async function verifyBoot(pending) {
    phase("等待设备重启上线","dot-wait","3 / 3 · 正在重新连接 Hub","设备恢复网络后将核对实际运行的固件。","","请保持设备供电并连接到同一局域网");
    const until=Date.now()+90000;
    while(Date.now()<until){
        await delay(1200);
        try{state=await api("status");}catch{continue;}
        if(state.boot===pending.boot) continue;
        if (!state.valid) continue;
        sessionStorage.removeItem("hub-update");
        if(state.image!==pending.image || state.slot!==pending.slot) {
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
    document.querySelector("#back").onclick=()=>{sessionStorage.removeItem("hub-update");file=null;start();};
}
async function start(){
    try{
        await loadIcons();
        const pending=JSON.parse(sessionStorage.getItem("hub-update") || "null");
        if(pending) return verifyBoot(pending);
        state=await api("status");
        if(!state.configured) return showSetup();
        if(state.authenticated) return showFirmware();
        clearSession();showLogin();
    }catch(e){
        render("",heading("无法连接到 Hub","dot-error")+notice("bad","设备暂不可达","请确认当前 Wi-Fi 和设备地址。")+btn("retry","重新连接","primary"));
        document.querySelector("#retry").onclick=start;
    }
}
start();
