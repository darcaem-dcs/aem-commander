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
		AEM.messageToAll("AEM Commander: civilian traffic activated", 15)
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
