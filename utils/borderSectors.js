// Active-border CAP sectors: pure geometry, no app state.
const NM = 1.852;
const RAD = Math.PI / 180;

const DEFAULTS = {
    maxLegNm: 60, standoffNm: 20, zoneInnerNm: 3, zoneOuterNm: 50,
    activeToleranceKm: 15, sampleKm: 5, minRunKm: 20
};

const norm = pts => (pts || [])
    .map(p => ({ lat: Number(p.lat), lon: Number(p.long !== undefined ? p.long : p.lon) }))
    .filter(p => Number.isFinite(p.lat) && Number.isFinite(p.lon));

function makeProjection(points) {
    const lat0 = points.reduce((s, p) => s + p.lat, 0) / points.length;
    const ky = 110.574, kx = 111.32 * Math.cos(lat0 * RAD);
    return { xy: p => ({ x: p.lon * kx, y: p.lat * ky }), ll: q => ({ lat: q.y / ky, lon: q.x / kx }) };
}

const hyp = (a, b) => Math.hypot(a.x - b.x, a.y - b.y);
const r5 = ll => ({ lat: Math.round(ll.lat * 1e5) / 1e5, lon: Math.round(ll.lon * 1e5) / 1e5 });
const thin = (arr, max) => {
    if (arr.length <= max) return arr;
    const out = [];
    for (let i = 0; i < max; i++) out.push(arr[Math.round(i * (arr.length - 1) / (max - 1))]);
    return out;
};

function closestOnSeg(p, a, b) {
    const abx = b.x - a.x, aby = b.y - a.y, l2 = abx * abx + aby * aby;
    let t = l2 ? ((p.x - a.x) * abx + (p.y - a.y) * aby) / l2 : 0;
    t = Math.max(0, Math.min(1, t));
    return { x: a.x + abx * t, y: a.y + aby * t };
}

// Distance to the ring edges; the ring is closed implicitly (last point joins the first)
function distToRing(p, ring) {
    let d = Infinity;
    for (let i = 0; i < ring.length; i++) {
        d = Math.min(d, hyp(p, closestOnSeg(p, ring[i], ring[(i + 1) % ring.length])));
    }
    return d;
}

function insideRing(p, ring) {
    let inside = false;
    for (let i = 0, j = ring.length - 1; i < ring.length; j = i++) {
        const a = ring[i], b = ring[j];
        if ((a.y > p.y) !== (b.y > p.y) && p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x) inside = !inside;
    }
    return inside;
}

function densify(ring, step) {
    const out = [];
    for (let i = 0; i < ring.length; i++) {
        const a = ring[i], b = ring[(i + 1) % ring.length];
        const len = hyp(a, b);
        if (len < 1e-6) continue;
        const k = Math.max(1, Math.ceil(len / step));
        const tx = (b.x - a.x) / len, ty = (b.y - a.y) / len;
        for (let j = 0; j < k; j++) out.push({ x: a.x + (b.x - a.x) * j / k, y: a.y + (b.y - a.y) * j / k, tx, ty });
    }
    return out;
}

function inwardNormal(s, own) {
    const n = { x: -s.ty, y: s.tx };
    const probe = { x: s.x + n.x * 0.5, y: s.y + n.y * 0.5 };
    return insideRing(probe, own) ? n : { x: -n.x, y: -n.y };
}

// Point `off` km inside our territory, at least `minEnemy` km from the enemy border (tries a few larger offsets)
function placeInward(s, off, own, enemy, minEnemy) {
    for (const f of [1, 1.25, 1.5, 2]) {
        const p = { x: s.x + s.nx * off * f, y: s.y + s.ny * off * f };
        if (insideRing(p, own) && distToRing(p, enemy) >= minEnemy) return p;
    }
    return null;
}

// Deep edge of the zone: as far as `off`, shrinking until it is still inside our territory
function placeDeep(s, off, own) {
    for (const f of [1, 0.8, 0.6, 0.4]) {
        const p = { x: s.x + s.nx * off * f, y: s.y + s.ny * off * f };
        if (insideRing(p, own)) return p;
    }
    return null;
}

function pointInBorder(lat, lon, border) {
    const ring = norm(border);
    let inside = false;
    for (let i = 0, j = ring.length - 1; i < ring.length; j = i++) {
        const a = ring[i], b = ring[j];
        if ((a.lat > lat) !== (b.lat > lat) && lon < (b.lon - a.lon) * (lat - a.lat) / (b.lat - a.lat) + a.lon) inside = !inside;
    }
    return inside;
}

/**
 * Sectors where our border is next to the enemy's: [{ id, index, lengthKm, station{lat,lon}, heading, leg_nm, path[], zone[] }]
 * station = racetrack centre; zone = polygon strip that never reaches our border.
 */
function computeSectors(ownBorder, enemyBorder, opts = {}) {
    const o = { ...DEFAULTS, ...opts };
    const ownLL = norm(ownBorder), enemyLL = norm(enemyBorder);
    if (ownLL.length < 3 || enemyLL.length < 3) return [];

    const proj = makeProjection([...ownLL, ...enemyLL]);
    const own = ownLL.map(proj.xy), enemy = enemyLL.map(proj.xy);
    const maxLeg = o.maxLegNm * NM, standoff = o.standoffNm * NM, inner = o.zoneInnerNm * NM, outer = o.zoneOuterNm * NM;

    const samples = densify(own, o.sampleKm);
    if (!samples.length) return [];
    for (const s of samples) {
        const n = inwardNormal(s, own);
        s.nx = n.x; s.ny = n.y;
        s.active = distToRing(s, enemy) <= o.activeToleranceKm;
    }

    // Runs of consecutive active samples (the ring is circular)
    const runs = [];
    const first = samples.findIndex(s => !s.active);
    if (first === -1) runs.push(samples);
    else {
        let cur = [];
        for (let k = 1; k <= samples.length; k++) {
            const s = samples[(first + k) % samples.length];
            if (s.active) cur.push(s);
            else if (cur.length) { runs.push(cur); cur = []; }
        }
    }

    function buildSector(leg, lengthKm) {
        if (leg.length < 2) return null;
        const station = leg.map(s => placeInward(s, standoff, own, enemy, standoff * 0.9)).filter(Boolean);
        if (station.length < Math.max(2, Math.ceil(leg.length * 0.6))) return null;
        const innerPts = leg.map(s => placeInward(s, inner, own, enemy, inner * 0.8)).filter(Boolean);
        const outerPts = leg.map(s => placeDeep(s, outer, own)).filter(Boolean);
        if (innerPts.length < 2 || outerPts.length < 2) return null;

        const a = station[0], b = station[station.length - 1], c = station[Math.floor(station.length / 2)];
        const heading = (Math.atan2(b.x - a.x, b.y - a.y) / RAD + 360) % 360;
        const ring = [...thin(innerPts, 10), ...thin(outerPts, 10).reverse()];
        return {
            lengthKm: Math.round(lengthKm),
            station: r5(proj.ll(c)), heading: Math.round(heading),
            leg_nm: Math.max(10, Math.round(hyp(a, b) / NM)),
            path: thin(station, 8).map(p => r5(proj.ll(p))),
            zone: ring.map(p => r5(proj.ll(p)))
        };
    }

    const sectors = [];
    for (const run of runs) {
        const cum = [0];
        for (let i = 1; i < run.length; i++) cum.push(cum[i - 1] + hyp(run[i - 1], run[i]));
        const total = cum[cum.length - 1];
        if (total < o.minRunKm) continue;
        const n = Math.max(1, Math.ceil(total / maxLeg));       // even legs, none longer than maxLeg
        for (let k = 0; k < n; k++) {
            const lo = total * k / n, hi = total * (k + 1) / n;
            const leg = run.filter((_, i) => cum[i] >= lo - 1e-6 && cum[i] <= hi + 1e-6);
            const sec = buildSector(leg, hi - lo);
            if (sec) { sec.index = sectors.length; sec.id = `BORDER_CAP_${sectors.length + 1}`; sectors.push(sec); }
        }
    }
    return sectors;
}

module.exports = {
    computeSectors, pointInBorder, DEFAULTS,
    geo: { norm, makeProjection, insideRing, distToRing, hyp }
};