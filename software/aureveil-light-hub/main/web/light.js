"use strict";

// Figma's 244° dial uses the same coordinates for drawing and pointer input.
const sweep = 244;
const angleAt = fraction => (148 + sweep * fraction) * Math.PI / 180;
const fractionAt = pct => (pct - 1) / 99;
const temperatures = [[2700,"暖光","#ffb25f"],[4000,"自然光","#fff1d9"],[5000,"冷光","#a6d4ff"]];

function palette(k) {
    // Interpolate the colour stops so dragging a single kelvin never flips the whole arc.
    const stops = [
        [2700,0xf58a3d,0xffbd70,0xffe8bf], [3286,0xffaa58,0xffce91,0xfff1d8],
        [4000,0xd8bc92,0xf9e7ca,0xfffef9], [5000,0x599dff,0x9bd4ff,0xe0f2ff]
    ];
    const i=stops.findIndex(s=>s[0]>=k);
    const a=stops[Math.max(0,i-1)], b=stops[i];
    const t=i ? (k-a[0])/(b[0]-a[0]) : 0;
    return [1,2,3].map(j=>{
        const channel=shift=>Math.round(((a[j]>>shift)&255)*(1-t)+((b[j]>>shift)&255)*t);
        return `rgb(${channel(16)},${channel(8)},${channel(0)})`;
    });
}

function drawDial(canvas, pct, k, lit, disabled, cap) {
    const ratio=Math.min(3,window.devicePixelRatio || 1);
    const key=[pct,k,lit,disabled,cap,ratio].join();
    if (key===canvas.dataset.frame) return;
    canvas.dataset.frame=key;
    canvas.width=344*ratio;
    canvas.height=344*ratio;
    const ctx=canvas.getContext("2d");
    ctx.scale(ratio,ratio);
    ctx.translate(172,172);
    const fill=fractionAt(pct), colors=palette(k);
    const grad=ctx.createLinearGradient(-117,0,117,0);
    colors.forEach((c,i)=>grad.addColorStop([0,.45,1][i],c));
    if (lit) {
        const halo=ctx.createRadialGradient(0,0,0,0,0,152);
        for (const [offset,alpha] of [[0,.04],[.4,.04],[.69,.115],[.83,.055],[1,0]]) {
            halo.addColorStop(offset,colors[0].replace("rgb(","rgba(").replace(")",","+alpha+")"));
        }
        ctx.fillStyle=halo;
        ctx.fillRect(-152,-152,304,304);
    }
    function arc(from,to,color) {
        ctx.beginPath();
        ctx.arc(0,0,117,angleAt(from),angleAt(to));
        ctx.lineCap="round";
        ctx.lineWidth=16;
        ctx.strokeStyle=color;
        ctx.stroke();
    }
    function dot(position,radius,size,color) {
        const angle=angleAt(position);
        ctx.beginPath();
        ctx.arc(Math.cos(angle)*radius,Math.sin(angle)*radius,size,0,2*Math.PI);
        ctx.fillStyle=color;
        ctx.fill();
    }
    arc(0,1,"#333e54");
    if (lit) {
        ctx.shadowColor=colors[0].replace("rgb(","rgba(").replace(")",",.28)");
        ctx.shadowBlur=16*ratio;
    }
    arc(0,fill,lit?grad:disabled?"#475569":"#94a3b8");
    ctx.shadowBlur=0;
    ctx.shadowColor="transparent";
    if (lit && cap!==null && cap<pct) {
        const marker=Math.max(0,fractionAt(cap));
        arc(marker,fill,"#fcd34d");
        dot(marker,117,4,"#080c14");
    }
    for(let n=0;n<=40;n++){
        const bright=n/40<=fill && lit;
        ctx.globalAlpha=n%5 ? 0.65 : 1;
        dot(n/40,96,n%5?1:1.8,bright?colors[1]:n%5?"#64748b":"#94a3b8");
    }
    ctx.globalAlpha=1;
    ctx.shadowColor="#0008";
    ctx.shadowBlur=8*ratio;
    ctx.shadowOffsetY=2*ratio;
    dot(fill,117,15,"#121620");
    ctx.shadowColor="transparent";
    dot(fill,117,13,lit?"#fff":"#94a3b8");
    dot(fill,117,6,lit?colors[1]:"#333e54");
}

function bindDial(dial,input,edit) {
    let pointer;
    function position(e,initial) {
        const box=dial.getBoundingClientRect();
        const x=(e.clientX-box.left)*284/box.width-142, y=(e.clientY-box.top)*242/box.height-133;
        const radius=Math.hypot(x,y);
        if (radius<60 || (initial && (radius<85 || radius>144))) return;
        const delta=(Math.atan2(y,x)*180/Math.PI-148+360)%360;
        // Clamp in the open part of the arc rather than wrapping 100% to 1%.
        if (delta>sweep) {
            if (initial && delta>sweep+12 && delta<348) return;
            return (initial?delta<(360+sweep)/2:input.valueAsNumber>50)?100:1;
        }
        return Math.round(delta*99/sweep)+1;
    }
    dial.onpointerdown=e=>{
        if (!e.isPrimary || e.button!==0 || input.disabled || e.target.closest("button")) return;
        const pct=position(e,true);
        if (pct===undefined) return;
        pointer=e.pointerId;
        dial.setPointerCapture(pointer);
        edit({brightness:pct});
    };
    dial.onpointermove=e=>{
        if (e.pointerId!==pointer || input.disabled) return;
        const pct=position(e,false);
        if (pct!==undefined && pct!==input.valueAsNumber) edit({brightness:pct});
    };
    dial.onpointerup=dial.onlostpointercapture=e=>{
        if (e.pointerId!==pointer) return;
        pointer=undefined;
        const pct=e.type==="pointerup" ? position(e,false) : undefined;
        if (!input.disabled) edit({brightness:pct ?? input.valueAsNumber},true);
    };
}

function lightControls() {
    return heading("Aureveil Light Hub","dot",btn("manage","设备管理","ghost"))+
        `<div id="dial">
            <canvas aria-hidden="true"></canvas>
            <input type="range" id="brightness" min="1" max="100" aria-label="亮度" disabled>
            <div class="dial-face" aria-hidden="true">
                <div id="caption">亮度</div>
                <div class="percent"><strong id="pct">—</strong>%</div>
                <span class="minimum mono">1%</span><span class="maximum mono">100%</span>
            </div>
            <button id="power" class="primary" disabled>读取中</button>
        </div>
        <div id="condition" role="status"></div>
        <div class="temperature">
            <div class="line"><label for="cct">色温</label><div class="mono"><span id="kelvin">—</span> K</div></div>
            <input type="range" id="cct" min="2700" max="5000" step="1" disabled>
            <div class="presets">${temperatures.map(([k,name,swatch])=>
                `<button type="button" data-k="${k}" disabled><span><i style="background:${swatch}"></i>${name}</span><span class="mono">${k} K</span></button>`).join("")}</div>
        </div>
        <div class="rule"></div>
        <button id="supply" class="line" disabled><span class="row"><i></i><span id="condition-name"></span></span>
            <span class="row"><span id="request"></span>${icon("chevron")}</span></button>
        <button id="action" class="primary" hidden></button>`;
}

function supplyText(view,info) {
    const {volts,amps,state:kind,capPct}=info;
    const pd=view?.power.protocol;
    const protocol=({pd:"USB PD",epr:"USB PD EPR",qc2:"QC 2.0",qc3:"QC 3.0",bc:"USB BC"})[pd] || "未知";
    const request=volts?(pd==="pd"?"PD ":"")+"请求 "+volts+" V"+(amps?" · "+amps+" A":""):"请求档位未知";
    const limited=view?.on && (info.limited || (capPct!==null && view.brightness>capPct));
    const cap=capPct===null?"":capPct===0?"低于 1%":"约 "+capPct+"%";
    const lowRail=info.localStart && volts && volts<12;
    const notes={
        normal:["供电正常"],
        limited: limited?["已限亮","warn",cap?"供电受限，预计亮度"+cap:"供电受限，已自动限亮",
            "已保留 "+view?.brightness+"% 设定，供电恢复后自动调亮。"]:
            ["供电受限","warn","供电受限，亮度上限"+cap,"当前设定已保留，供电恢复后将解除限制。"],
        weak:["仅维护","warn",lowRail?"当前电源仅支持设备维护":"供电不满足点亮条件或保护已触发",
            info.localStart?"请接入支持 12 V、15 V 或 20 V 的 PD 电源。":"请检查电源和连接线。"],
        unset:["待设置","","请先设置灯具功率","Hub 会根据灯具和电源的功率限制亮度。"],
        waiting:["等待供电","","正在等待供电稳定",view?.on?"灯光已暂停，电源稳定后会重新核对功率。":"电源稳定后即可调节灯光。"],
        fault:["输出异常","bad","灯光输出保护已触发","请断电检查灯具和接线。"],
        unavailable:["状态未知","warn","灯光输出暂不可用",view?.power.reason==="uncalibrated"?"本固件尚未标定功率。":"等待设备返回有效的供电信息。"],
        offline:["离线","bad","与 Hub 的连接中断","当前显示上次的设置，请检查 Wi-Fi。"],
        loading:["正在连接","","正在读取灯光状态","正在同步设备当前的灯光设置。"]
    };
    const [name,tone,title,detail]=notes[kind];
    return {protocol,request,name,tone,note:title?notice(tone,title,detail):""};
}

function supplyDetails() {
    const lamp=state.lamp_power;
    return section("供电详情")+
        '<div class="stack" id="source"></div>'+
        (lamp?'<div class="details"><div class="sub">灯具输入功率</div><div class="panel">'+
            pair("满亮",lamp.full_mw?lamp.full_mw/1000+" W":"待设置")+
            pair("待机",lamp.full_mw?lamp.idle_mw/1000+" W":"待设置")+'</div></div>':"")+
        '<div id="condition" role="status"></div>'+
        (lamp?btn("lamp-power","修改灯具功率"):"");
}
function updateSupply(info,copy) {
    const limited=info.state==="limited", weak=info.state==="weak";
    const budget=info.budgetW?info.budgetW+" W":weak?"仅供维护":"未知";
    const hint=weak?"当前档位可用于配网和更新固件。":info.localStart && info.budgetW?
        "按请求档位和可用电流估算，已预留 10% 余量。":"依据协议估算，未测量实际电压和电流。";
    const html='<div class="details"><div class="sub">当前电源</div><div class="panel">'+
        pair("供电协议",copy.protocol)+pair("请求电压",info.volts?info.volts+" V":"未知")+
        pair("可用电流",info.amps?info.amps+" A":"未知")+
        pair("预计可用功率",budget,"mono "+(limited||weak?"amber":"cyan"))+
        '</div><span class="sub">'+hint+'</span></div>';
    if (byId("source").innerHTML!==html) byId("source").innerHTML=html;
}

function showLights(details=false) {
    render(details?"supply-page":"lights",details?supplyDetails():lightControls());
    let last, previousNote;
    const client=createLightClient({
        read:()=>api("light",undefined,4000),
        write:patch=>api("light",patch,4000),
        changed:view=>{
            last=view;
            update(view,describeSupply(view));
        },
        failed:error=>{
            if (error.status===401) return requestError(error);
            if (error.status && error.status<500) return requestError(error);
            update(last,{...describeSupply(last),state:"offline"});
        }
    });
    lightClient=client;
    function navigate(next) {
        return async ()=>{
            if (await client.drain() && lightClient===client) next();
        };
    }
    if (details) {
        byId("back").onclick=navigate(()=>showLights());
        if (byId("lamp-power")) byId("lamp-power").onclick=navigate(()=>showLampPower(()=>showLights(true)));
    } else {
        byId("manage").onclick=navigate(showManagement);
        byId("supply").onclick=navigate(()=>showLights(true));
        const edit=(patch,final)=>{
            byId("feedback")?.remove();
            client.edit(patch,final);
        };
        bindDial(byId("dial"),byId("brightness"),edit);
        for (const [id,field] of [["brightness","brightness"],["cct","cct_k"]]) {
            const input=byId(id);
            input.oninput=input.onchange=e=>{
                if (!input.disabled) edit({[field]:input.valueAsNumber},e.type==="change");
            };
        }
        card.querySelectorAll("[data-k]").forEach(button=>{
            button.onclick=()=>edit({cct_k:Number(button.dataset.k)},true);
        });
        byId("power").onclick=()=>{
            if (last && (last.on || !last.power.local_start)) edit({on:!last.on},true);
        };
    }

    function update(view,info) {
        const status=info.state, offline=status==="offline", setup=status==="unset" && state.lamp_power;
        const copy=supplyText(view,info);
        const locked=!["limited","normal"].includes(status) || view?.output.fixture;
        const on=!!view?.on;
        let note=copy.note;
        if (!details && !on && info.localStart && status==="limited") {
            note=notice("warn",info.capPct===null?"电源可用功率受限":"供电受限，亮度上限约 "+info.capPct+"%",
                "短按 SW2 中键开灯，预设亮度将保留。");
        }
        if (!details) {
            byId("manage").hidden=offline;
            byId("power").disabled=offline || !view || view.output.fixture || (!on && (locked || info.localStart));
            byId("power").textContent=offline?"离线":!view?"读取中":on?"关灯":info.localStart?"已关灯":"开灯";
            byId("caption").textContent=locked?"上次亮度":!on?"预设亮度":info.state==="limited"?"设定亮度":"亮度";
            const k=view?.cct_k, pct=view?.brightness;
            if (view) {
                byId("brightness").value=pct;
                byId("brightness").setAttribute("aria-valuetext",pct+"%");
                byId("cct").value=k;
                byId("cct").setAttribute("aria-valuetext",k+" K");
                byId("cct").style.setProperty("--thumb",palette(k)[1]);
                byId("pct").textContent=pct;
                byId("kelvin").textContent=k;
                drawDial(card.querySelector("canvas"),pct,k,on && !locked,locked,info.capPct);
            }
            byId("brightness").disabled=byId("cct").disabled=locked;
            card.classList.toggle("locked",locked);
            card.querySelectorAll("[data-k]").forEach(button=>{
                button.disabled=locked;
                button.setAttribute("aria-pressed",Number(button.dataset.k)===k);
            });
            if (!note && !on && info.localStart) note='<p class="sub">短按 SW2 中键，按预设亮度开灯</p>';
            if (copy.note && !offline && view) {
                note=`<button class="notice-link" type="button">${note}</button>`;
            }
            byId("supply").hidden=!!setup || offline;
            byId("supply").disabled=!view;
            byId("supply").dataset.tone=copy.tone || "normal";
            byId("condition-name").textContent=copy.name;
            byId("request").textContent=copy.request;
            const action=byId("action");
            action.hidden=!byId("supply").hidden;
            action.textContent=offline?"重新连接":"设置灯具功率";
            action.onclick=offline?client.refresh:navigate(()=>showLampPower(()=>showLights()));
        } else {
            updateSupply(info,copy);
            if (byId("lamp-power")) byId("lamp-power").disabled=offline;
        }
        if (note!==previousNote) {
            previousNote=note;
            byId("condition").innerHTML=note;
            const link=card.querySelector(".notice-link");
            if (link) link.onclick=setup?byId("action").onclick:byId("supply").onclick;
        }
    }
    update(null,describeSupply(null));
    client.start();
}
document.addEventListener("visibilitychange",()=>{
    if (document.visibilityState==="visible") lightClient?.refresh();
});
