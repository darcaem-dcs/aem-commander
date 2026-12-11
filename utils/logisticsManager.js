// Single owner of the supply ledger of the theatre (both coalitions).
//
// Phase 1: one generic "supplies" value per airbase.
//   - nodes are created lazily for every airbase that holds reserve units (no clutter from unused bases)
//   - stock drains slowly with time (scaled by how many reserve units the base holds) and with every sortie
//     (AI orders and player take-offs)
//   - a base below `lowPct` asks for resupply; below `criticalPct` it can only launch essential tasks
//   - a small regeneration below `floorPct` keeps a base from being dead forever (soft degradation, no death spiral)
//   - a delivery event restores a fixed amount of supplies
//
// Everything is tuned to be an "extra": slow drain, cheap sorties, soft effects. Change DEFAULTS or pass options.
//
// Hooks: { ui(msg, type), aiLog(side, text), save(ledger) }
//   ledger = { red: { "<airbase>": stock }, blue: { ... } }

const DEFAULTS = {
    enabled: true,
    capacity: 100,
    startPct: 80,                 // initial stock, % of capacity (used when there is no saved value)
    lowPct: 30,                   // below: the base requests resupply
    criticalPct: 10,              // below: only essential tasks can launch from the base
    floorPct: 15,                 // regeneration stops here (so "critical" is transient, "low" is not)
    drainPctPerMin: 0.1,          // % of capacity per minute for a base with size factor 1
    regenPctPerMin: 0.3,          // % of capacity per minute, only below floorPct
    maxTickMs: 120000,            // a tick never accounts for more than this (pauses, sleeping PC...)
    sortieCostPct: {              // % of capacity per AI flight launched from the base
        default: 1.5, INTERCEPT: 1.5, CAP: 1.5, ESCORT: 1.5, CAS: 2, SEAD: 2.5, STRIKE: 3,
        ASSAULT: 2, FIRE_SUPPORT: 1, CSAR: 1, TRANSPORT_TROOPS: 1, TRANSPORT_LOGISTICS: 1
    },
    playerSortieCostPct: 1.5,
    deliveryPct: 40,              // % of capacity restored by one delivery
    pendingMs: 25 * 60000,        // a resupply order is assumed "on its way" for this long
    graceMs: 8 * 60000,           // a base must be low for this long before the commander sends an AI transport (the player gets the first chance on the board)
    saveEveryMs: 60000
};

const ESSENTIAL_TASKS = new Set(['INTERCEPT', 'CSAR', 'TRANSPORT_LOGISTICS', 'RTB']);

const clamp = (v, lo, hi) => Math.max(lo, Math.min(hi, v));
const r1 = n => Math.round(n * 10) / 10;
const key = (side, name) => `${side}|${name}`;

class LogisticsManager {
    constructor(hooks = {}, options = {}) {
        this.h = { ui: () => {}, aiLog: () => {}, save: () => {}, ...hooks };
        this.cfg = { ...DEFAULTS, ...options, sortieCostPct: { ...DEFAULTS.sortieCostPct, ...(options.sortieCostPct || {}) } };
        this._views = {};
        this.reset();
    }

    reset() {
        this.nodes = new Map();        // "side|airbase" -> node
        this.saved = {};               // persisted ledger, applied when a node is created
        this.baseInfo = new Map();     // airbase name -> { lat, lon, coalition } (from the DCS airbase export)
        this.lastTick = null;
        this.lastSave = 0;
        this.dirty = false;
    }

    get enabled() { return !!this.cfg.enabled; }

    // ---- ingestion -------------------------------------------------------

    /** AIRBASES message: [{ name, lat, lon, coalition }]. Only used to know the real position of a base. */
    ingestAirbases(list) {
        (Array.isArray(list) ? list : []).forEach(b => {
            if (b && b.name && Number.isFinite(Number(b.lat)) && Number.isFinite(Number(b.lon))) {
                this.baseInfo.set(b.name, { lat: Number(b.lat), lon: Number(b.lon), coalition: b.coalition });
            }
        });
        this.nodes.forEach(n => this._locate(n));
    }

    /** Persisted ledger { side: { airbase: stock } }. Nodes that already exist are updated, the rest on creation. */
    loadSaved(ledger) {
        this.saved = (ledger && typeof ledger === 'object') ? ledger : {};
        this.nodes.forEach(n => {
            const s = this.saved[n.side] && this.saved[n.side][n.name];
            if (Number.isFinite(Number(s))) n.stock = clamp(Number(s), 0, n.capacity);
        });
    }

    _locate(n) {
        const info = this.baseInfo.get(n.name);
        if (info) { n.lat = info.lat; n.lon = info.lon; }
    }

    ensureNode(side, name, lat = null, lon = null) {
        if (!name || (side !== 'red' && side !== 'blue')) return null;
        let n = this.nodes.get(key(side, name));
        if (!n) {
            const cap = this.cfg.capacity;
            const saved = this.saved[side] && this.saved[side][name];
            n = {
                side, name, capacity: cap, units: 0,
                stock: Number.isFinite(Number(saved)) ? clamp(Number(saved), 0, cap) : cap * this.cfg.startPct / 100,
                lat: Number.isFinite(lat) ? lat : null, lon: Number.isFinite(lon) ? lon : null,
                level: 'ok', lowSince: null, pending: null
            };
            n.level = this._levelOf(n);
            this.nodes.set(key(side, name), n);
            this._locate(n);
            this.dirty = true;
        } else if ((n.lat === null || n.lon === null) && Number.isFinite(lat) && Number.isFinite(lon)) {
            n.lat = lat; n.lon = lon;
            this._locate(n);
        }
        return n;
    }

    /** Once per commander cycle: creates the nodes of the bases that hold reserves and refreshes their size. */
    sync(side, forces) {
        if (!this.enabled || !forces || !forces.availableUnits) return;
        const perBase = new Map();
        forces.availableUnits.forEach(u => {
            if (!u.airbase) return;
            const e = perBase.get(u.airbase) || { n: 0, lat: u.lat, lon: u.lon };
            e.n++;
            perBase.set(u.airbase, e);
        });
        perBase.forEach((e, name) => {
            const n = this.ensureNode(side, name, e.lat, e.lon);
            if (n) n.units = e.n;
        });
    }

    // ---- levels ----------------------------------------------------------

    _pct(n) { return (n.stock / n.capacity) * 100; }

    _levelOf(n) {
        const p = this._pct(n);
        if (p < this.cfg.criticalPct) return 'critical';
        if (p < this.cfg.lowPct) return 'low';
        return 'ok';
    }

    _refreshLevel(n, now) {
        const before = n.level;
        n.level = this._levelOf(n);
        if (n.level === 'ok') n.lowSince = null;
        else if (n.lowSince === null) n.lowSince = now;
        if (n.level === before) return;

        const pct = Math.round(this._pct(n));
        const worse = (n.level === 'critical') || (n.level === 'low' && before === 'ok');
        if (n.level === 'critical') {
            const m = `CRITICAL supplies at ${n.name} (${pct}%): only INTERCEPT, CSAR and TRANSPORT_LOGISTICS can launch from there until it is resupplied.`;
            this.h.aiLog(n.side, m);
            this.h.ui(`Supplies at ${n.name} are critical (${pct}%).`, 'error');
        } else if (worse) {
            this.h.aiLog(n.side, `Supplies at ${n.name} are low (${pct}%). A resupply transport is needed.`);
            this.h.ui(`Supplies at ${n.name} are low (${pct}%).`, 'info');
        } else if (n.level === 'ok') {
            this.h.aiLog(n.side, `Supplies at ${n.name} are back to normal (${pct}%).`);
        }
    }

    // ---- time ------------------------------------------------------------

    /** Call every few seconds while DCS is connected. Drains and regenerates; persists at most every saveEveryMs. */
    tick(now = Date.now()) {
        if (!this.enabled) return;
        const last = this.lastTick;
        this.lastTick = now;
        if (last === null) return;
        const dtMin = Math.min(Math.max(now - last, 0), this.cfg.maxTickMs) / 60000;
        if (dtMin <= 0) return;

        const c = this.cfg;
        this.nodes.forEach(n => {
            const size = clamp(0.5 + n.units * 0.1, 0.5, 2);
            const drain = (n.capacity * c.drainPctPerMin / 100) * size * dtMin;
            const regen = (n.capacity * c.regenPctPerMin / 100) * dtMin;
            const floor = n.capacity * c.floorPct / 100;
            let s = n.stock - drain;
            // below the floor the trickle wins over the drain, but never lifts a base above the floor
            if (s < floor) s = Math.min(floor, s + regen);
            n.stock = clamp(s, 0, n.capacity);
            this._refreshLevel(n, now);
            // a pending AI resupply expires; one tied to a board mission lives as long as the mission
            if (n.pending && !n.pending.mission && now - n.pending.at > c.pendingMs) n.pending = null;
            if (n.boost && n.boost.until <= now) n.boost = null;
        });
        this.dirty = true;
        this._maybeSave(now);
    }

    _maybeSave(now, force = false) {
        if (!this.dirty) return;
        if (!force && now - this.lastSave < this.cfg.saveEveryMs) return;
        this.lastSave = now;
        this.dirty = false;
        this.h.save(this.ledger());
    }

    ledger() {
        const out = { red: {}, blue: {} };
        this.nodes.forEach(n => { out[n.side][n.name] = r1(n.stock); });
        return out;
    }

    // ---- consumption / delivery -------------------------------------------

    _boosted(n, now = Date.now()) { return !!(n.boost && n.boost.until > now); }
    isBoosted(n, now = Date.now()) { return this._boosted(n, now); }

    _spend(n, pct, now) {
        if (this._boosted(n, now)) pct *= n.boost.factor;        // rested crews: cheaper sorties
        n.stock = clamp(n.stock - n.capacity * pct / 100, 0, n.capacity);
        this._refreshLevel(n, now);
        this.dirty = true;
    }

    chargeSortie(side, airbase, task, now = Date.now()) {
        if (!this.enabled || !airbase) return false;
        const n = this.nodes.get(key(side, airbase)) || this.ensureNode(side, airbase);
        if (!n) return false;
        const cost = this.cfg.sortieCostPct[String(task || '').toUpperCase()] ?? this.cfg.sortieCostPct.default;
        this._spend(n, cost, now);
        this._maybeSave(now);
        return true;
    }

    chargePlayerSortie(side, airbase, now = Date.now()) {
        if (!this.enabled || !airbase) return false;
        const n = this.nodes.get(key(side, airbase)) || this.ensureNode(side, airbase);
        if (!n) return false;
        this._spend(n, this.cfg.playerSortieCostPct, now);
        this._maybeSave(now);
        return true;
    }

    /** Orders just sent to DCS: charges the sorties of the new flights and marks resupplies as on their way. */
    noteOrders(side, actions, now = Date.now()) {
        if (!this.enabled) return;
        (actions || []).forEach(a => {
            if (!a || a.action_type !== 'new') return;
            if (a.airbase) this.chargeSortie(side, a.airbase, a.task, now);
            if (a.supply_for) {
                const n = this.nodes.get(key(side, a.supply_for));
                if (n) n.pending = { at: now, units: a.unit_names || [] };
            }
        });
    }

    /** A transport reached the base. amountPct defaults to deliveryPct. */
    deliver(side, airbase, amountPct = this.cfg.deliveryPct, now = Date.now()) {
        const n = this.nodes.get(key(side, airbase));
        if (!n) return false;
        const before = Math.round(this._pct(n));
        n.stock = clamp(n.stock + n.capacity * amountPct / 100, 0, n.capacity);
        n.pending = null;
        this._refreshLevel(n, now);
        this.dirty = true;
        const after = Math.round(this._pct(n));
        this.h.aiLog(side, `A supply transport reached ${airbase}: supplies ${before}% -> ${after}%.`);
        this.h.ui(`Supplies delivered to ${airbase} (${before}% -> ${after}%).`, 'success');
        this._maybeSave(now, true);
        return true;
    }

    /** Supplies given for a reason other than a supply transport (funding, hospital...). Returns false if the base is unknown. */
    grant(side, airbase, pct, why, now = Date.now()) {
        const n = this.nodes.get(key(side, airbase));
        if (!n || !(pct > 0)) return false;
        const before = Math.round(this._pct(n));
        n.stock = clamp(n.stock + n.capacity * pct / 100, 0, n.capacity);
        this._refreshLevel(n, now);
        this.dirty = true;
        const after = Math.round(this._pct(n));
        this.h.aiLog(side, `Supplies at ${airbase} +${pct}% (${why}): ${before}% -> ${after}%.`);
        this.h.ui(`Supplies at ${airbase} +${pct}% (${why}): ${before}% -> ${after}%.`, 'success');
        this._maybeSave(now, true);
        return true;
    }

    /** Same for every base of the coalition (one log line). */
    grantAll(side, pct, why, now = Date.now()) {
        if (!(pct > 0)) return 0;
        let count = 0;
        this.nodes.forEach(n => {
            if (n.side !== side) return;
            n.stock = clamp(n.stock + n.capacity * pct / 100, 0, n.capacity);
            this._refreshLevel(n, now);
            count++;
        });
        if (count) {
            this.dirty = true;
            this.h.aiLog(side, `All our bases received +${pct}% supplies (${why}).`);
            this.h.ui(`All bases +${pct}% supplies (${why}).`, 'success');
            this._maybeSave(now, true);
        }
        return count;
    }

    /** Rested crews: the sortie cost of the base is multiplied by `factor` for `ms`. */
    boost(side, airbase, factor, ms, now = Date.now()) {
        const n = this.nodes.get(key(side, airbase));
        if (!n) return false;
        n.boost = { factor, until: now + ms };
        this.h.aiLog(side, `Crews at ${airbase} are rested: sorties from there are cheaper for a while.`);
        this.h.ui(`Crews at ${airbase} rested: cheaper sorties for ${Math.round(ms / 60000)} min.`, 'success');
        return true;
    }

    /** Marks a base as "resupply on its way" for a player mission (lives until the mission ends). */
    setPending(side, airbase, info) {
        const n = this.nodes.get(key(side, airbase));
        if (n) n.pending = { ...info };
    }

    clearPendingMission(side, airbase, missionId) {
        const n = this.nodes.get(key(side, airbase));
        if (n && n.pending && n.pending.mission === missionId) n.pending = null;
    }

    /** A resupply flight was lost: free the base so the commander can try again. */
    clearPending(side, airbase) {
        const n = this.nodes.get(key(side, airbase));
        if (n) n.pending = null;
    }

    // ---- queries ----------------------------------------------------------

    node(side, name) { return this.nodes.get(key(side, name)) || null; }

    /** Live node objects of a side (read only for callers). */
    list(side) { return [...this.nodes.values()].filter(n => n.side === side); }

    pctOf(n) { return this._pct(n); }

    /** Bases of a side that need a resupply and have none on its way, most urgent first. */
    requests(side, now = Date.now()) {
        return [...this.nodes.values()]
            .filter(n => n.side === side && n.level !== 'ok' && !n.pending &&
                n.lat !== null && n.lon !== null && now - (n.lowSince ?? now) >= this.cfg.graceMs)
            .sort((a, b) => this._pct(a) - this._pct(b))
            .map(n => ({ name: n.name, level: n.level, pct: Math.round(this._pct(n)), lat: n.lat, lon: n.lon }));
    }

    /** Sorted "base:level" list of the bases below normal, regardless of pending resupplies (stable signature for the gate). */
    needs(side) {
        return [...this.nodes.values()].filter(n => n.side === side && n.level !== 'ok')
            .map(n => `${n.name}:${n.level}`).sort();
    }

    canLaunch(side, airbase, task) {
        if (!this.enabled || !airbase) return { ok: true };
        const n = this.nodes.get(key(side, airbase));
        if (!n || n.level !== 'critical') return { ok: true };
        if (ESSENTIAL_TASKS.has(String(task || '').toUpperCase())) return { ok: true };
        return { ok: false, reason: `supplies at ${airbase} are critical (${Math.round(this._pct(n))}%): only INTERCEPT, CSAR and TRANSPORT_LOGISTICS can launch from there` };
    }

    /** For the map / UI. Every node of the side, any level. */
    snapshot(side, now = Date.now()) {
        return [...this.nodes.values()].filter(n => n.side === side).map(n => ({
            name: n.name, lat: n.lat, lon: n.lon, level: n.level,
            stock: r1(n.stock), capacity: n.capacity, pct: Math.round(this._pct(n)), units: n.units,
            pending: !!n.pending, boosted: this._boosted(n, now)
        }));
    }

    /** Compact block for the LLM brief. null when there is nothing to say (saves tokens). */
    brief(side, forces, now = Date.now()) {
        const mine = [...this.nodes.values()].filter(n => n.side === side && (n.level !== 'ok' || n.pending));
        if (!mine.length) return null;
        const requests = this.requests(side, now).slice(0, 3).map(r => {
            const entry = { base: r.name, level: r.level, pct: r.pct };
            const s = forces && forces.findClosestCapableGroup ? forces.findClosestCapableGroup('TRANSPORT_LOGISTICS', r.lat, r.lon) : null;
            if (s && s.found) entry.supplier = { type: s.unit_type, airbase: s.airbase, km: s.distance_km, ids: s.available_unit_ids.slice(0, 4) };
            return entry;
        });
        return {
            requests,
            on_the_way: mine.filter(n => n.pending).map(n => n.name),
            low_bases: mine.filter(n => !n.pending).map(n => `${n.name}|${Math.round(this._pct(n))}%|${n.level}`).slice(0, 8)
        };
    }

    /** Side-bound facade handed to the commander (engine, validator, brief builder, rule commander). */
    forSide(side) {
        return this._views[side] || (this._views[side] = {
            side,
            node: name => this.node(side, name),
            requests: now => this.requests(side, now),
            needs: () => this.needs(side),
            canLaunch: (airbase, task) => this.canLaunch(side, airbase, task),
            brief: forces => this.brief(side, forces)
        });
    }
}

module.exports = LogisticsManager;
module.exports.DEFAULTS = DEFAULTS;
module.exports.ESSENTIAL_TASKS = ESSENTIAL_TASKS;