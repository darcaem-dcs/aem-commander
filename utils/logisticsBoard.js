// Mission board of the logistics system (phase 2): cargo runs for the human pilot.
//
// Node owns the missions; the Lua side only shows them in the F10 menu and reports what the pilot does:
//   Node -> Lua : { action_type: 'logistics_board', side, missions: [open missions] }   (whenever the list changes)
//   Lua -> Node : logistics_accepted / logistics_loaded / logistics_delivered (with missionId) / logistics_ended
//
// Lifecycle: OPEN -> ACCEPTED -> LOADED -> DONE
//            OPEN -> EXPIRED | SUPERSEDED (an AI transport delivered first)
//            ACCEPTED | LOADED -> FAILED (aborted / lost / timeout)
//
// Missions are generated from the supply ledger (LogisticsManager):
//   - demand: a base that is low / critical and has no resupply on its way gets a mission right away
//   - routine: from time to time, a base that is not full gets a smaller one (so there is gameplay in peace)
// The origin is the nearest healthy base of the same coalition: supplies are abstract, nothing is deducted from it.
// Missions are runtime state: they are not persisted.
//
// Hooks: { logistics (LogisticsManager, required), send(side, missions), ui(msg, type), rng() }

const DEFAULTS = {
    enabled: true,
    sides: ['red', 'blue'],        // sides that get a board (singleplayer: set it to your coalition)
    maxActive: 2,                  // open + accepted + loaded missions per side
    firstDelayMs: 2 * 60000,       // first routine mission after the board starts
    cooldownMinMs: 10 * 60000,     // routine missions: random wait between two of them
    cooldownMaxMs: 25 * 60000,
    openMs: 30 * 60000,            // an unanswered mission disappears after this
    activeMs: 60 * 60000,          // time the pilot has once the mission is accepted
    timeoutSlackMs: 5 * 60000,     // Node waits this much longer than Lua before declaring a silent mission failed
    minDistKm: 10,                 // origin and destination are never closer / farther than this
    maxDistKm: 400,
    routinePct: 25,                // % of capacity delivered by a routine mission (demand missions use the ledger's deliveryPct)
    routineBelowPct: 95,           // routine missions only go to bases below this level
    keepEndedMs: 5 * 60000         // finished missions stay this long in the snapshot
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
        this.h = { send: () => {}, ui: () => {}, rng: Math.random, ...hooks };
        this.L = hooks.logistics;
        this.cfg = { ...DEFAULTS, ...options };
        this.reset();
    }

    reset() {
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
            if (m.state === 'OPEN' && now - m.createdAt > c.openMs) {
                this._close(m, 'EXPIRED', now, 'nobody took it');
            } else if ((m.state === 'ACCEPTED' || m.state === 'LOADED') && now - m.acceptedAt > c.activeMs + c.timeoutSlackMs) {
                this._close(m, 'FAILED', now, 'timeout');
                this.h.ui(`Logistics mission ${m.origin.name} -> ${m.dest.name} timed out.`, 'info');
            } else if (!LIVE.has(m.state) && now - (m.endedAt || now) > c.keepEndedMs) {
                this.missions.delete(m.id);
            }
        }
    }

    _generate(side, now) {
        const c = this.cfg;
        if (this._live(side).length >= c.maxActive) return;

        const nodes = this.L.list(side).filter(n => n.lat !== null && n.lon !== null);
        if (nodes.length < 2) return;
        const taken = new Set(this._live(side).map(m => m.dest.name));
        const free = nodes.filter(n => !taken.has(n.name) && !n.pending);

        // 1. demand: low / critical bases, most urgent first (ignores the routine cooldown)
        const demand = free.filter(n => n.level !== 'ok').sort((a, b) => this.L.pctOf(a) - this.L.pctOf(b));
        if (demand.length) {
            this._create(side, demand[0], nodes, this.L.cfg.deliveryPct, now);
            return;
        }

        // 2. routine: one at a time, random wait, weighted towards the emptiest bases
        if (now < this.nextAt[side]) return;
        this.nextAt[side] = now + c.cooldownMinMs + this.h.rng() * (c.cooldownMaxMs - c.cooldownMinMs);
        const pool = free.filter(n => this.L.pctOf(n) < c.routineBelowPct);
        if (!pool.length) return;
        const weights = pool.map(n => Math.max(1, 100 - this.L.pctOf(n)));
        let roll = this.h.rng() * weights.reduce((a, b) => a + b, 0), dest = pool[pool.length - 1];
        for (let i = 0; i < pool.length; i++) { roll -= weights[i]; if (roll <= 0) { dest = pool[i]; break; } }
        this._create(side, dest, nodes, c.routinePct, now);
    }

    _create(side, dest, nodes, amountPct, now) {
        const c = this.cfg;
        let origin = null, best = Infinity;
        nodes.forEach(n => {
            if (n.name === dest.name || n.level !== 'ok') return;
            const d = distKm(n, dest);
            if (d >= c.minDistKm && d <= c.maxDistKm && d < best) { best = d; origin = n; }
        });
        if (!origin) return null;

        const m = {
            id: `LOG-${++this.seq}`, side, type: 'CARGO', state: 'OPEN',
            origin: { name: origin.name, lat: origin.lat, lon: origin.lon },
            dest: { name: dest.name, lat: dest.lat, lon: dest.lon },
            amountPct, distKm: Math.round(best), createdAt: now, acceptedAt: null, endedAt: null, reason: '', player: ''
        };
        this.missions.set(m.id, m);
        this.h.ui(`New logistics mission (${side}): ${m.origin.name} -> ${m.dest.name}, +${amountPct}% supplies.`, 'info');
        return m;
    }

    _push(side) {
        const open = [...this.missions.values()].filter(m => m.side === side && m.state === 'OPEN');
        const sig = open.map(m => m.id).join(',');
        if (sig === this.sig[side]) return;
        this.sig[side] = sig;
        this.h.send(side, open.map(m => ({
            id: m.id, type: m.type, origin: m.origin, dest: m.dest,
            amount: m.amountPct, distance_km: m.distKm,
            active_minutes: Math.round(this.cfg.activeMs / 60000)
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
        this.L.setPending(side, m.dest.name, { at: now, mission: m.id });
        this.h.ui(`${m.player || 'Pilot'} accepted the logistics mission ${m.origin.name} -> ${m.dest.name}.`, 'success');
        return true;
    }

    onLoaded(side, ev) {
        const m = this.missions.get(ev && ev.missionId);
        if (!m || m.side !== side || m.state !== 'ACCEPTED') return false;
        m.state = 'LOADED';
        this.h.ui(`Cargo loaded at ${m.origin.name}.`, 'info');
        return true;
    }

    /** Delivery by the pilot. Returns true if it closed a mission. */
    onDelivered(side, ev, now = Date.now()) {
        const m = this.missions.get(ev && ev.missionId);
        if (!m || m.side !== side || !LIVE.has(m.state)) return false;
        this._close(m, 'DONE', now);
        this.L.deliver(side, m.dest.name, m.amountPct, now);
        return true;
    }

    /** The pilot aborted, died or ran out of time (reported by Lua). */
    onEnded(side, ev, now = Date.now()) {
        const m = this.missions.get(ev && ev.missionId);
        if (!m || m.side !== side || !LIVE.has(m.state)) return false;
        this._close(m, 'FAILED', now, ev.result || 'ended');
        this.h.ui(`Logistics mission ${m.origin.name} -> ${m.dest.name} ended: ${ev.result || 'ended'}.`, 'info');
        return true;
    }

    /** An AI transport delivered to this base: the open missions for it are no longer needed. */
    supersede(side, airbase, now = Date.now()) {
        for (const m of this.missions.values()) {
            if (m.side === side && m.state === 'OPEN' && m.dest.name === airbase) this._close(m, 'SUPERSEDED', now, 'AI transport delivered');
        }
    }

    // ---- UI ---------------------------------------------------------------

    snapshot(side, now = Date.now()) {
        return [...this.missions.values()].filter(m => m.side === side && LIVE.has(m.state)).map(m => {
            const left = m.state === 'OPEN' ? this.cfg.openMs - (now - m.createdAt) : this.cfg.activeMs - (now - m.acceptedAt);
            return {
                id: m.id, type: m.type, state: m.state, origin: m.origin.name, dest: m.dest.name,
                amountPct: m.amountPct, minutesLeft: Math.max(0, Math.round(left / 60000)), player: m.player
            };
        });
    }
}

module.exports = LogisticsBoard;
module.exports.DEFAULTS = DEFAULTS;
