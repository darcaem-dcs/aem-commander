// Single source of truth for threat posture rules (used by threatAnalysis, briefBuilder, orderValidator and GoalManager).
//
// A goal declares the LOWEST posture from which it may be pursued: posture = green | yellow | red
// (zone property or plan override). Legacy peacetime=true means "green", peacetime=false means "red".
// On top of that, a goal is only actionable if at least one task that can achieve it is not forbidden by the posture.

const OFFENSIVE = ['STRIKE', 'SEAD', 'CAS', 'ASSAULT', 'FIRE_SUPPORT', 'BALLISTIC'];

const FORBIDDEN = {
    NONE: [],
    GREEN: [...OFFENSIVE],
    YELLOW: ['STRIKE', 'ASSAULT', 'FIRE_SUPPORT', 'BALLISTIC'],
    RED_HOLD: [...OFFENSIVE, 'TRANSPORT_TROOPS', 'TRANSPORT_LOGISTICS'],
    RED_WAR: []
};

const LEVEL_RANK = { GREEN: 1, YELLOW: 2, RED_HOLD: 3, RED_WAR: 3 };
const MIN_RANK = { green: 1, yellow: 2, red: 3 };
const LEVEL_OF_MIN = { green: 'GREEN', yellow: 'YELLOW', red: 'RED_WAR' };

// Tasks that can actually achieve each goal type (support tasks like CAP / SEAD / ESCORT do not count)
const PRIMARY_TASKS = {
    strike: ['STRIKE'],
    bm_depot: ['STRIKE', 'BALLISTIC'],
    conquer: ['ASSAULT', 'TRANSPORT_TROOPS'],
    border_crossing: ['ASSAULT', 'TRANSPORT_TROOPS'],
    deploy_infantry: ['TRANSPORT_TROOPS'],
    resupply: ['TRANSPORT_LOGISTICS'],
    csar: ['CSAR'],
    'enemy-csar': ['CAS', 'STRIKE']
};

const normalizeMinPosture = v => {
    const s = String(v === undefined || v === null ? '' : v).trim().toLowerCase();
    return MIN_RANK[s] ? s : null;
};

const minPostureOf = goal => normalizeMinPosture(goal && goal.minPosture) || (goal && goal.peacetime ? 'green' : 'red');

// Is the goal actionable under the given posture level (NONE / GREEN / YELLOW / RED_HOLD / RED_WAR)?
function goalAllowed(goal, level) {
    if (!level || level === 'NONE') return true;
    if ((LEVEL_RANK[level] || 3) < MIN_RANK[minPostureOf(goal)]) return false;
    const primary = PRIMARY_TASKS[goal.type];
    if (!primary) return true;
    const forbidden = FORBIDDEN[level] || [];
    return primary.some(t => !forbidden.includes(t));
}

// Lowest level at which the goal is really actionable (may be higher than its declared minimum)
function firstActionableLevel(goal) {
    return ['GREEN', 'YELLOW', 'RED_WAR'].find(l => goalAllowed(goal, l)) || 'RED_WAR';
}

module.exports = { OFFENSIVE, FORBIDDEN, LEVEL_RANK, MIN_RANK, LEVEL_OF_MIN, PRIMARY_TASKS, normalizeMinPosture, minPostureOf, goalAllowed, firstActionableLevel };