local C = require("scripts.constants")
local G = require("scripts.geometry")
local Categories=require("scripts.categories")
local R = {}
local SCAN_VERSION=2
-- Old versions queued every generated chunk of the whole surface at once and
-- drained two jobs per ten ticks. Mature saves could carry hundreds of
-- thousands of jobs for hours. The replacement walks the built rail network
-- outward from each depot and inspects only the small area around rail ends,
-- a few rails per tick, so the work is paid gradually like a resource scan.
local SCAN_STEPS=4
local SCAN_RADIUS=6
local scan_directions={defines.rail_direction.front,defines.rail_direction.back}
local scan_connections={defines.rail_connection_direction.straight,
 defines.rail_connection_direction.left,defines.rail_connection_direction.right}
-- Rail ghosts are found exactly through the planner extensions. The radius
-- probe only needs the accessories that do not appear as extensions (signals,
-- stops and rail supports). Filtering C.ghost_names also skips prototypes that
-- do not exist in this save (rail-support without elevated rails).
local scan_point_names={}
for _,name in ipairs(C.ghost_names) do
 if not C.rail_types[name] then scan_point_names[#scan_point_names+1]=name end
end
local function data() return storage.ct end
-- Called from R.initialize and from R.tick. The tick path matters when the
-- mod files change without an info.json version bump: Factorio does not fire
-- on_configuration_changed then, so the legacy backlog would otherwise stay in
-- the save forever and no scan would ever be seeded.
local function migrate(state)
 if state.scan_version~=SCAN_VERSION then
  -- Drop the legacy whole-surface backlog: it survived depot removal, save
  -- and load, and kept R.tick busy forever. Rail-end scanning reseeds from
  -- the depots instead.
  state.scan={};state.scan_head=1;state.scan_keys=nil;state.scanned=nil
  state.rail_scan=nil;state.scan_seeded=nil;state.scan_version=SCAN_VERSION
 end
end
function R.initialize()
 storage.ct=storage.ct or {schema_version=1,depots={},ghosts={},ghost_order={},index={},frontiers={},frontier_order={},claims={},components={},policies={},forces={},force_owner={},scan={},scan_head=1,dirty={},dirty_head=1,policy_cursor=1,accessories={}}
 local state=storage.ct
 migrate(state)
 if not state.accessories then
  local live={}
  for id,record in pairs(storage.ct.ghosts or {}) do
   if record and not record.rail then live[#live+1]=id end
  end
  storage.ct.accessories=live
 end
end
local function domain_cache(state,owner,surface)
 state.frontier_domains=state.frontier_domains or {}
 local key=owner..":"..surface
 local cache=state.frontier_domains[key]
 if not cache then
  cache={revision=state.frontier_sequence or 0}
  state.frontier_domains[key]=cache
 end
 return cache
end
-- membership: the ghost entered or left the frontier set. Extra approach
-- rails on an existing ghost only bump the revision so dispatch retries.
local function frontier_changed(record,membership)
 local state=data()
 state.frontier_sequence=(state.frontier_sequence or 0)+1
 if not record then state.frontier_domains=nil;return end
 local cache=domain_cache(state,record.owner,record.surface)
 cache.revision=state.frontier_sequence
 if membership then cache.ids=nil;cache.has=nil end
end
function R.frontier_ids(owner,surface)
 local state=data()
 local cache=domain_cache(state,owner,surface)
 if not cache.ids then
  local ids={}
  for id in pairs(state.frontiers) do
   local record=state.ghosts[id]
   if record and record.owner==owner and record.surface==surface then ids[#ids+1]=id end
  end
  table.sort(ids);cache.ids=ids;cache.has=#ids>0
 end
 return cache.ids,cache.revision
end
function R.has_frontier(owner,surface)
 local state=data()
 local cache=domain_cache(state,owner,surface)
 if cache.has~=nil then return cache.has end
 if cache.ids then cache.has=#cache.ids>0;return cache.has end
 for id in pairs(state.frontiers) do
  local record=state.ghosts[id]
  if record and record.owner==owner and record.surface==surface then cache.has=true;return true end
 end
 cache.has=false
 return false
end
function R.change_domain(record,owner,surface)
 if record.owner==owner and record.surface==surface then return end
 local state=data()
 frontier_changed(record,true)
 if state.index[record.key]==record.id then state.index[record.key]=nil end
 if record.surface~=surface then
  state.frontiers[record.id]=nil
  if record.rail then state.dirty[#state.dirty+1]=record.id end
 end
 record.owner=owner;record.surface=surface
 record.key=G.key(owner,surface,record.entity.ghost_name,record.entity.position,record.entity.direction)
 state.index[record.key]=record.id
 frontier_changed(record,true)
end
function R.track(entity,kind,id)
 local state=data()
 state.registrations=state.registrations or {}
 local number=script.register_on_object_destroyed(entity)
 state.registrations[number]={kind=kind,id=id}
 return number
end
function R.owner(entity)
 return data().force_owner[entity.force.index] or entity.force.index
end
local function domain(owner,surface) return owner..":"..surface end
function R.active(owner,surface) return (data().policies[domain(owner,surface)] or 0)>0 end
function R.invalidate_reserved()
 data().reserved_names=nil
end
function R.reserved(owner,surface,name)
 if not R.active(owner,surface) then return false end
 local state=data()
 local key=domain(owner,surface)
 local names=state.reserved_names and state.reserved_names[key]
 if not names then
  names={}
  state.reserved_names=state.reserved_names or {}
  state.reserved_names[key]=names
  for _,depot in pairs(state.depots) do
   if depot.force_index==owner and depot.surface_index==surface and depot.bot_enabled then
    for item in pairs(C.targets) do
     if Categories.allowed(depot,item) then names[item]=true end
    end
   end
  end
 end
 return names[Categories.key(name)]==true
end
function R.technical(owner)
 local state=data()
 local force=state.forces[owner] and game.forces[state.forces[owner]]
 if not force then
  force=game.forces["ct-reserved-"..owner] or game.create_force("ct-reserved-"..owner)
  state.forces[owner]=force.index;state.force_owner[force.index]=owner
 end
 local original=game.forces[owner]
 if original then original.set_friend(force,true);force.set_friend(original,true) end
 return force
end
function R.policy(depot,enabled)
 if depot.bot_counted==enabled then depot.bot_enabled=enabled;return end
 local key=domain(depot.force_index,depot.surface_index)
 local state=data()
 state.policies[key]=math.max(0,(state.policies[key] or 0)+(enabled and 1 or -1))
 depot.bot_counted=enabled;depot.bot_enabled=enabled
 state.policy_cursor=1
 state.reserved_names=nil
 if enabled then R.technical(depot.force_index) end
end
function R.supported(entity)
 return entity.type=="entity-ghost" and (C.rail_types[entity.ghost_name] or C.accessory_types[entity.ghost_name])
end
function R.unregister(id)
 local state=data();local record=state.ghosts[id]
 if state.frontiers[id] then frontier_changed(record,true) end
 if record and state.index[record.key]==id then state.index[record.key]=nil end
 if record and record.registration and state.registrations then state.registrations[record.registration]=nil end
 state.ghosts[id]=nil;state.frontiers[id]=nil;state.claims[id]=nil
end
function R.register(entity)
 if not (entity and entity.valid and R.supported(entity)) then return end
 local state=data();local id=entity.unit_number
 local record=state.ghosts[id]
 if record then
  R.change_domain(record,record.owner,entity.surface.index)
  local key=G.key(record.owner,entity.surface.index,entity.ghost_name,entity.position,entity.direction)
  if key~=record.key then
   if state.index[record.key]==id then state.index[record.key]=nil end
   if state.frontiers[id] then frontier_changed(record,true) end
   record.surface=entity.surface.index
   record.key=key;state.index[key]=id;state.frontiers[id]=nil
   if record.rail then state.dirty[#state.dirty+1]=id end
  end
  return record
 end
 local owner=R.owner(entity)
 local key=G.key(owner,entity.surface.index,entity.ghost_name,entity.position,entity.direction)
 record={entity=entity,owner=owner,surface=entity.surface.index,key=key,rail=C.rail_types[entity.ghost_name] or false,id=id}
 record.registration=R.track(entity,"ghost",id)
 state.ghosts[id]=record;state.ghost_order[#state.ghost_order+1]=id;state.index[key]=id
 if R.reserved(owner,record.surface,entity.ghost_name) then entity.force=R.technical(owner) end
 state.ghost_revision=(state.ghost_revision or 0)+1
 -- Accessory scans only need to restart when a signal or stop ghost appears,
 -- not for every rail placed anywhere on the planet.
 if not record.rail then
  state.accessory_revision=(state.accessory_revision or 0)+1
  state.accessories=state.accessories or {}
  state.accessories[#state.accessories+1]=id
 end
 if record.rail then state.dirty[#state.dirty+1]=id end
 return record
end
function R.lookup(owner,surface,name,position,direction)
 local id=data().index[G.key(owner,surface,name,position,direction)]
 local record=id and data().ghosts[id]
 if record and record.entity.valid then return record end
 if id then R.unregister(id) end
end
function R.frontier(record,rail,direction)
 if not (record and record.entity.valid and rail.valid) then return end
 local state=data();local frontier=state.frontiers[record.id]
 local created=not frontier
 if not frontier then
  frontier={id=record.id,anchors={}}
  state.frontiers[record.id]=frontier
 end
 for _,a in ipairs(frontier.anchors) do if a.rail==rail and a.direction==direction then return end end
 frontier.anchors[#frontier.anchors+1]={rail=rail,direction=direction}
 frontier_changed(record,created)
end
function R.from_rail(rail)
 if not (rail and rail.valid and C.rail_types[rail.name]) then return end
 data().ghost_revision=(data().ghost_revision or 0)+1
 R.scan_rail(rail)
 local owner=rail.force.index
 for _,d in ipairs{defines.rail_direction.front,defines.rail_direction.back} do
  for _,ext in ipairs(rail.get_rail_end(d).get_rail_extensions("rail")) do
   if C.rail_types[ext.name] then R.frontier(R.lookup(owner,rail.surface.index,ext.name,ext.position,ext.direction),rail,d) end
  end
 end
end
local function discover(id)
 local record=data().ghosts[id]
 if not (record and record.entity.valid and record.rail) then return end
 local ghost=record.entity
 local p=ghost.position
 local rails=ghost.surface.find_entities_filtered{area={{p.x-12,p.y-12},{p.x+12,p.y+12}},type=C.track_types,force=game.forces[record.owner]}
 for _,rail in pairs(rails) do
  for _,d in ipairs{defines.rail_direction.front,defines.rail_direction.back} do
   for _,ext in ipairs(rail.get_rail_end(d).get_rail_extensions("rail")) do
    if ext.name==ghost.ghost_name and ext.direction==ghost.direction and G.same(ext.position,ghost.position) then R.frontier(record,rail,d) end
   end
  end
 end
end
-- Queues are consumed from a head index; drop the consumed part once it
-- dominates, so they no longer grow for the whole life of the save.
local function compact(list,head)
 if head<=256 or head<=#list/2 then return list,head end
 local out={}
 for i=head,#list do out[#out+1]=list[i] end
 return out,1
end
-- The scanner follows built rails from the depot outward. At every rail end
-- it asks the planner for the exact next rail positions and probes a small box
-- for signal, stop and support ghosts. Ghost rails are not followed, so each
-- branch stops at its first planned rail. Once that rail is built, R.from_rail
-- puts it in the urgent queue and the walk continues. This mirrors the way a
-- resource scanner expands gradually instead of queueing the whole surface.
local function scan_state(surface,owner)
 local state=data()
 state.rail_scan=state.rail_scan or {}
 local scan=state.rail_scan[surface.index]
 if not scan then
  scan={urgent={},urgent_head=1,points={},points_head=1,queue={},queue_head=1,seen={},point_keys={}}
  state.rail_scan[surface.index]=scan
 end
 if owner then scan.owner=owner end
 return scan
end
local function enqueue_rail(scan,rail,urgent)
 if not (rail and rail.valid) then return end
 local id=rail.unit_number
 if not id or scan.seen[id] then return end
 scan.seen[id]=true
 local list=urgent and scan.urgent or scan.queue
 list[#list+1]=rail
end
local function add_scan_point(scan,position,radius)
 local x=position and position.x
 local y=position and position.y
 if type(x)~="number" or type(y)~="number" then return end
 local key=math.floor(x/8)..":"..math.floor(y/8)
 if scan.point_keys[key] then return end
 scan.point_keys[key]=true
 scan.points[#scan.points+1]={x=x,y=y,radius=radius or SCAN_RADIUS,key=key}
end
local function scan_ghosts(scan,surface,x,y,radius)
 local ghosts=data().ghosts
 local area={{x-radius,y-radius},{x+radius,y+radius}}
 for _,ghost in pairs(surface.find_entities_filtered{area=area,type="entity-ghost",ghost_name=scan_point_names}) do
  if not ghosts[ghost.unit_number] and (not scan.owner or R.owner(ghost)==scan.owner) then R.register(ghost) end
 end
end
-- The ghost rail that would extend this end. The extension API reports the
-- exact position and direction of the next rail, including long curves whose
-- centre can sit farther than the radius probe reaches. Ghost rails are
-- registered but never traversed: the branch stops here until the train has
-- built that rail.
local function scan_extension(scan,surface,rail,direction,ext)
 if not scan.owner then return end
 local record=R.lookup(scan.owner,surface.index,ext.name,ext.position,ext.direction)
 if not record then
  local p=ext.position
  for _,ghost in pairs(surface.find_entities_filtered{area={{p.x-0.5,p.y-0.5},{p.x+0.5,p.y+0.5}},
   type="entity-ghost",ghost_name=ext.name}) do
   if ghost.valid and ghost.direction==ext.direction and G.same(ghost.position,p) and
    (not scan.owner or R.owner(ghost)==scan.owner) then record=R.register(ghost) end
  end
 end
 -- Anchor it here instead of waiting for the dirty queue: the train can reach
 -- this rail end now, so the ghost is a build candidate immediately.
 if record then R.frontier(record,rail,direction) end
end
local function scan_point(scan,surface,point)
 local radius=point.radius or SCAN_RADIUS
 scan_ghosts(scan,surface,point.x,point.y,radius)
 local area={{point.x-radius,point.y-radius},{point.x+radius,point.y+radius}}
 -- No engine force filter: R.technical moves reserved ghosts to a friend
 -- force, so map each rail back to its owner instead of trusting its force.
 for _,rail in pairs(surface.find_entities_filtered{area=area,type=C.track_types}) do
  if not scan.owner or R.owner(rail)==scan.owner then enqueue_rail(scan,rail) end
 end
end
local function visit_rail(scan,rail)
 if not rail.valid then return end
 local surface=rail.surface
 if not scan.owner then scan.owner=R.owner(rail) end
 for _,direction in ipairs(scan_directions) do
  local ending=rail.get_rail_end(direction)
  if ending and ending.valid then
   local position=ending.location.position
   scan_ghosts(scan,surface,position.x,position.y,SCAN_RADIUS)
   for _,ext in ipairs(ending.get_rail_extensions("rail")) do
    if C.rail_types[ext.name] then scan_extension(scan,surface,rail,direction,ext) end
   end
   -- Follow every connected real rail, including junctions. Move copies:
   -- move_forward mutates the rail end it is called on.
   for _,connection in ipairs(scan_connections) do
    local next_end=ending.make_copy()
    if next_end.move_forward(connection) then
     local next_rail=next_end.rail
     if next_rail and next_rail.valid and C.rail_types[next_rail.name] and
      R.owner(next_rail)==scan.owner then enqueue_rail(scan,next_rail) end
    end
   end
  end
 end
end
local function scan_one(scan,surface)
 local rail=scan.urgent[scan.urgent_head]
 if rail then
  scan.urgent[scan.urgent_head]=nil;scan.urgent_head=scan.urgent_head+1
  visit_rail(scan,rail);return true
 end
 local point=scan.points[scan.points_head]
 if point then
  scan.points[scan.points_head]=nil;scan.points_head=scan.points_head+1
  if scan.point_keys then scan.point_keys[point.key]=nil end
  scan_point(scan,surface,point);return true
 end
 rail=scan.queue[scan.queue_head]
 if rail then
  scan.queue[scan.queue_head]=nil;scan.queue_head=scan.queue_head+1
  visit_rail(scan,rail);return true
 end
end
-- One step per scanner per round, up to the global budget: several depots on
-- different surfaces cannot starve each other.
local function scan_tick(state,budget)
 local scans=state.rail_scan
 if not scans then return end
 local used=0
 local active=true
 while used<budget and active do
  active=false
  for index,scan in pairs(scans) do
   if used>=budget then break end
   local surface=game.surfaces[index]
   if not surface then scans[index]=nil
   elseif scan_one(scan,surface) then used=used+1;active=true end
  end
 end
 for _,scan in pairs(scans) do
  scan.urgent,scan.urgent_head=compact(scan.urgent,scan.urgent_head)
  scan.points,scan.points_head=compact(scan.points,scan.points_head)
  scan.queue,scan.queue_head=compact(scan.queue,scan.queue_head)
 end
end
-- Seed from the depot's own track, not from the surface. Existing saves get
-- the same treatment from Runtime.initialize, so old ghosts are found by
-- walking outward along rails instead of by scanning the whole map.
function R.seed_scan(depot)
 local surface=depot.surface_index and game.surfaces[depot.surface_index]
 if not surface then return end
 local scan=scan_state(surface,depot.force_index)
 local seeded=false
 for _,rail in pairs(depot.track or {}) do
  if rail.valid then enqueue_rail(scan,rail,true);seeded=true end
 end
 local stop=depot.stop
 local rail=stop and stop.valid and stop.connected_rail
 if rail and rail.valid then enqueue_rail(scan,rail,true);seeded=true end
 if not seeded then add_scan_point(scan,depot.position) end
end
-- A built rail re-enters the walk immediately: this is how the scan advances
-- through planned branches once the train has built the first ghost on them.
function R.scan_rail(rail,owner)
 if not (rail and rail.valid) then return end
 local scans=data().rail_scan
 local scan=scans and scans[rail.surface.index]
 if not scan then return end
 if owner then scan.owner=owner end
 enqueue_rail(scan,rail,true)
end
function R.clear_scan(surface_index)
 local state=data()
 if state.rail_scan then state.rail_scan[surface_index]=nil end
end
-- A ghost changed without a rail being built (rotation, settings paste).
-- One point probe is enough; it also picks up rails the walk has not reached.
function R.rescan(surface,position)
 local scans=data().rail_scan
 local scan=scans and scans[surface.index]
 if scan then add_scan_point(scan,position) end
end
function R.tick()
 local state=data()
 migrate(state)
 if not state.scan_seeded then
  for _,depot in pairs(state.depots) do R.seed_scan(depot) end
  state.scan_seeded=true
 end
 state.scan=state.scan or {};state.scan_head=state.scan_head or 1
 state.scan,state.scan_head=compact(state.scan,state.scan_head)
 state.dirty,state.dirty_head=compact(state.dirty,state.dirty_head)
 -- Written by older versions and never read.
 if state.frontier_order and next(state.frontier_order) then state.frontier_order={} end
 scan_tick(state,SCAN_STEPS)
 for _=1,8 do
  local id=state.dirty[state.dirty_head]
  if not id then break end
  state.dirty[state.dirty_head]=false;state.dirty_head=state.dirty_head+1
  discover(id)
 end
 for _=1,32 do
  local id=state.ghost_order[state.policy_cursor]
  if not id then
   -- End of a pass: forget the ghosts that no longer exist, once.
   if #state.ghost_order~=state.ghost_order_clean then
    local live={}
    for _,known in ipairs(state.ghost_order) do if state.ghosts[known] then live[#live+1]=known end end
    state.ghost_order=live;state.policy_cursor=#live+1;state.ghost_order_clean=#live
   end
   break
  end
  state.policy_cursor=state.policy_cursor+1
  local record=state.ghosts[id]
  if record then
   if record.entity.valid then
    local desired=R.reserved(record.owner,record.surface,record.entity.ghost_name) and R.technical(record.owner) or game.forces[record.owner]
    if desired and record.entity.force~=desired then record.entity.force=desired end
   else R.unregister(id) end
  end
 end
end
return R
