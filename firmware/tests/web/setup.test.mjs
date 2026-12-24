import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import test from "node:test";
import vm from "node:vm";

const source = readFileSync(new URL("../../main/web/xuanhui-hub.js", import.meta.url), "utf8");
const old = {boot: "xh-a", configured: true, connecting: false, ssid: "Home", ip: "192.0.2.10"};
const next = {...old, ssid: "home", ip: "192.0.2.11"};

// Exercise the real submit handler with immediate poll timers and no browser or network.
async function submit(statuses, {before = old, target = next.ssid, acknowledged = false} = {}) {
    const elements = new Map();
    function querySelector(key) {
        if (!elements.has(key)) elements.set(key, {
            querySelector, querySelectorAll: () => [], isConnected: true,
            replaceChildren() {}, append() {}, setAttribute() {}, value: ""
        });
        return elements.get(key);
    }
    const context = {
        before, tr: zh => zh, sessionStorage: {getItem: () => null},
        document: {querySelector, getElementById: id => querySelector("#" + id),
            createElement: querySelector},
        fetch: () => new Promise(() => {}), // Keep the automatic startup at loadIcons().
        setTimeout: run => run()
    };
    vm.runInNewContext(source, context);
    let posted, polls = 0;
    context.api = async (route, data) => {
        if (route === "scan") return [{ssid: target, locked: false}];
        if (route === "setup") {
            posted = data.ssid;
            if (!acknowledged) throw new TypeError("setup response lost");
            return {};
        }
        assert.equal(route, "status");
        const reply = statuses[Math.min(polls++, statuses.length - 1)];
        if (!reply) throw new TypeError("status unavailable");
        return reply;
    };
    await vm.runInNewContext("state = before; showSetup()", context);
    await querySelector("form").onsubmit({preventDefault() {}});
    assert.equal(posted, target);
    assert.ok(polls > 0);
    return querySelector("#card").innerHTML;
}

test("lost setup and an old address cannot confirm a different, case-sensitive SSID", async () => {
    const html = await submit([old]);
    assert.doesNotMatch(html, /Wi-Fi 配网成功|192\.0\.2\.10/);
    assert.match(html, /请确认设备连接/);
});

test("an unchanged SSID alone does not confirm a password change", async () => {
    const opts = {target: old.ssid};
    assert.match(await submit([old], opts), /请确认设备连接/);
    assert.match(await submit([old], {...opts, acknowledged: true}), /Wi-Fi 配网成功/);
    assert.match(await submit([{...old, connecting: true}, old], opts), /Wi-Fi 配网成功/);
});

test("a lost reply still permits a verified handoff or first setup", async () => {
    const html = await submit([old, null, {...old, connecting: true}, next]);
    assert.match(html, /Wi-Fi 配网成功/);
    assert.match(html, /http:\/\/192\.0\.2\.11/);
    const fresh = {...old, configured: false, ssid: "", ip: ""};
    assert.match(await submit([next], {before: fresh}), /Wi-Fi 配网成功/);
});

test("wrong network, changed boot, missing address and reported failure cannot pass", async () => {
    for (const status of [old, {...next, boot: "xh-b"}, {...next, ip: ""}]) {
        assert.match(await submit([status], {acknowledged: true}), /请确认设备连接/);
    }
    assert.match(await submit([{...next, error: "连接失败"}]), /未能完成配网/);
});

test("setup uses only a valid single or multi-device local address", async () => {
    for (const hostname of ["xuanhui-hub.local", "xuanhui-hub-1a2b.local"]) {
        const html = await submit([next], {before: {...old, hostname}});
        assert.ok(html.includes(`href="http://${hostname}"`));
    }
    const unsafe = await submit([next], {before: {...old, hostname: "untrusted.local"}});
    assert.ok(unsafe.includes('href="http://192.0.2.11"'));
    assert.ok(!unsafe.includes("xuanhui-hub.local"));
    assert.ok(!unsafe.includes("untrusted"));
});
