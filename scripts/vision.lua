-- Keeps the hidden radar on the construction train, so the player can see and
-- drive it in remote view anywhere on the network.
local C=require("scripts.constants")
local Vision={}
function Vision.clear(depot)
 if depot.radar and depot.radar.valid then depot.radar.destroy() end
 depot.radar=nil
end
function Vision.update(depot)
 local wagon=depot.wagon
 if not (wagon and wagon.valid and prototypes.entity[C.radar]) then Vision.clear(depot);return end
 local position=wagon.position
 local radar=depot.radar
 if radar and radar.valid then
  if radar.surface==wagon.surface then
   local dx,dy=radar.position.x-position.x,radar.position.y-position.y
   if dx*dx+dy*dy<64 then return end
   if radar.teleport(position) then return end
  end
  radar.destroy()
 end
 radar=wagon.surface.create_entity{name=C.radar,position=position,force=wagon.force,create_build_effect_smoke=false}
 if radar then radar.destructible=false;radar.minable_flag=false end
 depot.radar=radar
end
return Vision
