// Loads <root>/<id>/module.json and gives each module its own context.
const fs = require('fs');
const path = require('path');
const { pathToFileURL } = require('url');

const CORE_API = 1;

// roots: built-in modules first, then user-installed ones. A built-in id cannot be replaced.
function loadModules(roots, base) {
    const loaded = [];
    const found = [].concat(roots).filter(r => fs.existsSync(r)).flatMap((root, i) =>
        fs.readdirSync(root, { withFileTypes: true }).filter(e => e.isDirectory())
            .map(e => ({ id: e.name, dir: path.join(root, e.name), external: i > 0 })).sort((a, b) => a.id.localeCompare(b.id)));
    for (const { id, dir, external } of found) {
        try {
            if (loaded.some(m => m.manifest.id === id)) throw new Error('a module with this id is already loaded');
            const manifest = JSON.parse(fs.readFileSync(path.join(dir, 'module.json'), 'utf8'));
            if (manifest.id !== id) throw new Error('manifest id must match the folder name');
            if (String(manifest.coreApi).split('.')[0] !== String(CORE_API)) throw new Error(`needs core API ${manifest.coreApi}`);
            const dataRoot = external ? dir : base.app.isPackaged ? process.resourcesPath : path.join(__dirname, '..');
            const ctx = {
                ...base.host,      // ui, aiLog, sendOrders, adjustThreat, forces
                saveState: data => base.saveState(manifest.stateKey || id, data),
                logger: base.logger,
                lua: base.lua,
                dir,
                dataDir: path.join(dataRoot, manifest.dataDir || path.join('module-data', id)),
                handle: (channel, fn) => base.ipcMain.handle(`mod:${id}:${channel}`, (event, ...args) => fn(...args)),
                pickMiz: async title => {
                    const r = await base.dialog.showOpenDialog(base.getMainWindow(), {
                        title, properties: ['openFile'], filters: [{ name: 'DCS Mission Files', extensions: ['miz'] }]
                    });
                    return r.canceled ? null : r.filePaths[0];
                }
            };
            loaded.push({ manifest, dir, api: require(path.join(dir, manifest.main))(ctx) });
            base.logger.info(`[modules] loaded ${id} ${manifest.version}`);
        } catch (err) {
            base.logger.error(`[modules] ${id} not loaded: ${err.message}`);
        }
    }

    return {
        list: () => loaded.map(m => m.manifest),
        service: id => { const m = loaded.find(x => x.manifest.id === id); return m ? m.api.service : null; },
        // Lifecycle and DCS hooks: a failing module never stops the others
        emit(hook, ...args) {
            for (const { manifest, api } of loaded) {
                try { if (api[hook]) api[hook](...args); }
                catch (err) { base.logger.error(`[modules] ${manifest.id}.${hook}: ${err.message}`); }
            }
        },
        loadState(read) {
            for (const { manifest, api } of loaded) if (api.loadState) api.loadState(read(manifest.stateKey || manifest.id));
        },
        mapData: side => Object.assign({}, ...loaded.map(m => (m.api.mapData ? m.api.mapData(side) : {}))),
        ui: () => loaded.filter(m => m.manifest.ui).map(({ manifest, dir }) => {
            const file = f => path.join(dir, f);
            return {
                id: manifest.id,
                before: manifest.ui.before,
                nav: fs.readFileSync(file(manifest.ui.nav), 'utf8'),
                html: fs.readFileSync(file(manifest.ui.html), 'utf8'),
                script: pathToFileURL(file(manifest.ui.script)).href
            };
        }),
        inject(settings) {
            const out = { values: '', luaFiles: [], neutralGroups: [] };
            for (const { api } of loaded) {
                const r = (api.inject && api.inject(settings)) || {};
                out.values += r.values || '';
                out.luaFiles.push(...(r.luaFiles || []));
                out.neutralGroups.push(...(r.neutralGroups || []));
            }
            return out;
        },
        readSettings: luaText => Object.assign({}, ...loaded.map(m => (m.api.readSettings ? m.api.readSettings(luaText) : {})))
    };
}

// Copies a module folder into the user modules folder. It is loaded on the next start.
function installModule(source, userRoot) {
    const manifest = JSON.parse(fs.readFileSync(path.join(source, 'module.json'), 'utf8'));
    if (!/^[a-z0-9-]+$/.test(manifest.id || '')) throw new Error('invalid module id');
    if (String(manifest.coreApi).split('.')[0] !== String(CORE_API)) throw new Error(`needs core API ${manifest.coreApi}`);
    const target = path.join(userRoot, manifest.id);
    fs.rmSync(target, { recursive: true, force: true });
    fs.cpSync(source, target, { recursive: true, filter: f => !['.git', 'node_modules'].includes(path.basename(f)) });
    return manifest;
}

module.exports = { loadModules, installModule, CORE_API };
