const fs = require('fs');
const path = require('path');
const LogisticsManager = require('./logisticsManager.js');
const LogisticsBoard = require('./logisticsBoard.js');

module.exports = ctx => {
    const ui = (m, t) => ctx.ui(m, t, 'logistics');
    const manager = new LogisticsManager({ ui, aiLog: ctx.aiLog, save: ctx.saveState });
    const board = new LogisticsBoard({
        logistics: manager, ui, threat: ctx.adjustThreat,
        send: (side, missions) => ctx.sendOrders(side, [{ action_type: 'logistics_board', side, missions }])
    }, { sides: ['red', 'blue'] });   // singleplayer: put only your coalition here, e.g. ['blue']

    return {
        service: manager,     // used by the commander
        inject: (s = {}) => ({
            values: `
-- Logistics (player transport missions)
LOG_TROOPS_ENABLED = ${s.logTroops !== false}
LOG_CARGO_ENABLED = ${s.logCargo !== false}
LOG_CARGO_MIN_KG = ${Number(s.logMinKg) || 400}
LOG_CARGO_MAX_KG = ${Number(s.logMaxKg) || 1000}
`,
            luaFiles: [{ name: 'aem-mod-logistics.lua', content: fs.readFileSync(path.join(ctx.dir, 'lua', 'logistics.lua'), 'utf8') }]
        }),
        readSettings(lua) {
            const get = k => { const m = lua.match(new RegExp(`${k}\\s*=\\s*(true|false|\\d+)`)); return m ? JSON.parse(m[1]) : null; };
            return { logTroops: get('LOG_TROOPS_ENABLED'), logCargo: get('LOG_CARGO_ENABLED'), logMinKg: get('LOG_CARGO_MIN_KG'), logMaxKg: get('LOG_CARGO_MAX_KG') };
        },
        loadState: saved => manager.loadSaved(saved),
        reset() { manager.reset(); board.reset(); },
        onTick(now) {
            manager.tick(now);
            ['red', 'blue'].forEach(s => { const f = ctx.forces(s); if (f) manager.sync(s, f); });
            board.update(now);
        },
        onAirbases: list => manager.ingestAirbases(list),
        onOrdersSent: (side, actions) => manager.noteOrders(side, actions),
        onDcsEvent(side, ev) {
            switch (ev.type) {
                case 'logistics_config': board.configure(ev); break;
                case 'logistics_delivered':
                    if (ev.missionId) board.onDelivered(side, ev);                              // the pilot, F10 board
                    else if (manager.deliver(side, ev.airbase)) board.supersede(side, ev.airbase);  // AI transport
                    break;
                case 'logistics_accepted': board.onAccepted(side, ev); break;
                case 'logistics_loaded': board.onLoaded(side, ev); break;
                case 'logistics_ended': board.onEnded(side, ev); break;
                case 'player_sortie': manager.chargePlayerSortie(side, ev.airbase); break;
            }
        },
        mapData: side => ({ logistics: manager.snapshot(side), logisticsMissions: board.snapshot(side) })
    };
};
