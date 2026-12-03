local C=require("scripts.constants")
local G=require("scripts.geometry")
local I=require("scripts.inventory")
local R=require("scripts.registry")
local F=require("scripts.factory")
local Categories=require("scripts.categories")
local Tools=require("scripts.train-tools")
local Obstacles=require("scripts.obstacles")
local W={}
local next_ghost
-- W.motion runs every tick while the train approaches its anchor. Looking up
-- the next ghost and asking the engine can_place_entity on every tick is what
-- made a moving train tank the frame rate. Both answers are stable until the
-- ghost is built, the anchor changes or something is placed under it, so keep
-- them for a short while and re-check for real in build(), which is the only
-- place that acts on them.
local NEXT_TTL=30
local PLACE_TTL=30
local directions={defines.rail_direction.front,defines.rail_direction.back}
local function forget(d)
 d.next_option=nil;d.next_place=nil;d.next_joint=nil
end
local function joint_for(d)
 local cached=d.next_joint
 if cached and cached.rail==d.anchor and cached.direction==d.direction then return cached.position end
 local ending=d.anchor and d.anchor.valid and d.anchor.get_rail_end(d.direction)
 local position=ending and ending.location.position
 d.next_joint={rail=d.anchor,direction=d.direction,position=position}
 return position
end
local function option_for(d,rail,direction)
 local cached=d.next_option
 if cached and cached.rail==rail and cached.direction==direction and
  cached.force==d.force_index and cached.surface==d.surface_index and
  game.tick-cached.tick<=NEXT_TTL then
  local option=cached.option
  if not option then return end
  local record=option.record
  if record and record.entity.valid and Categories.allowed(d,record.entity.ghost_name) then
   local owner=storage.ct.claims[record.id]
   if not owner or owner==d.id then return option end
  end
 end
 local option=next_ghost(d,rail,direction)
 d.next_option={rail=rail,direction=direction,force=d.force_index,surface=d.surface_index,
  tick=game.tick,option=option}
 return option
end
local function placeable(d,record)
 local cached=d.next_place
 if cached and cached.record==record and game.tick-cached.tick<=PLACE_TTL then return cached.ok end
 local ok=Obstacles.can_place(d,record.entity)
 d.next_place={record=record,tick=game.tick,ok=ok}
 return ok
end
local connections={defines.rail_connection_direction.straight,defines.rail_connection_direction.left,defines.rail_connection_direction.right}
local function train(d) return d.head and d.head.valid and d.head.train end
local function guard(callback)
 storage.ct.mutating=true
 local ok,result=pcall(callback)
 storage.ct.mutating=false
 if not ok then error(result) end
 return result
end
function W.fleet_limit(d)
 if not F.conflict(d) then return false end
 W.pause(d)
 d.state="fleet-limit"
 for _,field in ipairs{"head","wagon","rear"} do
  local entity=d[field]
  local current=entity and entity.valid and entity.train
  if current and #current.passengers==0 then current.manual_mode=true;current.speed=0 end
 end
 return true
end
-- station: target the depot stop by name instead of its rail, so the train
-- overview shows the station rather than coordinates. Only valid when the
-- train arrives in the stop's own direction.
local function drive(d,rail,direction,arrival,station)
 if W.fleet_limit(d) then return false end
 forget(d)
 if not (rail and rail.valid and F.valid(d)) then F.damage(d);return false end
 if arrival=="build" then
  local option=next_ghost(d,rail,direction)
  if option and not Obstacles.can_place(d,option.record.entity) then return W.obstructed(d) end
 end
 local t=train(d)
 guard(function()
  local record={temporary=false,wait_conditions={{type="time",compare_type="and",ticks=100000}}}
  if station and station.valid then record.station=station.backer_name
  else record.rail=rail;record.rail_direction=direction end
  t.schedule={current=1,records={record}}
  t.manual_mode=false
 end)
 d.auto_controlled=true;d.state="travelling";d.arrival=arrival;d.destination=rail;d.command_tick=game.tick
 return true
end
function W.home(d,reason)
 if W.fleet_limit(d) then return false end
 local goals=F.home_goals(d)
 if #goals==0 then F.damage(d);return false end
 d.return_reason=reason or "home"
 local result=game.train_manager.request_train_path{train=train(d),goals=goals,steps_limit=16384}
 if not result.found_path then
  if (d.return_attempts or 0)>=4 then W.block(d,"no-path","return");return false end
  -- Ask the engine for the straight rails around the train and keep those it
  -- already travelled: reading every visited rail (thousands on a big base)
  -- froze the game each time the train looked for a place to reverse.
  local head=d.head.position
  local force=game.forces[d.force_index]
  local rails
  for _,radius in ipairs{96,256} do
   rails={}
   for _,rail in pairs(d.head.surface.find_entities_filtered{position=head,radius=radius,type="straight-rail",force=force}) do
    local number=rail.unit_number
    if d.visited[number] then
     local p=rail.position
     rails[#rails+1]={rail=rail,distance=(p.x-head.x)^2+(p.y-head.y)^2,number=number}
    end
   end
   if #rails>=8 then break end
  end
  table.sort(rails,function(a,b)
   if a.distance~=b.distance then return a.distance<b.distance end
   return a.number<b.number
  end)
  local candidates={}
  for i=1,math.min(24,#rails) do
   for _,direction in ipairs(directions) do candidates[#candidates+1]={rail=rails[i].rail,direction=direction} end
  end
  d.return_search={candidates=candidates,cursor=1};d.state="return-search"
  train(d).manual_mode=true;d.auto_controlled=false
  return false
 end
 d.return_attempts=nil;d.blocked_return=nil;d.return_search=nil
 local goal=goals[result.goal_index]
 -- The first goal is the stop's own rail and direction; the mirrored one is not.
 return drive(d,goal.rail,goal.direction,d.return_reason,result.goal_index==1 and d.stop or nil)
end
function W.search_return(d)
 if train(d).speed~=0 or storage.ct.path_budget<=0 then return end
 local search=d.return_search
 local candidate=search and search.candidates[search.cursor]
 if not candidate then d.return_search=nil;W.block(d,"no-path","return");return end
 search.cursor=search.cursor+1
 if not candidate.rail.valid then return end
 local goals=F.home_goals(d)
 if #goals==0 then F.damage(d);return end
 storage.ct.path_budget=storage.ct.path_budget-1
 local reverse=game.train_manager.request_train_path{starts={{rail=candidate.rail,direction=1-candidate.direction}},goals=goals,steps_limit=8192}
 if not reverse.found_path then return end
 local first=game.train_manager.request_train_path{train=train(d),goals={candidate},return_path=true,steps_limit=8192}
 if not first.found_path or first.total_length<30 then return end
 d.return_attempts=(d.return_attempts or 0)+1;d.return_search=nil
 drive(d,candidate.rail,candidate.direction,"retreat")
end
function W.pause(d)
 Tools.clear(d)
 forget(d)
 d.filters_pending=nil
 d.enabled=false;d.auto_controlled=false;d.return_search=nil;d.return_attempts=nil;d.blocked_return=nil
 local t=train(d)
 if t then t.manual_mode=true end
 F.release_claims(d)
 d.task=nil;d.resume_anchor=nil;d.sweep=nil;d.state="paused"
end
local blocked_states={contact=true,obstacle=true,["no-path"]=true,placement=true}
function W.block(d,state,message)
 forget(d)
 d.blocked_return=message=="return" and d.return_reason or nil
 d.state=state;d.message=message;d.retry_at=game.tick+300
 F.release_claims(d)
 local t=train(d)
 if t and t.speed==0 then t.manual_mode=true;d.auto_controlled=false end
end
function W.obstructed(d)
 local t=train(d)
 if t and (#t.passengers>0 or (t.manual_mode and t.speed~=0)) then W.pause(d);return false end
 if t then guard(function()
  t.manual_mode=true
  if t.valid then t.speed=0 end
 end) end
 if not F.valid(d) then F.damage(d);return false end
 d.auto_controlled=false
 Tools.clear(d)
 W.block(d,"obstacle","obstacle")
 return false
end
function W.start(d)
 if W.fleet_limit(d) then return end
 if not F.valid(d) then F.damage(d);return end
 forget(d)
 d.enabled=true;d.auto_controlled=false;d.retry_at=nil;d.message=nil;d.return_search=nil;d.return_attempts=nil;d.blocked_return=nil;d.frontier_checked=0;d.frontier_anchor=1
 d.state=F.at_home(d) and "loading" or "idle"
 d.frontier_obstructed=nil;d.sweep=nil;d.swept_revision=nil
 if not Categories.any(d) then d.state="no-categories" end
end
function W.set_category(d,name,enabled)
 if C.targets[name]==nil or type(enabled)~="boolean" then return end
 Categories.initialize(d)
 if d.categories[name]==enabled then return end
 local running=d.enabled
 if running then W.pause(d) else F.release_claims(d);d.task=nil;d.resume_anchor=nil end
 forget(d)
 d.categories[name]=enabled
 d.missing=nil;d.refill_mode=nil;d.arrival=nil;d.destination=nil;d.accessory=nil
 d.path_retry=nil;d.next_dispatch=game.tick;d.discovery=nil;d.discovery_revision=nil;d.sweep=nil;d.swept_revision=nil
 d.frontier_checked=0;d.frontier_anchor=1;d.frontier_revision=nil
 for id in pairs(d.pending) do
  local record=storage.ct.ghosts[id]
  if not (record and record.entity.valid and Categories.allowed(d,record.entity.ghost_name)) then d.pending[id]=nil end
 end
 storage.ct.policy_cursor=1
 R.invalidate_reserved()
 d.filters_pending=running
 if running then d.enabled=true;d.state="filter-change" end
end
local function add_pending(d,record,rail,permit)
 if record and Categories.allowed(d,record.entity.ghost_name) and not d.pending[record.id] then
  d.pending[record.id]={id=record.id,rail=rail,permit=permit};d.accessory_wait=nil
 end
end
function W.visit(d,rail,discover_only)
 if not (rail and rail.valid) then return end
 if not discover_only then
  local number=rail.unit_number
  if not d.visited[number] then
   d.visited_order=d.visited_order or {}
   d.visited_order[#d.visited_order+1]=number
  end
  d.visited[number]=rail
  -- The network walk relies on the registry, already fed by events and scans.
  local p=rail.position
  for _,ghost in pairs(rail.surface.find_entities_filtered{area={{p.x-12,p.y-12},{p.x+12,p.y+12}},type="entity-ghost",ghost_name=C.ghost_names}) do
   R.register(ghost)
  end
 end
 for _,direction in ipairs(directions) do
  local ending=rail.get_rail_end(direction)
  local locations={
   {ending.out_signal_location,direction},
   {ending.in_signal_location,1-direction},
   {ending.alternative_out_signal_location,direction},
   {ending.alternative_in_signal_location,1-direction}
  }
  for _,pair in ipairs(locations) do
   local p=pair[1]
   if p then
    for _,name in ipairs{"rail-signal","rail-chain-signal"} do
     add_pending(d,R.lookup(d.force_index,d.surface_index,name,p.position,p.direction),rail,pair[2])
    end
   end
  end
 end
 if rail.type=="straight-rail" then
  local p=rail.position
  local slots
  if rail.direction==defines.direction.north or rail.direction==defines.direction.south then
   slots={{x=p.x+2,y=p.y,direction=defines.direction.north},{x=p.x-2,y=p.y,direction=defines.direction.south}}
  elseif rail.direction==defines.direction.east or rail.direction==defines.direction.west then
   slots={{x=p.x,y=p.y+2,direction=defines.direction.east},{x=p.x,y=p.y-2,direction=defines.direction.west}}
  end
  for _,slot in ipairs(slots or {}) do
   add_pending(d,R.lookup(d.force_index,d.surface_index,"train-stop",slot,slot.direction),rail,nil)
  end
 end
end
local function discover_accessories(d)
 local filtered=false;local accessories=false
 for name in pairs(C.targets) do
  if not Categories.allowed(d,name) then filtered=true
  elseif C.accessory_types[name] then accessories=true end
 end
 if not (filtered and accessories) then return end
 -- Starts from the accessory ghosts the registry already knows, never from a
 -- walk of the whole network: the cost follows the number of planned signals
 -- and stops, not the size of the railway. A ghost whose rail cannot be
 -- reached is dropped later, when no path leads to it. Restarted only for new
 -- accessory ghosts, at most every ten seconds, plus a safety pass every five
 -- minutes for rails that robots built under existing ghosts.
 local revision=storage.ct.accessory_revision or 0
 local since=d.discovery_tick and game.tick-d.discovery_tick or 600
 if d.discovery and not d.discovery.ids then d.discovery=nil end
 if not d.discovery and since>=600 and (d.discovery_revision~=revision or since>=18000) then
  local ids,live={},{}
  local accessories=storage.ct.accessories or {}
  for _,id in ipairs(accessories) do
   local record=storage.ct.ghosts[id]
   if record and not record.rail then
    live[#live+1]=id
    if record.owner==d.force_index and record.surface==d.surface_index and not d.pending[id] then ids[#ids+1]=id end
   end
  end
  storage.ct.accessories=live
  table.sort(ids)
  d.discovery={ids=ids,cursor=1,revision=revision,seen={}}
 end
 local scan=d.discovery
 if not scan then return end
 local force=game.forces[d.force_index]
 for _=1,4 do
  local id=scan.ids[scan.cursor]
  if not id then
   d.discovery_revision=scan.revision;d.discovery_tick=game.tick;d.discovery=nil;d.next_dispatch=game.tick
   return
  end
  scan.cursor=scan.cursor+1
  local record=storage.ct.ghosts[id]
  local ghost=record and record.entity
  if ghost and ghost.valid and not d.pending[id] and Categories.allowed(d,ghost.ghost_name) then
   -- Signals sit beside a rail end and stops two tiles from their rail; six
   -- tiles also covers the centre of long curves.
   local p=ghost.position
   for _,rail in pairs(ghost.surface.find_entities_filtered{area={{p.x-6,p.y-6},{p.x+6,p.y+6}},type=C.track_types,force=force}) do
    if not scan.seen[rail.unit_number] then scan.seen[rail.unit_number]=true;W.visit(d,rail,true) end
   end
  end
 end
end
local function claim(d,id)
 local owner=storage.ct.claims[id]
 if owner and owner~=d.id and storage.ct.depots[owner] then return false end
 storage.ct.claims[id]=d.id;return true
end
next_ghost=function(d,rail,direction)
 if not Categories.allowed(d,"rail") then return end
 local options={}
 for _,ext in ipairs(rail.get_rail_end(direction).get_rail_extensions("rail")) do
  if C.rail_types[ext.name] and Categories.allowed(d,ext.name) then
   local record=R.lookup(d.force_index,d.surface_index,ext.name,ext.position,ext.direction)
   if record and (not storage.ct.claims[record.id] or storage.ct.claims[record.id]==d.id) then
    options[#options+1]={record=record,extension=ext}
   end
  end
 end
 table.sort(options,function(a,b)
  if (a.record.id==d.task)~=(b.record.id==d.task) then return a.record.id==d.task end
  return a.record.key<b.record.key
 end)
 return options[1]
end
-- At home the tank is already as full as the stock allows, so the trip is attempted anyway.
local function refuel_first(d,target)
 if F.at_home(d) or not I.trip_short(d,target) then return false end
 W.home(d,"refill")
 return true
end
-- Spread over several worker ticks: one find per visited rail froze the game on large networks.
local function sweep_visited(d)
 local sweep=d.sweep
 if not sweep then
  local revision=storage.ct.accessory_revision or 0
  local since=d.swept_tick and game.tick-d.swept_tick or 600
  if since<600 or (d.swept_revision==revision and since<18000) then return false end
  if not d.visited_order then
   local order={}
   for number in pairs(d.visited) do order[#order+1]=number end
   d.visited_order=order
  end
  sweep={order=d.visited_order,cursor=1,revision=revision};d.sweep=sweep
 end
 for _=1,16 do
  local number=sweep.order[sweep.cursor]
  if number==nil then d.sweep=nil;d.swept_revision=sweep.revision;d.swept_tick=game.tick;return false end
  sweep.cursor=sweep.cursor+1
  local rail=d.visited[number]
  if rail and rail.valid then W.visit(d,rail) end
 end
 return true
end
local function settle(d)
 if next(d.pending) then d.state="accessories"
 elseif not F.at_home(d) then W.home(d,"home")
 else d.next_dispatch=game.tick+300 end
end
local function dispatch(d)
 if not Categories.allowed(d,"rail") then return false end
 if game.tick<(d.path_retry or 0) then return false end
 if storage.ct.path_budget<=0 then return nil end
 local ids,revision=R.frontier_ids(d.force_index,d.surface_index)
 if #ids==0 then return false end
 if d.frontier_revision~=revision then
  d.frontier_revision=revision;d.frontier_checked=0;d.frontier_anchor=1;d.frontier_obstructed=nil
 end
 if d.frontier_total~=#ids then d.frontier_total=#ids;d.frontier_checked=0;d.frontier_anchor=1 end
 local candidates,goals={},{}
 local processed=0
 while processed<32 and (d.frontier_checked or 0)<#ids and #goals<16 do
  if d.frontier_cursor>#ids then d.frontier_cursor=1 end
  local id=ids[d.frontier_cursor]
  local record=storage.ct.ghosts[id];local frontier=storage.ct.frontiers[id]
  local eligible=record and record.entity.valid and record.owner==d.force_index and record.surface==d.surface_index and frontier and
   (not storage.ct.claims[id] or storage.ct.claims[id]==d.id)
  if eligible and not Categories.allowed(d,record.entity.ghost_name) then eligible=false end
  if eligible and not Obstacles.can_place(d,record.entity) then d.frontier_obstructed=true;eligible=false end
  local index=d.frontier_anchor or 1
  if eligible then
   while index<=#frontier.anchors and #goals<16 do
    local a=frontier.anchors[index];index=index+1
    if a.rail.valid then
     goals[#goals+1]={rail=a.rail,direction=a.direction}
     candidates[#candidates+1]={id=id,rail=a.rail,direction=a.direction}
    end
   end
  end
  if not eligible or index>#frontier.anchors then
   d.frontier_cursor=d.frontier_cursor+1;d.frontier_anchor=1
   d.frontier_checked=(d.frontier_checked or 0)+1;processed=processed+1
  else d.frontier_anchor=index;break end
 end
 local complete=d.frontier_checked>=#ids
 local obstructed=d.frontier_obstructed
 if complete then d.frontier_checked=0;d.frontier_anchor=1 end
 if #goals==0 then
  if complete then
   d.frontier_obstructed=nil
   if obstructed then W.obstructed(d);return nil end
   return false
  end
  return nil
 end
 storage.ct.path_budget=storage.ct.path_budget-1
 local result=game.train_manager.request_train_path{train=train(d),goals=goals,return_path=false,steps_limit=8192}
 if not result.found_path then
  if complete then d.path_retry=game.tick+300;return false end
  return nil
 end
 d.frontier_checked=0;d.frontier_anchor=1;d.path_retry=nil
 d.frontier_obstructed=nil
 local chosen=candidates[result.goal_index]
 if refuel_first(d,chosen.rail.position) then return nil end
 if not claim(d,chosen.id) then return nil end
 d.anchor=chosen.rail;d.direction=chosen.direction;d.task=chosen.id
 W.visit(d,d.anchor)
 return drive(d,d.anchor,d.direction,"build")
end
local function native_exit(d,full)
 return game.train_manager.request_train_path{train=train(d),goals=F.home_goals(d),return_path=full,steps_limit=16384}
end
local function signal_safe(d,job,moving)
 if not job.permit then return true end
 local record=storage.ct.ghosts[job.id or d.accessory]
 local paired=record and record.entity.valid and G.paired_signal(job.rail,record.entity,game.forces[d.force_index])
 if (d.state=="build" or (d.state=="travelling" and d.arrival=="build")) and R.has_frontier(d.force_index,d.surface_index) then
  -- An unpaired signal can make its whole unfinished segment one-way.
  if not paired then return false end
 end
 -- Reconstructing the path home is too expensive to do while the train is rolling.
 if moving then return true end
 local function allows(result)
 if not result.found_path then return false end
 for index,rail in ipairs(result.path or {}) do
  if rail==job.rail then
   local next_rail=result.path[index+1]
   if not next_rail then return true end
   local needed
   for _,direction in ipairs(directions) do
    for _,connection in ipairs(connections) do
     if rail.get_connected_rail{rail_direction=direction,rail_connection_direction=connection}==next_rail then needed=direction end
    end
   end
   if needed==nil or needed==job.permit then return true end
   return paired or false
  end
 end
 return true
 end
 if not allows(native_exit(d,true)) then return false end
 if (d.state=="build" or (d.state=="travelling" and d.arrival=="build")) and d.anchor and d.anchor.valid then
  local starts={}
  for _,goal in ipairs(F.home_goals(d)) do
   for _,direction in ipairs(directions) do starts[#starts+1]={rail=goal.rail,direction=direction} end
  end
  if #starts==0 then return false end
  local approach=game.train_manager.request_train_path{starts=starts,goals={{rail=d.anchor,direction=d.direction}},return_path=true,steps_limit=16384}
  if not allows(approach) then return false end
 end
 return true
end
local finish_accessory
local function accessory(d)
 local candidates={}
 local earliest
 for id,job in pairs(d.pending) do
  local record=storage.ct.ghosts[id]
  if not (record and record.entity.valid and job.rail.valid and Categories.allowed(d,record.entity.ghost_name)) then d.pending[id]=nil
  elseif job.retry and game.tick<job.retry then earliest=math.min(earliest or job.retry,job.retry)
  elseif not storage.ct.claims[id] or storage.ct.claims[id]==d.id or not storage.ct.depots[storage.ct.claims[id]] then
   local position=record.entity.position
   candidates[#candidates+1]={id=id,job=job,distance=math.min(G.distance(position,d.head.position),G.distance(position,d.rear.position)),contact=G.side_contact(d.head,position) or G.side_contact(d.rear,position)}
  end
 end
 table.sort(candidates,function(a,b)
  if a.contact~=b.contact then return a.contact end
  if a.distance~=b.distance then return a.distance<b.distance end
  return a.id<b.id
 end)
 if #candidates==0 then
  if earliest then d.accessory_wait=earliest;return nil end
  return false
 end
 d.accessory_wait=nil
 local first=candidates[1]
 if first.contact and train(d).speed==0 and claim(d,first.id) then
  d.accessory=first.id;d.state="accessory";finish_accessory(d)
  return true
 end
 if storage.ct.path_budget<=0 then return nil end
 local goals,choices={},{}
 for i=1,math.min(8,#candidates) do
  local candidate=candidates[i]
  for _,direction in ipairs(directions) do
   goals[#goals+1]={rail=candidate.job.rail,direction=direction}
   choices[#choices+1]=candidate
  end
 end
 storage.ct.path_budget=storage.ct.path_budget-1
 local path=game.train_manager.request_train_path{train=train(d),goals=goals,shortest_path=true,steps_limit=8192}
 if not path.found_path then
  for i=1,math.min(8,#candidates) do candidates[i].job.retry=game.tick+300 end
  return nil
 end
 local chosen=choices[path.goal_index]
 if refuel_first(d,chosen.job.rail.position) then return nil end
 if not claim(d,chosen.id) then return nil end
 d.accessory=chosen.id
 local goal=goals[path.goal_index]
 return drive(d,goal.rail,goal.direction,"accessory")
end
local function refill_rails(d)
 d.resume_anchor=d.anchor;d.resume_direction=d.direction;d.refill_mode="rails"
 W.home(d,"refill")
end
-- Removing obstacles or filling a tile is paid work like a rail: one step, then retry.
local function clear_step(d,ghost,contact)
 local done,why=Obstacles.clear(d,ghost)
 if done then d.cleared=(d.cleared or 0)+1;Tools.pulse(d,contact);return end
 if why=="materials" or why=="full" then refill_rails(d) else W.obstructed(d) end
end
local function build(d)
 if I.low_fuel(d) then refill_rails(d);return end
 if not (d.anchor and d.anchor.valid) then d.task=nil;d.state="idle";return end
 local option=next_ghost(d,d.anchor,d.direction)
 if not option then
  forget(d)
  if d.task then storage.ct.claims[d.task]=nil end
  d.task=nil;d.state="idle";d.next_dispatch=game.tick+30
  return
 end
 if not Obstacles.can_place(d,option.record.entity) then W.obstructed(d);return end
 local ending=d.anchor.get_rail_end(d.direction)
 local contact=G.rail_contact(d.head,ending.location.position) or G.rail_contact(d.rear,ending.location.position)
 if not contact then
  W.block(d,"contact","rail");return
 end
 if not claim(d,option.record.id) then d.state="idle";return end
 d.task=option.record.id
 local ghost=option.record.entity
 if C.elevated_types[ghost.ghost_name] and not Obstacles.placeable(d,ghost) then
  -- One support per step; the rail is retried on the next worker tick.
  local support=Obstacles.supports(d,ghost)[1]
  if not (support and Categories.allowed(d,C.support)) then W.obstructed(d);return end
  if not Obstacles.placeable(d,support) then clear_step(d,support,contact);return end
  local built,why=I.revive(d,support)
  if built then Tools.pulse(d,contact);return end
  if why=="materials" then refill_rails(d) else W.obstructed(d) end
  return
 end
 if not Obstacles.placeable(d,ghost) then clear_step(d,ghost,contact);return end
 local real,reason=I.revive(d,ghost)
 if not real then
  if reason=="materials" then refill_rails(d)
  else W.block(d,"obstacle","obstacle") end
  return
 end
 Tools.pulse(d,contact)
 R.unregister(option.record.id)
 forget(d)
 local direction=G.find_end(real,option.extension.goal)
 if not direction then W.block(d,"contact","rail");return end
 W.visit(d,real);R.from_rail(real)
 d.anchor=real;d.direction=direction;d.task=nil
 drive(d,real,direction,"build")
end
finish_accessory=function(d,moving)
 if I.low_fuel(d) then
  if not moving then d.refill_mode="accessories";W.home(d,"refill") end
  return
 end
 local id=d.accessory;local record=storage.ct.ghosts[id];local job=d.pending[id]
 if not (record and record.entity.valid and job and job.rail.valid and Categories.allowed(d,record.entity.ghost_name)) then d.pending[id]=nil;storage.ct.claims[id]=nil;d.state="accessories";return end
 if not (G.side_contact(d.head,record.entity.position) or G.side_contact(d.rear,record.entity.position)) then
  job.retry=game.tick+1800;storage.ct.claims[id]=nil;d.state="accessories";d.message="accessory-contact";return
 end
 if not signal_safe(d,job,moving) then
  job.retry=game.tick+1800;storage.ct.claims[id]=nil;d.state="accessories";d.message="return";return
 end
 -- Signals and stops planned over water or a tree are cleared like rails, one
 -- step per call; the accessory is retried on the next one.
 if not Obstacles.placeable(d,record.entity) and Obstacles.clearance(d,record.entity) then
  local done,why=Obstacles.clear(d,record.entity)
  if done then d.cleared=(d.cleared or 0)+1;return end
  if why=="materials" or why=="full" then
   if moving then job.retry=game.tick+300 else d.refill_mode="accessories";W.home(d,"refill") end
  else job.retry=game.tick+1800;d.state="accessories" end
  return
 end
 local real,reason=I.revive(d,record.entity)
 if not real then
  if reason=="materials" then
   if moving then job.retry=game.tick+300 else d.refill_mode="accessories";W.home(d,"refill") end
  else job.retry=game.tick+1800;d.state="accessories" end
  return
 end
 if real.type=="train-stop" then
  if real.connected_rail~=job.rail then W.block(d,"contact","stop-binding");return end
 else
  local correct=false
  for _,rail in ipairs(real.get_connected_rails()) do if rail==job.rail then correct=true end end
  if not correct then W.block(d,"contact","signal-binding");return end
 end
 R.unregister(id);d.pending[id]=nil;d.accessory=nil;d.state="accessories"
 local exit=native_exit(d,false)
 if not exit.found_path then W.block(d,"no-path","return") end
end
local function pass_accessory(d)
 local chosen
 for id,job in pairs(d.pending) do
  local record=storage.ct.ghosts[id]
  if record and record.entity.valid and Categories.allowed(d,record.entity.ghost_name) and job.rail.valid and (not job.retry or game.tick>=job.retry) and
   (not storage.ct.claims[id] or storage.ct.claims[id]==d.id) and
   (G.side_contact(d.head,record.entity.position) or G.side_contact(d.rear,record.entity.position)) and (not chosen or id<chosen) then chosen=id end
 end
 if not chosen then return end
 local state,accessory=d.state,d.accessory
 claim(d,chosen);d.accessory=chosen
 local missing=d.missing
 finish_accessory(d,true)
 if d.state==state or d.state=="accessories" then d.state=state;d.accessory=accessory;d.missing=missing end
end
function W.motion(d)
 if not (d.enabled and d.auto_controlled and d.state=="travelling" and
  (d.arrival=="build" or d.arrival=="accessory") and F.valid(d)) then return end
 local t=train(d)
 if t.manual_mode or #t.passengers>0 then W.pause(d);return end
 if W.fleet_limit(d) then return end
 if d.arrival=="build" and d.anchor and d.anchor.valid then
  local joint=joint_for(d)
  local near=joint and math.min(G.distance(d.head.position,joint),G.distance(d.rear.position,joint))<144
  if not near then
   if game.tick%10==0 then
    local option=option_for(d,d.anchor,d.direction)
    if option and not placeable(d,option.record) then W.obstructed(d) end
   end
   return
  end
  local option=option_for(d,d.anchor,d.direction)
  if option and not placeable(d,option.record) then W.obstructed(d);return end
  if math.abs(t.speed)>C.work_speed then t.speed=t.speed<0 and -C.work_speed or C.work_speed end
  if t.speed~=0 and option and (G.rail_contact(d.head,joint) or G.rail_contact(d.rear,joint)) then build(d) end
 end
end
function W.tick(d)
 if d.pending_removal then F.withdraw(d,d.refund);return end
 if W.fleet_limit(d) then return end
 if not F.valid(d) then F.damage(d);return end
 local t=train(d);d.train_id=t.id
 if #t.passengers>0 then if d.enabled then W.pause(d) end;return end
 if F.at_home(d) then
  local empty=I.unload_burnt(d)
  if not empty and d.enabled and d.state=="idle" then d.state="loading" end
 end
 if not d.enabled then return end
 if d.filters_pending then
  if t.speed~=0 then return end
  d.filters_pending=nil;W.start(d)
 end
 if not Categories.any(d) then d.state="no-categories";return end
 discover_accessories(d)
 if d.auto_controlled==nil then d.auto_controlled=d.state=="travelling" or d.state=="build" or d.state=="accessory" or d.state=="accessories" end
 if d.auto_controlled and t.manual_mode then W.pause(d);return end
 if d.auto_controlled and t.speed~=0 and (d.state=="build" or (d.state=="travelling" and (d.arrival=="build" or d.arrival=="accessory"))) then
  pass_accessory(d)
  if d.state~="travelling" and d.state~="build" then return end
 end
 if blocked_states[d.state] then
  if not d.retry_at then W.block(d,d.state,d.message) end
  if game.tick>=d.retry_at then
   d.retry_at=nil;d.task=nil;d.path_retry=nil;d.next_dispatch=game.tick
   if d.blocked_return then
    local reason=d.blocked_return;d.blocked_return=nil;W.home(d,reason)
   else d.state="idle" end
  end
  return
 end
 if d.state=="travelling" then
  if game.tick-d.command_tick<20 or t.speed~=0 then return end
  if t.state==defines.train_state.no_path or t.state==defines.train_state.path_lost then
   W.block(d,"no-path",(d.arrival=="home" or d.arrival=="refill" or d.arrival=="retreat") and "return" or "route");return
  end
  if t.state~=defines.train_state.wait_station then return end
  if d.arrival=="build" then d.state="build"
  elseif d.arrival=="accessory" then d.state="accessory"
  elseif d.arrival=="retreat" then W.home(d,d.return_reason)
  elseif d.arrival=="refill" then
   if not F.at_home(d) then W.block(d,"placement","home");return end
   d.refills=(d.refills or 0)+1;d.state="loading"
  else d.state="loading";d.home_idle=true end
 elseif d.state=="return-search" then W.search_return(d)
 elseif d.state=="loading" then
  if not F.at_home(d) then W.home(d,"home");return end
  I.load(d)
  if I.ready(d) then
   if d.refill_mode=="rails" and d.resume_anchor and d.resume_anchor.valid then
    d.refill_mode=nil;drive(d,d.resume_anchor,d.resume_direction,"build");d.resume_anchor=nil
   elseif d.refill_mode=="accessories" then d.refill_mode=nil;d.state="accessories"
   else d.state="idle";d.next_dispatch=game.tick end
  end
 elseif d.state=="build" then build(d)
 elseif d.state=="accessory" then finish_accessory(d)
 elseif d.state=="accessories" then
  local rails=dispatch(d)
  if rails==nil or rails then return end
  if accessory(d)==false then W.home(d,"home");d.next_dispatch=game.tick+300 end
 elseif d.state=="idle" then
  if d.sweep then
   if not sweep_visited(d) then settle(d) end
   return
  end
  if game.tick<(d.next_dispatch or 0) or game.tick<(d.path_retry or 0) then return end
  local dispatched=dispatch(d)
  if dispatched==nil then return end
  if not dispatched then
   if storage.ct.dirty[storage.ct.dirty_head] then d.next_dispatch=game.tick+60;return end
   if not sweep_visited(d) then settle(d) end
  end
 end
end
-- Diagnostic timings of the internal steps, see scripts/profile.lua.
local P=require("scripts.profile")
drive=P.wrap("drive",drive);discover_accessories=P.wrap("discover_accessories",discover_accessories)
next_ghost=P.wrap("next_ghost",next_ghost);sweep_visited=P.wrap("sweep_visited",sweep_visited)
dispatch=P.wrap("dispatch",dispatch);native_exit=P.wrap("native_exit",native_exit)
signal_safe=P.wrap("signal_safe",signal_safe);accessory=P.wrap("accessory",accessory)
build=P.wrap("build",build);finish_accessory=P.wrap("finish_accessory",finish_accessory)
pass_accessory=P.wrap("pass_accessory",pass_accessory)
return W
