// Deterministic, zero-cost planner: fallback for the AI and a base for a fully offline commander.
// Deliberately simple: intercepts, one home-defence CAP, and a small staged playbook per goal type.
//
// Goal logic is driven by the GoalManager state, not by private counters:
//   - goal.assignments : flights already working on the goal (a task already assigned is never repeated)
//   - goal.history     : how earlier flights ended; a task that was lost twice recently is paused for a while
//   - goal.state       : LOCKED / COMPLETED goals never reach this planner (actionableGoals filters them)
const { actionableGoals, centroid } = require('./briefBuilder.js');
const { computeSectors, pointInBorder, DEFAULTS: GEO } = require('./borderSectors.js');
const { samRangeKm } = require('./samRanges.js');
const logger = require('./log.js');

const BORDER_CAP_DEFAULTS = {
    ...GEO,
    peacetimeCaps: 0,                       // GREEN budget (0 = none); never crosses the border either
    budgetNone: 2, budgetYellow: 2, budgetHold: 4, budgetWar: 6,   // simultaneous border CAP flights per posture
    reactiveMax: 2, reactKm: 150, reactNearKm: 60, reactClosingKm: 5, reactConfirmCycles: 2,
    coverKm: 40,
    pendingMs: 10 * 60000, minOnStationMs: 15 * 60000, standDownMs: 30 * 60000,
    samAware: true, samMargin: 1.0,
    weights: { airbase: 1, goal: 1, contact: 1, length: 1 }
};

const AIR_THREATS = new Set(['CAP', 'STRIKE', 'ATTACK_HELO', 'BOMBER']);
const GROUND_THREATS = new Set(['ARMOR', 'ARTILLERY', 'AAA', 'SAM', 'GROUND']);
const LOSS_WINDOW_MS = 10 * 60 * 1000;   // flights lost on a goal within this window pause that task
const MAX_RECENT_LOSSES = 2;

class RuleCommander {
    
    constructor() {
        this.cycle = 0;
        this.intercepted = {};
        this.sectorState = {};
        this.stoodDown = new Set();
        this.deniedNoted = new Set();
        this._sectorCache = { sig: null, sectors: [] };
        this._noSectorNoted = false;
        this.sectorStatus = {};
    }

    plan(ctx) {
        const { forces, targets, territory, posture } = ctx;
        const maxNew = ctx.maxNew || 2;
        const now = ctx.now || Date.now();
        this.cycle++;
        const forbidden = new Set((posture && posture.forbiddenTasks) || []);
        const dist = (a, b, c, d) => forces._calculateDistance(a, b, c, d);
        const inFriendly = (lat, lon) => !!territory.isTargetInFriendlyTerritory(lat, lon).is_friendly_territory;
        const used = new Set(), actions = [], notes = [];
        const slots = () => maxNew - actions.length;
        const activeCap = (forces.activeGroups || []).filter(g => (g.mission || []).includes('CAP')).length;

        const pick = (task, lat, lon, n, keep) => {
            if (forbidden.has(task)) return null;
            const c = (forces.availableUnits || []).filter(u => !used.has(u.name) &&
                (u.missions || []).some(m => m.toUpperCase() === task) && (!keep || keep(u)));
            if (!c.length) return null;
            c.sort((a, b) => dist(a.lat, a.lon, lat, lon) - dist(b.lat, b.lon, lat, lon));
            const first = c[0];
            const same = c.filter(u => u.type === first.type && u.airbase === first.airbase);
            return same.slice(0, first.category === 'Air' ? 2 : n);
        };

        // Border CAPs never take the last interceptor flight
        const interceptPool = (forces.availableUnits || []).filter(u => (u.missions || []).some(m => m.toUpperCase() === 'INTERCEPT')).length;
        const spare = u => interceptPool > 2 || !(u.missions || []).some(m => m.toUpperCase() === 'INTERCEPT');

        const commit = us => us.forEach(u => used.add(u.name));
        const release = us => us.forEach(u => used.delete(u.name));
        const push = (task, us, tgt) => {
            commit(us);
            actions.push({ action_type: 'new', task, unit_names: us.map(u => u.name),
                target_area: { lat: tgt.lat, long: tgt.lon }, target_name: tgt.name, reference_entity: tgt.ref, rationale: tgt.why, cap: tgt.cap,
                supply_for: tgt.supplyFor });
        };
        const near = (g, classes, km) => (forces.enemyGroups || [])
            .filter(e => classes.has(e.threat) && dist(e.lat, e.lon, g.lat, g.lon) <= km);

        // Goal state helpers
        const working = (g, task) => (g.assignments || []).some(a => a.task === task);
        const paused = (g, task) => {
            const lost = (g.history || []).filter(h => h.task === task && h.result === 'lost' && now - h.at < LOSS_WINDOW_MS).length;
            if (lost < MAX_RECENT_LOSSES) return false;
            notes.push(`${task} for ${g.name} paused after repeated losses`);
            return true;
        };

        // 1. Intercept the most dangerous intruder inside our territory
        const intruders = (forces.enemyGroups || [])
            .filter(e => e.category === 'Air' && AIR_THREATS.has(e.threat) && inFriendly(e.lat, e.lon) &&
                !(this.intercepted[e.name] !== undefined && this.cycle - this.intercepted[e.name] < 6))
            .sort((a, b) => b.threat_score - a.threat_score);
        if (intruders.length && slots() > 0) {
            const e = intruders[0];
            const us = pick('INTERCEPT', e.lat, e.lon, 2);
            if (us) { push('INTERCEPT', us, { name: `intruder-${e.name}`, lat: e.lat, lon: e.lon, ref: e.name, why: `Intruder ${e.threat} inside our territory` }); this.intercepted[e.name] = this.cycle; }
        }

        // 2. Border CAPs (replaces the old single HOME_DEFENSE CAP)
        this._borderCaps(ctx, { now, dist, slots, pick, push, actions, notes, spare }); 

        // 2b. Resupply: the most urgent low base gets a transport (one per cycle, never ahead of defence)
        if (ctx.logistics && slots() > 0) {
            const req = ctx.logistics.requests(now)[0];
            if (req) {
                const us = pick('TRANSPORT_LOGISTICS', req.lat, req.lon, 1);
                if (us) push('TRANSPORT_LOGISTICS', us, { name: undefined, lat: req.lat, lon: req.lon, supplyFor: req.name, why: `Resupply ${req.name} (${req.level}, ${req.pct}%)` });
                else notes.push(`no TRANSPORT_LOGISTICS asset for ${req.name}`);
            }
        }

        // 3. Goals by priority (locked, completed and posture-forbidden goals are already filtered out)
        const goals = actionableGoals(targets, posture, 6);

        for (const g of goals) {
            if (slots() <= 0) break;
            const tgt = { name: g.name, lat: g.lat, lon: g.lon };
            const friendly = inFriendly(g.lat, g.lon);

            if (g.type === 'csar') {
                if (working(g, 'CSAR') || paused(g, 'CSAR')) continue;
                const us = pick('CSAR', g.lat, g.lon, 1);
                if (us) push('CSAR', us, { ...tgt, ref: g.name.replace(/^csar-/, ''), why: 'Rescue downed pilot' });
                else notes.push(`no CSAR asset for ${g.name}`);

            } else if (g.type === 'enemy-csar') {
                if (working(g, 'CAS') || paused(g, 'CAS')) continue;
                const us = pick('CAS', g.lat, g.lon, 2);
                if (us) push('CAS', us, { ...tgt, why: 'Destroy downed enemy pilot' });

            } else if (g.type === 'strike' || g.type === 'bm_depot') {
                if (working(g, 'STRIKE') || paused(g, 'STRIKE')) continue;      // a package is already on its way
                // Escort only if nobody is covering the goal yet; a package assembling for the same goal is joined
                const needEscort = !friendly && !working(g, 'SEAD') && !working(g, 'CAP');
                if (slots() < (needEscort ? 2 : 1)) break;                      // do not let lower-priority goals jump the queue
                const strike = pick('STRIKE', g.lat, g.lon, 2);
                if (!strike) { notes.push(`no STRIKE asset for ${g.name}`); continue; }
                commit(strike);
                if (needEscort) {
                    const escortTask = near(g, new Set(['SAM']), 50).length ? 'SEAD' : 'CAP';
                    const escort = pick(escortTask, g.lat, g.lon, 2);
                    if (!escort) { release(strike); notes.push(`no ${escortTask} escort for ${g.name}`); continue; }
                    push(escortTask, escort, { ...tgt, why: `${escortTask} for the strike package` });
                }
                push('STRIKE', strike, { ...tgt, why: 'Destroy static high-value target' });

            } else if (g.type === 'conquer') {
                const groundThreat = near(g, GROUND_THREATS, 25).length > 0;
                // 1) air superiority, 2) ASSAULT while there is ground resistance, 3) infantry once the zone is clear
                if (activeCap === 0 && !working(g, 'CAP') && !actions.some(a => a.task === 'CAP')) {
                    const us = pick('CAP', g.lat, g.lon, 2);
                    if (us) { push('CAP', us, { ...tgt, why: 'Air superiority before the ground advance' }); continue; }
                }
                if (groundThreat) {
                    if (working(g, 'ASSAULT') || paused(g, 'ASSAULT')) continue;
                    const us = pick('ASSAULT', g.lat, g.lon, 2);
                    if (us) push('ASSAULT', us, { ...tgt, why: 'Clear enemy ground resistance' });
                    else notes.push(`no ASSAULT asset for ${g.name}`);
                    continue;
                }
                // Zone clear: an assault group already sitting in it holds it (the monitor counts any friendly ground unit)
                if (working(g, 'ASSAULT') || working(g, 'TRANSPORT_TROOPS') || paused(g, 'TRANSPORT_TROOPS')) continue;
                const us = pick('TRANSPORT_TROOPS', g.lat, g.lon, 1);
                if (us) push('TRANSPORT_TROOPS', us, { ...tgt, why: 'Deploy occupying infantry' });
                else notes.push(`no TRANSPORT_TROOPS asset for ${g.name}`);

            } else if (g.type === 'border_crossing' || g.type === 'deploy_infantry' || g.type === 'resupply') {
                const task = g.type === 'resupply' ? 'TRANSPORT_LOGISTICS' : 'TRANSPORT_TROOPS';
                if (working(g, task) || paused(g, task)) continue;
                const us = pick(task, g.lat, g.lon, 1);
                if (us) push(task, us, { ...tgt, why: g.type === 'resupply' ? 'Resupply' : 'Secure position with infantry' });
                else notes.push(`no ${task} asset for ${g.name}`);
            }
        }

        const mission_log = actions.length
            ? `Rule-based HQ: ${actions.map(a => `${a.task}${a.target_name ? ' -> ' + a.target_name : ''}`).join('; ')}.` + (notes.length ? ' Gaps: ' + notes.join('; ') + '.' : '')
            : 'Rule-based HQ: situation nominal, no new orders.' + (notes.length ? ' Gaps: ' + notes.join('; ') + '.' : '');
        return { mission_log, actions };
        
    }

    _budget(level, cfg) {
        const b = { NONE: cfg.budgetNone, GREEN: cfg.peacetimeCaps, YELLOW: cfg.budgetYellow, RED_HOLD: cfg.budgetHold, RED_WAR: cfg.budgetWar };
        return b[level] ?? cfg.budgetNone;
    }

    _sectors(ctx, cfg) {
        let sectors = ctx.sectors;
        if (!Array.isArray(sectors)) {
            const geo = Object.fromEntries(Object.keys(GEO).map(k => [k, cfg[k]]));
            sectors = computeSectors(ctx.territory.border, ctx.enemyBorder, geo);
        }
        const sig = JSON.stringify(sectors.map(s => [s.id, s.station, s.zone.length]));
        if (sig !== this._sectorCache.sig) {
            this._sectorCache = { sig, sectors };
            this.sectorState = {};
            this.deniedNoted.clear();
            this._noSectorNoted = false;
            logger.info(`[borderCap] ${sectors.length} sector(s): ` +
                sectors.map(s => `${s.id} ${s.lengthKm}km hdg ${s.heading} leg ${s.leg_nm}nm @${s.station.lat},${s.station.lon}`).join(' | '));
        }
        return sectors;
    }

    _enemyBases(ctx) {
        const code = ctx.side === 'red' ? 2 : 1;                       // DCS coalition ids: red = 1, blue = 2
        return (ctx.airbases || []).filter(b => b.coalition === code ||
            ((b.coalition !== 1 && b.coalition !== 2) && ctx.enemyBorder && pointInBorder(b.lat, b.lon, ctx.enemyBorder)));
    }

    _borderCaps(ctx, h) {
        const { forces, territory, posture } = ctx;
        const user = (ctx.opts && ctx.opts.borderCap) || {};
        const cfg = { ...BORDER_CAP_DEFAULTS, ...user, weights: { ...BORDER_CAP_DEFAULTS.weights, ...(user.weights || {}) } };
        const level = (posture && posture.level) || 'NONE';
        const sectors = this._sectors(ctx, cfg);
        if (!sectors.length) {
            this.sectorStatus = {};
            if (!this._noSectorNoted) {
                this._noSectorNoted = true;
                h.notes.push('no active border sectors (borders not adjacent, or enemy border unknown): no border CAPs');
            }
            return;
        }

        const now = h.now, w = cfg.weights;
        const budget = this._budget(level, cfg);
        const air = (forces.enemyGroups || []).filter(e => e.category === 'Air' && AIR_THREATS.has(e.threat));
        const sams = cfg.samAware ? (forces.enemyGroups || []).filter(e => e.threat === 'SAM') : [];
        const bases = this._enemyBases(ctx);
        const goals = ((ctx.targets && ctx.targets.targets) || []).filter(g => !g.locked);
        const capGroups = (forces.activeGroups || []).filter(g => (g.mission || []).some(m => String(m).toUpperCase() === 'CAP'));

        const rows = sectors.map(s => {
            const st = this.sectorState[s.id] || (this.sectorState[s.id] =
                { hits: 0, minDist: Infinity, contactAt: 0, launchedAt: 0, reactive: false, launched: false });

            // Reactive trigger: military air contacts near this sector, confirmed over several cycles and approaching
            const near = air.map(e => h.dist(e.lat, e.lon, s.station.lat, s.station.lon)).filter(d => d <= cfg.reactKm);
            const minDist = near.length ? Math.min(...near) : Infinity;
            const closing = minDist <= cfg.reactNearKm || minDist < st.minDist - cfg.reactClosingKm;
            st.hits = near.length ? st.hits + 1 : 0;
            const confirmed = st.hits >= cfg.reactConfirmCycles && closing;
            st.minDist = minDist;
            if (confirmed) st.contactAt = now;

            // Coverage: a CAP already on station, or one launched recently (climb-out)
            let group = null, bd = cfg.coverKm;
            capGroups.forEach(g => { const d = h.dist(g.lat, g.lon, s.station.lat, s.station.lon); if (d <= bd) { bd = d; group = g; } });
            const pending = now - st.launchedAt < cfg.pendingMs;
            const covered = !!group || pending;
            if (!covered) st.launched = false;

            // Known SAM envelopes
            const sam = sams.find(e => { const r = samRangeKm(e.unit_type) * cfg.samMargin; return s.path.some(p => h.dist(e.lat, e.lon, p.lat, p.lon) <= r); });
            if (sam && !this.deniedNoted.has(s.id)) {
                this.deniedNoted.add(s.id);
                h.notes.push(`${s.id} denied: station inside the envelope of ${sam.name} (${sam.unit_type || 'SAM'})`);
            }

            // Priority score
            const baseKm = bases.length ? Math.min(...bases.map(b => h.dist(b.lat, b.lon, s.station.lat, s.station.lon))) : null;
            const airbaseTerm = baseKm === null ? 0 : 100 / (1 + baseKm / 60);
            const goalTerm = Math.min(50, goals.filter(g => h.dist(g.lat, g.lon, s.station.lat, s.station.lon) <= 60)
                .reduce((a, g) => a + (g.priority || 1) * 5, 0));
            const contactTerm = confirmed ? 60 : (minDist < Infinity ? 25 : 0);
            const lengthTerm = Math.min(1, s.lengthKm / (cfg.maxLegNm * 1.852)) * 10;
            const score = w.airbase * airbaseTerm + w.goal * goalTerm + w.contact * contactTerm + w.length * lengthTerm;

            return { s, st, group, covered, denied: !!sam, confirmed, score };
        }).sort((a, b) => b.score - a.score);

        // Sectors we want covered: the top ones by budget, plus any with a recent confirmed contact
        const wanted = new Set(rows.filter(r => !r.denied).slice(0, budget).map(r => r.s.id));
        rows.forEach(r => { if (r.st.contactAt && now - r.st.contactAt < cfg.standDownMs) wanted.add(r.s.id); });

        // Launch
        let covered = rows.filter(r => r.covered).length;
        let reactiveCovered = rows.filter(r => r.covered && r.st.reactive).length;
        for (const r of rows) {
            if (r.covered || r.denied) continue;
            if (h.slots() <= 0) break;
            const budgetOk = covered < budget;
            const reactiveOk = r.confirmed && reactiveCovered < cfg.reactiveMax;
            if (!budgetOk && !reactiveOk) continue;

            const us = h.pick('CAP', r.s.station.lat, r.s.station.lon, 2, h.spare);
            if (!us) { h.notes.push(`no CAP reserve for ${r.s.id}`); break; }
            h.push('CAP', us, {
                name: r.s.id, lat: r.s.station.lat, lon: r.s.station.lon,
                why: budgetOk ? `Border CAP (${level} posture)` : 'Reactive border CAP: confirmed air contacts approaching',
                cap: { heading: r.s.heading, leg_nm: r.s.leg_nm, altitude_ft: 22000 + (r.s.index % 3) * 2000, zone: r.s.zone }
            });
            Object.assign(r.st, { launchedAt: now, launched: true, reactive: !budgetOk });
            covered++;
            r.covered = true;
            if (!budgetOk) reactiveCovered++;
            logger.info(`[borderCap] launching ${r.s.id} (score ${Math.round(r.score)}, ${budgetOk ? 'budget' : 'reactive'})`);
        }

        // Stand down: only in non-war postures, only CAPs we launched, only after a minimum time on station
        if (level !== 'RED_WAR' && level !== 'RED_HOLD') {
            rows.forEach(r => {
                if (!r.group || !r.st.launched || wanted.has(r.s.id) || this.stoodDown.has(r.group.name)) return;
                if (now - r.st.launchedAt < cfg.minOnStationMs) return;
                this.stoodDown.add(r.group.name);
                h.actions.push({ action_type: 'existing', task: 'RTB', group_name: r.group.name, rationale: `Stand down ${r.s.id}: no confirmed threat` });
            });
        }

        this.sectorStatus = Object.fromEntries(rows.map(r => [r.s.id, {
            score: Math.round(r.score), covered: r.covered, denied: r.denied, wanted: wanted.has(r.s.id),
            confirmed: r.confirmed, reactive: !!r.st.reactive, group: r.group ? r.group.name : null, level
        }]));
    }
}

module.exports = RuleCommander;