// Safe routes for logistics flights: a leg may never enter the enemy border.
const { geo } = require('./borderSectors.js');

const DEFAULTS = {
    cellKm: 5,      // search grid resolution
    clearKm: 5,     // hard clearance from the enemy border (corner cutting, drift)
    bufferKm: 20,   // soft margin: the closer to the border, the more expensive
    exemptKm: 20,   // clearance is waived around origin / destination (bases near the border)
    marginKm: 40,   // search area around everything
    
    // beacon legs (long flights)
    beaconMinKm: 100,       // below this the flight stays direct
    beaconSoftLegKm: 80,    // preferred maximum leg
    beaconHardLegKm: 150,   // legs above this are never used
    beaconLegPenalty: 2,    // extra cost per km beyond the soft limit
    beaconWaypointKm: 10,   // cost of each extra waypoint (avoids zig-zag)
    beaconMaxDetour: 1.35,  // route length / direct distance
    beaconSkipKm: 5         // ignore beacons this close to origin / destination
};

const orient = (a, b, c) => (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
const crosses = (a, b, c, d) => orient(a, b, c) * orient(a, b, d) < 0 && orient(c, d, a) * orient(c, d, b) < 0;
const r5 = n => Math.round(n * 1e5) / 1e5;

class Heap {
    constructor() { this.a = []; }
    get size() { return this.a.length; }
    push(item, pri) {
        const a = this.a; a.push([pri, item]);
        let i = a.length - 1;
        while (i > 0) { const p = (i - 1) >> 1; if (a[p][0] <= a[i][0]) break; [a[p], a[i]] = [a[i], a[p]]; i = p; }
    }
    pop() {
        const a = this.a, top = a[0], last = a.pop();
        if (a.length) {
            a[0] = last;
            let i = 0;
            for (;;) {
                const l = 2 * i + 1, r = l + 1;
                let m = i;
                if (l < a.length && a[l][0] < a[m][0]) m = l;
                if (r < a.length && a[r][0] < a[m][0]) m = r;
                if (m === i) break;
                [a[m], a[i]] = [a[i], a[m]]; i = m;
            }
        }
        return top[1];
    }
}

/**
 * from / to: { lat, lon }.  enemyBorder: [{ lat, long }].
 * @returns {{ ok, via: [{lat, long}], detourKm?, unchecked?, reason? }}
 */
function planSafeRoute(from, to, enemyBorder, opts = {}) {
    const o = { ...DEFAULTS, ...opts };
    const ring0 = geo.norm(enemyBorder);
    if (ring0.length < 3) return { ok: true, via: [], unchecked: true };   // enemy border unknown

    const F = { lat: Number(from.lat), lon: Number(from.lon) };
    const T = { lat: Number(to.lat), lon: Number(to.lon) };
    const proj = geo.makeProjection([...ring0, F, T]);
    const ring = ring0.map(proj.xy);
    const A = proj.xy(F), B = proj.xy(T);
    if (geo.insideRing(A, ring)) return { ok: false, reason: 'origin is inside enemy territory' };
    if (geo.insideRing(B, ring)) return { ok: false, reason: 'destination is inside enemy territory' };

    const hits = (a, b) => ring.some((p, i) => crosses(a, b, p, ring[(i + 1) % ring.length]));
    const exempt = p => geo.hyp(p, A) < o.exemptKm || geo.hyp(p, B) < o.exemptKm;
    const blocked = p => geo.insideRing(p, ring) || (!exempt(p) && geo.distToRing(p, ring) < o.clearKm);
    const visible = (a, b) => {
        if (hits(a, b)) return false;
        const n = Math.ceil(geo.hyp(a, b) / o.cellKm);
        for (let i = 1; i < n; i++) {
            const t = i / n;
            if (blocked({ x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t })) return false;
        }
        return true;
    };

    // Final guarantee, shared by every strategy: no leg touches enemy territory
    const finish = keep => {
        const legs = [A, ...keep, B];
        let len = 0;
        for (let i = 0; i < legs.length - 1; i++) {
            if (hits(legs[i], legs[i + 1])) return { ok: false, reason: 'no route that stays out of enemy territory' };
            len += geo.hyp(legs[i], legs[i + 1]);
        }
        if (keep.some(p => geo.insideRing(p, ring))) return { ok: false, reason: 'no route that stays out of enemy territory' };
        return {
            ok: true, detourKm: Math.round(len - geo.hyp(A, B)),
            via: keep.map(p => {
                const ll = proj.ll(p);
                return { lat: r5(ll.lat), long: r5(ll.lon), ...(p.name ? { name: p.name } : {}) };
            })
        };
    };

    // ---- long flights: chain of beacons ---------------------------------
    const beaconRoute = () => {
        const direct = geo.hyp(A, B);
        const nav = (o.beacons || [])
            .map(b => ({ name: b.name, type: b.type, lat: Number(b.lat), lon: Number(b.lon) }))
            .filter(b => Number.isFinite(b.lat) && Number.isFinite(b.lon))
            .map(b => ({ ...proj.xy(b), name: b.type ? `${b.name} ${b.type}` : b.name }))
            .filter(p => geo.hyp(p, A) > o.beaconSkipKm && geo.hyp(p, B) > o.beaconSkipKm && !blocked(p));
        if (!nav.length) return null;

        const nodes = [A, ...nav, B], N = nodes.length, goal = N - 1;
        const pens = nodes.map(p => { const d = geo.distToRing(p, ring); return d < o.bufferKm ? 1 - d / o.bufferKm : 0; });
        const vis = new Map();
        const usable = (i, j) => {
            const key = i < j ? i * N + j : j * N + i;
            let v = vis.get(key);
            if (v === undefined) {
                v = geo.hyp(nodes[i], nodes[j]) <= o.beaconHardLegKm && visible(nodes[i], nodes[j]);
                vis.set(key, v);
            }
            return v;
        };

        const g = new Array(N).fill(Infinity), prev = new Array(N).fill(-1), done = new Array(N).fill(false);
        const heap = new Heap();
        g[0] = 0; heap.push(0, 0);
        while (heap.size) {
            const i = heap.pop();
            if (done[i]) continue;
            done[i] = true;
            if (i === goal) break;
            for (let j = 1; j < N; j++) {
                if (done[j] || j === i || !usable(i, j)) continue;
                const d = geo.hyp(nodes[i], nodes[j]);
                const ng = g[i] + d * (1 + pens[i] + pens[j])
                    + o.beaconLegPenalty * Math.max(0, d - o.beaconSoftLegKm)
                    + (j === goal ? 0 : o.beaconWaypointKm);
                if (ng < g[j]) { g[j] = ng; prev[j] = i; heap.push(j, ng + geo.hyp(nodes[j], B)); }
            }
        }
        if (!done[goal]) return null;

        const chain = [];
        for (let k = goal; k !== -1; k = prev[k]) chain.push(k);
        chain.reverse();
        let len = 0;
        for (let i = 0; i < chain.length - 1; i++) len += geo.hyp(nodes[chain[i]], nodes[chain[i + 1]]);
        if (len > direct * o.beaconMaxDetour) return null;
        return chain.slice(1, -1).map(k => nodes[k]);
    };

    if ((o.beacons || []).length && geo.hyp(A, B) >= o.beaconMinKm) {
        const chain = beaconRoute();
        if (chain) { const res = finish(chain); if (res.ok) return res; }
        // otherwise fall through to the direct / grid route
    }

    if (visible(A, B)) return { ok: true, via: [], detourKm: 0 };

    // ---- A* over a lazy grid -------------------------------------------
    const xs = [...ring.map(p => p.x), A.x, B.x], ys = [...ring.map(p => p.y), A.y, B.y];
    const minX = Math.min(...xs) - o.marginKm, maxX = Math.max(...xs) + o.marginKm;
    const minY = Math.min(...ys) - o.marginKm, maxY = Math.max(...ys) + o.marginKm;
    let cell = o.cellKm;
    while (((maxX - minX) / cell) * ((maxY - minY) / cell) > 90000) cell *= 1.5;
    const cols = Math.ceil((maxX - minX) / cell) + 1, rows = Math.ceil((maxY - minY) / cell) + 1;
    const pt = k => ({ x: minX + (k % cols) * cell, y: minY + Math.floor(k / cols) * cell });
    const snap = p => Math.round((p.y - minY) / cell) * cols + Math.round((p.x - minX) / cell);

    const cache = new Map();
    const info = k => {
        let v = cache.get(k);
        if (!v) {
            const p = pt(k), d = geo.insideRing(p, ring) ? 0 : geo.distToRing(p, ring);
            v = { blocked: blocked(p), pen: d < o.bufferKm ? 1 - d / o.bufferKm : 0 };
            cache.set(k, v);
        }
        return v;
    };

    const start = snap(A), goal = snap(B), gp = pt(goal);
    const g = new Map([[start, 0]]), prev = new Map(), done = new Set(), heap = new Heap();
    heap.push(start, 0);
    while (heap.size) {
        const k = heap.pop();
        if (done.has(k)) continue;
        done.add(k);
        if (k === goal) break;
        const ci = k % cols, cj = Math.floor(k / cols), cp = pt(k);
        for (let dj = -1; dj <= 1; dj++) for (let di = -1; di <= 1; di++) {
            if (!di && !dj) continue;
            const ni = ci + di, nj = cj + dj;
            if (ni < 0 || nj < 0 || ni >= cols || nj >= rows) continue;
            const n = nj * cols + ni;
            if (done.has(n)) continue;
            const inf = info(n);
            if (inf.blocked && n !== goal) continue;
            const np = pt(n), ng = g.get(k) + geo.hyp(cp, np) * (1 + 2 * inf.pen);
            if (ng < (g.has(n) ? g.get(n) : Infinity)) { g.set(n, ng); prev.set(n, k); heap.push(n, ng + geo.hyp(np, gp)); }
        }
    }
    if (!done.has(goal)) return { ok: false, reason: 'no route around enemy territory' };

    const cells = [];
    for (let k = goal; k !== undefined; k = prev.get(k)) cells.push(pt(k));
    cells.reverse();
    const nodes = [A, ...cells.slice(1, -1), B];

    // ---- string pulling: keep only the waypoints that are needed ---------
    const keep = [];
    for (let i = 0; i < nodes.length - 1;) {
        let j = nodes.length - 1;
        while (j > i + 1 && !visible(nodes[i], nodes[j])) j--;
        if (j < nodes.length - 1) keep.push(nodes[j]);
        i = j;
    }

    return finish(keep);
}

module.exports = { planSafeRoute, DEFAULTS };