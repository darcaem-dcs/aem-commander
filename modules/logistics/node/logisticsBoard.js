// Mission board of the logistics system: transport runs for the human pilot.
//
// Node owns the missions; the Lua side only shows them in the F10 menu and reports what the pilot does:
//   Node -> Lua : { action_type: 'logistics_board', side, missions: [open missions] }   (whenever the list changes)
//   Lua -> Node : logistics_accepted / logistics_loaded / logistics_delivered (with missionId) / logistics_ended
//
// Mission types (all use the same load -> fly -> unload flow):
//   CARGO      supplies to a base. Demand-driven (a low base asks for it) or routine. Reward: +supplies at the destination.
//   PERSONNEL  crews to a base. Reward: rested crews there (cheaper sorties for a while).
//   VIP        from the main base to another one. Reward: funding (+supplies everywhere) and lower tension.
//              Stake: losing the aircraft with the VIP on board raises tension.
//   MEDEVAC    casualties from a base to the main base. Short deadline. Reward: +supplies at the hospital and lower tension.
//
// Lifecycle: OPEN -> ACCEPTED -> LOADED -> DONE
//            OPEN -> EXPIRED | SUPERSEDED (an AI transport delivered first; cargo only)
//            ACCEPTED | LOADED -> FAILED (aborted / lost / timeout). Failing has no penalty, except losing a VIP.
//
// Origin / destination are chosen among the bases of the ledger (LogisticsManager). Supplies are abstract:
// nothing is deducted from the origin. Missions are runtime state: they are not persisted.
//
// Hooks: { logistics (LogisticsManager, required), send(side, missions), ui(msg, type), threat(side, delta, why), rng() }
//   threat: changes the "tension" of a coalition (eventThreatBonus in main.js). Negative = de-escalation.

const TYPES = {
    CARGO:     { title: 'Cargo',         weight: 50 },
    PERSONNEL: { title: 'Personnel',     weight: 20 },
    VIP:       { title: 'VIP transport', weight: 15 },
    MEDEVAC:   { title: 'Medevac',       weight: 15, openMs: 20 * 60000 }
};

const DEFAULTS = {
    enabled: true,
    sides: ['red', 'blue'],        // sides that get a board (singleplayer: set it to your coalition)
    maxActive: 2,                  // open + accepted + loaded missions per side
    demandExtra: 1,                // a cargo mission for a low base may exceed maxActive by this much
    firstDelayMs: 2 * 60000,       // first routine mission after the board starts
    cooldownMinMs: 10 * 60000,     // routine missions: random wait between two of them
    cooldownMaxMs: 25 * 60000,
    openMs: 30 * 60000,            // an unanswered mission disappears after this
    timeoutSlackMs: 5 * 60000,     // Node waits this much longer than Lua before declaring a silent mission failed
    minDistKm: 10,                 // origin and destination are never closer / farther than this
    maxDistKm: 400,
    routinePct: 25,                // % of capacity delivered by a routine cargo mission (demand missions use the ledger's deliveryPct)
    routineBelowPct: 95,           // routine cargo missions only go to bases below this level
    keepEndedMs: 5 * 60000,        // finished missions stay this long in the map
    types: Object.fromEntries(Object.entries(TYPES).map(([k, v]) => [k, v.weight])),   // routine weights (0 disables a type)
    rewards: {
        personnelFactor: 0.6,      // sortie cost multiplier at the destination...
        personnelMs: 60 * 60000,   // ...for this long
        vipSupplyPct: 10,          // +% supplies on every base of the coalition
        vipTension: 15,            // tension removed on delivery
        vipLossTension: 30,        // tension added if the aircraft is lost with the VIP on board
        medevacSupplyPct: 15,      // +% supplies at the hospital
        medevacTension: 10
    },
    
    // time the pilot has once a mission is accepted: depends on the distance and the urgency
    cruiseKmh: 185,                                               // assumed average speed
    calm:   { factor: 3, extraMin: 60, minMin: 120, maxMin: 240 },   // routine cargo, personnel
    urgent: { factor: 1.5, extraMin: 20, minMin: 25 },                 // VIP, medevac, supplies for a low base
};

const LIVE = new Set(['OPEN', 'ACCEPTED', 'LOADED']);

function distKm(a, b) {
    const R = 6371, rad = Math.PI / 180;
    const dLat = (b.lat - a.lat) * rad, dLon = (b.lon - a.lon) * rad;
    const h = Math.sin(dLat / 2) ** 2 + Math.cos(a.lat * rad) * Math.cos(b.lat * rad) * Math.sin(dLon / 2) ** 2;
    return 2 * R * Math.asin(Math.sqrt(h));
}

class LogisticsBoard {
    constructor(hooks = {}, options = {}) {
        this.h = { send: () => {}, ui: () => {}, threat: () => {}, rng: Math.random, ...hooks };
        this.L = hooks.logistics;
        this.cfg = {
            ...DEFAULTS, ...options,
            types: { ...DEFAULTS.types, ...(options.types || {}) },
            rewards: { ...DEFAULTS.rewards, ...(options.rewards || {}) },
            calm: { ...DEFAULTS.calm, ...(options.calm || {}) },
            urgent: { ...DEFAULTS.urgent, ...(options.urgent || {}) }
        };
        this.reset();
    }

    /** Settings injected in the mission (reported by Lua): which transports exist and the crate weight. */
    configure(o = {}) {
        this.allow = { troops: o.troops !== false, cargo: o.cargo !== false };
        const min = Number(o.minKg) > 0 ? Number(o.minKg) : 400;
        const max = Number(o.maxKg) > 0 ? Number(o.maxKg) : 1000;
        this.kg = { min: Math.min(min, max), max: Math.max(min, max) };
        for (const m of this.missions.values()) {
            if (m.state === 'OPEN' && !this._allowed(m.type)) this._close(m, 'EXPIRED', Date.now(), 'disabled');
        }
    }

    _allowed(type) { return type === 'CARGO' ? this.allow.cargo : this.allow.troops; }

    reset() {
        this.allow = { troops: true, cargo: true };
        this.kg = { min: 400, max: 1000 };
        this.missions = new Map();
        this.seq = 0;
        this.nextAt = {};          // side -> timestamp of the next routine mission
        this.sig = {};             // side -> signature of the last board sent to Lua
    }

    get enabled() { return !!this.cfg.enabled && !!this.L && this.L.enabled; }

    _live(side) {
        return [...this.missions.values()].filter(m => m.side === side && LIVE.has(m.state));
    }

    _close(m, state, now, reason = '') {
        m.state = state;
        m.endedAt = now;
        m.reason = reason;
        this.L.clearPendingMission(m.side, m.dest.name, m.id);
    }

    _rewardText(m) {
        const r = this.cfg.rewards;
        switch (m.type) {
            case 'CARGO': return `+${m.amountPct}% supplies`;
            case 'PERSONNEL': return 'rested crews';
            case 'VIP': return `+${r.vipSupplyPct}% funding, lower tension`;
            case 'MEDEVAC': return `+${r.medevacSupplyPct}% supplies, lower tension`;
            default: return '';
        }
    }

    // Minutes the pilot has after accepting: scales with the distance, tight for urgent missions
    _activeMs(type, dest, distKm) {
        const c = this.cfg;
        const urgent = type === 'VIP' || type === 'MEDEVAC' || (type === 'CARGO' && dest.level !== 'ok');
        const p = urgent ? c.urgent : c.calm;
        const travelMin = distKm / c.cruiseKmh * 60;
        let min = Math.max(p.minMin, travelMin * p.factor + p.extraMin);
        if (p.maxMin) min = Math.max(travelMin * 1.5, Math.min(min, p.maxMin));   // never shorter than 1.5x the flight
        return Math.round(min) * 60000;
    }

    // ---- periodic work ----------------------------------------------------

    /** Call every few seconds while DCS is connected (same loop as the ledger tick). */
    update(now = Date.now()) {
        if (!this.enabled) return;
        for (const side of this.cfg.sides) {
            if (this.L.list(side).length < 2) continue;
            if (this.nextAt[side] === undefined) this.nextAt[side] = now + this.cfg.firstDelayMs;
            this._expire(side, now);
            this._generate(side, now);
            this._push(side);
        }
    }

    _expire(side, now) {
        const c = this.cfg;
        for (const m of this.missions.values()) {
            if (m.side !== side) continue;
            if (m.state === 'OPEN' && now - m.createdAt > m.openMs) {
                this._close(m, 'EXPIRED', now, 'nobody took it');
            } else if ((m.state === 'ACCEPTED' || m.state === 'LOADED') && now - m.acceptedAt > m.activeMs + c.timeoutSlackMs) {
                this._close(m, 'FAILED', now, 'timeout');
                this.h.ui(`Logistics mission ${m.origin.name} -> ${m.dest.name} timed out.`, 'info');
            } else if (!LIVE.has(m.state) && now - (m.endedAt || now) > c.keepEndedMs) {
                this.missions.delete(m.id);
            }
        }
    }

    _generate(side, now) {
        const c = this.cfg;
        const live = this._live(side);
        const nodes = this.L.list(side).filter(n => n.lat !== null && n.lon !== null);
        if (nodes.length < 2) return;
        const cargoTaken = new Set(live.filter(m => m.type === 'CARGO').map(m => m.dest.name));
        const free = nodes.filter(n => !cargoTaken.has(n.name) && !n.pending);

        // 1. demand: low / critical bases, most urgent first (ignores the routine cooldown and may exceed maxActive a bit)
        if (live.length < c.maxActive + c.demandExtra) {
            const demand = free.filter(n => n.level !== 'ok').sort((a, b) => this.L.pctOf(a) - this.L.pctOf(b));
            if (this._allowed('CARGO') && demand.length && this._createCargo(side, demand[0], nodes, this.L.cfg.deliveryPct, now)) return;
        }

        // 2. routine: one at a time, random wait, random type
        if (live.length >= c.maxActive || now < this.nextAt[side]) return;
        this.nextAt[side] = now + c.cooldownMinMs + this.h.rng() * (c.cooldownMaxMs - c.cooldownMinMs);
        const liveTypes = new Set(live.map(m => m.type));
        for (const type of this._typeOrder()) {
            if (liveTypes.has(type)) continue;              // one live mission of each type per side: variety
            if (this._createRoutine(side, type, nodes, free, now)) return;
        }
    }

    // Weighted random permutation of the enabled types
    _typeOrder() {
        const pool = Object.entries(this.cfg.types).filter(([t, w]) => TYPES[t] && w > 0 && this._allowed(t));
        const out = [];
        while (pool.length) {
            let roll = this.h.rng() * pool.reduce((a, [, w]) => a + w, 0), idx = pool.length - 1;
            for (let i = 0; i < pool.length; i++) { roll -= pool[i][1]; if (roll <= 0) { idx = i; break; } }
            out.push(pool.splice(idx, 1)[0][0]);
        }
        return out;
    }

    _pick(list) { return list.length ? list[Math.min(list.length - 1, Math.floor(this.h.rng() * list.length))] : null; }

    _inRange(a, b) {
        const d = distKm(a, b);
        return d >= this.cfg.minDistKm && d <= this.cfg.maxDistKm;
    }

    // Main base: the one with the most reserve units (ties: the fullest)
    _hq(nodes) {
        return [...nodes].sort((a, b) => b.units - a.units || this.L.pctOf(b) - this.L.pctOf(a) || a.name.localeCompare(b.name))[0];
    }

    _createRoutine(side, type, nodes, free, now) {
        const c = this.cfg;
        switch (type) {
            case 'CARGO': {
                const pool = free.filter(n => this.L.pctOf(n) < c.routineBelowPct);
                if (!pool.length) return false;
                const weights = pool.map(n => Math.max(1, 100 - this.L.pctOf(n)));
                let roll = this.h.rng() * weights.reduce((a, b) => a + b, 0), dest = pool[pool.length - 1];
                for (let i = 0; i < pool.length; i++) { roll -= weights[i]; if (roll <= 0) { dest = pool[i]; break; } }
                return !!this._createCargo(side, dest, nodes, c.routinePct, now);
            }
            case 'PERSONNEL': {
                const dest = this._pick(nodes.filter(n => !this.L.isBoosted(n, now)));
                if (!dest) return false;
                let origin = null, best = Infinity;
                nodes.forEach(n => {
                    if (n.name === dest.name || !this._inRange(n, dest)) return;
                    const d = distKm(n, dest);
                    if (d < best) { best = d; origin = n; }
                });
                return !!(origin && this._create(side, 'PERSONNEL', origin, dest, now));
            }
            case 'VIP': {
                const hq = this._hq(nodes);
                const dest = this._pick(nodes.filter(n => n.name !== hq.name && this._inRange(hq, n)));
                return !!(dest && this._create(side, 'VIP', hq, dest, now));
            }
            case 'MEDEVAC': {
                const hq = this._hq(nodes);
                const origin = this._pick(nodes.filter(n => n.name !== hq.name && this._inRange(n, hq)));
                return !!(origin && this._create(side, 'MEDEVAC', origin, hq, now));
            }
            default: return false;
        }
    }

    _createCargo(side, dest, nodes, amountPct, now) {
        const c = this.cfg;
        let origin = null, best = Infinity;
        nodes.forEach(n => {
            if (n.name === dest.name || n.level !== 'ok') return;
            const d = distKm(n, dest);
            if (d >= c.minDistKm && d <= c.maxDistKm && d < best) { best = d; origin = n; }
        });
        return origin ? this._create(side, 'CARGO', origin, dest, now, amountPct) : null;
    }

    _create(side, type, origin, dest, now, amountPct = 0) {
        const c = this.cfg, T = TYPES[type];
        const m = {
            id: `LOG-${++this.seq}`, side, type, state: 'OPEN',
            origin: { name: origin.name, lat: origin.lat, lon: origin.lon },
            dest: { name: dest.name, lat: dest.lat, lon: dest.lon },
            amountPct, distKm: Math.round(distKm(origin, dest)), createdAt: now, acceptedAt: null, endedAt: null, reason: '', player: '',
            openMs: T.openMs || c.openMs, activeMs: this._activeMs(type, dest, distKm(origin, dest))
        };
        m.reward = this._rewardText(m);
        if (type === 'CARGO') {
            // triangular distribution: mid weights are more common than the extremes
            const r = (this.h.rng() + this.h.rng()) / 2;
            m.massKg = Math.round(this.kg.min + r * (this.kg.max - this.kg.min));
            m.reward = `${m.massKg} kg, ${m.reward}`;
        }
        this.missions.set(m.id, m);
        this.h.ui(`New ${T.title.toLowerCase()} mission (${side}): ${m.origin.name} -> ${m.dest.name} (${m.reward}).`, 'info');
        return m;
    }

    _push(side) {
        const open = [...this.missions.values()].filter(m => m.side === side && m.state === 'OPEN');
        const sig = open.map(m => m.id).join(',');
        if (sig === this.sig[side]) return;
        this.sig[side] = sig;
        this.h.send(side, open.map(m => ({
            id: m.id, type: m.type, title: TYPES[m.type].title, reward: m.reward, origin: m.origin, dest: m.dest,
            amount: m.amountPct, distance_km: m.distKm, mass_kg: m.massKg,
            active_minutes: Math.round(m.activeMs / 60000)
        })));
    }

    // ---- events from Lua --------------------------------------------------

    onAccepted(side, ev, now = Date.now()) {
        const m = this.missions.get(ev && ev.missionId);
        if (!m || m.side !== side || (m.state !== 'OPEN' && m.state !== 'SUPERSEDED')) return false;
        m.state = 'ACCEPTED';
        m.acceptedAt = now;
        m.endedAt = null;
        m.player = ev.playerName || ev.groupName || '';
        // only a cargo run counts as "resupply on its way" (keeps the commander from sending its own transport)
        if (m.type === 'CARGO') this.L.setPending(side, m.dest.name, { at: now, mission: m.id });
        this.h.ui(`${m.player || 'Pilot'} accepted the ${TYPES[m.type].title.toLowerCase()} mission ${m.origin.name} -> ${m.dest.name}.`, 'success');
        return true;
    }

    onLoaded(side, ev) {
        const m = this.missions.get(ev && ev.missionId);
        if (!m || m.side !== side || m.state !== 'ACCEPTED') return false;
        m.state = 'LOADED';
        this.h.ui(`${TYPES[m.type].title} loaded at ${m.origin.name}.`, 'info');
        return true;
    }

    /** Delivery by the pilot: applies the reward of the mission type. Returns true if it closed a mission. */
    onDelivered(side, ev, now = Date.now()) {
        const m = this.missions.get(ev && ev.missionId);
        if (!m || m.side !== side || !LIVE.has(m.state)) return false;
        this._close(m, 'DONE', now);
        const r = this.cfg.rewards;
        switch (m.type) {
            case 'CARGO':
                this.L.deliver(side, m.dest.name, m.amountPct, now);
                break;
            case 'PERSONNEL':
                this.L.boost(side, m.dest.name, r.personnelFactor, r.personnelMs, now);
                break;
            case 'VIP':
                this.L.grantAll(side, r.vipSupplyPct, 'VIP visit', now);
                this.h.threat(side, -r.vipTension, `VIP delivered to ${m.dest.name}`);
                this.h.ui(`VIP delivered to ${m.dest.name}: tension eased.`, 'success');
                break;
            case 'MEDEVAC':
                this.L.grant(side, m.dest.name, r.medevacSupplyPct, 'casualties treated', now);
                this.h.threat(side, -r.medevacTension, `medevac to ${m.dest.name}`);
                break;
        }
        return true;
    }

    /** The pilot aborted, died or ran out of time (reported by Lua). */
    onEnded(side, ev, now = Date.now()) {
        const m = this.missions.get(ev && ev.missionId);
        if (!m || m.side !== side || !LIVE.has(m.state)) return false;
        const vipAboard = m.type === 'VIP' && (m.state === 'LOADED' || ev.loaded === true);
        this._close(m, 'FAILED', now, ev.result || 'ended');
        this.h.ui(`Logistics mission ${m.origin.name} -> ${m.dest.name} ended: ${ev.result || 'ended'}.`, 'info');
        if (vipAboard && ev.result === 'lost') {
            this.h.threat(side, this.cfg.rewards.vipLossTension, 'VIP aircraft lost');
            this.h.ui('The aircraft carrying the VIP was lost: tension rises.', 'error');
        }
        return true;
    }

    /** An AI transport delivered to this base: the open cargo missions for it are no longer needed. */
    supersede(side, airbase, now = Date.now()) {
        for (const m of this.missions.values()) {
            if (m.side === side && m.type === 'CARGO' && m.state === 'OPEN' && m.dest.name === airbase) this._close(m, 'SUPERSEDED', now, 'AI transport delivered');
        }
    }

    // ---- UI ---------------------------------------------------------------

    snapshot(side, now = Date.now()) {
        return [...this.missions.values()].filter(m => m.side === side && LIVE.has(m.state)).map(m => {
            const left = m.state === 'OPEN' ? m.openMs - (now - m.createdAt) : m.activeMs - (now - m.acceptedAt);
            return {
                id: m.id, type: m.type, title: TYPES[m.type].title, reward: m.reward, state: m.state,
                origin: m.origin.name, dest: m.dest.name, amountPct: m.amountPct,
                minutesLeft: Math.max(0, Math.round(left / 60000)), player: m.player
            };
        });
    }
}

module.exports = LogisticsBoard;
module.exports.DEFAULTS = DEFAULTS;
module.exports.TYPES = TYPES;