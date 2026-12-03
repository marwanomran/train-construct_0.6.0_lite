local C=require("scripts.constants")
local I=require("scripts.inventory")
local Circuit = {}

-- Call after the proxy target is bound, at creation and during migration.
-- This flag belongs to the persisted depot record, never to an on_load cache.
function Circuit.initialize(depot)
 if depot.blocker_wires then
  -- Short-lived 0.5.0 development field.
  local w=depot.blocker_wires
  depot.request={on=(w.red or w.green) and true or false,red=w.red==true,green=w.green==true}
  depot.blocker_wires=nil
 end
 if depot.circuit_initialized then return false end
 local entity=depot.entity
 if not (entity and entity.valid) then return false end
 if entity.type~="proxy-container" and entity.type~="container" then return false end
 local control=entity.get_or_create_control_behavior()
 if not control then return false end
 control.read_contents=true
 control.read_empty_slots=false
 depot.circuit_initialized=true
 return true
end

-- Stock contents use the building's native reading, so the native "Output"
-- panel and ours always show the same state.
local function control(depot)
 local entity=depot.entity
 return entity and entity.valid and entity.get_or_create_control_behavior()
end
function Circuit.contents(depot)
 local behavior=control(depot)
 if not behavior then return {on=false,red=false,green=false} end
 local networks=behavior.output_networks or {}
 return {on=behavior.read_contents,red=networks.red~=false,green=networks.green~=false}
end
function Circuit.set_contents(depot,on,red,green)
 local behavior=control(depot)
 if not behavior then return end
 behavior.read_contents=on==true
 if on and behavior.output_networks~=nil then behavior.output_networks={red=red==true,green=green==true} end
end

function Circuit.clear(depot)
 if depot.signals and depot.signals.valid then depot.signals.destroy() end
 depot.signals=nil;depot.request_key=nil
end

local function emitter(depot)
 local entity=depot.entity
 if not (entity and entity.valid and prototypes.entity[C.signals]) then return end
 local signals=depot.signals
 if not (signals and signals.valid) then
  signals=entity.surface.create_entity{name=C.signals,position=entity.position,force=entity.force,create_build_effect_smoke=false}
  if not signals then return end
  signals.destructible=false;signals.minable_flag=false
  depot.signals=signals;depot.request_key=nil
 end
 return signals
end

-- Joins the emitter to the depot only on the chosen colours. Script wires
-- are invisible and cannot be cut by players.
function Circuit.wire(depot)
 local request=depot.request or {}
 if not (request.on and (request.red or request.green)) then Circuit.clear(depot);return end
 local signals=emitter(depot)
 if not signals then return end
 for colour,id in pairs{red=defines.wire_connector_id.circuit_red,green=defines.wire_connector_id.circuit_green} do
  local own=signals.get_wire_connector(id,true)
  local target=depot.entity.get_wire_connector(id,true)
  local linked=own.is_connected_to(target,defines.wire_origin.script)
  if request[colour] and not linked then own.connect_to(target,false,defines.wire_origin.script)
  elseif not request[colour] and linked then own.disconnect_from(target,defines.wire_origin.script) end
 end
end

function Circuit.set_request(depot,on,red,green)
 depot.request={on=on==true,red=red==true,green=green==true}
 Circuit.wire(depot)
 Circuit.update(depot)
end

function Circuit.update(depot)
 local request=depot.request
 if not (request and request.on and (request.red or request.green)) then
  if depot.signals then Circuit.clear(depot) end
  return
 end
 if not (depot.signals and depot.signals.valid) then Circuit.wire(depot) end
 local signals=depot.signals
 if not (signals and signals.valid) then return end
 local wanted=I.requests(depot)
 local keys={}
 for key in pairs(wanted) do keys[#keys+1]=key end
 table.sort(keys)
 local filters,parts={},{}
 for _,key in ipairs(keys) do
  local item=wanted[key]
  filters[#filters+1]={value={type="item",name=item.name,quality=item.quality},min=item.count}
  parts[#parts+1]=key.."="..item.count
 end
 local signature=table.concat(parts,",")
 local behavior=signals.get_or_create_control_behavior()
 local section=behavior.get_section(1) or behavior.add_section()
 if not section then return end
 -- The emitter is invisible: nobody could switch an inactive section back on.
 if section.active==false then section.active=true end
 if signature==depot.request_key then return end
 section.filters=filters
 depot.request_key=signature
end

return Circuit
