// Logistics settings pane (renderer)
(() => {
    const el = id => document.getElementById(id);
    const kg = (id, def) => Math.min(5000, Math.max(100, parseInt(el(id).value, 10) || def));

    window.AEM_UI.register({
        collect() {
            const a = kg('logMinKg', 400), b = kg('logMaxKg', 1000);
            return { logTroops: el('logTroops').checked, logCargo: el('logCargo').checked, logMinKg: Math.min(a, b), logMaxKg: Math.max(a, b) };
        },
        apply(s) {
            el('logTroops').checked = s.logTroops !== false;
            el('logCargo').checked = s.logCargo !== false;
            el('logMinKg').value = s.logMinKg || 400;
            el('logMaxKg').value = s.logMaxKg || 1000;
        }
    });
})();
