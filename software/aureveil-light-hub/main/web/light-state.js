// /api/light returns targets and output feedback separately. Overlay only edits
// the user has made, so polling can still show changes from the physical keys.
function createLightClient({read, write, changed, failed}) {
    let running = false, generation = 0, timer;
    let actual, sending, queued, busy, urgent, refreshDue, nextWrite;
    const drains = [];

    function finishDrains(ok) {
        for (const resolve of drains.splice(0)) resolve(ok);
    }
    // Navigation waits only for edits, including those queued behind a GET.
    // A failed write still reports via failed() and must not be retried here.
    async function drain() {
        if (!queued && !sending) return true;
        return new Promise(resolve => {
            drains.push(resolve);
            if (queued) {
                urgent = true;
                run();
            }
        });
    }
    function stop() {
        clearTimeout(timer);
        ++generation;
        running = busy = urgent = refreshDue = false;
        actual = sending = queued = null;
        nextWrite = 0;
        finishDrains(false);
    }
    function start() {
        if (running) return;
        stop();
        running = true;
        return run();
    }
    function refresh() {
        if (!running) return;
        refreshDue = true;
        return run();
    }
    function publish() {
        changed({...actual, ...sending, ...queued});
    }
    function edit(patch, final = false) {
        if (!actual) return;
        queued = {...queued, ...patch};
        urgent = urgent || final || drains.length > 0;
        publish();
        return run();
    }

    // Serialize reads and writes. While one request is in flight, keep just
    // the latest change per field. Releasing a slider bypasses the rate limit.
    async function run() {
        if (!running || busy) return;
        clearTimeout(timer);
        const delay = nextWrite - performance.now();
        if (queued && !urgent && delay > 0) {
            timer = setTimeout(run, delay);
            return;
        }
        const current = generation;
        busy = true;
        sending = queued;
        queued = null;
        urgent = false;
        if (sending) nextWrite = performance.now() + 120;
        else refreshDue = false;
        let result;
        try {
            result = await (sending ? write(sending) : read());
        } catch (error) {
            if (current !== generation) return;
            // A timed-out POST may have succeeded. Never replay it or leave
            // subsequent edits armed across a disconnect. Reconcile by GET.
            const retry = sending ? 0 : 2000;
            stop();
            if (error.status !== 401) {
                running = true;
                timer = setTimeout(run, retry);
            }
            failed(error);
            return;
        }
        if (current !== generation) return;
        busy = false;
        sending = null;
        const restarted = actual && actual.boot !== result.boot;
        if (restarted) {
            queued = null;
            urgent = false;
            refreshDue = true;
        }
        // Keys change the target version. Supply and output also change while
        // that version stays fixed, so compare the sample time on a tie.
        const stale = actual && !restarted && (result.version < actual.version ||
            (result.version === actual.version && result.output?.sample_ms < actual.output?.sample_ms));
        if (!stale) {
            actual = result;
            publish();
        }
        if (current !== generation || busy) return;
        if (!queued && drains.length) finishDrains(!restarted && !stale);
        if (queued || refreshDue) return run();
        timer = setTimeout(run, actual.pending || actual.fading ? 240 : 1000);
    }
    return {start, stop, edit, refresh, drain};
}

function describeSupply(view) {
    const p = view?.power, out = view?.output;
    const units = value => Number.isFinite(value) && value > 0 ? value / 1000 : null;
    const localStart = p?.local_start === true;
    const info = {
        state: "loading", localStart, limited: false, capPct: null,
        volts: units(p?.requested_mv), amps: units(p?.available_ma),
        offerW: units(localStart ? p?.sample_offer_mw : p?.advertised_mw),
        budgetW: units(p?.input_budget_mw)
    };
    if (!p || !out) return info;
    const reason = p.reason, pd = p.pd_state;
    if (["board_fault", "en_lost", "backoff"].includes(out.state) ||
        ["board_fault", "invalid"].includes(reason) || pd === "board_error") {
        info.state = "fault";
    } else if (out.state === "unavailable" || ["stale", "unavailable"].includes(reason) ||
               ["stale", "i2c_error", "write_error"].includes(pd)) {
        info.state = "unavailable";
    } else if (reason === "lamp_input_unset") {
        info.state = "unset";
    } else if (["starting", "settling", "requesting", "verifying"].includes(pd) ||
               ["stabilizing", "boost_start"].includes(out.state) || reason === "sample_stabilizing") {
        info.state = "waiting";
    } else if (["sample_source_required", "no_pd", "no_budget", "over_3a"].includes(reason) ||
               (localStart && (!p.pwm_cap_counts || !info.budgetW))) {
        info.state = "weak";
    } else if (localStart && !p.sample_source_ready) {
        info.state = "waiting";
    } else if (["uncalibrated", "no_voltage_floor"].includes(reason)) {
        info.state = "unavailable";
    } else {
        info.limited = ["lamp_input_limit", "power_limit", "phase_limit", "min_pulse"].includes(reason);
        const cap = p.pwm_cap_counts, period = out.period;
        // Invert light_mix for the SW2 sample only (sw2_sample.h, light.c).
        // A duty cap is neither linear brightness nor a light measurement.
        if (localStart && period > 318 && cap > 0 && cap <= period) {
            const low = (318 / period) ** (1 / 2.2);
            const level = ((cap / period) ** (1 / 2.2) - low) / (1 - low);
            info.capPct = Math.max(0, Math.round(100 * level));
        }
        info.state = info.limited || (info.capPct !== null && cap < period) ? "limited" : "normal";
    }
    return info;
}
