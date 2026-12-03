-- Diagnostic only: "/ct-profile [seconds]" logs the duration of every mod
-- function call to factorio-current.log for a while. Lua has no clock, so
-- each call gets a native profiler printed into the log; the log is then
-- sorted offline. Disabled, a wrapped call costs one table lookup.
local P={}
local function active()
 local state=storage and storage.ct and storage.ct.profile
 return state and game.tick<state.until_tick
end
function P.wrap(label,f)
 if type(f)~="function" then return f end
 return function(...)
  if not active() then return f(...) end
  local profiler=helpers.create_profiler()
  local results=table.pack(f(...))
  profiler.stop()
  local name=label
  if label=="W.tick" or label=="W.motion" then
   local d=...
   name=label..":"..tostring(d and d.state)
  end
  log({"","CT_PROFILE ",game.tick," ",name," ",profiler})
  return table.unpack(results,1,results.n)
 end
end
-- Wraps every function of a module table in place, once.
function P.module(prefix,module)
 if type(module)~="table" or rawget(module,"__ct_profiled") then return module end
 for key,value in pairs(module) do
  if type(value)=="function" then module[key]=P.wrap(prefix.."."..key,value) end
 end
 rawset(module,"__ct_profiled",true)
 return module
end
function P.command(command)
 local seconds=tonumber(command.parameter) or 60
 storage.ct.profile={until_tick=game.tick+math.floor(seconds*60)}
 -- Memory picture, to tell garbage collection pauses from real work.
 local state=storage.ct
 local count=function(t) local n=0 for _ in pairs(t or {}) do n=n+1 end return n end
 local visited=0
 for _,d in pairs(state.depots) do visited=visited+count(d.visited) end
 local scan_rails,scan_points=0,0
 for _,scan in pairs(state.rail_scan or {}) do
  scan_rails=scan_rails+#scan.urgent+#scan.queue
  scan_points=scan_points+#scan.points
 end
 local ok,kb=pcall(collectgarbage,"count")
 log("CT_PROFILE_STATE heap_kb="..tostring(ok and kb or "?").." ghosts="..count(state.ghosts).." ghost_order="..#state.ghost_order..
  " frontiers="..count(state.frontiers).." scan_rails="..scan_rails.." scan_points="..scan_points.." dirty="..#state.dirty..
  " dirty_head="..state.dirty_head.." registrations="..count(state.registrations).." index="..count(state.index).." visited="..visited)
 local player=command.player_index and game.get_player(command.player_index)
 local message="[Construction Train] profiling "..seconds.." s into factorio-current.log"
 if player then player.print(message) else log(message) end
end
return P
