-- Server-only backend factory. See FactionRankPersistence.md beside this file.
if not isServer() then return end
FactionRankPersistence = FactionRankPersistence or {}
local P = FactionRankPersistence
if P.installed then return P end
P.installed = true

local KEY = "FactionControlRank"
local DOCUMENT = "PvPTerritory.FactionControlRank.v1"
local GUIDE = "common/media/lua/server/FactionRankPersistence.md"
local SUPPORT = "https://github.com/rbm4/apocalipsebr-zomboid-patches.git"
local state, backend = "waiting", nil
local data, entities, repository, revision, batch
local loading, attempts, retryAt = false, 0, 0
local MAX_ATTEMPTS = 5
local function log(message) print("[PvPTerritory/Persistence] " .. message) end
local function empty() return { factions = {}, ranking = {}, lastUpdatedRealTimeHours = 0 } end
local function finite(n) return type(n) == "number" and n == n and n ~= math.huge and n ~= -math.huge end
local function block(reason)
    state = "blocked"
    log("BLOCKED: " .. tostring(reason) .. "; FACTION SCORING PAUSED. No native fallback. Restart after repair.")
end
local function banner(mode)
    log("============================================================")
    log("FACTION RANK PERSISTENCE: " .. mode)
    log("PostgreSQL support: ApocaliseBr Zomboid server at https://plataforma.apocalipse.cloud/")
    log("Source documentation: " .. GUIDE)
    log("PostgreSQL support / future installation instructions: " .. SUPPORT)
    log("============================================================")
end

function P.isNative() return backend == "native" end
function P.get()
    if state ~= "ready" then return nil end
    return data
end
function P.publish(transmit)
    if backend ~= "native" or not data then return end
    ModData.add(KEY, data)
    if transmit and ModData.transmit then ModData.transmit(KEY) end
end

local function operation(collection, key, value)
    return { collection = collection, key = key, payload = entities.encode(value) }
end
local function checkpoint()
    return operation("meta", "checkpoint", { version = 1, lastUpdatedRealTimeHours = data.lastUpdatedRealTimeHours })
end
local load
local function submit()
    local current = batch
    if not current or current.inflight or getTimestampMs() < retryAt then return end
    if current.attempts >= MAX_ATTEMPTS then block("DATABASE RETRY LIMIT; pending batch retained"); return end
    current.attempts = current.attempts + 1
    current.inflight = true
    retryAt = getTimestampMs() + 5000
    local ok, reason = pcall(function()
        repository:mutate(current.revision, current.id, current.operations, function(result)
            if batch ~= current or state == "blocked" then return end
            current.inflight = false
            if result.status == "OK" then
                if type(result.revision) ~= "string" then block("INVALID ACKNOWLEDGMENT"); return end
                revision, batch, state = result.revision, nil, "ready"
                if current.importing then
                    log("MIGRATION COMMITTED: " .. current.count .. " factions imported ONCE from GlobalModData.")
                    log("POSTGRESQL ACTIVE: legacy GlobalModData retained unchanged; it is no longer read or updated.")
                end
            elseif result.status == "CONFLICT" and current.importing then
                -- Another initializer won. Never merge legacy data into existing SQL records.
                batch, state, attempts, retryAt = nil, "loading", 0, getTimestampMs() + 5000
                log("MIGRATION CONFLICT: reloading authoritative PostgreSQL data.")
            elseif result.status == "BUSY" or result.status == "UNAVAILABLE"
                or result.status == "DATABASE_ERROR" or result.status == "OUTCOME_UNKNOWN" then
                log("DATABASE WRITE DEFERRED: " .. result.status .. "; retrying identical mutation (" .. current.attempts .. "/" .. MAX_ATTEMPTS .. ").")
            else block("DATABASE WRITE " .. tostring(result.status)) end
        end)
    end)
    if not ok then current.inflight = false; block("DATABASE WRITE ERROR: " .. tostring(reason)) end
end

local function begin(operations, importing, count)
    batch = { operations = operations, revision = revision, id = entities.newMutationId(),
        attempts = 0, importing = importing, count = count }
    state, retryAt = "saving", 0
    submit()
end

-- Caller names only factions changed by the scoring transition. Checkpoint and
-- their new totals share one optimistic transaction; no whole-state diff/encode.
function P.commit(changed)
    if state ~= "ready" then return false end
    if backend == "native" then P.publish(true); return true end
    local ok, reason = pcall(function()
        local operations = {}
        for name in pairs(changed) do
            if #operations >= 255 then error("FACTION MUTATION LIMIT (255 factions)") end
            if type(name) ~= "string" or name == "" or not finite(data.factions[name])
                or data.factions[name] < 0 then error("INVALID FACTION MUTATION") end
            operations[#operations + 1] = operation("factions", name, { points = data.factions[name] })
        end
        if #operations == 0 then return end
        operations[#operations + 1] = checkpoint()
        begin(operations, false, #operations - 1)
    end)
    if not ok then block(reason); return false end
    return state ~= "blocked"
end

local function importLegacy()
    -- Bounded, one-time startup reconstruction only. Keep the legacy table
    -- untouched until AND after SQL acknowledgment as an operator recovery copy.
    local legacy = ModData.get(KEY) or empty()
    data = empty()
    local stamp = tonumber(legacy.lastUpdatedRealTimeHours) or 0
    if not finite(stamp) or stamp < 0 then error("INVALID LEGACY CHECKPOINT") end
    data.lastUpdatedRealTimeHours = stamp
    local operations, count = {}, 0
    for name, value in pairs(legacy.factions or {}) do
        local points = tonumber(value)
        if type(name) ~= "string" or name == "" or not finite(points) or points < 0 then
            error("INVALID LEGACY FACTION")
        end
        count = count + 1
        if count > 99999 then error("LEGACY IMPORT LIMIT") end
        data.factions[name] = points
        operations[#operations + 1] = operation("factions", name, { points = points })
    end
    -- This record also marks an empty database as initialized, preventing reimport.
    operations[#operations + 1] = checkpoint()
    revision = "0"
    log("MIGRATION BEGIN: PostgreSQL has no document; importing " .. count .. " native faction records atomically.")
    begin(operations, true, count)
end

local function restore(result)
    if type(result.revision) ~= "string" or type(result.records) ~= "table" then error("INVALID DATABASE RESULT") end
    local restored, seen, hasCheckpoint = empty(), {}, false
    for _, row in ipairs(result.records) do
        local value = entities.decode(row.payload)
        if row.collection == "factions" then
            if type(row.key) ~= "string" or row.key == "" or seen[row.key]
                or not finite(value.points) or value.points < 0 then error("INVALID DATABASE FACTION") end
            restored.factions[row.key], seen[row.key] = value.points, true
        elseif row.collection == "meta" and row.key == "checkpoint" and not hasCheckpoint then
            if value.version ~= 1 or not finite(value.lastUpdatedRealTimeHours)
                or value.lastUpdatedRealTimeHours < 0 then error("INVALID DATABASE CHECKPOINT") end
            restored.lastUpdatedRealTimeHours, hasCheckpoint = value.lastUpdatedRealTimeHours, true
        else error("UNKNOWN DATABASE RECORD") end
    end
    if not hasCheckpoint then error("DATABASE INITIALIZATION MARKER MISSING; native reimport refused") end
    data, revision, state = restored, result.revision, "ready"
    log("POSTGRESQL ACTIVE: existing faction data loaded; GlobalModData migration SKIPPED.")
end

load = function()
    if loading or getTimestampMs() < retryAt then return end
    if attempts >= MAX_ATTEMPTS then block("DATABASE STARTUP RETRY LIMIT"); return end
    loading, attempts, retryAt = true, attempts + 1, getTimestampMs() + 5000
    local ok, reason = pcall(function()
        repository:load(function(result)
            loading = false
            if state == "blocked" then return end
            local handled, failure = pcall(function()
                if result.status == "OK" then restore(result)
                elseif result.status == "NOT_FOUND" then importLegacy()
                elseif result.status == "BUSY" or result.status == "UNAVAILABLE" or result.status == "DATABASE_ERROR" then
                    log("DATABASE STARTUP DEFERRED: " .. result.status .. " (" .. attempts .. "/" .. MAX_ATTEMPTS .. ").")
                else block("DATABASE LOAD " .. tostring(result.status)) end
            end)
            if not handled then block(failure) end
        end)
    end)
    if not ok then loading = false; block("DATABASE STARTUP ERROR: " .. tostring(reason)) end
end

function P.start()
    if state ~= "waiting" then return end
    if not getActivatedMods():contains("APOCALISEBR_PACK") then
        backend, state = "native", "ready"
        data = ModData.get(KEY) or empty()
        data.factions, data.ranking = data.factions or {}, data.ranking or {}
        P.publish(false)
        banner("NATIVE GLOBAL MODDATA ACTIVE")
        log("This mod is using native ModData and has optional PostgreSQL capability. APOCALISEBR_PACK is not loaded.")
        return
    end
    backend, state = "postgresql", "loading"
    banner("APOCALISEBR_PACK DETECTED - VALIDATING POSTGRESQL CONNECTIVITY")
    if not ApocBRModEntities or not ApocBRModEntities.documentLoad or not ApocBRModEntities.documentMutate then
        block("MISSING OR OUTDATED APOCBR ENTITY BRIDGE")
        return
    end
    local ok, reason = pcall(function()
        require "ApocBR/Entities"
        entities = ApocBREntities
        if not entities or not entities.document or not entities.newMutationId or not entities.encode
            or not entities.decode then error("MISSING OR OUTDATED APOCBR ENTITY FACADE") end
        repository = entities.document(DOCUMENT)
        load()
    end)
    if not ok then block(reason) end
end

Events.OnServerStarted.Add(P.start)
Events.OnTickEvenPaused.Add(function()
    if state == "loading" then load()
    elseif state == "saving" then submit() end
end)
return P
