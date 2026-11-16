-- Production factory + rank logic + pack facade, asynchronous database double.
local checks, clock, sequence = 0, 36000000, 0
local realPrint = print
local function check(value, message) checks = checks + 1; assert(value, message) end
local function isEmpty(value) for _ in pairs(value) do return false end; return true end
local function copy(value)
    if type(value) ~= 'table' then return value end
    local result = {}; for k,v in pairs(value) do result[k] = copy(v) end; return result
end
local hooks, logs, native, requests, responses, database, revision, tokens
local encoded, payloads, busy, fileWrites, nativeWrites, nativeReads
local lastToken, lastBody
function isServer() return true end
function getTimestampMs() return clock end
function getTimestamp() return clock / 1000 end
function print(value) logs[#logs + 1] = tostring(value) end
local function event(name)
    hooks[name] = {}
    return { Add = function(fn) hooks[name][#hooks[name]+1] = fn end }
end
local function fire(name) for _,fn in ipairs(hooks[name]) do fn() end end
local function simulation() for _=1,60 do fire('OnTick') end end
local function hasLog(part)
    for _,line in ipairs(logs) do if string.find(line, part, 1, true) then return true end end
    return false
end
local function reset(pack, legacy, existing)
    FactionRankPersistence, ApocBREntities = nil, nil
    package.loaded['FactionRankPersistence'], package.loaded['FactionControlRank'], package.loaded['ApocBR/Entities'] = nil,nil,nil
    hooks, logs, requests, responses, tokens, payloads = {}, {}, {}, {}, {}, {}
    encoded, busy, fileWrites, nativeWrites, nativeReads = 0, false, 0, 0, 0
    database, revision, lastToken, lastBody = copy(existing), existing and 1 or 0, nil,nil
    native = { FactionControlRank = legacy, FactionWarZones = {} }
    Events = { OnServerStarted=event('startup'), OnTickEvenPaused=event('paused'),
        OnTick=event('OnTick'), OnInitGlobalModData=event('init') }
    SandboxVars = { FactionWar = { ImportRankFileOnInit = false } }
    function getActivatedMods() return {contains=function(_, id) return pack and id=='APOCALISEBR_PACK' end} end
    ModData = {
        get=function(key) if key=='FactionControlRank' then nativeReads=nativeReads+1 end; return native[key] end,
        add=function(key,value) nativeWrites=nativeWrites+1;native[key]=value end,
        transmit=function() end,
    }
    function getFileReader() error('unexpected file import') end
    function getFileWriter()
        fileWrites=fileWrites+1; return {writeln=function()end,close=function()end}
    end
    ApocBRModEntities = {
        encode=function(value)
            encoded=encoded+1;local key='payload'..encoded;payloads[key]=copy(value);return key
        end,
        decode=function(key) return copy(assert(payloads[key], 'unknown payload')) end,
        newMessageId=function() sequence=sequence+1;return 'mutation'..sequence end,
        documentLoad=function(name)
            sequence=sequence+1;requests[#requests+1]={id=tostring(sequence),kind='load',name=name}
            return {accepted=true,id=tostring(sequence)}
        end,
        documentMutate=function(name,rev,token,ops)
            tokens[#tokens+1]=token
            if busy then return {accepted=false,status='BUSY'} end
            sequence=sequence+1;requests[#requests+1]={id=tostring(sequence),kind='write',revision=rev,token=token,ops=copy(ops)}
            return {accepted=true,id=tostring(sequence)}
        end,
        poll=function() local result=responses;responses={};return result end,
    }
    require 'FactionControlRank'
    return FactionRankPersistence
end
local function respond(status, commitUnknown)
    local req=table.remove(requests,1);assert(req,'missing request')
    local result={id=req.id,status=status or 'OK'}
    if req.kind=='load' then
        if not status then
            result.status=database and 'OK' or 'NOT_FOUND'
            result.revision=tostring(revision);result.records={}
            for _,row in pairs(database or {}) do result.records[#result.records+1]=copy(row) end
        end
    else
        if not status or status=='OK' or commitUnknown then
            if req.token~=lastToken then
                assert(req.revision==tostring(revision),'unexpected revision')
                database=database or {}
                for _,op in ipairs(req.ops) do database[op.collection..':'..op.key]=copy(op) end
                revision=revision+1;lastToken,lastBody=req.token,copy(req.ops)
            else
                check(#req.ops==#lastBody,'replay body size stable')
                for i,op in ipairs(req.ops) do check(op.payload==lastBody[i].payload,'replay payload stable') end
            end
        end
        result.revision=tostring(revision)
    end
    responses[#responses+1]=result;fire('paused');return req
end
local function legacy()
    return {factions={Alpha=20,Beta=0},ranking={},lastUpdatedRealTimeHours=10}
end
local function migrated()
    local P=reset(true,legacy());P.start();respond();respond();return P
end

local P=reset(false,legacy());fire('init');fire('startup')
check(P.isNative() and P.get().factions.Alpha==20,'native selected with legacy scores')
check(#requests==0 and encoded==0,'native never touches database facade')
check(hasLog('NATIVE GLOBAL MODDATA ACTIVE') and hasLog('FactionRankPersistence.md')
    and hasLog('https://github.com/rbm4/apocalipsebr-zomboid-patches.git')
    and hasLog('https://plataforma.apocalipse.cloud/'),'native startup banner and links')
native.FactionWarZones={one={owner='Alpha',ownerPlayerCount=1}}
clock=clock+61000;simulation()
check(P.get().factions.Alpha==25 and fileWrites==1,'native scoring and changed-score export preserved')

P=reset(true,legacy());ApocBRModEntities=nil;P.start()
check(P.get()==nil and hasLog('BLOCKED') and #requests==0,'missing bridge blocks without fallback')

P=reset(true,legacy());P.start()
check(P.get()==nil,'scoring gated during startup read')
respond();check(P.get()==nil and #requests[1].ops==3,'atomic import includes zero score and checkpoint')
local source=native.FactionControlRank
respond();check(P.get().factions.Alpha==20 and P.get().factions.Beta==0,'migration acknowledged')
check(native.FactionControlRank==source and nativeWrites==0,'migration leaves native recovery copy untouched')
check(hasLog('MIGRATION COMMITTED'),'migration terminal log')

-- Re-start with SQL records and higher native scores: SQL wins without native read.
local savedDatabase,savedPayloads=copy(database),copy(payloads)
P=reset(true,{factions={Alpha=9999}},savedDatabase);payloads=savedPayloads
P.start();respond()
check(P.get().factions.Alpha==20 and nativeReads==0 and #requests==0,'existing SQL skips native import completely')
local before=encoded
for _=1,100 do fire('paused') end
simulation()
check(encoded==before and #requests==0,'idle ticks neither serialize nor write')
for i=1,3000 do P.get().factions['History'..i]=i end
native.FactionWarZones={one={owner='Alpha',ownerPlayerCount=1},two={owner='Alpha',ownerPlayerCount=0}}
clock=clock+61000;simulation()
check(#requests==1 and #requests[1].ops==2 and encoded-before==2,'one changed faction plus checkpoint independent of 3000 unrelated factions')
check(nativeWrites==0 and fileWrites==0,'SQL gameplay does not persist native rank or text files')
check(P.get()==nil,'new scoring gated until current batch acknowledgment')
respond();check(P.get().factions.Alpha==26,'multiple zones coalesced into one faction record')
check(payloads[database['meta:checkpoint'].payload].lastUpdatedRealTimeHours==P.get().lastUpdatedRealTimeHours,'checkpoint committed with score')

-- Ambiguous committed write must reuse immutable body and token.
P=migrated();local root=P.get();root.factions.Alpha=30;root.lastUpdatedRealTimeHours=11
P.commit({Alpha=true});local token=requests[1].token
respond('OUTCOME_UNKNOWN',true);check(P.get()==nil,'unknown outcome stays gated')
clock=clock+5000;fire('paused');check(requests[1].token==token,'ambiguous commit retries same token')
respond();check(P.get().factions.Alpha==30 and revision==2,'ambiguous replay does not double commit')

P=migrated();busy=true;P.get().factions.Alpha=44;P.commit({Alpha=true})
check(P.get()==nil and #requests==0,'immediate BUSY callback handled')
local attemptsBefore=#tokens;for _=1,20 do fire('paused') end
check(#tokens==attemptsBefore,'BUSY does not spin every tick')
busy=false;clock=clock+5000;fire('paused');respond()
check(P.get().factions.Alpha==44 and tokens[#tokens]==tokens[#tokens-1],'BUSY retry retains logical mutation')

P=reset(true,legacy());P.start();respond('SCHEMA_ERROR')
check(P.get()==nil and hasLog('BLOCKED') and nativeWrites==0,'schema failure never falls back')
P=reset(true,legacy());P.start()
for _=1,5 do respond('UNAVAILABLE');clock=clock+5000;fire('paused') end
check(P.get()==nil and #requests==0 and hasLog('RETRY LIMIT'),'startup retries bounded')

P=reset(true,{factions={},lastUpdatedRealTimeHours=0});P.start();respond()
check(#requests[1].ops==1,'empty migration writes initialization evidence')
respond();check(P.get()~=nil,'empty migration ready')
savedDatabase,savedPayloads=copy(database),copy(payloads)
P=reset(true,legacy(),savedDatabase);payloads=savedPayloads;P.start();respond()
check(isEmpty(P.get().factions) and nativeReads==0,'empty SQL document does not reimport legacy later')

P=reset(true,legacy());P.start();respond()
local winning={collection='meta',key='checkpoint',payload=ApocBRModEntities.encode({version=1,lastUpdatedRealTimeHours=12})}
database={['meta:checkpoint']=winning};revision=1
respond('CONFLICT');clock=clock+5000;fire('paused');respond()
check(P.get().lastUpdatedRealTimeHours==12 and isEmpty(P.get().factions),'migration race reloads winning database instead of merging')

P=migrated();P.get().factions.Beta=1
P.commit({Beta=true});respond('CONFLICT')
check(P.get()==nil and hasLog('BLOCKED'),'runtime conflict blocks instead of overwriting SQL')

P=migrated();busy=true;P.get().factions.Alpha=77;P.commit({Alpha=true})
for _=1,5 do clock=clock+5000;fire('paused') end
check(P.get()==nil and hasLog('RETRY LIMIT') and #tokens==6,'write retries bounded (one import and five write attempts)')

P=reset(true,{factions={Alpha=-1}});P.start();respond()
check(P.get()==nil and hasLog('INVALID LEGACY FACTION') and database==nil,'invalid migration blocked before writing')

P=migrated();local changed={}
for i=1,256 do local key='Faction'..i;P.get().factions[key]=i;changed[key]=true end
P.commit(changed)
check(P.get()==nil and #requests==0 and hasLog('FACTION MUTATION LIMIT'),'oversized transaction refused without partial write')

P=reset(true,legacy(),{});P.start();respond()
check(P.get()==nil and nativeReads==0 and hasLog('INITIALIZATION MARKER MISSING'),'partial SQL state never triggers legacy reimport')

P=migrated();SandboxVars.FactionWar.ImportRankFileOnInit=true
clock=clock+61000;simulation()
check(fileWrites==0 and nativeWrites==0,'SQL mode ignores legacy text import option')

realPrint('Passed '..checks..' faction persistence assertions (production Lua and facade).')
