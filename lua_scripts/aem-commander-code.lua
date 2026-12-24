-- Package Manager Scheduler (Monitors RV Points and Go/No-Go criteria)--
-- json.lua
--
-- Copyright (c) 2019 rxi
--
-- Permission is hereby granted, free of charge, to any person obtaining a copy of
-- this software and associated documentation files (the "Software"), to deal in
-- the Software without restriction, including without limitation the rights to
-- use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies
-- of the Software, and to permit persons to whom the Software is furnished to do
-- so, subject to the following conditions:
--
-- The above copyright notice and this permission notice shall be included in all
-- copies or substantial portions of the Software.
--
-- THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
-- IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
-- FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
-- AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
-- LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
-- OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
-- SOFTWARE.
--

local json = { _version = "0.1.2" }

-------------------------------------------------------------------------------
-- Encode
-------------------------------------------------------------------------------

local encode

local escape_char_map = {
  [ "\\" ] = "\\\\",
  [ "\"" ] = "\\\"",
  [ "\b" ] = "\\b",
  [ "\f" ] = "\\f",
  [ "\n" ] = "\\n",
  [ "\r" ] = "\\r",
  [ "\t" ] = "\\t",
}

local escape_char_map_inv = { [ "\\/" ] = "/" }
for k, v in pairs(escape_char_map) do
  escape_char_map_inv[v] = k
end


local function escape_char(c)
  return escape_char_map[c] or string.format("\\u%04x", c:byte())
end


local function encode_nil(val)
  return "null"
end


local function encode_table(val, stack)
  local res = {}
  stack = stack or {}

  -- Circular reference?
  if stack[val] then error("circular reference") end

  stack[val] = true

  if rawget(val, 1) ~= nil or next(val) == nil then
    -- Treat as array -- check keys are valid and it is not sparse
    local n = 0
    for k in pairs(val) do
      if type(k) ~= "number" then
        error("invalid table: mixed or invalid key types")
      end
      n = n + 1
    end
    if n ~= #val then
      error("invalid table: sparse array")
    end
    -- Encode
    for i, v in ipairs(val) do
      table.insert(res, encode(v, stack))
    end
    stack[val] = nil
    return "[" .. table.concat(res, ",") .. "]"

  else
    -- Treat as an object
    for k, v in pairs(val) do
      if type(k) ~= "string" then
        error("invalid table: mixed or invalid key types")
      end
      table.insert(res, encode(k, stack) .. ":" .. encode(v, stack))
    end
    stack[val] = nil
    return "{" .. table.concat(res, ",") .. "}"
  end
end


local function encode_string(val)
  return '"' .. val:gsub('[%z\1-\31\\"]', escape_char) .. '"'
end


local function encode_number(val)
  -- Check for NaN, -inf and inf
  if val ~= val or val <= -math.huge or val >= math.huge then
    error("unexpected number value '" .. tostring(val) .. "'")
  end
  return string.format("%.14g", val)
end


local type_func_map = {
  [ "nil"     ] = encode_nil,
  [ "table"   ] = encode_table,
  [ "string"  ] = encode_string,
  [ "number"  ] = encode_number,
  [ "boolean" ] = tostring,
}


encode = function(val, stack)
  local t = type(val)
  local f = type_func_map[t]
  if f then
    return f(val, stack)
  end
  error("unexpected type '" .. t .. "'")
end


function json.encode(val)
  return ( encode(val) )
end


-------------------------------------------------------------------------------
-- Decode
-------------------------------------------------------------------------------

local parse

local function create_set(...)
  local res = {}
  for i = 1, select("#", ...) do
    res[ select(i, ...) ] = true
  end
  return res
end

local space_chars   = create_set(" ", "\t", "\r", "\n")
local delim_chars   = create_set(" ", "\t", "\r", "\n", "]", "}", ",")
local escape_chars  = create_set("\\", "/", '"', "b", "f", "n", "r", "t", "u")
local literals      = create_set("true", "false", "null")

local literal_map = {
  [ "true"  ] = true,
  [ "false" ] = false,
  [ "null"  ] = nil,
}


local function next_char(str, idx, set, negate)
  for i = idx, #str do
    if set[str:sub(i, i)] ~= negate then
      return i
    end
  end
  return #str + 1
end


local function decode_error(str, idx, msg)
  local line_count = 1
  local col_count = 1
  for i = 1, idx - 1 do
    col_count = col_count + 1
    if str:sub(i, i) == "\n" then
      line_count = line_count + 1
      col_count = 1
    end
  end
  error( string.format("%s at line %d col %d", msg, line_count, col_count) )
end


local function codepoint_to_utf8(n)
  -- http://scripts.sil.org/cms/scripts/page.php?site_id=nrsi&id=iws-appendixa
  local f = math.floor
  if n <= 0x7f then
    return string.char(n)
  elseif n <= 0x7ff then
    return string.char(f(n / 64) + 192, n % 64 + 128)
  elseif n <= 0xffff then
    return string.char(f(n / 4096) + 224, f(n % 4096 / 64) + 128, n % 64 + 128)
  elseif n <= 0x10ffff then
    return string.char(f(n / 262144) + 240, f(n % 262144 / 4096) + 128,
                       f(n % 4096 / 64) + 128, n % 64 + 128)
  end
  error( string.format("invalid unicode codepoint '%x'", n) )
end


local function parse_unicode_escape(s)
  local n1 = tonumber( s:sub(3, 6),  16 )
  local n2 = tonumber( s:sub(9, 12), 16 )
  -- Surrogate pair?
  if n2 then
    return codepoint_to_utf8((n1 - 0xd800) * 0x400 + (n2 - 0xdc00) + 0x10000)
  else
    return codepoint_to_utf8(n1)
  end
end


local function parse_string(str, i)
  local has_unicode_escape = false
  local has_surrogate_escape = false
  local has_escape = false
  local last
  for j = i + 1, #str do
    local x = str:byte(j)

    if x < 32 then
      decode_error(str, j, "control character in string")
    end

    if last == 92 then -- "\\" (escape char)
      if x == 117 then -- "u" (unicode escape sequence)
        local hex = str:sub(j + 1, j + 5)
        if not hex:find("%x%x%x%x") then
          decode_error(str, j, "invalid unicode escape in string")
        end
        if hex:find("^[dD][89aAbB]") then
          has_surrogate_escape = true
        else
          has_unicode_escape = true
        end
      else
        local c = string.char(x)
        if not escape_chars[c] then
          decode_error(str, j, "invalid escape char '" .. c .. "' in string")
        end
        has_escape = true
      end
      last = nil

    elseif x == 34 then -- '"' (end of string)
      local s = str:sub(i + 1, j - 1)
      if has_surrogate_escape then
        s = s:gsub("\\u[dD][89aAbB]..\\u....", parse_unicode_escape)
      end
      if has_unicode_escape then
        s = s:gsub("\\u....", parse_unicode_escape)
      end
      if has_escape then
        s = s:gsub("\\.", escape_char_map_inv)
      end
      return s, j + 1

    else
      last = x
    end
  end
  decode_error(str, i, "expected closing quote for string")
end


local function parse_number(str, i)
  local x = next_char(str, i, delim_chars)
  local s = str:sub(i, x - 1)
  local n = tonumber(s)
  if not n then
    decode_error(str, i, "invalid number '" .. s .. "'")
  end
  return n, x
end


local function parse_literal(str, i)
  local x = next_char(str, i, delim_chars)
  local word = str:sub(i, x - 1)
  if not literals[word] then
    decode_error(str, i, "invalid literal '" .. word .. "'")
  end
  return literal_map[word], x
end


local function parse_array(str, i)
  local res = {}
  local n = 1
  i = i + 1
  while 1 do
    local x
    i = next_char(str, i, space_chars, true)
    -- Empty / end of array?
    if str:sub(i, i) == "]" then
      i = i + 1
      break
    end
    -- Read token
    x, i = parse(str, i)
    res[n] = x
    n = n + 1
    -- Next token
    i = next_char(str, i, space_chars, true)
    local chr = str:sub(i, i)
    i = i + 1
    if chr == "]" then break end
    if chr ~= "," then decode_error(str, i, "expected ']' or ','") end
  end
  return res, i
end


local function parse_object(str, i)
  local res = {}
  i = i + 1
  while 1 do
    local key, val
    i = next_char(str, i, space_chars, true)
    -- Empty / end of object?
    if str:sub(i, i) == "}" then
      i = i + 1
      break
    end
    -- Read key
    if str:sub(i, i) ~= '"' then
      decode_error(str, i, "expected string for key")
    end
    key, i = parse(str, i)
    -- Read ':' delimiter
    i = next_char(str, i, space_chars, true)
    if str:sub(i, i) ~= ":" then
      decode_error(str, i, "expected ':' after key")
    end
    i = next_char(str, i + 1, space_chars, true)
    -- Read value
    val, i = parse(str, i)
    -- Set
    res[key] = val
    -- Next token
    i = next_char(str, i, space_chars, true)
    local chr = str:sub(i, i)
    i = i + 1
    if chr == "}" then break end
    if chr ~= "," then decode_error(str, i, "expected '}' or ','") end
  end
  return res, i
end


local char_func_map = {
  [ '"' ] = parse_string,
  [ "0" ] = parse_number,
  [ "1" ] = parse_number,
  [ "2" ] = parse_number,
  [ "3" ] = parse_number,
  [ "4" ] = parse_number,
  [ "5" ] = parse_number,
  [ "6" ] = parse_number,
  [ "7" ] = parse_number,
  [ "8" ] = parse_number,
  [ "9" ] = parse_number,
  [ "-" ] = parse_number,
  [ "t" ] = parse_literal,
  [ "f" ] = parse_literal,
  [ "n" ] = parse_literal,
  [ "[" ] = parse_array,
  [ "{" ] = parse_object,
}


parse = function(str, idx)
  local chr = str:sub(idx, idx)
  local f = char_func_map[chr]
  if f then
    return f(str, idx)
  end
  decode_error(str, idx, "unexpected character '" .. chr .. "'")
end


function json.decode(str)
  if type(str) ~= "string" then
    error("expected argument of type string, got " .. type(str))
  end
  local res, idx = parse(str, next_char(str, 1, space_chars, true))
  idx = next_char(str, idx, space_chars, true)
  if idx <= #str then
    decode_error(str, idx, "trailing garbage")
  end
  return res
end

-- END OF JSON LIBRARY

-------------------------------------------------------------------------
--
-- // Code: DO NOT EDIT BEYOND THIS POINT //
--
-------------------------------------------------------------------------

HOST_PORT = 49080
AEM_GroupPersistence = {}
AEM_IntruderNames = {}

-- ======================================================================
-- Log
-- ======================================================================

local function messageToAll(message, t)
	if MODULE_DEBUG then
		trigger.action.outText(message, t or 15)
	end
end

local function messageToCoalition(coalition, message, t)
    if MODULE_DEBUG then
        trigger.action.outTextForCoalition(coalition, message, t)
    end
end

local function printBootStatus()
    env.info("==================================================")
    env.info(" AEM COMMANDER: SCRIPT LOADED")
    env.info("==================================================")
    
    -- Feature Toggles
    env.info(" -> MODULE_CSAR: " .. tostring(MODULE_CSAR))
	env.info(" -> MODULE_CIV_TRAFFIC: " .. tostring(MODULE_CIV_TRAFFIC))
	env.info(" -> MODULE_WILDFIRES: " .. tostring(MODULE_WILDFIRES))
	env.info(" -> MODULE_QRA: " .. tostring(MODULE_QRA))
	env.info(" -> MODULE_DEBUG: " .. tostring(MODULE_DEBUG))
    
    -- Network info
    if AUTO_CONNECT then
	    env.info(" -> TCP BRIDGE: " .. tostring(HOST_IP) .. ":" .. tostring(HOST_PORT))
    else 
	    env.info(" -> TCP BRIDGE MANUAL CONNECTION")
    end
    
    -- Basic Settings
    env.info(" -> ISR UPDATE FREQ (RED): " .. tostring(SCHEDULER_ISR_FREQ_RED) .. "s")
    env.info(" -> ISR UPDATE FREQ (BLUE): " .. tostring(SCHEDULER_ISR_FREQ_BLUE) .. "s")
    
    env.info("==================================================")
    
    -- Feedback in-game
    messageToAll("AEM Commander loaded successfully.", 15)
end

-- ======================================================================
-- AEM NETWORK BRIDGE
-- ======================================================================

package.path  = package.path..";.\\LuaSocket\\?.lua;"
package.cpath = package.cpath..";.\\LuaSocket\\?.dll;"

local socket = require("socket")
local tcp_conn = nil
local AEM_Socket_Retries = 0
local menuConnectServer = nil
local FIND_IP_COUNTER = IP_RANGE_FROM
local scan_initialized = false

-- Helper function to replace the last number of the IP
local function setHostIP(newOctet)
    -- Uses regex to capture everything up to the final dot in the IP string
    local baseIP = string.match(HOST_IP, "^(.*%.)%d+$")
    if baseIP then
        HOST_IP = baseIP .. tostring(newOctet)
        trigger.action.outText("AEM Commander HQ IP updated to: " .. HOST_IP, 10)
    else
        trigger.action.outText("AEM Commander Error: Malformed Base IP", 10)
    end
end

local function SendToNode(dataType, coalitionStr, payload)
    if not tcp_conn then return end

    local message = {
        type = dataType,
        coalition = string.upper(coalitionStr),
        data = payload
    }
    
    local success, jsonString = pcall(json.encode, message)
    if success then
        local _, err = tcp_conn:send(jsonString .. "\n")
        
        if err and err ~= "timeout" then
			messageToAll("AEM Commander: connection with HQ lost", 15)
            env.info("AEM Commander disconnected while sending data: " .. tostring(err))
            tcp_conn:close()
            tcp_conn = nil
        end
    else
		messageToAll("AEM Commander: failed to send intelligence to HQ", 15)
        env.info("AEM Commander: Error encoding JSON for " .. dataType)
    end
end

local function AEM_ConnectTCP()
    tcp_conn = socket.tcp()
    tcp_conn:settimeout(0.5) 
	local success, err = tcp_conn:connect(HOST_IP, HOST_PORT)
	if not success then
        messageToAll("AEM Commander: failed to init connection with HQ", 15)
        env.info("AEM Commander failed to init TCP " .. HOST_IP .. ":" .. HOST_PORT .. " - " .. tostring(err))
        tcp_conn = nil
    else
        tcp_conn:settimeout(0)
        env.info("AEM Commander: TCP Connection established successfully!")
		messageToAll("AEM Commander: connection with HQ established", 15)
		SendToNode("INIT", "ALL", { 
            mission_name = MISSION_NAME, 
            ballistic_range = BALLISTIC_MISSILE_RANGE,
            theatre = env.mission.theatre
        })
        if menuConnectServer ~= nil then
            missionCommands.removeItem(menuConnectServer)
            menuConnectServer = nil
        end

        -- Scan battlefield and send initial report
        timer.scheduleFunction(ExportOrderOfBattle, nil, timer.getTime() + 1)
        timer.scheduleFunction(ExportGoals, nil, timer.getTime() + 2)
        timer.scheduleFunction(ExportBorders, nil, timer.getTime() + 3)
        timer.scheduleFunction(ExportAirbases, nil, timer.getTime() + 4)
    end
end

function AEM_ReceiveOrders(jsonString)
    local success, msg = pcall(json.decode, jsonString)
    
    if success and msg then
        if msg.type == "ORDERS" then
            if ProcessAIOrders then
                ProcessAIOrders(msg.actions, msg.coalition)
            end   
        elseif msg.type == "MESSAGE" then
            local side = string.upper(msg.coalition)
            local dcsCoalition = (side == "RED") and coalition.side.RED or (side == "BLUE" and coalition.side.BLUE or coalition.side.ALL)
            
            if dcsCoalition == coalition.side.ALL then
                messageToAll("AEM Commander: " .. tostring(msg.text), 15)
            else
                messageToCoalition(dcsCoalition, "AEM Commander: " .. tostring(msg.text), 15)
            end
        end
    else
        messageToAll("AEM Commander: failed to recieve orders from HQ", 15)
        env.info("AEM Commander: Error decoding tasks or JSON malformed.")
    end

end

local function AEM_NetworkLoop()
    
    if not tcp_conn then
		if not FIND_IP and AEM_Socket_Retries >= SOCKET_MAX_RETRIES then
            env.info("AEM Commander: max TCP retires reached (" .. SOCKET_MAX_RETRIES .. "). Stopping network loop.")
            messageToAll("AEM Commander: HQ offline. Free flight.", 15)
            return nil
        end
        AEM_Socket_Retries = AEM_Socket_Retries + 1
        AEM_ConnectTCP()
        if not tcp_conn then
            if FIND_IP then
                if scan_initialized then
                    FIND_IP_COUNTER = FIND_IP_COUNTER + 1
                else
                    FIND_IP_COUNTER = IP_RANGE_FROM
                    scan_initialized = true
                end
                if FIND_IP_COUNTER <= IP_RANGE_TO then
                    setHostIP(FIND_IP_COUNTER)
                    return timer.getTime() + 1 -- Reintentar en 1 segundos
                else
                    env.info("AEM Commander: server IP not found in range (" .. IP_RANGE_FROM .. " - " .. IP_RANGE_TO .. "). Stopping network loop.")
                    messageToAll("AEM Commander: HQ offline. Free flight.", 15)
                    return nil
                end
            else
                return timer.getTime() + 5 -- Reintentar en 5 segundos
            end
        end
    end
	
	if tcp_conn then
        AEM_Socket_Retries = 0
    end

	-- Read new data
    while true do
        local line, err = tcp_conn:receive("*l")
        
        if line then
            AEM_ReceiveOrders(line)
        else
            if err == "closed" then
				messageToAll("AEM Commander: connection with HQ lost", 15)
                env.info("AEM Commander: La conexión TCP fue cerrada por el servidor.")
                tcp_conn:close()
                tcp_conn = nil
                return timer.getTime() + 5
			elseif err == "timeout" then
                -- No new data
                break
            else
                env.info("AEM Commander unexpected TCP error: " .. tostring(err))
                tcp_conn:close()
                tcp_conn = nil
                return timer.getTime() + 5
            end
        end
    end

    return timer.getTime() + 0.1 -- Ejecuta este chequeo 10 veces por segundo
end

-- ======================================================================
-- Event handlers
-- ======================================================================

AEM_Events_Red = {}
AEM_Events_Blue = {}

local function PushEvent(coalitionStr, eventData)
    local q = (string.lower(coalitionStr) == "red") and AEM_Events_Red or AEM_Events_Blue
    table.insert(q, eventData)
end

local function FlushEvents()
    if #AEM_Events_Red > 0 then
        SendToNode("EVENTS", "RED", AEM_Events_Red)
        AEM_Events_Red = {} 
    end
    if #AEM_Events_Blue > 0 then
        SendToNode("EVENTS", "BLUE", AEM_Events_Blue)
        AEM_Events_Blue = {}
    end
end

SCHEDULER:New(nil, FlushEvents, {}, 10, 30)

local AEM_DeathHandler = {}
function AEM_DeathHandler:onEvent(event)
    -- Only listen for Dead or Crash events
    if event.id == world.event.S_EVENT_DEAD or event.id == world.event.S_EVENT_CRASH then
        if not event.initiator then return end
        
        -- Ignore missiles, bombs, and scenery objects
        local success, category = pcall(function() return event.initiator:getCategory() end)
        if not success or (category ~= Object.Category.UNIT and category ~= Object.Category.STATIC) then
            return
        end

        if event.initiator.getPlayerName and event.initiator:getPlayerName() then
            return
        end
        
        local targetGroupName = nil
        local targetUnitName = nil
        local coalStr = nil

        pcall(function()
            -- Get Coalition
            local c = event.initiator:getCoalition()
            if c == 1 then coalStr = "red"
            elseif c == 2 then coalStr = "blue" end
            
            -- Try to get Group Name first
            if event.initiator.getGroup then
                local grp = event.initiator:getGroup()
                if grp then
                    targetGroupName = grp:getName()
                end
            end
            
            -- Fallback to Unit Name
            targetUnitName = event.initiator:getName()

            if not targetGroupName and targetUnitName then
                -- Match everything up to the last dash followed by digits
                targetGroupName = string.match(targetUnitName, "^(.*)-%d+$") or targetUnitName
            end

        end)

        if targetGroupName and AEM_IntruderNames[targetGroupName] then return end

        if targetUnitName and coalStr then
            env.info("AEM Commander: unit destroyed -> " .. tostring(targetUnitName))
            PushEvent(coalStr, {
                type = "destroyed",
                coalition = coalStr,
                unitName = targetUnitName,
                groupName = targetGroupName
            })
            FlushEvents() -- Send to Node.js immediately
        end
    end
end
world.addEventHandler(AEM_DeathHandler)

-- Player take-offs consume supplies of the airbase
local AEM_SortieHandler = {}
function AEM_SortieHandler:onEvent(event)
    if event.id ~= world.event.S_EVENT_TAKEOFF or not event.initiator then return end
    pcall(function()
        if not (event.initiator.getPlayerName and event.initiator:getPlayerName()) then return end
        local c = event.initiator:getCoalition()
        local side = (c == coalition.side.RED) and "red" or ((c == coalition.side.BLUE) and "blue" or nil)
        if not side then return end
        local name = event.place and event.place.getName and event.place:getName()
        if not name then return end
        PushEvent(side, { type = "player_sortie", coalition = side, airbase = name })
    end)
end
world.addEventHandler(AEM_SortieHandler)

-- ======================================================================
-- GOAL MONITOR
--
-- Evaluates goals against the real state of the world (Node only decides which goals exist).
-- Node sends the goals to watch with a "goal_config" action; this script answers with
-- "goal_status" events: { id, state = COMPLETED | AVAILABLE (reopened), progress = 0..1, warning }.
--
--   strike / bm_depot : baseline of enemy units + statics inside the zone; completed when
--                       destroy_pct % of them are gone, whoever destroyed them (players included)
--   conquer           : no enemy ground units inside the zone while a friendly ground unit that was NOT there
--                       at baseline stays in it for hold_sec. Once completed, it reopens if enemy ground
--                       units stay in the zone for GOAL_CONQUER_LOSE seconds
--   deploy_infantry   : min_units alive units of the AEM infantry template inside the zone
--   resupply          : a friendly TRANSPORT_LOGISTICS group inside the zone: landed / stopped (helicopters,
--                       convoys) or flying over it (airplanes drop the supplies)
--
-- Zone properties (all optional): destroy_pct, hold_sec, min_units. Defaults below can be overridden
-- in aem-commander-values.lua.
--
-- PLACE this block after the AEM_DeathHandler (it needs PushEvent / FlushEvents / messageToAll).
-- ======================================================================

GOAL_MONITOR_INTERVAL = GOAL_MONITOR_INTERVAL or 15    -- seconds between evaluations
GOAL_SNAPSHOT_DELAY   = GOAL_SNAPSHOT_DELAY   or 20    -- seconds a new goal waits before taking its baseline
GOAL_DESTROY_PCT      = GOAL_DESTROY_PCT      or 80    -- % of the baseline targets to destroy
GOAL_CONQUER_HOLD     = GOAL_CONQUER_HOLD     or 300   -- seconds the zone must be held
GOAL_CONQUER_LOSE     = GOAL_CONQUER_LOSE     or 120   -- seconds of enemy presence to lose a conquered zone
local GOAL_PROGRESS_STEP = 0.05                        -- minimum change that is reported to Node

local AEM_Goals = {}   -- id -> tracker

local function goalOwnSide(side) return (side == "red") and coalition.side.RED or coalition.side.BLUE end
local function goalEnemySide(side) return (side == "red") and coalition.side.BLUE or coalition.side.RED end

-- "air" | "heli" | "ship" | "structure" | "ground"
local function goalUnitClass(unit)
    local desc = unit:getDesc()
    local c = desc and desc.category
    if c == Unit.Category.AIRPLANE then return "air"
    elseif c == Unit.Category.HELICOPTER then return "heli"
    elseif c == Unit.Category.SHIP then return "ship"
    elseif c == Unit.Category.STRUCTURE then return "structure"
    end
    return "ground"
end

-- Calls fn(obj, kind) for every unit / static inside the goal circle (any altitude). kind = "unit" | "static"
local function scanGoalZone(g, fn)
    local p, r = g.point, g.radius
    local volume = {
        id = world.VolumeType.BOX,
        params = {
            min = { x = p.x - r, y = -1000, z = p.z - r },
            max = { x = p.x + r, y = 30000, z = p.z + r }
        }
    }
    local r2 = r * r
    world.searchObjects({ Object.Category.UNIT, Object.Category.STATIC }, volume, function(obj)
        pcall(function()
            if obj and obj:isExist() then
                local pt = obj:getPoint()
                local dx, dz = pt.x - p.x, pt.z - p.z
                if dx * dx + dz * dz <= r2 then
                    fn(obj, (obj:getCategory() == Object.Category.STATIC) and "static" or "unit")
                end
            end
        end)
        return true
    end)
end

-- Targets of a strike goal: enemy units and statics at baseline (aircraft in flight and the commander's own
-- reserve statics are ignored: the latter disappear when AEM launches them, they are not "destroyed")
local function takeGoalBaseline(g)
    g.targets, g.total, g.baseFriends = {}, 0, {}
    local enemy, own = goalEnemySide(g.side), goalOwnSide(g.side)
    local reserve = (STATIC_RESOURCE and STATIC_RESOURCE ~= "" and STATIC_RESOURCE ~= "NONE") and STATIC_RESOURCE or nil

    scanGoalZone(g, function(obj, kind)
        local name = obj:getName()
        local c = obj:getCoalition()
        if c == enemy then
            if reserve and string.find(name, reserve, 1, true) == 1 then return end
            if kind == "unit" then
                local cls = goalUnitClass(obj)
                if cls == "air" or cls == "heli" then return end
            end
            g.targets[name] = kind
            g.total = g.total + 1
        elseif c == own and kind == "unit" and goalUnitClass(obj) == "ground" then
            g.baseFriends[name] = true
        end
    end)

    g.snapped = true
    env.info(string.format("AEM GoalMonitor: baseline of %s (%s): %d targets", g.id, g.type, g.total))
    if (g.type == "strike" or g.type == "bm_depot") and g.total == 0 then
        PushEvent(g.side, { type = "goal_status", coalition = g.side, id = g.id,
            warning = "no enemy unit or static inside the zone when the mission started: the goal can never be completed by the monitor (use completion=order or fix the zone)" })
    end
end

local function goalTargetAlive(name, kind)
    local obj = (kind == "static") and StaticObject.getByName(name) or Unit.getByName(name)
    if not (obj and obj:isExist()) then return false end
    local ok, life = pcall(function() return obj:getLife() end)
    return (not ok) or (life == nil) or life > 0
end

-- returns progress (0..1), done
local function evalGoalDestroy(g)
    if g.total == 0 then return 0, false end
    local dead = 0
    for name, kind in pairs(g.targets) do
        if not goalTargetAlive(name, kind) then dead = dead + 1 end
    end
    local needed = (g.destroyPct or GOAL_DESTROY_PCT) / 100
    local fraction = dead / g.total
    return math.min(1, fraction / needed), fraction >= needed
end

-- returns enemy ground units, friendly ground units that were not there at baseline
local function countGoalGround(g)
    local enemies, friends = 0, 0
    local enemy, own = goalEnemySide(g.side), goalOwnSide(g.side)
    scanGoalZone(g, function(obj, kind)
        if kind ~= "unit" or goalUnitClass(obj) ~= "ground" then return end
        local c = obj:getCoalition()
        if c == enemy then enemies = enemies + 1
        elseif c == own and not g.baseFriends[obj:getName()] then friends = friends + 1 end
    end)
    return enemies, friends
end

local function countGoalInfantry(g)
    local template = (g.side == "red") and RED_INFANTRY or BLUE_INFANTRY
    local own, n = goalOwnSide(g.side), 0
    if not template or template == "NONE" then return 0 end
    scanGoalZone(g, function(obj, kind)
        if kind ~= "unit" or obj:getCoalition() ~= own then return end
        local grp = obj:getGroup()
        if grp and string.find(grp:getName(), template, 1, true) then n = n + 1 end
    end)
    return n
end

local function goalLogisticsArrived(g)
    local own, arrived = goalOwnSide(g.side), false
    scanGoalZone(g, function(obj, kind)
        if arrived or kind ~= "unit" or obj:getCoalition() ~= own then return end
        local grp = obj:getGroup()
        if not (grp and string.find(string.upper(grp:getName()), "TRANSPORT_LOGISTICS", 1, true)) then return end
        if goalUnitClass(obj) == "air" then
            arrived = true                                   -- airdrop: the airplane flies over the zone
        else
            local v = obj:getVelocity()
            local speed = v and math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z) or 0
            if (not obj:inAir()) and speed < 3 then arrived = true end
        end
    end)
    return arrived
end

local function sendGoalStatus(g, state, progress)
    PushEvent(g.side, { type = "goal_status", coalition = g.side, id = g.id, state = state, progress = progress })
    if state then FlushEvents() end                          -- state changes go out immediately, progress waits for the scheduler
end

local function evaluateGoal(g, now)
    -- A conquered zone is watched to detect that it was lost again
    if g.completed then
        if g.type ~= "conquer" and g.type ~= "border_crossing" then return end
        local enemies = countGoalGround(g)
        if enemies > 0 then
            g.loseSince = g.loseSince or now
            if now - g.loseSince >= GOAL_CONQUER_LOSE then
                g.completed, g.loseSince, g.holdSince, g.progress = false, nil, nil, 0
                messageToAll("AEM Commander: " .. g.id .. " has been lost to the enemy", 15)
                sendGoalStatus(g, "AVAILABLE", 0)
            end
        else
            g.loseSince = nil
        end
        return
    end

    local progress, done = 0, false
    if g.type == "strike" or g.type == "bm_depot" then
        progress, done = evalGoalDestroy(g)
    elseif g.type == "conquer" or g.type == "border_crossing" then
        local enemies, friends = countGoalGround(g)
        if (not g.locked) and enemies == 0 and friends > 0 then
            g.holdSince = g.holdSince or now
            local held = now - g.holdSince
            local needed = g.holdSec or GOAL_CONQUER_HOLD
            progress, done = math.min(1, held / math.max(needed, 1)), held >= needed
        else
            g.holdSince = nil
        end
    elseif g.type == "deploy_infantry" then
        local needed = g.minUnits or 1
        local n = countGoalInfantry(g)
        progress, done = math.min(1, n / needed), n >= needed
    elseif g.type == "resupply" then
        done = goalLogisticsArrived(g)
        progress = done and 1 or 0
    end

    if done and g.locked then done = false end               -- prerequisites first: it completes on the first tick after unlocking

    if done then
        g.completed, g.progress = true, 1
        messageToAll("AEM Commander: goal " .. g.id .. " completed", 15)
        env.info("AEM GoalMonitor: goal completed -> " .. g.id)
        sendGoalStatus(g, "COMPLETED", 1)
    elseif math.abs(progress - (g.progress or 0)) >= GOAL_PROGRESS_STEP then
        g.progress = progress
        sendGoalStatus(g, nil, progress)
    end
end

local function goalMonitorTick()
    local now = timer.getTime()
    for id, g in pairs(AEM_Goals) do
        if not g.snapped then
            if now >= g.snapAt then
                local ok, err = pcall(takeGoalBaseline, g)
                if not ok then env.info("AEM GoalMonitor: baseline error " .. id .. ": " .. tostring(err)) end
            end
        else
            local ok, err = pcall(evaluateGoal, g, now)
            if not ok then env.info("AEM GoalMonitor: error evaluating " .. id .. ": " .. tostring(err)) end
        end
    end
    return timer.getTime() + GOAL_MONITOR_INTERVAL
end

-- Called by ProcessAIOrders with the full list of goals to watch (replaces the previous list)
function AEM_GoalMonitor_SetConfig(goals)
    local seen, count = {}, 0
    for _, c in ipairs(goals or {}) do
        local id, side = c.id, string.lower(c.side or "")
        if id and (side == "red" or side == "blue") then
            seen[id] = true
            count = count + 1
            local g = AEM_Goals[id]
            local radius = tonumber(c.radius) or 3000
            local moved = g and (math.abs(g.lat - c.lat) > 1e-6 or math.abs(g.lon - c.lon) > 1e-6
                or g.radius ~= radius or g.side ~= side or g.type ~= c.type)
            if (not g) or moved then       -- new or edited goal: new baseline
                g = { id = id, snapped = false, progress = 0, snapAt = timer.getTime() + GOAL_SNAPSHOT_DELAY }
                AEM_Goals[id] = g
            end
            g.side, g.type, g.lat, g.lon, g.radius = side, c.type, c.lat, c.lon, radius
            g.point = COORDINATE:NewFromLLDD(c.lat, c.lon):GetVec3()
            g.locked = c.locked and true or false
            g.completed = c.completed and true or false
            g.destroyPct, g.holdSec, g.minUnits = tonumber(c.destroy_pct), tonumber(c.hold_sec), tonumber(c.min_units)
        end
    end
    for id in pairs(AEM_Goals) do
        if not seen[id] then AEM_Goals[id] = nil end
    end
    env.info("AEM GoalMonitor: watching " .. count .. " goals")
end

timer.scheduleFunction(goalMonitorTick, nil, timer.getTime() + 10)

-- ======================================================================
-- Order of Battle
--
-- Generates the initial force composition and available resources.
-- ======================================================================

-- HELPER: Guess Mission from Group Name and return as an Array
local function GetMissionsFromName(groupName)
    local upperName = string.upper(groupName)
    local missions = {}
    
    -- Aereal combat missions
    if string.find(upperName, "INTERCEPT") then table.insert(missions, "INTERCEPT") end
    if string.find(upperName, "CAP") then table.insert(missions, "CAP") end
    if string.find(upperName, "SEAD") then table.insert(missions, "SEAD") end
    if string.find(upperName, "CAS") then table.insert(missions, "CAS") end
    if string.find(upperName, "STRIKE") then table.insert(missions, "STRIKE") end
    if string.find(upperName, "ANTI%-SHIP") then table.insert(missions, "ANTI-SHIP") end
    if string.find(upperName, "ESCORT") then table.insert(missions, "ESCORT") end
	if string.find(upperName, "CSAR") then table.insert(missions, "CSAR") end

    -- Ground combat missions
    if string.find(upperName, "ASSAULT") then table.insert(missions, "ASSAULT") end
    if string.find(upperName, "FIRE_SUPPORT") then table.insert(missions, "FIRE_SUPPORT") end
    if string.find(upperName, "BALLISTIC") then table.insert(missions, "BALLISTIC") end

    -- Transport and logistic missions
    if string.find(upperName, "TRANSPORT_TROOPS") then table.insert(missions, "TRANSPORT_TROOPS") end
    if string.find(upperName, "TRANSPORT_LOGISTICS") then table.insert(missions, "TRANSPORT_LOGISTICS") end
    
    -- Non-IA controlled units
    if string.find(upperName, "AWACS") then table.insert(missions, "AWACS") end
    if string.find(upperName, "TANKER") then table.insert(missions, "TANKER") end
    if string.find(upperName, "EW") then table.insert(missions, "EW") end
    if string.find(upperName, "SAM") then table.insert(missions, "SAM") end
    if string.find(upperName, "AAA") then table.insert(missions, "AAA") end
    
    -- Default if no keywords matched
    if #missions == 0 then table.insert(missions, "Idle") end
    
    return missions
end

-- HELPER: Get Category for Statics based on DCS internal descriptors
local function GetCategoryFromDCSStatic(staticObj)
    local dcsStatic = staticObj:GetDCSObject()
    
    if dcsStatic then
        local desc = dcsStatic:getDesc()
        
        if desc and desc.category then
            if desc.category == Unit.Category.AIRPLANE then 
                return "Air"
			elseif desc.category == Unit.Category.HELICOPTER then
				return "Helo"
            elseif desc.category == Unit.Category.GROUND_UNIT or desc.category == Unit.Category.STRUCTURE then 
                return "Ground"
            elseif desc.category == Unit.Category.SHIP then 
                return "Naval"
            end
        end
    end
    
    return "Unknown" -- Fallback assumption
end

-- ======================================================================
-- Performance Optimization: Cached Airbases
-- ======================================================================
local AEM_CachedAirbases = nil

local function GetFastAirbasePresence(vec3)
    if not vec3 then return "" end
    
    -- Build the cache only once
    if not AEM_CachedAirbases then
        AEM_CachedAirbases = {}
        if world and world.getAirbases then
            for _, airbase in pairs(world.getAirbases()) do
                if airbase and airbase:isExist() then
                    local point = airbase:getPoint()
                    table.insert(AEM_CachedAirbases, {
                        name = airbase:getName(),
                        x = point.x,
                        z = point.z
                    })
                end
            end
        end
    end

    local closestName = ""
    local minDistSq = 25000000 -- 5000m squared (equivalent to your 5km check)

    -- Ultra-fast native Lua distance check
    for _, base in ipairs(AEM_CachedAirbases) do
        local dx = vec3.x - base.x
        local dz = vec3.z - base.z
        local distSq = (dx * dx) + (dz * dz) -- 2D distance calculation
        
        if distSq < minDistSq then
            minDistSq = distSq
            closestName = base.name
        end
    end

    return closestName
end

function ExportOrderOfBattle()

    env.info("==================================================")
    env.info(" AEM COMMANDER: ORDER OF BATTLE")
    env.info("==================================================")

    local active_red = {}
    local active_blue = {}
    local available_red_list = {}
    local available_blue_list = {}
	local AEM_Pool_Red = {}
    local AEM_Pool_Blue = {}

    -- 1. DETECT ACTIVE FORCES (Deployed Groups)
    local ActiveSet = SET_GROUP:New():FilterStart()
    
	env.info("Active groups:")
	
    ActiveSet:ForEachGroup(function(group)
        local groupName = group:GetName()
        local coalitionVal = group:GetCoalition()
        
		if coalitionVal ~= coalition.side.NEUTRAL and group:IsAlive() then
            local firstUnit = group:GetFirstUnitAlive()
            if firstUnit then
                local unitType = firstUnit:GetTypeName()
                local category = "Unknown"
                
                if group:IsAir() then category = "Air"
                elseif group:IsGround() then category = "Ground"
                elseif group:IsShip() then category = "Naval"
                end

                local coord = group:GetCoordinate()
                local lat, lon = coord:GetLLDDM()
                
                -- Determine Airbase Presence
                local nearestBase = coord:GetClosestAirbase()
                local airbaseName = ""
                if nearestBase and coord:Get2DDistance(nearestBase:GetCoordinate()) < 5000 then
                    airbaseName = nearestBase:GetName()
                end

                local entry = {
                    category = category,
                    count = group:CountAliveUnits(),
                    location = { lat = lat, long = lon },
                    airbase = airbaseName,
                    mission = GetMissionsFromName(groupName),
                    type = unitType,
                    id = groupName -- Useful for app tracking
                }
				
				local key = string.format("%s|%s|%s", airbaseName, unitType, table.concat(entry.mission, ","))
				env.info(" -> " .. key .. " (" .. coalitionVal .. ")")
                
                if coalitionVal == coalition.side.RED then
                    table.insert(active_red, entry)
                else
                    table.insert(active_blue, entry)
                end
            end
        end
    end)

    -- 2. DETECT AVAILABLE RESOURCES (Statics with Prefix)
    -- This now populates the Global Pools: AEM_Pool_Red / AEM_Pool_Blue
    local StaticSet = SET_STATIC:New():FilterPrefixes(STATIC_RESOURCE):FilterStart()
    
    -- Reset pools just in case
    AEM_Pool_Red = {}
    AEM_Pool_Blue = {}
	
	env.info("Static units:")

    StaticSet:ForEachStatic(function(static)
        local coalitionVal = static:GetCoalition()
        
        if coalitionVal ~= coalition.side.NEUTRAL then
            local typeName = static:GetTypeName()
            local staticName = static:GetName()
            local category = GetCategoryFromDCSStatic(static)
            
            local coord = static:GetCoordinate()
			
			-- Determine Airbase Presence (Optimized)
			local rawPoint = coord:GetVec3()
            local airbaseName = GetFastAirbasePresence(rawPoint)
			
			local staticMissions = GetMissionsFromName(staticName)
            table.sort(staticMissions)
            local missionString = table.concat(staticMissions, "_")

            -- Create Key for Dictionary: "AirbaseName|UnitTypeName|Missions"
            local key = string.format("%s|%s|%s", airbaseName, typeName, missionString)
			env.info(" -> " .. key .. " (" .. coalitionVal .. ")")
            
            -- Select the correct global pool
            local dict = (coalitionVal == coalition.side.RED) and AEM_Pool_Red or AEM_Pool_Blue
            
            if not dict[key] then
                local lat, lon = coord:GetLLDDM()
                dict[key] = {
                    category = category,
                    count = 0,
                    location = { lat = lat, long = lon },
                    airbase = airbaseName,
                    mission = staticMissions, -- Pass the accurately parsed array
                    type = typeName,
                    static_ids = {}
                }
            end
            
            dict[key].count = dict[key].count + 1
            table.insert(dict[key].static_ids, staticName)
			
        end
    end)

    -- Convert the Global Dictionary Pools back to Arrays for the JSON export
    for _, res in pairs(AEM_Pool_Red) do table.insert(available_red_list, res) end
    for _, res in pairs(AEM_Pool_Blue) do table.insert(available_blue_list, res) end

	SendToNode("ACTIVE", "RED", active_red)
    SendToNode("ACTIVE", "BLUE", active_blue)
    SendToNode("AVAILABLE", "RED", available_red_list)
    SendToNode("AVAILABLE", "BLUE", available_blue_list)

    env.info("==================================================")
    messageToAll("AEM: Order of Battle Exported", 15)
end

-- ======================================================================
-- Mission Goals
--
-- Exports mission goals defined by trigger zones with GOAL_RED / GOAL_BLUE
-- ======================================================================

function ExportGoals()
    local goals_red = {}
    local goals_blue = {}

    local RESERVED_GOAL_KEYS = { id = true, target_area = true, radius = true }

    -- Parse env.mission.triggers.zones to directly read DCS Zone Properties
    if env.mission and env.mission.triggers and env.mission.triggers.zones then
        for _, zoneData in pairs(env.mission.triggers.zones) do
            local zoneName = zoneData.name
            
            if zoneName and (string.find(zoneName, "^GOAL_RED") or string.find(zoneName, "^GOAL_BLUE")) then
			
                local mooseZone = ZONE:FindByName(zoneName)
                if not mooseZone then
                    env.info("AEM: goal zone not found by MOOSE, skipped: " .. zoneName)
                else
                    local coord = mooseZone:GetCoordinate()
                    local lat, lon = coord:GetLLDDM()
                    local entry = {
                        id = zoneName,
                        target_area = { lat = lat, long = lon },
                        radius = zoneData.radius or 3000
                    }
                    if zoneData.properties then
                        for _, prop in pairs(zoneData.properties) do
                            if not RESERVED_GOAL_KEYS[prop.key] then entry[prop.key] = prop.value end
                        end
                    end
                    if string.find(zoneName, "^GOAL_RED") then table.insert(goals_red, entry)
                    elseif string.find(zoneName, "^GOAL_BLUE") then table.insert(goals_blue, entry) end
                end
                
            end
        end
    end

    -- Write to JSON Files
    SendToNode("GOALS", "RED", goals_red)
    SendToNode("GOALS", "BLUE", goals_blue)

    messageToAll("AEM: Mission Goals Exported", 15)
end

-- ======================================================================
-- Map Borders
--
-- Exports the route points of specific late-activation groups to define borders
-- ======================================================================

function ExportBorders()
    
    -- Helper function to extract waypoints from a group's template
    local function GetGroupRouteCoordinates(groupName)
        local coordsArray = {}
        
        -- Find the group in the MOOSE database (works perfectly for late activation)
        local groupObj = GROUP:FindByName(groupName)
        
        if groupObj then
            -- Get the internal Mission Editor template for the group
            local template = groupObj:GetTemplate()
            
            if template and template.route and template.route.points then
                for _, wp in ipairs(template.route.points) do
                    -- In the DCS Mission Editor table, x is North/South, y is East/West
                    local coord = COORDINATE:NewFromVec2({x = wp.x, y = wp.y})
                    local lat, lon = coord:GetLLDDM()
                    
                    table.insert(coordsArray, {
                        lat = lat,
                        long = lon
                    })
                end
            end
        else
            env.info("AEM: Border group not found: " .. tostring(groupName))
        end
        
        return coordsArray
    end

    -- Extract both borders
	if (RED_BORDER) then
		local red_border_coords = GetGroupRouteCoordinates(RED_BORDER)
		SendToNode("BORDER", "RED", red_border_coords)
	end
	if (BLUE_BORDER) then
		local blue_border_coords = GetGroupRouteCoordinates(BLUE_BORDER)
		SendToNode("BORDER", "BLUE", blue_border_coords)
	end

    messageToAll("AEM: Borders Exported", 15)
end

function ExportAirbases()
    local list = {}
    if world and world.getAirbases then
        for _, ab in pairs(world.getAirbases()) do
            local ok, entry = pcall(function()
                if not ab:isExist() then return nil end
                local desc = ab:getDesc()
                if not desc or desc.category ~= 0 then return nil end   -- airdromes only
                local lat, lon = COORDINATE:NewFromVec3(ab:getPoint()):GetLLDDM()
                return { name = ab:getName(), lat = lat, lon = lon, coalition = ab:getCoalition() }
            end)
            if ok and entry then table.insert(list, entry) end
        end
    end
    SendToNode("AIRBASES", "ALL", list)
end

-- ======================================================================
-- ISR (Intelligence, Surveillance, Reconnaissance)
--
-- Updates the situation of enemy forces detected
-- ======================================================================

local RedActiveSet = SET_GROUP:New():FilterCoalitions("red"):FilterStart()
local BlueActiveSet = SET_GROUP:New():FilterCoalitions("blue"):FilterStart()

local BlueRecceSet = SET_GROUP:New():FilterPrefixes(BLUE_EW):FilterStart()
local BlueIntel = DETECTION_AREAS:New(BlueRecceSet, 30000)
BlueIntel:Start()

local RedRecceSet = SET_GROUP:New():FilterPrefixes(RED_EW):FilterStart()
local RedIntel = DETECTION_AREAS:New(RedRecceSet, 30000)
RedIntel:Start()

local RedSamSet = SET_GROUP:New():FilterPrefixes(RED_SAM):FilterStart()
local BlueSamSet = SET_GROUP:New():FilterPrefixes(BLUE_SAM):FilterStart()

local ContactTracks = {}

-- Función auxiliar para extraer datos de todos los grupos vivos de un bando
local function GetActiveForcesData(ActiveSet)
    local active_forces = {}
    
    ActiveSet:ForEachGroupAlive(function(group)
        local groupName = group:GetName()
        local firstUnit = group:GetFirstUnitAlive()
        
        if firstUnit and not AEM_IntruderNames[groupName] then
            local unitType = firstUnit:GetTypeName()
            local category = "Unknown"
            
            if group:IsAir() then category = "Air"
            elseif group:IsGround() then category = "Ground"
            elseif group:IsShip() then category = "Naval"
            end

            local coord = group:GetCoordinate()
            local lat, lon = coord:GetLLDDM()
            local heading = firstUnit:GetHeading() -- Obtenemos el rumbo (0-360)
            local alt_ft = math.floor(coord.y * 3.28084)
            local speed_kts = math.floor(firstUnit:GetVelocityKMH() * 0.539957)

			-- Determine Airbase Presence (Optimized)
            local rawPoint = coord:GetVec3()
            local airbaseName = GetFastAirbasePresence(rawPoint)

            local entry = {
                category = category,
                count = group:CountAliveUnits(),
                location = { lat = lat, long = lon, x = rawPoint.x, z = rawPoint.z },
                alt_ft = alt_ft,
                speed_kts = speed_kts,
                airbase = airbaseName,
                mission = (AEM_PlayerTasks and AEM_PlayerTasks[groupName] and { AEM_PlayerTasks[groupName].task }) or GetMissionsFromName(groupName),
                type = unitType,
                id = groupName,
                heading = math.floor(heading or 0),
                persistence_data = AEM_GroupPersistence[groupName]
            }
            
            table.insert(active_forces, entry)
        end
    end)
    
    return active_forces
end

-- Helper function to calculate heading/speed
local function GetTargetTelemetry(trackKey, currentCoord, timeNow)
    local speed = 0
    local heading = 0
    
    local trackData = ContactTracks[trackKey]
    if trackData then
        local timeDiff = timeNow - trackData.time
        if timeDiff > 0 then
            -- DCS Coordinates: x is North/South, z is East/West
            -- Extract raw primitive numbers to avoid Lua memory reference mutation
            local dx = currentCoord.x - trackData.x
            local dz = currentCoord.z - trackData.z
            
            -- Calculate 2D Distance
            local dist = math.sqrt((dx * dx) + (dz * dz))
            local speedMPS = dist / timeDiff
            speed = UTILS.MpsToKnots(speedMPS)
            
            -- Only update heading if moved a meaningful distance (> 50m)
            if dist > 50 then 
                local headingRad = math.atan2(dz, dx)
                heading = math.deg(headingRad)
                if heading < 0 then heading = heading + 360 end
            else
                -- Maintain previous heading if stationary/hovering
                heading = trackData.heading or 0 
            end
        end
    end
    
    -- Store raw coordinates (not the object) so they freeze in time
    ContactTracks[trackKey] = { 
        time = timeNow, 
        x = currentCoord.x, 
        z = currentCoord.z,
        heading = heading 
    }
    
    return speed, heading
end

-- Helper function to process an Intel object and return a JSON-ready array
local function ProcessIntelData(intelObject, detectorSide, targetSide, timeNow)

    local jsonArray = {}
	local detectedItems = intelObject:GetDetectedItems()
	
    for _, detectedItem in pairs(detectedItems) do
	
        local zone = detectedItem.Zone
        local zoneName = zone:GetName()
        local currentCoord = zone:GetCoordinate()
        local enemySet = detectedItem.Set 
        
        -- Create a unique track key to prevent Red and Blue from overwriting each other
        local trackKey = detectorSide .. "_" .. zoneName
		
		-- ----------------------------------------------------
        -- Gather Telemetry & Location
        -- ----------------------------------------------------
        local speed, heading = GetTargetTelemetry(trackKey, currentCoord, timeNow)
        local latNum, lonNum = currentCoord:GetLLDDM()
        
        -- Extract Altitude (currentCoord.y is in meters, convert to feet for standard aviation)
        local alt_ft = math.floor(currentCoord.y * 3.28084)
        
        local unitCount = enemySet:Count()
        
        -- ----------------------------------------------------
        -- Determine Type & Threat Score
        -- ----------------------------------------------------
		local threatClass = "Unknown"
        local threatScore = 0
        local firstUnit = enemySet:GetFirst()
        
        if firstUnit then
            if firstUnit:IsAir() then 
				threatClass = "CAP"
				
                -- Check helicopters first
                if firstUnit:HasAttribute("Attack helicopters") then
                    threatClass = "ATTACK_HELO"
                elseif firstUnit:HasAttribute("Transport helicopters") then
                    threatClass = "TRANSPORT_HELO"
                    
                -- Check specialized fixed-wing
                elseif firstUnit:HasAttribute("AWACS") then 
                    threatClass = "AWACS" 
                elseif firstUnit:HasAttribute("Tankers") then 
                    threatClass = "TANKER"
                elseif firstUnit:HasAttribute("Transports") then 
                    threatClass = "TRANSPORT"
                    
                -- Check combat fixed-wing
                elseif firstUnit:HasAttribute("Bombers") then 
                    -- Note: DCS categorizes dedicated ground-attack jets (A-10, Su-25) here too
                    threatClass = "STRIKE" 
                elseif firstUnit:HasAttribute("Multirole fighters") or firstUnit:HasAttribute("Fighters") then
                    threatClass = "CAP"
                end
                
                -- Base threat per aircraft
                local baseThreat = 10 
                
                -- Speed Modifiers
                if speed > 400 then baseThreat = baseThreat + 10      -- Fast Jet
                elseif speed > 250 then baseThreat = baseThreat + 5   -- Subsonic/Cruising
                else baseThreat = baseThreat - 5 end                  -- Helo/Slow Prop
                
                -- Altitude Modifiers
                if alt_ft < 3000 and speed > 350 then 
                    baseThreat = baseThreat + 20 -- Fast & Low (Strike Profile!)
                elseif alt_ft > 25000 then
                    baseThreat = baseThreat + 5 -- High Altitude (Fighter/Bomber)
                end
                
                -- Attribute Modifiers (If the radar was able to identify the exact type)
                if firstUnit:HasAttribute("Fighters") then baseThreat = baseThreat + 10 end
                if firstUnit:HasAttribute("Bombers") then baseThreat = baseThreat + 15 end
                
                threatScore = baseThreat
                
            elseif firstUnit:IsGround() then 
				threatClass = "GROUND"
				threatScore = 1 * unitCount
                
                -- 1. Anti-Air Threats (Highest priority for aviation safety)
                if firstUnit:HasAttribute("Air Defence") then
                    -- Distinguish between flak/guns and missile systems
                    if firstUnit:HasAttribute("AAA") then
                        threatClass = "AAA"
						threatScore = threatScore + 15
                    else
                        threatClass = "SAM"
						threatScore = threatScore + 30
                    end
                    
                -- 2. Indirect Fire Threats (Massive threat to stationary goals/bases)
                elseif firstUnit:HasAttribute("Artillery") or firstUnit:HasAttribute("MLRS") then
                    threatClass = "ARTILLERY"
					threatScore = threatScore + 5
                    
                -- 3. Direct Combat Threats (Threats to friendly troops)
                elseif firstUnit:HasAttribute("Tanks") or firstUnit:HasAttribute("IFV") or firstUnit:HasAttribute("APC") then
                    threatClass = "ARMOR"
					threatScore = threatScore + 10
                    
                -- 4. Unarmed/Supply (Soft targets)
                elseif firstUnit:HasAttribute("Unarmed vehicles") then
                    threatClass = "LOGISTICS"
                end
                
            elseif firstUnit:IsShip() then 
				threatClass = "NAVAL"
                
                -- 1. Strategic Naval Assets
                if firstUnit:HasAttribute("Aircraft Carriers") then
                    threatClass = "CARRIER"
					threatScore = 50
                    
                -- 2. Subsurface Threats
                elseif firstUnit:HasAttribute("Submarines") then
                    threatClass = "SUBMARINE"
					threatScore = 10
                    
                -- 3. Surface Combatants (Cruisers, Destroyers, Frigates - often carry heavy SAMs)
                elseif firstUnit:HasAttribute("Armed ships") then
                    threatClass = "WARSHIP"
					threatScore = 30
                    
                -- 4. Unarmed/Transport Ships
                elseif firstUnit:HasAttribute("Unarmed ships") then
                    threatClass = "LOGISTICS_NAVAL"
					threatScore = 1 * unitCount
                end
				
            end
        end

        local contactData = {
            id = zoneName,
            detectedBy = detectorSide,
            coalition = targetSide,
            type = threatClass,
            category = (firstUnit and firstUnit:IsAir()) and "Air" or "Ground",
            count = unitCount,
			location = { lat = latNum, long = lonNum },
            altitude_ft = alt_ft,
            speed_kts = math.floor(speed),
            heading = math.floor(heading),
			threat = threatClass,
            threat_score = math.floor(threatScore),
            timestamp = timeNow,
            unit_type = firstUnit and firstUnit:GetTypeName() or ""
        }
        
        local grp = firstUnit and firstUnit:GetGroup()
        if not (grp and AEM_IntruderNames[grp:GetName()]) then table.insert(jsonArray, contactData) end
    end
    
    return jsonArray
end

local function GetKnownSAMs(SamSet, targetCoalitionStr, detectorSideStr, timeNow)
    local jsonArray = {}

    SamSet:ForEachGroupAlive(function(group)
        local groupName = group:GetName()
        local firstUnit = group:GetFirstUnitAlive()
        
        if firstUnit then
            local coord = group:GetCoordinate()
            local latNum, lonNum = coord:GetLLDDM()
            local alt_ft = math.floor(coord.y * 3.28084)
            local unitCount = group:CountAliveUnits()

            table.insert(jsonArray, {
                id = groupName,
                detectedBy = "SIGINT/SATELLITE", -- Identificador inmersivo para la app
                coalition = targetCoalitionStr,
                type = "SAM",
                category = "Ground",
                count = unitCount,
                location = { lat = latNum, long = lonNum },
                altitude_ft = alt_ft,
                speed_kts = 0,
                heading = 0,
                threat = "SAM",
                threat_score = 30 + unitCount, -- Misma escala de puntos que en ProcessIntelData
                timestamp = timeNow,
                unit_type = firstUnit:GetTypeName()
            })
        end
    end)
    
    return jsonArray
end

SCHEDULER:New(nil, function()
	
	local timeNow = timer.getTime()
    -- Inteligencia dinámica (radares/EW rojos escaneando el espacio)
    local redJsonArray = ProcessIntelData(RedIntel, "RED", "BLUE", timeNow)
    
    -- Añadimos la inteligencia estática (SAMs azules conocidos desde el HQ)
    local knownBlueSAMs = GetKnownSAMs(BlueSamSet, "BLUE", "RED", timeNow)
    for _, samData in ipairs(knownBlueSAMs) do
        table.insert(redJsonArray, samData)
    end
    
    SendToNode("ISR", "RED", redJsonArray)
	
	local activeRed = GetActiveForcesData(RedActiveSet)
    SendToNode("ACTIVE", "RED", activeRed)
	
end, {}, 30, SCHEDULER_ISR_FREQ_RED)

SCHEDULER:New(nil, function()
	
	local timeNow = timer.getTime()
    -- Inteligencia dinámica (radares/EW azules escaneando el espacio)
    local blueJsonArray = ProcessIntelData(BlueIntel, "BLUE", "RED", timeNow)
    
    -- Añadimos la inteligencia estática (SAMs rojos conocidos desde el HQ)
    local knownRedSAMs = GetKnownSAMs(RedSamSet, "RED", "BLUE", timeNow)
    for _, samData in ipairs(knownRedSAMs) do
        table.insert(blueJsonArray, samData)
    end
    
    SendToNode("ISR", "BLUE", blueJsonArray)
	
	local activeBlue = GetActiveForcesData(BlueActiveSet)
    SendToNode("ACTIVE", "BLUE", activeBlue)
	
end, {}, 35, SCHEDULER_ISR_FREQ_BLUE)

-- ======================================================================
-- MISSIONS MENU (shared by CSAR, logistics and HQ tasking)
-- One "Missions" root per player group. One active mission per group.
-- ======================================================================
AEM_Menu = { root = {}, dyn = {}, builders = {}, pending = false }

function AEM_Menu.getRoot(gid)
    AEM_Menu.root[gid] = AEM_Menu.root[gid] or missionCommands.addSubMenuForGroup(gid, "Missions")
    return AEM_Menu.root[gid]
end

-- the live human unit of a group (nil if none)
function AEM_Menu.playerUnit(gname)
    local found
    pcall(function()
        for _, u in pairs(Group.getByName(gname):getUnits()) do
            if not found and u:isExist() and u:getLife() > 0 and u:getPlayerName() then found = u end
        end
    end)
    return found
end

-- reason why the group cannot take another mission, or nil. A CSAR pickup is allowed on an HQ CSAR task.
function AEM_Menu.busy(gname, forCsar)
    local task = AEM_PlayerTasks and AEM_PlayerTasks[gname]
    if task and not (forCsar and task.task == "CSAR") then return "you already have an HQ task (" .. task.task .. ")" end
    for _, a in pairs(AEM_LogBoard and AEM_LogBoard.active or {}) do
        if a.gname == gname then return "you already have a logistics mission" end
    end
    return nil
end

local function rebuildAll()
    AEM_Menu.pending = false
    for side, num in pairs({ red = coalition.side.RED, blue = coalition.side.BLUE }) do
        for _, u in pairs(coalition.getPlayers(num) or {}) do
            pcall(function()
                local grp = u:getGroup()
                local gid, gname = grp:getID(), grp:getName()
                for _, path in ipairs(AEM_Menu.dyn[gid] or {}) do missionCommands.removeItemForGroup(gid, path) end
                AEM_Menu.dyn[gid] = {}
                for _, build in ipairs(AEM_Menu.builders) do build(side, gid, gname, AEM_Menu.dyn[gid]) end
            end)
        end
    end
end

-- deferred: menu items must not be removed from inside their own callback
function AEM_Menu.refresh()
    if AEM_Menu.pending then return end
    AEM_Menu.pending = true
    timer.scheduleFunction(function() rebuildAll() return nil end, nil, timer.getTime() + 0.5)
end

local AEM_MenuBirth = {}
function AEM_MenuBirth:onEvent(event)
    if event.id == world.event.S_EVENT_BIRTH then
        pcall(function() if event.initiator:getPlayerName() then AEM_Menu.refresh() end end)
    end
end
world.addEventHandler(AEM_MenuBirth)

-- ======================================================================
-- INTRUDER MISSIONS (spawned by the Node EnemyMissionDirector)
-- ======================================================================
local AEM_Intruder = nil

local function intruderRoute(group, pts, m)
    local wp = {}
    for _, p in ipairs(pts) do
        local c = COORDINATE:NewFromLLDD(p.lat, p.lon)
        c:SetAltitude(m.altFt * 0.3048)
        table.insert(wp, c:WaypointAirTurningPoint(COORDINATE.WaypointAltType.BARO, m.speedKts * 1.852))
    end
    group:Route(wp)
end

local function intruderEnd(result)
    local s = AEM_Intruder
    if not s then return end
    AEM_Intruder = nil
    if s.menu then missionCommands.removeItemForCoalition(s.num, s.menu) end
    PushEvent(s.side, { type = "intruder_ended", coalition = s.side, missionId = s.m.id, result = result })
    FlushEvents()
    trigger.action.outTextForCoalition(s.num, "HQ: unidentified contact closed (" .. result .. ").", 15)
    local g = s.group
    if g and g:IsAlive() then
        -- a border run keeps its path (never cuts across the border); an incursion goes home
        if s.m.kind == "incursion" then intruderRoute(g, { s.m.route[1] }, s.m) end
        timer.scheduleFunction(function() if g:IsAlive() then g:Destroy() end return nil end, nil, timer.getTime() + 600)
    end
end

-- nearest player of the side: horizontal and vertical separation in metres
local function intruderNearest(s)
    local best, dv, name
    local b = s.group:GetFirstUnitAlive():GetVec3()
    for _, u in pairs(coalition.getPlayers(s.num) or {}) do
        if u:isExist() then
            local p = u:getPoint()
            local d = math.sqrt((p.x - b.x) ^ 2 + (p.z - b.z) ^ 2)
            if not best or d < best then best, dv, name = d, math.abs(p.y - b.y), u:getName() end
        end
    end
    return best, dv, name
end

local function intruderVector()
    local s = AEM_Intruder
    if not (s and s.group and s.group:IsAlive()) then return end
    local c = s.group:GetCoordinate()
    for _, u in pairs(coalition.getPlayers(s.num) or {}) do
        local me = COORDINATE:NewFromVec3(u:getPoint())
        trigger.action.outTextForGroup(u:getGroup():getID(), string.format("HQ: contact %03d / %d NM, %d ft",
            math.floor(me:HeadingTo(c)), math.floor(UTILS.MetersToNM(me:Get2DDistance(c))), math.floor(c.y * 3.28084)), 15)
    end
end

local function intruderWarn()
    local s = AEM_Intruder
    if not (s and s.group and s.group:IsAlive()) then return end
    local d = intruderNearest(s)
    if not d or d > 1852 then
        trigger.action.outTextForCoalition(s.num, "Close to within 1 NM before calling on guard.", 10)
        return
    end
    s.warned = true
    trigger.action.outTextForCoalition(s.num, "GUARD: unidentified aircraft, you are being intercepted. Turn away now.", 10)
end

local function intruderTick()
    local s = AEM_Intruder
    if not s or not s.group then return end
    if not s.group:IsAlive() then intruderEnd("shot_down") return end
    local d, dv = intruderNearest(s)
    if d and d <= 1852 and dv <= 300 then
        s.escort = s.escort + 5
        if s.escort == 5 then trigger.action.outTextForCoalition(s.num, "HQ: you are on the contact. Keep shadowing.", 10) end
    end
    if s.m.kind == "border" then
        if s.escort >= 180 then intruderEnd("escorted") return end
    elseif s.escort >= 60 and (s.warned or (s.m.complies and s.escort >= 90)) then
        intruderEnd("escorted") return
    end
    local last = s.m.route[#s.m.route]
    if s.group:GetCoordinate():Get2DDistance(COORDINATE:NewFromLLDD(last.lat, last.lon)) < 8000 then
        intruderEnd(s.m.kind == "incursion" and "breach" or "ignored")
    end
end

SCHEDULER:New(nil, function()
    local ok, err = pcall(intruderTick)
    if not ok then env.info("AEM intruder error: " .. tostring(err)) end
end, {}, 10, 5)

function AEM_Intruder_Spawn(side, m)
    if AEM_Intruder then return end
    local num = (side == "red") and coalition.side.RED or coalition.side.BLUE
    local tpl = QRA_BOGEY_TEMPLATE
    if side == "red" then tpl = string.gsub(tpl, "RED", "BLUE") end
    AEM_Intruder = { side = side, num = num, m = m, escort = 0 }
    if not next(coalition.getPlayers(num) or {}) then intruderEnd("no_player") return end
    if not GROUP:FindByName(tpl) then
        env.info("AEM intruder: missing template " .. tpl)
        intruderEnd("no_template")
        return
    end
    local spawn = AEM_Spawners["INTRUDER " .. tpl] or SPAWN:NewWithAlias(tpl, "AEM_INTRUDER " .. side)
    AEM_Spawners["INTRUDER " .. tpl] = spawn
    spawn:OnSpawnGroup(function(g)
        AEM_IntruderNames[g:GetName()] = true
        g:CommandSetInvisible(true)     -- friendly AI and SAMs leave it to the player
        g:OptionROEHoldFire()
        AEM_Intruder.group = g
        intruderRoute(g, m.route, m)
        AEM_Intruder.menu = missionCommands.addSubMenuForCoalition(num, "Unidentified contact")
        missionCommands.addCommandForCoalition(num, "Request vector", AEM_Intruder.menu, intruderVector)
        missionCommands.addCommandForCoalition(num, "Warn on guard", AEM_Intruder.menu, intruderWarn)
        trigger.action.outTextForCoalition(num, "HQ: unidentified contact near our airspace. Intercept and shadow. DO NOT FIRE. (F10 > Unidentified contact)", 25)
    end)
    local start = COORDINATE:NewFromLLDD(m.route[1].lat, m.route[1].lon)
    start:SetAltitude(m.altFt * 0.3048)
    spawn:SpawnFromCoordinate(start)
end

function AEM_Intruder_Cancel()
    if AEM_Intruder then intruderEnd("cancelled") end
end

-- ======================================================================
-- CSAR
--
-- Logic related to csar mission
-- ======================================================================

if MODULE_CSAR then	-- activate module CSAR

	local csarList = { red = {}, blue = {} }
	local rescueTimers = {}

	
	local function launchFlare(unitFlaring) unitFlaring:FlareRed() end

	local function radioTransmit(unitTransmiting, freq)
        local success, err = pcall(function()
			unitTransmiting:GetRadio():NewUnitTransmission(__CSAR_SOS, "SOS signal transmiting", 10, freq or 44.00, radio.modulation.FM, true):Broadcast(true)
		end)
		if not success then
			env.info("AEM Commander CSAR Warning: Failed to broadcast SOS. Is the audio file '" .. tostring(__CSAR_SOS) .. "' embedded in the Mission Editor? Error: " .. tostring(err))
		end
	end

	local function attemptRescue(rescuedGroup, gid, gname, rescueCoalitionStr)
		local why = AEM_Menu.busy(gname, true)
		if why then trigger.action.outTextForGroup(gid, "HQ: cannot attempt rescue, " .. why .. ".", 10) return end
		local name = rescuedGroup:GetName()
		if not csarList[rescueCoalitionStr][name] then return end
		local playerDCSUnit = AEM_Menu.playerUnit(gname)
		if playerDCSUnit then
			if rescueTimers[gname] then rescueTimers[gname]:Stop() end
			local playerMooseUnit = UNIT:Find(playerDCSUnit)
			local timeInZone = 0
			local rescueTimer = TIMER:New(function(self)
				if not (playerDCSUnit:isExist() and csarList[rescueCoalitionStr][name]) then self:Stop() return end
				local dist3D = playerMooseUnit:GetCoordinate():Get3DDistance(rescuedGroup:GetCoordinate())
				local speedKMH = playerMooseUnit:GetVelocityKMH()
				if dist3D <= 50 and speedKMH <= 10 then
					timeInZone = timeInZone + 1
					if timeInZone == 5 then messageToAll("Pilot boarding... hold steady!", 5) end
					if timeInZone >= 10 then
						messageToAll("Pilot successfully rescued! Get them back to base.", 10)
                        
						csarList[rescueCoalitionStr][name] = nil
						AEM_Menu.refresh()

						-- Send "Rescued" event to Node.js
						PushEvent(rescueCoalitionStr, {
							type = "rescued",
							coalition = rescueCoalitionStr,
							name = rescuedGroup:GetName()
						})

						rescuedGroup:Destroy()
						self:Stop()
					end
				else
					if timeInZone > 5 then
						messageToAll("Rescue aborted! You moved out of the zone or exceeded speed limits.", 5)
						self:Stop()
					end
				end
			end)
			rescueTimers[gname] = rescueTimer
			rescueTimer:Start(1, 1)
		end
	end

	local function InitializeDownedPilot(SpawnGroup, coalStr)
		local _unit = SpawnGroup:GetFirstUnit()
		local freq = math.random(30, 59) + (0.01 * math.random(0, 99))
		radioTransmit(_unit, freq)
		
		local unitCoord = _unit:GetCoordinate()
		local lat, lon = unitCoord:GetLLDDM()
		local approxCoords = unitCoord:ToStringLLDDM()
		local limitedCoords = string.gsub(approxCoords, "%.%d+", "")
		
		csarList[coalStr][SpawnGroup:GetName()] = {
			label = limitedCoords .. " / FM " .. string.format("%.2f", freq), group = SpawnGroup, unit = _unit
		}
		AEM_Menu.refresh()

		-- Notify Node.js that the pilot is on the ground
		PushEvent(coalStr, {
			type = "csar",
			coalition = coalStr,
			name = SpawnGroup:GetName(),

			lat = lat,
			lon = lon
		})
	end

	table.insert(AEM_Menu.builders, function(side, gid, gname, paths)
		if not next(csarList[side]) then return end
		local root = missionCommands.addSubMenuForGroup(gid, "CSAR", AEM_Menu.getRoot(gid))
		table.insert(paths, root)
		for _, p in pairs(csarList[side]) do
			missionCommands.addCommandForGroup(gid, p.label .. ": Launch flare", root, function() launchFlare(p.unit) end)
			missionCommands.addCommandForGroup(gid, p.label .. ": Attempt rescue", root, function() attemptRescue(p.group, gid, gname, side) end)
		end
	end)

	BLUE_LIFE_RAFT = SPAWN:New(BLUE_RAFT):InitLimit(100, 100):OnSpawnGroup(function(grp) InitializeDownedPilot(grp, "blue") end)
	BLUE_DOWNED_PILOT = SPAWN:New(BLUE_PILOT):InitLimit(100, 100):OnSpawnGroup(function(grp) InitializeDownedPilot(grp, "blue") end)
	RED_LIFE_RAFT = SPAWN:New(RED_RAFT):InitLimit(100, 100):OnSpawnGroup(function(grp) InitializeDownedPilot(grp, "red") end)
	RED_DOWNED_PILOT = SPAWN:New(RED_PILOT):InitLimit(100, 100):OnSpawnGroup(function(grp) InitializeDownedPilot(grp, "red") end)
	
	local CSAR_EventHandler = {}
	function CSAR_EventHandler:onEvent(Event)
		local chuteObject = nil
		local isBailout = false
		
		-- Fighter Jets (Ejection Seats)
		if Event.id == world.event.S_EVENT_EJECTION then
			if Event.target then
				chuteObject = Event.target
				isBailout = true
			end
			
		-- Heavy Aircraft / Helis (Manual Bailouts)
		elseif Event.id == world.event.S_EVENT_BIRTH then
			if Event.initiator and Event.initiator:isExist() then
				local successName, unitName = pcall(function() return Event.initiator:getName() end)
				if successName and unitName then
					if string.find(unitName, BLUE_RAFT) or string.find(unitName, BLUE_PILOT) or string.find(unitName, RED_RAFT) or string.find(unitName, RED_PILOT) then
						return -- Stop processing this event immediately!
					end
				end
				local success, typeName = pcall(function() return Event.initiator:getTypeName() end)
				if success and typeName and type(typeName) == "string" then
					local lowerName = string.lower(typeName)
					if string.find(lowerName, "parachute") or string.find(lowerName, "paratrooper") or string.find(lowerName, "pilot") then
						chuteObject = Event.initiator
						isBailout = true
					end
				end
			end
		end
		
		-- Execute Rescue Spawn Logic
		if isBailout and chuteObject then
			local rawVec3 = chuteObject:getPoint()
			local parachuteCoord = COORDINATE:NewFromVec3(rawVec3)
			local altMeters = parachuteCoord:GetY()
			local ejectCoalition = chuteObject:getCoalition()

            if ejectCoalition ~= coalition.side.BLUE and ejectCoalition ~= coalition.side.RED then
                return -- Ignore neutral ejections
            end
			
			local staggerDelay = math.random(0, 15)
			local fallTime = math.max(altMeters / 5.5, 5) + staggerDelay 
			local maxDrift = math.min(altMeters * 0.5, 3000) 
			local spawnCoord = parachuteCoord:GetRandomCoordinateInRadius(maxDrift, 100)
			
			messageToAll("EJECTION DETECTED! Surface ETA: " .. math.floor(fallTime) .. " seconds.", 15)
			
			timer.scheduleFunction(function()
				local surface = spawnCoord:GetSurfaceType()
				local isWater = (surface == land.SurfaceType.WATER or surface == land.SurfaceType.SHALLOW_WATER)
				
				if isWater then
					if ejectCoalition == coalition.side.BLUE then BLUE_LIFE_RAFT:SpawnFromCoordinate(spawnCoord)
					elseif ejectCoalition == coalition.side.RED then RED_LIFE_RAFT:SpawnFromCoordinate(spawnCoord) end
				else
					if ejectCoalition == coalition.side.BLUE then BLUE_DOWNED_PILOT:SpawnFromCoordinate(spawnCoord)
					elseif ejectCoalition == coalition.side.RED then RED_DOWNED_PILOT:SpawnFromCoordinate(spawnCoord) end
				end
			end, nil, timer.getTime() + fallTime)
			
		end	
	end
	world.addEventHandler(CSAR_EventHandler)
	
end	-- module CSAR

-- ======================================================================
-- CIVILIAN TRAFFIC
--
-- Generates neutral background traffic between airbases and zones.
-- ======================================================================

local CivSpawners = {}

if MODULE_CIV_TRAFFIC then
    local CivActiveFlights = 0

    -- 1. Recopilar aeropuertos permitidos y zonas de tránsito
    local function GetCivDestinations()
        local dests = {}
        local allowedDict = {}
        for _, v in ipairs(CIV_ALLOWED_AIRBASES) do allowedDict[v] = true end

        if world and world.getAirbases then
            for _, airbase in pairs(world.getAirbases()) do
                if airbase:isExist() and airbase:getDesc().category == 0 then
                    if allowedDict[airbase:getName()] then
                        table.insert(dests, { id = airbase:getName(), type = "AIRBASE", coord = COORDINATE:NewFromVec3(airbase:getPoint()) })
                    end
                end
            end
        end
        if env.mission and env.mission.triggers and env.mission.triggers.zones then
            for _, zoneData in pairs(env.mission.triggers.zones) do
                if string.find(zoneData.name, "^" .. CIV_ZONE_PREFIX) then
                    local mz = ZONE:FindByName(zoneData.name)
                    if mz then table.insert(dests, { id = zoneData.name, type = "ZONE", coord = mz:GetCoordinate() }) end
                end
            end
        end
        return dests
    end

    local CivPoints = GetCivDestinations()

    function AEM_DespawnCivGroup(groupName)
        local g = GROUP:FindByName(groupName)
        if g and g:IsAlive() then
            g:Destroy()
            CivActiveFlights = CivActiveFlights - 1
            env.info("AEM Commander: Civ flight " .. groupName .. " left the airspace.")
        end
    end

    -- 2. Función principal de generación
    local function AEM_SpawnCivFlight()
        if #CivPoints < 2 then return end

        local origin = CivPoints[math.random(1, #CivPoints)]
        local dest = CivPoints[math.random(1, #CivPoints)]
        local attempts = 0

        while (origin.id == dest.id 
			or (origin.type == "ZONE" and dest.type == "ZONE")
			or origin.coord:Get2DDistance(dest.coord) < CIV_MIN_DIST_METERS) 
			and attempts < 10 do
            dest = CivPoints[math.random(1, #CivPoints)]
            attempts = attempts + 1
        end
        if attempts >= 10 then return end

        -- Reservamos el slot para evitar que el bucle inicial genere de más
        CivActiveFlights = CivActiveFlights + 1 
        
        local template = CIV_TEMPLATES[math.random(1, #CIV_TEMPLATES)]
        if not CivSpawners[template] then
            CivSpawners[template] = SPAWN:New(template)
        end
        local SpawnObj = CivSpawners[template]

        SpawnObj:OnSpawnGroup(function(NewGroup)
            NewGroup:CommandSetInvisible(true)
            local groupName = NewGroup:GetName()
            local speed = 400
			local alt = math.random(25000, 39999)  * 0.3048
            local waypoints = {}
            
            -- Obtener coordenadas base
            local startCoord = (origin.type == "AIRBASE") and NewGroup:GetCoordinate() or origin.coord:SetAltitude(alt)
            local endCoord = dest.coord
			endCoord:SetAltitude(alt)
          
            table.insert(waypoints, startCoord:WaypointAirTurningPoint(COORDINATE.WaypointAltType.BARO, speed))
           
		   -- Waypoints intermedios aleatorios
            local dist = startCoord:Get2DDistance(endCoord)
            local heading = startCoord:HeadingTo(endCoord)
            local numMidPoints = math.random(1, 3) -- Genera 1, 2 o 3 puntos de quiebro
            
            for i = 1, numMidPoints do
                local fraction = i / (numMidPoints + 1)
                local baseMidCoord = startCoord:Translate(dist * fraction, heading)
                -- Desvío aleatorio de hasta 50km
                local offsetCoord = baseMidCoord:GetRandomCoordinateInRadius(50000, 2000)
				offsetCoord:SetAltitude(alt)
                table.insert(waypoints, offsetCoord:WaypointAirTurningPoint(COORDINATE.WaypointAltType.BARO, speed))
            end

            -- Waypoint final (Aterrizar o Desaparecer)
            if dest.type == "AIRBASE" then
                table.insert(waypoints, endCoord:WaypointAirLanding(speed, AIRBASE:FindByName(dest.id)))
                NewGroup:HandleEvent(EVENTS.EngineShutdown)
                
                function NewGroup:OnEventEngineShutdown(EventData)
                    if AEM_DespawnCivGroup then
                        AEM_DespawnCivGroup(self:GetName())
                    end
                end
            else
				local wpEnd = endCoord:WaypointAirFlyOverPoint(COORDINATE.WaypointAltType.BARO, speed)
				local despawnScript = string.format("if AEM_DespawnCivGroup then AEM_DespawnCivGroup('%s') end", groupName)
				local despawnTask = {
                    id = 'WrappedAction',
                    params = {
                        action = {
                            id = 'Script',
                            params = {
                                command = despawnScript
                            }
                        }
                    }
                }
				wpEnd.task = despawnTask
                table.insert(waypoints, wpEnd)
            end
            
            NewGroup:Route(waypoints)
        end)

        if origin.type == "AIRBASE" then
            SpawnObj:SpawnAtAirbase(AIRBASE:FindByName(origin.id), SPAWN.Takeoff.Cold, AIRBASE.TerminalType.OpenBig)
        else
            local spawnCoord = origin.coord:SetAltitude(math.random(25000, 39999) * 0.3048)
            SpawnObj:SpawnFromCoordinate(spawnCoord)
        end
    end

    -- 3. Generación inicial (Spawn burst)
    -- Esperamos 20 segundos al inicio para que el mundo cargue bien y lanzamos todos.
    timer.scheduleFunction(function()
        for i = 1, CIV_INIT_FLIGHTS do
            AEM_SpawnCivFlight()
        end
		messageToAll("AEM Commander: civilian traffic activated", 15)
    end, nil, timer.getTime() + 20)

    -- 4. Reposición de vuelos perdidos
    SCHEDULER:New(nil, function()
        if CivActiveFlights < CIV_MAX_FLIGHTS then
            AEM_SpawnCivFlight()
        end
    end, {}, 60, 120) -- Revisa cada 2 minutos

    -- 5. Limpieza al apagar motores
    local CivEventHandler = EVENTHANDLER:New()
    CivEventHandler:HandleEvent(EVENTS.EngineShutdown)
    function CivEventHandler:OnEventEngineShutdown(EventData)
        if EventData.IniGroup then
            local name = EventData.IniGroup:GetName()
            for _, tpl in ipairs(CIV_TEMPLATES) do
                if string.find(name, tpl) then
                    EventData.IniGroup:Destroy()
                    CivActiveFlights = CivActiveFlights - 1
                    break
                end
            end
        end
    end
	
end -- module civilian traffic

-- ======================================================================
-- WILDFIRES
--
-- WIP
-- ======================================================================

if MODULE_WILDFIRES then

	AEM_ActiveFires = AEM_ActiveFires or {}
	AEM_PlayerWater = AEM_PlayerWater or {}

	function AEM_StartWildfire(coord, generation)
		generation = generation or 1
		if generation > WILDFIRE_MAX_PROPAGATION then return end 

		-- 1. Normalizar la coordenada al nivel del terreno
		local vec3 = coord:GetVec3()
		vec3.y = land.getHeight({x = vec3.x, y = vec3.z})
		
		-- 2. Evitar crear un fuego encima de otro ya existente
		for _, existingFire in pairs(AEM_ActiveFires) do
			local exVec = existingFire.coord:GetVec3()
			local dist = math.sqrt((vec3.x - exVec.x)^2 + (vec3.z - exVec.z)^2)
			if dist < MIN_FIRE_SPACING then
				return -- Cancela si ya hay un fuego muy cerca
			end
		end

		-- 3. Comprobar si es agua
		local surface = coord:GetSurfaceType()
		if surface == land.SurfaceType.WATER or surface == land.SurfaceType.SHALLOW_WATER then 
			return 
		end

		-- 4. Registrar e iniciar el fuego
		local fireId = "Wildfire_" .. tostring(math.random(100000, 999999))
		trigger.action.effectSmokeBig(vec3, 4, 1.0, fireId)
		
		local currentCoord = COORDINATE:NewFromVec3(vec3)
		AEM_ActiveFires[fireId] = {
			coord = currentCoord,
			name = fireId,
			gen = generation
		}

		-- 5. Leer dirección del viento (5m sobre el suelo)
		local windVec = {x = vec3.x, y = vec3.y + 5, z = vec3.z}
		local wind = atmosphere.getWind(windVec)
		local windSpeed = math.sqrt(wind.x^2 + wind.z^2)
		
		-- Dirección del viento en radianes (si no hay viento, dirección aleatoria)
		local baseAngle = (windSpeed > 0.5) and math.atan2(wind.z, wind.x) or math.rad(math.random(0, 360))

		-- A mayor velocidad de viento, menor el tiempo de espera para propagar (más rápido arde)
		local baseDelay = math.max(150, 300 - (windSpeed * 10))
		local propagationDelay = baseDelay + math.random(-30, 30)

		-- 6. Programar la expansión
		timer.scheduleFunction(function(args, time)
			-- Si este foco fue extinguido por el jugador, abortar propagación
			if not AEM_ActiveFires[args.fireId] then return nil end
			
			local originVec = args.coord:GetVec3()
			
			-- Calcular dirección del nuevo foco (viento ± 30 grados)
			local spreadAngle = args.baseAngle + math.rad(math.random(-30, 30))
			
			-- Avanzar una distancia fija uniforme
			local step = FIRE_STEP_DISTANCE + math.random(-10, 10)
			local newX = originVec.x + (math.cos(spreadAngle) * step)
			local newZ = originVec.z + (math.sin(spreadAngle) * step)
			local newY = land.getHeight({x = newX, y = newZ})
			
			local newCoord = COORDINATE:NewFromVec3({x = newX, y = newY, z = newZ})
			
			-- Intentar encender el nuevo foco
			AEM_StartWildfire(newCoord, args.generation + 1)
			
			-- 30% de probabilidad de crear un frente lateral (ramificación)
			if math.random() > 0.70 then
				local sideAngle = spreadAngle + math.rad(math.random(40, 70) * (math.random() > 0.5 and 1 or -1))
				local sideX = originVec.x + (math.cos(sideAngle) * step)
				local sideZ = originVec.z + (math.sin(sideAngle) * step)
				local sideY = land.getHeight({x = sideX, y = sideZ})
				
				AEM_StartWildfire(COORDINATE:NewFromVec3({x = sideX, y = sideY, z = sideZ}), args.generation + 1)
			end
			
			return nil
		end, {
			coord = currentCoord, 
			fireId = fireId, 
			baseAngle = baseAngle, 
			generation = generation
		}, timer.getTime() + propagationDelay)
	end
	
	function AEM_ExtinguishFiresAt(dropCoord, radius)
		radius = radius or DROP_RADIUS
		local dropVec = dropCoord:GetVec3()
		local countExtinguished = 0

		-- Crear efecto visual de vapor/agua al caer
		trigger.action.smoke(dropVec, trigger.smokeColor.White)

		for fireId, fireData in pairs(AEM_ActiveFires) do
			local fireVec = fireData.coord:GetVec3()
			local dist = math.sqrt((dropVec.x - fireVec.x)^2 + (dropVec.z - fireVec.z)^2)

			if dist <= radius then
				-- Detener el efecto visual en el motor de DCS
				trigger.action.effectSmokeStop(fireData.name)
				
				-- Eliminar del registro global (cancela automáticamente su expansión futura)
				AEM_ActiveFires[fireId] = nil
				countExtinguished = countExtinguished + 1
			end
		end

		return countExtinguished
	end
	
	function AEM_RefillWaterForUnit(unit)
		if not unit or not unit:IsExist() then return end
		
		local name = unit:GetName()
		local coord = unit:GetCoordinate()
		local vec3 = coord:GetVec3()
		local heightAGL = vec3.y - land.getHeight({x = vec3.x, y = vec3.z})
		local speed = unit:GetVelocityMPS()

		-- Comprobar si está sobre agua o en base
		local surfaceType = land.getSurfaceType({x = vec3.x, y = vec3.z})
		local isOverWater = (surfaceType == land.SurfaceType.WATER or surfaceType == land.SurfaceType.SEA)

		if isOverWater and heightAGL <= 20 and speed <= 5 then
			AEM_PlayerWater[name] = true
			trigger.action.outTextForGroup(unit:GetGroup():GetID(), "¡Bambi Bucket lleno! Listo para sofocar incendios.", 7)
		elseif heightAGL <= 5 and speed <= 2 then
			-- Permite recargar en tierra/base
			AEM_PlayerWater[name] = true
			trigger.action.outTextForGroup(unit:GetGroup():GetID(), "Tanque de agua rellenado en base.", 7)
		else
			trigger.action.outTextForGroup(unit:GetGroup():GetID(), "No se puede cargar agua. Debes hacer estacionario bajo (<20m) sobre agua.", 7)
		end
	end

	function AEM_DropWaterForUnit(unit)
		if not unit or not unit:IsExist() then return end
		
		local name = unit:GetName()
		local groupID = unit:GetGroup():GetID()

		if not AEM_PlayerWater[name] then
			trigger.action.outTextForGroup(groupID, "No tienes agua en el tanque. Ve a un lago o base para recargar.", 7)
			return
		end

		local coord = unit:GetCoordinate()
		local vec3 = coord:GetVec3()
		local heightAGL = vec3.y - land.getHeight({x = vec3.x, y = vec3.z})
		local speed = unit:GetVelocityMPS()

		if heightAGL > MAX_WATER_ALTITUDE then
			trigger.action.outTextForGroup(groupID, "Demasiado alto para soltar agua. Vuela a menos de 75m del suelo.", 7)
			return
		end

		if speed > MAX_WATER_SPEED then
			trigger.action.outTextForGroup(groupID, "Demasiado rápido. Reduce la velocidad para una descarga precisa.", 7)
			return
		end

		-- Consumir la carga de agua
		AEM_PlayerWater[name] = false

		-- Ejecutar extinción en el punto de impacto proyectado
		local extinguishedCount = AEM_ExtinguishFiresAt(coord, DROP_RADIUS)

		if extinguishedCount > 0 then
			trigger.action.outTextForGroup(groupID, string.format("¡Descarga exitosa! Se han sofocado %d focos de fuego.", extinguishedCount), 8)
		else
			trigger.action.outTextForGroup(groupID, "Agua lanzada, pero no impactó contra ningún fuego activo.", 7)
		end
	end
	
	local Wildfire_WeaponHandler = {}
	function Wildfire_WeaponHandler:onEvent(event)
		if event.id == world.event.S_EVENT_SHOT and event.weapon then
			local weapon = event.weapon
			
			-- Filtrar por categoría de arma (Bombas, Cohetes, Misiles)
			local desc = weapon:getDesc()
			if desc and (desc.category == Weapon.Category.BOMB or desc.category == Weapon.Category.ROCKET or desc.category == Weapon.Category.MISSILE) then
				
				-- Rastreamos la posición del proyectil cada 50ms hasta que explota
				timer.scheduleFunction(function(args, time)
					if args.weapon and args.weapon:isExist() then
						args.lastPos = args.weapon:getPoint()
						return time + 0.05
					else
						-- El proyectil ha impactado/explotado
						if args.lastPos then
							local impactCoord = COORDINATE:NewFromVec3(args.lastPos)
							local surface = impactCoord:GetSurfaceType()
							
							-- Solo encendemos fuego si impacta en tierra firme (no en agua ni carreteras/pistas)
							if surface == land.SurfaceType.LAND then
								local roll = math.random(1, 100)
								if roll <= IGNITE_CHANCE then
									AEM_StartWildfire(impactCoord, 1)
									messageToAll("¡Explosión en zona de vegetación ha iniciado un incendio!", 10)
									env.info("AEM Wildfire ignited by bomb impact at coordinates")
								end
							end
						end
						return nil
					end
				end, { weapon = weapon, lastPos = nil }, timer.getTime() + 0.05)
			end
		end
	end
	world.addEventHandler(Wildfire_WeaponHandler)

end -- module wildfires

-- ======================================================================
-- QRA INTERCEPTION MODULE
-- ======================================================================

if MODULE_QRA then

	local menuQRA = nil

    AEM_QRA_ActiveBogeyGroup = nil
    AEM_QRA_BogeyState = nil

	local function CalculateInterceptVector(playerUnit, bogeyGroup)
		local playerCoord = playerUnit:GetCoordinate()
		local bogeyUnit = bogeyGroup:GetFirstUnitAlive()
		if not bogeyUnit then return nil end

		local bogeyCoord = bogeyUnit:GetCoordinate()

		-- Datos BRA
		local bearing = math.floor(playerCoord:HeadingTo(bogeyCoord))
		local distMeters = playerCoord:Get2DDistance(bogeyCoord)
		local distNM = math.floor(UTILS.MetersToNM(distMeters))
		local altFt = math.floor(bogeyCoord.y * 3.28084)

		-- Velocidades y rumbos
		local pVelKts = playerUnit:GetVelocityKMH() * 0.539957
		if pVelKts < 120 then pVelKts = 350 end -- Valor por defecto si el jugador está en pista/despegando

		local bVelKts = bogeyUnit:GetVelocityKMH() * 0.539957
		local bHeadingRad = math.rad(bogeyUnit:GetHeading() or 0)

		-- Proyección de punto de colisión (Lead Pursuit)
		local estTimeHours = distNM / math.max(1, (pVelKts + bVelKts))
		local projDistMeters = (bVelKts * estTimeHours) * 1852
		local projectedBogeyCoord = bogeyCoord:Translate(projDistMeters, math.deg(bHeadingRad))

		local interceptHeading = math.floor(playerCoord:HeadingTo(projectedBogeyCoord))

		return {
			bearing = bearing,
			distNM = distNM,
			altFt = altFt,
			interceptHeading = interceptHeading,
			bogeySpeed = math.floor(bVelKts)
		}

	end

	local function AEM_QRA_ForceTurnaround()
		if not AEM_QRA_ActiveBogeyGroup or not AEM_QRA_ActiveBogeyGroup:IsAlive() then return end
		if AEM_QRA_BogeyState.complied then return end

		AEM_QRA_BogeyState.complied = true
		AEM_QRA_ActiveBogeyGroup:ClearTasks()

		local currentCoord = AEM_QRA_ActiveBogeyGroup:GetCoordinate()
		local heading = AEM_QRA_ActiveBogeyGroup:GetHeading() or 0
		local reverseHeading = (heading + 180) % 360
		local rtbCoord = currentCoord:Translate(150000, reverseHeading)

		AEM_QRA_ActiveBogeyGroup:Route({
			currentCoord:WaypointAir(400, "Turning Point", "Fly Over", currentCoord.y),
			rtbCoord:WaypointAir(450, "Turning Point", "Fly Over", currentCoord.y)
		})

		messageToAll("QRA alert deactivated: bogie is complying and turning", 15)
		env.info("AEM QRA: Bogey complied and turned back.")

		-- Eliminar menú F10 global
		if menuQRA then
			missionCommands.removeItem(menuQRA)
			menuQRA = nil
		end

	end

	local function QRA_RequestInterceptVector(playerUnit)
		local groupID = playerUnit:GetGroup():GetID()

		if not AEM_QRA_ActiveBogeyGroup or not AEM_QRA_ActiveBogeyGroup:IsAlive() then
			trigger.action.outTextForGroup(groupID, "No active QRA", 10)
			return
		end

		local data = CalculateInterceptVector(playerUnit, AEM_QRA_ActiveBogeyGroup)
		if not data then
			trigger.action.outTextForGroup(groupID, "Unable to get bogie's telemetry", 10)
			return
		end

		local msg = string.format(
			"[QRA] Interception vector:\n" ..
			"• BRA: %03d° / %d NM / %d ft\n" ..
			"• Interception course: %03d°\n" ..
			"• Stimated bogie speed: %d kts",
			data.bearing, data.distNM, data.altFt, data.interceptHeading, data.bogeySpeed
		)
		
		trigger.action.outTextForGroup(groupID, msg, 15)
	end

	local function QRA_RadioWarning(playerUnit)
		local groupID = playerUnit:GetGroup():GetID()
		if not AEM_QRA_ActiveBogeyGroup or not AEM_QRA_ActiveBogeyGroup:IsAlive() then
			trigger.action.outTextForGroup(groupID, "No active QRA.", 10)
			return
		end

		local bogeyUnit = AEM_QRA_ActiveBogeyGroup:GetFirstUnitAlive()
		local dist = playerUnit:GetCoordinate():Get2DDistance(bogeyUnit:GetCoordinate())

		if dist > 500 then
			trigger.action.outTextForGroup(groupID, string.format("Fly in formation with the bogie", 15))
			return
		end
		
		if AEM_QRA_BogeyState.radioMessages <= #RADIO_MESSAGES_FILES then
			trigger.action.outSoundForGroup(groupID, RADIO_MESSAGES_FILES[AEM_QRA_BogeyState.radioMessages])
			trigger.action.outTextForGroup(groupID, RADIO_MESSAGES_SUBTITLES[AEM_QRA_BogeyState.radioMessages], 15)
			AEM_QRA_BogeyState.radioMessages = AEM_QRA_BogeyState.radioMessages + 1
			AEM_QRA_BogeyState.score = AEM_QRA_BogeyState.score + 15
		end
		
	end
	
	local function createInterceptionMenu()
		
		if menuQRA ~= nil then return end
		menuQRA = missionCommands.addSubMenu("QRA interception", nil)
		
		missionCommands.addCommand("Request BRA", menuQRA, function()
			local dcsPlayer = world.getPlayer()
			if dcsPlayer then
				local moosePlayer = UNIT:Find(dcsPlayer)
				if moosePlayer then
					QRA_RequestInterceptVector(moosePlayer) 
				end
			end
		end)

		missionCommands.addCommand("Radio message on guard", menuQRA, function()
			local dcsPlayer = world.getPlayer()
			if dcsPlayer then
				local moosePlayer = UNIT:Find(dcsPlayer)
				if moosePlayer then QRA_RadioWarning(moosePlayer) end
			end
		end)
		
	end
	
	function startQRAMission(startCoord, targetCoord, templateName)
		if not MODULE_QRA then return end

		templateName = templateName or QRA_BOGEY_TEMPLATE

		-- If there is already an active bogie, to nothing
		if AEM_QRA_ActiveBogeyGroup and AEM_QRA_ActiveBogeyGroup:IsAlive() then
			return
		end

		-- Altitude and speed for the bogie (15k - 39k ft)
		local altMeters = math.random(15000, 39000) * 0.3048
		startCoord:SetAltitude(altMeters)
		targetCoord:SetAltitude(altMeters)

		local speedKnots = math.random(320, 420)
		local distMeters = startCoord:Get2DDistance(targetCoord)
		local baseHeading = startCoord:HeadingTo(targetCoord)

		-- Generación de ruta aleatorizada con waypoints intermedios y desvíos laterales
		local waypoints = {}
		table.insert(waypoints, startCoord:WaypointAir(speedKnots, "Turning Point", "Fly Over", altMeters))

		local numMidPoints = math.random(2, 6)
		for i = 1, numMidPoints do
			local fraction = i / (numMidPoints + 1)
			local baseMidCoord = startCoord:Translate(distMeters * fraction, baseHeading)
			
			-- Desvío aleatorio lateral de hasta 80 km
			local offsetCoord = baseMidCoord:GetRandomCoordinateInRadius(80000, 5000)
			local midAlt = altMeters + (math.random(-1500, 1500) * 0.3048)
			offsetCoord:SetAltitude(midAlt)

			table.insert(waypoints, offsetCoord:WaypointAir(speedKnots, "Turning Point", "Fly Over", midAlt))
		end

		table.insert(waypoints, targetCoord:WaypointAir(speedKnots, "Turning Point", "Fly Over", altMeters))

		-- Spawn del intruso mediante plantilla MOOSE
		local SpawnObj = SPAWN:New(templateName)
		SpawnObj:OnSpawnGroup(function(NewGroup)
			AEM_QRA_ActiveBogeyGroup = NewGroup

			AEM_QRA_BogeyState = {
				score = QRA_BASE_CHANCE or 5,
				rockedWings = false,
				flared = false,
				complied = false,
				radioMessages = 1
			}

			NewGroup:Route(waypoints)
			
			local playerCoalition = coalition.side.BLUE -- Default to blue if no player active yet
			local dcsPlayer = world.getPlayer()
			if dcsPlayer then
				playerCoalition = dcsPlayer:getCoalition()
			end
			local bullseyeMsg = ""
			local bullseyeVec3 = coalition.getMainRefPoint(playerCoalition)
			if bullseyeVec3 then
				local bullseyeCoord = COORDINATE:NewFromVec3(bullseyeVec3)
				local bogeyCoord = NewGroup:GetCoordinate()
				local brg = math.floor(bullseyeCoord:HeadingTo(bogeyCoord))
				local distNM = math.floor(UTILS.MetersToNM(bullseyeCoord:Get2DDistance(bogeyCoord)))
				local altFt = math.floor(bogeyCoord.y * 3.28084)
				
				bullseyeMsg = string.format("\nBullseye: %03d° / %d NM / %d ft", brg, distNM, altFt)
			end
		
			messageToAll("QRA ALERT: new bogie not responding to ATC calls. "..bullseyeMsg, 15)
			env.info("AEM QRA: Bogey spawned successfully -> " .. NewGroup:GetName())
			
			createInterceptionMenu()
			
			timer.scheduleFunction(function(args, time)
				if not AEM_QRA_ActiveBogeyGroup or not AEM_QRA_ActiveBogeyGroup:IsAlive() then return nil end
				if AEM_QRA_BogeyState.complied then return nil end
				
				local finalChance = math.min(QRA_MAX_CHANCE, AEM_QRA_BogeyState.score)
				local roll = math.random(1, 100)
				
				env.info("AEM QRA: scheduled check (10 min). Roll: " .. roll .. " vs Chance: " .. finalChance)
				
				if roll <= finalChance then
					AEM_QRA_ForceTurnaround()
					return nil -- Detener temporizador
				else
					return time + 600 -- Repetir en 10 minutos
				end
			end, {}, timer.getTime() + 600)
			
			timer.scheduleFunction(function(args, time)
				if not AEM_QRA_ActiveBogeyGroup or not AEM_QRA_ActiveBogeyGroup:IsAlive() then return nil end
				if AEM_QRA_BogeyState.complied then return nil end
				
				local bogeyUnit = AEM_QRA_ActiveBogeyGroup:GetFirstUnitAlive()
				local dcsPlayer = world.getPlayer()
				
				if bogeyUnit and dcsPlayer and dcsPlayer:isExist() then
					local moosePlayer = UNIT:Find(dcsPlayer)
					if moosePlayer and moosePlayer:IsAlive() then
						local pCoord = moosePlayer:GetCoordinate()
						local bCoord = bogeyUnit:GetCoordinate()
						
						local dist = pCoord:Get2DDistance(bCoord)
						local altDiffFt = math.abs(pCoord.y - bCoord.y) * 3.28084
						
						-- Verificación: < 200m (0.107 NM) distancia 2D y < 200 ft altitud
						if dist <= 200 and altDiffFt <= 200 then
							AEM_QRA_BogeyState.score = math.min(QRA_MAX_CHANCE, AEM_QRA_BogeyState.score + 1)
							env.info("AEM QRA: player in close formation. Increasing score to " .. AEM_QRA_BogeyState.score .. "%")
						end
					end
					
					local finalChance = math.min(QRA_MAX_CHANCE, AEM_QRA_BogeyState.score)
					local roll = math.random(1, 100)
										
					env.info("AEM QRA: check roll: " .. roll .. " vs Chance: " .. finalChance)
										
					if roll <= finalChance then
						AEM_QRA_ForceTurnaround()
					end
				end
				
				return time + 60 -- Repetir en 1 minuto
			end, {}, timer.getTime() + 60)
			
		end)

		SpawnObj:SpawnFromCoordinate(startCoord)

	end

	-- Función pública llamada desde Node.js (o script) para iniciar el QRA
	-- Params:
	--   startLat, startLon: Coordenadas de origen
	--   targetLat, targetLon: Coordenadas de destino final
	--   templateName: (Opcional) Nombre del grupo plantilla en el ME
	function AEM_StartQRAMission(startLat, startLon, targetLat, targetLon, templateName)
		local startCoord = COORDINATE:NewFromLLDD(startLat, startLon)
		local targetCoord = COORDINATE:NewFromLLDD(targetLat, targetLon)
		startQRAMission(startCoord, targetCoord, templateName)
	end

	-- Event Handler: Detección automática de Disparos de Advertencia (Cañón)
	local QRA_ShootHandler = {}
	function QRA_ShootHandler:onEvent(event)
		-- Detectamos cualquier disparo
		if event.id == world.event.S_EVENT_SHOOT and event.initiator then
			
			-- Verificamos que hay un QRA activo y no se ha rendido ya
			if not AEM_QRA_ActiveBogeyGroup or not AEM_QRA_ActiveBogeyGroup:IsAlive() then return end
			if AEM_QRA_BogeyState.complied then return end
			
			-- Solo nos interesa si el que dispara es un jugador humano
			if not event.initiator:getPlayerName() then return end
			
			local weapon = event.weapon
			if weapon then
				local desc = weapon:getDesc()
				
				-- Comprobamos si el arma disparada es un Cañón (Categoría 0 = SHELL)
				if desc and desc.category == Weapon.Category.SHELL then
					local bogeyUnit = AEM_QRA_ActiveBogeyGroup:GetFirstUnitAlive()
					if bogeyUnit then
						-- Usamos vec3 para el cálculo directo de distancia sin sobrecargar a MOOSE
						local pCoord = event.initiator:getPoint()
						local bCoord = bogeyUnit:getPoint()
						
						local dx = pCoord.x - bCoord.x
						local dz = pCoord.z - bCoord.z
						local dist = math.sqrt(dx*dx + dz*dz)
						
						-- Si el jugador dispara a menos de 4 km del objetivo (aprox 2 NM)
						if dist < 4000 then
							local timeNow = timer.getTime()
							
							-- Aplicamos un "cooldown" de 60 segundos para que una ráfaga no sume infinitos puntos
							if not AEM_QRA_BogeyState.lastGunWarning or (timeNow - AEM_QRA_BogeyState.lastGunWarning > 60) then
								AEM_QRA_BogeyState.lastGunWarning = timeNow
								AEM_QRA_BogeyState.score = math.min(QRA_MAX_CHANCE, AEM_QRA_BogeyState.score + 25)
								
								if AEM_QRA_BogeyState.complied then return end
								
								local finalChance = math.min(QRA_MAX_CHANCE, AEM_QRA_BogeyState.score)
								local roll = math.random(1, 100)
								
								env.info("AEM QRA: check roll: " .. roll .. " vs Chance: " .. finalChance)
								
								if roll <= finalChance then
									AEM_QRA_ForceTurnaround()
								end
							end
						end
					end
				end
			end
		end
	end
	world.addEventHandler(QRA_ShootHandler)

end -- module QRA

-- ======================================================================
-- BFM TRAINER
-- ======================================================================
if MODULE_BFM then

    local BFM = {
        State = "IDLE", -- IDLE, FORMATION, SEPARATION, ENGAGED
        PlayerUnit = nil,
        AIUnit = nil,
        AIGroupName = nil,
        MenuPath = nil,
        CheckTimer = nil
    }

    -- Deep copy template and extract Country ID
    local function getMissionTemplate(templateName)
        for _, coa_data in pairs(env.mission.coalition) do
            if coa_data.country then
                for _, country in pairs(coa_data.country) do
                    if country.plane and country.plane.group then
                        for _, group in pairs(country.plane.group) do
                            if group.name == templateName then
                                local function deepCopy(obj)
                                    if type(obj) ~= 'table' then return obj end
                                    local res = {}
                                    for k, v in pairs(obj) do res[deepCopy(k)] = deepCopy(v) end
                                    return res
                                end
                                return deepCopy(group), country.id
                            end
                        end
                    end
                end
            end
        end
        return nil, nil
    end

    -- Swaps the AI with identical kinematic state and fuel
    local function SwapAircraft(oldUnit, templateName, applyFuel)
        local templateData, countryId = getMissionTemplate(templateName)
        if not templateData then 
            env.info("AEM BFM: Could not find template " .. templateName)
            return nil 
        end

        local pos = oldUnit:getPoint()
        local vel = oldUnit:getVelocity()
        local pos3 = oldUnit:getPosition()
        local heading = math.atan2(pos3.x.z, pos3.x.x)
        local speed = math.sqrt(vel.x^2 + vel.y^2 + vel.z^2)

        templateData.x = pos.x
        templateData.y = pos.z

        templateData.lateActivation = false
        templateData.hidden = false
        
        local unitData = templateData.units[1]
        unitData.x = pos.x
        unitData.y = pos.z
        unitData.alt = pos.y
        unitData.alt_type = "BARO"
        unitData.speed = speed
        unitData.heading = heading
        
        -- Clear any ground parking data inherited from the template
        unitData.parking = nil
        unitData.parking_id = nil

        if applyFuel then
            local fuelRatio = oldUnit:getFuel()
            unitData.payload = unitData.payload or {}
            unitData.payload.fuel = (BFM_MAX_FUEL_LBS * 0.453592) * fuelRatio
        end
        
        -- Override the ME route with a single generic mid-air waypoint
        templateData.route = {
            points = {
                [1] = {
                    action = "Turning Point",
                    type = "Turning Point",
                    x = pos.x,
                    y = pos.z,
                    alt = pos.y,
                    alt_type = "BARO",
                    speed = speed,
                    task = { id = "ComboTask", params = { tasks = {} } }
                }
            }
        }

        local uid = timer.getTime()
        templateData.name = templateName .. "_" .. uid
        templateData.groupId = nil
        unitData.name = templateName .. "_Unit_" .. uid
        unitData.unitId = nil

        local oldGroupName = oldUnit:getGroup():getName()
        Group.getByName(oldGroupName):destroy()

        return coalition.addGroup(countryId, Group.Category.AIRPLANE, templateData)
    end

    local function KnockItOff(reasonMsg)
        if BFM.State ~= "ENGAGED" then return end
        BFM.State = "FORMATION"

        if BFM.PlayerUnit and BFM.PlayerUnit:isExist() then
            trigger.action.outTextForGroup(BFM.PlayerUnit:getGroup():getID(), "KNOCK IT OFF, KNOCK IT OFF! " .. reasonMsg, 10)
        end

        if BFM.AIUnit and BFM.AIUnit:isExist() then
            local friendlyGroup = SwapAircraft(BFM.AIUnit, BFM_FRIENDLY_TEMPLATE, true)
            
            if friendlyGroup then
                local checkDcsTimer = TIMER:New(function()
                    if friendlyGroup and friendlyGroup:isExist() and #friendlyGroup:getUnits() > 0 then
                        BFM.AIUnit = friendlyGroup:getUnits()[1]
                           
                        if BFM.PlayerUnit and BFM.PlayerUnit:isExist() and BFM.PlayerUnit:getLife() >= 1 then
                            local playerDcsGroup = BFM.PlayerUnit:getGroup()
                            if playerDcsGroup and playerDcsGroup:isExist() then
                                -- Use Escort instead of Follow, and use setTask to execute instantly
                             --   local escortTask = {
                               --     id = 'Escort',
                                 --   params = {
                                   --     groupId = playerDcsGroup:getID(),
                                     --   pos = {x = -50, y = -10, z = 50},
                                      --  last_WptIndexFlag = false,
                                        --engagementDistMax = 0,
                                        --targetTypes = {}
                                   -- }
                               -- }
                               -- friendlyGroup:getController():setTask(escortTask)

                                -- DEBUGTODO:
                                local NewGroup = GROUP:FindByName(friendlyGroup:getName())
                                local flightGroup = FLIGHTGROUP:New(NewGroup)
                                local targetGroup = GROUP:FindByName(BFM.PlayerUnit:getGroup():getName())
                                local escortMission = AUFTRAG:NewESCORT(targetGroup, {x = -50, y = -10, z = 50})
                                flightGroup:AddMission(escortMission)
                            end
                        else
                            local orbitTask = { id = 'Orbit', params = { pattern = 'Circle' } }
                            friendlyGroup:getController():setTask(orbitTask)
                        end
                           
                        checkDcsTimer:Stop()
                    end
                end)
                checkDcsTimer:Start(3, 0.1) -- Delay 3 seconds
            end
        end
    end

    local function ExecuteFightOn()
        if BFM.State ~= "FORMATION" then return end
        BFM.State = "SEPARATION"
        
        trigger.action.outTextForGroup(BFM.PlayerUnit:getGroup():getID(), "Separating. Standby for the merge...", 10)

        local aiMooseGroup = GROUP:FindByName(BFM.AIUnit:getGroup():getName())
        local curHeading = aiMooseGroup:GetHeading()
        local curCoord = aiMooseGroup:GetCoordinate()
        local sepCoord = aiMooseGroup:GetCoordinate():Translate(10000, curHeading + 30)
        local speed = aiMooseGroup:GetVelocityKMH()

        aiMooseGroup:ClearTasks()

        local waypoints = {}
        table.insert(waypoints, curCoord:WaypointAir(speed, "Turning Point", "Fly Over", curCoord.y))
        table.insert(waypoints, sepCoord:WaypointAir(speed, "Turning Point", "Fly Over", curCoord.y))
        aiMooseGroup:Route(waypoints)

        BFM.CheckTimer = TIMER:New(function()
            if not BFM.PlayerUnit or not BFM.PlayerUnit:isExist() or not BFM.AIUnit or not BFM.AIUnit:isExist() then
                if BFM.CheckTimer then BFM.CheckTimer:Stop() end
                return
            end

            local distMeters = BFM.PlayerUnit:getPoint()
            local dx = distMeters.x - BFM.AIUnit:getPoint().x
            local dz = distMeters.z - BFM.AIUnit:getPoint().z
            local distNM = math.sqrt(dx^2 + dz^2) / 1852

            if distNM >= 1.5 then
                if BFM.CheckTimer then BFM.CheckTimer:Stop() end
                
                BFM.State = "ENGAGED"
                trigger.action.outTextForGroup(BFM.PlayerUnit:getGroup():getID(), "TURN IN... FIGHT'S ON!", 10)

                BFM.PlayerUnit:getGroup():getController():setCommand({id = 'SetImmortal', params = {value = true}})

                local adversaryGroup = SwapAircraft(BFM.AIUnit, BFM_ADVERSARY_TEMPLATE, true)

                if adversaryGroup then
                    local checkDcsTimer
                    checkDcsTimer = TIMER:New(function()
                        if adversaryGroup and adversaryGroup:isExist() and #adversaryGroup:getUnits() > 0 then
                            BFM.AIUnit = adversaryGroup:getUnits()[1]
                            
                            local targetGroup = BFM.PlayerUnit:getGroup()
                            if targetGroup and targetGroup:isExist() then
                                local attackTask = {
                                    id = 'AttackGroup',
                                    params = {
                                        groupId = targetGroup:getID()
                                    }
                                }
                                -- Use setTask instead of pushTask to execute instantly
                                adversaryGroup:getController():setTask(attackTask)
                            end
                            checkDcsTimer:Stop()
                        end
                    end)
                    checkDcsTimer:Start(0.1, 0.1)
                end

                BFM.CheckTimer = TIMER:New(function()
                    if BFM.State ~= "ENGAGED" then 
                        if BFM.CheckTimer then BFM.CheckTimer:Stop() end
                        return 
                    end
                    if not BFM.PlayerUnit:isExist() or not BFM.AIUnit:isExist() then return end

                    local pAltFt = BFM.PlayerUnit:getPoint().y * 3.28084
                    local aiAltFt = BFM.AIUnit:getPoint().y * 3.28084

                    if pAltFt < BFM_HARD_DECK_FT or aiAltFt < BFM_HARD_DECK_FT then
                        KnockItOff("Hard deck violation.")
                        if BFM.CheckTimer then BFM.CheckTimer:Stop() end
                    end
                end)
                BFM.CheckTimer:Start(2, 2)
            end
        end)
        BFM.CheckTimer:Start(1, 1)
    end

    -- Hit Detector
    local BFM_HitHandler = {}
    function BFM_HitHandler:onEvent(event)
        if BFM.State == "ENGAGED" and event.id == world.event.S_EVENT_HIT then
            if event.initiator and event.target then
                local initName = event.initiator:getName()
                local tgtName = event.target:getName()
                
                local pName = BFM.PlayerUnit:getName()
                local aiName = BFM.AIUnit:getName()

                if (initName == pName and tgtName == aiName) or (initName == aiName and tgtName == pName) then
                    KnockItOff("Good kill.")
                end
            end
        end
    end
    world.addEventHandler(BFM_HitHandler)

    -- F10 Menu Integration
    local function InitBFMSortie()
        local dcsPlayer = world.getPlayer()
        if not dcsPlayer then return end
        
        BFM.PlayerUnit = dcsPlayer
        BFM.State = "FORMATION"

        local playerGroup = dcsPlayer:getGroup()
        local moosePlayer = UNIT:Find(dcsPlayer)
        
        if not moosePlayer then return end
        
        local playerCoord = moosePlayer:GetCoordinate()

        -- Spawn initial friendly wingman hot near player
        local SpawnObj = SPAWN:New(BFM_FRIENDLY_TEMPLATE)
        SpawnObj:OnSpawnGroup(function(NewGroup)
            BFM.AIUnit = NewGroup:GetFirstUnitAlive():GetDCSObject()
            trigger.action.outTextForGroup(playerGroup:getID(), "BFM Sortie Initialized. AI Wingman is taxiing and will form up after takeoff.", 10)
            
            -- Use MOOSE AUFTRAG to automatically manage the taxi, takeoff, and join-up sequence
            local flightGroup = FLIGHTGROUP:New(NewGroup)
            local targetGroup = GROUP:FindByName(BFM.PlayerUnit:getGroup():getName())
            local escortMission = AUFTRAG:NewESCORT(targetGroup, {x = -50, y = -10, z = 50})
            flightGroup:AddMission(escortMission)
        end)
        
        -- Identify closest airbase for proper ground spawning
        local nearestBase = playerCoord:GetClosestAirbase()
        if nearestBase and playerCoord:Get2DDistance(nearestBase:GetCoordinate()) < 8000 then
            SpawnObj:SpawnAtAirbase(nearestBase, SPAWN.Takeoff.Hot)
        else
            -- Fallback just in case they initialized mid-air
            local spawnCoord = playerCoord:Translate(500, 0) 
            spawnCoord:SetAltitude(playerCoord:GetY())
            SpawnObj:SpawnFromCoordinate(spawnCoord)
        end

        missionCommands.addCommandForGroup(playerGroup:getID(), "Declare: Fight On", BFM.MenuPath, ExecuteFightOn, nil)
    end

    -- Build the root menu for the player
    timer.scheduleFunction(function()
        if not BFM.MenuPath then
            BFM.MenuPath = missionCommands.addSubMenu("BFM Trainer", nil)
            missionCommands.addCommand("Initialize BFM Sortie", BFM.MenuPath, InitBFMSortie, nil)
        end
    end, nil, timer.getTime() + 5)

end

-- ======================================================================
-- Field command
--
-- Receive strategic tasking from commander and generate tactical orders
-- Includes Rendezvous (RV) Package Manager for coordinated strikes
-- ======================================================================

-- Global Spawner Registry to ensure persistence
AEM_Spawners = {}
AEM_Packages = AEM_Packages or {}

function AEM_DeployInfantry(groupName, coalitionStr)
    local group = GROUP:FindByName(groupName)
    if group and group:IsAlive() then
        local currentCoord = group:GetCoordinate()
        local template = (string.upper(coalitionStr) == "RED") and RED_INFANTRY or BLUE_INFANTRY
        
        -- Buscamos el Spawner en el registro global, o lo creamos si es la primera vez
        local spawnObj = AEM_Spawners[template]
        
        if not spawnObj then
            spawnObj = SPAWN:New(template)
            AEM_Spawners[template] = spawnObj
            env.info("AEM Commander: Registered new Spawner for " .. template)
        end
        
        if spawnObj then
            spawnObj:OnSpawnGroup(function(NewGroup)
                if NewGroup then
                    local lat, lon = currentCoord:GetLLDDM()
                    
                    -- Inyectamos sus datos en la persistencia global de AEM
                    AEM_GroupPersistence[NewGroup:GetName()] = {
                        staticUnits = {}, -- La infantería no consume reservas extra
                        coalitionStr = coalitionStr,
                        unitCategory = "Ground",
                        spawnedInfantry = true, -- Etiqueta especial para el respawn
                        orders = {
                            task = "Idle",
                            target_area = { lat = lat, long = lon },
                            target_name = "Deployed Infantry",
                            reference_entity = nil,
                            route_via = nil
                        }
                    }
                end
            end)
            spawnObj:SpawnFromCoordinate(currentCoord)
            messageToAll("AEM Commander: Infantry deployed at target zone by " .. groupName, 10)
            env.info("AEM Commander: Infantry deployed at target zone by " .. groupName)
        else
            env.error("AEM Commander: Infantry template not found: " .. tostring(template))
        end

        -- Troops deployed: the goal they were sent to is secured
        local persisted = AEM_GroupPersistence[groupName]
        local goalName = persisted and persisted.orders and persisted.orders.target_name
        if goalName and goalName ~= "Deployed Infantry" then
            PushEvent(string.lower(coalitionStr), {
                type = "captured",
                coalition = string.lower(coalitionStr),
                goalName = goalName,
                groupName = groupName
            })
        end
        
        -- Tras desplegar la infantería, ordenamos RTB
        group:ClearTasks()
        group:RouteRTB()
    end
end

local function RouteGroundUnit(group, targetCoord, speed, route_via_name, taskType, coalitionStr)
    local waypoints = {}
    local startCoord = group:GetCoordinate()
    
    -- 1. Punto de inicio: Viajaremos "Off Road" (campo a través) para salir de la base
    table.insert(waypoints, startCoord:WaypointGround(speed, "Off Road"))
    
    -- 2. Buscamos la carretera más cercana al punto de aparición para iniciar la ruta de asfalto
    local roadCoord = startCoord:GetClosestPointToRoad()
    if roadCoord then
        table.insert(waypoints, roadCoord:WaypointGround(speed, "On Road"))
    end
    
    -- 3. Si hay un punto de cruce (choke point), nos aseguramos de que también se ajuste a la carretera
    if route_via_name and route_via_name ~= "" then
        local chokeZone = ZONE:FindByName(route_via_name)
        if chokeZone then
            local chokeCoord = chokeZone:GetCoordinate():GetClosestPointToRoad() or chokeZone:GetCoordinate()
            table.insert(waypoints, chokeCoord:WaypointGround(speed, "On Road"))
        end
    end
    
    -- 4. Punto de destino final, también ajustado a la carretera más cercana para evitar colapsos
    local finalCoord = targetCoord:GetClosestPointToRoad() or targetCoord
    local wpTarget = finalCoord:WaypointGround(speed, "On Road")
    
    table.insert(waypoints, wpTarget)
    group:Route(waypoints)
	
	-- Fallback
	local groupName = group:GetName()
    
    timer.scheduleFunction(function()
        -- Volvemos a buscar el grupo por si ha sido destruido en estos 20 segundos
        local checkGroup = GROUP:FindByName(groupName)
        if checkGroup and checkGroup:IsAlive() then
            local currentCoord = checkGroup:GetCoordinate()
            local distMoved = currentCoord:Get2DDistance(startCoord)
            local currentSpeed = checkGroup:GetVelocityKMH()
            
            -- Si se ha movido menos de 10 metros y su velocidad es prácticamente nula, está atascado
            if distMoved < 10 and currentSpeed < 1 then
                env.info("AEM Commander: Pathfinding failed for " .. groupName .. ". Forcing OFF ROAD direct route.")
                
                local fallbackWaypoints = {}
                table.insert(fallbackWaypoints, currentCoord:WaypointGround(speed, "Off Road"))
                
                local wpFallbackTarget = targetCoord:WaypointGround(speed, "Off Road")
                if taskType == "TRANSPORT_TROOPS" then
                    local fallbackDeploy = checkGroup:TaskFunction("AEM_DeployInfantry", groupName, coalitionStr)
                    wpFallbackTarget.task = checkGroup:TaskCombo({ fallbackDeploy })
                end
                
                table.insert(fallbackWaypoints, wpFallbackTarget)
                
                -- Sobrescribimos la ruta anterior con la nueva ruta directa de contingencia
                checkGroup:Route(fallbackWaypoints)
            end
        end
    end, nil, timer.getTime() + 60)
	
	if taskType == "TRANSPORT_TROOPS" then
        local arrivalTimer
        arrivalTimer = TIMER:New(function()
            local checkGroup = GROUP:FindByName(groupName)
            
            if checkGroup and checkGroup:IsAlive() then
                local currentCoord = checkGroup:GetCoordinate()
                -- Medimos la distancia contra el target original
                local distToTarget = currentCoord:Get2DDistance(targetCoord)
                local currentSpeed = checkGroup:GetVelocityKMH()

                -- Si está a menos de 600 metros de la zona y se ha detenido (velocidad < 2)
                if distToTarget < 600 and currentSpeed < 2 then
                    env.info("AEM Commander: " .. groupName .. " reached destination zone. Deploying infantry!")
                    AEM_DeployInfantry(groupName, coalitionStr)
                    
                    -- Paramos el temporizador para que no siga creando infantería en bucle
                    arrivalTimer:Stop()
                end
            else
                -- Si el grupo es destruido por el enemigo antes de llegar, matamos el temporizador
                arrivalTimer:Stop()
            end
        end)
        
        -- Iniciamos el escáner: Espera 30 segundos de gracia, y luego comprueba cada 5 segundos
        arrivalTimer:Start(30, 5)
    end
	
end

local function viaCoords(route)
    local list = {}
    for _, p in ipairs(route or {}) do table.insert(list, COORDINATE:NewFromLLDD(p.lat, p.long)) end
    return list
end

local function RouteAirplaneDrop(group, targetCoord, speed, altitude, taskType, coalitionStr, route)
    local waypoints = {}
    table.insert(waypoints, group:GetCoordinate():WaypointAir(speed, "Turning Point", "Fly Over", altitude))
    for _, c in ipairs(viaCoords(route)) do
        table.insert(waypoints, c:WaypointAir(speed, "Turning Point", "Fly Over", altitude))
    end
    
    local wpTarget = targetCoord:WaypointAir(speed, "Turning Point", "Fly Over", altitude)
    if taskType == "TRANSPORT_TROOPS" then
        local taskDeploy = group:TaskFunction("AEM_DeployInfantry", group:GetName(), coalitionStr)
        wpTarget.task = group:TaskCombo({ taskDeploy })
    end
    
    table.insert(waypoints, wpTarget)
    group:Route(waypoints)
end

local function atAGL(coord, agl)
    local v = coord:GetVec3()
    return COORDINATE:NewFromVec3({ x = v.x, y = agl, z = v.z })
end

local function RouteHeloDrop(group, targetCoord, speed, altitude, taskType, coalitionStr, route)

    local startCoord = group:GetCoordinate()
    local cruiseAGL = 150  -- meters AGL
    local RADIO = COORDINATE.WaypointAltType.RADIO

    local wp = {}
    table.insert(wp, atAGL(startCoord, 0):WaypointAirTurningPoint(RADIO, speed))
    table.insert(wp, atAGL(startCoord, cruiseAGL):WaypointAirTurningPoint(RADIO, speed))
    for _, c in ipairs(viaCoords(route)) do
        table.insert(wp, atAGL(c, cruiseAGL):WaypointAirTurningPoint(RADIO, speed))
    end
    table.insert(wp, atAGL(targetCoord, cruiseAGL):WaypointAirTurningPoint(RADIO, speed))
    table.insert(wp, atAGL(targetCoord, 0):WaypointAir(
        RADIO, COORDINATE.WaypointType.Land, COORDINATE.WaypointAction.Landing, speed * 0.5))
    group:Route(wp)
    
    -- Esperamos pacientemente el evento de aterrizaje
--    group:HandleEvent(EVENTS.Land)
--  function group:OnEventLand(EventData)
--      if EventData.IniGroup == self then
--          local dist = self:GetCoordinate():Get2DDistance(targetCoord)
--          if dist < 2000 then -- Damos un margen de 2km por si el terreno es irregular
--              if taskType == "TRANSPORT_TROOPS" then
--                  AEM_DeployInfantry(self:GetName(), coalitionStr)
--              else
--                  -- Si era solo logística (suministros), no hace spawn pero hace RTB
--                  self:ClearTasks()
--                  self:RouteRTB() -- TODO: implementar la construcción de los suministros
--              end
--              self:UnHandleEvent(EVENTS.Land) -- Apagamos el listener
--          end
--      end
--  end

    local sched
    sched = SCHEDULER:New(nil, function()
        if not group:IsAlive() then sched:Stop() return end
        local dist = group:GetCoordinate():Get2DDistance(targetCoord)
        if dist < 1000 and group:GetVelocityKMH() < 5 then
            sched:Stop()
            if taskType == "TRANSPORT_TROOPS" then
                AEM_DeployInfantry(group:GetName(), coalitionStr)
            else
                group:ClearTasks()
                group:RouteRTB()
            end
        end
    end, {}, 30, 5)

end

-- ======================================================================
-- PACKAGE MANAGER (rendezvous packages) with human members
--
-- A package member is either
--   AI    : { flightGroup, mooseGroup, task, combatMission, rvMission, targetCoord, altitude, speed }
--   human : { human = true, unit, gname, gid, rec, task, targetCoord, ... }   (added by player_tasking.lua)
-- ======================================================================

AEM_Packages = AEM_Packages or {}
AEM_PlayerTasks = AEM_PlayerTasks or {}

local RV_RADIUS = 15000        -- metres: a member counts as "at the RV" inside this radius

local function MemberAlive(m)
    if m.human then
        if m.released then return false end
        local ok, alive = pcall(function() return m.unit:isExist() and m.unit:getLife() > 0 end)
        return ok and alive and AEM_PlayerTasks[m.gname] == m.rec
    end
    return m.mooseGroup:IsAlive()
end

local function MemberCoord(m)
    if m.human then return COORDINATE:NewFromVec3(m.unit:getPoint()) end
    return m.mooseGroup:GetCoordinate()
end

-- Unique ids for F10 map marks (shared with player_tasking.lua)
function AEM_NextMarkId()
    AEM_MarkCounter = (AEM_MarkCounter or 90000) + 1
    return AEM_MarkCounter
end

-- Same key the AI flights always used: goal name, or rounded coordinates
function AEM_PackageBaseKey(action)
    local t = action.target_area
    return action.target_name or string.format("TGT_%.0f_%.0f", t.lat, t.long)
end

function AEM_ComputeRV(targetCoord, startCoord)
    local bearingToStart = targetCoord:HeadingTo(startCoord)
    local totalDist = startCoord:Get2DDistance(targetCoord)
    local rvDist = math.max(20000, math.min(totalDist * 0.4, 60000))
    return targetCoord:Translate(rvDist, bearingToStart)
end

--- Finds the package a flight must join, or creates it (extracted from SpawnAndTask).
-- opts.preferredKey : join exactly this package if it is still assembling
-- opts.ignoreAge    : skip the "older than 2 minutes = new wave" rule (humans take longer to answer)
function AEM_JoinPackage(baseKey, targetCoord, startCoord, speed, opts)
    opts = opts or {}
    local now = timer.getTime()
    local pkgKey = opts.preferredKey
    local pkg = pkgKey and AEM_Packages[pkgKey]

    if not (pkg and pkg.state == "ASSEMBLY") then
        pkgKey = baseKey
        local wave = 1
        while AEM_Packages[pkgKey] and (AEM_Packages[pkgKey].state ~= "ASSEMBLY"
                or (not opts.ignoreAge and now - AEM_Packages[pkgKey].creationTime > 120)) do
            wave = wave + 1
            pkgKey = baseKey .. "_Wave" .. wave
        end
        pkg = AEM_Packages[pkgKey]
    end

    if not pkg then
        pkg = {
            rvCoord = AEM_ComputeRV(targetCoord, startCoord),
            groups = {},
            requiredTasks = {},
            state = "ASSEMBLY",
            creationTime = now,
            timeout = now + 1800,
            pushSpeed = speed
        }
        AEM_Packages[pkgKey] = pkg
    end

    if speed < pkg.pushSpeed then pkg.pushSpeed = speed end
    return pkgKey, pkg
end

-- An assembling package of that target with at least one live member (or nil)
function AEM_FindOpenPackage(baseKey)
    for key, pkg in pairs(AEM_Packages) do
        if pkg.state == "ASSEMBLY" and (key == baseKey or string.find(key, baseKey .. "_Wave", 1, true) == 1) then
            for _, m in ipairs(pkg.groups) do
                if MemberAlive(m) then return key end
            end
        end
    end
    return nil
end

function AEM_PackageStatusText(pkgKey)
    local pkg = AEM_Packages[pkgKey]
    if not pkg then return "No package." end
    local lines = { string.format("PACKAGE %s [%s]", pkgKey, pkg.state) }
    for _, m in ipairs(pkg.groups) do
        if MemberAlive(m) then
            local who = m.human and ("player " .. m.gname) or m.mooseGroup:GetName()
            local where = "-"
            if pkg.state == "ASSEMBLY" then
                local d = math.floor(MemberCoord(m):Get2DDistance(pkg.rvCoord) / 1000)
                where = (d * 1000 <= RV_RADIUS) and "at RV" or (d .. " km from RV")
            end
            table.insert(lines, string.format("- %s %s: %s", m.task, who, where))
        end
    end
    if pkg.state == "ASSEMBLY" then
        table.insert(lines, string.format("RV: %s", pkg.rvCoord:ToStringLLDDM()))
        table.insert(lines, string.format("Pushes when everybody is at the RV, or in %d min at the latest.",
            math.max(0, math.ceil((pkg.timeout - timer.getTime()) / 60))))
    end
    return table.concat(lines, "\n")
end

function AEM_MarkPackageRV(pkgKey, sideNum)
    local pkg = AEM_Packages[pkgKey]
    if not pkg or pkg.markId then return end
    pkg.markId = AEM_NextMarkId()
    pcall(trigger.action.circleToAll, sideNum, pkg.markId, pkg.rvCoord:GetVec3(), 4000,
        { 1, 1, 0, 1 }, { 1, 1, 0, 0.12 }, 4, true, "RV " .. pkgKey)
end

function AEM_RemovePackageMark(pkg)
    if pkg.markId then
        pcall(trigger.action.removeMark, pkg.markId)
        pkg.markId = nil
    end
end

-- Package Manager Scheduler (Monitors RV Points and Go/No-Go criteria)
SCHEDULER:New(nil, function()
    local timeNow = timer.getTime()
    for pkgKey, pkg in pairs(AEM_Packages) do

        if pkg.state == "ASSEMBLY" or pkg.state == "PUSH" then
            local allAtRV = true
            local aliveCount = 0
            local aliveTasks = {}

            for _, m in ipairs(pkg.groups) do
                if MemberAlive(m) then
                    aliveCount = aliveCount + 1
                    aliveTasks[m.task] = true

                    if pkg.state == "ASSEMBLY" then
                        local atRV = MemberCoord(m):Get2DDistance(pkg.rvCoord) <= RV_RADIUS
                        if not atRV then allAtRV = false end
                        if m.human and atRV and not m.announcedRV then
                            m.announcedRV = true
                            trigger.action.outTextForGroup(m.gid, "At the RV. Hold and wait for the push.\n" .. AEM_PackageStatusText(pkgKey), 15)
                        end
                    end
                end
            end

            -- A replacement flight is being spawned for a member that left: do not abort meanwhile
            local missingCriticalTask = false
            local failedTaskName = ""
            if timeNow >= (pkg.grace or 0) then
                for reqTask, _ in pairs(pkg.requiredTasks) do
                    if not aliveTasks[reqTask] then
                        missingCriticalTask = true
                        failedTaskName = reqTask
                        break
                    end
                end
            end

            if missingCriticalTask then
                pkg.state = "ABORTED"
                AEM_RemovePackageMark(pkg)
                messageToAll("AEM Commander: Strike Package " .. pkgKey .. " ABORTED! Lost all " .. failedTaskName .. " cover. RTB ordered.", 15)

                for _, m in ipairs(pkg.groups) do
                    if MemberAlive(m) then
                        if m.human then
                            trigger.action.outTextForGroup(m.gid, "HQ: package aborted (no " .. failedTaskName .. " cover left). Return to base.", 20)
                            if AEM_EndPlayerTask then AEM_EndPlayerTask(m.rec, "package_aborted") end
                        else
                            if m.rvMission then m.rvMission:Cancel() end
                            if m.combatMission then m.combatMission:Cancel() end
                            m.mooseGroup:ClearTasks()
                            m.mooseGroup:RouteRTB()
                        end
                    end
                end

            elseif pkg.state == "ASSEMBLY" then
                if (allAtRV and aliveCount > 0) or (timeNow > pkg.timeout and aliveCount > 0) then
                    pkg.state = "PUSH"
                    AEM_RemovePackageMark(pkg)
                    messageToAll("AEM Commander: Strike Package " .. pkgKey .. " assembled. PUSHING to target at " .. math.floor(pkg.pushSpeed) .. " kts!", 15)

                    for _, m in ipairs(pkg.groups) do
                        if MemberAlive(m) then
                            if m.human then
                                trigger.action.outTextForGroup(m.gid, string.format(
                                    "PACKAGE PUSH: proceed to the target at %s. Package speed %d kts.",
                                    m.targetCoord:ToStringLLDDM(), math.floor(pkg.pushSpeed)), 25)
                            else
                                if m.rvMission then m.rvMission:Cancel() end
                                -- Attack speed is synchronised to the slowest member (pkg.pushSpeed)
                                m.flightGroup:AddWaypoint(m.targetCoord, pkg.pushSpeed, nil, m.altitude, true)
                                m.flightGroup:AddMission(m.combatMission)
                            end
                        end
                    end
                end
            end

            if aliveCount == 0 then
                pkg.state = "DEAD"
                AEM_RemovePackageMark(pkg)
            end
        end
    end
end, {}, 5, 10)

-- End of package manager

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

local function GetClosestParkingSpot(airbaseObj, targetCoord)
    local dcsAirbase = airbaseObj:GetDCSObject()
    if not dcsAirbase then return nil end
    local parkings = dcsAirbase:getParking(false)
    if not parkings then return nil end
    
    local closestIndex = nil
    local minDist = math.huge
    local targetVec3 = targetCoord:GetVec3()
    
    for _, pData in ipairs(parkings) do
        if pData.vTerminalPos then
            local pPos = pData.vTerminalPos
            local dx = targetVec3.x - pPos.x
            local dz = targetVec3.z - pPos.z
            local distSq = (dx * dx) + (dz * dz)
            if distSq < minDist then
                minDist = distSq
                closestIndex = pData.Term_Index
            end
        end
    end
    return closestIndex
end

-- 1. Spawn Task Executor
local function SpawnAndTask(action, spawnTemplate, spawnAirbase, coalitionStr, parkingIDs, spawnCoords, unitCategory)
    
    local SpawnObj = AEM_Spawners[spawnTemplate]
    
    if not SpawnObj then
        SpawnObj = SPAWN:New(spawnTemplate)
        AEM_Spawners[spawnTemplate] = SpawnObj
        env.info("AEM: Registered new Spawner for " .. spawnTemplate)
    end
    
    if action.unit_count and action.unit_count > 0 then
        SpawnObj:InitGrouping(action.unit_count)
    end
	
	local isAirUnit = (unitCategory == "Air" or unitCategory == "Helo")
    
    SpawnObj:OnSpawnGroup(function(NewGroup)
        
        AEM_GroupPersistence[NewGroup:GetName()] = {
            staticUnits = action.unit_names or {},
            coalitionStr = coalitionStr,
            unitCategory = unitCategory,
            orders = {
                task = action.task,
                target_area = action.target_area,
                target_name = action.target_name,
                reference_entity = action.reference_entity,
                route_via = action.route_via,
                cap = action.cap,
                supply_for = action.supply_for,
                route = action.route
            }
        }

		local FlightGroup = nil
        local isHelo = (unitCategory == "Helo")
		
		if isAirUnit and not isHelo then
		
			NewGroup:CommandSetUnlimitedFuel(UNLIMITED_FUEL)
			
            -- Forzar a que usen Chaff y Flares SOLO cuando detecten un misil en vuelo
            NewGroup:SetOption(AI.Option.Air.id.FLARE_USING, AI.Option.Air.val.FLARE_USING.AGAINST_FIRED_MISSILE)
            
            -- Forzar a que usen sus Pods de ECM
            NewGroup:SetOption(AI.Option.Air.id.ECM_USING, AI.Option.Air.val.ECM_USING.USE_IF_DETECTED_LOCK_BY_RADAR)
            
            NewGroup:SetOption(AI.Option.Air.id.REACTION_ON_THREAT, AI.Option.Air.val.REACTION_ON_THREAT.EVADE_FIRE)

            -- Inicializar MOOSE FlightGroup SOLAMENTE para unidades aéreas
            FlightGroup = FLIGHTGROUP:New(NewGroup)
        end
        
        local groupName = NewGroup:GetName()
        messageToAll(string.format("AEM Commander %s: Executing Order - %s launched from %s", coalitionStr, action.unit_type, action.airbase or "field"), 15)
        
        local startCoord  = NewGroup:GetCoordinate()
        local startLat, startLon = startCoord:GetLLDDM()
        
        local targetLat = action.target_area.lat
        local targetLon = action.target_area.long
        local targetCoord = COORDINATE:NewFromLLDD(targetLat, targetLon)
        local zoneName = action.target_name or ("TGT-"..groupName)
        
        PushEvent(string.lower(coalitionStr), {
            type = "activated",
            coalition = string.lower(coalitionStr),
            staticUnits = action.unit_names, 
            group = {
                name = groupName,
                type = action.unit_type,
                category = unitCategory,
                mission = {action.task},
                lat = startLat,
                lon = startLon,
                airbase = action.airbase or "Field Deployment"
            }
        })
        
        local taskType = action.task
        local altitude = 20000
        local speed = 400
        local combatMission = nil
		
		if not isAirUnit then
            RouteGroundUnit(NewGroup, targetCoord, 40, action.route_via, taskType, coalitionStr)
		else
        
			if taskType == "CAP" or taskType == "ESCORT" then
				combatMission = missionCAP(zoneName, targetCoord, FlightGroup, action.cap)
			elseif taskType == "INTERCEPT" then
				combatMission = missionIntercept(zoneName, targetCoord, action.reference_entity)
			elseif taskType == "CAS" then
				combatMission = missionCAS(zoneName, targetCoord)
			elseif taskType == "SEAD" then
				combatMission = missionSEAD(zoneName, targetCoord, FlightGroup)
			elseif taskType == "STRIKE" then
                combatMission = missionStrike(targetCoord, action.reference_entity, groupName, coalitionStr, action.target_name)
            elseif taskType == "TRANSPORT_TROOPS" or taskType == "TRANSPORT_LOGISTICS" then
                if isHelo then
                    RouteHeloDrop(NewGroup, targetCoord, 180, 3000, taskType, coalitionStr, action.route)
                else
                    RouteAirplaneDrop(NewGroup, targetCoord, 250, 15000, taskType, coalitionStr, action.route)
                end
            end
			
			-- Package & Rendezvous Logic
			if combatMission and not isHelo then
				if taskType == "INTERCEPT" then
					FlightGroup:AddWaypoint(targetCoord, speed, nil, altitude, true)
					FlightGroup:AddMission(combatMission)
                elseif action.cap then
                    -- border CAP: go straight to the station, no rendezvous package
                    FlightGroup:AddMission(combatMission)
				else
					-- SISTEMA DE OLEADAS (WAVES)
					local pkgKey, pkg = AEM_JoinPackage(AEM_PackageBaseKey(action), targetCoord, startCoord, speed, { preferredKey = action.join_package })
                    local rvMission = AUFTRAG:NewORBIT(pkg.rvCoord, altitude, speed)
                    FlightGroup:AddWaypoint(pkg.rvCoord, speed, nil, altitude, true)
                    FlightGroup:AddMission(rvMission)

                    table.insert(pkg.groups, {
                        flightGroup = FlightGroup,
                        mooseGroup = NewGroup,
                        task = taskType,
                        combatMission = combatMission,
                        rvMission = rvMission,
                        targetCoord = targetCoord,
                        altitude = altitude,
                        speed = speed
                    })
                    pkg.requiredTasks[taskType] = true
				end
			end
		end
    end)
	
	if not isAirUnit then
        -- Las unidades de tierra aparecen exactamente en la coordenada del estático consumido
        if spawnCoords and #spawnCoords > 0 then
            SpawnObj:SpawnFromCoordinate(spawnCoords[1])
        else
            env.info("AEM Commander: cannot spawn " .. spawnTemplate .. " as no airbase nor coordinates provided")
        end
    else
		if spawnAirbase then

            local isHelo = (unitCategory == "Helo")

            if action.task == "INTERCEPT" and not isHelo then
                SpawnObj:SpawnAtAirbase(spawnAirbase, SPAWN.Takeoff.Runway, nil)
            else
                -- Helicopters: hot start so they lift off straight from the spot (no taxi to the runway)
				-- Fixed wing: keep the cold start from the parking spot
    			local takeoff = isHelo and SPAWN.Takeoff.Hot or SPAWN.Takeoff.Cold

    			if parkingIDs and #parkingIDs > 0 then
    				SpawnObj:SpawnAtParkingSpot(spawnAirbase, parkingIDs, takeoff)
    			else
    				SpawnObj:SpawnAtAirbase(spawnAirbase, SPAWN.Takeoff.Hot, nil)
    			end
            end
            
        end
    end
end

-- ======================================================================
-- PLAYER TASKING (v2: package membership + abort)
--
-- Before a "new" order spawns AI, offer it to the human pilots of that
-- coalition through the F10 menu. Accept = the player flies it (nothing is
-- spawned, reserves stay in place). Reject / timeout = AI is spawned as before.
-- Once taken, the player gets an F10 submenu: briefing / package status, and abort.
--
-- Values file (aem-commander-values.lua), all optional:
--   MODULE_PLAYER_TASKING       = true
--   PLAYER_TASK_TIMEOUT         = 120     -- seconds the player has to answer the offer
--   PLAYER_TASK_MAX_MINUTES     = 90     -- a taken task is released after this
--   PLAYER_TASK_RV_WAIT_MINUTES = 20     -- max time a package waits for a human to reach the RV
--   PLAYER_TASK_TASKS           = {"CAP","CAS","SEAD","STRIKE","ESCORT"}
-- ======================================================================

if MODULE_PLAYER_TASKING == nil then MODULE_PLAYER_TASKING = false end

PLAYER_TASK_TIMEOUT          = PLAYER_TASK_TIMEOUT or 120   -- seconds to answer an offer
PLAYER_TASK_DETAILS_EXTRA    = PLAYER_TASK_DETAILS_EXTRA or 60  -- "See details" guarantees at least this much time left
PLAYER_TASK_MAX_PENDING      = PLAYER_TASK_MAX_PENDING or 8     -- max offers shown per player group
local PKG_ALT_FT, PKG_SPEED_KTS = 20000, 400

local AEM_GroupOfferMenu = {}   -- gid -> { path = parent menu path, count = offers inside }

PLAYER_TASK_MAX_MINUTES     = PLAYER_TASK_MAX_MINUTES or 90
PLAYER_TASK_RV_WAIT_MINUTES = PLAYER_TASK_RV_WAIT_MINUTES or 20

local PLAYER_TASK_SET = {}
for _, t in ipairs(PLAYER_TASK_TASKS or { "CAP", "CAS", "SEAD", "STRIKE", "ESCORT" }) do
    PLAYER_TASK_SET[string.upper(t)] = true
end
-- Tasks that SpawnAndTask puts in a rendezvous package (INTERCEPT, border CAP and transports are not)
local PACKAGE_TASKS = { CAP = true, ESCORT = true, CAS = true, SEAD = true, STRIKE = true }

local AEM_OfferSeq = 0
local AEM_OpenOffers = {}                       -- offer id -> offer (unresolved ones only)
AEM_PlayerTasks = AEM_PlayerTasks or {}         -- player group name -> active task record

local function offerSide(coalitionStr)
    return (string.upper(coalitionStr) == "RED") and coalition.side.RED or coalition.side.BLUE
end

-- Eligible = any live player unit of the coalition whose group has no active task
local function GetEligiblePlayers(coalitionStr)
    local list, seen = {}, {}
    local players = coalition.getPlayers(offerSide(coalitionStr)) or {}
    for _, u in pairs(players) do
        local ok, entry = pcall(function()
            if not (u and u:isExist() and u:getLife() > 0) then return nil end
            local grp, desc = u:getGroup(), u:getDesc()
            if not (grp and desc) then return nil end
            local gid, gname = grp:getID(), grp:getName()
            if seen[gname] or AEM_Menu.busy(gname) then return nil end
            local gm = AEM_GroupOfferMenu[gid]
            if gm and gm.count >= PLAYER_TASK_MAX_PENDING then return nil end
            seen[gname] = true
            local category = "Other"
            if desc.category == Unit.Category.AIRPLANE then category = "Air"
            elseif desc.category == Unit.Category.HELICOPTER then category = "Helo" end
            return { unit = u, group = grp, gid = gid, gname = gname, category = category }
        end)
        if ok and entry then table.insert(list, entry) end
    end
    return list
end

local function BuildBriefing(action, coalitionStr, timeout)
    local t = action.target_area
    local coord = COORDINATE:NewFromLLDD(t.lat, t.long)
    local n = action.unit_count or #(action.unit_names or {})
    local lines = {
        string.format("HQ TASKING: %s", action.task),
        string.format("Package: %d x %s from %s", n, tostring(action.unit_type), action.airbase or "the field"),
    }
    if action.target_name then table.insert(lines, "Target: " .. action.target_name) end
    table.insert(lines, "Position: " .. coord:ToStringLLDDM())
    local ref = coalition.getMainRefPoint(offerSide(coalitionStr))
    if ref then
        local be = COORDINATE:NewFromVec3(ref)
        table.insert(lines, string.format("Bullseye: %03d / %d NM",
            math.floor(be:HeadingTo(coord)), math.floor(UTILS.MetersToNM(be:Get2DDistance(coord)))))
    end
    if action.rationale and action.rationale ~= "" then table.insert(lines, "Reason: " .. action.rationale) end
    if timeout then
        table.insert(lines, string.format("F10 > Missions > HQ tasking: Accept or Reject. No answer in %ds = AI flies it.", timeout))
    end
    return table.concat(lines, "\n")
end

-- Removes one offer's submenu for one group; drops the parent menu when it becomes empty
local function RemoveOfferMenu(offer, gid)
    local path = offer.menus[gid]
    if not path then return end
    pcall(missionCommands.removeItemForGroup, gid, path)
    offer.menus[gid] = nil
    local gm = AEM_GroupOfferMenu[gid]
    if gm then
        gm.count = gm.count - 1
        if gm.count <= 0 then
            pcall(missionCommands.removeItemForGroup, gid, gm.path)
            AEM_GroupOfferMenu[gid] = nil
        end
    end
end

local function ClearOfferMenus(offer)
    local gids = {}
    for gid in pairs(offer.menus) do table.insert(gids, gid) end
    for _, gid in ipairs(gids) do RemoveOfferMenu(offer, gid) end
end

-- ---------- end of a taken task ----------

--- result: "lost" | "landed" | "timeout" | "aborted" | "package_aborted"
-- Global: the package manager calls it when a package is aborted.
function AEM_EndPlayerTask(rec, result)
    if AEM_PlayerTasks[rec.gname] ~= rec then return end
    AEM_PlayerTasks[rec.gname] = nil
    pcall(missionCommands.removeItemForGroup, rec.gid, rec.menu)
    if rec.markId then pcall(trigger.action.removeMark, rec.markId) end
    if rec.member then rec.member.released = true end

    local pkg = rec.pkgKey and AEM_Packages[rec.pkgKey] or nil
    local pushed = pkg ~= nil and pkg.state ~= "ASSEMBLY"

    -- Should HQ hand the task to AI? Only if the package has not pushed yet (or there is no package).
    -- A dead pilot is a loss, not a hand-over.
    local replace = false
    if result == "aborted" then
        replace = not pushed
    elseif result == "landed" or result == "timeout" then
        replace = (pkg ~= nil and pkg.state == "ASSEMBLY")
    end

    if replace then
        if pkg then pkg.grace = timer.getTime() + 20 end         -- do not abort the package while the substitute spawns
        local copy = {}
        for k, v in pairs(rec.action) do copy[k] = v end
        copy.join_package = rec.pkgKey                            -- join the same package if it is still assembling
        timer.scheduleFunction(function() rec.execute(copy, rec.orderCoalition) return nil end,
            nil, timer.getTime() + 1)
    end

    pcall(trigger.action.outTextForGroup, rec.gid, string.format(
        "HQ: %s task closed (%s).%s", rec.task, result, replace and " An AI flight takes over." or ""), 12)
    env.info("AEM Commander: player task " .. rec.task .. " of " .. rec.gname .. " ended: " .. result)

    PushEvent(rec.side, {
        type = "player_task", coalition = rec.side, state = "ended", result = result, replaced = replace,
        orderId = rec.orderId, groupName = rec.gname, task = rec.task, targetName = rec.targetName
    })
    FlushEvents()
end

local function WatchPlayerTask(rec)
    timer.scheduleFunction(function(_, now)
        if AEM_PlayerTasks[rec.gname] ~= rec then return nil end
        local alive, inAir = false, false
        pcall(function()
            alive = rec.unit:isExist() and rec.unit:getLife() > 0
            inAir = alive and rec.unit:inAir()
        end)
        if inAir then rec.wasAirborne = true end
        if not alive then AEM_EndPlayerTask(rec, "lost") return nil end
        if rec.wasAirborne and not inAir then AEM_EndPlayerTask(rec, "landed") return nil end
        if now > rec.deadline then AEM_EndPlayerTask(rec, "timeout") return nil end
        return now + 15
    end, nil, timer.getTime() + 15)
end

-- ---------- F10 commands of a taken task ----------

local function ShowTaskStatus(rec, prefix)
    local text = (prefix and (prefix .. "\n\n") or "") .. rec.briefing
    if rec.pkgKey and AEM_Packages[rec.pkgKey] then
        text = text .. "\n\n" .. AEM_PackageStatusText(rec.pkgKey)
            .. "\nReach the RV, hold, and wait for the PUSH call."
    else
        text = text .. "\n\nNo package: fly the task independently."
    end
    trigger.action.outTextForGroup(rec.gid, text, 30)
end

local function AbortPlayerTask(rec)
    trigger.action.outTextForGroup(rec.gid, "HQ: abort acknowledged.", 8)
    AEM_EndPlayerTask(rec, "aborted")
end

-- ---------- joining a rendezvous package ----------

local function HasSiblingOffer(baseKey, except)
    for _, o in pairs(AEM_OpenOffers) do
        if o ~= except and not o.resolved and o.baseKey == baseKey then return true end
    end
    return false
end

local TASK_HINTS = {
    CAP       = "Patrol the area and engage hostile aircraft.",
    ESCORT    = "Cover the package and engage threats to it.",
    CAS       = "Attack enemy ground forces in the area.",
    SEAD      = "Suppress or destroy the air defences covering the area.",
    STRIKE    = "Strike the target. The goal completes when it is destroyed.",
    INTERCEPT = "Intercept the reference contact."
}

local function BRAText(from, to)
    if not (from and to) then return "" end
    return string.format("%03d / %d NM", math.floor(from:HeadingTo(to) + 0.5) % 360,
        math.floor(UTILS.MetersToNM(from:Get2DDistance(to)) + 0.5))
end

local function BuildSummary(offer)
    local a = offer.action
    local n = a.unit_count or #(a.unit_names or {})
    return string.format(
        "HQ TASKING #%d: %s -> %s (%d x %s)\nF10 > Missions > HQ tasking > #%d: ACCEPT / See details / REJECT.\nNo answer = AI flies it.",
        offer.seq, a.task, a.target_name or "area", n, tostring(a.unit_type), offer.seq)
end

local function BuildDetails(offer, p)
    local a = offer.action
    local task = string.upper(a.task)
    local t = a.target_area
    local targetCoord = COORDINATE:NewFromLLDD(t.lat, t.long)
    local ok, me = pcall(function() return COORDINATE:NewFromVec3(p.unit:getPoint()) end)
    if not ok then me = nil end

    local out = {}
    local function add(s) table.insert(out, s) end
    local function wp(name, coord, extra)
        local line = name .. ": " .. coord:ToStringLLDDM()
        local bra = BRAText(me, coord)
        if bra ~= "" then line = line .. "  [from you " .. bra .. "]" end
        add(line .. (extra and (" " .. extra) or ""))
    end

    local n = a.unit_count or #(a.unit_names or {})
    add(string.format("DETAILS #%d: %s", offer.seq, task))
    if TASK_HINTS[task] then add(TASK_HINTS[task]) end
    add(string.format("Requested force: %d x %s%s", n, tostring(a.unit_type),
        a.airbase and (" (reserves at " .. a.airbase .. ")") or ""))
    if a.rationale and a.rationale ~= "" then add("Reason: " .. a.rationale) end

    -- Target
    add("")
    add("TARGET: " .. (a.target_name or "area"))
    local goal = a.target_name and AEM_Goals[a.target_name]
    if goal then add(string.format("Objective: %s, radius %.1f km", tostring(goal.type), (goal.radius or 0) / 1000)) end
    if a.reference_entity then add("Specific contact: " .. a.reference_entity) end
    wp("Position", targetCoord)
    local ref = coalition.getMainRefPoint(offerSide(offer.coalitionStr))
    if ref then add("Bullseye: " .. BRAText(COORDINATE:NewFromVec3(ref), targetCoord)) end

    -- Flight plan
    add("")
    add("SUGGESTED FLIGHT PLAN")
    if a.cap and a.cap.heading and a.cap.leg_nm then
        -- border CAP: racetrack centred on the station, same geometry the AI uses
        local half = UTILS.NMToMeters(a.cap.leg_nm) / 2
        local hdg = a.cap.heading % 360
        wp("1. Racetrack start", targetCoord:Translate(half, (hdg + 180) % 360))
        wp("2. Racetrack end", targetCoord:Translate(half, hdg))
        add(string.format("Heading %03d, leg %d NM, altitude %s", math.floor(hdg), math.floor(a.cap.leg_nm),
            a.cap.altitude_ft and (math.floor(a.cap.altitude_ft) .. " ft") or "your choice"))
        if a.cap.zone then add(string.format("Engagement zone: %d-point polygon along the border; stay on the friendly side.", #a.cap.zone)) end
        add("Independent task: no rendezvous package.")
    elseif PACKAGE_TASKS[task] and p.category == "Air" then
        local pkgKey = AEM_FindOpenPackage(offer.baseKey)
        local companions = HasSiblingOffer(offer.baseKey, offer)
        if pkgKey then
            wp("1. Rendezvous (RV)", AEM_Packages[pkgKey].rvCoord, string.format("hold at %d ft", PKG_ALT_FT))
            add("You would join an existing package:")
            add(AEM_PackageStatusText(pkgKey))
        elseif companions then
            local rv = me and AEM_ComputeRV(targetCoord, me)
            if rv then wp("1. Rendezvous (RV, provisional)", rv, string.format("hold at %d ft", PKG_ALT_FT)) end
            add("A package will form with the other taskings for this target.")
        end
        if pkgKey or companions then
            wp("2. Target", targetCoord, string.format("(push on the PUSH call, ~%d kts)", PKG_SPEED_KTS))
            add(string.format("Package pushes when everybody is within %d km of the RV, or after %d min at most.",
                math.floor(RV_RADIUS / 1000), PLAYER_TASK_RV_WAIT_MINUTES))
        else
            wp("1. Target", targetCoord)
            add("No other flights for this target: no rendezvous, fly it independently.")
        end
    else
        wp("1. Target", targetCoord)
        add("No rendezvous package: fly the task independently.")
    end

    add("")
    add(string.format("Answer within %ds: F10 > Missions > HQ tasking > #%d. Accepting marks the target on the F10 map; you can abort later.",
        math.max(0, math.floor(offer.deadline - timer.getTime())), offer.seq))
    return table.concat(out, "\n")
end

local function ShowOfferDetails(offer, p)
    if offer.resolved then
        trigger.action.outTextForGroup(p.gid, "HQ: that tasking is no longer available.", 8)
        return
    end
    local now = timer.getTime()
    if not offer.detailsExtended then
        offer.detailsExtended = true
        offer.deadline = math.max(offer.deadline, now + PLAYER_TASK_DETAILS_EXTRA)
    end
    trigger.action.outTextForGroup(p.gid, BuildDetails(offer, p), 45)
end

-- Only when the task is package material AND there is someone to rendezvous with:
-- an assembling package of the same target, or a sibling order that is about to be flown by AI.
local function JoinHumanToPackage(offer, rec, p, companions)
    local a = offer.action
    local task = string.upper(a.task)
    if not PACKAGE_TASKS[task] or a.cap or p.category ~= "Air" then return end
    if not (AEM_FindOpenPackage(offer.baseKey) or companions) then return end

    local t = a.target_area
    local targetCoord = COORDINATE:NewFromLLDD(t.lat, t.long)
    local startCoord = COORDINATE:NewFromVec3(p.unit:getPoint())
    local speed = PKG_SPEED_KTS

    local pkgKey, pkg = AEM_JoinPackage(offer.baseKey, targetCoord, startCoord, speed, { ignoreAge = true })
    local member = {
        human = true, unit = p.unit, gname = p.gname, gid = p.gid, rec = rec,
        task = task, targetCoord = targetCoord, altitude = PKG_ALT_FT, speed = speed
    }
    table.insert(pkg.groups, member)
    pkg.requiredTasks[task] = true
    pkg.timeout = math.min(pkg.timeout, timer.getTime() + PLAYER_TASK_RV_WAIT_MINUTES * 60)

    rec.pkgKey, rec.member = pkgKey, member
    AEM_MarkPackageRV(pkgKey, offerSide(offer.coalitionStr))
end

-- ---------- offer resolution ----------

local function CloseOffer(offer)
    offer.resolved = true
    ClearOfferMenus(offer)
    AEM_OpenOffers[offer.id] = nil
end

local function FallbackToAI(offer, state)
    if offer.resolved then return end
    CloseOffer(offer)
    for gid, _ in pairs(offer.groupIds) do
        trigger.action.outTextForGroup(gid, "HQ: tasking handed to AI.", 10)
    end
    local side = string.lower(offer.coalitionStr)
    PushEvent(side, { type = "player_task", coalition = side, state = state, orderId = offer.id,
        task = offer.action.task, targetName = offer.action.target_name })
    offer.execute(offer.action, offer.coalitionStr)      -- same path as before: consumes statics and spawns
end

local function PassPendingOffers(gid, rec, baseKey)
    local passed = 0
    for _, o in pairs(AEM_OpenOffers) do
        if not o.resolved and o.menus[gid] then
            RemoveOfferMenu(o, gid)
            o.groupIds[gid] = nil
            o.pending = o.pending - 1
            passed = passed + 1
            if o.pending <= 0 then
                if rec and rec.pkgKey and o.baseKey == baseKey then o.action.join_package = rec.pkgKey end
                FallbackToAI(o, "declined")
            end
        end
    end
    if passed > 0 then
        trigger.action.outTextForGroup(gid, string.format("HQ: your other %d pending tasking(s) were passed on.", passed), 10)
    end
end
AEM_Menu.passOffers = PassPendingOffers

local function AcceptOffer(offer, p)
    if offer.resolved then return end
    local busy = AEM_Menu.busy(p.gname)
    if busy then
        trigger.action.outTextForGroup(p.gid, "HQ: " .. busy .. ". Finish or abort it first.", 8)
        return
    end

    local a = offer.action
    local side = string.lower(offer.coalitionStr)
    local companions = HasSiblingOffer(offer.baseKey, offer)     -- before the siblings are resolved below
    CloseOffer(offer)

    local rec = {
        gname = p.gname, gid = p.gid, unit = p.unit, side = side, orderCoalition = offer.coalitionStr,
        orderId = offer.id, action = a, execute = offer.execute,
        task = string.upper(a.task), targetName = a.target_name,
        deadline = timer.getTime() + PLAYER_TASK_MAX_MINUTES * 60, wasAirborne = false,
        briefing = BuildBriefing(a, offer.coalitionStr)
    }
    AEM_PlayerTasks[p.gname] = rec

    -- Map circle on the target, visible to the coalition
    local t = a.target_area
    rec.markId = AEM_NextMarkId()
    pcall(trigger.action.circleToAll, offerSide(offer.coalitionStr), rec.markId,
        COORDINATE:NewFromLLDD(t.lat, t.long):GetVec3(), 5000,
        { 0, 0.4, 1, 1 }, { 0, 0.4, 1, 0.15 }, 2, true, "HQ task: " .. a.task .. " " .. (a.target_name or ""))

    JoinHumanToPackage(offer, rec, p, companions)

    -- F10: briefing / package status, and abort (with confirmation)
    local root = missionCommands.addSubMenuForGroup(p.gid, string.format("HQ task: %s -> %s", a.task, a.target_name or "area"), AEM_Menu.getRoot(p.gid))
    missionCommands.addCommandForGroup(p.gid, "Briefing / package status", root, function() ShowTaskStatus(rec) end)
    local abortMenu = missionCommands.addSubMenuForGroup(p.gid, "Abort task...", root)
    missionCommands.addCommandForGroup(p.gid, "CONFIRM abort", abortMenu, function() AbortPlayerTask(rec) end)
    rec.menu = root

    ShowTaskStatus(rec, "HQ: task accepted, good hunting. Target marked on the F10 map.")
    for gid, _ in pairs(offer.groupIds) do
        if gid ~= p.gid then trigger.action.outTextForGroup(gid, "HQ: task taken by another pilot.", 10) end
    end

    PushEvent(side, {
        type = "player_task", coalition = side, state = "accepted", orderId = offer.id,
        task = a.task, targetName = a.target_name, unitNames = a.unit_names,
        groupName = p.gname, playerName = p.unit:getPlayerName(), packageKey = rec.pkgKey
    })
    FlushEvents()
    WatchPlayerTask(rec)

    PassPendingOffers(p.gid, rec, offer.baseKey)
end

local function RejectOffer(offer, p)
    if offer.resolved then return end
    RemoveOfferMenu(offer, p.gid)
    offer.groupIds[p.gid] = nil
    offer.pending = offer.pending - 1
    trigger.action.outTextForGroup(p.gid, "HQ: roger, rejected.", 8)
    if offer.pending <= 0 then FallbackToAI(offer, "rejected") end     -- everybody said no
end

local function ShowPendingSummary(gid)
    local list = {}
    for _, o in pairs(AEM_OpenOffers) do
        if not o.resolved and o.menus[gid] then table.insert(list, o) end
    end
    if #list == 0 then trigger.action.outTextForGroup(gid, "HQ: no pending taskings.", 8) return end
    table.sort(list, function(x, y) return x.seq < y.seq end)
    local now = timer.getTime()
    local lines = { "HQ: PENDING TASKINGS" }
    for _, o in ipairs(list) do
        table.insert(lines, string.format("#%d %s -> %s (%ds left)", o.seq, o.action.task,
            o.action.target_name or "area", math.max(0, math.floor(o.deadline - now))))
    end
    table.insert(lines, "F10 > Missions > HQ tasking > #n for ACCEPT / See details / REJECT.")
    trigger.action.outTextForGroup(gid, table.concat(lines, "\n"), 20)
end

local function GetGroupOfferRoot(p)
    local gm = AEM_GroupOfferMenu[p.gid]
    if not gm then
        gm = { count = 0, path = missionCommands.addSubMenuForGroup(p.gid, "HQ tasking", AEM_Menu.getRoot(p.gid)) }
        AEM_GroupOfferMenu[p.gid] = gm
        missionCommands.addCommandForGroup(p.gid, "Summary of all pending taskings", gm.path,
            function() ShowPendingSummary(p.gid) end)
    end
    return gm
end

-- Fires at the deadline; "See details" may have pushed it back
local function OfferExpiryTick(offer, now)
    if offer.resolved then return nil end
    if now >= offer.deadline then FallbackToAI(offer, "expired") return nil end
    return offer.deadline
end

-- Returns true if the order was offered (the caller must NOT execute it now)
function AEM_TryOfferToPlayer(action, coalitionStr, execute)
    -- 1. The order itself: module on, task offerable, order well formed and its reserves still there
    if not MODULE_PLAYER_TASKING then return false end
    if not PLAYER_TASK_SET[string.upper(action.task or "")] then return false end
    if not (action.target_area and action.unit_names and action.unit_names[1]) then return false end
    local firstStatic = STATIC:FindByName(action.unit_names[1], false)
    if not (firstStatic and firstStatic:IsAlive()) then return false end

    -- 2. The players: any live player without an active task
    local players = GetEligiblePlayers(coalitionStr)
    if #players == 0 then return false end

    AEM_OfferSeq = AEM_OfferSeq + 1
    local offer = {
        id = "OFFER_" .. AEM_OfferSeq, seq = AEM_OfferSeq,
        action = action, coalitionStr = coalitionStr, execute = execute,
        baseKey = AEM_PackageBaseKey(action),
        resolved = false, menus = {}, groupIds = {}, pending = #players,
        deadline = timer.getTime() + PLAYER_TASK_TIMEOUT, detailsExtended = false
    }
    AEM_OpenOffers[offer.id] = offer

    local label = string.format("#%d %s -> %s", offer.seq, action.task, action.target_name or "area")
    local summary = BuildSummary(offer)
    for _, p in ipairs(players) do
        local gm = GetGroupOfferRoot(p)
        local root = missionCommands.addSubMenuForGroup(p.gid, label, gm.path)
        gm.count = gm.count + 1
        missionCommands.addCommandForGroup(p.gid, "ACCEPT task", root, function() AcceptOffer(offer, p) end)
        missionCommands.addCommandForGroup(p.gid, "See details", root, function() ShowOfferDetails(offer, p) end)
        missionCommands.addCommandForGroup(p.gid, "REJECT (AI will fly it)", root, function() RejectOffer(offer, p) end)
        offer.menus[p.gid] = root
        offer.groupIds[p.gid] = true
        trigger.action.outTextForGroup(p.gid, summary, 20)
    end

    timer.scheduleFunction(OfferExpiryTick, offer, offer.deadline)

    local side = string.lower(coalitionStr)
    PushEvent(side, { type = "player_task", coalition = side, state = "offered", orderId = offer.id,
        task = action.task, targetName = action.target_name })
    return true
end

-- End of player tasking

local function AEM_ExecuteNewOrder(action, coalitionStr)

    local templateName = TEMPLATE_PREFIX..coalitionStr.." "..action.task.." "..action.unit_type
			
	local Airbase = nil
    if action.airbase and action.airbase ~= "" then
        Airbase = AIRBASE:FindByName(action.airbase)
    end
            
	local TemplateGroup = GROUP:FindByName(templateName)
            
    if TemplateGroup then
        local staticsConsumed = 0
        local parkingIDs = {}
		local spawnCoords = {}
		local unitCategory = "Ground"
				
		for _, staticName in ipairs(action.unit_names) do
            local staticObj = STATIC:FindByName(staticName, false)
            if staticObj and staticObj:IsAlive() then
                -- Guardamos la coordenada exacta y tipo antes de destruir el estático
                unitCategory = GetCategoryFromDCSStatic(staticObj)
                table.insert(spawnCoords, staticObj:GetCoordinate())
                
                -- Solo buscamos parking si hay una base aérea válida
                if Airbase then
                    local termID = GetClosestParkingSpot(Airbase, staticObj:GetCoordinate())
                    if termID then
                        table.insert(parkingIDs, termID)
                    end
                end
                staticObj:Destroy()
                staticsConsumed = staticsConsumed + 1
            end
        end
    
        if staticsConsumed > 0 then
            timer.scheduleFunction(function(args)
                SpawnAndTask(args.action, args.templateName, args.Airbase, args.coalitionStr, args.parkingIDs, args.spawnCoords, args.unitCategory)
            end, {
                action = action, 
                templateName = templateName, 
                Airbase = Airbase, 
                coalitionStr = coalitionStr, 
                parkingIDs = parkingIDs,
                spawnCoords = spawnCoords,
                unitCategory = unitCategory
            }, timer.getTime() + 1.0)
        else
            env.info("AEM Commander: Requested static units were missing/dead.")
        end
    else
        env.info("AEM Commander: Missing template for " .. templateName)
    end

end

function ProcessAIOrders(actions, coalitionStr)
    
    if not actions then return end
    
    for _, action in ipairs(actions) do
		if action.action_type == "persistence_destroy" and action.unit_names then
            for _, unitName in ipairs(action.unit_names) do
                -- First check if it's a Static Object
                local staticObj = STATIC:FindByName(unitName, false)
                if staticObj then
                    staticObj:Destroy()
                else
                    -- Next check if it's a specific Unit
                    local unitObj = UNIT:FindByName(unitName)
                    if unitObj then
                        if not unitObj:GetPlayerName() then
                            unitObj:Destroy()
                        end
                    else
                        -- Finally, check if it's a standard Group
                        local groupObj = GROUP:FindByName(unitName)
                        if groupObj then
                            groupObj:Destroy()
                        end
                    end
                end
            end
            env.info("AEM Commander: Persistence state applied. Destroyed " .. #action.unit_names .. " entities.")
        elseif action.action_type == "persistence_csar" and action.pilots then
            for _, pilot in ipairs(action.pilots) do
                if pilot.lat and pilot.lon and MODULE_CSAR then
                    local coord = COORDINATE:NewFromLLDD(pilot.lat, pilot.lon)
                    local surface = coord:GetSurfaceType()
                    local isWater = (surface == land.SurfaceType.WATER or surface == land.SurfaceType.SHALLOW_WATER)
                    
                    if pilot.coalition == "blue" then
                        if isWater then BLUE_LIFE_RAFT:SpawnFromCoordinate(coord)
                        else BLUE_DOWNED_PILOT:SpawnFromCoordinate(coord) end
                    elseif pilot.coalition == "red" then
                        if isWater then RED_LIFE_RAFT:SpawnFromCoordinate(coord)
                        else RED_DOWNED_PILOT:SpawnFromCoordinate(coord) end
                    end
                end
            end
            if #action.pilots > 0 then
                env.info("AEM Commander: Persistence state applied. Spawned " .. #action.pilots .. " CSAR targets.")
            end
        elseif action.action_type == "persistence_spawn" and action.groups then
            -- Retrasamos el spawn 5 segundos para asegurar que DCS y MOOSE están 100% inicializados
            timer.scheduleFunction(function(args)
                for _, grp in ipairs(args.groups) do
                    local coalStr = string.upper(grp.coalition)
                    local pData = grp.data.persistence_data
                    
                    if pData and pData.orders then
                        local task = pData.orders.task
                        local unitType = grp.data.type
                        local category = pData.unitCategory
                        local templateName
                        if pData.spawnedInfantry then
                            templateName = (coalStr == "RED") and RED_INFANTRY or BLUE_INFANTRY
                        else
                            templateName = TEMPLATE_PREFIX .. coalStr .. " " .. task .. " " .. unitType
                        end
                        
                        -- Remove statics
                        if pData.staticUnits then
                            for _, staticName in ipairs(pData.staticUnits) do
                                local staticObj = STATIC:FindByName(staticName, false)
                                if staticObj and staticObj:IsAlive() then
                                    staticObj:Destroy()
                                end
                            end
                        end
                        
                        -- Get or create spawner for this template
                        local SpawnObj = AEM_Spawners[templateName]
                        if not SpawnObj then
                            SpawnObj = SPAWN:New(templateName)
                            AEM_Spawners[templateName] = SpawnObj
                        end
                        
                        local unitCount = grp.data.count or 1
                        SpawnObj:InitGrouping(unitCount)
                        
                        SpawnObj:OnSpawnGroup(function(NewGroup)
                            local groupName = NewGroup:GetName()
                            AEM_GroupPersistence[groupName] = pData
                            
                            if NewGroup:IsAir() or NewGroup:IsHelicopter() then
                                NewGroup:CommandSetUnlimitedFuel(UNLIMITED_FUEL)
                                NewGroup:SetOption(AI.Option.Air.id.FLARE_USING, AI.Option.Air.val.FLARE_USING.AGAINST_FIRED_MISSILE)
                                NewGroup:SetOption(AI.Option.Air.id.ECM_USING, AI.Option.Air.val.ECM_USING.USE_IF_DETECTED_LOCK_BY_RADAR)
                                NewGroup:SetOption(AI.Option.Air.id.REACTION_ON_THREAT, AI.Option.Air.val.REACTION_ON_THREAT.EVADE_FIRE)
                            end
                            
                            local targetCoord = COORDINATE:NewFromLLDD(pData.orders.target_area.lat, pData.orders.target_area.long)
                            local zoneName = pData.orders.target_name or ("TGT-"..groupName)
                            
                            if category == "Ground" then
                                RouteGroundUnit(NewGroup, targetCoord, 40, pData.orders.route_via, task, coalStr)
                            else
                                local FlightGroup = FLIGHTGROUP:New(NewGroup)
                                local combatMission = nil
                                
                                if task == "CAP" or task == "ESCORT" then combatMission = missionCAP(zoneName, targetCoord, FlightGroup, pData.orders.cap)
                                elseif task == "INTERCEPT" then combatMission = missionIntercept(zoneName, targetCoord, pData.orders.reference_entity)
                                elseif task == "CAS" then combatMission = missionCAS(zoneName, targetCoord)
                                elseif task == "SEAD" then combatMission = missionSEAD(zoneName, targetCoord, FlightGroup)
                                elseif task == "STRIKE" then combatMission = missionStrike(targetCoord, pData.orders.reference_entity, groupName, coalStr, pData.orders.target_name)
                                elseif task == "TRANSPORT_TROOPS" or task == "TRANSPORT_LOGISTICS" then
                                    if category == "Helo" then RouteHeloDrop(NewGroup, targetCoord, 120, 3000, task, coalStr, pData.orders.route)
                                    else RouteAirplaneDrop(NewGroup, targetCoord, 250, 15000, task, coalStr, pData.orders.route) end
                                end
                                
                                if combatMission then
                                    FlightGroup:AddWaypoint(targetCoord, grp.data.speed_kts or 400, nil, grp.data.alt_ft or 20000, true)
                                    FlightGroup:AddMission(combatMission)
                                end
                            end
                            
                            PushEvent(string.lower(coalStr), {
                                type = "activated",
                                coalition = string.lower(coalStr),
                                staticUnits = pData.staticUnits or {},
                                group = {
                                    name = groupName,
                                    type = unitType,
                                    category = category,
                                    mission = {task},
                                    lat = grp.data.location.lat,
                                    lon = grp.data.location.long,
                                    airbase = grp.data.airbase or "Field Deployment"
                                }
                            })
                        end)
                        
                        -- Spawnear utilizando coordenadas Vec3 puras y altura calculada del terreno garantiza que no aparezcan bajo el suelo
                        local safeY = (category == "Air" or category == "Helo") and ((grp.data.alt_ft or 15000) * 0.3048) or land.getHeight({x = grp.data.location.x, y = grp.data.location.z})
                        local spawnCoord = COORDINATE:NewFromVec3({
                            x = grp.data.location.x,
                            y = safeY,
                            z = grp.data.location.z
                        })
                        
                        SpawnObj:SpawnFromCoordinate(spawnCoord)
                    end
                end
                env.info("AEM Commander: Restored " .. #args.groups .. " active groups from persistence.")
            end, { groups = action.groups }, timer.getTime() + 5.0)

        elseif action.action_type == "goal_config" and action.goals then
            AEM_GoalMonitor_SetConfig(action.goals)

        elseif action.action_type == "intruder_spawn" and action.mission then
            AEM_Intruder_Spawn(action.side, action.mission)

        elseif action.action_type == "intruder_cancel" then
            AEM_Intruder_Cancel()

        elseif action.action_type == "logistics_board" and action.missions then
            AEM_LogBoard_SetMissions(action.side, action.missions)

		elseif action.action_type == "new" and action.unit_names then
            
            if not AEM_TryOfferToPlayer(action, coalitionStr, AEM_ExecuteNewOrder) then
                AEM_ExecuteNewOrder(action, coalitionStr)
            end
			
        elseif action.action_type == "existing" and action.group_name then
            local ExistingGroup = GROUP:FindByName(action.group_name)
            
            if ExistingGroup and ExistingGroup:IsAlive() then
            
				-- 1. Check if the group contains any human players
                local isHuman = false
                for _, unit in pairs(ExistingGroup:GetUnits()) do
                    if unit:GetPlayerName() ~= nil then
                        isHuman = true
                        break
                    end
                end
							
                if isHuman then	-- 2. If Human, send a message. If AI, apply tasking.
					
					-- Construct the text message with the orders
                    local msgText = "AEM COMMANDER ORDERS:\nTask: " .. tostring(action.task)
                    
                    if action.target_name then
                        msgText = msgText .. "\nTarget: " .. tostring(action.target_name)
                    end
                    
                    if action.reference_entity then
                        msgText = msgText .. "\nReference: " .. tostring(action.reference_entity)
                    end
                    
                    if action.task == "RTB" then
                        msgText = msgText .. "\nInfo: Return to base and preserve forces."
                    end
                    
                    -- Use MOOSE MESSAGE class to send text ONLY to this specific group
                    MESSAGE:New(msgText, 25, "HQ"):ToGroup(ExistingGroup)
                    env.info("AEM Commander: Orders relayed via text to human group " .. action.group_name)
					
				else	-- Standard AI Tasking Logic

					if action.task == "RTB" then
						ExistingGroup:ClearTasks()
						ExistingGroup:RouteRTB()
					else

                        if AEM_GroupPersistence[action.group_name] then
                            AEM_GroupPersistence[action.group_name].orders = {
                                task = action.task,
                                target_area = action.target_area,
                                target_name = action.target_name,
                                reference_entity = action.reference_entity,
                                route_via = action.route_via,
                                cap = action.cap,
                                supply_for = action.supply_for,
                                route = action.route
                            }
                        end
                        
                        local targetCoord = COORDINATE:NewFromLLDD(action.target_area.lat, action.target_area.long)
						local zoneName = action.target_name or ("TGT-"..action.group_name)
						local taskType = action.task
						
						local isAirUnit = ExistingGroup:IsAir() or ExistingGroup:IsHelicopter()
						local unitCategory = ExistingGroup:IsHelicopter() and "Helo" or (ExistingGroup:IsAir() and "Air" or "Ground")

                        if isAirUnit then
							local FlightGroup = FLIGHTGROUP:New(ExistingGroup)
							local combatMission = nil
						
							if taskType == "CAP" or taskType == "ESCORT" then
								combatMission = missionCAP(zoneName, targetCoord, FlightGroup, action.cap)
							elseif taskType == "INTERCEPT" then
								combatMission = missionIntercept(zoneName, targetCoord, action.reference_entity)
							elseif taskType == "CAS" then
								combatMission = missionCAS(zoneName, targetCoord)
							elseif taskType == "SEAD" then
								combatMission = missionSEAD(zoneName, targetCoord, FlightGroup)
							elseif taskType == "STRIKE" then
                                combatMission = missionStrike(targetCoord, action.reference_entity, action.group_name, coalitionStr, action.target_name)
							elseif taskType == "TRANSPORT_TROOPS" or taskType == "TRANSPORT_LOGISTICS" then
								if unitCategory == "Helo" then
									RouteHeloDrop(ExistingGroup, targetCoord, 120, 3000, taskType, coalitionStr, action.route)
								else
									RouteAirplaneDrop(ExistingGroup, targetCoord, 250, 15000, taskType, coalitionStr, action.route)
								end
							end
							
							-- Si generó una misión de combate AUFTRAG, la asignamos
							if combatMission then
								ExistingGroup:ClearTasks() 
								FlightGroup:AddMission(combatMission)
							end
						else
							if taskType == "BALLISTIC" then
								missionBalisticMissile(action.group_name, targetCoord.x, targetCoord.z, action.radius)
							else    -- ASSAULT
								RouteGroundUnit(ExistingGroup, targetCoord, 40, action.route_via, taskType, coalitionStr)
							end
						end
						
					end	
				end
            else
                env.info("AEM Commander: Attempted to command non-existent or dead group: " .. tostring(action.group_name))
            end
        end
    end
end

function missionCAP(zoneName, targetCoord, flightGroup, cap)
	local altitude = (cap and cap.altitude_ft) or math.random(18000, 28000)
	local speed = 420
	local combatMission

	if cap and cap.zone and #cap.zone >= 3 and cap.heading and cap.leg_nm then
		-- Border CAP: racetrack along the border, engagement zone limited to our side
		local pts = {}
		for _, p in ipairs(cap.zone) do
			table.insert(pts, COORDINATE:NewFromLLDD(p.lat, p.lon):GetVec2())
		end
		local zone = ZONE_POLYGON:NewFromPointsArray(zoneName, pts)
		-- the racetrack starts at the coordinate and extends along the heading: shift it back so targetCoord is its centre
		local startCoord = targetCoord:Translate(UTILS.NMToMeters(cap.leg_nm) / 2, (cap.heading + 180) % 360)
		combatMission = AUFTRAG:NewCAP(zone, altitude, speed, startCoord, cap.heading, cap.leg_nm)
	else
		combatMission = AUFTRAG:NewCAP(ZONE_RADIUS:New(zoneName, targetCoord:GetVec2(), 60000), altitude, speed, targetCoord)
	end

	-- Hold over the target instead of RTB if task ends for any reasson
	function combatMission:OnAfterDone(From, Event, To)
		local holdMission = AUFTRAG:NewORBIT(targetCoord, altitude, speed)
		flightGroup:AddMission(holdMission)
	end

	return combatMission
end

function missionIntercept(zoneName, targetCoord, targetGroupName)
	local altitude = math.random(25000, 35000)
    local speed = 550
    local TargetGroup = targetGroupName and GROUP:FindByName(targetGroupName) or nil
	local combatMission
    if TargetGroup and TargetGroup:IsAlive() then
        combatMission = AUFTRAG:NewINTERCEPT(TargetGroup)
    else
		combatMission = AUFTRAG:NewCAP(ZONE_RADIUS:New(zoneName, targetCoord:GetVec2(), 50000), altitude, speed, targetCoord)
    end 
	return combatMission
end

function missionCAS(zoneName, targetCoord)
	local altitude = math.random(8000, 15000)
    local speed = 320
    return AUFTRAG:NewCAS(ZONE_RADIUS:New(zoneName, targetCoord:GetVec2(), 30000), altitude, speed, targetCoord)
end

function missionSEAD(zoneName, targetCoord, flightGroup)
	local altitude = math.random(18000, 24000)
	local speed = 400
	local combatMission = AUFTRAG:NewSEAD(ZONE_RADIUS:New(zoneName, targetCoord:GetVec2(), 60000), altitude)
				
	-- Orbit over the target instead of RTB if task ends, for example,
	-- because SAM radars are switched off momentarily
	function combatMission:OnAfterDone(From, Event, To)
		local holdMission = AUFTRAG:NewORBIT(targetCoord, altitude, speed)
		flightGroup:AddMission(holdMission)
	end
	
	return combatMission
end

function missionStrike(targetCoord, enemyGroupName, ownGroupName, coalitionStr, goalName)
	local altitude = math.random(12000, 18000)
    local speed = math.random(320, 380)
	local enemyGroupObj = enemyGroupName and GROUP:FindByName(enemyGroupName)
    local strikeTarget = enemyGroupObj or targetCoord
    
	local combatMission = AUFTRAG:NewBOMBING(strikeTarget, altitude, speed)
            
    function combatMission:OnAfterSuccess(From, Event, To)
        PushEvent(string.lower(coalitionStr), {
			type = "mission_completed",
            task = "STRIKE",
            status = "SUCCESS",
            groupName = ownGroupName,
            targetName = enemyGroupName or "Coordinate Target",
            goalName = goalName
        })
    end

    function combatMission:OnAfterFailed(From, Event, To)
		PushEvent(string.lower(coalitionStr), {
			type = "mission_completed",
            task = "STRIKE",
            status = "FAILED",
            groupName = ownGroupName,
            targetName = enemyGroupName or "Coordinate Target",
            goalName = goalName
        })
    end
	
	return combatMission
end

function missionBalisticMissile(groupName, posX, posZ, radius)
    
	radius = radius or 500 

    local LauncherGroup = GROUP:FindByName(groupName)
    
    if LauncherGroup then
        -- 1. Generamos el desvío aleatorio (dispersión)
        local angulo = math.random() * 2 * math.pi
        local distanciaAleatoria = math.sqrt(math.random()) * radius

        local offsetX = math.cos(angulo) * distanciaAleatoria
        local offsetZ = math.sin(angulo) * distanciaAleatoria

        -- Aplicamos el desvío a las coordenadas originales
        local posX_final = posX + offsetX
        local posZ_final = posZ + offsetZ

        -- 2. Creamos la coordenada dinámicamente con la dispersión aplicada
        local TargetCoord = COORDINATE:NewFromVec2({x = posX_final, y = posZ_final})
        
        -- 3. Obtenemos la posición de la lanzadera para calcular la distancia
        local ScudCoord = LauncherGroup:GetCoordinate()
        local distanciaMetros = TargetCoord:Get2DDistance(ScudCoord)
        local distanciaKm = math.floor(distanciaMetros / 1000)
        
        -- 4. Comprobamos la restricción física del SCUD en DCS (50km - 290km)
        if distanciaMetros >= 50000 and distanciaMetros <= BALLISTIC_MISSILE_RANGE then
            -- Ordenamos el fuego
            LauncherGroup:TaskArtillery(TargetCoord, nil, nil, 1)
            
            local mensajeLog = string.format("Lanzamiento SCUD ordenado. Error simulado de %d metros. Distancia: %d km", math.floor(distanciaAleatoria), distanciaKm)
            env.info(mensajeLog)
            
            -- Opcional: Descomentar la siguiente línea si quieres un mensaje en pantalla al disparar
            -- trigger.action.outText(mensajeLog, 10)
        else
            env.error("AEM Commander: balistic missile target is at " .. distanciaKm .. " km. Out of range (50-" .. BALLISTIC_MISSILE_RANGE .. " km)")
        end
    else
        env.error("AEM Commander: balistic missile group not found " .. LauncherGroup)
    end
end

-- ======================================================================
-- F10 menu
-- ======================================================================

local function switchDebug()
	MODULE_DEBUG = not MODULE_DEBUG
	trigger.action.outText("AEM Commander debug messages " .. (MODULE_DEBUG and "activated" or "deactivated"), 10)
end

local function GetPersistentGroups()
    local groupsData = {}
    local ActiveSet = SET_GROUP:New():FilterStart()
    
    ActiveSet:ForEachGroupAlive(function(group)
        local groupName = group:GetName()
        if groupName and string.find(groupName, PERSISTENCE_KEYWORD) then
            local gData = {
                name = groupName,
                units = {}
            }
            for _, unit in ipairs(group:GetUnits()) do
                if unit and unit:IsAlive() then
                    local pos = unit:GetPointVec3()
                    local heading = unit:GetHeading()
                    local speedKts = 0
                    if unit.GetVelocityKMH then
                        speedKts = unit:GetVelocityKMH() * 0.539957
                    end

                    table.insert(gData.units, {
                        name = unit:GetName(),
                        x = pos.x,
                        y = pos.z, -- z in DCS vec3 maps to y in the mission file
                        heading = math.rad(heading), -- ME uses radians
                        speed = speedKts
                    })
                end
            end
            table.insert(groupsData, gData)
        end
    end)
    return groupsData
end

local function forcePersistenceSave()
    if FlushEvents then FlushEvents() end
    
    local activeRed = GetActiveForcesData(RedActiveSet)
    SendToNode("ACTIVE", "RED", activeRed)
    local activeBlue = GetActiveForcesData(BlueActiveSet)
    SendToNode("ACTIVE", "BLUE", activeBlue)
    
    if tcp_conn then
        local persistData = GetPersistentGroups()
        local absTime = timer.getAbsTime() -- Capture the absolute simulation time
        
        SendToNode("SAVE_STATE", "ALL", { 
            persistent_groups = persistData,
            absolute_time = absTime -- Send to Node.js
        })
        messageToAll("AEM Commander: Requesting state save...", 10)
    else
        messageToAll("AEM Commander: Save failed. HQ not connected.", 10)
    end
end

local menuAEM = missionCommands.addSubMenu("AEM Commander", nil)
missionCommands.addCommand("Show messages", menuAEM, function() switchDebug() end, nil)
missionCommands.addCommand("Save persistence state", menuAEM, function() forcePersistenceSave() end, nil)


-- ======================================================================
-- Start execution
-- ======================================================================

if AUTO_CONNECT then
    timer.scheduleFunction(AEM_NetworkLoop, nil, timer.getTime() + 1)
else
    menuConnectServer = missionCommands.addSubMenu("Connect to HQ", nil)
    local menuConnectServerCmd1 = missionCommands.addCommand("Connect", menuConnectServer, function() timer.scheduleFunction(AEM_NetworkLoop, nil, timer.getTime() + 1) end, nil)
    local menuChangeIP = missionCommands.addSubMenu("Change IP (Last Octet)", menuConnectServer)
    for i = IP_RANGE_FROM, IP_RANGE_TO do
        missionCommands.addCommand("Set IP to ." .. i, menuChangeIP, function() setHostIP(i) end, nil)
    end
    
end

printBootStatus()