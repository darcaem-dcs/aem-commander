// Civ Traffic settings pane (renderer)
(() => {
    const host = window.AEM_UI;

    // --- DCS AIRBASE DICTIONARY ---
    const DCS_AIRBASES = {
        "Caucasus": ["Anapa-Vityazevo", "Batumi", "Beslan", "Gelendzhik", "Gudauta", "Kobuleti", "Krasnodar-Center", "Krasnodar-Pashkovsky", "Krymsk", "Kutaisi", "Maykop-Khanskaya", "Mineralnye Vody", "Mozdok", "Nalchik", "Novorossiysk", "Senaki-Kolkhi", "Sochi-Adler", "Soganlug", "Sukhumi-Babushara", "Tbilisi-Lochini", "Vaziani"],
        "Nevada": ["Beatty", "Boulder City", "Creech", "Echo Bay", "Groom Lake", "Henderson Executive", "Jean", "Laughlin", "Lincoln County", "McCarran International", "Mesquite", "Mina", "Nellis", "North Las Vegas", "Pahute Mesa", "Tonopah", "Tonopah Test Range"],
        "Normandy": ["Abbeville Drucat", "Alderney", "Amiens-Glisy", "Argentan", "Avranches Le Val-Saint-Pere", "Azeville", "Barville", "Bazenville", "Beaumont-le-Roger", "Beauvais-Tille", "Bembridg", "Beny-sur-Mer", "Bernay Saint Martin", "Beuzeville", "Biggin Hill", "Biniville", "Broglie", "Brucheville", "Cardonville", "Carpiquet", "Chailey", "Chippelle", "Conches", "Cormeilles-en-Vexin", "Creil", "Cretteville", "Cricqueville-en-Bessin", "Deanland", "Deauville", "Detling", "Deux Jumeaux", "Dinan-Trelivan", "Dunkirk-Mardyck", "Eastchurch", "Essay", "Evreux", "Farnborough", "Fecamp-Benouville", "Flers", "Ford", "Friston", "Funtington", "Goulet", "Gravesend", "Guernsey", "Guyancourt", "Hauterive", "Hawkinge", "Headcorn", "Heathrow", "High Halden", "Holmsley South", "Jersey", "Kenley", "Lantheuil", "Lashenden", "Le Molay", "Lessay", "Lignerolles", "Longues-sur-Mer", "Lonrai", "Lymington", "Lympne", "Manston", "Maupertus", "Meautis", "Merville Calonne", "Needs Oar Point", "Northolt", "Odiham", "Orly", "Picauville", "Poix", "Ronai", "Rouen-Boos", "Rucqueville", "Saint Pierre du Mont", "Saint-Andre-de-lEure", "Saint-Aubin", "Saint-Omer Wizernes", "Saint-Pol-Bryas", "Sainte-Croix-sur-Mer", "Sainte-Laurent-sur-Mer", "Sommervieu", "Stoney Cross", "Tangmere", "Triqueville", "Villacoublay", "Vrigny", "West Malling"],
        "PersianGulf": ["Abu Dhabi Intl", "Abu Musa Island", "Al Ain Intl", "Al Dhafra AFB", "Al Maktoum Intl", "Al Minhad AFB", "Al-Bateen", "Bandar Abbas Intl", "Bandar Lengeh", "Bandar-e-Jask", "Dubai Intl", "Fujairah Intl", "Havadarya", "Jiroft", "Kerman", "Khasab", "Kish Intl", "Lar", "Lavan Island", "Liwa AFB", "Qeshm Island", "Quasoura_airport", "Ras Al Khaimah Intl", "Sas Al Nakheel", "Sharjah Intl", "Shiraz Intl", "Sir Abu Nuayr", "Sirri Island", "Tunb Island AFB", "Tunb Kochak"],
        "TheChannel": ["Abbeville Drucat", "Biggin Hill", "Detling", "Dunkirk Mardyck", "Eastchurch", "Hawkinge", "Headcorn", "High Halden", "Lympne", "Manston", "Merville Calonne", "Saint Omer Longuenesse"],
        "Syria": ["Abu al-Duhur", "Adana Sakirpasa", "Adiyaman", "Akrotiri", "Al-Dumayr", "Al Qusayr", "Aleppo", "An Nasiriyah", "At Tanf", "Bassel Al-Assad", "Beirut-Rafic Hariri", "Ben Gurion", "Chukurova", "Damascus", "Deir ez-Zor", "Diyarbakir", "Ercan", "Eyn Shemer", "Gaziantep", "Gazipasa", "Gecitkale", "Gulechoba", "H3", "H3 Northwest", "H3 Southwest", "H4", "H4 Emergency", "HC01", "HC02", "HC03", "HC04", "HC05", "HC06", "HI01", "HI02", "HI03", "HI05", "HI06", "HI07", "HI08", "HI09", "HI11", "HI12", "HI13", "HI14", "HI15", "HI16", "HI17", "HI18", "HI20", "HI21", "HI22", "HI23", "HI24", "HI25", "HI26", "HJ01", "HJ02", "HJ03", "HJ04", "HL01", "HL02", "HL03", "HL04", "HL05", "HL06", "HL07", "HL08", "HL09", "HL10", "HL11", "HL12", "HL13", "HMed00", "HMed01", "HMed02", "HMed03", "HMed04", "HMed05", "HMed06", "HMed07", "HMed08", "HMed09", "HMed10", "HMed11", "HMed12", "HMed13", "HMed14", "HMed15", "HMed16", "HMed17", "HMed18", "HMed19", "HMed20", "HMed21", "HMed22", "HMed23", "HMed24", "HMed25", "HMed26", "HMed27", "HMed28", "HMed29", "HMed30", "HOil01", "HOil02", "HOil03", "HOil04", "HOil05", "HOil06", "HS02", "HS03", "HS04", "HS05", "HS06", "HS07", "HS08", "HS09", "HS10", "HS11", "HS12", "HS13", "HS14", "HS15", "HS16", "HS17", "HS18", "HS19", "HS20", "HS21", "HS22", "HS23", "HS24", "HS25", "HS26", "HS27", "HS28", "HS29", "HS30", "HS31", "HS32", "HS33", "HS34", "HS35", "HS36", "HS37", "HS38", "HS39", "HS40", "HS41", "HS42", "HStad01", "HStad02", "HStad03", "HStad04", "HStad05", "HStad06", "HT01", "HT02", "H_med_orig_01", "H_med_orig_02", "H_med_orig_03", "H_med_orig_04", "H_med_orig_05", "H_med_orig_06", "H_med_orig_07", "H_med_orig_08", "H_med_orig_09", "Haifa", "Hama", "Hatay", "Hatzerim", "Hatzor", "Herzliya", "Incirlik", "Jirah", "Kahramanmaras", "Kedem", "Khalkhalah", "Kharab Ishk", "King Abdullah II", "King Hussein Air College", "Kingsfield", "Kiryat Shmona", "Konya", "Kuweires", "Lakatamia", "Larnaca", "Marj Ruhayyil", "Marj as Sultan North", "Marj as Sultan South", "Marka", "Megiddo", "Mezzeh", "Minakh", "Muwaffaq Salti", "Naqoura", "Nevatim", "Nicosia", "Palmachim", "Palmyra", "Paphos", "Pinarbashi", "Prince Hassan", "Qabr as Sitt", "Ramat David", "Rayak", "Rene Mouawad", "Rosh Pina", "Ruwayshid", "Sanliurfa", "Sanliurfa Heliport", "Sayqal", "Shayrat", "T2", "T3", "Tabqa", "Taftanaz", "Tal Siman", "Tel Nof", "Teyman", "Tha'lah", "Tiyas", "Wujah Al Hajar", "Zarqa"],
        "MarianaIslands": ["Andersen AFB", "Antonio B. Won Pat Intl", "North West Field", "Olf Orote", "Pagan Airstrip", "Rota Intl", "Saipan Intl", "Tinian Intl", "Agana", "Airfield 3", "Charon Kanoa", "Gurguan Point", "Isley", "Kagman", "Marpi", "Orote", "Pagan", "Rota", "Ushi"],
        "SouthAtlantic": ["Almirante Schroeders", "Comandante Luis Piedrabuena", "Cullen", "El Calafate", "Franco Bianco", "Gobernador Gregores", "Goose Green", "Gull Point", "Hipico Flying Club", "Mount Pleasant", "O'Higgins", "Pampa Guanaco", "Port Stanley", "Porvenir", "Puerto Natales", "Puerto Santa Cruz", "Puerto Williams", "Punta Arenas", "Rio Chico", "Rio Gallegos", "Rio Grande", "Rio Turbio", "San Carlos FOB", "San Julian", "Tolhuin", "Ushuaia", "Ushuaia Helo Port"],
        "SinaiMap": ["Abu Rudeis", "Abu Suwayr", "Al Bahr al Ahmar", "Al Ismailiyah", "Al Khatatbah", "Al Mansurah", "Al Rahmaniyah Air Base", "As Salihiyah", "AzZaqaziq", "Baluza", "Ben-Gurion", "Beni Suef", "Bilbeis Air Base", "Bir Hasanah", "Birma Air Base", "Borg El Arab International Airport", "Cairo International Airport", "Cairo West", "Damascus Intl", "Difarsuwar Airfield", "Ein Shamer", "El Arish", "El Gora", "El Minya", "Fayed", "Gebel El Basur Air Base", "Hatzerim", "Hatzor", "Hurghada International Airport", "Inshas Airbase", "Jiyanklis Air Base", "Kedem", "Khalkhalah Air Base", "Kibrit Air Base", "King Feisal Air Base", "Kom Awshim", "Megiddo", "Melez", "Mezzeh Air Base", "Nevatim", "Ovda", "Palmachim", "Quwaysina", "Rafic Hariri Intl", "Ramat David", "Ramon Airbase", "Ramon International Airport", "Sde Dov", "Sharm El Sheikh International Airport", "St Catherine", "Taba International Airport", "Tabuk", "TabukHeliBase", "Tel Nof", "Wadi Abu Rish", "Wadi al Jandali"],
        "Kola": ["Afrikanda", "Alakurtti", "Alta", "Andoya", "Arvidsjaur", "Banak", "Bardufoss", "Boden Heli Base", "Bodo", "Enontekio", "Evenes", "Hemavan", "Hosio", "Ivalo", "Jokkmokk", "Kalevala", "Kalixfors", "Kallax", "Kemi Tornio", "Kilpyavr", "Kirkenes", "Kiruna", "Kittila", "Koshka Yavr", "Kuusamo", "Luostari Pechenga", "Monchegorsk", "Murmansk International", "Olenya", "Poduzhemye", "Rovaniemi", "Severomorsk-1", "Severomorsk-3", "Sodankyla", "Vidsel", "Vuojarvi"],
        "Afghanistan": ["Bagram", "Bamyan", "Bost", "Camp Bastion", "Camp Bastion Heliport", "Chaghcharan", "Dwyer", "FOB Camp Dubs", "FOB Clark", "FOB Salerno", "FOB Thunder", "Farah", "Gardez", "Ghazni Heliport", "Herat", "Jalalabad", "Kabul", "Kandahar", "Kandahar Heliport", "Khost", "Maymana Zahiraddin Faryabi", "Nimroz", "Qala i Naw", "Sharana", "Shindand", "Shindand Heliport", "Tarinkot", "Urgoon Heliport"],
        "Iraq": ["Al-Asad Airbase", "Al-Kut Airport", "Al-Sahra Airport", "Al-Salam Airbase", "Al-Taji Airport", "Al-Taquddum Airport", "Baghdad International Airport", "Balad Airbase", "Bashur Airport", "Erbil International Airport", "H-2 Airbase", "H-3 Main Airbase", "H-3 Northwest Airbase", "H-3 Southwest Airbase", "K1 Base", "Kirkuk International Airport", "Mosul International Airport", "Qayyarah Airfield West", "Sulaimaniyah International Airport"],
        "GermanyCW": ["Adelsheim", "Airracing Frankfurt", "Airracing Koblenz", "Airracing Lubeck", "Allstedt", "Altes Lager", "Bad Durkheim", "Barth", "Bienenfarm", "Bindersleben", "Bitburg", "Bornholm", "Brand", "Brandis", "Braunschweig", "Bremen", "Briest", "Buchel", "Buckeburg", "Celle", "Chojna", "Cochstedt", "Cologne", "Damgarten", "Dedelow", "Dessau", "Dusseldorf", "Falkenberg", "Fassberg", "Finow", "Frankfurt", "Fritzlar", "Fulda", "Gardelegen", "Garz", "Gatow", "Gelnhausen", "Giebelstadt", "Glindbruchkippe", "Gross Mohrdorf", "Grosse Wiese", "Gutersloh", "H FRG 01", "H FRG 02", "H FRG 03", "H FRG 04", "H FRG 05", "H FRG 06", "H FRG 07", "H FRG 08", "H FRG 09", "H FRG 10", "H FRG 11", "H FRG 12", "H FRG 13", "H FRG 14", "H FRG 15", "H FRG 16", "H FRG 17", "H FRG 18", "H FRG 19", "H FRG 20", "H FRG 21", "H FRG 23", "H FRG 25", "H FRG 27", "H FRG 30", "H FRG 31", "H FRG 32", "H FRG 34", "H FRG 38", "H FRG 39", "H FRG 40", "H FRG 41", "H FRG 42", "H FRG 43", "H FRG 44", "H FRG 45", "H FRG 46", "H FRG 47", "H FRG 48", "H FRG 49", "H FRG 50", "H FRG 51", "H GDR 01", "H GDR 02", "H GDR 03", "H GDR 04", "H GDR 05", "H GDR 06", "H GDR 07", "H GDR 08", "H GDR 09", "H GDR 10", "H GDR 11", "H GDR 12", "H GDR 13", "H GDR 14", "H GDR 15", "H GDR 16", "H GDR 17", "H GDR 18", "H GDR 19", "H GDR 21", "H GDR 22", "H GDR 24", "H GDR 25", "H GDR 26", "H GDR 30", "H GDR 31", "H GDR 32", "H GDR 33", "H GDR 34", "H Med FRG 01", "H Med FRG 02", "H Med FRG 04", "H Med FRG 06", "H Med FRG 11", "H Med FRG 12", "H Med FRG 13", "H Med FRG 14", "H Med FRG 15", "H Med FRG 16", "H Med FRG 17", "H Med FRG 21", "H Med FRG 24", "H Med FRG 26", "H Med FRG 27", "H Med FRG 29", "H Med GDR 01", "H Med GDR 02", "H Med GDR 03", "H Med GDR 08", "H Med GDR 09", "H Med GDR 10", "H Med GDR 11", "H Med GDR 12", "H Med GDR 13", "H Med GDR 14", "H Med GDR 16", "H Radar FRG 02", "H Radar GDR 01", "H Radar GDR 02", "H Radar GDR 03", "H Radar GDR 04", "H Radar GDR 05", "H Radar GDR 06", "H Radar GDR 07", "H Radar GDR 08", "H Radar GDR 09", "Hahn", "Haina", "Hamburg", "Hamburg Finkenwerder", "Hannover", "Hasselfelde", "Heidelberg", "Herrenteich", "Hildesheim", "Hockenheim", "Holzdorf", "Kammermark", "Kastrup", "Kiel", "Kothen", "Laage", "Landstuhl", "Langenselbold", "Larz", "Leipzig Mockau", "Lubeck", "Luneburg", "Mahlwinkel", "Mainz Finthen", "Marxwalde", "Mendig", "Merseburg", "Neubrandenburg", "Neuruppin", "Nordholz", "Northeim", "Norvenich", "Ober-Morlen", "Obermehler Schlotheim", "Oranienburg", "Parchim", "Peenemunde", "Perwenitz", "Pferdsfeld", "Pinnow", "Pottschutthohe", "Ramstein", "Revinge", "Rinteln", "Schkeuditz", "Schonefeld", "Schweinfurt", "Sembach", "Sittensen", "Spangdahlem", "Sperenberg", "Sprendlingen", "Stendal", "Sturup", "Szczecin-Goleniow", "Tagra", "Tegel", "Tempelhof", "Templin", "Thurland", "Tutow", "Uelzen", "Uetersen", "Ummern", "Verden-Scharnhorst", "Walldorf", "Waren Vielist", "Werneuchen", "Weser Wumme", "Wiesbaden", "Wismar", "Wittstock", "Worms", "Wunstorf", "Zerbst", "Zollschen", "Zweibrucken"]
    };

    const mapSelect = document.getElementById('injCivMap');
    const airbasesContainer = document.getElementById('injCivAirbasesContainer');

    function renderAirbases(selectedMap, preSelected = []) {
        airbasesContainer.innerHTML = '';
        const bases = DCS_AIRBASES[selectedMap] || [];
        bases.forEach(base => {
            const isChecked = preSelected.includes(base) ? 'checked' : '';
            const label = document.createElement('label');
            label.style = 'display: flex; align-items: center; gap: 8px; cursor: pointer; color: var(--text-main); font-size: 0.85em; padding: 2px 4px;';
            label.innerHTML = `<input type="checkbox" class="airbase-checkbox" value="${base}" ${isChecked} style="accent-color: var(--accent-blue); width: 14px; height: 14px;"> ${base}`;
            airbasesContainer.appendChild(label);
        });
    }

    // Initialize with default map
    renderAirbases(mapSelect.value);

    // Update when user changes the dropdown
    mapSelect.addEventListener('change', (e) => {
        renderAirbases(e.target.value);
    });

    // Select All / Deselect All buttons
    document.getElementById('btnSelectAllAirbases').addEventListener('click', () => {
        document.querySelectorAll('.airbase-checkbox').forEach(cb => cb.checked = true);
    });
    document.getElementById('btnDeselectAllAirbases').addEventListener('click', () => {
        document.querySelectorAll('.airbase-checkbox').forEach(cb => cb.checked = false);
    });

    // --- CIV AIRCRAFT & LIVERIES PICKER ---
    let civCatalog = {};          // airframe -> { category, liveries: [{ id, country, coalition, unitCount }] }
    let civSelected = new Set();  // "airframe::livery" keys
    let civTypeUpdaters = [];
    const civPicker = document.getElementById('civAircraftPicker');
    const civFilter = document.getElementById('civPickerFilter');
    const civCountLabel = document.getElementById('civPickerCount');
    const civKey = (type, livery) => `${type}::${livery}`;

    async function loadCivCatalog() {
        try {
            const res = await window.electronAPI.invokeModule('civ-traffic', 'get-catalog');
            civCatalog = (res && res.success) ? res.catalog : {};
        } catch (err) {
            civCatalog = {};
        }
        renderCivPicker();
    }

    function updateCivPickerState() {
        civTypeUpdaters.forEach(fn => fn());
        let total = 0, selected = 0;
        Object.entries(civCatalog).forEach(([type, info]) => {
            info.liveries.forEach(l => {
                total++;
                if (civSelected.has(civKey(type, l.id))) selected++;
            });
        });
        civCountLabel.textContent = total > 0 ? `${selected} of ${total} liveries selected` : '';
    }

    function renderCivPicker() {
        const filter = civFilter.value.trim().toLowerCase();
        civPicker.innerHTML = '';
        civTypeUpdaters = [];

        const types = Object.keys(civCatalog).sort((a, b) => a.localeCompare(b));
        if (types.length === 0) {
            const empty = document.createElement('div');
            empty.style.cssText = 'color: var(--text-muted); font-size: 0.85em; padding: 6px;';
            empty.textContent = 'No civilian aircraft catalog found. Use Menu > Extract Civ Templates to build it from a .miz file.';
            civPicker.appendChild(empty);
            updateCivPickerState();
            return;
        }

        types.forEach(type => {
            const info = civCatalog[type];
            const typeMatches = type.toLowerCase().includes(filter);
            const visible = info.liveries.filter(l =>
                !filter || typeMatches ||
                l.id.toLowerCase().includes(filter) ||
                (l.country || '').toLowerCase().includes(filter));
            if (visible.length === 0) return;

            const details = document.createElement('details');
            details.open = !!filter;

            const summary = document.createElement('summary');
            summary.style.cssText = 'cursor: pointer; padding: 4px; display: flex; align-items: center; gap: 8px; color: var(--text-main); font-size: 0.9em;';

            const typeCb = document.createElement('input');
            typeCb.type = 'checkbox';
            typeCb.style.cssText = 'accent-color: var(--accent-blue); width: 14px; height: 14px;';
            typeCb.addEventListener('click', e => e.stopPropagation());
            typeCb.addEventListener('change', () => {
                visible.forEach(l => {
                    if (typeCb.checked) civSelected.add(civKey(type, l.id));
                    else civSelected.delete(civKey(type, l.id));
                });
                details.querySelectorAll('.civ-livery-cb').forEach(cb => cb.checked = typeCb.checked);
                updateCivPickerState();
            });

            const typeName = document.createElement('strong');
            typeName.textContent = type;
            const typeCount = document.createElement('span');
            typeCount.style.cssText = 'color: var(--text-muted); font-size: 0.85em;';

            summary.append(typeCb, typeName, typeCount);
            details.appendChild(summary);

            visible.forEach(l => {
                const row = document.createElement('label');
                row.style.cssText = 'display: flex; align-items: center; gap: 8px; cursor: pointer; color: var(--text-main); font-size: 0.85em; padding: 2px 4px 2px 30px;';

                const cb = document.createElement('input');
                cb.type = 'checkbox';
                cb.className = 'civ-livery-cb';
                cb.checked = civSelected.has(civKey(type, l.id));
                cb.style.cssText = 'accent-color: var(--accent-blue); width: 14px; height: 14px;';
                cb.addEventListener('change', () => {
                    if (cb.checked) civSelected.add(civKey(type, l.id));
                    else civSelected.delete(civKey(type, l.id));
                    updateCivPickerState();
                });

                const name = document.createElement('span');
                name.textContent = l.id;
                const meta = document.createElement('span');
                meta.style.cssText = 'color: var(--text-muted); font-size: 0.85em;';
                meta.textContent = [l.country, l.coalition].filter(Boolean).join(' \u00b7 ');

                row.append(cb, name, meta);
                details.appendChild(row);
            });

            civTypeUpdaters.push(() => {
                const n = visible.filter(l => civSelected.has(civKey(type, l.id))).length;
                typeCb.checked = n === visible.length;
                typeCb.indeterminate = n > 0 && n < visible.length;
                typeCount.textContent = `(${n}/${visible.length})`;
            });

            civPicker.appendChild(details);
        });

        updateCivPickerState();
    }

    civFilter.addEventListener('input', renderCivPicker);

    // Select / deselect everything that is currently shown (respects the filter)
    document.getElementById('btnCivSelectAll').addEventListener('click', () => {
        civPicker.querySelectorAll('details').forEach(d => {
            d.querySelectorAll('.civ-livery-cb').forEach(cb => cb.checked = true);
        });
        Object.entries(civCatalog).forEach(([type, info]) => info.liveries.forEach(l => {
            const f = civFilter.value.trim().toLowerCase();
            if (!f || type.toLowerCase().includes(f) || l.id.toLowerCase().includes(f) || (l.country || '').toLowerCase().includes(f)) {
                civSelected.add(civKey(type, l.id));
            }
        }));
        updateCivPickerState();
    });
    document.getElementById('btnCivDeselectAll').addEventListener('click', () => {
        civPicker.querySelectorAll('.civ-livery-cb').forEach(cb => cb.checked = false);
        const f = civFilter.value.trim().toLowerCase();
        Object.entries(civCatalog).forEach(([type, info]) => info.liveries.forEach(l => {
            if (!f || type.toLowerCase().includes(f) || l.id.toLowerCase().includes(f) || (l.country || '').toLowerCase().includes(f)) {
                civSelected.delete(civKey(type, l.id));
            }
        }));
        updateCivPickerState();
    });

    loadCivCatalog();

    const template = document.createElement('template');
    template.innerHTML = `<button id="btnExtractCivs" class="btn-icon" style="text-align: left; border: none; width: 100%; display: flex; align-items: center; gap: 10px;">
                        <i class="fa-solid fa-plane-arrival" style="width: 20px;"></i> Extract Civ Templates
                    </button>`;
    const menuButton = template.content.firstElementChild;
    host.addMenuItem(menuButton);

    // --- EXTRACT CIV TEMPLATES LOGIC ---
    menuButton.addEventListener('click', async () => {
        document.getElementById('mainMenuDropdown').style.display = 'none';

        const loadingOverlay = document.getElementById('loadingOverlay');
        document.getElementById('loadingText').innerText = "Extracting civ templates...";

        await new Promise(resolve => setTimeout(resolve, 100));
        const result = await window.electronAPI.invokeModule('civ-traffic', 'extract-templates');

        if (!result || result.error === 'Cancelled') return;

        loadingOverlay.style.display = 'flex';

        if (result.success) {
            host.addLog(`Extracted ${result.count} civilian airframes to ${result.fileName}`, 'success');
            await loadCivCatalog();
            host.showFeedback(`Successfully extracted civilian templates to ${result.fileName}!`, true);
        } else {
            host.addLog(`Failed to extract civ templates: ${result.error}`, 'error');
            host.showFeedback(`Extraction failed: ${result.error}`, false);
        }

        loadingOverlay.style.display = 'none';
    });


    const toggle = document.getElementById('toggleCiv');
    const content = document.getElementById('contentCiv');
    toggle.addEventListener('change', () => content.classList.toggle('module-disabled', !toggle.checked));

    host.register({
        collect() {
            return {
                moduleCiv: document.getElementById('toggleCiv').checked,
                civTemplates: [], /// TODO: Aircraft & Liveries: parseArray(document.getElementById('injCivTemplates').value),
                civSelection: Array.from(civSelected),
                civAirbases: Array.from(document.querySelectorAll('.airbase-checkbox:checked')).map(cb => cb.value),
                civZone: document.getElementById('injCivZone').value || 'CIV_ZONE',
                civInit: parseInt(document.getElementById('injCivInit').value) || 5,
                civMax: parseInt(document.getElementById('injCivMax').value) || 20,
                civMinDistMeters: (parseFloat(document.getElementById('injCivDist').value) || 100) * 1852,
            };
        },
        apply(s) {
            const setVal = (id, val) => { if (val !== null && val !== undefined) document.getElementById(id).value = val; };
            const setCheck = (id, val) => {
                const el = document.getElementById(id);
                if (el.checked !== val) { el.checked = val; el.dispatchEvent(new Event('change')); }
            };
                            setCheck('toggleCiv', s.moduleCiv);
            if (s.moduleCiv) {
                /// TODO: Aircraft & Liveries: setVal('injCivTemplates', s.civTemplates.join(', '));
                civSelected = new Set(Array.isArray(s.civSelection) ? s.civSelection : []);
                renderCivPicker();

                // Update Map Dropdown if the map is recognized
                if (s.theatre && Array.from(document.getElementById('injCivMap').options).some(opt => opt.value === s.theatre)) {
                    document.getElementById('injCivMap').value = s.theatre;
                }
                // Re-render the list with the loaded checkboxes marked as checked
                renderAirbases(document.getElementById('injCivMap').value, s.civAirbases);

                setVal('injCivZone', s.civZone);
                setVal('injCivInit', s.civInit);
                setVal('injCivMax', s.civMax);
                setVal('injCivDist', s.civMinDistMeters ? Math.round(s.civMinDistMeters / 1852) : 100);
            }
        }
    });
})();
