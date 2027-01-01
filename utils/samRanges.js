const RANGES = [
    [/fps-117|1l13|55g6/i, 0],   // early warning radars: no missiles
    [/s-200|s_200|sa-5/i, 240],
    [/s-300|5p85|48n6|sa-10|sa-20/i, 120],
    [/patriot/i, 90],
    [/s_75|s-75|volhov|sa-2/i, 45],
    [/buk|9a310|sa-11|sa-17/i, 40],
    [/hawk/i, 40],
    [/kub|2p25|sa-6|s-125|5p73|sa-3|nasams/i, 25],
    [/\btor\b|9a331|\bosa\b|9k33|sa-15|sa-8/i, 12],
    [/roland/i, 8],
    [/rapier|igla|strela|manpad|sa-9|sa-13/i, 6]
];
const DEFAULT_KM = 40;   // unknown type

function samRangeKm(unitType) {
    const t = String(unitType || '');
    const hit = RANGES.find(([re]) => re.test(t));
    return hit ? hit[1] : DEFAULT_KM;
}

module.exports = { samRangeKm };