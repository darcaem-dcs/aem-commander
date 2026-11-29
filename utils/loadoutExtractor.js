const fs = require('fs');
const AdmZip = require('adm-zip');
const CivExtractor = require('./civExtractor.js'); // reuse the Lua table helpers

const PREFIX = 'AEM_LOADOUT__';
// Fallback for names that use a single "_" (e.g. "AEM_LOADOUT__Mi-24V_CAS")
const KNOWN_ROLES = [
    'INTERCEPT', 'CAP', 'SEAD', 'CAS', 'STRIKE', 'ANTI-SHIP', 'ESCORT', 'CSAR', 'ASSAULT',
    'TRANSPORT_TROOPS', 'TRANSPORT_LOGISTICS', 'TRANSPORT', 'FIRE_SUPPORT', 'BALLISTIC', 'RUNWAY'
];

class LoadoutExtractor {

    // "AEM_LOADOUT__F-16C_50__CAS-1" -> "CAS"   |   "AEM_LOADOUT__Mi-24V_CAS" -> "CAS"
    static parseRole(name) {
        if (!name.startsWith(PREFIX)) return null;
        const rest = name.substring(PREFIX.length);
        const parts = rest.split('__');
        let role = parts.pop().trim();
        if (parts.length === 0) {
            const m = role.match(new RegExp(`(?:^|_)(${KNOWN_ROLES.join('|')})(?:-\\d+)?$`));
            if (m) role = m[1];
        }
        role = role.replace(/-\d+$/, '');          // unit suffix: CAS-1, CAS-2...
        return role || null;
    }

    /**
     * Given the table that owns ["name"] = AEM_LOADOUT..., returns { airframe, payload } or null.
     * The table can be a GROUP (the loadout is in its first unit) or a UNIT.
     * Only DIRECT fields are read, so waypoints ("Turning Point") can never be mistaken for the airframe.
     */
    static readUnit(block) {
        let unit = block;
        const unitsTbl = CivExtractor.getTopLevelField(block, 'units');
        if (unitsTbl) {
            const units = CivExtractor.getChildTables(unitsTbl);
            if (units.length === 0) return null;
            unit = units[0];
        }
        const airframe = CivExtractor.getTopLevelField(unit, 'type');
        const payloadTbl = CivExtractor.getTopLevelField(unit, 'payload');
        if (!airframe || !payloadTbl) return null;
        return { airframe, payload: `["payload"] = ${payloadTbl}` };
    }

    static extractFromMaster(mizPath, outputPath) {
        const zip = new AdmZip(mizPath);
        const missionEntry = zip.getEntry('mission');
        if (!missionEntry) throw new Error("Invalid .miz file (no mission file found).");

        const missionText = zip.readAsText(missionEntry, 'utf8');
        const loadouts = {};
        const nameMappings = [];

        // 1A. Mission file directly (non-localized)
        const directRegex = /\["name"\]\s*=\s*"(AEM_LOADOUT_[^"]+)"/g;
        let match;
        while ((match = directRegex.exec(missionText)) !== null) {
            nameMappings.push({ key: match[1], name: match[1] });
        }

        // 1B. Dictionary file (localized)
        const dictEntry = zip.getEntry('l10n/DEFAULT/dictionary');
        if (dictEntry) {
            const dictText = zip.readAsText(dictEntry, 'utf8');
            const dictRegex = /\["(DictKey_[a-zA-Z0-9_]+)"\]\s*=\s*"(AEM_LOADOUT_[^"]+)"/g;
            while ((match = dictRegex.exec(dictText)) !== null) {
                nameMappings.push({ key: match[1], name: match[2] });
            }
        }

        // 2. Locate every owner table of those names
        nameMappings.forEach(mapping => {
            const role = this.parseRole(mapping.name);
            if (!role) return;

            const searchStr = `["name"] = "${mapping.key}"`;
            let nameIdx = missionText.indexOf(searchStr);

            while (nameIdx !== -1) {
                let start = -1, braces = 0;
                for (let i = nameIdx; i >= 0; i--) {
                    if (missionText[i] === '}') braces++;
                    if (missionText[i] === '{') braces--;
                    if (braces === -1) { start = i; break; }
                }
                if (start !== -1) {
                    const end = this.getClosingBraceIndex(missionText, start);
                    if (end !== -1) {
                        const info = this.readUnit(missionText.substring(start, end + 1));
                        if (info) {
                            if (!loadouts[info.airframe]) loadouts[info.airframe] = {};
                            const cur = loadouts[info.airframe][role];
                            if (!cur || cur.length < info.payload.length) loadouts[info.airframe][role] = info.payload;
                        }
                    }
                }
                nameIdx = missionText.indexOf(searchStr, nameIdx + searchStr.length);
            }
        });

        // 3. Write the dictionary to JSON
        fs.writeFileSync(outputPath, JSON.stringify(loadouts, null, 4));
        return Object.keys(loadouts).length;
    }

    static getClosingBraceIndex(text, startIndex) {
        let braces = 1, inString = false, escape = false;
        for (let i = startIndex + 1; i < text.length; i++) {
            const char = text[i];
            if (inString) {
                if (escape) escape = false;
                else if (char === '\\') escape = true;
                else if (char === '"') inString = false;
            } else {
                if (char === '"') inString = true;
                else if (char === '{') braces++;
                else if (char === '}') braces--;
            }
            if (braces === 0) return i;
        }
        return -1;
    }
}

module.exports = LoadoutExtractor;