local Graphics=require("prototypes.depot-graphics")
local depot = table.deepcopy(data.raw.container["steel-chest"])
depot.name = "ct-construction-depot"
depot.icon = "__train-construct__/graphics/icons/construction-depot-v1.png"
depot.icon_size = 64
depot.minable = {mining_time = 0.5, result = "ct-construction-depot"}
depot.placeable_by = {item="ct-construction-depot",count=1}
depot.inventory_size = 100
depot.inventory_type = "with_filters_and_bar"
depot.collision_box = {{-1.3,-1.3},{1.3,1.3}}
depot.selection_box = {{-1.5,-1.5},{1.5,1.5}}
depot.flags = {"placeable-player","player-creation","not-rotatable"}
local function enlarge(sprite)
  if type(sprite) ~= "table" then return end
  if sprite.filename or sprite.filenames then sprite.scale = (sprite.scale or 1) * 3 end
  for _, value in pairs(sprite) do if type(value) == "table" then enlarge(value) end end
end
enlarge(depot.picture)
local stock=table.deepcopy(depot)
stock.name="ct-depot-stock"
stock.minable=nil
stock.placeable_by=nil
stock.flags={"placeable-player","player-creation","not-blueprintable","not-deconstructable","not-rotatable"}
local empty={filename="__core__/graphics/empty.png",width=1,height=1}
stock.picture={north=empty,east=empty,south=empty,west=empty}
stock.selectable_in_game=false
stock.hidden_in_factoriopedia=true
stock.direction_count=4
-- L'emprise logistique s'allonge sans déplacer l'inventaire des sauvegardes.
stock.tile_width=3;stock.tile_height=3
stock.collision_box={{-1.3,-15.3},{1.3,15.3}}
stock.selection_box={{-1.5,-15.5},{1.5,15.5}}
-- Only the visible proxy exposes the child inventory to wires.
stock.circuit_connector=nil
stock.circuit_wire_max_distance=0
local module=table.deepcopy(depot)
module.type="proxy-container"
module.name="ct-construction-module"
module.icon=depot.icon;module.icon_size=64
module.minable={mining_time=0.5,result=depot.name}
module.flags={"placeable-player","player-creation"}
-- Rendering and reach follow the collision box: it must span the building length or
-- the sprite vanishes at the screen edge. Its own layer keeps rails, trains and players
-- free inside it; track and stock check water. It stays centred (an off-centre box
-- blocks rotation) and inside the barriers in every direction, otherwise inserters
-- around the workshop would target the module instead of their own chests.
data:extend{{type="collision-layer",name="ct-depot-footprint"}}
module.collision_box={{-2.9,-14.9},{2.9,14.9}}
module.collision_mask={layers={["ct-depot-footprint"]=true}}
module.selection_box={{-3,-16},{9,16}}
module.selection_priority=10
module.tile_width=12;module.tile_height=32;module.build_grid_size=2
module.direction_count=4;module.inventory_size=nil;module.inventory_type=nil
-- The rail center is (1,1) relative to the module; the workshop is six
-- tiles to its right. Keep vanilla chest pins, LEDs and shadows together.
module.circuit_connector={}
local function move_connector(value,dx,dy)
 for key,child in pairs(value) do
  if type(child)=="table" then
   if key=="shift" or key=="red" or key=="green" or
      key=="blue_led_light_offset" or key=="red_green_led_light_offset" then
    child[1]=(child[1] or child.x or 0)+dx
    child[2]=(child[2] or child.y or 0)+dy
    child.x=nil;child.y=nil
   else move_connector(child,dx,dy) end
  end
 end
end
for _,position in ipairs{{7,1},{1,7},{-5,1},{1,-5}} do
 local definition=table.deepcopy(circuit_connector_definitions["chest"][1])
 move_connector(definition,position[1],position[2])
 module.circuit_connector[#module.circuit_connector+1]=definition
end
module.circuit_wire_max_distance=default_circuit_wire_max_distance
module.draw_circuit_wires=true
module.next_upgrade=nil;module.fast_replaceable_group=nil
module.picture=Graphics.depot()
module.integration_patch=Graphics.floor()
module.integration_patch_render_layer="ground-layer-1"
local rail=table.deepcopy(data.raw["straight-rail"]["straight-rail"])
rail.name="ct-depot-rail";rail.minable=nil;rail.next_upgrade=nil;rail.fast_replaceable_group=nil
rail.selectable_in_game=false;rail.hidden_in_factoriopedia=true
rail.flags={"not-blueprintable","not-deconstructable","not-upgradable","no-copy-paste"}
for _,picture in pairs(rail.pictures) do
 if type(picture)=="table" then picture.stone_path=nil;picture.stone_path_background=nil end
end
local connector=table.deepcopy(rail)
connector.name="ct-depot-connector";connector.selectable_in_game=true
local barriers={}
for _,horizontal in ipairs{false,true} do
 for _,side in ipairs{"workshop","walkway"} do
  local width=side=="workshop" and 5 or 2
  barriers[#barriers+1]={type="simple-entity-with-owner",name="ct-depot-barrier-"..side..(horizontal and "-horizontal" or "-vertical"),
   flags={"not-blueprintable","not-deconstructable","not-on-map"},
   collision_box=horizontal and {{-16,-width/2},{16,width/2}} or {{-width/2,-16},{width/2,16}},
   collision_mask={layers={object=true,player=true}},selectable_in_game=false,hidden_in_factoriopedia=true,
   picture=table.deepcopy(empty),max_health=100}
 end
end
data:extend(barriers)
-- Hidden emitter of the "what blocks the depot" signal, wired by script to the
-- depot's own connectors on the colours chosen in the depot panel.
local signals=table.deepcopy(data.raw["constant-combinator"]["constant-combinator"])
signals.name="ct-depot-signals"
signals.minable=nil;signals.placeable_by=nil;signals.next_upgrade=nil;signals.fast_replaceable_group=nil
signals.flags={"not-blueprintable","not-deconstructable","not-on-map","not-rotatable","placeable-off-grid","not-upgradable","not-in-kill-statistics"}
signals.collision_box={{-0.1,-0.1},{0.1,0.1}};signals.collision_mask={layers={}}
signals.selection_box=nil;signals.selectable_in_game=false;signals.hidden_in_factoriopedia=true;signals.hidden=true
signals.sprites=nil;signals.activity_led_sprites=nil;signals.circuit_connector_sprites=nil
signals.draw_circuit_wires=false;signals.circuit_wire_max_distance=0
signals.corpse=nil;signals.dying_explosion=nil;signals.damaged_trigger_effect=nil
signals.created_smoke=nil;signals.working_sound=nil;signals.open_sound=nil;signals.close_sound=nil
data:extend{signals}
-- Hidden radar that follows the construction train, so the player can see
-- around it in remote view, like the units of Pyanodon with radar_range.
-- Nearby live view only, no long-range sector scanning, no power needed.
local vision=table.deepcopy(data.raw.radar.radar)
vision.name="ct-train-radar"
vision.minable=nil;vision.placeable_by=nil;vision.next_upgrade=nil;vision.fast_replaceable_group=nil
vision.flags={"not-blueprintable","not-deconstructable","not-on-map","not-rotatable","placeable-off-grid","not-upgradable","not-in-kill-statistics","no-automated-item-insertion","no-automated-item-removal"}
vision.collision_box={{-0.1,-0.1},{0.1,0.1}};vision.collision_mask={layers={}}
vision.selection_box=nil;vision.selectable_in_game=false;vision.hidden_in_factoriopedia=true;vision.hidden=true
vision.is_military_target=false;vision.connects_to_other_radars=false
vision.energy_source={type="void"};vision.energy_usage="1W";vision.energy_per_nearby_scan="1J";vision.energy_per_sector="1J"
vision.max_distance_of_nearby_sector_revealed=2;vision.max_distance_of_sector_revealed=0
vision.pictures=nil;vision.frozen_patch=nil;vision.working_sound=nil;vision.radius_minimap_visualisation_color=nil
vision.circuit_connector=nil;vision.circuit_wire_max_distance=0
vision.corpse=nil;vision.dying_explosion=nil;vision.damaged_trigger_effect=nil;vision.water_reflection=nil
vision.created_smoke=nil;vision.open_sound=nil;vision.close_sound=nil
data:extend{vision}
local locomotive = table.deepcopy(data.raw.locomotive.locomotive)
local train_graphics=require("prototypes.train-graphics")
locomotive.pictures=train_graphics.picture("locomotive")
locomotive.front_light_pictures=nil
locomotive.water_reflection=nil
locomotive.name = "ct-construction-locomotive"
locomotive.minable = nil
locomotive.max_power = "2400kW"
locomotive.braking_force = 40
locomotive.color = {r=0.85,g=0.55,b=0.12}
locomotive.allow_manual_color = false
local wagon = table.deepcopy(data.raw["cargo-wagon"]["cargo-wagon"])
wagon.pictures=train_graphics.picture("wagon")
wagon.horizontal_doors=nil
wagon.vertical_doors=nil
wagon.water_reflection=nil
wagon.name = "ct-construction-wagon"
wagon.minable = nil
wagon.inventory_size = 100
wagon.quality_affects_inventory_size = false
local stop = table.deepcopy(data.raw["train-stop"]["train-stop"])
stop.name = "ct-depot-stop"
stop.minable = nil
stop.flags = {"placeable-player","player-creation","not-blueprintable","not-deconstructable"}
local item = {
 type="item", name=depot.name, icon=depot.icon, icon_size=64, subgroup="transport",
 order="a[train-system]-z[construction-depot]", place_result=module.name, stack_size=10
}
local recipe = {
 type="recipe",name=depot.name,enabled=false,energy_required=10,
 ingredients={{type="item",name="locomotive",amount=2},{type="item",name="cargo-wagon",amount=1},
 {type="item",name="steel-chest",amount=4},{type="item",name="steel-plate",amount=40},
 {type="item",name="iron-gear-wheel",amount=40},{type="item",name="electronic-circuit",amount=30},{type="item",name="rail",amount=15}},
 results={{type="item",name=depot.name,amount=1}}
}
local technology = {
 type="technology",name="ct-railway-construction",
 icon="__train-construct__/graphics/technology/railway-construction-v1.png",icon_size=256,
 prerequisites={"automated-rail-transportation"},
 effects={{type="unlock-recipe",recipe=depot.name}},
 unit={count=150,ingredients={{"automation-science-pack",1},{"logistic-science-pack",1}},time=30}
}
data:extend{depot,stock,module,rail,connector,locomotive,wagon,stop,item,recipe,technology}
