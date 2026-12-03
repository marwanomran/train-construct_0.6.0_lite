local C={
 depot="ct-construction-depot", locomotive="ct-construction-locomotive",
 module="ct-construction-module", signals="ct-depot-signals", radar="ct-train-radar", stock="ct-depot-stock", rail="ct-depot-rail", connector="ct-depot-connector",
 wagon="ct-construction-wagon", stop="ct-depot-stop", interval=10,
 rail_types={["straight-rail"]=true,["half-diagonal-rail"]=true,["curved-rail-a"]=true,["curved-rail-b"]=true,["ct-depot-rail"]=true,["ct-depot-connector"]=true,
  ["rail-ramp"]=true,["elevated-straight-rail"]=true,["elevated-half-diagonal-rail"]=true,["elevated-curved-rail-a"]=true,["elevated-curved-rail-b"]=true},
 elevated_types={["elevated-straight-rail"]=true,["elevated-half-diagonal-rail"]=true,["elevated-curved-rail-a"]=true,["elevated-curved-rail-b"]=true},
 accessory_types={["rail-signal"]=true,["rail-chain-signal"]=true,["train-stop"]=true},
 support="rail-support", landfill="landfill", explosive="cliff-explosives",
 -- Loaded up to their target but never awaited at departure: a shortage at the
 -- site sends the train back for the exact missing item.
 optional={landfill=true,["cliff-explosives"]=true},
 targets={rail=500,["rail-signal"]=50,["rail-chain-signal"]=50,["train-stop"]=10},
 fuel_target=50, work_speed=0.12, epsilon=1/256
}
C.track_types={"straight-rail","half-diagonal-rail","curved-rail-a","curved-rail-b","rail-ramp",
 "elevated-straight-rail","elevated-half-diagonal-rail","elevated-curved-rail-a","elevated-curved-rail-b"}
C.ghost_names={}
local function add_ghost(name)
 if prototypes and not prototypes.entity[name] then return end
 C.ghost_names[#C.ghost_names+1]=name
end
for name in pairs(C.rail_types) do add_ghost(name) end
for name in pairs(C.accessory_types) do add_ghost(name) end
add_ghost(C.support)
-- Ramps and supports only exist with the elevated-rails mod; the mod set is fixed for a save.
if prototypes and prototypes.item["rail-ramp"] and prototypes.item["rail-support"] then
 C.targets["rail-ramp"]=10;C.targets["rail-support"]=40
end
-- Trees and rocks need nothing; planned tiles and cliffs consume their item.
if prototypes and prototypes.item[C.landfill] then C.targets[C.landfill]=200 end
if prototypes and prototypes.item[C.explosive] then C.targets[C.explosive]=10 end
return C
