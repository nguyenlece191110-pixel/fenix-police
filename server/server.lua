-- FRAMEWORK & INVENTORY COMPATIBILITY (QBCore + Qbox + ox_inventory + ox_lib) --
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

local function getPlayerObj(src)
    if isQboxRunning() and exports.qbx_core and exports.qbx_core.GetPlayer then
        local ok, p = pcall(function() return exports.qbx_core:GetPlayer(src) end)
        if ok and p then return p end
    end
    local qb = getQBCore()
    if qb and qb.Functions and qb.Functions.GetPlayer then
        return qb.Functions.GetPlayer(src)
    end
    return nil
end

local function getPlayersList()
    if isQboxRunning() then
        local ok, players = pcall(function()
            if exports.qbx_core and exports.qbx_core.GetQBPlayers then
                return exports.qbx_core:GetQBPlayers()
            end
            return nil
        end)
        if ok and players then return players end
    end
    local qb = getQBCore()
    if qb and qb.Functions and qb.Functions.GetQBPlayers then
        return qb.Functions.GetQBPlayers()
    end
    local list = {}
    for _, id in ipairs(GetPlayers()) do
        local p = getPlayerObj(tonumber(id))
        if p then table.insert(list, p) end
    end
    return list
end

local function notifyPlayer(src, msg, nType, duration)
    if GetResourceState('ox_lib') == 'started' then
        local oxType = nType
        if oxType == 'primary' then oxType = 'inform' end
        TriggerClientEvent('ox_lib:notify', src, {
            description = msg,
            type = oxType or 'inform',
            duration = duration or 5000
        })
    else
        TriggerClientEvent('QBCore:Notify', src, msg, nType or 'primary', duration)
    end
end

local function countPoliceOnline()
    local polCount = 0
    local players = getPlayersList()
    for _, Player in pairs(players) do
        if Player and Player.PlayerData and Player.PlayerData.job then
            for _, job in ipairs(Config.PoliceJobsToCheck) do
                if Player.PlayerData.job.name == job.jobName or (Player.PlayerData.job.type == 'leo' and job.jobName == 'police') then
                    if job.onDutyOnly then
                        if Player.PlayerData.job.onduty then
                            polCount = polCount + 1
                        end
                    else
                        polCount = polCount + 1
                    end
                    break
                end
            end
        end
    end
    return polCount
end

RegisterNetEvent('fenix-police:server:requestCopsOnline', function()
    local src = source
    TriggerClientEvent('fenix-police:updateCopsOnline', src, countPoliceOnline())
end)

-- POLICE JOB CHECKING LOGIC --
CreateThread(function()
    Wait(5000) -- Ensure resources & clients are loaded first
    while true do
        local polCount = countPoliceOnline()
        TriggerClientEvent('fenix-police:updateCopsOnline', -1, polCount)
        Wait(60000)
    end
end)




-- CLEANUP LOGIC -- 

-- Server event to delete a vehicle or officer entity from the network ID.
RegisterServerEvent('deleteSpawnedEntity')
AddEventHandler('deleteSpawnedEntity', function(entityNetID)
    local entity = NetworkGetEntityFromNetworkId(entityNetID)
    if DoesEntityExist(entity) then
        DeleteEntity(entity)
    end
end)




-- Server event to delete a ped by network ID
RegisterServerEvent('deleteSpawnedPed')
AddEventHandler('deleteSpawnedPed', function(pedNetID)
    local entity = NetworkGetEntityFromNetworkId(pedNetID)
    if DoesEntityExist(entity) then
        DeleteEntity(entity)
    end
end)




-- Server event to delete a vehicle by network ID, this will check if anyone is in the vehicle first.
-- If a ped is in the vehicle we can assume it is a player, because this will not have been called until all officers assigned
-- to the vehicle were already deleted. 
RegisterServerEvent('deleteSpawnedVehicle')
AddEventHandler('deleteSpawnedVehicle', function(vehNetID)
    local src = source
    local entity = NetworkGetEntityFromNetworkId(vehNetID)
    if DoesEntityExist(entity) then

        local vehicleHasPlayer = false

        for _, playerId in ipairs(GetPlayers()) do
            local ped = GetPlayerPed(playerId)
            if GetVehiclePedIsIn(ped, false) == entity then
                vehicleHasPlayer = true
                break
            end
        end
        -- Only prevent deletion if the vehicle is occupied by a PLAYER. 
        if vehicleHasPlayer then
            TriggerClientEvent('deleteSpawnedVehicleResponseStolen', src, vehNetID)
        else
            DeleteEntity(entity)
        end 
    end   
end)




-- HELI / AIR UNIT FUNCTIONS --

-- Function to select a random air unit and its peds based on wanted level and spawn chance
local function getRandomAirUnit(spawnTable, currentWantedLevel)
    local candidates = {}

    -- Loop through each unit in the table returned by region.
    for _, unit in ipairs(spawnTable) do

        -- Check if the unit is applicable at the current wanted level and skip it if not.
        if currentWantedLevel >= unit.wantedLevel then
            -- If applicable create a table of candidates to select from randomly later. This is how the spawnChance variable
            -- is used. If picking a random value from a table that has 10 entries, and 9 of those entries are for the same car model
            -- then we have a 9 in 10 chance to spawn that model. 
            for _ = 1, unit.spawnChance do
                table.insert(candidates, unit)
            end
        end
    end

    if #candidates > 0 then

        -- Use a randomIndex to pick one item from the candidates table.
        local randomIndex = math.random(1, #candidates)
        local selectedUnit = candidates[randomIndex]
        local selectedPilots = {}
        local selectedPeds = {}

        -- Use the numPilots variable to spawn that number of pilots to go with the unit
        for _ = 1, selectedUnit.numPilots do
            -- Use a randomPedIndex to pick a ped from the table of possibilities.
            local randomPedIndex = math.random(1, #selectedUnit.pilots)
            table.insert(selectedPilots, selectedUnit.pilots[randomPedIndex])
        end
        
        -- Use the numPeds variable to spawn that number of peds to go with the unit
        for _ = 1, selectedUnit.numPeds do
            -- Use a randomPedIndex to pick a ped from the table of possibilities.
            local randomPedIndex = math.random(1, #selectedUnit.peds)
            table.insert(selectedPeds, selectedUnit.peds[randomPedIndex])
        end

        -- Return values in table format so you can call .unit or .pilots or .peds to access the selectedVehicle or the peds table later.
        return { unit = selectedUnit, pilots = selectedPilots, peds = selectedPeds }
    else
        return nil
    end
end




-- GROUND UNIT FUNCTIONS --

-- Function to select a random vehicle and its peds based on wanted level and spawn chance
local function getRandomVehicle(region, currentWantedLevel, copsKilled, dlcSupport)
    local regionVehicles = Config.vehiclesByRegion[region]
    if not regionVehicles then
        return nil
    end

    local candidates = {}
    local escalate = Config.EnableEscalation and (copsKilled or 0) >= 3

    -- Loop through each vehicle in the table returned by region.
    for _, vehicle in ipairs(regionVehicles) do
        local isSupported = (not dlcSupport) or (dlcSupport[vehicle.model] ~= false)
        if isSupported and currentWantedLevel >= vehicle.wantedLevel then
            local chance = vehicle.spawnChance
            if escalate and (vehicle.model == 'riot' or vehicle.model == 'fbi' or vehicle.model == 'fbi2' or vehicle.model == 'kuruma2') then
                chance = chance * 2
            end
            for _ = 1, chance do
                table.insert(candidates, vehicle)
            end
        end
    end

    if #candidates > 0 then
        -- Use a randomIndex to pick one item from the candidates table.
        local randomIndex = math.random(1, #candidates)
        local selectedVehicle = candidates[randomIndex]
        local selectedPeds = {}
        
        -- Use minPeds/maxPeds if configured, otherwise fallback to numPeds
        local pedCount = selectedVehicle.numPeds or 2
        if selectedVehicle.minPeds and selectedVehicle.maxPeds then
            pedCount = math.random(selectedVehicle.minPeds, selectedVehicle.maxPeds)
        end

        for _ = 1, pedCount do
            -- Use a randomPedIndex to pick a ped from the table of possibilities.
            local randomPedIndex = math.random(1, #selectedVehicle.peds)
            table.insert(selectedPeds, selectedVehicle.peds[randomPedIndex])
        end

        -- Return values in table format so you can call .vehicle or .peds to access the selectedVehicle or the peds table later.
        return { vehicle = selectedVehicle, peds = selectedPeds }
    else
        return nil
    end
end




-- LOADOUT AND COMBAT FUNCTIONS (handled client-side) --




-- SPAWNING FUNCTIONS --




-- Function to generate a random float between min and max
local function randomFloat(min, max)
    return min + math.random() * (max - min)
end



-- GROUND UNITS --
RegisterNetEvent('spawnPoliceUnitNet')
AddEventHandler('spawnPoliceUnitNet', function(wantedLevel, playerCoords, regionCode, spawnPoint, spawnHeading, copsKilled, dlcSupport)
    local src = source

    local selectedEntry = getRandomVehicle(regionCode, wantedLevel, copsKilled, dlcSupport)
    if not selectedEntry then
        if Config.isDebug then print('No suitable vehicle found for the given wanted level.') end
        TriggerClientEvent('spawnPoliceUnitNetResponse', src, nil, nil)
        return
    end

    local vehicleHash = GetHashKey(selectedEntry.vehicle.model)
    local vehType = 'automobile'
    if selectedEntry.vehicle.model == 'policeb' then
        vehType = 'bike'
    end

    local vehicle = CreateVehicleServerSetter(vehicleHash, vehType, spawnPoint.x, spawnPoint.y, spawnPoint.z, spawnHeading or 0.0)
    local waitCount = 0
    while not DoesEntityExist(vehicle) and waitCount < Config.spawnWaitCount do
        Wait(10)
        waitCount = waitCount + 1
    end

    if not DoesEntityExist(vehicle) then
        if Config.isDebug then print('Spawning ' .. selectedEntry.vehicle.model .. ' failed.') end
        TriggerClientEvent('spawnPoliceUnitNetResponse', src, nil, nil)
        return
    end

    local vehNetID = NetworkGetNetworkIdFromEntity(vehicle)
    if Config.isDebug then print('NET vehicle ' .. selectedEntry.vehicle.model .. ' spawned with vehNetID = ' .. vehNetID) end

    SetEntityDistanceCullingRadius(vehicle, 10000.0)

    local unitData = {
        peds = selectedEntry.peds,
        loadout = selectedEntry.vehicle.loadout
    }

    -- Return the vehNetID and unitData to the client so the client can spawn & task the officers reliably
    TriggerClientEvent('spawnPoliceUnitNetResponse', src, vehNetID, unitData)
end)




-- HELI UNITS --
RegisterNetEvent('spawnPoliceHeliNet')
AddEventHandler('spawnPoliceHeliNet', function(wantedLevel, playerCoords, spawnPoint, spawnTable)
    local src = source

    local selectedEntry = getRandomAirUnit(spawnTable, wantedLevel)
    if not selectedEntry then
        if Config.isDebug then print('No suitable heli found for the given wanted level.') end
        TriggerClientEvent('spawnPoliceHeliNetResponse', src, nil, nil)
        return
    end

    local vehicleHash = GetHashKey(selectedEntry.unit.model)
    local vehicle = CreateVehicleServerSetter(vehicleHash, 'heli', spawnPoint.x, spawnPoint.y, spawnPoint.z, 0.0)
    local waitCount = 0
    while not DoesEntityExist(vehicle) and waitCount < Config.spawnWaitCount do
        Wait(10)
        waitCount = waitCount + 1
    end

    if not DoesEntityExist(vehicle) then
        if Config.isDebug then print('Spawning ' .. selectedEntry.unit.model .. ' failed.') end
        TriggerClientEvent('spawnPoliceHeliNetResponse', src, nil, nil)
        return
    end

    local vehNetID = NetworkGetNetworkIdFromEntity(vehicle)
    SetEntityDistanceCullingRadius(vehicle, 10000.0)

    local unitData = {
        pilots = selectedEntry.pilots,
        peds = selectedEntry.peds,
        loadout = selectedEntry.unit.loadout
    }

    TriggerClientEvent('spawnPoliceHeliNetResponse', src, vehNetID, unitData)
end)




-- AIR UNITS --
RegisterNetEvent('spawnPoliceAirNet')
AddEventHandler('spawnPoliceAirNet', function(wantedLevel, playerCoords, spawnPoint, spawnTable)
    local src = source

    local selectedEntry = getRandomAirUnit(spawnTable, wantedLevel)
    if not selectedEntry then
        if Config.isDebug then print('No suitable air unit found for the given wanted level.') end
        TriggerClientEvent('spawnPoliceAirNetResponse', src, nil, nil)
        return
    end

    local vehicleHash = GetHashKey(selectedEntry.unit.model)
    local vehicle = CreateVehicleServerSetter(vehicleHash, 'plane', spawnPoint.x, spawnPoint.y, spawnPoint.z, 0.0)
    local waitCount = 0
    while not DoesEntityExist(vehicle) and waitCount < Config.spawnWaitCount do
        Wait(10)
        waitCount = waitCount + 1
    end

    if not DoesEntityExist(vehicle) then
        if Config.isDebug then print('Spawning ' .. selectedEntry.unit.model .. ' failed.') end
        TriggerClientEvent('spawnPoliceAirNetResponse', src, nil, nil)
        return
    end

    local vehNetID = NetworkGetNetworkIdFromEntity(vehicle)
    SetEntityDistanceCullingRadius(vehicle, 10000.0)

    local unitData = {
        pilots = selectedEntry.pilots,
        loadout = selectedEntry.unit.loadout
    }

    TriggerClientEvent('spawnPoliceAirNetResponse', src, vehNetID, unitData)
end)


--Added wanted levels for basic QB robbery etc

--used to get the players near an alert
function GetPlayersInRadius(centerCoords, radius)
    local playersInRadius = {}

    for _, playerId in ipairs(GetPlayers()) do
        local ped = GetPlayerPed(playerId)
        local playerCoords = GetEntityCoords(ped)

        local dist = #(vector3(centerCoords.x, centerCoords.y, centerCoords.z) - playerCoords)
        if dist <= radius then
            table.insert(playersInRadius, playerId)
        end
    end

    return playersInRadius
end

--Used to round the location
function round(val, decimal)
    local power = 10 ^ (decimal or 0)
    return math.floor(val * power + 0.5) / power
end
--This function gets the wanted level from the coordinates in the config file - this way you can set a different wanted level based on the crime being commited
function GetWantedLevelFromCoords(alertCoords)
    local coords = vector3(
        round(alertCoords.x, 2),
        round(alertCoords.y, 2),
        round(alertCoords.z, 2)
    )   

    if Config.isDebug then print("Coordinates " .. tostring(coords)) end
    for index, location in pairs(Config.locations) do
        local locCoords = location[1]  -- correctly getting the vector3
        if Config.isDebug then print("loccoords " .. tostring(locCoords)) end
        if locCoords then
            local distance = #(coords - locCoords)
            if Config.isDebug then print(string.format("Checking location %d: distance = %.2f", index, distance)) end

            if distance < 20 then -- adjust this threshold as needed
                return location.wanted
            end
        else
            if Config.isDebug then print("Warning: No coords found for location index " .. tostring(index)) end
        end
    end

    return nil
end

--Used to receive alerts from qbpolice trigger function
--Needs to be added to QB-Police police:server:policeAlert
RegisterNetEvent('fenix:server:trigger')
AddEventHandler('fenix:server:trigger', function(pdata, alertData)
    if alertData and alertData.coords then
        local wantedlevel = GetWantedLevelFromCoords({x = alertData.coords.x, y = alertData.coords.y, z = alertData.coords.z })
    
        if wantedlevel then
            if Config.isDebug then print("Wanted Level for this location is " .. wantedlevel) end
        else
            if Config.isDebug then print("No wanted level for this location found.. setting to 1") end
            wantedlevel = 1
        end 

        if Config.isDebug then print("getting nearbyplayers") end
        local nearbyPlayers = GetPlayersInRadius({ x = alertData.coords.x, y = alertData.coords.y, z = alertData.coords.z }, 10.0)
        if Config.isDebug then print("Nearby players: " .. json.encode(nearbyPlayers)) end

        for _, playerId in ipairs(nearbyPlayers) do
            if Config.isDebug then print("Player nearby: " .. tostring(playerId)) end
            if Config.isDebug then print("Player " .. playerId .. " triggered police, applying wanted level: " .. wantedlevel) end
            TriggerClientEvent('fenix-police:client:SetWantedLevel', playerId, wantedlevel)
        end
    end  
end)

-- Helper: Confiscate dirty/illegal items while keeping all clean items (supports ox_inventory & qb-inventory)
local function confiscateDirtyItems(src, Player)
    if not Config.ConfiscateDirtyItems or not Config.DirtyItems or not Player then return 0 end

    local confiscatedCount = 0

    if GetResourceState('ox_inventory') == 'started' then
        for _, itemName in ipairs(Config.DirtyItems) do
            local count = exports.ox_inventory:GetItemCount(src, itemName)
            if count and count > 0 then
                if exports.ox_inventory:RemoveItem(src, itemName, count) then
                    confiscatedCount = confiscatedCount + count
                end
            end
        end
    else
        local dirtyLookup = {}
        for _, itemName in ipairs(Config.DirtyItems) do
            dirtyLookup[itemName] = true
        end

        local items = Player.PlayerData.items
        if items then
            for slot, item in pairs(items) do
                if item and item.name and dirtyLookup[item.name] and (item.amount or 0) > 0 then
                    local removed = Player.Functions.RemoveItem(item.name, item.amount, slot)
                    if removed then
                        confiscatedCount = confiscatedCount + item.amount
                        if QBCore and QBCore.Shared and QBCore.Shared.Items and QBCore.Shared.Items[item.name] then
                            TriggerClientEvent('inventory:client:ItemBox', src, QBCore.Shared.Items[item.name], 'remove', item.amount)
                        end
                    end
                end
            end
        end
    end

    if confiscatedCount > 0 then
        notifyPlayer(src, 'Cảnh sát đã tịch thu ' .. confiscatedCount .. ' món đồ bẩn (đồ sạch được giữ lại).', 'error')
    end
    return confiscatedCount
end

-- Helper: Update player's criminal record metadata
local function updateCrimeRecord(Player, arrestsDelta, escapesDelta, fineDelta)
    if not Config.EnableCrimeRecord or not Player then return end
    local rec = Player.PlayerData.metadata['fenix_crimerecord'] or { arrests = 0, escapes = 0, totalFines = 0 }
    rec.arrests = (rec.arrests or 0) + (arrestsDelta or 0)
    rec.escapes = (rec.escapes or 0) + (escapesDelta or 0)
    rec.totalFines = (rec.totalFines or 0) + (fineDelta or 0)
    Player.Functions.SetMetaData('fenix_crimerecord', rec)
end

-- Fine / jail downed player caught by AI police
RegisterNetEvent('fenix-police:server:arrestDownedPlayer', function()
    local src = source
    if not Config.ArrestOnDowned then return end

    local Player = getPlayerObj(src)
    if not Player then return end

    confiscateDirtyItems(src, Player)

    local fine = Config.ArrestFineAmount or 100000
    if fine > 0 then
        local removed = Player.Functions.RemoveMoney('bank', fine, 'fenix-police-fine')
        if not removed then
            Player.Functions.RemoveMoney('cash', fine, 'fenix-police-fine')
        end
        notifyPlayer(src, 'Bạn đã bị bắn gục và xử phạt $' .. fine .. ' vì chống đối truy nã.', 'error')
    end

    updateCrimeRecord(Player, 1, 0, fine)

    if Config.SendToJailOnDowned then
        local jailSeconds = Config.ArrestJailTime or 30
        if Config.UseCustomSecondsJail then
            TriggerClientEvent('fenix-police:client:sendToJailSeconds', src, jailSeconds)
        else
            local mins = math.max(1, math.ceil(jailSeconds / 60))
            Player.Functions.SetMetaData('injail', mins)
            TriggerClientEvent('police:client:SendToJail', src, mins)
        end
    end
end)

-- Handcuff, fine $100k, confiscate dirty items, and jail by wanted level (in seconds) when surrendering
RegisterNetEvent('fenix-police:server:surrenderArrest', function(wantedLevel)
    local src = source
    if not Config.EnableSurrender then return end

    local Player = getPlayerObj(src)
    if not Player then return end

    local level = tonumber(wantedLevel) or 1
    if level < 1 then level = 1 end
    if level > 5 then level = 5 end

    confiscateDirtyItems(src, Player)

    local fine = Config.SurrenderFineAmount or 100000
    if fine > 0 then
        local removed = Player.Functions.RemoveMoney('bank', fine, 'fenix-police-surrender')
        if not removed then
            Player.Functions.RemoveMoney('cash', fine, 'fenix-police-surrender')
        end
    end

    updateCrimeRecord(Player, 1, 0, fine)

    local jailSeconds = (Config.JailTimesByWantedLevel and Config.JailTimesByWantedLevel[level]) or Config.ArrestJailTime or 30

    if Config.SendToJailOnSurrender then
        if Config.UseCustomSecondsJail then
            TriggerClientEvent('fenix-police:client:sendToJailSeconds', src, jailSeconds)
        else
            local mins = math.max(1, math.ceil(jailSeconds / 60))
            Player.Functions.SetMetaData('injail', mins)
            TriggerClientEvent('police:client:SendToJail', src, mins)
        end
        notifyPlayer(src, 'Bạn đã bị còng tay, phạt $' .. fine .. ' và đi tù ' .. jailSeconds .. ' giây (' .. level .. ' sao).', 'error')
    else
        notifyPlayer(src, 'Bạn đã đầu hàng và bị phạt $' .. fine .. '.', 'primary')
    end
end)

-- Pay bail to leave jail immediately
RegisterNetEvent('fenix-police:server:payBail', function()
    local src = source
    if not Config.EnableBail then return end

    local Player = getPlayerObj(src)
    if not Player then return end

    local bail = Config.BailAmount or 150000
    local removed = Player.Functions.RemoveMoney('bank', bail, 'fenix-police-bail')
    if not removed then
        removed = Player.Functions.RemoveMoney('cash', bail, 'fenix-police-bail')
    end

    if removed then
        updateCrimeRecord(Player, 0, 0, bail)
        notifyPlayer(src, 'Bạn đã đóng $' .. bail .. ' tiền bảo lãnh tại ngoại!', 'success')
        TriggerClientEvent('fenix-police:client:bailSuccess', src)
    else
        notifyPlayer(src, 'Không đủ $' .. bail .. ' để đóng bảo lãnh!', 'error')
    end
end)

-- Bribe police at low wanted levels
RegisterNetEvent('fenix-police:server:attemptBribe', function()
    local src = source
    if not Config.EnableBribe then return end

    local Player = getPlayerObj(src)
    if not Player then return end

    local cost = Config.BribeCost or 35000
    local removed = Player.Functions.RemoveMoney('cash', cost, 'fenix-police-bribe')
    if not removed then
        removed = Player.Functions.RemoveMoney('bank', cost, 'fenix-police-bribe')
    end

    if not removed then
        notifyPlayer(src, 'Bạn cần $' .. cost .. ' để hối lộ cảnh sát!', 'error')
        return
    end

    if math.random() <= (Config.BribeSuccessChance or 0.65) then
        TriggerClientEvent('fenix-police:client:bribeResult', src, true)
    else
        TriggerClientEvent('fenix-police:client:bribeResult', src, false)
    end
end)

-- Record successful escape
RegisterNetEvent('fenix-police:server:recordEscape', function()
    local src = source
    local Player = getPlayerObj(src)
    if Player then
        updateCrimeRecord(Player, 0, 1, 0)
    end
end)

-- /crimerecord command (works on both Qbox and QBCore)
if Config.EnableCrimeRecord then
    RegisterCommand('crimerecord', function(source)
        if source == 0 then return end
        local Player = getPlayerObj(source)
        if not Player then return end
        local rec = Player.PlayerData.metadata['fenix_crimerecord'] or { arrests = 0, escapes = 0, totalFines = 0 }
        notifyPlayer(source,
            string.format('Tiền án: Bị bắt %d lần | Trốn thoát %d lần | Tổng tiền phạt $%d', rec.arrests or 0, rec.escapes or 0, rec.totalFines or 0),
            'primary', 7000)
    end, false)
end