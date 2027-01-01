// Hard-enforces in code the rules the old prompt only *asked* the model to follow.
const { planSafeRoute } = require('./safeRoute.js');
const { goalAllowed, minPostureOf } = require('./posture.js');
const SUPPORT_TASKS = new Set(['CAP', 'CAS', 'STRIKE', 'SEAD', 'FIRE_SUPPORT']);
const GROUND_PUSH = new Set(['ASSAULT', 'TRANSPORT_TROOPS']);

const clean = v => (v === null || v === undefined || v === '' || /^(null|none|n\/a)$/i.test(String(v).trim())) ? undefined : String(v).trim();
const upper = v => String(v || '').toUpperCase();

function validateActions(actions, ctx) {
    const scripted = !!ctx.scripted;     // designer-authored orders: no posture / pacing / combined-arms / lock rules
    const { forces, targets, territory, posture } = ctx;
    const maxNew = scripted ? Infinity : (ctx.maxNew || 2);
    const forbidden = new Set(scripted ? [] : ((posture && posture.forbiddenTasks) || []));
    const goals = (targets && targets.targets) || [];
    const goalByName = new Map(goals.map(g => [g.name, g]));
    const crossings = goals.filter(g => g.type === 'border_crossing');
    const availByName = new Map((forces.availableUnits || []).map(u => [u.name, u]));
    const activeByName = new Map((forces.activeGroups || []).map(g => [g.name, g]));
    const dist = (a, b, c, d) => forces._calculateDistance(a, b, c, d);
    const inFriendly = (lat, lon) => !!territory.isTargetInFriendlyTerritory(lat, lon).is_friendly_territory;

    const valid = [], rejected = [];
    const usedUnits = new Set(), usedGroups = new Set();
    let newCount = 0, ballisticUsed = 0;

    const dependent = a => GROUND_PUSH.has(upper(a && a.task)) ? 1 : 0;       // evaluate after the support tasks
    const ordered = (Array.isArray(actions) ? actions : []).filter(a => a && typeof a === 'object')
        .map((a, i) => ({ a, i })).sort((x, y) => dependent(x.a) - dependent(y.a) || x.i - y.i).map(x => x.a);

    const hasSupport = () =>
        (forces.activeGroups || []).some(g => (g.mission || []).some(m => SUPPORT_TASKS.has(upper(m)))) ||
        valid.some(v => SUPPORT_TASKS.has(v.task));

    for (const raw of ordered) {
        const a = {
            action_type: clean(raw.action_type) && clean(raw.action_type).toLowerCase(),
            task: upper(clean(raw.task)),
            group_name: clean(raw.group_name),
            unit_names: Array.isArray(raw.unit_names) ? [...new Set(raw.unit_names.map(String))] : [],
            target_name: clean(raw.target_name),
            route_via: clean(raw.route_via),
            reference_entity: clean(raw.reference_entity),
            rationale: clean(raw.rationale),
            supply_for: clean(raw.supply_for)
        };
        const label = `${a.action_type || '?'} ${a.task || '?'} ${a.group_name || a.unit_names.join(',') || ''}`.trim();
        const reject = why => rejected.push(`${label}: ${why}`);

        if (a.action_type !== 'new' && a.action_type !== 'existing') { reject('action_type must be new or existing'); continue; }
        if (!a.task) { reject('missing task'); continue; }
        if (a.task !== 'RTB' && forbidden.has(a.task)) { reject(`task forbidden by current posture ${posture.level}`); continue; }

        // Target: explicit coordinates, else the named goal's
        const named = a.target_name ? goalByName.get(a.target_name) : null;
        let lat = raw.target_area && Number(raw.target_area.lat);
        let lon = raw.target_area && Number(raw.target_area.long !== undefined ? raw.target_area.long : raw.target_area.lon);
        if (!Number.isFinite(lat) || !Number.isFinite(lon)) {
            if (named) { lat = named.lat; lon = named.lon; }
        }

        // Resupply orders: the target is the base itself
        let supplyNode = null;
        if (a.supply_for) {
            supplyNode = (a.task === 'TRANSPORT_LOGISTICS' && ctx.logistics) ? ctx.logistics.node(a.supply_for) : null;
            if (!supplyNode) { reject(`supply_for "${a.supply_for}" is not one of our bases (or the task is not TRANSPORT_LOGISTICS)`); continue; }
            if (!Number.isFinite(lat) || !Number.isFinite(lon)) { lat = supplyNode.lat; lon = supplyNode.lon; }
        }

        const hasTarget = Number.isFinite(lat) && Number.isFinite(lon);
        if (a.task !== 'RTB' && !hasTarget) { reject('missing target_area'); continue; }
        // A coordinates-only order cannot dodge the lock / posture rules: resolve the goal by proximity
        const goal = supplyNode ? null : (named || (hasTarget && targets && targets.resolve ? targets.resolve(null, lat, lon) : null));
        if (goal && !scripted && posture && !goalAllowed(goal, posture.level)) {
            reject(`goal ${goal.name} is not actionable under posture ${posture.level} (needs ${minPostureOf(goal).toUpperCase()} or higher and a task that is not forbidden)`);
            continue;
        }
        if (goal && goal.locked && !scripted) { reject(`goal ${goal.name} is locked until ${(goal.blockedBy || []).join(', ')} is completed`); continue; }

        const out = { action_type: a.action_type, task: a.task, rationale: a.rationale };
        if (supplyNode) out.supply_for = supplyNode.name;
        if (hasTarget) out.target_area = { lat, long: lon };
        if (a.target_name) out.target_name = a.target_name;
        if (a.reference_entity) out.reference_entity = a.reference_entity;
        if (a.task === 'CAP' && raw.cap && typeof raw.cap === 'object') {
            const c = raw.cap, num = v => (Number.isFinite(Number(v)) ? Number(v) : undefined);
            out.cap = {
                heading: num(c.heading), leg_nm: num(c.leg_nm), altitude_ft: num(c.altitude_ft),
                zone: (Array.isArray(c.zone) ? c.zone : []).map(p => ({ lat: Number(p.lat), lon: Number(p.lon) }))
                    .filter(p => Number.isFinite(p.lat) && Number.isFinite(p.lon))
            };
        }

        // Ground units entering enemy territory must route through a border crossing, if any exists
        const fixRoute = (startLat, startLon) => {
            if (!GROUND_PUSH.has(a.task) || !hasTarget || inFriendly(lat, lon) || crossings.length === 0) return;
            if (a.route_via && goalByName.has(a.route_via) && goalByName.get(a.route_via).type === 'border_crossing') { out.route_via = a.route_via; return; }
            let best = null, bestD = Infinity;
            crossings.forEach(c => {
                const d = dist(startLat, startLon, c.lat, c.lon) + dist(c.lat, c.lon, lat, lon);
                if (d < bestD) { bestD = d; best = c; }
            });
            out.route_via = best.name;
        };

        // Logistics flights (planes / helos) never enter enemy territory: plan waypoints or reject
        const safeRoute = (cat, fromLat, fromLon) => {
            if (a.task !== 'TRANSPORT_LOGISTICS' || !hasTarget || !ctx.enemyBorder) return null;
            if (cat !== 'Air' && cat !== 'Helo') return null;
            
            const routing = {
                ...(cat === 'Helo' ? { beaconMinKm: 60, beaconSoftLegKm: 50, beaconHardLegKm: 100 } : {}),
                ...(ctx.routing || {}),
                beacons: ctx.navaids
            };
            const r = planSafeRoute({ lat: fromLat, lon: fromLon }, { lat, lon }, ctx.enemyBorder, routing);

            if (!r.ok) return r.reason;
            if (r.via.length) out.route = r.via;
            return null;
        };

        if (a.action_type === 'new') {
            if (newCount >= maxNew) { reject(`max ${maxNew} new orders per cycle`); continue; }
            const units = a.unit_names.map(n => availByName.get(n)).filter(u => u && !usedUnits.has(u.name));
            if (units.length === 0) { reject('unit_names unknown or already assigned'); continue; }
            const first = units[0];
           
            if (!scripted && ctx.logistics) {
                const gate = ctx.logistics.canLaunch(first.airbase, a.task);
                if (!gate.ok) { reject(gate.reason); continue; }
            }

            const capable = u => (u.missions || []).some(m => upper(m) === a.task);
            if (!capable(first)) { reject(`${first.type} has no ${a.task} capability in its mission array`); continue; }
            const why = safeRoute(first.category, first.lat, first.lon);
            if (why) { reject(`no safe route: ${why}`); continue; }
            let chosen = units.filter(u => u.type === first.type && u.airbase === first.airbase && capable(u));

            if (first.category === 'Air') {                           // fixed-wing flights are exactly 2 aircraft
                chosen = chosen.slice(0, 2);
                if (chosen.length < 2) {
                    const fill = (forces.availableUnits || []).filter(u => !usedUnits.has(u.name) && !(ctx.reserved && ctx.reserved.has(u.name)) && !chosen.includes(u) && u.type === first.type && u.airbase === first.airbase && capable(u));
                    chosen = chosen.concat(fill.slice(0, 2 - chosen.length));
                }
            }
            if (GROUND_PUSH.has(a.task) && !scripted && hasTarget && !inFriendly(lat, lon) && goal?.type !== 'border_crossing' && !hasSupport()) {
                reject('no CAP/CAS/STRIKE/SEAD/FIRE_SUPPORT support established for an advance into enemy territory'); continue;
            }
            fixRoute(first.lat, first.lon);
            chosen.forEach(u => usedUnits.add(u.name));
            Object.assign(out, {
                unit_names: chosen.map(u => u.name), unit_type: first.type, category: first.category,
                airbase: first.airbase || '', unit_count: chosen.length
            });
            newCount++;
        } else {
            const g = a.group_name && activeByName.get(a.group_name);
            if (!g) { reject('unknown active group'); continue; }
            if (!scripted && ctx.reservedGroups && ctx.reservedGroups.has(g.name)) { reject('group is reserved for a scripted initial order'); continue; }
            if (usedGroups.has(g.name)) { reject('group already tasked this cycle'); continue; }
            if (a.task !== 'RTB' && !scripted && !(g.mission || []).some(m => upper(m) === a.task)) { reject(`task must match the group's current mission (${(g.mission || []).join('/')}) or RTB`); continue; }
            if (a.task === 'BALLISTIC') {
                const d = dist(g.lat, g.lon, lat, lon);
                if (ballisticUsed >= (ctx.ballisticCount || 0)) { reject('no ballistic missiles left'); continue; }
                if (d < 50 || d > (ctx.ballisticRangeKm || 290)) { reject(`target ${Math.round(d)}km away, outside 50-${ctx.ballisticRangeKm}km`); continue; }
                ballisticUsed++;
            }
            const why = safeRoute(g.category, g.lat, g.lon);
            if (why) { reject(`no safe route: ${why}`); continue; }
            fixRoute(g.lat, g.lon);
            usedGroups.add(g.name);
            out.group_name = g.name;
        }
        valid.push(out);
    }
    return { valid, rejected, newCount, ballisticUsed };
}

module.exports = { validateActions };
