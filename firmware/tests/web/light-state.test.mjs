import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import test from "node:test";
import vm from "node:vm";

const source = readFileSync(new URL("../../main/web/light-state.js", import.meta.url), "utf8");
const controls = readFileSync(new URL("../../main/web/light.js", import.meta.url), "utf8");
const output = {state: "running", period: 8192, sample_ms: 100};
const power = {
    local_start: false, web_start_ready: false, requested_mv: 15000, available_ma: 2000, sample_offer_mw: 30000,
    input_budget_mw: 27000, pwm_cap_counts: Math.floor(8192 * 26 / 35),
    sample_source_ready: true, pd_state: "ambiguous", reason: "lamp_input_limit"
};
const initial = {
    boot: "a", version: 1, on: true, brightness: 100, cct_k: 4000,
    fading: false, pending: false, output, power
};

// Deterministic clock and deferred responses. Exercise the exact browser script
// without adding any test or module hooks to the firmware.
function harness() {
    let now = 0, timer;
    const requests = [], views = [], failures = [];
    const context = {
        performance: {now: () => now},
        setTimeout(run, delay) {
            assert.equal(timer, undefined);
            timer = {run, at: now + delay};
            return timer;
        },
        clearTimeout(id) { if (id === timer) timer = undefined; }
    };
    vm.runInNewContext(source, context);
    const request = patch => new Promise((resolve, reject) => {
        requests.push({patch: structuredClone(patch), resolve, reject});
    });
    const client = context.createLightClient({
        read: () => request(null), write: request, changed: view => views.push(view),
        failed: error => failures.push(error)
    });
    const turn = () => new Promise(resolve => setImmediate(resolve));
    async function reply(fields = {}, index = 0) {
        requests.splice(index, 1)[0].resolve({...initial, ...fields});
        await turn();
    }
    async function fail(error) {
        requests.shift().reject(error);
        await turn();
    }
    async function advance(ms) {
        now += ms;
        if (timer && timer.at <= now) {
            const {run} = timer;
            timer = undefined;
            run();
            await turn();
        }
    }
    return {client, requests, views, failures, reply, fail, advance, last: () => views.at(-1)};
}

test("supply distinguishes estimated lamp brightness ceilings from measured output", () => {
    const context = {};
    vm.runInNewContext(source, context);
    const supply = (p = {}, o = {}) => structuredClone(context.describeSupply({
        power: {...power, ...p}, output: {...output, ...o}
    }));
    assert.equal(context.describeSupply(null).state, "loading");
    assert.deepEqual(supply(), {
        state: "limited", sample: true, localStart: false, limited: true, capPct: 84,
        volts: 15, amps: 2, offerW: 30, budgetW: 27
    });
    const low = (318 / 8192) ** (1 / 2.2);
    for (let pct = 1; pct <= 100; pct++) {
        const cap = Math.round(8192 * (low + (1 - low) * pct / 100) ** 2.2);
        const info = supply({reason: "sample_count_cap", pwm_cap_counts: cap});
        assert.equal(info.capPct, pct);
        assert.equal(info.state, pct === 100 ? "normal" : "limited");
        assert.equal(info.limited, false);
    }
    const weak = supply({
        reason: "sample_source_required", requested_mv: 9000, available_ma: 3000,
        sample_offer_mw: 27000, pwm_cap_counts: 0, input_budget_mw: null, sample_source_ready: false
    });
    assert.equal(weak.state, "weak");
    assert.equal(weak.budgetW, null);
    assert.equal(weak.capPct, null);
    assert.equal(supply({reason: "lamp_input_unset"}).state, "unset");
    assert.equal(supply({reason: "sample_source_required", pd_state: "requesting"}).state, "waiting");
    assert.equal(supply({reason: "off", sample_source_ready: false}).state, "waiting");
    assert.equal(supply({reason: "sample_stabilizing"}, {state:"boost_start"}).state, "limited");
    assert.equal(supply({reason: "sample_stabilizing", sample_source_ready:false}, {state:"boost_start"}).state, "waiting");
    assert.equal(supply({reason: "board_fault"}).state, "fault");
    assert.equal(supply({}, {state: "en_lost"}).state, "fault");
    assert.equal(supply({reason: "stale"}).state, "unavailable");
    assert.equal(supply({}, {state: "unavailable"}).state, "unavailable");
    const generic = context.describeSupply({output, power:{reason:"power_limit", advertised_mw:60000}});
    assert.equal(generic.limited, true);
    assert.equal(generic.capPct, null);
    assert.equal(generic.offerW, 60);
    assert.equal(supply({local_start: false, reason: "uncalibrated"}).state, "unavailable");
});

test("brightness range follows device settings without changing the estimated supply ceiling", () => {
    const context = {};
    vm.runInNewContext(source, context);
    const range = (min_pct, max_pct) => structuredClone(context.brightnessBounds({min_pct, max_pct}));
    for (const invalid of [[undefined,undefined],[10,undefined],[0,100],[1,101],[3,3],[80,15],[5.5,50]]) {
        assert.deepEqual(range(...invalid), {min:1, max:100});
    }
    assert.deepEqual(range(15,80), {min:15, max:80});
    const supply = (min_pct, max_pct) => context.describeSupply({
        output, power:{...power, reason:"off", min_pct, max_pct}
    });
    assert.equal(supply(15,80).capPct, 84);
    assert.equal(supply(15,80).state, "normal");
    assert.equal(supply(95,100).capPct, 84);
    assert.equal(supply(95,100).state, "limited");
});

function lightUI() {
    const ui = {
        document: {addEventListener() {}}, tr: zh => zh,
        notice: (_, title, detail) => title + detail,
        heading: (title, _, action) => title + action, btn: (_, label) => label, icon: () => ""
    };
    vm.runInNewContext(source + "\n" + controls, ui);
    return ui;
}

test("light controls and power messages follow the language without changing readings", () => {
    const ui = lightUI();
    assert.match(ui.lightControls(), /玄晖.*设备管理.*aria-label="亮度".*暖光.*自然光.*冷光/s);
    ui.tr = (_, en) => en;
    const markup = ui.lightControls();
    assert.match(markup, /XuanHui.*Settings.*aria-label="Brightness".*aria-label="Light".*Color temperature.*Warm.*Neutral.*Cool/s);
    assert.doesNotMatch(markup, /Hub|\p{Script=Han}/u);
    const view = {...initial, power:{...power, protocol:"pd"}};
    const info = ui.describeSupply(view);
    const supply = ui.supplyText(view, info);
    assert.equal(supply.protocol, "USB PD");
    assert.equal(supply.request, "PD Request 15 V · 2 A");
    assert.match(supply.note, /about 84%.*100%/);
    assert.match(ui.supplyText({...view, on:false}, {...info, capPct:0}).note, /below 1%/);
    for (const state of ["normal","limited","weak","unset","waiting","fault","unavailable","offline","loading"]) {
        const copy = ui.supplyText(view, {...info, state});
        assert.doesNotMatch(copy.name + copy.note, /undefined|\p{Script=Han}/u);
    }
    ui.tr = zh => zh;
    assert.match(ui.lightControls(), /玄晖.*暖光/s);
    assert.match(ui.supplyText(view, info).note, /预计亮度约 84%.*100% 设定/);
});

test("a lower target stops claiming clipping before the old PWM frame catches up", async () => {
    const ui = lightUI();
    const {client, reply, last} = harness();
    const copy = (view = last()) => ui.supplyText(view, ui.describeSupply(view));
    client.start();
    await reply();
    assert.match(copy().note, /预计亮度约 84%.*100% 设定/);
    client.edit({brightness: 92});
    client.edit({brightness: 60}, true);
    const withinBudget = () => {
        assert.equal(last().brightness, 60);
        assert.equal(copy().name, "供电受限");
        assert.match(copy().note, /亮度上限约 84%/);
        assert.doesNotMatch(copy().note, /预计亮度|自动调亮/);
    };
    withinBudget();
    await reply({version: 2, brightness: 92});
    withinBudget();
    await reply({version: 3, brightness: 60, pending: true});
    withinBudget();
    client.refresh();
    await reply({version: 3, brightness: 60, fading: true});
    withinBudget();
    client.refresh();
    await reply({version: 3, brightness: 60, power: {...power, reason: "sample_count_cap"}});
    withinBudget();
    client.edit({brightness: 95}, true);
    assert.match(copy().note, /预计亮度约 84%.*95% 设定/);
    client.stop();

    // 6085 counts round to 84%, but a target of 84% needs 6130 counts.
    assert.equal(copy({...initial, brightness: 84}).name, "已限亮");
    assert.equal(copy({...initial, power: {reason: "power_limit"}}).name, "已限亮");
    assert.equal(copy({...initial, brightness: 60, output: {...output, state: "en_lost"}}).name, "输出异常");
});

const ready = {...power, reason: "off", web_start_ready: true};
test("switch uses the reported target, blocks unsafe starts, still cancels a suspended target", async () => {
    const {client, last, requests, reply} = harness();
    client.start();
    for (const change of [{web_start_ready:false}, {local_start:true}, {sample_source_ready:false},
            {reason:"sample_source_required"}, {reason:"lamp_input_unset"}, {pd_state:"requesting"}]) {
        await reply({on:false, power:{...ready, ...change}});
        client.edit({on:true}, true);
        assert.equal(requests.length, 0);
        client.refresh();
    }
    await reply({on:false, power:ready});
    client.edit({on:true}, true);
    assert.deepEqual(requests[0].patch, {on:true});
    assert.equal(last().on, false);
    assert.equal(last().switchPending, true);
    await reply({version:2, on:true, power:{...power, reason:"sample_stabilizing"}});
    assert.equal(last().on, true);
    assert.equal(last().switchPending, false);
    client.edit({on:false}, true);
    assert.deepEqual(requests[0].patch, {on:false});
    await reply({version:3, on:false, power:ready});
    assert.equal(last().on, false);
});

test("a poll can invalidate an unsent start and a rejected start is never replayed", async () => {
    for (const change of [{version:3}, {boot:"b"}, {power:{...ready, web_start_ready:false}}]) {
        const {client, last, requests, reply} = harness();
        client.start();
        await reply({on:false, power:ready});
        client.refresh();
        client.edit({on:true}, true);
        await reply({on:false, power:ready, ...change});
        assert(!requests.some(r => r.patch));
        assert.equal(last().switchPending, false);
        assert.equal(last().on, false);
    }
    const {client, last, requests, reply, fail, advance} = harness();
    client.start();
    await reply({on:false, power:ready});
    client.edit({on:true}, true);
    await fail({status:409});
    assert.equal(last().on, false);
    await advance(0);
    assert.equal(requests[0].patch, null);
    await reply({on:false, power:ready});
    assert(!last().on && !last().switchPending);
    assert.equal(requests.length, 0);
});

test("drag coalesces per field and release flushes after the previous write", async () => {
    const {client, requests, last, reply, advance} = harness();
    client.start();
    client.start();
    assert.equal(requests.length, 1);
    await reply();
    for (let b = 20; b <= 90; b++) client.edit({brightness: b});
    client.edit({cct_k: 3000});
    assert.equal(requests.length, 1);
    assert.deepEqual(requests[0].patch, {brightness: 20});
    await reply({version: 2, brightness: 20, on: false});
    assert.equal(last().brightness, 90);
    assert.equal(last().cct_k, 3000);
    assert.equal(last().on, false);
    assert.equal(last().output, output);
    await advance(119);
    assert.equal(requests.length, 0);
    await advance(1);
    assert.deepEqual(requests[0].patch, {brightness: 90, cct_k: 3000});
    client.edit({brightness: 92}, true);
    assert.equal(requests.length, 1);
    await reply({version: 3, brightness: 90, cct_k: 3000});
    assert.equal(last().brightness, 92);
    assert.deepEqual(requests[0].patch, {brightness: 92});
    await reply({version: 4, brightness: 92, cct_k: 3000, pending: true});
    await advance(240);
    assert.equal(requests[0].patch, null);
    await reply({version: 5, brightness: 57, on: false});
    assert.equal(last().brightness, 57);
    assert.equal(last().on, false);
    client.stop();
});

test("stale target, older feedback, reboot and late responses cannot undo new targets", async () => {
    const {client, requests, last, reply} = harness();
    client.start();
    await reply({version: 4, brightness: 80});
    client.refresh();
    await reply({version: 3});
    assert.equal(last().brightness, 80);
    client.refresh();
    await reply({version: 4, output: {...output, sample_ms: 40}});
    assert.equal(last().output.sample_ms, 100);
    client.refresh();
    client.edit({cct_k: 5000}, true);
    await reply({boot: "b", on: false});
    assert.equal(last().cct_k, 4000);
    assert.equal(requests[0].patch, null);
    client.stop();
    client.start();
    await reply({boot: "c", on: false}, 1);
    await reply({boot: "b"});
    assert.equal(last().boot, "c");
    assert.equal(last().on, false);
    client.stop();
});

test("drain bypasses the throttle and releases waiters if interrupted", async () => {
    const {client, requests, reply} = harness();
    client.start();
    await reply();
    client.edit({brightness: 80});
    await reply({version: 2, brightness: 80});
    client.edit({brightness: 75});
    assert.equal(requests.length, 0);
    const ready = client.drain();
    assert.deepEqual(requests[0].patch, {brightness: 75});
    await reply({version: 3, brightness: 75});
    assert.equal(await ready, true);
    client.edit({on: false}, true);
    const cancelled = client.drain();
    client.stop();
    assert.equal(await cancelled, false);
});

test("leaving flushes edits queued behind a poll, but does not wait on idle polling", async () => {
    const {client, requests, reply, advance} = harness();
    client.start();
    await reply();
    await advance(1000);
    assert.equal(await client.drain(), true);
    client.edit({brightness: 42});
    let done = false;
    const draining = client.drain().then(ok => { done = ok; });
    await reply({version: 2, on: false});
    assert.equal(done, false);
    assert.deepEqual(requests[0].patch, {brightness: 42});
    client.edit({cct_k: 4200});
    await reply({version: 3, brightness: 42});
    assert.equal(done, false);
    assert.deepEqual(requests[0].patch, {cct_k: 4200});
    await reply({version: 4, brightness: 42, cct_k: 4200});
    await draining;
    assert.equal(done, true);
    client.stop();
    await advance(3000);
    assert.equal(requests.length, 0);
});

test("timeout and 409 reconcile by reading, disconnect retries, 401 stops", async () => {
    const {client, requests, failures, last, reply, fail, advance} = harness();
    client.start();
    await reply();
    client.edit({brightness: 77}, true);
    client.edit({brightness: 99}, true);
    const draining = client.drain();
    await fail(new Error("timeout"));
    assert.equal(await draining, false);
    await advance(0);
    assert.equal(requests[0].patch, null);
    client.edit({brightness: 97}, true);
    await reply({version: 2, brightness: 77});
    assert.equal(last().brightness, 77);
    assert.equal(requests.length, 0);
    client.edit({on: false}, true);
    await fail({status: 409});
    await advance(0);
    assert.equal(requests[0].patch, null);
    await reply({version: 3, on: false});
    assert.equal(last().on, false);
    client.refresh();
    await fail(new Error("offline"));
    await advance(2000);
    assert.equal(requests[0].patch, null);
    await fail({status: 401});
    await advance(10000);
    assert.equal(failures.length, 4);
    assert.equal(requests.length, 0);
});
