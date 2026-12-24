// Random enemy "intruder" missions (green / yellow only). Node decides when and where; Lua flies and judges them.
const { geo } = require('./borderSectors.js');

const CFG = {
    firstMs: [5 * 60000, 30 * 60000], gapMs: [30 * 60000, 120 * 60000], timeoutMs: 60 * 60000,
    offsetKm: 5, clearKm: 2, runKm: [80, 140],
    tension: { escorted: -10, ignored: 5, breach: 15, shot_down: 40 }
};
const rand = (a, b) => a + Math.random() * (b - a);
const pick = a => a[Math.floor(Math.random() * a.length)];

// A path just outside our border that never enters it, preferring stretches not facing into enemy land
function borderRun(ownBorder, enemyBorder) {
    const own = geo.norm(ownBorder), enemy = geo.norm(enemyBorder);
    if (own.length < 3) return null;
    const proj = geo.makeProjection(own);
    const ring = own.map(proj.xy), foe = enemy.map(proj.xy);
    const pts = [];                                  // our border every ~10 km
    ring.forEach((a, i) => {
        const b = ring[(i + 1) % ring.length], n = Math.max(1, Math.ceil(geo.hyp(a, b) / 10));
        for (let k = 0; k < n; k++) pts.push({ x: a.x + (b.x - a.x) * k / n, y: a.y + (b.y - a.y) * k / n });
    });
    const at = i => pts[(i + pts.length * 2) % pts.length];
    const offset = i => {
        const a = at(i - 2), b = at(i + 2), l = geo.hyp(a, b) || 1;
        const p = at(i), nx = -(b.y - a.y) / l * CFG.offsetKm, ny = (b.x - a.x) / l * CFG.offsetKm;
        const q = { x: p.x + nx, y: p.y + ny };
        return geo.insideRing(q, ring) ? { x: p.x - nx, y: p.y - ny } : q;
    };
    const outside = p => !geo.insideRing(p, ring) && geo.distToRing(p, ring) >= CFG.clearKm;
    const legOk = (a, b) => {                        // check the whole leg, every ~1 km
        const n = Math.ceil(geo.hyp(a, b)) || 1;
        for (let k = 0; k <= n; k++) if (!outside({ x: a.x + (b.x - a.x) * k / n, y: a.y + (b.y - a.y) * k / n })) return false;
        return true;
    };
    let best = null, bestScore = Infinity;
    for (let t = 0; t < 80; t++) {
        const start = Math.floor(Math.random() * pts.length);
        const steps = Math.round(rand(...CFG.runKm) / 10);
        const path = [];
        for (let i = 0; i <= steps; i += 2) path.push(offset(start + i));
        if (path.length < 3 || !path.slice(1).every((p, i) => legOk(path[i], p))) continue;
        const score = foe.length < 3 ? 0 : path.filter(p => geo.insideRing(p, foe)).length / path.length;
        if (score < bestScore) { best = path; bestScore = score; }
    }
    if (!best) return null;
    if (Math.random() < 0.5) best.reverse();
    return best.map(proj.ll);
}

// From the closest enemy airbase towards one of ours
function incursion(side, airbases) {
    const mine = side === 'red' ? 1 : 2;             // DCS coalition ids
    const ours = airbases.filter(b => b.coalition === mine), theirs = airbases.filter(b => b.coalition === 3 - mine);
    if (!ours.length || !theirs.length) return null;
    const target = pick(ours);
    const d = b => Math.hypot(b.lat - target.lat, (b.lon - target.lon) * Math.cos(target.lat * Math.PI / 180));
    const origin = theirs.reduce((a, b) => (d(b) < d(a) ? b : a));
    return [{ lat: origin.lat, lon: origin.lon }, { lat: target.lat, lon: target.lon }];
}

class EnemyMissionDirector {
    constructor(hooks) { this.h = hooks; this.reset(); }   // send, ui, threat, context(side)

    reset() { this.active = null; this.nextAt = null; this.seq = 0; this.noPlayer = new Set(); this.ready = false; }

    // savedMs: cooldown left in the persistence file, if any. Nothing runs before this call.
    restore(savedMs, now = Date.now()) {
        this.nextAt = now + (Number.isFinite(savedMs) ? Math.max(0, savedMs) : rand(...CFG.firstMs));
        this.ready = true;
    }

    // Cooldown to persist. With a contact in flight, the one that will follow it (contacts are not restored).
    remaining(now = Date.now()) {
        if (!this.ready) return undefined;
        return this.active ? this.active.gap : Math.max(0, this.nextAt - now);
    }

    update(now = Date.now()) {
        if (!this.ready) return;
        const a = this.active;
        if (a) {
            const c = this.h.context(a.side);
            if (now - a.at > CFG.timeoutMs || !c || c.war) {
                this.h.send(a.side, { action_type: 'intruder_cancel', side: a.side });
                this._done(now);
            }
            return;
        }
        if (now < this.nextAt) return;
        const sides = ['red', 'blue'].filter(s => { const c = this.h.context(s); return c && !c.war && !this.noPlayer.has(s); });
        if (!sides.length) return;
        const side = pick(sides), c = this.h.context(side);
        let kind = Math.random() < 0.5 ? 'border' : 'incursion';
        let route = kind === 'border' ? borderRun(c.border, c.enemyBorder) : incursion(side, c.airbases);
        if (!route) { kind = 'border'; route = borderRun(c.border, c.enemyBorder); }
        if (!route) { this.nextAt = now + 60000; return; }
        this.active = { id: `INT-${++this.seq}`, side, at: now, gap: rand(...CFG.gapMs) };
        this.h.send(side, {
            action_type: 'intruder_spawn', side,
            mission: { id: this.active.id, kind, route, complies: Math.random() < 0.6,
                altFt: Math.round(rand(15000, 28000)), speedKts: Math.round(rand(300, 360)) }
        });
    }

    onEnded(side, ev, now = Date.now()) {
        if (!this.active || this.active.id !== ev.missionId || this.active.side !== side) return;
        const delta = CFG.tension[ev.result] || 0;
        if (delta) this.h.threat(side, delta, `intruder ${ev.result}`);
        this.h.ui(`Intruder mission ${ev.missionId} (${side}): ${ev.result}.`, delta > 0 ? 'error' : 'info');
        this._done(now);
        if (ev.result === 'no_player') { this.noPlayer.add(side); this.nextAt = now + 10000; }
        // both sides empty: try them again later
        if (this.noPlayer.size > 1) { this.noPlayer.clear(); this.nextAt = now + 60000; }
    }

    _done(now) { this.nextAt = now + this.active.gap; this.active = null; }
}

module.exports = EnemyMissionDirector;
module.exports.borderRun = borderRun;
