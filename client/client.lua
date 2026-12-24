


--TODOs:
--
-- Allow adding attachments to Config.loadouts so they have flashlights for eg.
--
-- Remove player stolen police cars if they are abandoned for a long time and far away from players.
--
-- Send player to prison if killed by cops, while player is in lastStand/bleedout the cops can approach you and if they reach player they go to jail. If you die before they reach you
-- then you go to hospital. Idea: Lookup lastStand code, lookup sendToPrison code and get help leveraging the two features?
--
-- Add criminal database that will track crimes: 
-- a) Allow criminal record check, just for fun stats. Should track anything you were wanted for whether you escaped or not. And also any convictions where you end up in prison.
-- b) If player has evaded police add a warrant for them and any vehicle they were last in at the time of evasion. Re-sets when they go to prison.
-- c) If cop is near player with warrant: 
--     -If player is on foot the cops spot you from farther away and set shorter timer to trigger wanted level.
--     -If player is in vehicle and vehicle is not wanted then the cops can only spot you from close by and the timer is longer to trigger wanted level.
--     -If player is in vehicle and vehicle is wanted then same distance/timer as when on foot.
--
-- Track kill count and if player has caused enough destruction at wanted level 5 then switch spawnpool to military units.
-- Track if player got into a military vehicle at any wanted level and switch spawnpool to military units. 
-- Track if player has escaped x amount of times without going to prison and chance to spawn hitmen or PMC contractors randomly (without wanted stars) to try and kill player. 
-- Also perhaps FIB agents can follow you around if warrant + very high crime stat, keeping distance but watching you so they can pounce when you commit a crime. 
--
--
-- Add gang relation database that will track gang relationships:
-- a) Set relationships of the peds so gang members out in the world will attack the player if relations are poor.
-- b) Track if player has killed x amount of gang members, if so chance to spawn gang hit one time then re-set flag. 
-- c) Way to increase relations? Messing with members of one gang could make another happy. Bribes? Drugs? Weapons?
-- d) Have this affect prison experience when that is working. Rival gangs in prison will cause problems for the player.
--
-- Add Gangs, Territories, and takeovers. Gang wars! Players could hire their own peds etc. This might need to be a separate mod.

-- USER REQUESTS:
-- Add command to manually activate/de-activate AI police that police-job users can use.
-- Prevent Police Job users from being wanted by this script. 







-- ****BEGIN CODE**** --

-- Framework compatibility (QBCore + Qbox + ox_lib)
QBCore = nil

local function getQBCore()
    if not QBCore and GetResourceState('qb-core') == 'started' then
        local ok, obj = pcall(function() return exports['qb-core']:GetCoreObject() end)
        if ok and obj then QBCore = obj end
    end
    return QBCore
end

local function isQboxRunning()
    return GetResourceState('qbx_core') == 'started'
end

local function getPlayerDataSafe()
    if isQboxRunning() and exports.qbx_core and exports.qbx_core.GetPlayerData then
        local ok, pd = pcall(function() return exports.qbx_core:GetPlayerData() end)
        if ok and pd then return pd end
    end
    local qb = getQBCore()
    if qb and qb.Functions and qb.Functions.GetPlayerData then
        return qb.Functions.GetPlayerData()
    end
    return nil
end

local function isPlayerDeadOrDowned()
    if LocalPlayer and LocalPlayer.state and (LocalPlayer.state.isDead or LocalPlayer.state.inLaststand) then
        return true
    end
    local pd = getPlayerDataSafe()
    if pd and pd.metadata and (pd.metadata['isdead'] or pd.metadata['inlaststand']) then
        return true
    end
    return false
end

local function notifyPlayer(msg, nType, duration)
    if GetResourceState('ox_lib') == 'started' then
        local oxType = nType
        if oxType == 'primary' then oxType = 'inform' end
        TriggerEvent('ox_lib:notify', {
            description = msg,
            type = oxType or 'inform',
            duration = duration or 5000
        })
    else
        local qb = getQBCore()
        if qb and qb.Functions and qb.Functions.Notify then
            qb.Functions.Notify(msg, nType, duration)
        end
    end
end

local function getClosestVehicleNative(coords, maxRadius)
    local vehicles = GetGamePool('CVehicle')
    local closestVeh, closestDist = nil, maxRadius or 100.0
    for _, veh in ipairs(vehicles) do
        if DoesEntityExist(veh) then
            local d = #(coords - GetEntityCoords(veh))
            if d < closestDist then
                closestDist = d
                closestVeh = veh
            end
        end
    end
    return closestVeh
end




-- TABLES --
-- Tables to keep track of spawned police units
local spawnedVehicles = {} -- Table to store {vehicle = vehicle, officers = {driver = officer1, passenger = officer2...}, officerTasks = {}}
local deadPeds = {} -- Table to store {officer = ped, timer = 0}
local farOfficers = {} -- Table to store {officer = ped, timer = 0}

local spawnedHeliUnits = {} -- Table to store {unit = unit, officers = {driver = officer1, passenger = officer2...}, officerTasks = {}}
local deadHeliPeds = {} -- Table to store {officer = ped, timer = 0}
local farHeliPeds = {} -- Table to store {officer = ped, timer = 0}

local spawnedAirUnits = {} -- Table to store {unit = unit, officers = {driver = officer1, passenger = officer2...}, officerTasks = {}}
local deadAirPeds = {} -- Table to store {officer = ped, timer = 0}
local farAirPeds = {} -- Table to store {officer = ped, timer = 0}

local stuckAttempts = {}  -- Table to keep track of the number of attempts to unstick vehicle for each vehicle
local stolenVehicles = {} -- Table to store vehicles by netID that the player stole and were not cleaned up, to delete later when the player has abandoned them

local isSpawning = false -- Variable to prevent spawning more units when spawning is already in progress.

local disableAIPolice = nil -- Toggle to turn AI police response on and off if players are online or not if that config option is used.

-- Gameplay enhancement states
local copsKilledDuringChase = 0
local isSurrendering = false
local warrantedVehicles = {} -- [plate] = { expiresAt = ms, wantedLevel = int }
local spawnedRoadblocks = {} -- list of { vehicle = veh, officers = {...}, stinger = obj, coords = vec3 }
local lastRoadblockTime = 0
local spawnedBoatUnits = {} -- list of { vehicle = boat, officers = {...} }
local lastBoatSpawnTime = 0
local spawnedK9Units = {} -- list of dog ped handles
local lastK9SpawnTime = 0
local ambientPatrols = {} -- list of { vehicle = veh, officers = {...} }
local lastAmbientSpawnTime = 0
local lastHeliRappelTime = 0
local isInCustomJail = false
local jailbreakTriggered = false
local lastBribeAttemptTime = 0
local sharedTargetPos = nil
local lastRadioReportTime = 0
local lastInterceptRefresh = 0




local isPlayerPoliceOfficer

-- EXPORTS --
function ApplyWantedLevel(level)
    Citizen.CreateThread(function()
        if Config.PoliceWantedProtection and isPlayerPoliceOfficer() then
            -- If wanted protection is enabled and the player is a cop we skip doing anything
        else
            -- Apply wanted
            local wantedLevel = GetPlayerWantedLevel(PlayerId())
            local newWanted = wantedLevel + level
            if newWanted > 5 then
                newWanted = 5
            end
            ClearPlayerWantedLevel(PlayerId())
            SetPlayerWantedLevelNow(PlayerId(),false)
            Citizen.Wait(10)
            SetPlayerWantedLevel(PlayerId(),newWanted,false)
            SetPlayerWantedLevelNow(PlayerId(),false)
            local playerVehicle = GetVehiclePedIsIn(PlayerPedId(), true)
            if playerVehicle ~= 0 then
                SetVehicleIsWanted(playerVehicle, true)
            end
        end
        
    end)
end
exports('ApplyWantedLevel', ApplyWantedLevel)
-- Use this in other scripts by calling the function like below. 
-- This allows you to set a wanted level from a script action that the normal GTA V code would not consider.
-- For eg. a robery script, chop-shop script, car theft mission etc. might call this to set a wanted level.
--  exports['fenix-police']:ApplyWantedLevel(wantedLevelHere)

RegisterNetEvent('fenix-police:client:ApplyWantedLevel', function(level)
    exports['fenix-police']:ApplyWantedLevel(level)
end)


function SetWantedLevel(level)
    Citizen.CreateThread(function()
        if Config.PoliceWantedProtection and isPlayerPoliceOfficer() then
            -- If wanted protection is enabled and the player is a cop we skip doing anything
        else
            -- Apply wanted
            local wantedLevel = GetPlayerWantedLevel(PlayerId())
            local newWanted = level
            if level < wantedLevel then
                newWanted = wantedLevel
            else
                newWanted = level
            end
            ClearPlayerWantedLevel(PlayerId())
            SetPlayerWantedLevelNow(PlayerId(),false)
            Citizen.Wait(10)
            SetPlayerWantedLevel(PlayerId(),newWanted,false)
            SetPlayerWantedLevelNow(PlayerId(),false)
            local playerVehicle = GetVehiclePedIsIn(PlayerPedId(), true)
            if playerVehicle ~= 0 then
                SetVehicleIsWanted(playerVehicle, true)
            end
        end
    end)
end
exports('SetWantedLevel', SetWantedLevel)

RegisterNetEvent('fenix-police:client:SetWantedLevel', function(level)
    exports['fenix-police']:SetWantedLevel(level)
end)
-- Use this in other scripts by calling the function like below. 
-- This allows you to set a wanted level from a script action that the normal GTA V code would not consider.
-- For eg. a robery script, chop-shop script, car theft mission etc. might call this to set a wanted level.
--  exports['fenix-police']:SetWantedLevel(wantedLevelHere)




-- **HELPER FUNCTIONS** --



-- SPAWNING --

-- Get player zone for determining spawn tables
local function getPlayerZoneCode()
    local playerPed = PlayerPedId()
    local playerCoords = GetEntityCoords(playerPed)

    -- Get the zone name from the player's coordinates
    local zoneName = GetNameOfZone(playerCoords.x, playerCoords.y, playerCoords.z)
    
    return zoneName
end




-- Function to get the formatted zone key
local function getZoneKey(zoneName)
    return Config.ZoneEnum[zoneName] or zoneName  -- Return the mapped key or the original zoneName if not found
end




-- Helper to load a model safely on client
local function loadModel(modelHash)
    if not IsModelInCdimage(modelHash) then
        return false
    end
    RequestModel(modelHash)
    local timeout = 0
    while not HasModelLoaded(modelHash) and timeout < 100 do
        Wait(20)
        timeout = timeout + 1
    end
    return HasModelLoaded(modelHash)
end

-- Helper to select a weighted random item from a list
local function selectWeightedRandom(items)
    local totalWeight = 0
    for _, item in ipairs(items) do
        totalWeight = totalWeight + item.weight
    end
    if totalWeight <= 0 then return nil end

    local randomWeight = math.random() * totalWeight
    local currentWeight = 0

    for _, item in ipairs(items) do
        currentWeight = currentWeight + item.weight
        if randomWeight <= currentWeight then
            return item.name
        end
    end
    return items[1] and items[1].name or nil
end

-- Client-side loadout application (weapons, armor, helmet)
local function givePedLoadout(ped, loadout, wantedLevel)
    if not loadout or not DoesEntityExist(ped) then return end

    if Config.UseTaserAtWanted1 and wantedLevel == 1 then
        GiveWeaponToPed(ped, `weapon_stungun`, 999, false, true)
        if math.random() < (loadout.armorChance or 0) then
            SetPedArmour(ped, loadout.armorValue or 40)
        end
        if math.random() < (loadout.helmetChance or 0) then
            SetPedPropIndex(ped, 0, loadout.helmetModel or 0, 0, true)
        end
        return
    end

    if loadout.primaryWeapons and #loadout.primaryWeapons > 0 then
        local primaryWeapon = selectWeightedRandom(loadout.primaryWeapons)
        if primaryWeapon then
            local primaryHash = GetHashKey(primaryWeapon)
            local forceInHand = not (loadout.secondaryWeapons and #loadout.secondaryWeapons > 0)
            GiveWeaponToPed(ped, primaryHash, 999, false, forceInHand)
            local flsh = Config.weaponFlashlightAttachments and Config.weaponFlashlightAttachments[primaryWeapon]
            if flsh then
                GiveWeaponComponentToPed(ped, primaryHash, GetHashKey(flsh))
            end
        end
    end

    if loadout.secondaryWeapons and #loadout.secondaryWeapons > 0 and math.random() < (loadout.secondaryChance or 0) then
        local secondaryWeapon = selectWeightedRandom(loadout.secondaryWeapons)
        if secondaryWeapon then
            local secondaryHash = GetHashKey(secondaryWeapon)
            GiveWeaponToPed(ped, secondaryHash, 999, false, true)
            local flsh = Config.weaponFlashlightAttachments and Config.weaponFlashlightAttachments[secondaryWeapon]
            if flsh then
                GiveWeaponComponentToPed(ped, secondaryHash, GetHashKey(flsh))
            end
        end
    end

    if math.random() < (loadout.armorChance or 0) then
        SetPedArmour(ped, loadout.armorValue or 40)
    end

    if math.random() < (loadout.helmetChance or 0) then
        SetPedPropIndex(ped, 0, loadout.helmetModel or 0, 0, true)
    end
end

-- Helper to spawn an officer inside a vehicle (with fallback to CreatePed + TaskWarpPedIntoVehicle)
local function spawnOfficerInVehicle(vehicle, pedModel, seatIndex)
    local pedHash = GetHashKey(pedModel)
    if not loadModel(pedHash) then
        if Config.isDebug then print('Failed to load ped model: ' .. tostring(pedModel)) end
        return nil
    end

    local officer = CreatePedInsideVehicle(vehicle, 6, pedHash, seatIndex, true, true)
    if not DoesEntityExist(officer) then
        local coords = GetEntityCoords(vehicle)
        officer = CreatePed(6, pedHash, coords.x, coords.y, coords.z + 1.0, GetEntityHeading(vehicle), true, true)
        if DoesEntityExist(officer) then
            TaskWarpPedIntoVehicle(officer, vehicle, seatIndex)
        end
    end

    SetModelAsNoLongerNeeded(pedHash)

    if DoesEntityExist(officer) then
        return officer
    end
    return nil
end

-- Function to get a safe spawn point on a road near the player
local function getSafeSpawnPoint(playerCoords, minDistance, maxDistance)
    local found = false
    local roadCoords, roadHeading
    local attempts = 0

    while not found and attempts < 25 do
        attempts = attempts + 1
        local offsetX = math.random(minDistance, maxDistance)
        local offsetY = math.random(minDistance, maxDistance)
        if math.random(0, 1) == 0 then offsetX = -offsetX end
        if math.random(0, 1) == 0 then offsetY = -offsetY end

        local spawnCoords = vector3(playerCoords.x + offsetX, playerCoords.y + offsetY, playerCoords.z)
        -- Try major roads first nodeType = 0
        local roadFound, tempRoadCoords, tempRoadHeading = GetClosestVehicleNodeWithHeading(spawnCoords.x, spawnCoords.y, spawnCoords.z, 0, 3.0, 0)
        
        if not roadFound then
            -- Try any path next nodeType = 1
            roadFound, tempRoadCoords, tempRoadHeading = GetClosestVehicleNodeWithHeading(spawnCoords.x, spawnCoords.y, spawnCoords.z, 1, 3.0, 0)
        end

        if roadFound then
            roadCoords = tempRoadCoords
            roadHeading = tempRoadHeading
            found = true
        end
    end

    if found then
        return roadCoords, roadHeading
    end

    return nil
end




-- Get air unit spawn point within range
local function getRandomPointInRange(playerCoords, minDistance, maxDistance, minHeight, maxHeight)
    local minDist = minDistance -- or 300 -- can uncomment this to default, but I want a debug message for now. "somevar = anothervar or defaultvalue" syntax will default if first is nil
    local maxDist = maxDistance -- or 500
    
    if not minDistance then
        if Config.isDebug then print('GetRandomPointInRange: minDistance was nil, using default') end
        minDist = 300 -- Some fallback defaults
    end
    if not maxDistance then
        if Config.isDebug then print('GetRandomPointInRange: maxDistance was nil, using default') end
        maxDist = 500 -- Some fallback defaults
    end

    local offsetX = math.random(minDist, maxDist)
    local offsetY = math.random(minDist, maxDist)
    if math.random(0, 1) == 0 then offsetX = -offsetX end
    if math.random(0, 1) == 0 then offsetY = -offsetY end

    local x = playerCoords.x + offsetX
    local y = playerCoords.y + offsetY
    local z = playerCoords.z + math.random(minHeight, maxHeight) 
    return vector3(x, y, z)
end




-- VEHICLE FUNCTIONS --

-- Function to check if a vehicle contains any ped
local function isVehicleOccupied(vehicle)
    if DoesEntityExist(vehicle) then
        for seat = -1, GetVehicleMaxNumberOfPassengers(vehicle) do
            local ped = GetPedInVehicleSeat(vehicle, seat)
            if ped and ped ~= 0 then
                return true -- There is a ped in the vehicle
            end
        end
    end
    return false -- No ped found in the vehicle
end




-- Check if the vehicle seems stuck
function IsVehicleStuck(vehicle)
    if not DoesEntityExist(vehicle) or not IsPedInAnyVehicle(GetPedInVehicleSeat(vehicle, -1), false) then
        return false
    end

    local vehicleSpeed = GetEntitySpeed(vehicle)
    local isStuck = false

    if vehicleSpeed < 0.2 then
        local stuckTime = 0
        while vehicleSpeed < 0.2 and stuckTime < 8000 do -- Check if the vehicle is stuck for 8 seconds
            Citizen.Wait(1000)
            vehicleSpeed = GetEntitySpeed(vehicle)
            stuckTime = stuckTime + 1000
        end

        -- If stuck for 8 seconds continuously set isStuck = true. 
        if stuckTime >= 8000 then
            isStuck = true
        end
    end

    return isStuck
end




-- Function to continuously check if a vehicle is stuck
function MonitorVehicle(vehNetID)
    Citizen.CreateThread(function()
        local playerPed = PlayerPedId()

        while GetPlayerWantedLevel(PlayerId()) > 0 and stuckAttempts[vehNetID] ~= 999 do
            local vehicle = NetToVeh(vehNetID) 
            
            -- I've found that one call isn't enough, and it can take multiple NetToVeh calls before it is not nil or == 0 regardless of the time that has passed since spawn. 
            local waitCount = 0
            while (not vehicle or vehicle == 0) and waitCount < Config.controlWaitCount do
                vehicle = NetToVeh(vehNetID)
                Wait(Config.netWaitTime)
                waitCount = waitCount + 1
            end

            if (not vehicle or vehicle == 0) then
                if Config.isDebug then print('MonitorVehicle vehicle ID ' .. vehNetID .. ' NetToVeh still nil or 0, gave up ') end
            else
                if IsVehicleStuck(vehicle) then
                    GetVehicleUnstuck(vehicle, math.random(0, 1) == 0, vehNetID)
                else
                    stuckAttempts[vehNetID] = 0 -- Re-set counter if unstuck, so we can start fresh if it gets stuck
                end
            end
            Citizen.Wait(5000) -- Check every 5 seconds
        end

    end)
end




-- If stuck try reversing and then driving forward left or forward right before going back to task.
-- Usually police ram into things head first and get stuck on walls so reversing and then going left or right might help them get around it.
function GetVehicleUnstuck(vehicle, isLeft, vehNetID)
    local driver = GetPedInVehicleSeat(vehicle, -1) 
    local maxUnstuckAttempts
    local playerPed = PlayerPedId()

    if DoesEntityExist(driver) then
        local vehicleId = vehicle

        local playerCoords = GetEntityCoords(playerPed)
        local officerCoords = GetEntityCoords(driver)
        local distance = Vdist(playerCoords.x, playerCoords.y, playerCoords.z, officerCoords.x, officerCoords.y, officerCoords.z)

        if distance > 200 then 
            
            maxUnstuckAttempts = Config.maxFarUnstuckAttempts 

            -- Let's not do anything special if far away, I tried teleportation but it doesn't work well
            if stuckAttempts[vehNetID] == maxUnstuckAttempts then

                -- +1 so it stops trying but not permanently if it somehow gets unstuck again. 
                stuckAttempts[vehNetID] = stuckAttempts[vehNetID] + 1

                -- -- Teleport the vehicle to the nearest road node
                -- local vehCoords = GetEntityCoords(vehicle)
                -- local found, outPosition = GetClosestVehicleNode(vehCoords.x, vehCoords.y, vehCoords.z, 0, 3.0, 0)
                -- if found then
                --     SetEntityCoords(vehicle, outPosition.x, outPosition.y, outPosition.z, false, false, false, true)
                --     SetVehicleOnGroundProperly(vehicle)
                --     stuckAttempts[vehicleId] =  stuckAttempts[vehicleId] + 1 
                --     if Config.isDebug then print('Teleported far stuck vehicle') end
                -- end

    
                -- return  -- Exit the function after teleporting the vehicle

            elseif stuckAttempts[vehNetID] < maxUnstuckAttempts then

                -- Create a task sequence to unstick the vehicle
                local taskSequence = OpenSequenceTask(0)
                
                TaskVehicleTempAction(0, vehicle, 28, 4000) -- Strong brake + reverse
                if isLeft then
                    if Config.isDebug then print('Vehicle ' .. vehNetID .. ' seems stuck, trying to free it left') end
                    TaskVehicleTempAction(0, vehicle, 7, 2000)  -- Turn left + accelerate
                else
                    if Config.isDebug then print('Vehicle ' .. vehNetID .. ' seems stuck, trying to free it right') end
                    TaskVehicleTempAction(0, vehicle, 8, 2000)  -- Turn right + accelerate
                end
                
                TaskVehicleTempAction(0, vehicle, 27, 2000) -- Brake until car stop or until time ends
                CloseSequenceTask(taskSequence)

                -- Clear current tasks and perform the unstick sequence
                ClearPedTasks(driver)
                TaskPerformSequence(driver, taskSequence)
                ClearSequenceTask(taskSequence)
                Wait(10000) -- Wait for 10 seconds so the sequence can execute fully!
                --TaskVehicleDriveToCoord(driver, vehicle, playerCoords.x, playerCoords.y, playerCoords.z, 30.0, 1, GetEntityModel(vehicle), 787004, 5.0, true)
                TaskVehicleChase(driver, playerPed)
                stuckAttempts[vehNetID] =  stuckAttempts[vehNetID] + 1 
            else
                -- Do nothing if we exceeded attempts. 
            end
            

        else 
            maxUnstuckAttempts = Config.maxCloseUnstuckAttempts 

            -- If exactly == max we abandon vehicle once, then set 999 so it never tries again and saves CPU cycles. 
            if stuckAttempts[vehNetID] == maxUnstuckAttempts then
                -- If we the vehicle is close to the player just get out.
                GetPedsOutOfVehicle(vehicle)
                if Config.isDebug then print('Abandoned nearby stuck vehicle') end
                stuckAttempts[vehNetID] = 999 -- Set special value to prevent checking further, vehicle has been abandoned! 

                return
            elseif stuckAttempts[vehNetID] < maxUnstuckAttempts then

                -- Create a task sequence to unstick the vehicle
                local taskSequence = OpenSequenceTask(0)
                
                TaskVehicleTempAction(0, vehicle, 28, 4000) -- Strong brake + reverse
                if isLeft then
                    if Config.isDebug then print('Vehicle ' .. vehNetID .. ' seems stuck, trying to free it left') end
                    TaskVehicleTempAction(0, vehicle, 7, 2000)  -- Turn left + accelerate
                else
                    if Config.isDebug then print('Vehicle ' .. vehNetID .. ' seems stuck, trying to free it right') end
                    TaskVehicleTempAction(0, vehicle, 8, 2000)  -- Turn right + accelerate
                end
                
                TaskVehicleTempAction(0, vehicle, 27, 2000) -- Brake until car stop or until time ends
                CloseSequenceTask(taskSequence)

                -- Clear current tasks and perform the unstick sequence
                ClearPedTasks(driver)
                TaskPerformSequence(driver, taskSequence)
                ClearSequenceTask(taskSequence)
                Wait(10000) -- Wait for 10 seconds so the sequence can execute fully!
                --TaskVehicleDriveToCoord(driver, vehicle, playerCoords.x, playerCoords.y, playerCoords.z, 30.0, 1, GetEntityModel(vehicle), 787004, 5.0, true)
                TaskVehicleChase(driver, playerPed)
                stuckAttempts[vehNetID] =  stuckAttempts[vehNetID] + 1 
            else
                -- Do nothing if we exceeded attempts. 
            end

        end
    end
end




-- Abandon a vehicle, usually due to being stuck on roof. 
function GetPedsOutOfVehicle(vehicle)
    local seats = GetVehicleModelNumberOfSeats(GetEntityModel(vehicle))
    for i = -1, seats - 2 do
        local ped = GetPedInVehicleSeat(vehicle, i)
        if DoesEntityExist(ped) then
            TaskLeaveVehicle(ped, vehicle, 0)
        end
    end
end




-- Function to handle if the server tried to delete a vehicle and someone was in driver seat still. 
RegisterNetEvent('deleteSpawnedVehicleResponseStolen')
AddEventHandler('deleteSpawnedVehicleResponseStolen', function(vehNetID)
    -- Add to stolen vehicle list to delete later when abandoned.
    stolenVehicles[vehNetID] = { vehNetID = vehNetID, timer = 0 }
    if Config.isDebug then print('Added vehicle/heli/air ID ' .. vehNetID .. ' to stolenVehicles table ') end
end)

-- Cleanup stolen police vehicles once abandoned for Config.stolenVehicleCleanupTimer seconds or far away
local function handleStolenVehicles(playerPed)
    local playerCoords = GetEntityCoords(playerPed)
    local maxTimerCycles = (Config.stolenVehicleCleanupTimer or 180) / Config.scriptFrequencyModulus
    local maxDist = Config.stolenVehicleCleanupDistance or 300.0

    for vehNetID, data in pairs(stolenVehicles) do
        local vehicle = NetToVeh(vehNetID)
        if not DoesEntityExist(vehicle) or vehicle == 0 then
            stolenVehicles[vehNetID] = nil
        elseif isVehicleOccupied(vehicle) then
            data.timer = 0
        else
            local vehCoords = GetEntityCoords(vehicle)
            local dist = #(playerCoords - vehCoords)
            data.timer = data.timer + 1
            if dist > maxDist or data.timer >= maxTimerCycles then
                TriggerServerEvent('deleteSpawnedVehicle', vehNetID)
                stolenVehicles[vehNetID] = nil
                if Config.isDebug then print('Cleaned up abandoned stolen police vehicle ID = ' .. vehNetID) end
            end
        end
    end
end

-- Check if any spawned PD officer is close enough to arrest a downed player
local function isAnyOfficerNearPlayer(playerCoords, maxRadius)
    for _, vehicleData in pairs(spawnedVehicles) do
        for _, officer in pairs(vehicleData.officers) do
            if DoesEntityExist(officer) and not IsPedDeadOrDying(officer, true) then
                if #(playerCoords - GetEntityCoords(officer)) <= maxRadius then
                    return true
                end
            end
        end
    end
    return false
end




-- MAIN LOGIC --


-- AIR UNITS --

-- This function will tell the server to spawn a police unit, and the server will pass back the Network ID of the vehicle + officers spawned so the client can handle them. 
local function spawnHeliUnitNet(wantedLevel, spawnTable)
    local playerPed = PlayerPedId()
    local playerCoords = GetEntityCoords(playerPed)   

    -- Get a safe spawn point
    local spawnCoords = getRandomPointInRange(playerCoords, Config.minHeliSpawnDistance, Config.maxHeliSpawnDistance, Config.minHeliSpawnHeight, Config.maxHeliSpawnHeight)

    if not spawnCoords then
        if Config.isDebug then print('No safe spawn point found') end
        isSpawning = false
        return
    end

    TriggerServerEvent('spawnPoliceHeliNet', wantedLevel, playerCoords, spawnCoords, spawnTable)

end




-- This handles the response from the server after a vehicle and officers are spawned, so they can be tasked and otherwise handled by the client. 
RegisterNetEvent('spawnPoliceHeliNetResponse')
AddEventHandler('spawnPoliceHeliNetResponse', function(vehNetID, unitData)

    local playerPed = PlayerPedId()
    local playerCoords = GetEntityCoords(playerPed)   

    if vehNetID and unitData then
        local vehicle = NetToVeh(vehNetID)

        local waitCount = 0
        while (not DoesEntityExist(vehicle) or vehicle == 0) and waitCount < Config.spawnWaitCount do
            if Config.isDebug then print('HeliSpawn waiting for vehicle = NetToVeh to exist') end
            vehicle = NetToVeh(vehNetID)
            Wait(Config.netWaitTime)
            waitCount = waitCount + 1
        end

        if DoesEntityExist(vehicle) and vehicle ~= 0 then
            NetworkRequestControlOfEntity(vehicle)
            SetEntityAsMissionEntity(vehicle, true, true)
            SetHeliBladesFullSpeed(vehicle)
            SetVehicleEngineOn(vehicle, true, true, false)

            spawnedHeliUnits[vehNetID] = {vehicle = vehicle, officers = {}, officerTasks = {} }

            local seatIndex = -1
            local officerIndex = 0
            local allCrew = {}
            for _, m in ipairs(unitData.pilots or {}) do table.insert(allCrew, { model = m, isPilot = true }) end
            for _, m in ipairs(unitData.peds or {}) do table.insert(allCrew, { model = m, isPilot = false }) end

            for _, crew in ipairs(allCrew) do
                local officer = spawnOfficerInVehicle(vehicle, crew.model, seatIndex)
                if officer then
                    seatIndex = seatIndex + 1
                    officerIndex = officerIndex + 1
                    local pedNetID = PedToNet(officer)

                    SetEntityAsMissionEntity(officer, true, true)
                    SetPedAsCop(officer, true)
                    SetPedRelationshipGroupHash(officer, `COP`)

                    if crew.isPilot then
                        GiveWeaponToPed(officer, GetHashKey('weapon_combatpistol'), 999, false, false)
                        SetPedCombatAttributes(officer, 52, true)
                        SetPedCombatAttributes(officer, 53, true)
                        SetPedCombatAttributes(officer, 85, true)
                        SetPedAccuracy(officer, math.random(20, 30))
                    else
                        givePedLoadout(officer, Config.loadouts[unitData.loadout], GetPlayerWantedLevel(PlayerId()))
                        SetPedCombatAttributes(officer, 2, true)
                        SetPedAccuracy(officer, math.random(10, 20))
                        SetPedFiringPattern(officer, 0x5D60E4E0)
                    end

                    if officerIndex == 1 then
                        TaskVehicleDriveToCoord(officer, vehicle, playerCoords.x, playerCoords.y, playerCoords.z, 60.0, 1, GetEntityModel(vehicle), 16777248, 70.0, true)
                        SetDriverAbility(officer, 1.0)
                        spawnedHeliUnits[vehNetID].officerTasks[pedNetID] = 'DriveToCoord'
                    else
                        spawnedHeliUnits[vehNetID].officerTasks[pedNetID] = 'None'
                    end

                    spawnedHeliUnits[vehNetID].officers[pedNetID] = officer
                end
            end

            if not next(spawnedHeliUnits[vehNetID].officers) then
                TriggerServerEvent('deleteSpawnedVehicle', vehNetID)
                spawnedHeliUnits[vehNetID] = nil
            end
        end
    end

    isSpawning = false

end)




-- This function will tell the server to spawn a police unit, and the server will pass back the Network ID of the vehicle + officers spawned so the client can handle them. 
local function spawnAirUnitNet(wantedLevel, spawnTable)
    local playerPed = PlayerPedId()
    local playerCoords = GetEntityCoords(playerPed)   


    -- Get a safe spawn point
    local spawnCoords = getRandomPointInRange(playerCoords, Config.minAirSpawnDistance, Config.maxAirSpawnDistance, Config.minAirSpawnHeight, Config.maxAirSpawnHeight)

    if not spawnCoords then
        if Config.isDebug then print('No safe spawn point found') end
        isSpawning = false
        return
    end

    TriggerServerEvent('spawnPoliceAirNet', wantedLevel, playerCoords, spawnCoords, spawnTable)

end




-- This handles the response from the server after a vehicle and officers are spawned, so they can be tasked and otherwise handled by the client. 
RegisterNetEvent('spawnPoliceAirNetResponse')
AddEventHandler('spawnPoliceAirNetResponse', function(vehNetID, unitData)

    local playerPed = PlayerPedId()

    if vehNetID and unitData then
        local vehicle = NetToVeh(vehNetID)

        local waitCount = 0
        while (not DoesEntityExist(vehicle) or vehicle == 0) and waitCount < Config.spawnWaitCount do
            if Config.isDebug then print('AirSpawn waiting for vehicle = NetToVeh to exist') end
            vehicle = NetToVeh(vehNetID)
            Wait(Config.netWaitTime)
            waitCount = waitCount + 1
        end

        if DoesEntityExist(vehicle) and vehicle ~= 0 then
            NetworkRequestControlOfEntity(vehicle)
            SetEntityAsMissionEntity(vehicle, true, true)
            SetHeliBladesFullSpeed(vehicle)
            SetVehicleEngineOn(vehicle, true, true, false)
            ControlLandingGear(vehicle, 3)

            spawnedAirUnits[vehNetID] = {vehicle = vehicle, officers = {}, officerTasks = {} }

            local seatIndex = -1
            for i, pedModel in ipairs(unitData.pilots or {}) do
                local officer = spawnOfficerInVehicle(vehicle, pedModel, seatIndex)
                if officer then
                    seatIndex = seatIndex + 1
                    local pedNetID = PedToNet(officer)

                    SetEntityAsMissionEntity(officer, true, true)
                    SetPedAsCop(officer, true)
                    SetPedRelationshipGroupHash(officer, `COP`)

                    SetPedCombatAttributes(officer, 52, true)
                    SetPedCombatAttributes(officer, 53, true)
                    SetPedCombatAttributes(officer, 85, true)
                    SetPedCombatAttributes(officer, 86, true)
                    SetPedAccuracy(officer, math.random(20, 30))

                    GiveWeaponToPed(officer, GetHashKey('weapon_combatpistol'), 999, false, false)
                    GiveWeaponToPed(officer, `VEHICLE_WEAPON_SPACE_ROCKET`, 50, false, true)
                    SetCurrentPedVehicleWeapon(officer, `VEHICLE_WEAPON_SPACE_ROCKET`)

                    if i == 1 then
                        TaskPlaneChase(officer, playerPed, 20, 20, 150)
                        SetDriverAbility(officer, 1.0)
                        spawnedAirUnits[vehNetID].officerTasks[pedNetID] = 'DriveToCoord'
                    else
                        spawnedAirUnits[vehNetID].officerTasks[pedNetID] = 'None'
                    end

                    spawnedAirUnits[vehNetID].officers[pedNetID] = officer
                end
            end

            if not next(spawnedAirUnits[vehNetID].officers) then
                TriggerServerEvent('deleteSpawnedVehicle', vehNetID)
                spawnedAirUnits[vehNetID] = nil
            end
        end
    end

    isSpawning = false

end)




-- GROUND UNITS --

-- This function will tell the server to spawn a police unit, and the server will pass back the Network ID of the vehicle + officers spawned so the client can handle them. 
local function spawnPoliceUnitNet(wantedLevel)
    --if Config.isDebug then print('Spawning Net Unit') end
    local playerPed = PlayerPedId()
    local playerCoords = GetEntityCoords(playerPed)
    local zoneCode = getPlayerZoneCode() -- Zone for determining spawnlists
    local zone = Config.zones[zoneCode]
    local regionCode = nil
    if zone then 
        regionCode = getZoneKey(zone.location)
    else
        if Config.isDebug then print('ERROR: region enum not found for zoneCode = '.. zoneCode) end
        regionCode = 'losSantos'
    end
    

    -- Get a safe spawn point
    local spawnPoint, spawnHeading = getSafeSpawnPoint(playerCoords, Config.minPoliceSpawnDistance, Config.maxPoliceSpawnDistance) 
    if not spawnPoint then
        if Config.isDebug then print('No safe spawn point found') end
        isSpawning = false
        return
    end

    local dlcSupport = {
        polgauntlet = IsModelInCdimage(`polgauntlet`),
        polcoquette = IsModelInCdimage(`polcoquette`),
        polimpaler5 = IsModelInCdimage(`polimpaler5`),
        poldominator10 = IsModelInCdimage(`poldominator10`),
        poldorado = IsModelInCdimage(`poldorado`),
        polterminus = IsModelInCdimage(`polterminus`),
        polgreenwood = IsModelInCdimage(`polgreenwood`),
    }

    TriggerServerEvent('spawnPoliceUnitNet', wantedLevel, playerCoords, regionCode, spawnPoint, spawnHeading, copsKilledDuringChase, dlcSupport)

end




-- This handles the response from the server after a vehicle and officers are spawned, so they can be tasked and otherwise handled by the client. 
RegisterNetEvent('spawnPoliceUnitNetResponse')
AddEventHandler('spawnPoliceUnitNetResponse', function(vehNetID, unitData)

    local playerPed = PlayerPedId()
    local playerCoords = GetEntityCoords(playerPed)   

    if vehNetID and unitData then
        local vehicle = NetToVeh(vehNetID)

        local waitCount = 0
        while (not DoesEntityExist(vehicle) or vehicle == 0) and waitCount < Config.spawnWaitCount do
            if Config.isDebug then print('UnitSpawn waiting for vehicle = NetToVeh to exist') end
            vehicle = NetToVeh(vehNetID)
            Wait(Config.netWaitTime)
            waitCount = waitCount + 1
        end

        if DoesEntityExist(vehicle) and vehicle ~= 0 then
            NetworkRequestControlOfEntity(vehicle)
            SetEntityAsMissionEntity(vehicle, true, true)
            SetVehicleOnGroundProperly(vehicle)

            if Config.policeVehicleSpeedBoost then
                SetVehicleModKit(vehicle, 0)
                local engineMod = GetNumVehicleMods(vehicle, 11)
                if engineMod > 0 then SetVehicleMod(vehicle, 11, engineMod - 1, false) end
                local brakeMod = GetNumVehicleMods(vehicle, 12)
                if brakeMod > 0 then SetVehicleMod(vehicle, 12, brakeMod - 1, false) end
                local transMod = GetNumVehicleMods(vehicle, 13)
                if transMod > 0 then SetVehicleMod(vehicle, 13, transMod - 1, false) end
                ToggleVehicleMod(vehicle, 18, true) -- Turbo
                SetVehicleEnginePowerMultiplier(vehicle, Config.policeVehiclePowerMultiplier or 25.0)
                ModifyVehicleTopSpeed(vehicle, Config.policeVehicleTopSpeedMultiplier or 15.0)
            end

            if Config.PoliceVisualPolish then
                SetVehicleDirtLevel(vehicle, 0.0)
                SetVehicleModKit(vehicle, 0)
                ToggleVehicleMod(vehicle, 22, true) -- Crisp Xenon headlights
            end

            local vehModel = GetEntityModel(vehicle)
            if Config.ArmoredPoliceBulletproofTires and (vehModel == `riot` or vehModel == `fbi` or vehModel == `fbi2` or vehModel == `kuruma2`) then
                SetVehicleTyresCanBurst(vehicle, false)
            end

            spawnedVehicles[vehNetID] = {vehicle = vehicle, officers = {}, officerTasks = {} }

            local seatIndex = -1
            for i, pedModel in ipairs(unitData.peds or {}) do
                local officer = spawnOfficerInVehicle(vehicle, pedModel, seatIndex)
                if officer then
                    seatIndex = seatIndex + 1
                    local pedNetID = PedToNet(officer)

                    SetEntityAsMissionEntity(officer, true, true)
                    SetPedAsCop(officer, true)
                    SetPedRelationshipGroupHash(officer, `COP`)
                    SetPedCombatAttributes(officer, 2, true)  -- Able to driveby
                    SetPedCombatAttributes(officer, 3, true)  -- Can leave vehicles
                    SetPedCombatAttributes(officer, 5, true)  -- Always fight
                    SetPedCombatAttributes(officer, 21, true) -- Can chase target on foot
                    SetPedCombatAttributes(officer, 22, true) -- Drag injured peds to safety
                    SetPedCombatAttributes(officer, 28, true) -- Frustrated advance when LOS blocked
                    SetPedCombatAttributes(officer, 46, true) -- Fight armed peds
                    SetPedCombatAttributes(officer, 67, true) -- Ignore brief blocked LOS weighting
                    SetPedSeeingRange(officer, 150.0)
                    SetPedHearingRange(officer, 120.0)
                    SetPedIdRange(officer, 150.0)
                    SetPedCombatAbility(officer, 2)
                    SetPedCombatMovement(officer, 3) -- Will advance / flank aggressively
                    SetPedCombatRange(officer, 2)    -- Far combat range
                    SetPedAccuracy(officer, math.random(Config.officerAccuracyMin or 15, Config.officerAccuracyMax or 35))
                    SetPedFiringPattern(officer, 0xD6FF6D61)
                    SetPedGetOutUpsideDownVehicle(officer, true)

                    givePedLoadout(officer, Config.loadouts[unitData.loadout], GetPlayerWantedLevel(PlayerId()))

                    -- Set the driver to pursue the player
                    if i == 1 then
                        local chaseSpeed = Config.policeChaseSpeed or 55.0
                        TaskVehicleDriveToCoord(officer, vehicle, playerCoords.x, playerCoords.y, playerCoords.z, chaseSpeed, 1, GetEntityModel(vehicle), 787004, 5.0, true)
                        spawnedVehicles[vehNetID].officerTasks[pedNetID] = 'DriveToCoord'
                        SetDriverAbility(officer, 1.0)
                        SetDriverAggressiveness(officer, Config.policeDriverAggressiveness or 0.9)
                        SetDriveTaskCruiseSpeed(officer, chaseSpeed)
                        SetDriveTaskMaxCruiseSpeed(officer, chaseSpeed)
                        SetVehicleSiren(vehicle, true)
                        SetSirenKeepOn(vehicle, true)
                    else
                        spawnedVehicles[vehNetID].officerTasks[pedNetID] = 'None'
                    end

                    spawnedVehicles[vehNetID].officers[pedNetID] = officer
                end
            end

            if next(spawnedVehicles[vehNetID].officers) then
                -- Will check if vehicle is stuck and try to free it. 
                MonitorVehicle(vehNetID)
            else
                TriggerServerEvent('deleteSpawnedVehicle', vehNetID)
                spawnedVehicles[vehNetID] = nil
            end
        end
    end

    isSpawning = false

end)





-- Function to maintain the desired number of police units
local function maintainPoliceUnits(wantedLevel)
    local playerPed = PlayerPedId()
    local playerVeh = GetVehiclePedIsIn(playerPed, false)

    local maxUnits = Config.maxUnitsPerLevel[wantedLevel] or 0
    local currentUnits = 0

    local maxHeliUnits = Config.maxHeliUnitsPerLevel[wantedLevel] or 0
    local currentHeliUnits = 0

    local maxAirUnits = Config.maxAirUnitsPerLevel[wantedLevel] or 0
    local currentAirUnits = 0


    -- Do Ground Units --
    local spawnGroundUnits = false
    if playerVeh ~= 0 then
        if IsThisModelAPlane(GetEntityModel(playerVeh)) then
            -- Player is in a plane
            spawnGroundUnits = Config.spawnGroundUnitsInPlane
        elseif IsThisModelAHeli(GetEntityModel(playerVeh)) then
            -- Player is in a helicopter
            spawnGroundUnits = Config.spawnGroundUnitsInHeli
        else
            -- Player is in a car
            spawnGroundUnits = true
        end
    else
        -- Player is on foot
        spawnGroundUnits = true
    end

    if spawnGroundUnits then
        
        for _, vehicleData in pairs(spawnedVehicles) do
            currentUnits = currentUnits + 1
        end

        --if Config.isDebug then print('currentUnits = ' ..currentUnits.. ' and maxUnits = ' ..maxUnits .. ' and isSpawning = ' .. tostring(isSpawning)) end

        -- Spawn additional units if needed
        while currentUnits < maxUnits and isSpawning == false do
            -- Set isSpawning = true so we don't keep requesting the server to spawn units while still waiting for a response from the last request!
            isSpawning = true
            spawnPoliceUnitNet(wantedLevel)
            currentUnits = currentUnits + 1
        end
    end
    

    -- Do Heli Units --
    local heliSpawnTable = nil

    if playerVeh ~= 0 then
        if IsThisModelAPlane(GetEntityModel(playerVeh)) then
            -- Player is in a plane
            -- We don't spawn helis anymore if player is in a plane.
        elseif IsThisModelAHeli(GetEntityModel(playerVeh)) then
            -- Player is in a helicopter
            heliSpawnTable = Config.milHelis
        else
            -- Player is in a car
            heliSpawnTable = Config.polHelis
        end
    else
        -- Player is on foot
        heliSpawnTable = Config.polHelis 
    end

    if heliSpawnTable then
        for _, vehicleData in pairs(spawnedHeliUnits) do
            currentHeliUnits = currentHeliUnits + 1
        end

        --if Config.isDebug then print('currentHeliUnits = ' ..currentHeliUnits.. ' and maxHeliUnits = ' ..maxHeliUnits .. ' and isSpawning = ' .. tostring(isSpawning)) end
        -- Spawn additional units if needed
        while currentHeliUnits < maxHeliUnits and isSpawning == false do
            -- Set isSpawning = true so we don't keep requesting the server to spawn units while still waiting for a response from the last request!
            isSpawning = true
            spawnHeliUnitNet(wantedLevel, heliSpawnTable)
            currentHeliUnits = currentHeliUnits + 1
        end
    end
    


    -- Do Air Units --
    local airSpawnTable = nil

    if playerVeh ~= 0 then
        if IsThisModelAPlane(GetEntityModel(playerVeh)) then
            -- Player is in a plane
            airSpawnTable = Config.milPlanes
        elseif IsThisModelAHeli(GetEntityModel(playerVeh)) then
            -- Player is in a helicopter
            airSpawnTable = Config.milPlanes
        else
            -- Player is in a car
            -- We don't spawn planes anymore if player is in a car
        end
    else
        -- Player is on foot
        -- We don't spawn planes anymore if player is on foot
    end


    if airSpawnTable then
        for _, vehicleData in pairs(spawnedAirUnits) do
            currentAirUnits = currentAirUnits + 1
        end

        --if Config.isDebug then print('currentAirUnits = ' ..currentAirUnits.. ' and maxAirUnits = ' ..maxAirUnits .. ' and isSpawning = ' .. tostring(isSpawning)) end
        -- Spawn additional units if needed
        while currentAirUnits < maxAirUnits and isSpawning == false do
            -- Set isSpawning = true so we don't keep requesting the server to spawn units while still waiting for a response from the last request!
            isSpawning = true
            spawnAirUnitNet(wantedLevel, airSpawnTable)
            currentAirUnits = currentAirUnits + 1
        end
    end
    



end




-- Helper: Share spotted player coordinates across all PD ground & air units
local function updateSharedTargetCoordination(playerPed, wantedLevel)
    if not Config.EnableUnitCoordination then
        sharedTargetPos = GetEntityCoords(playerPed)
        return
    end

    local pCoords = GetEntityCoords(playerPed)
    local groundSpotted = false
    local heliSpotted = false

    for _, vehicleData in pairs(spawnedVehicles) do
        for _, officer in pairs(vehicleData.officers) do
            if DoesEntityExist(officer) and not IsPedDeadOrDying(officer, true) then
                local dist = #(pCoords - GetEntityCoords(officer))
                if dist <= 45.0 or (dist <= 160.0 and HasEntityClearLosToEntity(officer, playerPed, 17)) then
                    groundSpotted = true
                    break
                end
            end
        end
        if groundSpotted then break end
    end

    for _, vehicleData in pairs(spawnedHeliUnits) do
        if DoesEntityExist(vehicleData.vehicle) and #(pCoords - GetEntityCoords(vehicleData.vehicle)) <= 260.0 then
            for _, officer in pairs(vehicleData.officers) do
                if DoesEntityExist(officer) and not IsPedDeadOrDying(officer, true) then
                    if HasEntityClearLosToEntity(officer, playerPed, 17) or #(pCoords - GetEntityCoords(vehicleData.vehicle)) <= 140.0 then
                        heliSpotted = true
                        break
                    end
                end
            end
        end
        if heliSpotted then break end
    end

    if groundSpotted or heliSpotted then
        sharedTargetPos = pCoords
        if heliSpotted and not groundSpotted and Config.EnableDispatchAudio then
            local now = GetGameTimer()
            if now - lastRadioReportTime > 20000 then
                lastRadioReportTime = now
                PlaySoundFrontend(-1, 'CONFIRM_BEEP', 'HUD_MINI_GAME_SOUNDSET', true)
                notifyPlayer('Bộ đàm PD: Trực thăng đã phát hiện mục tiêu, đang dẫn đường cho xe mặt đất!', 'primary')
            end
        end
    elseif not sharedTargetPos then
        sharedTargetPos = pCoords
    end
end

-- Helper: Drive/intercept using longrange when far (>120m) and aggressive chase when close (<=120m)
local function taskDriverPursuit(officer, vehicle, playerPed, vehNetID, pedNetID, distance, wantedLevel)
    local chaseSpeed = Config.policeChaseSpeed or 55.0
    local drivingStyle = Config.policeDrivingStyle or 787004
    local taskStatus = spawnedVehicles[vehNetID].officerTasks[pedNetID]
    local now = GetGameTimer()

    if distance > 120.0 and sharedTargetPos then
        if taskStatus ~= 'InterceptCoord' or (now - lastInterceptRefresh > 4000) then
            lastInterceptRefresh = now
            TaskVehicleDriveToCoordLongrange(officer, vehicle, sharedTargetPos.x, sharedTargetPos.y, sharedTargetPos.z, chaseSpeed, drivingStyle, 15.0)
            SetDriverAbility(officer, 1.0)
            SetDriverAggressiveness(officer, Config.policeDriverAggressiveness or 0.9)
            SetDriveTaskCruiseSpeed(officer, chaseSpeed)
            SetDriveTaskMaxCruiseSpeed(officer, chaseSpeed)
            spawnedVehicles[vehNetID].officerTasks[pedNetID] = 'InterceptCoord'
        end
    else
        if taskStatus ~= 'VehicleChase' then
            TaskVehicleChase(officer, playerPed)
            SetTaskVehicleChaseBehaviorFlag(officer, 8, true) -- Boxing and PIT
            if wantedLevel >= (Config.policeRamMinWanted or 3) then
                SetTaskVehicleChaseBehaviorFlag(officer, 32, true) -- Ramming at 3+ stars
            end
            SetTaskVehicleChaseIdealPursuitDistance(officer, 8.0)
            SetDriverAbility(officer, 1.0)
            SetDriverAggressiveness(officer, Config.policeDriverAggressiveness or 0.9)
            SetDriveTaskCruiseSpeed(officer, chaseSpeed)
            SetDriveTaskMaxCruiseSpeed(officer, chaseSpeed)
            spawnedVehicles[vehNetID].officerTasks[pedNetID] = 'VehicleChase'
        else
            SetDriveTaskCruiseSpeed(officer, chaseSpeed)
            SetDriveTaskMaxCruiseSpeed(officer, chaseSpeed)
        end
    end
end

-- Function to handle police foot chase and vehicle retrieval
local function handleChaseBehavior(vehicleData, playerPed, vehNetID, wantedLevel)
    local playerCoords = GetEntityCoords(playerPed)
    local vehicle = vehicleData.vehicle
    if not DoesEntityExist(vehicle) or vehicle == 0 then
        vehicle = NetToVeh(vehNetID)
        vehicleData.vehicle = vehicle
    end

    for pedNetID, officerData in pairs(vehicleData.officers) do
        local officer = officerData
        if not DoesEntityExist(officer) or officer == 0 then
            officer = NetToPed(pedNetID)
            if DoesEntityExist(officer) and officer ~= 0 then
                vehicleData.officers[pedNetID] = officer
            end
        end

        if not DoesEntityExist(officer) or officer == 0 then
            if Config.isDebug then print('HandleChase ped ID ' .. pedNetID .. ' NetToPed still nil or 0, gave up ') end
        else
            local officerCoords = GetEntityCoords(officer)
            local distance = Vdist(playerCoords.x, playerCoords.y, playerCoords.z, officerCoords.x, officerCoords.y, officerCoords.z)

            --Equivalent to checkDeadPeds but for farPeds, done here to leverage distance check
            if distance > Config.officerTooFarDistance then
                if farOfficers[pedNetID] then
                    farOfficers[pedNetID].timer = farOfficers[pedNetID].timer + 1
                else
                    farOfficers[pedNetID] = { officer = officer, timer = 0 }
                end
            else
                farOfficers[pedNetID] = nil
            end

            if IsPedInAnyVehicle(playerPed, false) then
                -- Player is in a vehicle
                if IsPedInAnyVehicle(officer, false) then
                    if GetPedInVehicleSeat(GetVehiclePedIsIn(officer, false), -1) == officer then 
                        taskDriverPursuit(officer, vehicle, playerPed, vehNetID, pedNetID, distance, wantedLevel or 1)
                    else
                        local taskStatus = spawnedVehicles[vehNetID].officerTasks[pedNetID]
                        if taskStatus ~= 'CombatPed' then  
                            TaskCombatPed(officer, playerPed, 0, 16)
                            spawnedVehicles[vehNetID].officerTasks[pedNetID] = 'CombatPed'
                        end    
                    end
                else
                    local nearbyVehicle = (DoesEntityExist(vehicle) and IsVehicleDriveable(vehicle, false) and #(officerCoords - GetEntityCoords(vehicle)) <= 100.0) and vehicle or getClosestVehicleNative(officerCoords, 100.0)
                    if nearbyVehicle and nearbyVehicle ~= 0 then
                        local taskStatus = spawnedVehicles[vehNetID].officerTasks[pedNetID]
                        if taskStatus ~= 'EnterVehicle' then  
                            TaskEnterVehicle(officer, nearbyVehicle, 20000, -1, 1.5, 8, 0)
                            spawnedVehicles[vehNetID].officerTasks[pedNetID] = 'EnterVehicle'
                        end
                    end
                end
            else
                -- Player is on foot
                if distance > Config.footChaseDistance then
                    if IsPedInAnyVehicle(officer, false) then
                        if GetPedInVehicleSeat(GetVehiclePedIsIn(officer, false), -1) == officer then 
                            taskDriverPursuit(officer, vehicle, playerPed, vehNetID, pedNetID, distance, wantedLevel or 1)
                        else
                            local taskStatus = spawnedVehicles[vehNetID].officerTasks[pedNetID]
                            if taskStatus ~= 'CombatPed' then  
                                TaskCombatPed(officer, playerPed, 0, 16)
                                spawnedVehicles[vehNetID].officerTasks[pedNetID] = 'CombatPed'
                            end    
                        end
                    else
                        local taskStatus = spawnedVehicles[vehNetID].officerTasks[pedNetID]
                        if taskStatus ~= 'CombatPed' then
                            SetPedCombatMovement(officer, 3)
                            TaskCombatPed(officer, playerPed, 0, 16)
                            spawnedVehicles[vehNetID].officerTasks[pedNetID] = 'CombatPed'
                        end
                    end
                else
                    if IsPedInAnyVehicle(officer, false) then
                        local taskStatus = spawnedVehicles[vehNetID].officerTasks[pedNetID]
                        if taskStatus ~= 'LeaveVehicle' then
                            TaskLeaveVehicle(officer, GetVehiclePedIsIn(officer, false), 256)
                            spawnedVehicles[vehNetID].officerTasks[pedNetID] = 'LeaveVehicle'
                        end
                    else
                        local taskStatus = spawnedVehicles[vehNetID].officerTasks[pedNetID]
                        if taskStatus ~= 'CombatPed' then  
                            TaskCombatPed(officer, playerPed, 0, 16)
                            spawnedVehicles[vehNetID].officerTasks[pedNetID] = 'CombatPed'
                        end
                    end
                end
            end
        end
    end
end




-- Function to handle heli chase
local function handleHeliChaseBehavior(vehicleData, playerPed, vehNetID)
    local playerCoords = GetEntityCoords(playerPed)
    local vehicle = NetToVeh(vehNetID) 
        
    -- I've found that one call isn't enough, and it can take multiple NetToVeh calls before it is not nil or == 0 regardless of the time that has passed since spawn. 
    local waitCount = 0
    while (not vehicle or vehicle == 0) and waitCount < Config.controlWaitCount do
        vehicle = NetToVeh(vehNetID)
        Wait(Config.netWaitTime)
        waitCount = waitCount + 1
    end

    if (not vehicle or vehicle == 0) then
        if Config.isDebug then print('HandleHeli vehicle ID ' .. vehNetID .. ' NetToVeh still nil or 0, gave up ') end
    elseif DoesEntityExist(vehicle) then
        if Config.EnableHeliSearchlight then
            local hour = GetClockHours()
            local isNight = (hour >= 20 or hour < 6)
            SetVehicleSearchlight(vehicle, isNight, isNight)
        end

        -- SWAT rappel from polmav when wanted >= 4 and player is on foot
        if Config.EnableHeliRappel and GetPlayerWantedLevel(PlayerId()) >= (Config.HeliRappelMinWanted or 4) and not IsPedInAnyVehicle(playerPed, false) then
            local now = GetGameTimer()
            if GetEntityModel(vehicle) == `polmav` and #(playerCoords - GetEntityCoords(vehicle)) <= 80.0 and (now - lastHeliRappelTime >= (Config.HeliRappelCooldown or 35000)) then
                local rappelled = false
                for seat = 1, 2 do
                    local passenger = GetPedInVehicleSeat(vehicle, seat)
                    if passenger and passenger ~= 0 and DoesEntityExist(passenger) and not IsPedDeadOrDying(passenger, true) then
                        TaskRappelFromHeli(passenger, 10.0)
                        rappelled = true
                    end
                end
                if rappelled then
                    lastHeliRappelTime = now
                    notifyPlayer('Biệt đội SWAT đang đu dây từ trực thăng xuống!', 'error')
                end
            end
        end
    end

    for pedNetID, officerData in pairs(vehicleData.officers) do
        local officer = NetToPed(pedNetID) 

        -- I've found that one call isn't enough, and it can take multiple NetToPed calls before it is not nil or == 0 regardless of the time that has passed since spawn. 
        local waitCount = 0
        while (not officer or officer == 0) and waitCount < Config.controlWaitCount do
            officer = NetToPed(pedNetID)
            Wait(Config.netWaitTime)
            waitCount = waitCount + 1
        end

        if not DoesEntityExist(officer) or officer == 0 then
            if Config.isDebug then print('HandleHeli ped ID ' .. pedNetID .. ' NetToPed still nil or 0, gave up ') end
        else
            local officerCoords = GetEntityCoords(officer)
            local distance = Vdist(playerCoords.x, playerCoords.y, playerCoords.z, officerCoords.x, officerCoords.y, officerCoords.z)

            --Equivalent to checkDeadPeds but for farPeds, done here to leverage distance check
            if distance > Config.heliTooFarDistance then
                if farHeliPeds[pedNetID] then
                    farHeliPeds[pedNetID].timer = farHeliPeds[pedNetID].timer + 1
                else
                    farHeliPeds[pedNetID] = { officer = officer, timer = 0 }
                end
            else
                farHeliPeds[pedNetID] = nil
            end

            if IsPedInAnyVehicle(playerPed, false) then
                -- Player is in a vehicle
                if IsPedInAnyVehicle(officer, false) then
                    if GetPedInVehicleSeat(GetVehiclePedIsIn(officer), -1) == officer then 

                        local taskStatus = spawnedHeliUnits[vehNetID].officerTasks[pedNetID]
                        if taskStatus ~= 'VehicleChase' then  
                            --TaskVehicleChase(officer, playerPed)
                            TaskHeliChase(officer, playerPed, 0, 0, 120)
                            spawnedHeliUnits[vehNetID].officerTasks[pedNetID] = 'VehicleChase'
                        end
                    else
                        local taskStatus = spawnedHeliUnits[vehNetID].officerTasks[pedNetID]
                        if taskStatus ~= 'CombatPed' then  
                            TaskCombatPed(officer, playerPed, 0, 16)
                            spawnedHeliUnits[vehNetID].officerTasks[pedNetID] = 'CombatPed'
                        end    
                    end

                else
                    local nearbyVehicle = getClosestVehicleNative(officerCoords, 100.0)
                    if nearbyVehicle then
                        -- If pilots are somehow out of their helicopter alive and player is fleeing steal a car
                        local taskStatus = spawnedHeliUnits[vehNetID].officerTasks[pedNetID]
                        if taskStatus ~= 'EnterVehicle' then
                            TaskEnterVehicle(officer, nearbyVehicle, 20000, -1, 1.5, 8, 0)
                            spawnedHeliUnits[vehNetID].officerTasks[pedNetID] = 'EnterVehicle'
                        end
                    end
                end
            else

                if IsPedInAnyVehicle(officer, false) then
                    if GetPedInVehicleSeat(GetVehiclePedIsIn(officer), -1) == officer then 
                        local taskStatus = spawnedHeliUnits[vehNetID].officerTasks[pedNetID]
                        if taskStatus ~= 'VehicleChase' then  
                            --TaskVehicleChase(officer, playerPed)
                            TaskHeliChase(officer, playerPed, 0, 0, 120)
                            spawnedHeliUnits[vehNetID].officerTasks[pedNetID] = 'VehicleChase'
                        end
                    else
                        local taskStatus = spawnedHeliUnits[vehNetID].officerTasks[pedNetID]
                        if taskStatus ~= 'CombatPed' then  
                            TaskCombatPed(officer, playerPed, 0, 16)
                            spawnedHeliUnits[vehNetID].officerTasks[pedNetID] = 'CombatPed'
                        end    
                    end
                end

            end

        end
    end
end




-- Function to handle air chase
local function handleAirChaseBehavior(vehicleData, playerPed, vehNetID)
    local playerCoords = GetEntityCoords(playerPed)
    local vehicle = NetToVeh(vehNetID) 
        
    -- I've found that one call isn't enough, and it can take multiple NetToVeh calls before it is not nil or == 0 regardless of the time that has passed since spawn. 
    local waitCount = 0
    while (not vehicle or vehicle == 0) and waitCount < Config.controlWaitCount do
        vehicle = NetToVeh(vehNetID)
        Wait(Config.netWaitTime)
        waitCount = waitCount + 1
    end

    if (not vehicle or vehicle == 0) then
        if Config.isDebug then print('HandleAir vehicle ID ' .. vehNetID .. ' NetToVeh still nil or 0, gave up ') end
    end

    for pedNetID, officerData in pairs(vehicleData.officers) do
        local officer = NetToPed(pedNetID) 

        -- I've found that one call isn't enough, and it can take multiple NetToPed calls before it is not nil or == 0 regardless of the time that has passed since spawn. 
        local waitCount = 0
        while (not officer or officer == 0) and waitCount < Config.controlWaitCount do
            officer = NetToPed(pedNetID)
            Wait(Config.netWaitTime)
            waitCount = waitCount + 1
        end

        if not DoesEntityExist(officer) or officer == 0 then
            if Config.isDebug then print('HandleAir ped ID ' .. pedNetID .. ' NetToPed still nil or 0, gave up ') end
        else
            local officerCoords = GetEntityCoords(officer)
            local distance = Vdist(playerCoords.x, playerCoords.y, playerCoords.z, officerCoords.x, officerCoords.y, officerCoords.z)

            --Equivalent to checkDeadPeds but for farPeds, done here to leverage distance check
            if distance > Config.planeTooFarDistance then
                if farAirPeds[pedNetID] then
                    farAirPeds[pedNetID].timer = farAirPeds[pedNetID].timer + 1
                else
                    farAirPeds[pedNetID] = { officer = officer, timer = 0 }
                end
            else
                farAirPeds[pedNetID] = nil
            end

            if IsPedInAnyVehicle(playerPed, false) then
                local playerVeh = GetVehiclePedIsIn(playerPed, false)
                -- Player is in a vehicle
                if IsPedInAnyVehicle(officer, false) then
                    if GetPedInVehicleSeat(GetVehiclePedIsIn(officer), -1) == officer then 
                        local taskStatus = spawnedAirUnits[vehNetID].officerTasks[pedNetID]
                        if taskStatus ~= 'VehicleChase' then  
                            --TaskVehicleChase(officer, playerPed)
                            --TaskPlaneChase(officer, playerPed, 0, 0, 80)
                            -- Assign the attack mission to the pilot
                            TaskVehicleMission(officer, vehicle, playerVeh, 6, 1000.0, 1073741824, 1, 0.0, true)

                            spawnedAirUnits[vehNetID].officerTasks[pedNetID] = 'VehicleChase'
                        end
                    else
                        local taskStatus = spawnedAirUnits[vehNetID].officerTasks[pedNetID]
                        if taskStatus ~= 'CombatPed' then  
                            TaskCombatPed(officer, playerPed, 0, 16)
                            spawnedAirUnits[vehNetID].officerTasks[pedNetID] = 'CombatPed'
                        end   
                    end
                else
                    local nearbyVehicle = getClosestVehicleNative(officerCoords, 100.0)
                    if nearbyVehicle then
                        local taskStatus = spawnedAirUnits[vehNetID].officerTasks[pedNetID]
                        if taskStatus ~= 'EnterVehicle' then
                            -- If pilots are somehow out of their helicopter and player is fleeing steal a car
                            TaskEnterVehicle(officer, nearbyVehicle, 20000, -1, 1.5, 8, 0)
                            spawnedAirUnits[vehNetID].officerTasks[pedNetID] = 'EnterVehicle'
                        end
                    end
                end
                
            else

                if IsPedInAnyVehicle(officer, false) then
                    if GetPedInVehicleSeat(GetVehiclePedIsIn(officer), -1) == officer then 
                        local taskStatus = spawnedAirUnits[vehNetID].officerTasks[pedNetID]
                        if taskStatus ~= 'VehicleChase' then  
                            --TaskVehicleChase(officer, playerPed)
                            TaskPlaneChase(officer, playerPed, 20, 20, 150)
                            spawnedAirUnits[vehNetID].officerTasks[pedNetID] = 'VehicleChase'
                        end
                    else
                        local taskStatus = spawnedAirUnits[vehNetID].officerTasks[pedNetID]
                        if taskStatus ~= 'CombatPed' then  
                            TaskCombatPed(officer, playerPed, 0, 16)
                            spawnedAirUnits[vehNetID].officerTasks[pedNetID] = 'CombatPed'
                        end    
                    end
                end

            end
        end
    end
end




-- Function to check for dead peds and start the timer
local function checkDeadPeds()

    -- Ground Units --
    for vehNetID, vehicleData in pairs(spawnedVehicles) do
        for pedNetID, officerData in pairs(vehicleData.officers) do
            local officer = NetToPed(pedNetID) 

            -- I've found that one call isn't enough, and it can take multiple NetToPed calls before it is not nil or == 0 regardless of the time that has passed since spawn. 
            local waitCount = 0
            while (not officer or officer == 0) and waitCount < Config.controlWaitCount do
                officer = NetToPed(pedNetID)
                Wait(Config.netWaitTime)
                waitCount = waitCount + 1
            end
            if not DoesEntityExist(officer) or officer == 0 then
                if Config.isDebug then print('CheckDeadUnit ped ID ' .. pedNetID .. ' NetToPed still nil or 0, gave up ') end
            elseif IsPedDeadOrDying(officer, true) then
                local deadPed = deadPeds[pedNetID]
                --If they are already added don't add them again
                if not deadPed then
                    deadPeds[pedNetID] = { officer = officer, timer = 0 }
                    copsKilledDuringChase = copsKilledDuringChase + 1
                end   
            end
        end
    end

    -- Heli Units --
    for vehNetID, vehicleData in pairs(spawnedHeliUnits) do
        for pedNetID, officerData in pairs(vehicleData.officers) do
            local officer = NetToPed(pedNetID) 

            -- I've found that one call isn't enough, and it can take multiple NetToPed calls before it is not nil or == 0 regardless of the time that has passed since spawn. 
            local waitCount = 0
            while (not officer or officer == 0) and waitCount < Config.controlWaitCount do
                officer = NetToPed(pedNetID)
                Wait(Config.netWaitTime)
                waitCount = waitCount + 1
            end
            if not DoesEntityExist(officer) or officer == 0 then
                if Config.isDebug then print('CheckDeadHeli ped ID ' .. pedNetID .. ' NetToPed still nil or 0, gave up ') end
            end
            --if Config.isDebug then print('CLIENT NetToPed for netID ' ..pedNetID .. ' returned entityID ' .. officer)  end
            --if Config.isDebug then print('CLIENT PedToNet for entityID ' ..officer.. ' returned NetID = ' .. PedToNet(officer))  end

            if IsPedDeadOrDying(officer, true) then
                local deadPed = deadHeliPeds[pedNetID]
                --If they are already added don't add them again
                if not deadPed then
                    deadHeliPeds[pedNetID] = { officer = officer, timer = 0 }
                end   
            end
        end
    end

    -- Air Units --
    for vehNetID, vehicleData in pairs(spawnedAirUnits) do
        for pedNetID, officerData in pairs(vehicleData.officers) do
            local officer = NetToPed(pedNetID) 

            -- I've found that one call isn't enough, and it can take multiple NetToPed calls before it is not nil or == 0 regardless of the time that has passed since spawn. 
            local waitCount = 0
            while (not officer or officer == 0) and waitCount < Config.controlWaitCount do
                officer = NetToPed(pedNetID)
                Wait(Config.netWaitTime)
                waitCount = waitCount + 1
            end
            if not DoesEntityExist(officer) or officer == 0 then
                if Config.isDebug then print('CheckDeadAir ped ID ' .. pedNetID .. ' NetToPed still nil or 0, gave up ') end
            end
            --if Config.isDebug then print('CLIENT NetToPed for netID ' ..pedNetID .. ' returned entityID ' .. officer)  end
            --if Config.isDebug then print('CLIENT PedToNet for entityID ' ..officer.. ' returned NetID = ' .. PedToNet(officer))  end

            if IsPedDeadOrDying(officer, true) then
                local deadPed = deadAirPeds[pedNetID]
                --If they are already added don't add them again
                if not deadPed then
                    deadAirPeds[pedNetID] = { officer = officer, timer = 0 }
                end   
            end
        end
    end


end




-- Function to handle the deletion of dead peds after timer
local function handleDeadPeds()

    -- Ground Units --
    for pedNetID, deadPed in pairs(deadPeds) do

        deadPed.timer = deadPed.timer + 1

        if deadPed.timer >= (Config.deadOfficerCleanupTimer / Config.scriptFrequencyModulus) then

            -- We should be able to tell the server to delete the NetID whether it exists locally for us or not and trust that it will be removed and remove it from the table now
            if Config.isDebug then print('Removing DeadOfficer ID = ' .. pedNetID) end
            TriggerServerEvent('deleteSpawnedPed', pedNetID)
            deadPeds[pedNetID] = nil

            -- Loop through all stored vehicles and set officers[pedNetID] = nil
            -- If our officer exists for that vehicle, they are removed. Otherwise does nothing. 
            for vehNetID, vehicleData in pairs(spawnedVehicles) do

                if Config.isDebug then print('Checking vehNetID = '.. vehNetID .. ' for dead ped = ' ..pedNetID) end
                if vehicleData.officers[pedNetID] then
                    if Config.isDebug then print('Found ped in vehicleData.officers for pedNetID = ' .. pedNetID) end
                    vehicleData.officers[pedNetID] = nil

                    if not next(vehicleData.officers) then
                        -- If no officers left assigned tells server to delete vehicle. Server will check if there is a ped in the driver seat first.
                        -- If they are, the server will not delete the vehicle but send back a response to the client to add to stolenVehicles table instead.
                        if Config.isDebug then print('Removing DeadOfficerVehicle ID = ' .. vehNetID) end
                        TriggerServerEvent('deleteSpawnedVehicle', vehNetID)
                        spawnedVehicles[vehNetID] = nil  
                    end
                    break
                end
            end

        end
    end


    -- Heli Units --
    for pedNetID, deadPed in pairs(deadHeliPeds) do

        deadPed.timer = deadPed.timer + 1

        if deadPed.timer >= (Config.deadHeliPilotCleanupTimer / Config.scriptFrequencyModulus) then

            -- We should be able to tell the server to delete the NetID whether it exists locally for us or not and trust that it will be removed and remove it from the table now
            if Config.isDebug then print('Removing HeliPilot ID = ' .. pedNetID) end
            TriggerServerEvent('deleteSpawnedPed', pedNetID)
            deadHeliPeds[pedNetID] = nil

            -- Loop through all stored vehicles and set officers[pedNetID] = nil
            -- If our officer exists for that vehicle, they are removed. Otherwise does nothing. 
            for vehNetID, vehicleData in pairs(spawnedHeliUnits) do
                if vehicleData.officers[pedNetID] then
                    vehicleData.officers[pedNetID] = nil

                    if not next(vehicleData.officers) then
                        -- If no officers left tells server to delete vehicle. Server will check if there is a ped in the driver seat first.
                        -- If they are, the server will not delete the vehicle but send back a response to the client to add to stolenVehicles table instead.
                        if Config.isDebug then print('Removing DeadOfficerHeli ID = ' .. vehNetID) end
                        TriggerServerEvent('deleteSpawnedVehicle', vehNetID)
                        spawnedHeliUnits[vehNetID] = nil  
                    end
                    break
                end
            end

        end
    end


    -- Air Units --
    for pedNetID, deadPed in pairs(deadAirPeds) do

        deadPed.timer = deadPed.timer + 1

        if deadPed.timer >= (Config.deadAirPilotCleanupTimer / Config.scriptFrequencyModulus) then

            -- We should be able to tell the server to delete the NetID whether it exists locally for us or not and trust that it will be removed and remove it from the table now
            if Config.isDebug then print('Removing AirPilot ID = ' .. pedNetID) end
            TriggerServerEvent('deleteSpawnedPed', pedNetID)
            deadAirPeds[pedNetID] = nil

            -- Loop through all stored vehicles and set officers[pedNetID] = nil
            -- If our officer exists for that vehicle, they are removed. Otherwise does nothing. 
            for vehNetID, vehicleData in pairs(spawnedAirUnits) do
                if vehicleData.officers[pedNetID] then
                    vehicleData.officers[pedNetID] = nil

                    if not next(vehicleData.officers) then
                        -- If no officers left tells server to delete vehicle. Server will check if there is a ped in the driver seat first.
                        -- If they are, the server will not delete the vehicle but send back a response to the client to add to stolenVehicles table instead.
                        if Config.isDebug then print('Removing DeadOfficerHeli ID = ' .. vehNetID) end
                        TriggerServerEvent('deleteSpawnedVehicle', vehNetID)
                        spawnedAirUnits[vehNetID] = nil    
                    end
                    break
                end
            end

        end
    end


end




-- Function to handle the deletion of far peds after timer
local function handleFarPeds()

    -- Ground Units --
    for pedNetID, farPed in pairs(farOfficers) do

        if farPed.timer >= (Config.farOfficerCleanupTimer / Config.scriptFrequencyModulus) then

            -- We should be able to tell the server to delete the NetID whether it exists locally for us or not and trust that it will be removed and remove it from the table now
            if Config.isDebug then print('Remove FarOfficer ID = ' .. pedNetID) end
            TriggerServerEvent('deleteSpawnedPed', pedNetID)
            farOfficers[pedNetID] = nil

            -- Loop through all stored vehicles and set officers[pedNetID] = nil
            -- If our officer exists for that vehicle, they are removed. Otherwise does nothing. 
            for vehNetID, vehicleData in pairs(spawnedVehicles) do
                if vehicleData.officers[pedNetID] then
                    vehicleData.officers[pedNetID] = nil

                    if not next(vehicleData.officers) then
                        -- If no officers left tells server to delete vehicle. Server will check if there is a ped in the driver seat first.
                        -- If they are, the server will not delete the vehicle but send back a response to the client to add to stolenVehicles table instead.
                        if Config.isDebug then print('Remove FarOfficerVehicle ID = ' .. vehNetID) end
                        TriggerServerEvent('deleteSpawnedVehicle', vehNetID)
                        spawnedVehicles[vehNetID] = nil  
                    end
                    break
                end
            end

        end
    end

    -- Heli Units --
    for pedNetID, farPed in pairs(farHeliPeds) do

        if farPed.timer >= (Config.farHeliPilotCleanupTimer / Config.scriptFrequencyModulus) then

            -- We should be able to tell the server to delete the NetID whether it exists locally for us or not and trust that it will be removed and remove it from the table now
            if Config.isDebug then print('Remove FarHeliPilot ID = ' .. pedNetID) end
            TriggerServerEvent('deleteSpawnedPed', pedNetID)
            farHeliPeds[pedNetID] = nil

            -- Loop through all stored vehicles and set officers[pedNetID] = nil
            -- If our officer exists for that vehicle, they are removed. Otherwise does nothing. 
            for vehNetID, vehicleData in pairs(spawnedHeliUnits) do
                if vehicleData.officers[pedNetID] then
                    vehicleData.officers[pedNetID] = nil

                    if not next(vehicleData.officers) then
                        -- If no officers left tells server to delete vehicle. Server will check if there is a ped in the driver seat first.
                        -- If they are, the server will not delete the vehicle but send back a response to the client to add to stolenVehicles table instead.
                        if Config.isDebug then print('Remove FarOfficerHeli ID = ' .. vehNetID) end
                        TriggerServerEvent('deleteSpawnedVehicle', vehNetID)
                        spawnedHeliUnits[vehNetID] = nil 
                    end
                    break
                end
            end

        end
    end

    -- Air Units --
    for pedNetID, farPed in pairs(farAirPeds) do

        if farPed.timer >= (Config.farAirPilotCleanupTimer / Config.scriptFrequencyModulus) then

             -- We should be able to tell the server to delete the NetID whether it exists locally for us or not and trust that it will be removed and remove it from the table now
             if Config.isDebug then print('Remove FarAirPilot ID = ' .. pedNetID) end
            TriggerServerEvent('deleteSpawnedPed', pedNetID)
            farAirPeds[pedNetID] = nil
 
             -- Loop through all stored vehicles and set officers[pedNetID] = nil
             -- If our officer exists for that vehicle, they are removed. Otherwise does nothing. 
             for vehNetID, vehicleData in pairs(spawnedAirUnits) do
                 if vehicleData.officers[pedNetID] then
                     vehicleData.officers[pedNetID] = nil
 
                     if not next(vehicleData.officers) then
                         -- If no officers left tells server to delete vehicle. Server will check if there is a ped in the driver seat first.
                         -- If they are, the server will not delete the vehicle but send back a response to the client to add to stolenVehicles table instead.
                         if Config.isDebug then print('Remove FarOfficerAir ID = ' .. vehNetID) end
                        TriggerServerEvent('deleteSpawnedVehicle', vehNetID)
                        spawnedAirUnits[vehNetID] = nil
                     end
                     break
                 end
             end

        end
    end


end




-- This function handles re-tasking the police when you first lose your wanted level so they drive off and stop pursuing the player.
local function handleEndWantedTasks()


    for vehNetID, vehicleData in pairs(spawnedVehicles) do
        local vehicle = NetToVeh(vehNetID) -- vehicleData.vehicle -- NetToVeh(vehNetID)
        
        -- I've found that one call isn't enough, and it can take multiple NetToVeh calls before it is not nil or == 0 regardless of the time that has passed since spawn. 
        local waitCount = 0
        while (not vehicle or vehicle == 0) and waitCount < Config.controlWaitCount do
            vehicle = NetToVeh(vehNetID)
            Wait(Config.netWaitTime)
            waitCount = waitCount + 1
        end
        if (not vehicle or vehicle == 0) then
            if Config.isDebug then print('EndWantedUnit vehicle ID ' .. vehNetID .. ' NetToVeh still nil or 0, gave up ') end
        end
        --if Config.isDebug then print('CLIENT NetToVeh for netID ' ..vehNetID .. ' returned entityID ' .. vehicle)  end
        --if Config.isDebug then print('CLIENT VehToNet for entityID ' ..vehicle.. ' returned NetID = ' .. VehToNet(vehicle))  end

        for pedNetID, officerData in pairs(vehicleData.officers) do
            local officer = NetToPed(pedNetID) --officerData -- NetToPed(pedNetID)

            -- I've found that one call isn't enough, and it can take multiple NetToPed calls before it is not nil or == 0 regardless of the time that has passed since spawn. 
            local waitCount = 0
            while (not officer or officer == 0) and waitCount < Config.controlWaitCount do
                officer = NetToPed(pedNetID)
                Wait(Config.netWaitTime)
                waitCount = waitCount + 1
            end
            if not DoesEntityExist(officer) or officer == 0 then
                if Config.isDebug then print('EndWantedUnit ped ID ' .. pedNetID .. ' NetToPed still nil or 0, gave up ') end
            end
            --if Config.isDebug then print('CLIENT NetToPed for netID ' ..pedNetID .. ' returned entityID ' .. officer)  end
            --if Config.isDebug then print('CLIENT PedToNet for entityID ' ..officer.. ' returned NetID = ' .. PedToNet(officer))  end

            if DoesEntityExist(officer) then
                if Config.isDebug then print('Terminating tasks and setting cruise') end 

                
                if IsPedInVehicle(officer, vehicle, false) then
                    ClearPedTasks(officer)
                    TaskVehicleDriveWander(officer, vehicle, 30.0, 262571) 
                    SetSirenKeepOn(vehicle, false) 
                else
                    ClearPedTasksImmediately(officer)
                    if DoesEntityExist(vehicle) then
                        -- Try to get back into own vehicle, not sure if tasks will be executed in order or if they will fail to drive off after?
                        TaskEnterVehicle(officer, vehicle, 20000, -1, 1.5, 8, 0)
                        TaskVehicleDriveWander(officer, vehicle, 30.0, 262571) 
                    else
                        TaskWanderStandard(officer, 10.0, 10)
                    end    
                end
            end
        end
    end

    for vehNetID, vehicleData in pairs(spawnedHeliUnits) do
        local vehicle = NetToVeh(vehNetID)
        
        -- I've found that one call isn't enough, and it can take multiple NetToVeh calls before it is not nil or == 0 regardless of the time that has passed since spawn. 
        local waitCount = 0
        while (not vehicle or vehicle == 0) and waitCount < Config.controlWaitCount do
            vehicle = NetToVeh(vehNetID)
            Wait(Config.netWaitTime)
            waitCount = waitCount + 1
        end
        if (not vehicle or vehicle == 0) then
            if Config.isDebug then print('EndWantedHeli vehicle ID ' .. vehNetID .. ' NetToVeh still nil or 0, gave up ') end
        end
        --if Config.isDebug then print('CLIENT NetToVeh for netID ' ..vehNetID .. ' returned entityID ' .. vehicle)  end
        --if Config.isDebug then print('CLIENT VehToNet for entityID ' ..vehicle.. ' returned NetID = ' .. VehToNet(vehicle))  end


        for pedNetID, officerData in pairs(vehicleData.officers) do
            local officer = NetToPed(pedNetID)

            -- I've found that one call isn't enough, and it can take multiple NetToPed calls before it is not nil or == 0 regardless of the time that has passed since spawn. 
            local waitCount = 0
            while (not officer or officer == 0) and waitCount < Config.controlWaitCount do
                officer = NetToPed(pedNetID)
                Wait(Config.netWaitTime)
                waitCount = waitCount + 1
            end
            if not DoesEntityExist(officer) or officer == 0 then
                if Config.isDebug then print('EndWantedHeli ped ID ' .. pedNetID .. ' NetToPed still nil or 0, gave up ') end
            end
            --if Config.isDebug then print('CLIENT NetToPed for netID ' ..pedNetID .. ' returned entityID ' .. officer)  end
            --if Config.isDebug then print('CLIENT PedToNet for entityID ' ..officer.. ' returned NetID = ' .. PedToNet(officer))  end

            if DoesEntityExist(officer) then

                local driver = GetPedInVehicleSeat(vehicle, -1) 
                if driver == officer then
                    ClearPedTasks(officer)
                    -- Re-use this logic to get point near here to fly to
                    local flyPoint, spawnHeading = getRandomPointInRange(GetEntityCoords(officer), Config.minHeliSpawnDistance, Config.maxHeliSpawnDistance, Config.minHeliSpawnHeight, Config.maxHeliSpawnHeight) 
                    if flyPoint then
                        TaskVehicleDriveToCoord(officer, vehicle, flyPoint.x, flyPoint.y, flyPoint.z, 60.0, 1, GetEntityModel(vehicle), 16777248, 70.0, true)
                    end
                else
                    -- Prevent ped from leaving the vehicle
                    TaskSetBlockingOfNonTemporaryEvents(officer, true)
                    -- Clear specific combat-related tasks
                    ClearPedTasks(officer)
                    TaskSetBlockingOfNonTemporaryEvents(officer, false)
                end
            end
        end
    end

    for vehNetID, vehicleData in pairs(spawnedAirUnits) do
        local vehicle = NetToVeh(vehNetID)
        
        -- I've found that one call isn't enough, and it can take multiple NetToVeh calls before it is not nil or == 0 regardless of the time that has passed since spawn. 
        local waitCount = 0
        while (not vehicle or vehicle == 0) and waitCount < Config.controlWaitCount do
            vehicle = NetToVeh(vehNetID)
            Wait(Config.netWaitTime)
            waitCount = waitCount + 1
        end
        if (not vehicle or vehicle == 0) then
            if Config.isDebug then print('EndWantedAir vehicle ID ' .. vehNetID .. ' NetToVeh still nil or 0, gave up ') end
        end
        --if Config.isDebug then print('CLIENT NetToVeh for netID ' ..vehNetID .. ' returned entityID ' .. vehicle)  end
        --if Config.isDebug then print('CLIENT VehToNet for entityID ' ..vehicle.. ' returned NetID = ' .. VehToNet(vehicle))  end


        for pedNetID, officerData in pairs(vehicleData.officers) do
            local officer = NetToPed(pedNetID)

            -- I've found that one call isn't enough, and it can take multiple NetToPed calls before it is not nil or == 0 regardless of the time that has passed since spawn. 
            local waitCount = 0
            while (not officer or officer == 0) and waitCount < Config.controlWaitCount do
                officer = NetToPed(pedNetID)
                Wait(Config.netWaitTime)
                waitCount = waitCount + 1
            end
            if not DoesEntityExist(officer) or officer == 0 then
                if Config.isDebug then print('EndWantedAir ped ID ' .. pedNetID .. ' NetToPed still nil or 0, gave up ') end
            end
            --if Config.isDebug then print('CLIENT NetToPed for netID ' ..pedNetID .. ' returned entityID ' .. officer)  end
            --if Config.isDebug then print('CLIENT PedToNet for entityID ' ..officer.. ' returned NetID = ' .. PedToNet(officer))  end

            if DoesEntityExist(officer) then
                if Config.isDebug then print('Terminating tasks and setting cruise') end

                local driver = GetPedInVehicleSeat(vehicle, -1) 
                if driver == officer then
                    ClearPedTasks(officer)
                    -- Re-use this logic to get point near here to fly to
                    local flyPoint, spawnHeading = getRandomPointInRange(GetEntityCoords(officer), Config.minAirSpawnDistance, Config.maxAirSpawnDistance, Config.minAirSpawnHeight, Config.maxAirSpawnHeight) 
                    if flyPoint then
                        TaskVehicleDriveToCoord(officer, vehicle, flyPoint.x, flyPoint.y, flyPoint.z, 60.0, 1, GetEntityModel(vehicle), 16777248, 70.0, true)
                    end
                else
                    -- Prevent ped from leaving the vehicle
                    TaskSetBlockingOfNonTemporaryEvents(officer, true)
                    -- Clear specific combat-related tasks
                    ClearPedTasks(officer)
                    TaskSetBlockingOfNonTemporaryEvents(officer, false)
                end
                
            end
        end
    end

end




-- This function handles deleting the police units when you have lost your wanted level and the timer has expired. 
-- The above function + this function attempts to have the police drive off, then when far enough away delete them. 
local function handleEndWantedDelete()

    -- If wanted level is 0, remove all police units
    -- Remove Ground Units
    for vehNetID, vehicleData in pairs(spawnedVehicles) do

        -- We should be able to tell the server to delete the NetID whether it exists locally for us or not and trust that it will be removed and remove it from the table now
        for pedNetID, officerData in pairs(vehicleData.officers) do
            TriggerServerEvent('deleteSpawnedPed', pedNetID)
            spawnedVehicles[vehNetID].officers[pedNetID] = nil
            if Config.isDebug then print('Cleaned up police officer ') end
        end

        -- Only remove the vehicle if all officers were removed this cycle!
        if not next(vehicleData.officers) then
            -- If no officers left tells server to delete vehicle. Server will check if there is a ped in the driver seat first.
            -- If they are, the server will not delete the vehicle but send back a response to the client to add to stolenVehicles table instead.
            TriggerServerEvent('deleteSpawnedVehicle', vehNetID)
            if Config.isDebug then print('Cleaned up police vehicle ') end
            spawnedVehicles[vehNetID] = nil 
        end

    end


    -- Remove Helicopter Units
    for vehNetID, vehicleData in pairs(spawnedHeliUnits) do


        -- We should be able to tell the server to delete the NetID whether it exists locally for us or not and trust that it will be removed and remove it from the table now
        for pedNetID, officerData in pairs(vehicleData.officers) do
            TriggerServerEvent('deleteSpawnedPed', pedNetID)
            spawnedHeliUnits[vehNetID].officers[pedNetID] = nil
            if Config.isDebug then print('Cleaned up heli officer ') end
        end

        -- Only remove the vehicle if all officers were removed this cycle!
        if not next(vehicleData.officers) then
            -- If no officers left tells server to delete vehicle. Server will check if there is a ped in the driver seat first.
            -- If they are, the server will not delete the vehicle but send back a response to the client to add to stolenVehicles table instead.
            TriggerServerEvent('deleteSpawnedVehicle', vehNetID)
            if Config.isDebug then print('Cleaned up heli unit ') end
            spawnedHeliUnits[vehNetID] = nil
        end

    end

    -- Remove Air Units
    for vehNetID, vehicleData in pairs(spawnedAirUnits) do

         -- We should be able to tell the server to delete the NetID whether it exists locally for us or not and trust that it will be removed and remove it from the table now
         for pedNetID, officerData in pairs(vehicleData.officers) do
            TriggerServerEvent('deleteSpawnedPed', pedNetID)
            if Config.isDebug then print('Cleaned up air officer ') end
            spawnedAirUnits[vehNetID].officers[pedNetID] = nil
        end

        -- Only remove the vehicle if all officers were removed this cycle!
        if not next(vehicleData.officers) then
            -- If no officers left tells server to delete vehicle. Server will check if there is a ped in the driver seat first.
            -- If they are, the server will not delete the vehicle but send back a response to the client to add to stolenVehicles table instead.
            TriggerServerEvent('deleteSpawnedVehicle', vehNetID)
            if Config.isDebug then print('Cleaned up air unit ') end
            spawnedAirUnits[vehNetID] = nil
        end

    end

    if Config.isDebug then print('All Units Cleaned Up') end
end




-- ENABLE DISPATCH FEATURES --

-- Server will tell clients whether to enable/disable disaptch services.
-- This could be based on whether players with police jobs are online or not if configured.
local function UpdateDispatchServices()

    Citizen.CreateThread(function()

        if disableAIPolice == true then

            notifyPlayer('Fenix Police Response: Disabled')
            if Config.isDebug then print('Fenix Police Response: Disabled') end


            SetAudioFlag('PoliceScannerDisabled', true)
            SetCreateRandomCops(false)
            SetCreateRandomCopsNotOnScenarios(false)

            -- NOTE this can cause problems with some mods and will crash your game if set to false for some reason. Disabling a particular mod resolved it
            -- for me. Or you can leave it true if you use those mods.
            SetCreateRandomCopsOnScenarios(false) 
            
            DistantCopCarSirens(false)
        
            SetMaxWantedLevel(0) -- Disable wanted level

            -- This removes vehicles from generating at PDs when police are online. 
            if Config.RemoveVehicleGenerators == true then
                RemoveVehiclesFromGeneratorsInArea(335.2616 - 300.0, -1432.455 - 300.0, 46.51 - 300.0, 335.2616 + 300.0, -1432.455 + 300.0, 346.51)
                RemoveVehiclesFromGeneratorsInArea(441.8465 - 500.0, -987.99 - 500.0, 30.68 -500.0, 441.8465 + 500.0, -987.99 + 500.0, 30.68 + 500.0)
                RemoveVehiclesFromGeneratorsInArea(316.79 - 300.0, -592.36 - 300.0, 43.28 - 300.0, 316.79 + 300.0, -592.36 + 300.0, 43.28 + 300.0)
                RemoveVehiclesFromGeneratorsInArea(-2150.44 - 500.0, 3075.99 - 500.0, 32.8 - 500.0, -2150.44 + 500.0, 3075.99 + 500.0, 32.8 + 500.0)
                RemoveVehiclesFromGeneratorsInArea(-1108.35 - 300.0, 4920.64 - 300.0, 217.2 - 300.0, -1108.35 + 300.0, 4920.64 + 300.0, 217.2 + 300.0)
                RemoveVehiclesFromGeneratorsInArea(-458.24 - 300.0, 6019.81 - 300.0, 31.34 - 300.0, -458.24 + 300.0, 6019.81 + 300.0, 31.34 + 300.0)
                RemoveVehiclesFromGeneratorsInArea(1854.82 - 300.0, 3679.4 - 300.0, 33.82 - 300.0, 1854.82 + 300.0, 3679.4 + 300.0, 33.82 + 300.0)
                RemoveVehiclesFromGeneratorsInArea(-724.46 - 300.0, -1444.03 - 300.0, 5.0 - 300.0, -724.46 + 300.0, -1444.03 + 300.0, 5.0 + 300.0)
            end

        else

            notifyPlayer('Fenix Police Response: Enabled')
            if Config.isDebug then print('Fenix Police Response: Enabled') end

            SetAudioFlag('PoliceScannerDisabled', false)
            SetCreateRandomCops(true)
            SetCreateRandomCopsNotOnScenarios(true)
            SetCreateRandomCopsOnScenarios(true)
            DistantCopCarSirens(false) --I keep this off for personal preference, I found sometimes they got stuck on and it was annoying.
        
            SetMaxWantedLevel(5) -- Uses max 5 star wanted level
        end

        -- Always enable the dispatch services, as they are only meant for non-police things like Ambulance/Fire as this mod handles police separately. 
        for i = 1, 15 do
            local toggle = Config.AIResponse.dispatchServices[i]
            EnableDispatchService(i, toggle)
        end


        -- Always update evasion times for when this mod handles police.
        for i, evasionTime in ipairs(Config.evasionTimes) do
            SetWantedLevelHiddenEvasionTime(PlayerId(), i, evasionTime)
        end
    
    end)

end



-- COPS ONLINE CHECKING --

RegisterNetEvent('fenix-police:updateCopsOnline', function(polCount)
    if polCount >= Config.numberOfPoliceRequired and Config.onlyWhenPlayerPoliceOffline == true then
        if disableAIPolice == true then
            -- Already disabled no need to do the same thing again.
        else
            disableAIPolice = true
            UpdateDispatchServices()
        end
    elseif (Config.onlyWhenPlayerPoliceOffline == false) or (polCount < Config.numberOfPoliceRequired and Config.onlyWhenPlayerPoliceOffline == true)  then
        if disableAIPolice == false then
            -- Already enabled no need to do the same thing again.
        else
            disableAIPolice = false
            UpdateDispatchServices()
        end
    end
end)

-- Immediately initialize dispatch & request cops count once player is active
CreateThread(function()
    while not NetworkIsPlayerActive(PlayerId()) do
        Wait(500)
    end
    if disableAIPolice == nil then
        disableAIPolice = false
        UpdateDispatchServices()
    end
    TriggerServerEvent('fenix-police:server:requestCopsOnline')
end)

-- checks if a player is one of the police jobs configured and returns true if they are.
function isPlayerPoliceOfficer()
    local playerData = getPlayerDataSafe()
    if not playerData or not playerData.job then
        return false
    end

    local isPolice = false
    for _, job in ipairs(Config.PoliceJobsToCheck) do
        if playerData.job.name == job.jobName or (playerData.job.type == 'leo' and job.jobName == 'police') then
            if Config.PlayerPoliceOnlyOnDuty then
                isPolice = (playerData.job.onduty == true)
            else
                isPolice = true
            end
            break
        end
    end

    return isPolice
end


    

-- HELPER: Dispatch audio & notification on wanted level increase
local function notifyWantedEscalation(newLevel)
    if not Config.EnableDispatchAudio then return end
    PlaySoundFrontend(-1, 'CONFIRM_BEEP', 'HUD_MINI_GAME_SOUNDSET', true)
    if newLevel == 1 then
        notifyPlayer('Bộ đàm PD: Phát hiện đối tượng vi phạm, điều xe tuần tra!', 'primary')
    elseif newLevel == 2 then
        notifyPlayer('Bộ đàm PD: Nghi phạm bỏ trốn, điều trực thăng hỗ trợ!', 'primary')
    elseif newLevel == 3 then
        notifyPlayer('Bộ đàm PD: Kích hoạt chốt chặn & rải đinh!', 'error')
    elseif newLevel >= 4 then
        notifyPlayer('Bộ đàm PD: Huy động SWAT & FBI truy bắt khẩn cấp!', 'error')
    end
end

-- HELPER: Cleanup roadblocks & spike strips
local function cleanupAllRoadblocks()
    for _, rb in ipairs(spawnedRoadblocks) do
        if rb.stinger and DoesEntityExist(rb.stinger) then DeleteEntity(rb.stinger) end
        for _, off in ipairs(rb.officers or {}) do
            if DoesEntityExist(off) then DeleteEntity(off) end
        end
        if rb.vehicle and DoesEntityExist(rb.vehicle) then DeleteEntity(rb.vehicle) end
    end
    spawnedRoadblocks = {}
end

-- HELPER: Try spawning a roadblock ahead of a fleeing vehicle
local function trySpawnRoadblock(playerPed, wantedLevel)
    if not Config.EnableRoadblocks or wantedLevel < (Config.RoadblockMinWanted or 3) then return end
    if #spawnedRoadblocks >= 2 then return end
    local now = GetGameTimer()
    if now - lastRoadblockTime < (Config.RoadblockCooldown or 45000) then return end

    local playerVeh = GetVehiclePedIsIn(playerPed, false)
    if playerVeh == 0 or GetEntitySpeed(playerVeh) < 12.0 then return end

    local pCoords = GetEntityCoords(playerPed)
    local fwd = GetEntityForwardVector(playerVeh)
    local targetPos = vector3(pCoords.x + fwd.x * 140.0, pCoords.y + fwd.y * 140.0, pCoords.z)
    local found, roadPos, roadHeading = GetClosestVehicleNodeWithHeading(targetPos.x, targetPos.y, targetPos.z, 0, 3.0, 0)
    if not found then return end

    lastRoadblockTime = now
    CreateThread(function()
        local vehModel = wantedLevel >= 4 and `riot` or `police3`
        if not loadModel(vehModel) then return end

        local rbVeh = CreateVehicle(vehModel, roadPos.x, roadPos.y, roadPos.z, roadHeading + 90.0, true, true)
        SetModelAsNoLongerNeeded(vehModel)
        if not DoesEntityExist(rbVeh) then return end

        SetEntityAsMissionEntity(rbVeh, true, true)
        SetVehicleOnGroundProperly(rbVeh)
        SetVehicleSiren(rbVeh, true)
        SetSirenKeepOn(rbVeh, true)

        local rbOfficers = {}
        local pedModel = wantedLevel >= 4 and `S_M_Y_Swat_01` or `s_m_y_cop_01`
        if loadModel(pedModel) then
            for idx = -1, 0 do
                local offX = roadPos.x + (idx == -1 and -2.5 or 2.5)
                local off = CreatePed(6, pedModel, offX, roadPos.y - 2.0, roadPos.z, roadHeading + 180.0, true, true)
                if DoesEntityExist(off) then
                    SetEntityAsMissionEntity(off, true, true)
                    SetPedAsCop(off, true)
                    SetPedRelationshipGroupHash(off, `COP`)
                    SetPedCombatAttributes(off, 5, true)
                    SetPedCombatAttributes(off, 46, true)
                    GiveWeaponToPed(off, `weapon_carbinerifle`, 999, false, true)
                    SetPedAccuracy(off, math.random(Config.officerAccuracyMin or 15, Config.officerAccuracyMax or 35))
                    TaskCombatPed(off, playerPed, 0, 16)
                    table.insert(rbOfficers, off)
                end
            end
            SetModelAsNoLongerNeeded(pedModel)
        end

        local stinger = nil
        if Config.EnableSpikeStrips then
            local stingerHash = `p_ld_stinger_s`
            if loadModel(stingerHash) then
                local rad = math.rad(roadHeading)
                local rightX = math.cos(rad)
                local rightY = math.sin(rad)
                stinger = CreateObject(stingerHash, roadPos.x + rightX * 4.5, roadPos.y + rightY * 4.5, roadPos.z, true, true, false)
                if DoesEntityExist(stinger) then
                    SetEntityHeading(stinger, roadHeading + 90.0)
                    PlaceObjectOnGroundProperly(stinger)
                end
                SetModelAsNoLongerNeeded(stingerHash)
            end
        end

        table.insert(spawnedRoadblocks, { vehicle = rbVeh, officers = rbOfficers, stinger = stinger, coords = roadPos })
    end)
end

-- Fast thread for spike strips & surrender check
CreateThread(function()
    while true do
        if #spawnedRoadblocks > 0 then
            local playerPed = PlayerPedId()
            local pCoords = GetEntityCoords(playerPed)
            local playerVeh = GetVehiclePedIsIn(playerPed, false)

            for i = #spawnedRoadblocks, 1, -1 do
                local rb = spawnedRoadblocks[i]
                if rb.stinger and DoesEntityExist(rb.stinger) and playerVeh ~= 0 then
                    local sCoords = GetEntityCoords(rb.stinger)
                    if #(pCoords - sCoords) < 4.2 then
                        for wheel = 0, 5 do
                            SetVehicleTyreBurst(playerVeh, wheel, true, 1000.0)
                        end
                        PlaySoundFromEntity(-1, 'Tyre_Burst', playerVeh, 'DLC_HEIST_HACKING_SNAKE_SOUNDS', false, 0)
                        DeleteEntity(rb.stinger)
                        rb.stinger = nil
                        notifyPlayer('Xe của bạn đã cán phải dải đinh cảnh sát!', 'error')
                    end
                elseif #(pCoords - rb.coords) > 400.0 then
                    if rb.stinger and DoesEntityExist(rb.stinger) then DeleteEntity(rb.stinger) end
                    for _, off in ipairs(rb.officers or {}) do
                        if DoesEntityExist(off) then DeleteEntity(off) end
                    end
                    if rb.vehicle and DoesEntityExist(rb.vehicle) then DeleteEntity(rb.vehicle) end
                    table.remove(spawnedRoadblocks, i)
                end
            end
            Wait(100)
        else
            Wait(500)
        end
    end
end)

-- Helper to check if player is playing a hands-up animation
local function isPlayerHandsUp(ped)
    return IsEntityPlayingAnim(ped, 'missminuteman_1ig_2', 'handsup_base', 3)
        or IsEntityPlayingAnim(ped, 'missminuteman_1ig_2', 'handsup_enter', 3)
        or IsEntityPlayingAnim(ped, 'random@mugging3', 'handsup_standing_base', 3)
        or IsEntityPlayingAnim(ped, 'random@arrests@busted', 'idle_a', 3)
end

-- Helper to force all spawned PD officers (ground, heli, roadblock) to stop shooting / resume combat
local function setAllOfficersSurrenderState(surrender, playerPed)
    SetPoliceIgnorePlayer(PlayerId(), surrender)

    for _, vehicleData in pairs(spawnedVehicles) do
        for pedNetID, officer in pairs(vehicleData.officers) do
            if DoesEntityExist(officer) and not IsPedDeadOrDying(officer, true) then
                SetBlockingOfNonTemporaryEvents(officer, surrender)
                SetPedCombatAttributes(officer, 5, not surrender)
                if surrender then
                    ClearPedTasks(officer)
                    if not IsPedInAnyVehicle(officer, false) then
                        TaskGoToEntity(officer, playerPed, -1, 2.0, 1.5, 1073741824, 0)
                    else
                        TaskLeaveVehicle(officer, GetVehiclePedIsIn(officer, false), 256)
                    end
                    vehicleData.officerTasks[pedNetID] = 'SurrenderApproach'
                else
                    vehicleData.officerTasks[pedNetID] = 'None'
                end
            end
        end
    end

    for _, vehicleData in pairs(spawnedHeliUnits) do
        for pedNetID, officer in pairs(vehicleData.officers) do
            if DoesEntityExist(officer) and not IsPedDeadOrDying(officer, true) then
                SetBlockingOfNonTemporaryEvents(officer, surrender)
                SetPedCombatAttributes(officer, 5, not surrender)
                if surrender then
                    ClearPedTasks(officer)
                    vehicleData.officerTasks[pedNetID] = 'SurrenderHold'
                else
                    vehicleData.officerTasks[pedNetID] = 'None'
                end
            end
        end
    end

    for _, rb in ipairs(spawnedRoadblocks) do
        for _, off in ipairs(rb.officers or {}) do
            if DoesEntityExist(off) and not IsPedDeadOrDying(off, true) then
                SetBlockingOfNonTemporaryEvents(off, surrender)
                SetPedCombatAttributes(off, 5, not surrender)
                if surrender then
                    ClearPedTasks(off)
                    TaskGoToEntity(off, playerPed, -1, 2.0, 1.5, 1073741824, 0)
                else
                    TaskCombatPed(off, playerPed, 0, 16)
                end
            end
        end
    end

    for _, dog in ipairs(spawnedK9Units) do
        if DoesEntityExist(dog) and not IsPedDeadOrDying(dog, true) then
            SetBlockingOfNonTemporaryEvents(dog, surrender)
            SetPedCombatAttributes(dog, 5, not surrender)
            if surrender then
                ClearPedTasks(dog)
            else
                TaskCombatPed(dog, playerPed, 0, 16)
            end
        end
    end
end

-- HELPER: Coast Guard Police Boats (predator) when player is in water or in a boat
local function cleanupAllBoats()
    for _, b in ipairs(spawnedBoatUnits) do
        for _, off in ipairs(b.officers or {}) do
            if DoesEntityExist(off) then DeleteEntity(off) end
        end
        if b.vehicle and DoesEntityExist(b.vehicle) then DeleteEntity(b.vehicle) end
    end
    spawnedBoatUnits = {}
end

local function handlePoliceBoats(playerPed, wantedLevel)
    if not Config.EnablePoliceBoats then return end
    local pCoords = GetEntityCoords(playerPed)

    -- Cleanup dead/far boats
    for i = #spawnedBoatUnits, 1, -1 do
        local b = spawnedBoatUnits[i]
        if not DoesEntityExist(b.vehicle) or #(pCoords - GetEntityCoords(b.vehicle)) > 600.0 then
            for _, off in ipairs(b.officers or {}) do
                if DoesEntityExist(off) then DeleteEntity(off) end
            end
            if DoesEntityExist(b.vehicle) then DeleteEntity(b.vehicle) end
            table.remove(spawnedBoatUnits, i)
        end
    end

    local inWaterOrBoat = IsEntityInWater(playerPed) or IsPedInAnyBoat(playerPed)
    if not inWaterOrBoat then return end

    local maxBoats = (Config.maxBoatUnitsPerLevel and Config.maxBoatUnitsPerLevel[wantedLevel]) or 0
    if #spawnedBoatUnits >= maxBoats then return end

    local now = GetGameTimer()
    if now - lastBoatSpawnTime < 8000 then return end
    lastBoatSpawnTime = now

    CreateThread(function()
        local angle = math.random() * math.pi * 2
        local dist = math.random(120, 200)
        local spawnX = pCoords.x + math.cos(angle) * dist
        local spawnY = pCoords.y + math.sin(angle) * dist
        local hasWater, waterZ = GetWaterHeight(spawnX, spawnY, pCoords.z + 10.0)
        if not hasWater then return end

        local boatModel = `predator`
        if not loadModel(boatModel) then return end

        local boat = CreateVehicle(boatModel, spawnX, spawnY, waterZ + 0.5, 0.0, true, true)
        SetModelAsNoLongerNeeded(boatModel)
        if not DoesEntityExist(boat) then return end

        SetEntityAsMissionEntity(boat, true, true)
        SetBoatAnchor(boat, false)
        SetVehicleSiren(boat, true)
        SetSirenKeepOn(boat, true)

        local officers = {}
        local pedModel = `s_m_y_cop_01`
        if loadModel(pedModel) then
            for seat = -1, 0 do
                local off = CreatePedInsideVehicle(boat, 6, pedModel, seat, true, true)
                if DoesEntityExist(off) then
                    SetEntityAsMissionEntity(off, true, true)
                    SetPedAsCop(off, true)
                    SetPedRelationshipGroupHash(off, `COP`)
                    SetPedCombatAttributes(off, 2, true)
                    SetPedCombatAttributes(off, 5, true)
                    SetPedCombatAttributes(off, 46, true)
                    GiveWeaponToPed(off, `weapon_carbinerifle`, 999, false, true)
                    SetPedAccuracy(off, math.random(Config.officerAccuracyMin or 15, Config.officerAccuracyMax or 35))
                    if seat == -1 then
                        TaskVehicleChase(off, playerPed)
                    else
                        TaskCombatPed(off, playerPed, 0, 16)
                    end
                    table.insert(officers, off)
                end
            end
            SetModelAsNoLongerNeeded(pedModel)
        end

        if #officers > 0 then
            table.insert(spawnedBoatUnits, { vehicle = boat, officers = officers })
        else
            DeleteEntity(boat)
        end
    end)
end

-- HELPER: K9 Police Dogs when player is on foot at >= K9MinWanted
local function cleanupAllK9()
    for _, dog in ipairs(spawnedK9Units) do
        if DoesEntityExist(dog) then DeleteEntity(dog) end
    end
    spawnedK9Units = {}
end

local function handleK9Units(playerPed, wantedLevel)
    if not Config.EnableK9Units then return end
    local pCoords = GetEntityCoords(playerPed)

    for i = #spawnedK9Units, 1, -1 do
        local dog = spawnedK9Units[i]
        if not DoesEntityExist(dog) or IsPedDeadOrDying(dog, true) or #(pCoords - GetEntityCoords(dog)) > 250.0 then
            if DoesEntityExist(dog) then DeleteEntity(dog) end
            table.remove(spawnedK9Units, i)
        end
    end

    if wantedLevel < (Config.K9MinWanted or 3) or IsPedInAnyVehicle(playerPed, false) then return end
    if #spawnedK9Units >= (Config.maxK9Units or 2) then return end

    local now = GetGameTimer()
    if now - lastK9SpawnTime < 15000 then return end
    if math.random() > (Config.K9SpawnChance or 0.5) then
        lastK9SpawnTime = now
        return
    end

    -- Spawn near an existing ground PD vehicle
    local spawnOrigin = nil
    for _, vData in pairs(spawnedVehicles) do
        if DoesEntityExist(vData.vehicle) then
            local d = #(pCoords - GetEntityCoords(vData.vehicle))
            if d > 15.0 and d < 120.0 then
                spawnOrigin = GetEntityCoords(vData.vehicle)
                break
            end
        end
    end
    if not spawnOrigin then return end

    lastK9SpawnTime = now
    CreateThread(function()
        local dogModel = `a_c_shepherd`
        if not loadModel(dogModel) then return end

        local dog = CreatePed(28, dogModel, spawnOrigin.x + 2.0, spawnOrigin.y + 2.0, spawnOrigin.z, 0.0, true, true)
        SetModelAsNoLongerNeeded(dogModel)
        if not DoesEntityExist(dog) then return end

        SetEntityAsMissionEntity(dog, true, true)
        SetPedRelationshipGroupHash(dog, `COP`)
        SetPedCombatAttributes(dog, 5, true)
        SetPedCombatAttributes(dog, 46, true)
        SetPedFleeAttributes(dog, 0, false)
        TaskCombatPed(dog, playerPed, 0, 16)
        table.insert(spawnedK9Units, dog)
        notifyPlayer('Cảnh sát đã thả chó nghiệp vụ K9 truy đuổi!', 'error')
    end)
end

-- HELPER: Ambient street patrols when not wanted
local function cleanupAllAmbientPatrols()
    for _, p in ipairs(ambientPatrols) do
        for _, off in ipairs(p.officers or {}) do
            if DoesEntityExist(off) then DeleteEntity(off) end
        end
        if p.vehicle and DoesEntityExist(p.vehicle) then DeleteEntity(p.vehicle) end
    end
    ambientPatrols = {}
end

local function handleAmbientPatrols(playerPed)
    if not Config.EnableAmbientPatrols or disableAIPolice == true then
        if #ambientPatrols > 0 then cleanupAllAmbientPatrols() end
        return
    end

    local pCoords = GetEntityCoords(playerPed)
    local isCriminalAction = IsPedShooting(playerPed) or IsPedJacking(playerPed)

    for i = #ambientPatrols, 1, -1 do
        local p = ambientPatrols[i]
        if not DoesEntityExist(p.vehicle) or #(pCoords - GetEntityCoords(p.vehicle)) > 350.0 then
            for _, off in ipairs(p.officers or {}) do
                if DoesEntityExist(off) then DeleteEntity(off) end
            end
            if DoesEntityExist(p.vehicle) then DeleteEntity(p.vehicle) end
            table.remove(ambientPatrols, i)
        elseif isCriminalAction then
            local driver = p.officers[1]
            if driver and DoesEntityExist(driver) and not IsPedDeadOrDying(driver, true) then
                if #(pCoords - GetEntityCoords(driver)) <= 65.0 and HasEntityClearLosToEntity(driver, playerPed, 17) then
                    notifyPlayer('Xe tuần tra đã phát hiện bạn phạm tội!', 'error')
                    SetWantedLevel(1)
                    cleanupAllAmbientPatrols()
                    return
                end
            end
        end
    end

    if #ambientPatrols >= (Config.maxAmbientPatrols or 1) then return end
    local now = GetGameTimer()
    if now - lastAmbientSpawnTime < 15000 then return end
    lastAmbientSpawnTime = now

    local spawnPoint, spawnHeading = getSafeSpawnPoint(pCoords, 130.0, 220.0)
    if not spawnPoint then return end

    CreateThread(function()
        local vehModels = { `police`, `police2`, `police3` }
        local vehModel = vehModels[math.random(1, #vehModels)]
        if not loadModel(vehModel) then return end

        local veh = CreateVehicle(vehModel, spawnPoint.x, spawnPoint.y, spawnPoint.z, spawnHeading, true, true)
        SetModelAsNoLongerNeeded(vehModel)
        if not DoesEntityExist(veh) then return end

        SetEntityAsMissionEntity(veh, true, true)
        SetVehicleOnGroundProperly(veh)

        local officers = {}
        local pedModel = `s_m_y_cop_01`
        if loadModel(pedModel) then
            for seat = -1, 0 do
                local off = CreatePedInsideVehicle(veh, 6, pedModel, seat, true, true)
                if DoesEntityExist(off) then
                    SetEntityAsMissionEntity(off, true, true)
                    SetPedAsCop(off, true)
                    SetPedRelationshipGroupHash(off, `COP`)
                    GiveWeaponToPed(off, `weapon_pistol`, 999, false, false)
                    if seat == -1 then
                        TaskVehicleDriveWander(off, veh, 18.0, 786603)
                    end
                    table.insert(officers, off)
                end
            end
            SetModelAsNoLongerNeeded(pedModel)
        end

        if #officers > 0 then
            table.insert(ambientPatrols, { vehicle = veh, officers = officers })
        else
            DeleteEntity(veh)
        end
    end)
end

RegisterNetEvent('fenix-police:client:bailSuccess', function()
    isInCustomJail = false
end)

RegisterNetEvent('fenix-police:client:bribeResult', function(success)
    if success then
        ClearPlayerWantedLevel(PlayerId())
        notifyPlayer('Bạn đã hối lộ cảnh sát thành công! Truy nã đã được xóa.', 'success')
    else
        SetWantedLevel(2)
        notifyPlayer('Cảnh sát từ chối nhận hối lộ và gọi tăng viện!', 'error')
    end
end)

-- Custom seconds-based jail handler (supports Bail & Jailbreak)
RegisterNetEvent('fenix-police:client:sendToJailSeconds', function(seconds)
    local jailTime = tonumber(seconds) or 30
    if jailTime <= 0 then return end

    local prison = Config.PrisonCoords or vector4(1690.5, 2591.3, 45.9, 180.0)
    local release = Config.PrisonReleaseCoords or vector4(1846.4, 2585.9, 45.7, 270.0)

    isInCustomJail = true
    jailbreakTriggered = false

    CreateThread(function()
        local playerPed = PlayerPedId()
        -- Clean up all lingering pursuit units & ignore player while in prison
        handleEndWantedDelete()
        cleanupAllRoadblocks()
        cleanupAllBoats()
        cleanupAllK9()
        SetPoliceIgnorePlayer(PlayerId(), true)

        DoScreenFadeOut(500)
        Wait(600)
        SetEntityCoords(playerPed, prison.x, prison.y, prison.z, false, false, false, true)
        SetEntityHeading(playerPed, prison.w)
        DoScreenFadeIn(500)

        local endTime = GetGameTimer() + (jailTime * 1000)
        local lastBailPress = 0
        while isInCustomJail and GetGameTimer() < endTime do
            Wait(0)
            playerPed = PlayerPedId()
            local pCoords = GetEntityCoords(playerPed)
            local remaining = math.ceil((endTime - GetGameTimer()) / 1000)

            SetPoliceIgnorePlayer(PlayerId(), true)
            DisableControlAction(0, 24, true) -- Attack
            DisableControlAction(0, 25, true) -- Aim

            -- Keep player inside prison yard
            if #(pCoords - vector3(prison.x, prison.y, prison.z)) > 65.0 then
                SetEntityCoords(playerPed, prison.x, prison.y, prison.z, false, false, false, true)
            end

            local hudText = 'Thoi gian o tu con lai: ~r~' .. remaining .. ' giay'
            if Config.EnableBail then
                hudText = hudText .. ' ~w~| ~g~[E] Bao lanh ($' .. (Config.BailAmount or 150000) .. ')'
                if IsControlJustPressed(0, 38) and (GetGameTimer() - lastBailPress > 2000) then
                    lastBailPress = GetGameTimer()
                    TriggerServerEvent('fenix-police:server:payBail')
                end
            end

            -- Check if an ally player is near the prison release gate for a jailbreak
            if Config.EnableJailbreak then
                local allyNearGate = false
                for _, pid in ipairs(GetActivePlayers()) do
                    if pid ~= PlayerId() then
                        local allyCoords = GetEntityCoords(GetPlayerPed(pid))
                        if #(allyCoords - vector3(release.x, release.y, release.z)) <= 20.0 then
                            allyNearGate = true
                            break
                        end
                    end
                end
                if allyNearGate then
                    hudText = hudText .. ' ~w~| ~y~[G] Vuot nguc (4 sao)'
                    if IsControlJustPressed(0, 47) then
                        jailbreakTriggered = true
                        isInCustomJail = false
                    end
                end
            end

            SetTextFont(4)
            SetTextScale(0.45, 0.45)
            SetTextColour(255, 255, 255, 255)
            SetTextOutline()
            SetTextCentre(true)
            BeginTextCommandDisplayText('STRING')
            AddTextComponentSubstringPlayerName(hudText)
            EndTextCommandDisplayText(0.5, 0.88)
        end

        isInCustomJail = false
        SetPoliceIgnorePlayer(PlayerId(), false)
        DoScreenFadeOut(500)
        Wait(600)
        SetEntityCoords(PlayerPedId(), release.x, release.y, release.z, false, false, false, true)
        SetEntityHeading(PlayerPedId(), release.w)
        DoScreenFadeIn(500)

        if jailbreakTriggered then
            SetWantedLevel(Config.JailbreakWantedLevel or 4)
            notifyPlayer('Bạn đã vượt ngục thành công! Cảnh sát đang truy nã gắt gao!', 'error')
        else
            notifyPlayer('Bạn đã mãn hạn tù!', 'success')
        end
    end)
end)

-- Fallback key (X) to raise/lower hands if no other hands-up script is handling it
if Config.EnableSurrender then
    CreateThread(function()
        local selfHandsUp = false
        while true do
            local playerPed = PlayerPedId()
            if GetPlayerWantedLevel(PlayerId()) > 0 and not IsPedInAnyVehicle(playerPed, false) then
                if not isSurrendering and isPlayerHandsUp(playerPed) and not IsPedArmed(playerPed, 4) then
                    isSurrendering = true
                    setAllOfficersSurrenderState(true, playerPed)
                    notifyPlayer('Bạn đang giơ tay đầu hàng! Cảnh sát đã ngừng bắn...', 'primary')
                elseif isSurrendering and (not isPlayerHandsUp(playerPed) or IsPedArmed(playerPed, 4)) then
                    isSurrendering = false
                    setAllOfficersSurrenderState(false, playerPed)
                    notifyPlayer('Đã hủy đầu hàng!', 'error')
                end

                if IsControlJustPressed(0, Config.SurrenderKey or 73) then
                    Wait(100) -- Let external hands-up scripts (e.g. qb-smallresources) run first if present
                    if selfHandsUp then
                        selfHandsUp = false
                        ClearPedTasks(playerPed)
                    elseif not isPlayerHandsUp(playerPed) and not IsPedArmed(playerPed, 4) then
                        RequestAnimDict('missminuteman_1ig_2')
                        local t = 0
                        while not HasAnimDictLoaded('missminuteman_1ig_2') and t < 50 do
                            Wait(20)
                            t = t + 1
                        end
                        if HasAnimDictLoaded('missminuteman_1ig_2') then
                            TaskPlayAnim(playerPed, 'missminuteman_1ig_2', 'handsup_base', 8.0, -8.0, -1, 49, 0, false, false, false)
                            selfHandsUp = true
                        end
                    end
                elseif Config.EnableBribe and IsControlJustPressed(0, Config.BribeKey or 47) then
                    local wl = GetPlayerWantedLevel(PlayerId())
                    local now = GetGameTimer()
                    if wl >= 1 and wl <= (Config.BribeMaxWanted or 2) and copsKilledDuringChase == 0 and not isSurrendering and (now - lastBribeAttemptTime > 5000) then
                        if isAnyOfficerNearPlayer(GetEntityCoords(playerPed), 10.0) then
                            lastBribeAttemptTime = now
                            TriggerServerEvent('fenix-police:server:attemptBribe')
                        end
                    end
                end
                Wait(0)
            else
                if selfHandsUp then
                    selfHandsUp = false
                end
                Wait(500)
            end
        end
    end)
end

-- MAIN THREAD --
-- Monitor the player's wanted level and maintain police units
Citizen.CreateThread(function()
    local wantedTimer = 0
    local arrestProcessed = false
    local lastWantedLevel = 0
    local lastVehiclePlate = nil
    local lastVehicleColors = nil
    local boloCheckCounter = 0

    -- Create a thread that continuously loops
    while true do

        Citizen.Wait(Config.scriptFrequency)
        if disableAIPolice ~= true and GetMaxWantedLevel() == 0 then
            SetMaxWantedLevel(5)
        end
        local playerPed = PlayerPedId()
        local wantedLevel = GetPlayerWantedLevel(PlayerId())

        handleStolenVehicles(playerPed)

        if wantedLevel > 0 then
            if wantedLevel > lastWantedLevel then
                notifyWantedEscalation(wantedLevel)
            end
            lastWantedLevel = wantedLevel

            local curVeh = GetVehiclePedIsIn(playerPed, false)
            if curVeh ~= 0 then
                lastVehiclePlate = GetVehicleNumberPlateText(curVeh)
                local pCol, sCol = GetVehicleColours(curVeh)
                lastVehicleColors = { pCol, sCol }
            end

            -- If police are protected we should check if player is a cop and prevent being wanted
            if Config.PoliceWantedProtection then
                local playerIsOfficer = isPlayerPoliceOfficer()
                if playerIsOfficer == true then
                    wantedLevel = 0
                    ClearPlayerWantedLevel(PlayerId())
                end
            end

            if isPlayerDeadOrDowned() then
                if isSurrendering then
                    isSurrendering = false
                    setAllOfficersSurrenderState(false, playerPed)
                end

                if Config.ArrestOnDowned and not arrestProcessed then
                    local pCoords = GetEntityCoords(playerPed)
                    if isAnyOfficerNearPlayer(pCoords, 80.0) then
                        arrestProcessed = true
                        TriggerServerEvent('fenix-police:server:arrestDownedPlayer')
                    end
                end

                local vehicle = GetVehiclePedIsIn(playerPed, false)

                if vehicle and vehicle ~= 0 then 
                    local seats = GetVehicleModelNumberOfSeats(GetEntityModel(vehicle))
                    local otherPeds = false

                    for seat = -1, seats - 2 do
                        local pedInSeat = GetPedInVehicleSeat(vehicle, seat)
                        if pedInSeat ~= 0 and pedInSeat ~= playerPed then
                            otherPeds = true
                            break
                        end
                    end

                    if otherPeds then
                        -- If there are other players in the vehicle we don't want to clear wanted level or it will affect all players in the vehicle!
                    else
                        ClearPlayerWantedLevel(PlayerId())
                    end
                else
                    ClearPlayerWantedLevel(PlayerId())
                end
                
                
            elseif Config.EnableSurrender and not IsPedInAnyVehicle(playerPed, false) and isPlayerHandsUp(playerPed) then
                if IsPedArmed(playerPed, 4) then
                    if isSurrendering then
                        isSurrendering = false
                        setAllOfficersSurrenderState(false, playerPed)
                        notifyPlayer('Đã hủy đầu hàng!', 'error')
                    end
                else
                    if not isSurrendering then
                        isSurrendering = true
                        setAllOfficersSurrenderState(true, playerPed)
                        notifyPlayer('Bạn đang giơ tay đầu hàng! Đứng yên để cảnh sát tiếp cận...', 'primary')
                    else
                        -- Keep native cop AI ignoring player while surrendering
                        SetPoliceIgnorePlayer(PlayerId(), true)
                    end

                    local pCoords = GetEntityCoords(playerPed)
                    local caught = false
                    for vehNetID, vehicleData in pairs(spawnedVehicles) do
                        for pedNetID, officer in pairs(vehicleData.officers) do
                            if DoesEntityExist(officer) and not IsPedDeadOrDying(officer, true) then
                                local dist = #(pCoords - GetEntityCoords(officer))
                                if dist <= 3.0 then
                                    caught = true
                                    break
                                elseif not IsPedInAnyVehicle(officer, false) and vehicleData.officerTasks[pedNetID] ~= 'SurrenderApproach' then
                                    ClearPedTasks(officer)
                                    TaskGoToEntity(officer, playerPed, -1, 2.0, 1.5, 1073741824, 0)
                                    vehicleData.officerTasks[pedNetID] = 'SurrenderApproach'
                                end
                            end
                        end
                        if caught then break end
                    end

                    if not caught then
                        for _, rb in ipairs(spawnedRoadblocks) do
                            for _, off in ipairs(rb.officers or {}) do
                                if DoesEntityExist(off) and not IsPedDeadOrDying(off, true) then
                                    if #(pCoords - GetEntityCoords(off)) <= 3.0 then
                                        caught = true
                                        break
                                    end
                                end
                            end
                            if caught then break end
                        end
                    end

                    if caught then
                        local arrestWantedLevel = wantedLevel
                        isSurrendering = false
                        arrestProcessed = true
                        setAllOfficersSurrenderState(false, playerPed)

                        -- Handcuff animation & brief freeze before sending to jail
                        RequestAnimDict('mp_arresting')
                        local t = 0
                        while not HasAnimDictLoaded('mp_arresting') and t < 50 do
                            Wait(20)
                            t = t + 1
                        end
                        FreezeEntityPosition(playerPed, true)
                        if HasAnimDictLoaded('mp_arresting') then
                            TaskPlayAnim(playerPed, 'mp_arresting', 'idle', 8.0, -8.0, 2000, 49, 0, false, false, false)
                        end
                        notifyPlayer('Cảnh sát đã còng tay bạn và đang áp giải vào tù...', 'error')
                        Wait(2000)
                        FreezeEntityPosition(playerPed, false)

                        ClearPedTasks(playerPed)
                        ClearPlayerWantedLevel(PlayerId())
                        TriggerServerEvent('fenix-police:server:surrenderArrest', arrestWantedLevel)
                    end
                end
            else
                if isSurrendering then
                    isSurrendering = false
                    setAllOfficersSurrenderState(false, playerPed)
                    notifyPlayer('Đã hủy đầu hàng!', 'error')
                end

                wantedTimer = 0
                if #ambientPatrols > 0 then cleanupAllAmbientPatrols() end
                maintainPoliceUnits(wantedLevel) -- Checks if we need to spawn more units, or remove excess units.
                trySpawnRoadblock(playerPed, wantedLevel)
                handlePoliceBoats(playerPed, wantedLevel)
                handleK9Units(playerPed, wantedLevel)
                updateSharedTargetCoordination(playerPed, wantedLevel)
                checkDeadPeds() -- Check for dead peds
                handleDeadPeds() -- Handle the deletion of dead peds.
                handleFarPeds() -- Handle the deletion of far peds. 

                for vehNetID, vehicleData in pairs(spawnedVehicles) do
                    handleChaseBehavior(vehicleData, playerPed, vehNetID, wantedLevel) -- Handles starting foot pursuits, or getting back into vehicles
                end

                for vehNetID, vehicleData in pairs(spawnedHeliUnits) do
                    handleHeliChaseBehavior(vehicleData, playerPed, vehNetID) -- Handles starting foot pursuits, or getting back into vehicles
                end

                for vehNetID, vehicleData in pairs(spawnedAirUnits) do
                    handleAirChaseBehavior(vehicleData, playerPed, vehNetID) -- Handles starting foot pursuits, or getting back into vehicles
                end

                -- Keep wanted search centre updated while a PD car or heli is actively tracking nearby
                local pCoords = GetEntityCoords(playerPed)
                local tracked = false
                local groundRad = Config.groundTrackingRadius or 120.0
                local heliRad = Config.heliTrackingRadius or 250.0

                for _, vehicleData in pairs(spawnedVehicles) do
                    if DoesEntityExist(vehicleData.vehicle) and #(pCoords - GetEntityCoords(vehicleData.vehicle)) <= groundRad then
                        tracked = true
                        break
                    end
                end
                if not tracked then
                    for _, vehicleData in pairs(spawnedHeliUnits) do
                        if DoesEntityExist(vehicleData.vehicle) and #(pCoords - GetEntityCoords(vehicleData.vehicle)) <= heliRad then
                            tracked = true
                            break
                        end
                    end
                end
                if tracked then
                    SetPlayerWantedCentrePosition(PlayerId(), pCoords.x, pCoords.y, pCoords.z)
                end

            end
        else
            if lastWantedLevel > 0 and not arrestProcessed then
                TriggerServerEvent('fenix-police:server:recordEscape')
            end

            -- Check if player just escaped at >= WarrantMinWanted to flag BOLO plate
            if Config.EnableVehicleWarrant and lastWantedLevel >= (Config.WarrantMinWanted or 3) and not arrestProcessed and lastVehiclePlate then
                warrantedVehicles[lastVehiclePlate] = {
                    expiresAt = GetGameTimer() + ((Config.WarrantDurationSeconds or 900) * 1000),
                    wantedLevel = math.min(lastWantedLevel, 3),
                    primaryColor = lastVehicleColors and lastVehicleColors[1] or nil,
                    secondaryColor = lastVehicleColors and lastVehicleColors[2] or nil
                }
                notifyPlayer('Cảnh sát đã phát lệnh truy nã BOLO biển số xe: ' .. lastVehiclePlate, 'error')
            end

            if isSurrendering then
                setAllOfficersSurrenderState(false, playerPed)
            end
            lastWantedLevel = 0
            lastVehiclePlate = nil
            lastVehicleColors = nil
            copsKilledDuringChase = 0
            sharedTargetPos = nil
            isSurrendering = false
            arrestProcessed = false

            handleAmbientPatrols(playerPed)

            -- Periodic BOLO check when driving a flagged vehicle near PD (also clears BOLO if resprayed)
            boloCheckCounter = boloCheckCounter + 1
            if Config.EnableVehicleWarrant and boloCheckCounter >= 2 then
                boloCheckCounter = 0
                local curVeh = GetVehiclePedIsIn(playerPed, false)
                if curVeh ~= 0 then
                    local plate = GetVehicleNumberPlateText(curVeh)
                    local warrant = warrantedVehicles[plate]
                    if warrant then
                        local curPCol, curSCol = GetVehicleColours(curVeh)
                        if Config.ClearBoloOnRespray and warrant.primaryColor and (curPCol ~= warrant.primaryColor or curSCol ~= warrant.secondaryColor) then
                            warrantedVehicles[plate] = nil
                            notifyPlayer('Xe của bạn đã đổi màu sơn — lệnh truy nã BOLO đã được xóa!', 'success')
                        elseif GetGameTimer() > warrant.expiresAt then
                            warrantedVehicles[plate] = nil
                        else
                            local pCoords = GetEntityCoords(playerPed)
                            local allVehs = GetGamePool('CVehicle')
                            for _, veh in pairs(allVehs) do
                                if veh ~= curVeh and GetVehicleClass(veh) == 18 then
                                    local drv = GetPedInVehicleSeat(veh, -1)
                                    if drv and drv ~= 0 and not IsPedAPlayer(drv) and #(pCoords - GetEntityCoords(veh)) <= 45.0 then
                                        notifyPlayer('Cảnh sát đã nhận diện xe bị truy nã BOLO!', 'error')
                                        SetWantedLevel(warrant.wantedLevel)
                                        warrantedVehicles[plate] = nil
                                        break
                                    end
                                end
                            end
                        end
                    end
                end
            end

            -- Player is no longer wanted we should set the officers to cruise and then delete them after a time
            if wantedTimer == 0 then
                -- Do this only once
                handleEndWantedTasks()
                cleanupAllRoadblocks()
                cleanupAllBoats()
                cleanupAllK9()
            end

            if wantedTimer == (Config.endWantedCleanupTimer / Config.scriptFrequencyModulus) then          
                handleEndWantedDelete()       
                wantedTimer = wantedTimer + 1    
            else
                wantedTimer = wantedTimer + 1
            end
        end
    end
end)




-- MONITOR POLICE VEHICLES AND ADD CAMERAMAN FOR LINE OF SIGHT --
-- Monitor police vehicles and spawn cameraman to allow for visibility and detection of player to work correctly. 




-- Function to check if the ped model is a cop
function IsCopPed(model)
    local copModels = {
        's_m_y_cop_01', -- LSPD
        -- 's_f_y_cop_01', -- Female LSPD
        -- 's_m_y_sheriff_01', -- Sheriff
        -- 's_f_y_sheriff_01', -- Female Sheriff
        -- 's_m_y_hwaycop_01', -- Highway Cop
        -- 's_m_y_swat_01', -- SWAT (NOOSE)
        -- 's_m_m_snowcop_01', -- Snow Cop
        -- 's_m_m_fibsec_01' -- FIB Security
    }

    for _, copModel in ipairs(copModels) do
        if model == GetHashKey(copModel) then
            return true
        end
    end
    return false
end




-- This thread creates a "cameraman" for police vehicles. Essentially spawning an invisible cop above the car for a 1/4 second, just long enough to spot players, before deleting the cameraman. 
-- These are created clientside only, and NOT networked so it should only create them on the client PC and not try to sync them to the server.
-- When these were synced/networked I ran into issues where hundreds of invisible police officers would be all over the place. In theory this is because the server is being told to create them 
-- and the lag time means all the other clients are being told to create these peds too, long after the initial client had already deleted them, and that delete was not being communicated for some reason.
-- Since the purpose of these peds is only to allow vehicles to actually spot a wanted player there is no reason other clients need to know they exist. 
CreateThread(function ()
    local cleanupCameras = false
    local copCamHash = GetHashKey('s_m_y_cop_01')
    while true do
        if GetPlayerWantedLevel(PlayerId()) >= 1 then 

            cleanupCameras = true
            local playerCoords = GetEntityCoords(PlayerPedId())
            local detectRadius = Config.cameramanDetectRadius or 250.0
            local allVehicles = GetGamePool('CVehicle')

            -- Pick only the closest nearby emergency vehicle / police heli to avoid spawning dozens of cameramen
            local closestVeh, closestDist, closestPos, closestDriver = nil, detectRadius, nil, nil
            for _, vehicle in pairs(allVehicles) do
                local vehModel = GetEntityModel(vehicle)
                local isPoliceHeli = (vehModel == `polmav` or vehModel == `buzzard2` or vehModel == `hunter`)
                if (GetVehicleClass(vehicle) == 18 or isPoliceHeli) and IsVehicleDriveable(vehicle, false) then
                    local carPos = GetEntityCoords(vehicle)
                    local dist = #(playerCoords - carPos)
                    if dist < closestDist then
                        local theDriver = GetPedInVehicleSeat(vehicle, -1)
                        if theDriver and theDriver ~= 0 and not IsPedAPlayer(theDriver) then
                            closestVeh = vehicle
                            closestDist = dist
                            closestPos = carPos
                            closestDriver = theDriver
                        end
                    end
                end
            end

            if closestVeh and loadModel(copCamHash) then
                local carheading = GetEntityHeading(closestDriver)
                local cameraman = CreatePed(6, copCamHash, closestPos.x, closestPos.y, closestPos.z + 10.0, carheading, false, false)
                if DoesEntityExist(cameraman) then
                    SetPedAiBlipHasCone(cameraman, false)
                    SetPedAsCop(cameraman, true)
                    SetEntityInvincible(cameraman, true)
                    SetEntityVisible(cameraman, false, 0)
                    SetEntityCompletelyDisableCollision(cameraman, true, false)

                    Wait(250)
                    DeletePed(cameraman)
                end
            end
            Wait(500)
        else

            -- Only loop through all peds once and delete cameramen. 
            if cleanupCameras == true then
                local pedPool = GetGamePool('CPed') -- Get all peds in the game world

                for _, ped in ipairs(pedPool) do
                    if IsPedHuman(ped) and IsPedAPlayer(ped) == false then -- Check if the ped is a human and not a player
                        local pedModel = GetEntityModel(ped)
        
                        if IsPedInAnyPoliceVehicle(ped) or IsCopPed(pedModel) then -- Check if the ped is a cop or in a police vehicle
                            if not IsEntityVisible(ped) then -- Check if the ped is invisible
                                if Config.isDebug then print('Found invisible cameraman officer and deleted it') end
                                DeleteEntity(ped) -- Delete the invisible ped
                            end
                        end
                    end
                end
                cleanupCameras = false
            end
            Wait(1000) -- Wait 10 seconds when not wanted

            
        end
    end
end)





-- **HELPFUL NATIVE FUNCTION INFO** --

--void TASK_ENTER_VEHICLE(Ped ped, Vehicle vehicle, int timeout, int seat, float speed, int p5, Any p6) // 0xC20E50AA46D09CA8 0xB8689B4E
-- Example usage  
-- VEHICLE::GET_CLOSEST_VEHICLE(x, y, z, radius, hash, unknown leave at 70)   
-- x, y, z: Position to get closest vehicle to.  
-- radius: Max radius to get a vehicle.  
-- modelHash: Limit to vehicles with this model. 0 for any.  
-- flags: The bitwise flags altering the function's behaviour.  
-- Does not return police cars or helicopters.  
-- It seems to return police cars for me, does not seem to return helicopters, planes or boats for some reason  
-- Only returns non police cars and motorbikes with the flag set to 70 and modelHash to 0. ModelHash seems to always be 0 when not a modelHash in the scripts, as stated above.   
-- These flags were found in the b617d scripts: 0,2,4,6,7,23,127,260,2146,2175,12294,16384,16386,20503,32768,67590,67711,98309,100359.  
-- Converted to binary, each bit probably represents a flag as explained regarding another native here: gtaforums.com/topic/822314-guide-driving-styles  
-- Conversion of found flags to binary: pastebin.com/kghNFkRi  
-- At exactly 16384 which is 0100000000000000 in binary and 4000 in hexadecimal only planes are returned.   
-- It's probably more convenient to use worldGetAllVehicles(int *arr, int arrSize) and check the shortest distance yourself and sort if you want by checking the vehicle type with for example VEHICLE::IS_THIS_MODEL_A_BOAT  
-- -------------------------------------------------------------------------  
-- Conclusion: This native is not worth trying to use. Use something like this instead: pastebin.com/xiFdXa7h
-- Use flag 127 to return police cars

-- -- TASK_ARREST_PED
-- TaskArrestPed(
-- 	ped --[[ Ped ]], 
-- 	target --[[ Ped ]]
-- )


-- -- SET_PED_COMBAT_ATTRIBUTES
-- SetPedCombatAttributes(
-- 	ped --[[ Ped ]], 
-- 	attributeIndex --[[ integer ]], 
-- 	enabled --[[ boolean ]]
-- )
-- enum eCombatAttribute
-- {
--   CA_INVALID = -1,	
--   CA_USE_COVER = 0, // AI will only use cover if this is set
--   CA_USE_VEHICLE = 1, // AI will only use vehicles if this is set
--   CA_DO_DRIVEBYS = 2, // AI will only driveby from a vehicle if this is set
--   CA_LEAVE_VEHICLES = 3, // Will be forced to stay in a ny vehicel if this isn't set
--   CA_CAN_USE_DYNAMIC_STRAFE_DECISIONS	= 4, // This ped can make decisions on whether to strafe or not based on distance to destination, recent bullet events, etc.
--   CA_ALWAYS_FIGHT = 5, // Ped will always fight upon getting threat response task
--   CA_FLEE_WHILST_IN_VEHICLE = 6, // If in combat and in a vehicle, the ped will flee rather than attacking
--   CA_JUST_FOLLOW_VEHICLE = 7, // If in combat and chasing in a vehicle, the ped will keep a distance behind rather than ramming
--   CA_PLAY_REACTION_ANIMS = 8, // Deprecated
--   CA_WILL_SCAN_FOR_DEAD_PEDS = 9, // Peds will scan for and react to dead peds found
--   CA_IS_A_GUARD = 10, // Deprecated
--   CA_JUST_SEEK_COVER = 11, // The ped will seek cover only 
--   CA_BLIND_FIRE_IN_COVER = 12, // Ped will only blind fire when in cover
--   CA_AGGRESSIVE = 13, // Ped may advance
--   CA_CAN_INVESTIGATE = 14, // Ped can investigate events such as distant gunfire, footsteps, explosions etc
--   CA_CAN_USE_RADIO = 15, // Ped can use a radio to call for backup (happens after a reaction)
--   CA_CAN_CAPTURE_ENEMY_PEDS = 16, // Deprecated
--   CA_ALWAYS_FLEE = 17, // Ped will always flee upon getting threat response task
--   CA_CAN_TAUNT_IN_VEHICLE = 20, // Ped can do unarmed taunts in vehicle
--   CA_CAN_CHASE_TARGET_ON_FOOT = 21, // Ped will be able to chase their targets if both are on foot and the target is running away
--   CA_WILL_DRAG_INJURED_PEDS_TO_SAFETY = 22, // Ped can drag injured peds to safety
--   CA_REQUIRES_LOS_TO_SHOOT = 23, // Ped will require LOS to the target it is aiming at before shooting
--   CA_USE_PROXIMITY_FIRING_RATE = 24, // Ped is allowed to use proximity based fire rate (increasing fire rate at closer distances)
--   CA_DISABLE_SECONDARY_TARGET = 25, // Normally peds can switch briefly to a secondary target in combat, setting this will prevent that
--   CA_DISABLE_ENTRY_REACTIONS = 26, // This will disable the flinching combat entry reactions for peds, instead only playing the turn and aim anims
--   CA_PERFECT_ACCURACY = 27, // Force ped to be 100% accurate in all situations (added by Jay Reinebold)
--   CA_CAN_USE_FRUSTRATED_ADVANCE	= 28, // If we don't have cover and can't see our target it's possible we will advance, even if the target is in cover
--   CA_MOVE_TO_LOCATION_BEFORE_COVER_SEARCH = 29, // This will have the ped move to defensive areas and within attack windows before performing the cover search
--   CA_CAN_SHOOT_WITHOUT_LOS = 30, // Allow shooting of our weapon even if we don't have LOS (this isn't X-ray vision as it only affects weapon firing)
--   CA_MAINTAIN_MIN_DISTANCE_TO_TARGET = 31, // Ped will try to maintain a min distance to the target, even if using defensive areas (currently only for cover finding + usage) 
--   CA_CAN_USE_PEEKING_VARIATIONS	= 34, // Allows ped to use steamed variations of peeking anims
--   CA_DISABLE_PINNED_DOWN = 35, // Disables pinned down behaviors
--   CA_DISABLE_PIN_DOWN_OTHERS = 36, // Disables pinning down others
--   CA_OPEN_COMBAT_WHEN_DEFENSIVE_AREA_IS_REACHED = 37, // When defensive area is reached the area is cleared and the ped is set to use defensive combat movement
--   CA_DISABLE_BULLET_REACTIONS = 38, // Disables bullet reactions
--   CA_CAN_BUST = 39, // Allows ped to bust the player
--   CA_IGNORED_BY_OTHER_PEDS_WHEN_WANTED = 40, // This ped is ignored by other peds when wanted
--   CA_CAN_COMMANDEER_VEHICLES = 41, // Ped is allowed to 'jack' vehicles when needing to chase a target in combat
--   CA_CAN_FLANK = 42, // Ped is allowed to flank
--   CA_SWITCH_TO_ADVANCE_IF_CANT_FIND_COVER = 43,	// Ped will switch to advance if they can't find cover
--   CA_SWITCH_TO_DEFENSIVE_IF_IN_COVER = 44, // Ped will switch to defensive if they are in cover
--   CA_CLEAR_PRIMARY_DEFENSIVE_AREA_WHEN_REACHED = 45, // Ped will clear their primary defensive area when it is reached
--   CA_CAN_FIGHT_ARMED_PEDS_WHEN_NOT_ARMED = 46, // Ped is allowed to fight armed peds when not armed
--   CA_ENABLE_TACTICAL_POINTS_WHEN_DEFENSIVE = 47, // Ped is not allowed to use tactical points if set to use defensive movement (will only use cover)
--   CA_DISABLE_COVER_ARC_ADJUSTMENTS = 48, // Ped cannot adjust cover arcs when testing cover safety (atm done on corner cover points when  ped usingdefensive area + no LOS)
--   CA_USE_ENEMY_ACCURACY_SCALING	= 49, // Ped may use reduced accuracy with large number of enemies attacking the same local player target
--   CA_CAN_CHARGE = 50, // Ped is allowed to charge the enemy position
--   CA_REMOVE_AREA_SET_WILL_ADVANCE_WHEN_DEFENSIVE_AREA_REACHED = 51, // When defensive area is reached the area is cleared and the ped is set to use will advance movement
--   CA_USE_VEHICLE_ATTACK = 52, // Use the vehicle attack mission during combat (only works on driver)
--   CA_USE_VEHICLE_ATTACK_IF_VEHICLE_HAS_MOUNTED_GUNS = 53, // Use the vehicle attack mission during combat if the vehicle has mounted guns (only works on driver)
--   CA_ALWAYS_EQUIP_BEST_WEAPON = 54, // Always equip best weapon in combat
--   CA_CAN_SEE_UNDERWATER_PEDS = 55, // Ignores in water at depth visibility check
--   CA_DISABLE_AIM_AT_AI_TARGETS_IN_HELIS = 56, // Will prevent this ped from aiming at any AI targets that are in helicopters
--   CA_DISABLE_SEEK_DUE_TO_LINE_OF_SIGHT = 57, // Disables peds seeking due to no clear line of sight
--   CA_DISABLE_FLEE_FROM_COMBAT = 58, // To be used when releasing missions peds if we don't want them fleeing from combat (mission peds already prevent flee)
--   CA_DISABLE_TARGET_CHANGES_DURING_VEHICLE_PURSUIT = 59, // Disables target changes during vehicle pursuit
--   CA_CAN_THROW_SMOKE_GRENADE = 60, // Ped may throw a smoke grenade at player loitering in combat
--   CA_CLEAR_AREA_SET_DEFENSIVE_IF_DEFENSIVE_CANNOT_BE_REACHED = 62, // Will clear a set defensive area if that area cannot be reached
--   CA_DISABLE_BLOCK_FROM_PURSUE_DURING_VEHICLE_CHASE = 64, // Disable block from pursue during vehicle chases
--   CA_DISABLE_SPIN_OUT_DURING_VEHICLE_CHASE = 65, // Disable spin out during vehicle chases
--   CA_DISABLE_CRUISE_IN_FRONT_DURING_BLOCK_DURING_VEHICLE_CHASE = 66, // Disable cruise in front during block during vehicle chases
--   CA_CAN_IGNORE_BLOCKED_LOS_WEIGHTING = 67, // Makes it more likely that the ped will continue targeting a target with blocked los for a few seconds
--   CA_DISABLE_REACT_TO_BUDDY_SHOT = 68, // Disables the react to buddy shot behaviour.
--   CA_PREFER_NAVMESH_DURING_VEHICLE_CHASE = 69, // Prefer pathing using navmesh over road nodes
--   CA_ALLOWED_TO_AVOID_OFFROAD_DURING_VEHICLE_CHASE = 70, // Ignore road edges when avoiding
--   CA_PERMIT_CHARGE_BEYOND_DEFENSIVE_AREA = 71, // Permits ped to charge a target outside the assigned defensive area.
--   CA_USE_ROCKETS_AGAINST_VEHICLES_ONLY = 72, // This ped will switch to an RPG if target is in a vehicle, otherwise will use alternate weapon.
--   CA_DISABLE_TACTICAL_POINTS_WITHOUT_CLEAR_LOS = 73, // Disables peds moving to a tactical point without clear los
--   CA_DISABLE_PULL_ALONGSIDE_DURING_VEHICLE_CHASE = 74, // Disables pull alongside during vehicle chase
--   CA_DISABLE_ALL_RANDOMS_FLEE = 78,	// If set on a ped, they will not flee when all random peds flee is set to TRUE (they are still able to flee due to other reasons)
--   CA_WILL_GENERATE_DEAD_PED_SEEN_SCRIPT_EVENTS = 79, // This ped will send out a script DeadPedSeenEvent when they see a dead ped
--   CA_USE_MAX_SENSE_RANGE_WHEN_RECEIVING_EVENTS = 80, // This will use the receiving peds sense range rather than the range supplied to the communicate event
--   CA_RESTRICT_IN_VEHICLE_AIMING_TO_CURRENT_SIDE = 81, // When aiming from a vehicle the ped will only aim at targets on his side of the vehicle
--   CA_USE_DEFAULT_BLOCKED_LOS_POSITION_AND_DIRECTION = 82, // LOS to the target is blocked we return to our default position and direction until we have LOS (no aiming)
--   CA_REQUIRES_LOS_TO_AIM = 83, // LOS to the target is blocked we return to our default position and direction until we have LOS (no aiming)
--   CA_CAN_CRUISE_AND_BLOCK_IN_VEHICLE = 84, // Allow vehicles spawned infront of target facing away to enter cruise and wait to block approaching target
--   CA_PREFER_AIR_COMBAT_WHEN_IN_AIRCRAFT = 85, // Peds flying aircraft will prefer to target other aircraft over entities on the ground
--   CA_ALLOW_DOG_FIGHTING = 86, //Allow peds flying aircraft to use dog fighting behaviours
--   CA_PREFER_NON_AIRCRAFT_TARGETS = 87, // This will make the weight of targets who aircraft vehicles be reduced greatly compared to targets on foot or in ground based vehicles
--   CA_PREFER_KNOWN_TARGETS_WHEN_COMBAT_CLOSEST_TARGET = 88, //When peds are tasked to go to combat, they keep searching for a known target for a while before forcing an unknown one
--   CA_FORCE_CHECK_ATTACK_ANGLE_FOR_MOUNTED_GUNS = 89, // Only allow mounted weapons to fire if within the correct attack angle (default 25-degree cone). On a flag in order to keep exiting behaviour and only fix in specific cases.
--   CA_BLOCK_FIRE_FOR_VEHICLE_PASSENGER_MOUNTED_GUNS = 90 // Blocks the firing state for passenger-controlled mounted weapons. Existing flags CA_USE_VEHICLE_ATTACK and CA_USE_VEHICLE_ATTACK_IF_VEHICLE_HAS_MOUNTED_GUNS only work for drivers.
-- };


-- -- SET_PED_FIRING_PATTERN
-- SetPedFiringPattern(
-- 	ped --[[ Ped ]], 
-- 	patternHash --[[ Hash ]]
-- )

-- FIRING_PATTERN_BURST_FIRE = 0xD6FF6D61 ( 1073727030 )  
-- FIRING_PATTERN_BURST_FIRE_IN_COVER = 0x026321F1 ( 40051185 )  
-- FIRING_PATTERN_BURST_FIRE_DRIVEBY = 0xD31265F2 ( -753768974 )  
-- FIRING_PATTERN_FROM_GROUND = 0x2264E5D6 ( 577037782 )  
-- FIRING_PATTERN_DELAY_FIRE_BY_ONE_SEC = 0x7A845691 ( 2055493265 )  
-- FIRING_PATTERN_FULL_AUTO = 0xC6EE6B4C ( -957453492 )  
-- FIRING_PATTERN_SINGLE_SHOT = 0x5D60E4E0 ( 1566631136 )  
-- FIRING_PATTERN_BURST_FIRE_PISTOL = 0xA018DB8A ( -1608983670 )  
-- FIRING_PATTERN_BURST_FIRE_SMG = 0xD10DADEE ( 1863348768 )  
-- FIRING_PATTERN_BURST_FIRE_RIFLE = 0x9C74B406 ( -1670073338 )  
-- FIRING_PATTERN_BURST_FIRE_MG = 0xB573C5B4 ( -1250703948 )  
-- FIRING_PATTERN_BURST_FIRE_PUMPSHOTGUN = 0x00BAC39B ( 12239771 )  
-- FIRING_PATTERN_BURST_FIRE_HELI = 0x914E786F ( -1857128337 )  
-- FIRING_PATTERN_BURST_FIRE_MICRO = 0x42EF03FD ( 1122960381 )  
-- FIRING_PATTERN_SHORT_BURSTS = 0x1A92D7DF ( 445831135 )  
-- FIRING_PATTERN_SLOW_FIRE_TANK = 0xE2CA3A71 ( -490063247 )  
-- if anyone is interested firing pattern info: pastebin.com/Px036isB  




-- -- _SET_WANTED_LEVEL_HIDDEN_EVASION_TIME
-- SetWantedLevelHiddenEvasionTime(
-- 	player --[[ Player ]], 
-- 	wantedLevel --[[ integer ]], 
-- 	lossTime --[[ integer ]]
-- )


-- -- GIVE_WEAPON_TO_PED
-- GiveWeaponToPed(
-- 	ped --[[ Ped ]], 
-- 	weaponHash --[[ Hash ]], 
-- 	ammoCount --[[ integer ]], 
-- 	isHidden --[[ boolean ]], 
-- 	bForceInHand --[[ boolean ]]
-- )



