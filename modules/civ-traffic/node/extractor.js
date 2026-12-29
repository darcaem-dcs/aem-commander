const fs = require('fs');
const AdmZip = require('adm-zip');

// Builds the civilian catalog from a master .miz. lua = the core's Lua table readers
module.exports = lua => ({
    extractFromMaster(mizPath, outputPath) {
        const zip = new AdmZip(mizPath);
        const missionEntry = zip.getEntry('mission');
        if (!missionEntry) throw new Error("Invalid .miz file (no mission file found).");

        const missionText = zip.readAsText(missionEntry, 'utf8');

        // Localized names (DictKey_...) live in the dictionary file
        const dictEntry = zip.getEntry('l10n/DEFAULT/dictionary');
        const dictText = dictEntry ? zip.readAsText(dictEntry, 'utf8') : '';

        const aircraft = this.parseMission(missionText, dictText);

        fs.writeFileSync(outputPath, JSON.stringify(aircraft, null, 4));
        return Object.keys(aircraft).length;
    },

    parseMission(missionText, dictText = '') {
        const dict = lua.parseDictionary(dictText);

        const rootStart = missionText.indexOf('{');
        if (rootStart === -1) throw new Error("Invalid mission file.");
        const root = missionText.substring(rootStart);

        const coalitions = lua.getTopLevelField(root, 'coalition');
        if (!coalitions) throw new Error("Invalid mission file (no coalition table found).");

        const result = {};

        for (const side of ['red', 'blue', 'neutrals']) {
            const sideBlock = lua.getTopLevelField(coalitions, side);
            if (!sideBlock) continue;

            const countries = lua.getTopLevelField(sideBlock, 'country');
            if (!countries) continue;

            for (const countryBlock of lua.getChildTables(countries)) {
                const country = lua.getTopLevelField(countryBlock, 'name') || 'Unknown';
                const countryId = parseInt(lua.getTopLevelField(countryBlock, 'id'), 10);

                for (const category of ['plane', 'helicopter']) {
                    const categoryBlock = lua.getTopLevelField(countryBlock, category);
                    if (!categoryBlock) continue;

                    const groups = lua.getTopLevelField(categoryBlock, 'group');
                    if (!groups) continue;

                    for (const groupBlock of lua.getChildTables(groups)) {
                        this.addGroup(result, groupBlock, { side, country, countryId, category }, dict);
                    }
                }
            }
        }

        return result;
    },

    addGroup(result, groupBlock, info, dict) {
        const rawName = lua.getTopLevelField(groupBlock, 'name') || '';
        const groupName = dict[rawName] !== undefined ? dict[rawName] : rawName;

        const unitsBlock = lua.getTopLevelField(groupBlock, 'units');
        if (!unitsBlock) return;

        const units = lua.getChildTables(unitsBlock);
        if (units.length === 0) return;

        // Airframe and livery are taken from the first unit of the group
        const airframe = lua.getTopLevelField(units[0], 'type');
        if (!airframe) return;
        const livery = lua.getTopLevelField(units[0], 'livery_id') || 'default';

        if (!result[airframe]) result[airframe] = { category: info.category, liveries: {} };

        // Keep the first group found for each airframe/livery pair
        if (result[airframe].liveries[livery]) return;

        // Resolve localized names (group, units, waypoints) so the template is self-contained
        const template = groupBlock.replace(
            /(\["name"\]\s*=\s*")(DictKey_[A-Za-z0-9_]+)(")/g,
            (m, pre, key, post) => pre + (dict[key] !== undefined ? dict[key] : key) + post
        );

        result[airframe].liveries[livery] = {
            groupName,
            coalition: info.side,
            country: info.country,
            countryId: info.countryId,
            unitCount: units.length,
            lateActivation: lua.getTopLevelField(groupBlock, 'lateActivation') === 'true',
            template
        };
    }
});
