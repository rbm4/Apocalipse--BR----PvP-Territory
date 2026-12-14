local BPLib = require "ApocalipseBR_BPLib"
local owner = "Apoc_PvP_territory_system"
local Queue = { jobs = BPLib.Jobs.forMod(owner) }
local listeners = {}

local function configureBudget() BPLib.Jobs.setTickBudget(2) end
if isClient() then
    configureBudget()
    Events.OnInitGlobalModData.Add(configureBudget)
end

function Queue.onData(key, handler)
    local callbacks = listeners[key] or {}
    listeners[key] = callbacks
    callbacks[#callbacks + 1] = handler
end

function Queue.onCommand(module, command, handler)
    BPLib.Commands.onServerCommand(module, command, handler, owner)
end

function Queue.latest(key, handler)
    return BPLib.Coalesce.latest(key, handler, 0, owner)
end

Events.OnReceiveGlobalModData.Add(function(key, data)
    local callbacks = listeners[key]
    if not callbacks then return end
    Queue.latest(key, function()
        for _, callback in ipairs(callbacks) do callback(data) end
    end)
end)

return Queue
