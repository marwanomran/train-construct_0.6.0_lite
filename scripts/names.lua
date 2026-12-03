-- Station and locomotive names, in the language of the player who placed the
-- depot. Translations arrive asynchronously; an English name is used meanwhile.
-- A name changed by a player is never overwritten.
local C=require("scripts.constants")
local Names={}
local icon="[item="..C.depot.."] "
local defaults={station="Construction depot",train="Construction train"}
local function ours(name,kind)
 if name==nil or name=="" then return true end
 if kind=="station" and name:match("^Construction #%d+$") then return true end
 if name==icon..defaults[kind] then return true end
 local translated=storage.ct.name_results and storage.ct.name_results[kind]
 return translated and translated[name]==true or false
end
local function entities(depot,kind)
 if kind=="station" then return {depot.stop} end
 return {depot.head,depot.rear}
end
local function apply(depot,kind,text,force)
 for _,entity in ipairs(entities(depot,kind)) do
  if entity and entity.valid and (force or ours(entity.backer_name,kind)) then entity.backer_name=text end
 end
end
-- force: a freshly built depot, whose names are still the engine's own.
function Names.default(depot,force)
 for kind,text in pairs(defaults) do apply(depot,kind,icon..text,force) end
 depot.names_pending=true
end
function Names.request(depot,player)
 if not (player and player.valid and player.connected) then return false end
 storage.ct.name_requests=storage.ct.name_requests or {}
 for kind in pairs(defaults) do
  local id=player.request_translation({"ct.name-"..kind})
  if id then storage.ct.name_requests[id]={depot=depot.id,kind=kind} end
 end
 depot.names_pending=nil
 return true
end
-- Existing depots keep any name a player gave them.
function Names.migrate(depot)
 if depot.names_done then return end
 depot.names_done=true
 Names.default(depot)
end
-- Pending depots are named by the first connected player of their force.
-- Also migrates depots saved before names existed: on_configuration_changed
-- does not run when only the scripts change within the same version.
function Names.tick(depot)
 if not depot.names_done then Names.migrate(depot) end
 if not depot.names_pending then return end
 local force=game.forces[depot.force_index]
 local player=force and force.connected_players[1]
 if player then Names.request(depot,player) end
end
function Names.translated(event)
 local requests=storage.ct.name_requests
 local request=requests and requests[event.id]
 if not request then return end
 requests[event.id]=nil
 local depot=storage.ct.depots[request.depot]
 if not (depot and event.translated) then return end
 local text=icon..event.result
 storage.ct.name_results=storage.ct.name_results or {}
 storage.ct.name_results[request.kind]=storage.ct.name_results[request.kind] or {}
 storage.ct.name_results[request.kind][text]=true
 apply(depot,request.kind,text)
end
return Names
