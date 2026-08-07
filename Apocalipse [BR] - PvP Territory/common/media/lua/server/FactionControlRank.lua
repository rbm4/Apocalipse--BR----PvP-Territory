-- =======================================================
-- FactionControlRank.lua (SERVER)
-- Tracks faction control points from owned territory.
-- =======================================================
if not isServer() then
    return
end

local RANK_MODDATA_KEY = "FactionControlRank"
local RANK_EXPORT_FILE = "FactionControlRank.txt"
local MAX_EXPORTED_FACTIONS = 10
local DEFENSE_POINTS_PER_PLAYER = 4
local rankTickCounter = 0
local lastRankFlushRealHour = nil
local rankFileImportAttempted = false

local function GetRealTimeHours()
    if getTimestamp then
        return getTimestamp() / 3600
    end
    if getTimeInMillis then
        return getTimeInMillis() / 3600000
    end
    return os.time() / 3600
end

local function IsValidFactionName(factionName)
    return factionName and factionName ~= "" and factionName ~= "Neutral" and factionName ~= "Nomad"
end

local function ShouldImportRankFile()
    return SandboxVars
        and SandboxVars.FactionWar
        and SandboxVars.FactionWar.ImportRankFileOnInit == true
end

local function ParseCsvLine(line)
    local fields = {}
    local field = ""
    local inQuotes = false
    local i = 1

    while i <= string.len(line or "") do
        local char = string.sub(line, i, i)
        if char == '"' then
            local nextChar = string.sub(line, i + 1, i + 1)
            if inQuotes and nextChar == '"' then
                field = field .. '"'
                i = i + 1
            else
                inQuotes = not inQuotes
            end
        elseif char == "," and not inQuotes then
            table.insert(fields, field)
            field = ""
        else
            field = field .. char
        end
        i = i + 1
    end
    table.insert(fields, field)

    return fields
end

local function BuildRanking(rankData)
    local ranking = {}

    for factionName, points in pairs(rankData.factions or {}) do
        table.insert(ranking, {
            faction = factionName,
            points = tonumber(points) or 0,
            controlledZones = 0
        })
    end

    local allZoneStatus = ModData.get("FactionWarZones") or {}
    for _, zData in pairs(allZoneStatus) do
        if zData and IsValidFactionName(zData.owner) then
            local found = false
            for _, entry in ipairs(ranking) do
                if entry.faction == zData.owner then
                    entry.controlledZones = entry.controlledZones + 1
                    found = true
                    break
                end
            end
            if not found then
                table.insert(ranking, {
                    faction = zData.owner,
                    points = 0,
                    controlledZones = 1
                })
            end
        end
    end

    table.sort(ranking, function(a, b)
        if a.points == b.points then
            return a.faction < b.faction
        end
        return a.points > b.points
    end)

    return ranking
end

local function ImportRankFileIntoModData(rankData, force)
    if not ShouldImportRankFile() or (rankFileImportAttempted and not force) then
        return false
    end
    rankFileImportAttempted = true

    if not getFileReader then
        if not force then
            print("FACTION WAR: Rank file import enabled, but getFileReader is unavailable.")
        end
        return false
    end

    local reader = getFileReader(RANK_EXPORT_FILE, false)
    if not reader then
        if not force then
            print("FACTION WAR: Rank file import enabled, but no rank export file was found: " .. RANK_EXPORT_FILE)
        end
        return false
    end

    local changed = false
    local imported = 0
    local line = reader:readLine()
    line = reader:readLine()

    while line ~= nil do
        local fields = ParseCsvLine(line)
        local factionName = fields[2]
        local filePoints = tonumber(fields[3])

        if IsValidFactionName(factionName) and filePoints then
            local currentPoints = tonumber(rankData.factions[factionName]) or 0
            if filePoints > currentPoints then
                rankData.factions[factionName] = filePoints
                imported = imported + 1
                changed = true
            end
        end

        line = reader:readLine()
    end
    reader:close()

    if changed then
        rankData.ranking = BuildRanking(rankData)
        ModData.add(RANK_MODDATA_KEY, rankData)
        if ModData.transmit then
            ModData.transmit(RANK_MODDATA_KEY)
        end
        print("FACTION WAR: Imported higher rank values for " .. tostring(imported) .. " faction(s) from " .. RANK_EXPORT_FILE)
    end

    return changed
end

local function InitRankData()
    if not ModData then
        return nil
    end

    local rankData = ModData.get(RANK_MODDATA_KEY)
    if not rankData then
        rankData = {
            factions = {},
            ranking = {},
            lastUpdatedRealTimeHours = 0
        }
        ModData.add(RANK_MODDATA_KEY, rankData)
        print("SERVER: FactionControlRank created.")
    end

    if not rankData.factions then
        rankData.factions = {}
    end
    if not rankData.ranking then
        rankData.ranking = {}
    end

    ImportRankFileIntoModData(rankData)

    return rankData
end

local function UpdateControlPoints()
    local rankData = InitRankData()
    if not rankData then
        return
    end

    local nowHours = GetRealTimeHours()
    local lastHours = tonumber(rankData.lastUpdatedRealTimeHours)
    if not lastHours or lastHours <= 0 or nowHours < lastHours then
        rankData.lastUpdatedRealTimeHours = nowHours
        ModData.add(RANK_MODDATA_KEY, rankData)
        return
    end

    local elapsedMinutes = math.floor((nowHours - lastHours) * 60)
    if elapsedMinutes <= 0 then
        return
    end

    local allZoneStatus = ModData.get("FactionWarZones") or {}
    local changed = false

    for _, zData in pairs(allZoneStatus) do
        if zData and IsValidFactionName(zData.owner) then
            local ownerPlayerCount = tonumber(zData.ownerPlayerCount) or 0
            local pointsPerMinute = 1 + (ownerPlayerCount * DEFENSE_POINTS_PER_PLAYER)
            rankData.factions[zData.owner] = (tonumber(rankData.factions[zData.owner]) or 0) + (pointsPerMinute * elapsedMinutes)
            changed = true
        end
    end

    rankData.lastUpdatedRealTimeHours = lastHours + (elapsedMinutes / 60)

    if changed then
        rankData.ranking = BuildRanking(rankData)
        ModData.add(RANK_MODDATA_KEY, rankData)
        if ModData.transmit then
            ModData.transmit(RANK_MODDATA_KEY)
        end
    else
        ModData.add(RANK_MODDATA_KEY, rankData)
    end
end

local function EscapeCsv(value)
    local text = tostring(value or "")
    if string.find(text, '[,"\r\n]') then
        text = '"' .. string.gsub(text, '"', '""') .. '"'
    end
    return text
end

local function FlushRankFile()
    local rankData = InitRankData()
    if not rankData then
        return
    end

    ImportRankFileIntoModData(rankData, true)
    rankData.ranking = BuildRanking(rankData)
    ModData.add(RANK_MODDATA_KEY, rankData)

    local writer = getFileWriter(RANK_EXPORT_FILE, true, false)
    if not writer then
        print("FACTION WAR: Could not open rank export file: " .. RANK_EXPORT_FILE)
        return
    end

    writer:writeln("rank,faction,points,controlledZones")
    for i, entry in ipairs(rankData.ranking) do
        if i > MAX_EXPORTED_FACTIONS then
            break
        end
        writer:writeln(table.concat({
            tostring(i),
            EscapeCsv(entry.faction),
            tostring(entry.points or 0),
            tostring(entry.controlledZones or 0)
        }, ","))
    end
    writer:close()

    print("FACTION WAR: Flushed top faction control ranks to " .. RANK_EXPORT_FILE)
end

Events.OnInitGlobalModData.Add(InitRankData)
Events.OnTick.Add(function()
    rankTickCounter = rankTickCounter + 1
    if rankTickCounter >= 60 then
        rankTickCounter = 0
        UpdateControlPoints()

        local currentRealHour = math.floor(GetRealTimeHours())
        if lastRankFlushRealHour ~= currentRealHour then
            lastRankFlushRealHour = currentRealHour
            FlushRankFile()
        end
    end
end)
