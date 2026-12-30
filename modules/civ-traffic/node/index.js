const fs = require('fs');
const path = require('path');

const quote = v => '"' + String(v).replace(/\\/g, '\\\\').replace(/"/g, '\\"').replace(/\r?\n/g, '\\n') + '"';
const list = a => `{${(a || []).map(quote).join(', ')}}`;

module.exports = ctx => {
    const extractor = require('./extractor.js')(ctx.lua);
    const catalogPath = () => path.join(ctx.dataDir, 'civil_aircrafts.json');
    const readCatalog = () => JSON.parse(fs.readFileSync(catalogPath(), 'utf8'));

    ctx.handle('extract-templates', async () => {
        const miz = await ctx.pickMiz('Select Civilian Master .miz');
        if (!miz) return { success: false, error: 'Cancelled' };
        try {
            fs.mkdirSync(ctx.dataDir, { recursive: true });
            const count = extractor.extractFromMaster(miz, catalogPath());
            ctx.logger.info(`Extracted civ templates for ${count} airframes to ${catalogPath()}`);
            return { success: true, count, fileName: path.basename(catalogPath()) };
        } catch (err) {
            ctx.logger.error(`Civ extraction failed: ${err.message}`);
            return { success: false, error: err.message };
        }
    });

    // Light catalog for the UI (no Lua templates)
    ctx.handle('get-catalog', async () => {
        try {
            if (!fs.existsSync(catalogPath())) return { success: true, catalog: {} };
            const catalog = {};
            for (const [airframe, info] of Object.entries(readCatalog())) {
                catalog[airframe] = {
                    category: info.category,
                    liveries: Object.entries(info.liveries || {})
                        .map(([id, l]) => ({ id, country: l.country, coalition: l.coalition, unitCount: l.unitCount }))
                        .sort((a, b) => a.id.localeCompare(b.id))
                };
            }
            return { success: true, catalog };
        } catch (err) {
            ctx.logger.error(`Failed to read civilian catalog: ${err.message}`);
            return { success: false, error: err.message };
        }
    });

    function templates(selection) {
        let catalog = {};
        if (selection.length) {
            try { catalog = readCatalog(); } catch (err) { ctx.logger.warn(`Could not read civilian catalog: ${err.message}`); }
        }
        const out = [];
        for (const key of selection) {
            const sep = key.indexOf('::');
            if (sep === -1) continue;
            const info = catalog[key.slice(0, sep)];
            const entry = info && info.liveries && info.liveries[key.slice(sep + 2)];
            if (!entry || !entry.template) { ctx.logger.warn(`Civilian template not found, skipped: ${key}`); continue; }
            out.push({ name: `CIV_GEN_${String(out.length + 1).padStart(3, '0')}`, originalName: entry.groupName, template: entry.template });
        }
        return out;
    }

    return {
        inject(settings) {
            // defaults in case the settings pane did not load
            const s = { civZone: 'CIV_ZONE', civInit: 5, civMax: 20, civMinDistMeters: 185200, ...settings };
            const groups = s.moduleCiv ? templates(s.civSelection || []) : [];
            const names = s.moduleCiv ? groups.map(g => g.name) : s.civTemplates;
            const values = `
-- Civilian Traffic
MODULE_CIV_TRAFFIC = ${s.moduleCiv ? 'true' : 'false'}
CIV_TEMPLATES = ${list(names)}
CIV_SELECTION = ${list(s.civSelection)}
CIV_ZONE_PREFIX = "${s.civZone}"
CIV_INIT_FLIGHTS = ${s.civInit}
CIV_MAX_FLIGHTS = ${s.civMax}
CIV_MIN_DIST_METERS = ${s.civMinDistMeters}
CIV_ALLOWED_AIRBASES = ${list(s.civAirbases)}
`;
            const luaFiles = s.moduleCiv
                ? [{ name: 'aem-mod-civ-traffic.lua', content: fs.readFileSync(path.join(ctx.dir, 'lua', 'civ.lua'), 'utf8') }]
                : [];
            return { values, luaFiles, neutralGroups: groups };
        },

        readSettings(luaText) {
            const get = (k, re) => { const m = luaText.match(new RegExp(`${k}\\s*=\\s*${re}`)); return m ? m[1] : null; };
            const num = k => { const v = get(k, '(\\d+)'); return v === null ? null : parseInt(v, 10); };
            const arr = k => (get(k, '\\{([^}]+)\\}') || '').split(',').map(x => x.trim().replace(/"/g, '')).filter(Boolean);
            const block = luaText.match(/CIV_SELECTION\s*=\s*\{((?:[^}"]|"(?:[^"\\]|\\.)*")*)\}/);
            const civSelection = block ? [...block[1].matchAll(/"((?:[^"\\]|\\.)*)"/g)].map(m => m[1].replace(/\\(["\\])/g, '$1')) : [];
            const enabled = get('MODULE_CIV_TRAFFIC', '(true|false)');
            return {
                moduleCiv: enabled === null ? null : enabled === 'true',
                civTemplates: arr('CIV_TEMPLATES'), civSelection, civAirbases: arr('CIV_ALLOWED_AIRBASES'),
                civZone: get('CIV_ZONE_PREFIX', '"([^"]+)"'),
                civInit: num('CIV_INIT_FLIGHTS'), civMax: num('CIV_MAX_FLIGHTS'), civMinDistMeters: num('CIV_MIN_DIST_METERS')
            };
        }
    };
};
