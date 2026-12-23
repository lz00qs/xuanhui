// Hardware test of the production polling client. Only the parent process
// (device.py) knows the binding and credentials and performs device I/O.
import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import {createInterface} from "node:readline";
import {setTimeout as delay} from "node:timers/promises";
import vm from "node:vm";

const code = readFileSync(new URL("../../main/web/light-state.js", import.meta.url), "utf8");
const lib = {performance, setTimeout, clearTimeout};
vm.runInNewContext(code, lib);
const lines = createInterface({input: process.stdin});
const replies = lines[Symbol.asyncIterator]();
let latest, failed, inFlight = false, writes = 0;
async function request(patch) {
    assert(!inFlight, "overlapping device requests");
    inFlight = true;
    try {
        if (patch) writes++;
        console.log(JSON.stringify(patch ?? null));
        const result = await replies.next();
        assert(!result.done, "device connection closed");
        const view = JSON.parse(result.value);
        latest = view;
        return view;
    } finally { inFlight = false; }
}

let shown;
const client = lib.createLightClient({
    read: () => request(), write: request, changed: view => { shown = view; },
    failed: e => { failed = e; }
});

async function waitFor(check, timeout = 9000) {
    const deadline = performance.now() + timeout;
    do {
        if (failed) throw failed;
        // An optimistic render alone is not proof of an applied change.
        if (latest && !inFlight && !latest.pending && !latest.fading &&
            latest.output.applied_version === latest.version && check(latest, shown)) {
            const {on, brightness, cct_k, output: o, power: p} = latest;
            assert.equal(o.source, "gpio_ledc");
            assert.equal(o.en, on);
            assert.equal(o.active, on);
            const sum = o.warm_count + o.cool_count;
            if (on) assert(sum > 0 && sum <= p.pwm_cap_counts);
            else assert.equal(sum, 0);
            const info = lib.describeSupply(shown);
            console.error("PASS", on ? "on" : "off", brightness + "%", cct_k + "K",
                o.warm_count + "/" + o.cool_count, p.reason, info.state, info.capPct);
            return info;
        }
        await delay(40);
    } while (performance.now() < deadline);
    throw Error("timeout waiting for the client and board to agree");
}

async function target(brightness, kelvin) {
    assert(await client.drain());
    await client.refresh();
    return waitFor((v, ui) => v.on && v.brightness === brightness && ui.brightness === brightness &&
        v.cct_k === kelvin && ui.cct_k === kelvin && v.output.state === "running");
}

async function testSwitch() {
    const ready = (v, ui) => !v.on && !ui.switchPending && v.power.web_start_ready && lib.canStart(ui);
    const info = await waitFor(ready);
    assert(info.sample && !info.localStart);
    client.edit({brightness: 15, cct_k: 4000}, true);
    assert(await client.drain());
    await waitFor((v, ui) => ready(v, ui) && v.brightness === 15 && v.cct_k === 4000);
    client.edit({on: true}, true);
    assert(!shown.on && shown.switchPending);
    await target(15, 4000);
    assert(shown.on && !shown.switchPending && !latest.power.web_start_ready);
    assert.equal(latest.output.warm_count + latest.output.cool_count, 784);
    client.edit({on: false}, true);
    assert(shown.on && shown.switchPending);
    assert(await client.drain());
    await waitFor((v, ui) => ready(v, ui) && !v.output.en && v.brightness === 15 && v.cct_k === 4000);
    assert.equal(writes, 3);
}

try {
    await client.start();
    if (failed) throw failed;
    const mode = process.argv[2];
    if (mode === "limited") {
        console.error("WAIT FOR WHEEL PRESS (180 s)");
        const limit = await waitFor((v, ui) => v.on && ui.on && v.output.state === "running" &&
            v.power.reason === "lamp_input_limit", 180000);
        assert(limit.limited && limit.capPct < latest.brightness);
        assert.equal(writes, 0);
        console.error("PASS wheel input via polling before any web edit");
    } else if (mode === "weak") {
        const info = await waitFor(v => !v.on);
        assert.equal(info.state, "weak");
        assert.equal(info.volts, 5);
        assert(info.sample && !info.localStart);
        assert.equal(lib.canStart(shown), false);
        assert.equal(latest.power.web_start_ready, false);
        assert.equal(latest.power.sample_source_ready, false);
        assert.equal(latest.power.pwm_cap_counts, 0);
        assert.equal(writes, 0);
    }
    if (mode === "switch") {
        await testSwitch();
    } else if (mode !== "weak") {
        assert(latest.on && latest.output.active);
        for (let b = 15; b <= 53; b++) client.edit({brightness: b});
        client.edit({cct_k: 3286}, true);
        const at53 = await target(53, 3286);
        assert(!at53.limited);
        assert(writes <= 2);
        console.error("PASS 40 edits,", writes, "serialized writes");
        for (const k of [2700, 4000, 5000]) {
            client.edit({cct_k: k}, true);
            await target(53, k);
            if (k === 2700) assert.equal(latest.output.cool_count, 0);
            if (k === 5000) assert.equal(latest.output.warm_count, 0);
        }
        if (mode === "limited") {
            client.edit({brightness: 100, cct_k: 4000}, true);
            assert((await target(100, 4000)).limited);
        }
        client.edit({on: false}, true);
        assert(await client.drain());
        await waitFor((v, ui) => !v.on && !ui.on && !v.output.en);
    }
} finally {
    client.stop();
    lines.close();
    process.stdin.destroy();
}
