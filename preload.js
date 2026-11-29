const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('electronAPI', {
    /**
     * Obtains the local IPv4 address of the machine.
     */
    getLocalIp: () => ipcRenderer.invoke('get-local-ip'),
	
	/**
     * Opens a file dialog to select the Vertex AI JSON key file.
     */
    selectJsonFile: () => ipcRenderer.invoke('select-json-file'),

    /**
     * Triggers the folder selection dialog and starts the monitoring 
     * process immediately using the provided Auth details.
     */
    selectAndStart: (enableAiCommander, enablePersistence, persistState, persistPositions, persistTime, authMethod, authCredential, modelName, commanderSide, instructionsRed, instructionsBlue, intervalTime, aggRed, aggBlue, enableEscalation, bmRed, bmBlue, unitProfiles, aiOptions) => 
    ipcRenderer.invoke('select-and-start', enableAiCommander, enablePersistence, persistState, persistPositions, persistTime, authMethod, authCredential, modelName, commanderSide, instructionsRed, instructionsBlue, intervalTime, aggRed, aggBlue, enableEscalation, bmRed, bmBlue, unitProfiles, aiOptions),

    /**
     * Stops the active monitoring interval in the main process.
     */
    stopMonitor: () => ipcRenderer.invoke('stop-monitor'),

    /**
     * Listens for log updates sent from the main process to be 
     * displayed in the UI log console.
     */
    onLogMessage: (callback) => ipcRenderer.on('log-message', (event, message, type) => callback(message, type)),
	
	/**
     * Listens for battlefield state updates to draw on the Leaflet map
     */
    onUpdateMap: (callback) => ipcRenderer.on('update-map', (event, state) => callback(state)),
	
	/**
     * Obtains the application version from package.json
     */
    getAppVersion: () => ipcRenderer.invoke('get-app-version'),
	
	/**
     * Listens for backend notifications when the persistence file is written to disk.
     */
    onPersistenceUpdated: (callback) => ipcRenderer.on('persistence-updated', (event, timestamp) => callback(timestamp)),
	
	/**
     * Persistence file handlers
     */
    selectPersistenceFile: () => ipcRenderer.invoke('select-persistence-file'),
    createNewPersistenceFile: (missionName) => ipcRenderer.invoke('create-new-persistence-file', missionName),

    /**
     * Loads map beacons for a specific DCS theatre.
     */
    getMapBeacons: (theatreName) => ipcRenderer.invoke('get-map-beacons', theatreName),

    /**
     * Listens for the initial DCS connection to get the theatre name.
     */
    onDcsInit: (callback) => ipcRenderer.on('dcs-init', (event, data) => callback(data)),

    /**
     * Triggers the Lua script injection process.
     */
    injectLuaScript: (settings) => ipcRenderer.invoke('inject-lua-script', settings),

    /**
     * Extracts existing settings from a .miz file.
     */
    extractMizSettings: () => ipcRenderer.invoke('extract-miz-settings'),

    /**
     * Returns the path of the selected audio file for CSAR SOS.
     */
    selectAudioFile: () => ipcRenderer.invoke('select-audio-file'),

    /** Show log */
    getLogContent: () => ipcRenderer.invoke('get-log-content'),
    clearLogContent: () => ipcRenderer.invoke('clear-log-content'),

    /**
     * Extracts payload arrays from a master .miz file to build loadouts.json
     */
    extractLoadouts: () => ipcRenderer.invoke('extract-loadouts'),

    /**
     * Extracts civilian aircraft groups from a master .miz file to build civil_aircrafts.json
     */
    extractCivTemplates: () => ipcRenderer.invoke('extract-civ-templates'),

    /**
     * Reads civilian aircraft templates
     */
    getCivCatalog: () => ipcRenderer.invoke('get-civ-catalog'),

    /**
     * Extracts CSAR groups from a master .miz file to build csar.json
     */
    extractCsarTemplates: () => ipcRenderer.invoke('extract-csar-templates'),

    /** Scans a .miz and returns its layout (groups, reserves, goals, borders) for the Mission Map. */
    scanMissionLayout: (opts) => ipcRenderer.invoke('scan-mission-layout', opts),

    /** Mission plan (goal overrides, custom goals, dependencies) */
    loadMissionPlan: (missionName) => ipcRenderer.invoke('plan-load', missionName),
    saveMissionPlan: (missionName, plan) => ipcRenderer.invoke('plan-save', missionName, plan),

    /** Border CAP sectors computed from a layout's borders (Mission Map preview). */
    previewBorderSectors: (borders) => ipcRenderer.invoke('preview-border-sectors', borders),
});