local PushEvent, FlushEvents, messageToAll = AEM.pushEvent, AEM.flushEvents, AEM.messageToAll

-- ======================================================================
-- SUPPLY DELIVERIES
-- A flight ordered with supply_for counts as delivered when it reaches the base
-- ======================================================================
SCHEDULER:New(nil, function()
    for groupName, pdata in pairs(AEM_GroupPersistence) do
        local o = pdata and pdata.orders
        if o and o.supply_for and o.target_area and not pdata.supplyDelivered then
            local ok, err = pcall(function()
                local g = GROUP:FindByName(groupName)
                if g and g:IsAlive() then
                    local dest = COORDINATE:NewFromLLDD(o.target_area.lat, o.target_area.long)
                    if g:GetCoordinate():Get2DDistance(dest) < 4000 then
                        pdata.supplyDelivered = true
                        local side = string.lower(pdata.coalitionStr or "")
                        if side == "red" or side == "blue" then
                            PushEvent(side, { type = "logistics_delivered", coalition = side, airbase = o.supply_for, groupName = groupName })
                            FlushEvents()
                            messageToAll("AEM Commander: supplies delivered to " .. o.supply_for, 10)
                        end
                    end
                end
            end)
            if not ok then env.info("AEM Commander: supply watcher error for " .. tostring(groupName) .. ": " .. tostring(err)) end
        end
    end
end, {}, 30, 15)

-- ======================================================================
-- LOGISTICS BOARD (F10)
--
-- Node owns the missions. It sends the open ones with a "logistics_board" action; this block shows them in
-- the F10 menu of the coalition and reports what the pilot does (accepted / loaded / delivered / ended).
-- Mission types (CARGO / PERSONNEL / VIP / MEDEVAC) share the same load -> fly -> unload flow; only the wording differs.
-- Singleplayer: the pilot is world.getPlayer() (same assumption as the QRA and CSAR modules).
--
-- PLACE this block after the SUPPLY DELIVERIES scheduler (it needs PushEvent, FlushEvents and AEM_NextMarkId).
-- ======================================================================

AEM_LogBoard = AEM_LogBoard or { open = { red = {}, blue = {} }, active = {} }

local LOG_RADIUS_M  = 3000   -- the pilot must be this close to the base point to load / unload
local LOG_MAX_SPEED = 2      -- m/s: "stopped"

local LOG_WORDS = {
    CARGO     = { load = "Load cargo",       unload = "Unload cargo",       noun = "cargo",      loaded = "cargo loaded" },
    PERSONNEL = { load = "Embark personnel", unload = "Disembark personnel", noun = "personnel",  loaded = "personnel on board" },
    VIP       = { load = "Embark VIP",       unload = "Disembark VIP",       noun = "VIP",        loaded = "VIP on board" },
    MEDEVAC   = { load = "Load casualties",  unload = "Unload casualties",   noun = "casualties", loaded = "casualties on board" }
}
local function logWords(m) return LOG_WORDS[m.type or "CARGO"] or LOG_WORDS.CARGO end

local function logSideNum(side) return (side == "red") and coalition.side.RED or coalition.side.BLUE end

local function logSay(side, text, t)
    trigger.action.outTextForCoalition(logSideNum(side), text, t or 12)
end

local function logUnitCoord(unit) return COORDINATE:NewFromVec3(unit:getPoint()) end
local function logPtCoord(pt) return COORDINATE:NewFromLLDD(pt.lat, pt.lon) end

local function logClearMarks(a)
    for _, id in ipairs(a.marks or {}) do pcall(trigger.action.removeMark, id) end
    a.marks = {}
end

local function logMark(a, pt, text, color)
    local id = AEM_NextMarkId()
    pcall(trigger.action.circleToAll, logSideNum(a.side), id, logPtCoord(pt):GetVec3(), 4000,
        color, { color[1], color[2], color[3], 0.15 }, 2, true, text)
    table.insert(a.marks, id)
end

-- "on the ground, stopped, close to the base": nil if everything is fine, otherwise the reason
local function logWhyNotAtBase(a, pt, baseName)
    local ok, why = pcall(function()
        if not (a.unit:isExist() and a.unit:getLife() > 0) then return "your aircraft is gone" end
        if a.unit:inAir() then return "you must be on the ground" end
        local v = a.unit:getVelocity()
        if math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z) > LOG_MAX_SPEED then return "you must be stopped" end
        local d = logUnitCoord(a.unit):Get2DDistance(logPtCoord(pt))
        if d > LOG_RADIUS_M then
            return string.format("you are %.1f km from %s (must be within %.0f km)", d / 1000, baseName, LOG_RADIUS_M / 1000)
        end
        return nil
    end)
    if not ok then return "could not check your position" end
    return why
end

local function logRoute(a, ...)
    local points = {}
    for _, pt in ipairs({ ... }) do
        local v = logPtCoord(pt):GetVec3()
        table.insert(points, { x = v.x, z = v.z, name = pt.name })
    end
    AEM.emit("route", { gname = a.gname, unit = a.unit, points = points })
end

local logShowBriefing, logLoad, logUnload, logEnd, logAccept

table.insert(AEM_Menu.builders, function(side, gid, gname, paths)
    local act, list = AEM_LogBoard.active[side], AEM_LogBoard.open[side]
    if act then
        if act.gname ~= gname then return end       -- only the owner sees the running mission
        local m = act.mission
        local sub = missionCommands.addSubMenuForGroup(gid, string.format("ACTIVE: %s -> %s", m.origin.name, m.dest.name), AEM_Menu.getRoot(gid))
        table.insert(paths, sub)
        missionCommands.addCommandForGroup(gid, "Briefing / status", sub, function() logShowBriefing(side) end)
        missionCommands.addCommandForGroup(gid, logWords(m).load, sub, function() logLoad(side) end)
        missionCommands.addCommandForGroup(gid, logWords(m).unload, sub, function() logUnload(side) end)
        local ab = missionCommands.addSubMenuForGroup(gid, "Abort mission...", sub)
        missionCommands.addCommandForGroup(gid, "CONFIRM abort", ab, function() logEnd(side, "aborted") end)
    elseif #list > 0 then
        local root = missionCommands.addSubMenuForGroup(gid, "Logistics", AEM_Menu.getRoot(gid))
        table.insert(paths, root)
        for _, m in ipairs(list) do
            local id = m.id
            missionCommands.addCommandForGroup(gid,
                string.format("Accept: [%s] %s -> %s (%s, %d km)", m.title or "Cargo", m.origin.name, m.dest.name, m.reward or "", math.floor(m.distance_km or 0)),
                root, function() logAccept(side, id, gname) end)
        end
    end
end)

logShowBriefing = function(side, prefix)
    local a = AEM_LogBoard.active[side]
    if not a then logSay(side, "HQ: no active logistics mission.", 8) return end
    local m = a.mission
    local w = logWords(m)
    local target = a.loaded and m.dest or m.origin
    local lines = {}
    if prefix then table.insert(lines, prefix) end
    table.insert(lines, string.format("HQ LOGISTICS [%s]: %s -> %s (%s)", m.title or "Cargo", m.origin.name, m.dest.name, m.reward or ""))
    if a.loaded then
        table.insert(lines, string.format("%s. Fly to %s, land, stop and use F10 > Missions > ACTIVE > %s.",
            string.upper(string.sub(w.loaded, 1, 1)) .. string.sub(w.loaded, 2), m.dest.name, w.unload))
        if m.type == "VIP" then table.insert(lines, "Losing the aircraft with the VIP on board will raise tension.") end
    else
        table.insert(lines, "Land at " .. m.origin.name .. ", stop and use F10 > Missions > ACTIVE > " .. w.load .. ".")
    end
    table.insert(lines, "Next stop: " .. target.name .. "  " .. logPtCoord(target):ToStringLLDDM())
    pcall(function()
        local me, tc = logUnitCoord(a.unit), logPtCoord(target)
        table.insert(lines, string.format("From you: %03d / %d NM", math.floor(me:HeadingTo(tc) + 0.5) % 360,
            math.floor(UTILS.MetersToNM(me:Get2DDistance(tc)) + 0.5)))
    end)
    table.insert(lines, string.format("Time left: %d min", math.max(0, math.floor((a.deadline - timer.getTime()) / 60))))
    logSay(side, table.concat(lines, "\n"), 25)
end

logAccept = function(side, id, gname)
    local b = AEM_LogBoard
    if b.active[side] then logSay(side, "HQ: you already have an active logistics mission.", 8) return end
    local unit = AEM_Menu.playerUnit(gname)
    if not unit then return end
    local busy = AEM_Menu.busy(gname)
    if busy then trigger.action.outTextForGroup(unit:getGroup():getID(), "HQ: " .. busy .. ".", 8) return end

    local mission
    for i, m in ipairs(b.open[side]) do
        if m.id == id then mission = m; table.remove(b.open[side], i); break end
    end
    if not mission then
        logSay(side, "HQ: that mission is no longer available.", 8)
        AEM_Menu.refresh()
        return
    end

    local grp = unit:getGroup()
    local a = {
        mission = mission, side = side, unit = unit, loaded = false, marks = {},
        gid = grp:getID(), gname = grp:getName(),
        deadline = timer.getTime() + (mission.active_minutes or 60) * 60
    }
    b.active[side] = a
    if AEM_Menu.passOffers then AEM_Menu.passOffers(a.gid) end
    logMark(a, mission.origin, "Pickup: " .. mission.origin.name, { 0, 0.8, 0.2, 1 })

    PushEvent(side, { type = "logistics_accepted", coalition = side, missionId = mission.id,
        groupName = a.gname, playerName = unit:getPlayerName() })
    FlushEvents()
    logRoute(a, mission.origin, mission.dest)
    logShowBriefing(side, "HQ: mission accepted.")
    AEM_Menu.refresh()
end

logLoad = function(side)
    local a = AEM_LogBoard.active[side]
    if not a then return end
    if a.loaded then logSay(side, "HQ: the " .. logWords(a.mission).noun .. " is already on board.", 8) return end
    local why = logWhyNotAtBase(a, a.mission.origin, a.mission.origin.name)
    if why then logSay(side, "HQ: cannot load, " .. why .. ".", 10) return end

    a.loaded = true
    logRoute(a, a.mission.dest)
    logClearMarks(a)
    logMark(a, a.mission.dest, "Drop-off: " .. a.mission.dest.name, { 0, 0.4, 1, 1 })
    PushEvent(side, { type = "logistics_loaded", coalition = side, missionId = a.mission.id })
    FlushEvents()
    logShowBriefing(side, "HQ: " .. logWords(a.mission).loaded .. ".")
end

logUnload = function(side)
    local b = AEM_LogBoard
    local a = b.active[side]
    if not a then return end
    if not a.loaded then logSay(side, "HQ: nothing on board yet: use " .. logWords(a.mission).load .. " first.", 8) return end
    local why = logWhyNotAtBase(a, a.mission.dest, a.mission.dest.name)
    if why then logSay(side, "HQ: cannot unload, " .. why .. ".", 10) return end

    logClearMarks(a)
    b.active[side] = nil
    AEM.emit("route_end", { gname = a.gname })
    PushEvent(side, { type = "logistics_delivered", coalition = side, missionId = a.mission.id,
        airbase = a.mission.dest.name, groupName = a.gname })
    FlushEvents()
    logSay(side, "HQ: " .. (a.mission.title or "Cargo") .. " delivered to " .. a.mission.dest.name .. ". Well done.", 12)
    AEM_Menu.refresh()
end

-- result: "aborted" | "lost" | "timeout"
logEnd = function(side, result)
    local b = AEM_LogBoard
    local a = b.active[side]
    if not a then return end
    logClearMarks(a)
    b.active[side] = nil
    AEM.emit("route_end", { gname = a.gname })
    PushEvent(side, { type = "logistics_ended", coalition = side, missionId = a.mission.id, result = result, loaded = a.loaded })
    FlushEvents()
    logSay(side, "HQ: logistics mission closed (" .. result .. ").", 10)
    AEM_Menu.refresh()
end

-- Called by ProcessAIOrders with the full list of open missions of a side (replaces the previous list)
function AEM_LogBoard_SetMissions(side, missions)
    side = string.lower(side or "")
    if side ~= "red" and side ~= "blue" then return end
    local b = AEM_LogBoard
    local act = b.active[side]
    local list = {}
    for _, m in ipairs(missions or {}) do
        if not (act and act.mission.id == m.id) then table.insert(list, m) end   -- the accepted one may still be in Node's list
    end
    b.open[side] = list
    AEM_Menu.refresh()
end

-- Watchdog: the pilot died or the time ran out
SCHEDULER:New(nil, function()
    for _, side in ipairs({ "red", "blue" }) do
        local a = AEM_LogBoard.active[side]
        if a then
            local alive = false
            pcall(function() alive = a.unit:isExist() and a.unit:getLife() > 0 end)
            if not alive then logEnd(side, "lost")
            elseif timer.getTime() > a.deadline then logEnd(side, "timeout") end
        end
    end
end, {}, 20, 10)

-- End of Logistics Board
