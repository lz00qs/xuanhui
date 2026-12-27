// node tests/web/browser.mjs [--mobile-only | --desktop-only] [--skip-ota | --pairing-only]
// Node 22.4+ and Chrome/Chromium (override CHROME_BIN). No hardware or credentials.
// Each run retains screenshots and report.json in a new temporary output directory.
import assert from "node:assert/strict";
import {spawn} from "node:child_process";
import {createHash} from "node:crypto";
import {mkdtemp, readFile, readdir, rm, writeFile} from "node:fs/promises";
import {createServer} from "node:http";
import {tmpdir} from "node:os";
import {extname, join} from "node:path";
import {setTimeout as delay} from "node:timers/promises";
import {fileURLToPath} from "node:url";

const root = fileURLToPath(new URL("../../main/web/", import.meta.url));
const executable = process.env.CHROME_BIN || (process.platform === "darwin"
    ? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" : "chromium");
const flags = new Set(process.argv.slice(2));
const views = [
    {id: "mobile", width: 390, height: 844, mobile: true},
    {id: "desktop", width: 1440, height: 900, mobile: false}
].filter(v => !flags.has(v.mobile ? "--desktop-only" : "--mobile-only"));
assert(views.length, "Choose one viewport or omit both flags");
const report = {
    source: "SIMULATED HUB / loopback only",
    passed: [], failures: [], shots: {}, assets: [], traffic: [], exceptions: []
};
let view, hub, chrome, browser, origin;

function pass(name, details = {}) {
    console.log("PASS", view?.id || "", name, details);
    report.passed.push({view: view?.id, name, ...details});
}

function fail(name, reason) {
    console.error("FAIL", view?.id || "", name, reason);
    report.failures.push({view: view?.id, name, reason: String(reason)});
    process.exitCode = 1;
}

async function until(check, description, timeout = 7000) {
    const end = Date.now() + timeout;
    while (Date.now() < end) {
        const value = await check();
        if (value) return value;
        await delay(60);
    }
    throw Error("Timeout: " + description);
}

// Mirror pack-web.py's URI map. No file lookup is based on a request path.
async function readAssets() {
    const files = new Map();
    const types = {".html": "text/html", ".js": "text/javascript", ".css": "text/css"};
    for (const entry of await readdir(root, {withFileTypes: true})) {
        if (!entry.isFile()) continue;
        const path = entry.name === "index.html" ? "/" : "/" + entry.name;
        files.set(path, [types[extname(entry.name)], await readFile(join(root, entry.name))]);
    }
    const icons = {};
    for (const f of await readdir(join(root, "icons"))) {
        if (f.endsWith(".svg")) icons[f.slice(0, -4)] = await readFile(join(root, "icons", f), "utf8");
    }
    files.set("/icons.json", ["application/json", JSON.stringify(icons)]);
    return files;
}

// Only the fields checked by the browser are populated. This is not a flashable image.
const dummy = Buffer.alloc(20480);
dummy[0] = 0xe9;
dummy.writeUInt16LE(5, 12);
dummy.writeUInt32LE(0xabcd5432, 32);
dummy.write("mock-v9.1", 48);
dummy.write("xuanhui-hub", 80);
dummy.fill(0xcd, 176, 208);
const production = Buffer.from(dummy);
production.fill(0, 48, 80).write("1.2.3", 48);
const signed = Buffer.concat([Buffer.alloc(101, 0x5a), production]);
signed[0] = 1;
signed.writeUInt32LE(production.length, 1);
createHash("sha256").update(production).digest().copy(signed, 5);
const accessFields = {signed_ota: true, developer: false, developer_pending: false, dev_board: false,
    ble_enabled: true, lan_enabled: true};
const assets = await readAssets();
const out = await mkdtemp(join(tmpdir(), "xuanhui-web-"));
const profile = await mkdtemp(join(tmpdir(), "xuanhui-chrome-"));
const dummyFile = join(profile, "xuanhui-hub-vmock-v9.1.bin");
const otherFile = join(profile, "other-device.bin");
const signedFile = join(profile, "mock.xhota"), productionFile = join(profile, "mock.bin");
const corruptFile = join(profile, "corrupt.xhota");
const password = "simulated-password", token = "0123456789abcdef".repeat(2);
const wifi = "Mock 2.4 GHz";

function newHub() {
    return {
        configured: true, session: false, mode: "normal", offline: false,
        writing: 0, peak: 0, patches: [], failedReads: 0, remoteOn: false,
        ota: "ok", otaCount: 0, settings: {full_mw: 36000, idle_mw: 1000, min_pct: 1, max_pct: 100},
        light: {on: false, brightness: 53, cct_k: 3286, version: 1},
        ble: {available: true, name: "XuanHui 1a2b", bonds: 0, connections: 0, remaining_s: 0,
            physical_pairing: true, pairing_slot: true, pending: false, pair_mode: false, stack_free: 1024},
        status: {
            project: "xuanhui-hub", model: "XH-HUB-01", hostname: "xuanhui-hub-1a2b.local",
            connecting: false, recovery_ap: false, ssid: wifi, ip: "192.0.2.48", error: "",
            version: "mock-v9", image: "ab".repeat(32), boot: "1111222233334444",
            slot: "ota_0", target: "ota_1", capacity: 1740800, valid: true
        }
    };
}

function pressWheel(patch) {
    Object.assign(hub.light, patch);
    hub.light.version++;
}

// Model just the lamp firmware's UI inputs. Counts approximate a settled frame.
function lightJSON(h) {
    const {light, settings} = h;
    const [mv, ma, position] = h.mode === "usb" ? [5000, 3000, 1] : h.mode === "weak" ? [9000, 3000, 2]
        : h.mode === "limited" ? [15000, 2000, 4] : [20000, 3000, 5];
    const weak = mv < 12000;
    const ready = !weak && !!settings.full_mw;
    const offer = mv * ma / 1000, budget = weak ? null : offer * 0.9;
    const period = 8192, low = (318 / period) ** (1 / 2.2);
    const fraction = ready ? (budget - settings.idle_mw) / (settings.full_mw - settings.idle_mw) : 0;
    const cap = Math.max(0, Math.min(period, Math.floor(period * fraction)));
    const desired = Math.round((low + (1 - low) * light.brightness / 100) ** 2.2 * period);
    const starting = light.on && h.starting && ready;
    const counts = light.on && !starting ? Math.min(cap, desired) : 0;
    const cool = Math.round(counts * (1 / 2700 - 1 / light.cct_k) / (1 / 2700 - 1 / 5000));
    const reason = !settings.full_mw ? "lamp_input_unset" : weak ? "sample_source_required"
        : starting ? "sample_stabilizing" : !light.on ? "off" : desired > cap ? "lamp_input_limit" : "sample_count_cap";
    return {
        ...light, boot: h.status.boot, pending: false, fading: false,
        output: {
            applied_version: light.version, sample_ms: Math.floor(performance.now()), fixture: false,
            state: starting ? "boost_start" : counts ? "running" : "idle",
            source: "gpio_ledc", en: starting || !!counts, active: !!counts,
            warm_count: counts - cool, cool_count: cool, period, measured_brightness: null
        },
        power: {
            protocol: "pd", pd_state: "ambiguous", requested_position: position, requested_mv: mv,
            advertised_mw: offer, available_ma: ma, inferred_mv: null, nominal_floor_mv: 5000,
            measured_vbus_mv: null, measured_input_ma: null, measured_input_mw: null,
            local_start: false, sample_offer_mw: offer, sample_source_ready: ready,
            min_pct: settings.min_pct, max_pct: settings.max_pct,
            web_start_ready: ready && cap > 0 && !light.on && !h.blocked,
            pwm_cap_counts: cap, input_budget_mw: budget, led_budget_mw: null,
            estimated_led_mw: null, scale_ppm: 0, reason, confidence: "none"
        }
    };
}

async function patchLight(h, patch, reply) {
    const fields = Object.entries(patch);
    const valid = fields.every(([key, value]) => {
        if (key === "on") return typeof value === "boolean";
        if (!Number.isInteger(value)) return false;
        if (key === "brightness") return value >= 1 && value <= 100;
        return key === "cct_k" && value >= 2700 && value <= 5000;
    });
    if (!fields.length || !valid) return reply(400, "参数错误");
    if (patch.on && !h.light.on) {
        h.remoteOn = true;
        if (!lightJSON(h).power.web_start_ready) return reply(409, "当前无法开灯");
    }
    h.peak = Math.max(h.peak, ++h.writing);
    h.patches.push(patch);
    Object.assign(h.light, patch);
    h.light.version++;
    // Hold a snapshot while more input arrives. A stale response must not undo a newer edit.
    const snapshot = lightJSON(h);
    await delay(300);
    h.writing--;
    reply(200, snapshot);
}

async function upload(h, data, reply) {
    if (!data.equals(h.expectedFile ?? dummy)) return reply(400, "错误的模拟文件");
    h.otaCount++;
    await delay(100);
    if (h.ota === "error") return reply(409, "模拟 OTA 写入失败");
    h.status.boot = "aaaabbbbccccdddd";
    h.session = false;
    if (h.ota !== "rollback") {
        Object.assign(h.status, {image: "cd".repeat(32), version: h.access ? "1.2.3" : "mock-v9.1", slot: "ota_1", target: "ota_0"});
        if (["project", "model", "version"].includes(h.ota)) h.status[h.ota]="wrong";
    }
    reply(200, {accepted: true});
}

async function mockAPI(h, req, route, reply) {
    const post = req.method === "POST";
    const auth = h.session && req.headers["x-xh-session"] === token;
    const chunks = [];
    for await (const c of req) chunks.push(c);
    const data = Buffer.concat(chunks);
    if (post && req.headers["x-xh-request"] !== "1") return reply(403, "missing guard");
    const body = post && route !== "ota" ? JSON.parse(data.toString()) : null;
    const lang = req.headers["x-xh-language"];
    assert.equal(lang, "zh");
    const log = {view: view.id, route, method: req.method, auth, lang};
    if (route === "light" && post) log.body = body;
    report.traffic.push(log);
    if (h.offline) {
        h.failedReads++;
        return req.socket.destroy();
    }
    const admin = h.status.admin_set ?? h.configured;
    const allowed = h.status.setup_allowed ?? (!admin && !h.ble?.bonds && !h.ble?.pending);
    const status = () => reply(200, {...h.status, configured: h.configured, authenticated: auth,
        admin_set: admin, setup_allowed: allowed, pair_ap: h.status.pair_ap ?? !h.configured,
        pair_mode: h.status.pair_mode ?? (!h.configured || !!h.ble?.pair_mode),
        homekit: auth, ble: auth && h.ble ? true : undefined, lamp_power: auth ? h.settings : undefined,
        ...(auth && h.access ? {...h.access, ble_bonds: h.ble.bonds} : {})});
    if (route === "status") return status();
    if (route === "login" && post) {
        if (body.password !== password) return reply(401, "密码不正确");
        h.session = true;
        return reply(200, {token});
    }
    if (!auth && (!allowed || !["scan", "setup"].includes(route))) return reply(401, "请登录");
    if (route === "manage" && post && h.access) {
        const [key] = Object.keys(body);
        assert(["ble_enabled", "lan_enabled", "developer"].includes(key));
        assert.deepEqual(body, {[key]: !!body[key]});
        if (body.lan_enabled === false && !h.ble.connections) return reply(409, "请连接蓝牙客户端");
        if (key === "developer") {
            h.access.developer_pending = body.developer;
            h.access.developer = false;
        } else Object.assign(h.access, body);
        if (body.lan_enabled === false && h.dropReply) return req.socket.destroy();
        return status();
    }
    if (route === "logout" && post) {
        h.session = false;
        return reply(200, {});
    }
    if (route === "scan") {
        if (h.scanGate) await h.scanGate;
        if (h.scanFails) return reply(503, "模拟 Wi-Fi 扫描故障");
        return reply(200, h.scanResults ?? [
            {ssid: wifi, rssi: -45, locked: true}, {ssid: wifi, rssi: -60, locked: true},
            {ssid: "Test <Open> & Wi-Fi", locked: false, rssi: -80}
        ]);
    }
    if (route === "setup" && post) {
        const valid = admin ? body.ssid === "Mock Next" && !Object.hasOwn(body,"admin")
            : body.ssid === wifi && body.admin === password;
        if (!valid || body.wifi !== "mock-wifi") return reply(400, "配网参数有误");
        h.status.ssid = body.ssid;
        Object.assign(h.status, {admin_set:true, setup_allowed:false, pair_ap:false, pair_mode:false, ip:"192.0.2.48"});
        h.configured = true;
        h.setupOk = true;
        return reply(200, {});
    }
    if (route === "ble" && h.ble) {
        const ble = h.ble;
        if (post) {
            (h.blePosts ??= []).push(body);
            if (typeof body.pair === "boolean") {
                assert.deepEqual(body, {pair:body.pair});
                if (body.pair) {
                    assert(ble.remote_pairing && ble.bonds < 5 && !ble.incomplete_bonds && !h.light.on);
                    assert(!h.shutdown || h.shutdown.reads > h.shutdown.frames, "still fading");
                }
                Object.assign(ble, {pair_mode:body.pair, remaining_s:body.pair ? 180 : 0,
                    pending:false, securing:false});
            } else if (body.id) {
                assert.deepEqual(body, {id:body.id, note:body.note});
                assert(ble.peer_labels && Buffer.byteLength(body.note) <= 48);
                const client = ble.devices.find(c => c.id === body.id);
                assert(client && !client.labels_error);
                client.note = body.note;
            } else {
                assert(!ble.pair_mode && !ble.securing && h.access?.lan_enabled !== false);
                if (body.remove) {
                    assert.deepEqual(body, {remove:body.remove, confirm:true});
                    const client = ble.devices.find(c => c.id === body.remove);
                    if (!client) return reply(404, "未找到已配对设备，请刷新列表");
                    ble.devices.splice(ble.devices.indexOf(client), 1);
                    if (client.connected) ble.connections--;
                    ble.bonds--;
                } else {
                    assert.deepEqual(body, {clear:true, confirm:true});
                    Object.assign(ble, {bonds:0, connections:0, incomplete_bonds:false});
                    if (ble.devices) ble.devices = [];
                }
            }
            if (h.dropBleReply) {
                h.dropBleReply = false;
                return req.socket.destroy();
            }
        }
        return reply(200, {...ble, ble_enabled:h.access && (h.access.ble_enabled || ble.pair_mode || !!ble.securing)});
    }
    if (route === "homekit") {
        if (post && body.language) {
            assert.deepEqual(body, {language: h.language === "en" ? "zh" : "en"});
            h.language = body.language;
            h.session = false;
            return reply(200, {restarting:true});
        }
        if (post) h.disabled = !body.enabled;
        const name = h.status.instance_name ?? (h.language === "en" ? "XuanHui" : "玄晖");
        return reply(200, {enabled: !h.disabled, name, instance:name, language:h.language || "zh",
            manufacturer:"XuanHui", model:"XH-HUB-01",
            online: !h.disabled, paired: !!h.paired, sessions: h.paired ? 1 : 0,
            ...(!h.paired && !h.disabled ? {code:"573-82-614", payload:"X-HM://0077Q6WNZTEST"} : {})});
    }
    if (route === "maintenance") {
        return reply(200, {ssid: "XuanHui-Recovery-ABCD", password: "mock-only", ip: "192.168.4.1"});
    }
    if (route === "lamp-power" && post) {
        const {min_pct: min, max_pct: max} = body;
        if (!Number.isInteger(min) || !Number.isInteger(max) || min < 1 || max > 100 || min >= max)
            return reply(400, "亮度范围无效");
        if (Object.keys(body).some(k => body[k] !== h.settings[k])) {
            h.light.on = false;
            h.light.brightness = Math.min(max, Math.max(min, h.light.brightness));
            h.light.version++;
        }
        h.settings = body;
        return reply(200, body);
    }
    if (route === "light") {
        if (post) return patchLight(h, body, reply);
        const v = lightJSON(h);
        if (h.shutdown && !v.on) {
            // The command was accepted, but the actual output is still fading.
            if (++h.shutdown.reads <= h.shutdown.frames) {
                v.fading = true;
                Object.assign(v.output, {en:true, active:true, warm_count:123});
            }
        }
        return reply(200, v);
    }
    if (route === "ota" && post && req.headers["content-type"] === "application/octet-stream") {
        return upload(h, data, reply);
    }
    throw Error("Unhandled request: " + req.method + " " + route);
}

const server = createServer(async (req, res) => {
    function reply(status, value, type = typeof value === "string" ? "text/plain" : "application/json") {
        res.writeHead(status, {"Content-Type": type + "; charset=utf-8", "Cache-Control": "no-store"});
        res.end(typeof value === "string" || Buffer.isBuffer(value) ? value : JSON.stringify(value));
    }
    try {
        if (req.headers.host !== new URL(origin).host) return reply(400, "bad origin");
        const path = new URL(req.url, origin).pathname;
        if (assets.has(path)) {
            if (!report.assets.includes(path)) report.assets.push(path);
            const [type, data] = assets.get(path);
            return reply(200, data, type);
        }
        if (path === "/favicon.ico") return reply(204, "");
        if (path.startsWith("/api/")) return await mockAPI(hub, req, path.slice(5), reply);
        throw Error("Missing asset " + path);
    } catch (e) {
        fail("mock server", e.message);
        if (!res.headersSent) reply(500, "mock server error");
    }
});

// Minimal CDP transport using Node's built-in WebSocket.
const inflight = new Map();
let sequence = 0;

function send(method, params = {}) {
    return new Promise((resolve, reject) => {
        const id = ++sequence;
        const timer = setTimeout(() => {
            inflight.delete(id);
            reject(Error("CDP timeout: " + method));
        }, 15000);
        inflight.set(id, {resolve, reject, timer});
        browser.send(JSON.stringify({id, method, params}));
    });
}

function onMessage(event) {
    const {id, result, error, method, params} = JSON.parse(event.data);
    if (id) {
        const job = inflight.get(id);
        if (!job) return;
        clearTimeout(job.timer);
        inflight.delete(id);
        if (error) job.reject(Error(error.message));
        else job.resolve(result);
    } else if (method === "Network.requestWillBeSent" && params.request.url === origin + "/api/ble") {
        // Count page requests separately from Chrome's transport-level retry
        // when the server closes a reused connection before sending headers.
        (hub.bleRequests ??= []).push(params.request.method);
    } else if (method === "Runtime.exceptionThrown") {
        const details = params.exceptionDetails;
        const reason = details.exception?.description || details.text;
        report.exceptions.push(reason);
        fail("browser exception", reason);
    } else if (method === "Fetch.requestPaused") {
        const {requestId, request} = params;
        const local = request.url.startsWith(origin + "/");
        if (!local) fail("external dependency", request.url);
        const command = local ? send("Fetch.continueRequest", {requestId})
            : send("Fetch.failRequest", {requestId, errorReason: "BlockedByClient"});
        command.catch(e => fail("request interception", e.message));
    }
}

async function launch() {
    await writeFile(dummyFile, dummy);
    await writeFile(signedFile, signed);
    await writeFile(productionFile, production);
    const other = Buffer.from(dummy);
    other.write("other-board", 80);
    await writeFile(otherFile, other);
    await new Promise((resolve, reject) => {
        server.once("error", reject);
        server.listen(0, "127.0.0.1", resolve);
    });
    origin = "http://127.0.0.1:" + server.address().port;
    chrome = spawn(executable, [
        "--headless=new", "--disable-background-networking", "--disable-component-update",
        "--no-first-run", "--no-default-browser-check", "--no-proxy-server",
        "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1",
        "--remote-debugging-port=0", "--user-data-dir=" + profile, "about:blank"
    ], {stdio: "ignore"});
    let launchError;
    chrome.on("error", e => { launchError = e; });
    const port = await until(async () => {
        if (launchError) throw launchError;
        if (chrome.exitCode !== null) throw Error("Chrome exited: " + chrome.exitCode);
        try {
            return (await readFile(join(profile, "DevToolsActivePort"), "utf8")).split("\n")[0];
        } catch (e) {
            if (e.code !== "ENOENT") throw e;
        }
    }, "start Chrome", 18000);
    const pages = await (await fetch("http://127.0.0.1:" + port + "/json/list")).json();
    browser = new WebSocket(pages.find(p => p.type === "page").webSocketDebuggerUrl);
    browser.addEventListener("message", onMessage);
    await new Promise((resolve, reject) => {
        browser.onopen = resolve;
        browser.onerror = reject;
    });
    for (const name of ["Runtime", "Network", "Page", "DOM"]) await send(name + ".enable");
    await send("Network.setCacheDisabled", {cacheDisabled: true});
    await send("Fetch.enable", {patterns: [{urlPattern: "http*://*"}]});
}

// Serialize only the test callback and its explicit arguments. No app hooks required.
async function page(fn, ...args) {
    const expression = "(" + fn.toString() + ")(..." + JSON.stringify(args) + ")";
    const r = await send("Runtime.evaluate", {expression, returnByValue: true, awaitPromise: true});
    if (r.exceptionDetails) throw Error(r.exceptionDetails.exception?.description || r.exceptionDetails.text);
    return r.result.value;
}

const seen = (selector, timeout) => until(() =>
    page(s => !!document.querySelector(s), selector), selector, timeout);
const enabled = selector => until(() => page(s => {
    const el = document.querySelector(s);
    return !!el && !el.hidden && !el.matches(":disabled");
}, selector), "enabled " + selector);
const pageText = () => page(() => document.body.innerText);
const expectText = re => until(async () => re.test(await pageText()), String(re));
const submit = selector => page(s => document.querySelector(s).form.requestSubmit(), selector);
const range = (selector, value) => until(() => page((s, n) =>
    document.querySelector(s)?.valueAsNumber === n, selector, value), selector + "=" + value, 9500);

async function click(selector) {
    await enabled(selector);
    await page(s => document.querySelector(s).click(), selector);
}

async function fill(selector, value, final = false) {
    await page((s, v, final) => {
        const input = document.querySelector(s);
        input.value = v;
        input.dispatchEvent(new Event("input", {bubbles: true}));
        if (final) input.dispatchEvent(new Event("change", {bubbles: true}));
    }, selector, value, final);
}

async function viewport({width, height, mobile}) {
    await send("Emulation.setTouchEmulationEnabled", {enabled: mobile});
    await send("Emulation.setDeviceMetricsOverride", {width, height, mobile, deviceScaleFactor: 1});
}

async function shot(label, size = view) {
    const key = size.id + "-" + label;
    await delay(140);
    const dimensions = await page(() => ({
        width: innerWidth, height: innerHeight, scrollWidth: document.documentElement.scrollWidth,
        scrollHeight: document.documentElement.scrollHeight
    }));
    const {data} = await send("Page.captureScreenshot", {format: "png", captureBeyondViewport: false});
    const png = Buffer.from(data, "base64");
    await writeFile(join(out, key + ".png"), png);
    report.shots[key] = {...dimensions, visibleText: await pageText()};
    if (dimensions.scrollWidth > size.width + 1 || dimensions.width !== size.width) {
        fail(key + " horizontal overflow", JSON.stringify(dimensions));
    }
    assert.equal(png.readUInt32BE(16), size.width, "PNG width: " + key);
    assert.equal(png.readUInt32BE(20), size.height, "PNG height: " + key);
}

async function openFresh(options = {}, fragment = "") {
    await send("Page.navigate", {url: "about:blank"});
    await send("Storage.clearDataForOrigin", {origin, storageTypes: "all"});
    hub = Object.assign(newHub(), options);
    hub.settings = {min_pct: 1, max_pct: 100, ...hub.settings};
    await viewport(view);
    await send("Page.navigate", {url: origin + "/" + fragment});
    await seen((hub.status.admin_set ?? hub.configured) ? ".login #admin" :
        hub.status.setup_allowed === false ? "#retry" : "#networks");
}

async function login(testWrong = false) {
    await seen("#admin");
    if (testWrong) {
        await fill("#admin", "wrong");
        await submit("#admin");
        await expectText(/密码不正确|登录失败|密码错误/);
        assert(!hub.session);
    }
    await fill("#admin", password);
    await submit("#admin");
    await range("#brightness", hub.light.brightness);
    assert(hub.session);
}

async function management() {
    await click("#manage");
    await seen("#edit");
}

async function rapidEdits() {
    await fill("#brightness", 54);
    await until(() => hub.writing, "first write in progress");
    await page(() => {
        const slider = document.querySelector("#brightness");
        for (let i = 55; i <= 92; i++) {
            slider.value = i;
            slider.dispatchEvent(new Event("input", {bubbles: true}));
        }
        slider.dispatchEvent(new Event("change", {bubbles: true}));
        window.staleValues = [];
        window.monitor = setInterval(() => {
            const value = document.querySelector("#brightness")?.valueAsNumber;
            if (value !== 92) window.staleValues.push(value);
        }, 16);
    });
    await until(() => !hub.writing && hub.light.brightness === 92, "off preset 92");
    await delay(120);
    const stale = await page(() => {
        clearInterval(window.monitor);
        return window.staleValues;
    });
    assert.deepEqual(stale, [], "older response replaced latest slider position");
    assert(!hub.light.on && !hub.remoteOn);
    assert.equal(hub.peak, 1);
    assert(hub.patches.length <= 3, "rapid input uncoalesced");
    await range("#brightness", 92);
    pass("39 inputs, no stale overwrite, preset while off", {patches: [...hub.patches], peak: hub.peak});
}

async function dragDial(min = 1, max = 100) {
    const rect = await page(() => {
        const dial = document.querySelector("#dial");
        dial.scrollIntoView({block: "center"});
        return dial.getBoundingClientRect().toJSON();
    });
    const start = hub.patches.length;
    // Follow the 244-degree arc inside the 284 x 242 design area.
    for (let i = 0; i < 42; i++) {
        const theta = (165 + 188 * i / 41) * Math.PI / 180;
        const x = rect.x + rect.width * (142 + 117 * Math.cos(theta)) / 284;
        const y = rect.y + rect.height * (133 + 117 * Math.sin(theta)) / 242;
        if (view.mobile) {
            const type = i === 0 ? "touchStart" : i === 41 ? "touchEnd" : "touchMove";
            const touchPoints = i === 41 ? [] : [{x, y, id: 1}];
            await send("Input.dispatchTouchEvent", {type, touchPoints});
        } else {
            const type = i === 0 ? "mousePressed" : i === 41 ? "mouseReleased" : "mouseMoved";
            await send("Input.dispatchMouseEvent", {
                type, x, y, button: "left", buttons: i === 41 ? 0 : 1, clickCount: 1
            });
        }
        await delay(view.mobile ? 1 : 7);
    }
    const last = await page(() => document.querySelector("#brightness").valueAsNumber);
    assert(last >= Math.round(min + (max-min)*0.8) && last <= Math.round(min + (max-min)*0.85),
        "unexpected dial position: " + last);
    assert(hub.patches.slice(start).every(p => p.brightness >= min && p.brightness <= max));
    await until(() => !hub.writing && hub.light.brightness === last, "dial release " + last);
    const count = hub.patches.length - start;
    assert.equal(hub.peak, 1);
    assert(count > 0 && count <= 7, "drag write count: " + count);
    pass("pointer drag, release sends final value", {count, last, peak: hub.peak});
    await page(() => scrollTo(0, 0));
}

async function tap(selector) {
    const point = await page(s => {
        const box = document.querySelector(s).getBoundingClientRect();
        return {x: box.x + box.width / 2, y: box.y + box.height / 2};
    }, selector);
    if (view.mobile) {
        await send("Input.dispatchTouchEvent", {type: "touchStart", touchPoints: [point]});
        await send("Input.dispatchTouchEvent", {type: "touchEnd", touchPoints: []});
    } else {
        for (const type of ["mousePressed", "mouseReleased"]) {
            await send("Input.dispatchMouseEvent", {type, ...point, button: "left", clickCount: 1});
        }
    }
}

async function loginFocus() {
    await tap("#admin");
    await seen("#admin:focus");
    await shot("login-focus");
    const checkFocus = async type => {
        const result = await page(() => {
            const input = document.querySelector("#admin");
            input.focus();
            const box = input.closest(".fieldbox");
            return [input.type, input.autocomplete, getComputedStyle(input).outlineStyle,
                getComputedStyle(box).outlineStyle];
        });
        assert.deepEqual(result, [type, "current-password", "none", "solid"]);
    };
    await checkFocus("password");
    const toggle = '[data-toggle="admin"]';
    for (const type of ["keyDown", "keyUp"]) {
        await send("Input.dispatchKeyEvent", {type, key: "Tab", code: "Tab", windowsVirtualKeyCode: 9});
    }
    await seen(toggle + ":focus-visible");
    assert.equal(await page(() => getComputedStyle(document.activeElement).outlineStyle), "solid");
    await click(toggle);
    await checkFocus("text");
    await click(toggle);
    await checkFocus("password");
    pass("single login field focus outline and visible keyboard focus on password toggle");
}

async function switchControl() {
    await openFresh({light:{on:false, brightness:97, cct_k:4000, version:1}});
    await login();
    const off = '#power[role="switch"][aria-checked=false]';
    const on = '#power[role="switch"][aria-checked=true]';
    await enabled(off);
    await shot("switch-off");
    const top = await page(() => document.querySelector("#power").getBoundingClientRect().y);
    hub.starting = true;
    await tap("#power svg");
    await seen(off + '[aria-busy=true]');
    // A second click while waiting cannot invert the unconfirmed target.
    await page(() => document.querySelector("#power").click());
    await enabled(on);
    await expectText(/开启中/);
    assert.equal(await page(() => document.querySelector("#power").getBoundingClientRect().y), top);
    assert.equal(await page(() => document.querySelector("#condition").textContent), "");
    hub.starting = false;
    await expectText(/已开/);
    await delay(100);
    await shot("switch-on");
    assert.deepEqual(hub.patches, [{on:true}]);
    await page(() => document.querySelector("#power").focus());
    for (const type of ["keyDown", "keyUp"]) {
        await send("Input.dispatchKeyEvent", {type, key:" ", code:"Space", windowsVirtualKeyCode:32});
    }
    await enabled(off);
    assert.deepEqual(hub.patches, [{on:true}, {on:false}]);
    assert.equal(hub.light.brightness, 97);
    assert.equal(hub.light.cct_k, 4000);
    pass("switch tap, duplicate press, confirmed state, keyboard off and preserved preset");

    // A lock can arrive after a GET. Reject the POST, then confirm the UI
    // does not report success or replay that start when the lock clears.
    hub.blocked = true;
    await click(off);
    await expectText(/当前无法开灯/);
    await seen(off + ':disabled[aria-busy=false]');
    hub.blocked = false;
    await enabled(off);
    assert.equal(hub.patches.length, 2);
    assert(!hub.light.on);
    hub.mode = "limited";
    await expectText(/亮度上限约 84%/);
    await click(off);
    await enabled(on);
    await expectText(/已限亮/);
    assert.equal(hub.light.brightness, 97);
    hub.mode = "weak";
    await expectText(/仅支持设备维护/);
    await click(on);
    await seen(off + ":disabled");
    assert(!hub.light.on);
    assert.deepEqual(hub.patches.slice(2), [{on:true}, {on:false}]);
    assert.equal(hub.peak, 1);
    pass("409 resync, budget-limited Web start and cancel when PD drops");
}

async function controls() {
    await openFresh();
    await shot("login");
    await loginFocus();
    await login(true);
    await shot("off");
    assert.deepEqual(await page(() => ["#brightness", "#cct"].map(s => {
        const el = document.querySelector(s);
        return [el.min, el.max];
    })), [["1", "100"], ["2700", "5000"]]);
    await enabled('#power[aria-checked=false]');
    await rapidEdits();
    await fill("#cct", 4200, true);
    // Navigate immediately. Both the live edit and its release must drain before leaving.
    await management();
    assert(!hub.writing && hub.light.cct_k === 4200, "off CCT lost on navigation");
    assert(!hub.light.on);
    await click("#back");
    await range("#cct", 4200);

    // Simulate the physical key and compare the two design viewports at the agreed values.
    pressWheel({on: true, brightness: 53, cct_k: 3286});
    await range("#brightness", 53);
    await range("#cct", 3286);
    await enabled('#power[aria-checked=true]');
    assert.deepEqual(await page(() => ["#pct", "#kelvin"].map(s =>
        document.querySelector(s).textContent)), ["53", "3286"]);
    await shot("home");
    if (view.mobile) {
        const narrow = {id: "narrow", width: 320, height: 640, mobile: true};
        await viewport(narrow);
        try { await shot("home", narrow); }
        finally { await viewport(view); }
    }
    pass("mock wheel poll and design frame at 53%, 3286 K");

    for (const [k, label] of [[2700, "warm"], [4000, "neutral"], [5000, "cool"]]) {
        const selector = '[data-k="' + k + '"]';
        await click(selector);
        await until(() => !hub.writing && hub.light.cct_k === k, "CCT preset " + k);
        await range("#cct", k);
        assert.equal(await page(s => document.querySelector(s).getAttribute("aria-pressed"), selector), "true");
        assert.equal(hub.light.brightness, 53);
        await shot(label);
    }
    pass("warm, neutral, cool presets");
    await dragDial();

    hub.mode = "limited";
    pressWheel({brightness: 100, cct_k: 3500});
    await range("#brightness", 100);
    await expectText(/已限亮/);
    await expectText(/84%/);
    await shot("limited");
    assert.equal(hub.light.brightness, 100);
    await click("#supply");
    await expectText(/15\s*V/);
    await expectText(/27\s*W/);
    await shot("supply");
    await click("#back");
    await range("#brightness", 100);
    await expectText(/已限亮/);
    // Only the supply changes. No wheel event, target revision or write is needed.
    const target = {...hub.light};
    hub.mode = "normal";
    await expectText(/供电正常/);
    await expectText(/请求 20 V/);
    await range("#brightness", 100);
    await range("#cct", 3500);
    assert.deepEqual(hub.light, target);
    assert.equal(await page(() => document.querySelector("#condition").textContent), "");
    await shot("restored");
    pass("supply recovery keeps the same lit target and version");
    await click("#power");
    await until(() => !hub.writing && !hub.light.on, "power off");
    assert.equal(hub.light.brightness, 100);
    assert(!hub.remoteOn);
    pressWheel({brightness: 75});
    for (const [mode, volts] of [["weak", 9], ["usb", 5]]) {
        hub.mode = mode;
        await expectText(new RegExp("请求 " + volts + " V"));
        await range("#brightness", 75);
        await expectText(/仅支持设备维护/);
        assert(await page(() => ["#power", "#brightness", "#cct", "[data-k]"].every(s =>
            document.querySelector(s).disabled)));
        await shot(mode);
        pass(volts + " V maintenance with controls disabled after power off");
    }

    hub.mode = "normal";
    hub.offline = true;
    await until(() => hub.failedReads, "simulated disconnect");
    await expectText(/连接中断/);
    await shot("offline");
    hub.offline = false;
    pressWheel({brightness: 39, cct_k: 3100});
    await range("#brightness", 39);
    await range("#cct", 3100);
    await enabled("#brightness");
    await shot("reconnected");
    hub.session = false;
    await seen("#admin", 10500);
    await login();
    await range("#brightness", 39);
    pass("disconnect, automatic recovery, session expired, re-login");
}

async function subPercentLimit() {
    // A 27 W budget and 26.7 W idle leave a nonzero cap below the curve's first step.
    await openFresh({mode: "limited", settings: {full_mw: 36000, idle_mw: 26700}});
    await login();
    assert.equal(lightJSON(hub).power.pwm_cap_counts, 264);
    await expectText(/亮度上限低于 1%/);
    await enabled('#power[aria-checked=false]');
    await shot("limited-off");
    await click("#supply");
    await expectText(/亮度上限低于 1%/);
    assert(!hub.light.on && !hub.patches.length);
    pass("sub-1% limit agrees on the off screen and supply details");
}

async function unsetPower() {
    await openFresh({settings: {full_mw: 0, idle_mw: 0}});
    await login();
    await expectText(/请先设置灯具功率/);
    assert(await page(() => ["#power", "#brightness", "#cct", "[data-k]"].every(s =>
        document.querySelector(s).disabled)));
    await shot("unset");
    await click("#action");
    await seen("#lamp-full");
    assert.equal(await page(() => document.querySelector("#lamp-full").value), "");
    await fill("#lamp-full", 36);
    await fill("#lamp-idle", 1);
    await submit("#lamp-full");
    await expectText(/灯具设置已保存/);
    await click("#back");
    await enabled("#brightness");
    assert(!hub.light.on && !hub.remoteOn);
    pass("unset lamp power locks controls and offers setup");
}

async function brightnessRange() {
    await openFresh({light:{on:true, brightness:97, cct_k:4000, version:1}});
    await login();
    await management();
    await click("#lamp-power");
    await seen("#lamp-min");
    const values = () => page(() => ["#lamp-min","#lamp-max"].map(s => document.querySelector(s).valueAsNumber));
    assert.deepEqual(await values(), [1,100]);
    for (const [low, high] of [[0,80],[15,101],[15.5,80],[80,80],[90,70]]) {
        await fill("#lamp-min", low);
        await fill("#lamp-max", high);
        assert(await page(() => document.querySelector("form .primary").disabled));
    }
    await expectText(/最低亮度须小于最高亮度/);
    await shot("range-invalid");
    assert.equal(hub.light.on, true);
    assert.deepEqual([hub.settings.min_pct,hub.settings.max_pct],[1,100]);
    await fill("#lamp-min", 15);
    await fill("#lamp-max", 80);
    await shot("range-settings");
    if (view.mobile) {
        const narrow = {id:"narrow",width:320,height:640,mobile:true};
        await viewport(narrow);
        try { await shot("range-settings",narrow); }
        finally { await viewport(view); }
    }
    await click("form .primary");
    await expectText(/亮度范围为 15%–80%/);
    assert.deepEqual(hub.settings, {full_mw:36000,idle_mw:1000,min_pct:15,max_pct:80});
    assert(!hub.light.on && hub.light.brightness===80);
    await click("#back");
    await range("#brightness", 80);
    const endpoints = () => page(() => {
        const slider = document.querySelector("#brightness");
        return [slider.min,slider.max,document.querySelector(".minimum").textContent,
            document.querySelector(".maximum").textContent];
    });
    assert.deepEqual(await endpoints(), ["15","80","15%","80%"]);
    await shot("range-home");
    await dragDial(15,80);
    await page(() => document.querySelector("#brightness").focus());
    for (const [key, code, pct] of [["Home",36,15],["End",35,80]]) {
        for (const type of ["keyDown","keyUp"])
            await send("Input.dispatchKeyEvent",{type,key,code:key,windowsVirtualKeyCode:code});
        await range("#brightness",pct);
        await until(() => !hub.writing && hub.light.brightness===pct, key+" applied");
    }
    assert(!hub.light.on && !hub.remoteOn);
    pass("custom range validation, saved lamp off, dial and keyboard endpoints");
    await click("#supply");
    await expectText(/15%–80%/);
    await click("#lamp-power");
    assert.deepEqual(await values(), [15,80]);
    await click("#reset-range");
    assert.deepEqual(await values(), [1,100]);
    assert.equal(hub.settings.min_pct, 15);
    await click("form .primary");
    await expectText(/亮度范围为 1%–100%/);
    await click("#back");
    await range("#brightness",80);
    assert.deepEqual(await endpoints(), ["1","100","1%","100%"]);
    assert(!hub.light.on);
    pass("range reset requires save and retains in-range preset");
}

async function bluetooth() {
    await openFresh({ble: null});
    await login();
    await management();
    assert(!await page(() => !!document.querySelector("#ble")));
    assert(!await page(() => !!document.querySelector("#access")));
    await openFresh({access: {...accessFields, lan_enabled:false},
        status: {...newHub().status, pair_ap:true, pair_mode:true},
        ble: {...newHub().ble, bonds:1, pair_mode:true, remaining_s:100}});
    await login();
    await management();
    await click("#maintenance");
    await expectText(/SW1.*3–5.*WPA2/s);
    await click("#back");
    await click("#ble");
    await expectText(/请先启用局域网/);
    assert(await page(() => document.querySelector("#ble-clear").disabled));
    await enabled("#ble-cancel");
    await click("#back");
    pass("temporary recovery access cannot clear bonds with LAN disabled");
    await openFresh({});
    await login();
    await management();
    await click("#ble");
    await expectText(/XuanHui 1a2b/);
    await expectText(/SW1.*3–5/);
    assert(!await page(() => !!document.querySelector("#ble-code,#ble-pair:not([hidden])")));
    assert(await page(() => document.querySelector("#ble-cancel").hidden));
    Object.assign(hub.ble, {pair_mode:true, remaining_s:178});
    await enabled("#ble-cancel");
    await expectText(/178.*SW2/s);
    Object.assign(hub.ble, {pending:true, remaining_s:155, connections:2});
    await expectText(/SW2.*(USB-C|Type-C).*30/s);
    await shot("bluetooth-pairing");
    assert.doesNotMatch(await pageText(), /配对码|passkey|允许配对|Allow pairing/i);
    await click("#ble-cancel");
    await until(() => !hub.ble.remaining_s, "stop pairing");
    await expectText(/SW1.*较早连接/s);
    assert.doesNotMatch(await pageText(), /先断开其中一台|Disconnect one to pair another/i);
    assert(await page(() => document.querySelector("#ble-window").hidden));
    Object.assign(hub.ble, {securing:true});
    await expectText(/加密绑定/);
    assert(await page(() => document.querySelector("#ble-clear").disabled));
    Object.assign(hub.ble, {securing:false,bonds:0,local_bond_clear:true,incomplete_bonds:true});
    await expectText(/记录不完整/);
    await enabled("#ble-clear");
    Object.assign(hub.ble, {bonds:5,incomplete_bonds:false});
    await expectText(/远离 Type-C/);
    Object.assign(hub.ble, {bonds: 2});
    await expectText(/SW1.*较早连接/s);
    await expectText(/2 \/ 2/);
    await enabled("#ble-clear");
    await page(() => { window.confirm = () => false; });
    await click("#ble-clear");
    assert.equal(hub.ble.bonds, 2);
    await page(() => { window.confirm = () => true; });
    await click("#ble-clear");
    await expectText(/0 \/ 5/);
    assert.equal(hub.ble.connections, 0);
    Object.assign(hub.ble, {remaining_s: 152, pair_mode:true, pending:true});
    await enabled("#ble-cancel");
    hub.session = false;
    await seen("#admin");
    assert.doesNotMatch(await pageText(), /SW2/);
    pass("BLE physical pairing, pending authorization, cancellation, two connections, confirmed removal and expiry");
}

async function bluetoothManagement() {
    const mac = "112233445566";
    const peers = [
        {id:"0-" + mac, connected:true, name:"书房的 MacBook Air", note:""},
        {id:"1-" + mac, connected:false, name:"书房的 MacBook Air", note:"平板"}
    ];
    const ble = {...newHub().ble, name:"玄晖 1A2B", remote_pairing:true, peer_labels:true,
        bonds:2, connections:1, devices:peers};
    await openFresh({access:{...accessFields}, ble});
    await login();
    await management();
    await click("#ble");
    await expectText(/书房的 MacBook Air.*已连接.*11:22:33:44:55:66.*公共地址.*平板.*未连接.*随机地址/s);
    await shot("bluetooth-management");
    // A passive poll must not replace the focused action.
    await page(() => document.querySelector(".ble-edit").focus());
    await until(() => hub.bleRequests.length >= 2, "automatic BLE refresh");
    await enabled("#ble-refresh");
    assert(await page(() => document.activeElement.matches(".ble-edit")));
    const toggle = value => seen(`#ble_enabled[aria-checked=${value}]`);
    await page(() => { window.confirm = () => false; });
    await click("#ble_enabled");
    assert(hub.access.ble_enabled);
    await page(() => { window.confirm = () => true; });
    await click("#ble_enabled");
    await toggle(false);
    await click("#back");
    await click("#ble");
    await toggle(false);
    await click("#ble_enabled");
    await toggle(true);
    pass("Bluetooth can be re-enabled on the same page after a confirmed disable");

    const edit = ".ble-peer:nth-child(2) .ble-edit";
    await click(edit);
    await seen("dialog[open]");
    assert.equal(await page(() => document.querySelector("#ble-note").value), "平板");
    await fill("#ble-note", "灯".repeat(17));
    await expectText(/不能超过 48/);
    assert(await page(() => document.querySelector("#ble-save").disabled));
    await fill("#ble-note", "灯".repeat(16));
    await enabled("#ble-save");
    await fill("#ble-note", "  客厅 <b>平板</b>  ");
    await shot("bluetooth-note");
    await click("#ble-save");
    await expectText(/客厅 <b>平板<\/b>/);
    assert.deepEqual(hub.blePosts, [{id:peers[1].id, note:"客厅 <b>平板</b>"}]);
    assert(!await page(() => !!document.querySelector("#ble-devices b")));
    await click(edit);
    await fill("#ble-note", "");
    await submit("#ble-note");
    await until(() => peers[1].note === "", "clear note");
    await seen("dialog:not([open])");
    await click(edit);
    await fill("#ble-note", "不覆盖其他客户端的修改");
    peers[1].note = "新备注";
    await click("#ble-save");
    await expectText(/备注已变化/);
    await click("#ble-dismiss");
    await expectText(/新备注/);
    assert.equal(hub.blePosts.length, 2);
    pass("typed address, escaped note, UTF-8 limit, clear and concurrent edit");

    const reread = async () => {
        await click("#ble-refresh");
        await enabled("#ble-refresh");
    };
    peers[0].name = "A".repeat(48);
    peers[1].labels_error = true;
    await reread();
    await expectText(/名称读取失败/);
    assert(await page(s => document.querySelector(s).disabled, edit));
    const narrow = {id:"narrow", width:320, height:690, mobile:true};
    if (view.mobile) {
        await viewport(narrow);
        await shot("bluetooth-long-name", narrow);
        await viewport(view);
    }
    peers[1].labels_error = false;
    Object.assign(ble, {bonds:5});
    await reread();
    await expectText(/请先删除一台/);
    assert(await page(() => document.querySelector("#ble-pair").disabled));
    Object.assign(ble, {bonds:2, connections:2});
    await reread();
    pressWheel({on:true});
    await page(() => { window.confirm = text => { window.question = text; return false; }; });
    await click("#ble-pair");
    await until(() => page(() => !!window.question), "start confirmation");
    assert.match(await page(() => window.question), /关灯.*较早连接/s);
    assert(hub.light.on && !hub.patches.length);
    await page(() => { window.confirm = () => true; });
    hub.shutdown = {reads:0, frames:2};
    await click("#ble-pair");
    await enabled("#ble-cancel");
    await expectText(/剩余 .* 秒/);
    assert.deepEqual(hub.patches, [{on:false}]);
    assert.deepEqual(hub.blePosts.at(-1), {pair:true});
    assert(await page(() => ["#ble_enabled", ".ble-edit", ".ble-remove", "#ble-clear"]
        .every(s => document.querySelector(s).disabled)));
    Object.assign(ble, {securing:true, pair_mode:false, remaining_s:0});
    await reread();
    await expectText(/正在完成加密绑定/);
    await click("#ble-cancel");
    await enabled("#ble-pair");
    assert.deepEqual(hub.blePosts.at(-1), {pair:false});
    pass("full bonds, two-connection warning, cancel, confirmed fade-out and stop while securing");

    const second = ".ble-peer:nth-child(2) .ble-remove";
    await page(() => { window.confirm = text => { window.question = text; return false; }; });
    await click(second);
    assert.match(await page(() => window.question), /新备注.*随机地址/);
    assert.equal(ble.bonds, 2);
    await page(() => { window.confirm = () => true; });
    hub.dropBleReply = true;
    hub.bleRequests = [];
    await click(second);
    await expectText(/1 \/ 5/);
    assert.equal(peers[0].id, "0-" + mac);
    assert.deepEqual(hub.bleRequests.slice(0, 2), ["POST", "GET"]);
    assert.equal(hub.bleRequests.filter(m => m === "POST").length, 1);
    assert.deepEqual(hub.blePosts.at(-1), {remove:"1-" + mac, confirm:true});
    assert(!await page(() => !!document.querySelector("#feedback")));
    await click("#ble-clear");
    await expectText(/暂无已配对设备/);
    assert.deepEqual(hub.blePosts.at(-1), {clear:true, confirm:true});
    assert(!ble.bonds && !ble.devices.length);
    pass("targeted removal, read after lost reply without application retry, and clear all");
    await click("#ble-pair");
    await enabled("#ble-cancel");
    assert.deepEqual(hub.patches, [{on:false}], "already dark, no additional light command");
    await click("#ble-cancel");
    await enabled("#ble-pair");
    await click("#back");
    await seen(".management");
    pass("start on dark lamp and return to management");
}

async function access() {
    const previousWrites = report.traffic.filter(r => r.route === "manage").length;
    await openFresh({access: {...accessFields}, dropReply: view.mobile});
    await login();
    await management();
    await click("#access");
    await enabled("#ble_enabled");
    assert(await page(() => document.querySelector("#lan_enabled").disabled));
    const checked = (key, on) => seen(`#${key}[aria-checked=${on}]`);
    await page(() => { window.confirm = () => true; });
    await click("#ble_enabled");
    await checked("ble_enabled", false);
    await click("#back");
    await enabled("#ble");
    hub.ble.bonds = 1;
    await click("#access");
    await click("#ble_enabled");
    await checked("ble_enabled", true);
    await page(() => { window.confirm = () => false; });
    await click("#developer");
    await click("#lan_enabled");
    assert.equal(report.traffic.filter(r => r.route === "manage").length, previousWrites + 2);
    await page(() => { window.confirm = () => true; });
    await click("#developer");
    await seen("#cancel-dev");
    await checked("developer", false);
    await expectText(/SW1/);
    await shot("developer-pending");
    await click("#cancel-dev");
    await enabled("#developer");
    assert(!hub.access.developer_pending);
    await click("#developer");
    await seen("#cancel-dev");
    hub.access.developer_pending = false;
    await expectText(/未确认开启/);
    await click("#developer");
    await seen("#cancel-dev");
    Object.assign(hub.access, {developer: true, developer_pending: false});
    await checked("developer", true);
    await click("#developer");
    await checked("developer", false);
    await click("#lan_enabled");
    await expectText(/请连接蓝牙客户端/);
    assert(hub.access.lan_enabled);
    hub.ble.connections = 1;
    await click("#lan_enabled");
    await expectText(view.mobile ? /局域网可能已停用/ : /局域网已停用/);
    assert(!hub.access.lan_enabled);
    assert(!await page(() => sessionStorage.getItem("xh-session")));
    pass("authenticated access, connected BLE guard, LAN disconnect and developer confirmation lifecycle");
}

async function settings() {
    await openFresh();
    await login();
    await click("#supply");
    await click("#lamp-power");
    await seen("#lamp-full");
    await shot("lamp-power");
    await fill("#lamp-full", 10);
    await fill("#lamp-idle", 14);
    await submit("#lamp-full");
    await expectText(/待机功率须小于满亮功率/);
    assert.equal(hub.settings.full_mw, 36000);
    await fill("#lamp-full", 38.4);
    await fill("#lamp-idle", 0.6);
    await submit("#lamp-full");
    await expectText(/灯具设置已保存/);
    assert.deepEqual(hub.settings, {full_mw: 38400, idle_mw: 600, min_pct:1, max_pct:100});
    await shot("saved");
    await click("#back");
    await seen("#brightness");
    pressWheel({on: true, brightness: 66});
    await range("#brightness", 66);
    await management();
    await click("#lamp-power");
    await seen("#lamp-full");
    hub.shutdown = {reads:0, frames:3};
    await submit("#lamp-full");
    await expectText(/灯具设置已保存/);
    assert(!hub.light.on && hub.patches.some(p => p.on === false));
    assert(hub.shutdown.reads > hub.shutdown.frames, "success before settled GPIO/LEDC readback");
    hub.shutdown = null;
    await click("#back");
    pass("unchanged settings wait for confirmed shutdown");

    await management();
    await click("#lamp-power");
    hub.shutdown = {reads:0, frames:Infinity};
    await submit("#lamp-full");
    await expectText(/未确认灯已关闭/);
    assert(!await page(() => document.querySelector(".notice.good")));
    await enabled("#back");
    hub.shutdown = null;
    await click("#back");
    pass("unconfirmed output never claims a successful shutdown");

    await management();
    await shot("manage");
    await click("#homekit");
    await seen("#hk-qr");
    await shot("homekit");
    assert(await page(() => document.querySelector("#hk-qr").width > 100 &&
        document.querySelector("#hk-code").value === "573-82-614"));
    await page(() => {
        Object.defineProperty(navigator,"clipboard",{value:undefined, configurable:true});
        document.execCommand = () => false;
    });
    await click("#hk-copy");
    await expectText(/已选中配对码/);
    await click("#hk-toggle");
    await expectText(/已停用/);
    assert(!await page(() => !!document.querySelector("#hk-code")));
    await click("#hk-toggle");
    await seen("#hk-qr");
    hub.paired = true;
    await expectText(/HomeKit 已配对/);
    assert(!await page(() => !!document.querySelector("#hk-qr,#hk-code")));
    await shot("homekit-paired");
    await click("#back");
    pass("HomeKit local QR, HTTP copy fallback, toggle and paired redaction");
    await click("#maintenance");
    await expectText(/XuanHui-Recovery-ABCD/);
    await expectText(/SW1.*3–5.*WPA2/s);
    assert.doesNotMatch(await pageText(), /自动开启/);
    await shot("maintenance");
    const secretType = () => page(() => document.querySelector("#secret").type);
    assert.equal(await secretType(), "password");
    await click('[data-toggle="secret"]');
    assert.equal(await secretType(), "text");
    await click('[data-toggle="secret"]');
    assert.equal(await secretType(), "password");
    await click("#back");
    await click("#edit");
    await seen(".network");
    await shot("edit");
    await click("#back");
    await click("#logout");
    await seen("#admin");
    assert(!hub.session);
    pass("lamp input config, maintenance, Wi-Fi edit and logout");
}

async function connect(expected, label) {
    await fill("#wifi", "mock-wifi");
    await submit("#wifi");
    // The connection-in-progress notice also contains “配网成功后”.
    await until(() => page(() => document.querySelector("h1")?.textContent === "Wi-Fi 配网成功"),
        "Wi-Fi success screen");
    assert((await pageText()).includes("已连接到 " + expected));
    assert(hub.setupOk && hub.status.ssid === expected);
    await shot(label);
}

async function setup() {
    const scanCount = () => report.traffic.filter(r => r.route === "scan").length;
    let scans = scanCount();
    await openFresh({configured:false, status:{...newHub().status, ssid:"", ip:"", recovery_ap:true,
        pair_ap:true, pair_mode:true, admin_set:false, setup_allowed:false}});
    await expectText(/已配对的蓝牙客户端/);
    assert(!await page(() => !!document.querySelector("#wifi,#admin,#rescan")));
    await shot("setup-ble-first");
    hub.status.admin_set=true;
    await click("#retry");
    await seen(".login #admin");
    await login();
    await management();
    await click("#edit");
    await expectText(/尚未扫描附近网络/);
    assert(!await page(() => !!document.querySelector("#admin")));
    await fill("#ssid", "Mock Next");
    await connect("Mock Next", "setup-existing-admin");
    assert.equal(scanCount(), scans);
    pass("BLE ownership requires Bluetooth admin creation, then login for first Wi-Fi setup");

    await openFresh({configured: false});
    await expectText(/尚未扫描附近网络/);
    assert(await page(() => !document.querySelector("#manual").hidden && document.querySelector("#ssid").required));
    assert(!await page(() => document.querySelector(".network") !== null));
    await shot("setup");
    await fill("#ssid", wifi);
    await fill("#admin", password);
    await connect(wifi, "configured-manual");
    assert.equal(scanCount(), scans);
    pass("first setup by SSID without a scan");

    await openFresh({configured: false, scanFails: true});
    await click("#rescan");
    await expectText(/模拟 Wi-Fi 扫描故障/);
    await enabled("#rescan");
    assert.doesNotMatch(await pageText(), /暂未找到 2.4 GHz 网络/);
    hub.scanFails = false;
    hub.scanResults = [];
    await click("#rescan");
    await expectText(/暂未找到 2.4 GHz 网络/);
    await enabled("#rescan");

    let releaseScan;
    hub.scanGate = new Promise(resolve => { releaseScan = resolve; });
    hub.scanResults = undefined;
    try {
        await click("#rescan");
        await expectText(/正在扫描/);
        assert(await page(() => document.querySelector("#rescan").disabled));
        await fill("#ssid", "Manually typed");
        await fill("#wifi", "draft-password");
    } finally {
        releaseScan();
    }
    await seen(".network");
    assert.equal(await page(() => document.querySelectorAll(".network").length), 2);
    await expectText(/Test <Open> & Wi-Fi/);
    assert(await page(() => !document.querySelector("#manual").hidden &&
        document.querySelector("#ssid").value === "Manually typed" &&
        document.querySelector("#wifi").value === "draft-password" &&
        !document.querySelector('.network[aria-pressed="true"]')));
    await click(".network");
    assert(await page(() => document.querySelector("#manual").hidden &&
        document.querySelector("#wifi").required && document.querySelector("#wifi").value === ""));
    await shot("setup-scan");
    await fill("#admin", password);
    await connect(wifi, "configured");
    assert.equal(scanCount() - scans, 3);
    pass("explicit scan: failure, empty result, retry, deduplication, escaping and input preservation");

    scans = scanCount();
    await openFresh();
    await login();
    await management();
    await click("#edit");
    await seen(".network");
    assert.equal(scanCount() - scans, 1);
    await click("#hidden");
    await fill("#wifi", "draft-password");
    await click("#hidden");
    assert(await page(() => document.querySelector("#manual").hidden && document.querySelector("#wifi").value === ""));
    await click("#hidden");
    await fill("#ssid", "Mock Next");
    await connect("Mock Next", "switched");
    pass("LAN Wi-Fi change still auto-scans and allows manual entry");

    scans = scanCount();
    await openFresh({status: {...newHub().status, recovery_ap: true, ip: ""}});
    await login();
    await management();
    await click("#edit");
    await expectText(/尚未扫描附近网络/);
    assert.equal(scanCount(), scans);
    await click("#back");
    await click("#edit");
    hub.session = false;
    await click("#rescan");
    await seen("#admin");
    assert.equal(scanCount() - scans, 1);
    pass("recovery hotspot default manual entry, back button and scan session expiry");
}

async function consoleLanguage() {
    await openFresh({paired:true}, "#en");
    await page(() => { localStorage.setItem("xh-language", "en"); });
    await send("Page.reload");
    await until(() => page(() => performance.getEntriesByType("navigation")[0].type === "reload"), "reload");
    await seen(".login #admin");
    assert.equal(await page(() => document.title), "玄晖控制台");
    assert.equal(await page(() => document.documentElement.lang), "zh-CN");
    assert(!await page(() => !!document.querySelector('#language,script[src="/language.js"]')));
    await login(true);
    await expectText(/设备管理/);
    await management();
    await click("#homekit");
    await expectText(/HomeKit 已配对/);
    await expectText(/切换为 XuanHui/);
    assert(!hub.language, "web language must not change the accessory name");
    await page(() => { window.confirm = () => false; });
    await click("#hk-language");
    assert(!hub.language && hub.session);
    await page(() => { window.confirm = () => true; });
    await click("#hk-language");
    await expectText(/配件名称已保存/);
    assert.equal(hub.language, "en");
    assert(hub.paired && !hub.session);
    await click("#retry");
    await login();
    await management();
    await click("#homekit");
    await expectText(/切换为 玄晖/);
    assert.equal(await page(() => document.querySelector(".panel .name").textContent), "XuanHui");
    await click("#hk-language");
    await expectText(/配件名称已保存/);
    assert.equal(hub.language, "zh");
    assert(hub.paired && !hub.session);
    const instance = '书房 "<b>灯</b>" & 1A2B';
    await openFresh({paired:true, status:{...newHub().status, name_sync:true, instance_name:instance}});
    await login();
    await management();
    await click("#homekit");
    await expectText(/HomeKit 已配对/);
    assert.equal(await page(() => document.querySelector("#hk .panel .name").textContent), instance);
    assert(!await page(() => !!document.querySelector("#hk-language,#hk .panel b")));
    hub.status.instance_name = "卧室 1A2B";
    await expectText(/卧室 1A2B/);
    assert(hub.session && hub.paired);
    pass("live accessory name is escaped and refreshed without restarting or unpairing");
    await openFresh({configured:false}, "#en");
    await expectText(/尚未扫描附近网络/);
    await expectText(/网络名称（SSID）/);
    pass("console language independent of accessory, cancel, paired rename in both directions");
}

async function choose(path) {
    const {root} = await send("DOM.getDocument");
    const {nodeId} = await send("DOM.querySelector", {nodeId: root.nodeId, selector: "#file"});
    await send("DOM.setFileInputFiles", {nodeId, files: [path]});
}

async function signedOTA() {
    async function prepare(settings = {}) {
        await openFresh({access: {...accessFields}, expectedFile: settings.developer ? production : signed,
            status: {...newHub().status, capacity: production.length}});
        await login();
        await management();
        Object.assign(hub.access, settings); // Physical confirmation or a second client changed the policy.
        await click("#firmware");
        await seen("#file");
        return page(() => document.querySelector("#file").accept);
    }
    assert.equal(await prepare({dev_board: true}), ".xhota");
    await choose(signedFile);
    await expectText(/-dev-no-pd/);
    const fixture = Buffer.from(signed);
    fixture.fill(0, 101+48, 101+80).write("1.2.3-app-test-r", 101+48);
    createHash("sha256").update(fixture.subarray(101)).digest().copy(fixture, 5);
    const testFile = join(profile, "app-test-r.xhota");
    await writeFile(testFile, fixture);
    await choose(testFile);
    await expectText(/仅适用于 App 测试板/);
    assert.equal(await prepare({app_test: true}), ".xhota");
    await choose(signedFile);
    await expectText(/仅适用于 App 测试板/);
    await choose(testFile);
    await enabled("#install");
    await expectText(/回滚测试包/);
    pass("App test firmware is isolated and the rollback package is labelled");
    assert.equal(await prepare(), ".xhota");
    await choose(testFile);
    await expectText(/仅适用于 App 测试板/);
    await choose(productionFile);
    await expectText(/请选择已签名/);
    const bad = Buffer.from(signed);
    bad.writeUInt32LE(production.length + 1, 1);
    await writeFile(corruptFile, bad);
    await choose(corruptFile);
    await expectText(/签名包格式或长度错误/);
    bad.writeUInt32LE(production.length, 1);
    bad[5] ^= 1;
    await writeFile(corruptFile, bad);
    await choose(corruptFile);
    await expectText(/摘要不符/);
    assert(await page(() => document.querySelector("#install").disabled));
    assert.equal(hub.otaCount, 0);
    await choose(signedFile);
    await enabled("#install");
    await shot("signed-ota");
    await click("#install");
    await expectText(/固件更新成功/);
    assert.equal(hub.otaCount, 1);
    assert.equal(await prepare({developer: true}), ".xhota,.bin");
    await choose(productionFile);
    await expectText(/安装未签名的/);
    await click("#install");
    await expectText(/固件更新成功/);
    assert.equal(hub.otaCount, 1);
    pass("package checks, board type, exact partition size, intact upload and opt-in unsigned firmware");
}

async function ota(mode) {
    await openFresh({ota: mode});
    await login();
    await management();
    await click("#firmware");
    await seen("#file");
    if (mode === "ok") await shot("firmware");
    assert.equal(await page(() => document.querySelector("#file").accept), ".bin");
    if (mode === "ok") {
        await choose(dummyFile);
        await enabled("#install");
        await choose(otherFile);
        await expectText(/请选择 xuanhui-hub-v/);
        assert(await page(() => document.querySelector("#install").disabled));
        assert.equal(hub.otaCount, 0);
        pass("wrong project rejected after replacing a valid image");
    }
    await choose(dummyFile);
    await enabled("#install");
    if (mode === "ok") await shot("firmware-selected");
    await click("#install");
    await until(() => hub.otaCount === 1, "mock OTA binary uploaded");
    const result = {ok: /固件更新成功/, rollback: /回退|回滚/, error: /模拟 OTA 写入失败/,
        project: /项目或型号不匹配/, model: /项目或型号不匹配/, version: /镜像与本次目标不符/};
    await expectText(result[mode]);
    await shot("ota-" + mode);
    assert(!await page(() => sessionStorage.getItem("xh-update")));
    pass("simulated firmware upload " + mode);
}

async function scenario(name, fn) {
    try {
        await fn();
    } catch (e) {
        fail(name, e.stack);
        try {
            await shot("failure-" + name);
            console.error("On screen:", (await pageText()).slice(0, 550));
        } catch (captureError) {
            console.error("Unable to capture failed screen:", captureError.message);
        }
    }
}

try {
    console.log("SIMULATED HUB. Screenshots and report:", out);
    await launch();
    for (view of views) {
        if (flags.has("--pairing-only")) {
            await scenario("Bluetooth management", bluetoothManagement);
            await scenario("Bluetooth", bluetooth);
            await scenario("setup", setup);
            continue;
        }
        await scenario("Chinese console", consoleLanguage);
        await scenario("Bluetooth management", bluetoothManagement);
        await scenario("Bluetooth", bluetooth);
        await scenario("access", access);
        await scenario("brightness range", brightnessRange);
        await scenario("switch", switchControl);
        await scenario("controls", controls);
        await scenario("sub-percent limit", subPercentLimit);
        await scenario("unset", unsetPower);
        await scenario("settings", settings);
        await scenario("setup", setup);
        if (!flags.has("--skip-ota")) {
            await scenario("signed-ota", signedOTA);
            for (const mode of view.mobile ? ["ok", "error", "rollback", "model"] : ["ok", "version", "project"]) {
                await scenario("ota-" + mode, () => ota(mode));
            }
        }
    }
    assert.deepEqual([...report.assets].sort(), [...assets.keys()].sort());
    pass("offline assets", {files: report.assets});
} catch (e) {
    fail("runner", e.stack);
} finally {
    browser?.close();
    chrome?.kill();
    server.closeAllConnections();
    server.close();
    await delay(350);
    await rm(profile, {force: true, recursive: true, maxRetries: 3, retryDelay: 250});
    const path = join(out, "report.json");
    await writeFile(path, JSON.stringify(report, null, 2));
    console.log(report.passed.length, "passed,", report.failures.length, "failed,",
        Object.keys(report.shots).length, "mock screenshots.", path);
}
