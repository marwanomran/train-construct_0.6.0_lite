local C=require("scripts.constants")
local Categories=require("scripts.categories")
local I=require("scripts.inventory")
local Obstacles={}
local clear_types={"tree","simple-entity","cliff"}
function Obstacles.placeable(depot,ghost)
 return ghost.surface.can_place_entity{name=ghost.ghost_name,position=ghost.position,direction=ghost.direction,
  force=game.forces[depot.force_index],build_check_type=defines.build_check_type.ghost_revive}
end
local function nearest(found,p)
 table.sort(found,function(a,b)
  local da=(a.position.x-p.x)^2+(a.position.y-p.y)^2
  local db=(b.position.x-p.x)^2+(b.position.y-p.y)^2
  if da~=db then return da<db end
  if a.position.x~=b.position.x then return a.position.x<b.position.x end
  return a.position.y<b.position.y
 end)
 return found
end
-- Planned supports around an elevated rail ghost, nearest first. A support ghost
-- does not carry the rail: the train must build a real one before the rail.
function Obstacles.supports(depot,ghost)
 if not C.elevated_types[ghost.ghost_name] then return {} end
 local p=ghost.position
 local found=ghost.surface.find_entities_filtered{ghost_name=C.support,area={{p.x-16,p.y-16},{p.x+16,p.y+16}},force=game.forces[depot.force_index]}
 return nearest(found,p)
end
local function clearable(depot,entity)
 if entity.type=="tree" then return true end
 if entity.type=="simple-entity" then return entity.prototype.count_as_rock_for_filtered_deconstruction==true end
 if entity.type=="cliff" then
  return entity.prototype.cliff_explosive_prototype~=nil and Categories.allowed(depot,C.explosive) and Categories.unlocked(depot.force_index,C.explosive)
 end
 return false
end
-- What the train may remove under a blocked ground ghost: planned tiles first
-- (water must be filled before anything else matters), then cliffs, trees and
-- rocks, nearest first. Nothing is reserved: robots may do the same work.
function Obstacles.clearance(depot,ghost)
 if not (ghost and ghost.valid) or C.elevated_types[ghost.ghost_name] then return end
 local surface,box,p=ghost.surface,ghost.bounding_box,ghost.position
 if Categories.allowed(depot,C.landfill) and Categories.unlocked(depot.force_index,C.landfill) then
  -- Tile ghosts only exist where the player planned them, so a margin around
  -- the footprint costs nothing and catches tiles touching its edge.
  local margin=1.5
  local area={{box.left_top.x-margin,box.left_top.y-margin},{box.right_bottom.x+margin,box.right_bottom.y+margin}}
  local tiles=surface.find_entities_filtered{area=area,type="tile-ghost",force=game.forces[depot.force_index]}
  if #tiles>0 then return {kind="tile",entity=nearest(tiles,p)[1]} end
 end
 local found={}
 for _,entity in pairs(surface.find_entities_filtered{area=box,type=clear_types}) do
  if clearable(depot,entity) then found[#found+1]=entity end
 end
 local target=nearest(found,p)[1]
 if target then return {kind=target.type=="cliff" and "cliff" or "mine",entity=target} end
end
function Obstacles.can_place(depot,ghost)
 if not (ghost and ghost.valid and ghost.type=="entity-ghost") then return false end
 if Obstacles.placeable(depot,ghost) then return true end
 if C.elevated_types[ghost.ghost_name] then
  return Categories.allowed(depot,C.support) and #Obstacles.supports(depot,ghost)>0
 end
 return Obstacles.clearance(depot,ghost)~=nil
end
-- One removal per step, like supports; the ghost is retried on the next step.
-- Returns true when something was removed, or nil and "materials"/"obstacle".
function Obstacles.clear(depot,ghost)
 local target=Obstacles.clearance(depot,ghost)
 if not target then return nil,"obstacle" end
 local entity=target.entity
 if target.kind=="tile" then
  local real,why=I.revive(depot,entity,C.landfill)
  if not real then return nil,why=="materials" and "materials" or "obstacle" end
  return true
 end
 if target.kind=="cliff" then
  local cargo=I.cargo(depot)
  local item=entity.prototype.cliff_explosive_prototype
  if not cargo then return nil,"obstacle" end
  if cargo.remove{name=item,count=1}~=1 then
   depot.missing={name=item,category=C.explosive,quality="normal",count=1}
   return nil,"materials"
  end
  local surface,position=entity.surface,entity.position
  entity.destroy{do_cliff_correction=true,raise_destroy=true}
  if prototypes.entity["ground-explosion"] then surface.create_entity{name="ground-explosion",position=position} end
  depot.missing=nil
  return true
 end
 -- Products go to the wagon, shared with the materials, and are unloaded into
 -- the depot stock at home. Nothing is ever voided: when the wagon is full,
 -- the train goes home to unload first.
 local cargo=I.cargo(depot)
 if not cargo then return nil,"obstacle" end
 if not entity.mine{inventory=cargo,force=false,raise_destroyed=true} then
  return nil,entity.valid and "full" or "obstacle"
 end
 return true
end
return Obstacles
