-- Cache invalidation and read-only routing state, without a game process.
defines={direction={north=0,east=4,south=8,west=12}}
game={tick=1}
package.loaded["mpp.train_station"]=nil
function table.deepcopy(value)
	if type(value)~="table" then return value end
	local result={};for k,v in pairs(value) do result[k]=table.deepcopy(v) end;return result
end
package.loaded["mpp.mpp_util"]={bp_direction={west={[12]=12}},revert_world=function(_,_,_,x,y) return {x,y} end}
local routing_error,seen_grid
package.loaded["mpp.belt_planner"]={
	create_state=function(spec,target,choices)
		return {belt_target=target,coords=spec.coords,player=choices.player,surface=choices.surface}
	end,
	start_plan=function(state) return {state=state} end,
	step_plan=function(job)
		local state=job.state
		seen_grid=state._mine_tiles
		assert(state._mine_tiles[2][1].built_thing=="miner","mining occupancy lost")
		assert(state._mine_tiles[20]==nil,"old output occupancy retained")
		assert(#state.planned==1 and state.planned[1].name=="miner","cached planned entity was mutated")
		local routes={{name="belt",grid_x=state.belt_target.position.x,grid_y=state.belt_target.position.y}}
		if routing_error then return false,routing_error,{routes=routes,issues={{position={x=0,y=0},reason=routing_error}}} end
		state.balanced_output_count=8;return true,routes
	end,
	place_landfill=function() end,
}
package.loaded["mpp.builder"]={create_entity_builder=function(state)
	return function(spec) state._preview_specs[#state._preview_specs+1]={name="entity-ghost",inner_name=spec.name,
		position={x=spec.grid_x,y=spec.grid_y}} end
end}
package.loaded["layouts.common"]={create_belt_planner_specification=function(state)
	return {count=1,coords=state.coords}
end}
prototypes={tile={grass={collision_mask={layers={ground_tile=true}}},water={collision_mask={layers={water_tile=true}}}}}
prototypes.entity={belt={tile_width=1,tile_height=1,has_flag=function() return false end,
	collision_box={left_top={x=-.4,y=-.4},right_bottom={x=.4,y=.4}}}}
local cache=require("mpp.preview_output_cache")
local count=0
local function check(value,label) assert(value,label);count=count+1 end
local entities,tiles
local function fixture(initial_entities,remove_trees)
	routing_error=nil;entities=initial_entities or {};tiles={}
	local surface={valid=true,global_effect={speed=0},find_entities_filtered=function() return entities end,
		find_tiles_filtered=function() return tiles end}
	local player={valid=true,index=1,force={index=1,mining_drill_productivity_bonus=2,belt_stack_size_bonus=3}}
	local ore={valid=true,amount=100,position={x=5,y=6}}
	local choices={layout_choice="compact",direction_choice="west",belt_merge_choice=true,belt_planner_choice=false,
		output_balance_choice=true,output_belt_count_choice=8,belt_load_min_choice=0.8,belt_load_max_choice=1.1,
		remove_entities_choice=false,cliff_mode_choice="avoid",remove_trees_choice=remove_trees}
	local data={choices=choices,preview={surface=surface,revision=1}}
	storage={players={[1]=data}}
	local state={preview_only=true,preview_revision=1,player=player,surface=surface,resources={ore},
		coords={x1=0,y1=0,x2=10,y2=10},miner={area=5},layout_choice="compact",beacon_choice="none",
		grid={[2]={[1]={built_thing="miner",amount=123},[2]={amount=456}}},
		builder_miners={{name="miner",grid_x=1,grid_y=2,direction=0}},direction_choice="west",
		belt_merge_choice=true,belts={{is_output=true}},belt={},best_attempt={sx=1,sy=1,miners={{}}},
		_preview_specs={{name="entity-ghost",inner_name="miner"},{name="entity-ghost",inner_name="old-output"},
			{name="entity-ghost",inner_name="pole"}},_output_preview_range={2,2}}
	cache.begin(state);cache.capture(state)
	-- The normal builder mutates specs and grid after the connection checkpoint.
	state.builder_miners[1].name="entity-ghost";state.grid[20]={[-50]={built_thing="belt"}}
	cache.complete(state,data.preview)
	check(data.preview.output_basis~=nil,"valid mining preview was not retained")
	data.choices.belt_planner_choice=true;data.preview.belt_target={position={x=-20,y=3},direction=12}
	return data,state,ore
end
local data,state,ore=fixture()
local resumed=cache.resume(data)
check(resumed and resumed._from_output_cache and resumed._callback=="refresh_output","output activation misses cache")
check(resumed.preview_only and not resumed.output_only,"cached mining draft can build during refresh")
check(cache.refresh(resumed)=="finish","cache refresh bypasses the queued completion step")
check(#resumed._preview_specs==3 and resumed._preview_specs[1].inner_name=="miner"
	and resumed._preview_specs[2].inner_name=="belt" and resumed._preview_specs[3].inner_name=="pole","base/output draw order changed")
check(not resumed.grid and resumed.balanced_output_count==8,"ephemeral grid stored in pending task")
check(not data.preview.output_basis.occupied[20],"output routing mutated persistent mining occupancy")
data.preview.belt_target.position.x=-30
local again=cache.resume(data);cache.refresh(again)
check(again._preview_specs[2].position.x==-30 and resumed._preview_specs[2].position.x==-20,"previous request routes reused or mutated")
routing_error={"mpp.msg_obstacle_route_failed"}
again=cache.resume(data);cache.refresh(again)
check(again.preview_error==routing_error and #again._preview_issues==1,"route failure hidden by successful cached mining geometry")
check(data.preview.output_basis.before[1].inner_name=="miner","failed output poisoned mining basis")

for _,change in ipairs{
	function(d,s,r) r.amount=r.amount-1 end,
	function(d,s,r) r.valid=false end,
	function(d,s,r) r.position.x=r.position.x+1 end,
	function(d,s) s.player.force.mining_drill_productivity_bonus=3 end,
	function(d,s) s.player.force.belt_stack_size_bonus=1 end,
	function(d,s) s.player.force.index=2 end,
	function(d,s) s.surface.global_effect.speed=1 end,
	function(d) d.choices.output_belt_count_choice=4 end,
	function(d) d.choices.output_station_choice=true;d.choices.output_wagon_count_choice=6 end,
	function(d) d.choices.belt_load_max_choice=1.2 end,
	function(d) d.choices.module_choice="speed-module" end,
	function(d) d.preview.output_basis.geometry_revision=nil end,
	function(d,s) s.surface.valid=false end,
	function(d,s) d.preview.surface={} end,
	function() tiles={{name="water",position={x=4,y=4}}} end,
} do
	data,state,ore=fixture();change(data,state,ore)
	check(not cache.resume(data),"mining input change reused stale geometry")
end

local function entity(kind,layers)
	return {valid=true,name=kind,type=kind,position={x=4,y=4},direction=0,quality={name="normal"},force={index=1},
		prototype={type=kind,collision_mask={layers=layers}},bounding_box={left_top={x=3.6,y=3.6},right_bottom={x=4.4,y=4.4}}}
end

local robot=entity("construction-robot",{})
data,state=fixture({robot});data.preview.output_basis=nil
robot.position.x=5
cache.complete(state,data.preview)
check(data.preview.output_basis,"a passing construction robot prevented cache capture")
robot.position.x=6
check(cache.resume(data),"a moving construction robot invalidated the mining layout")

local ghost=entity("entity-ghost",{})
ghost.ghost_name="steel-chest";ghost.ghost_prototype={type="container",collision_mask={layers={object=true}}}
for _,blocker in ipairs{entity("container",{object=true}),entity("tree",{player=true}),
	entity("locomotive",{train=true}),entity("cliff",{}),ghost} do
	data,state=fixture();entities={blocker}
	check(not cache.resume(data),"missed added "..blocker.type)
	data.preview.output_basis=nil
	cache.complete(state,data.preview)
	check(not data.preview.output_basis,"missed blocker added while capturing")
	data=fixture({blocker});check(cache.resume(data),"unchanged blocker invalidated layout")
	blocker.position.x=7;check(not cache.resume(data),"missed moved "..blocker.type)
	entities={};check(not cache.resume(data),"missed removed "..blocker.type)
end

local tree=entity("tree",{player=true})
data=fixture({tree},true);entities={}
check(cache.resume(data),"a tree already allowed for removal invalidated the layout")
data.choices.remove_trees_choice=false
check(not cache.resume(data),"changing tree retention reused the old layout")

data,state=fixture()
data.choices.output_station_choice=true
check(cache.resume(data),"equivalent station/balancer output budget rebuilt mining layout")
data.choices.output_locomotive_count_choice=5
check(cache.resume(data),"locomotive length rebuilt mining layout")
data.choices.output_belt_count_choice=24
check(cache.resume(data),"inactive balancer count rebuilt station mining layout")
data.choices.output_loading_side_choice="single"
check(not cache.resume(data),"loading side changed the output budget without rebuilding mining layout")

data,state=fixture()
data.choices.belt_merge_choice=false;data.choices.output_balance_choice=false
local basis=data.preview.output_basis
basis.environment.choices=table.deepcopy(data.choices);basis.environment.choices.belt_planner_choice=nil
basis.trimmed=false
check(not cache.resume(data),"untrimmed collection reused for a compact same-facing output")
basis.local_outlets=true
check(cache.resume(data),"local outlets ignored their existing mine geometry")
basis.direct_splitter_outlets=false
check(not cache.resume(data),"a local outlet hid a changed direct splitter")
basis.direct_splitter_outlets=nil
state.resources[1].amount=state.resources[1].amount-1
check(not cache.resume(data),"a local outlet bypassed ore checks")
state.resources[1].amount=state.resources[1].amount+1
basis.local_outlets=false
check(not cache.resume(data),"a mixed layout bypassed trimming")
data.preview.belt_target.direction=0
check(cache.resume(data),"rotation that retains collection geometry should reuse it")

data,state=fixture()
data.choices.belt_choice="express-transport-belt"
data.preview.output_basis.environment.choices.belt_choice="express-transport-belt"
data.choices.output_station_choice=true
check(not cache.resume(data),"blue 24-feed station reused an 8-output mining budget")
data.preview.output_basis.environment.choices.output_belt_count_choice=24
check(cache.resume(data),"matching 24-feed station needlessly rebuilt mining geometry")

data,state=fixture();data.preview.output_basis=nil
state._preview_specs[1].name="tile-ghost"
cache.complete(state,data.preview)
check(not data.preview.output_basis,"mining landfill incorrectly assumed independent of output")

data,state=fixture();data.preview.output_basis=nil
state._preview_specs[2].name="tile-ghost"
cache.complete(state,data.preview)
check(not data.preview.output_basis,"output landfill may also cover mining tiles")
data,state,ore=fixture();data.preview.output_basis=nil;ore.amount=1
cache.complete(state,data.preview)
check(not data.preview.output_basis,"resources changed during mining planning but basis was retained")

data,state=fixture();data.preview.output_basis=nil;state._obstacle_skipped=1
cache.complete(state,data.preview)
check(not data.preview.output_basis,"partial mining placement was retained")
data,state=fixture();data.preview.output_basis=nil;state._output_basis=nil;state._preview_environment.geometry_revision=nil
cache.capture(state);cache.complete(state,data.preview)
check(not data.preview.output_basis,"grid from a pre-upgrade task was cached with the new coverage rules")
data,state=fixture();state._preview_environment=nil;state._apply_after_preview=true
cache.begin(state)
check(not state._preview_environment,"Apply validation performed cache bookkeeping")

local function apply_fixture(revision)
	local data,state=fixture()
	state.player.surface=state.surface
	state._preview_environment=nil
	state._apply_after_preview=true
	state.belt_target=data.preview.belt_target
	data.preview.sprite_renderings={surface=state.surface,revision=revision,area={{-89,-70},{28,96}}}
	state._preview_specs={{name="entity-ghost",inner_name="belt",position={-85.5,91.5}}}
	cache.begin(state)
	return data,state
end
data,state=apply_fixture(1)
local area=state._apply_environment.area
check(area[1][1]==-89 and area[1][2]==-70 and area[2][1]==47 and area[2][2]==96,"Apply lost the mine or station bounds")
check(cache.can_build(state,data),"unchanged station outside the default margin triggered a replan")
do
	local obstacles=require("mpp.obstacles")
	local entity_bounds=obstacles.entity_bounds
	local probes=0
	obstacles.entity_bounds=function(...)
		probes=probes+1
		return entity_bounds(...)
	end
	local original=state._preview_specs
	local specs={}
	state._preview_specs=specs
	prototypes.entity.long={tile_width=4,tile_height=1,has_flag=function() return false end,
		collision_box={left_top={x=-1.9,y=-.4},right_bottom={x=1.9,y=.4}}}
	for index=1,400 do
		specs[index]={name="entity-ghost",inner_name="long",direction=index%2==0 and 4 or 0,
			position={x=index%90-70.5,y=(index*3)%80-30.5}}
	end
	check(cache.can_build(state,data) and probes==4,"bounds checks should use two extrema per rotation")
	specs[27].position={x=46,y=10}
	check(not cache.can_build(state,data),"east edge missed an overhanging footprint")
	specs[27].direction=4
	check(cache.can_build(state,data),"rotated narrow side used horizontal bounds")
	specs[27].position={x=0,y=-69}
	check(not cache.can_build(state,data),"north edge missed a rotated footprint")
	state._preview_specs={{name="tile-ghost",position={46,95}}}
	check(cache.can_build(state,data),"a tile ending exactly on the boundary was rejected")
	state._preview_specs[1].position={46,96}
	check(not cache.can_build(state,data),"landfill beyond the captured area was accepted")
	state._preview_specs=original
	obstacles.entity_bounds=entity_bounds
end
local distant=entity("container",{object=true})
distant.position={x=-85.5,y=91.5}
distant.bounding_box={left_top={x=-85.9,y=91.1},right_bottom={x=-85.1,y=91.9}}
entities={distant}
check(not cache.can_build(state,data),"changed station surroundings bypassed revalidation")
entities={}
state._preview_specs[1].position={-95.5,91.5}
check(not cache.can_build(state,data),"new route outside the snapshot was accepted")
data,state=apply_fixture(0)
check(not cache.can_build(state,data),"stale render bounds extended the Apply snapshot")
data,state=apply_fixture(nil)
check(not cache.can_build(state,data),"legacy render bounds extended the Apply snapshot")

data,state,ore=fixture()
state._preview_environment=nil
state._resource_positions={x={5},y={6}}
local position_reads=0
ore.position=nil
setmetatable(ore,{__index=function(_,key)
	if key=="position" then position_reads=position_reads+1;return {x=5,y=6} end
end})
cache.begin(state)
check(position_reads==0 and not state._resource_positions,"grid setup reread the captured resource position")
cache.capture(state);cache.complete(state,data.preview)
check(position_reads==1 and data.preview.output_basis,"snapshot reuse bypassed completion checks")
ore.position={x=5.5,y=6}
check(not cache.resume(data),"a moved resource reused its initial position")

data,state,ore=fixture()
local reads,ore_position=0,ore.position
ore.position=nil
setmetatable(ore,{__index=function(_,key)
	if key=="position" then reads=reads+1;return {x=ore_position.x,y=ore_position.y} end
end})
check(cache.resume(data) and reads==1,"cached resource validation reads native position more than once")
data.preview.output_basis.environment.resources={{entity=ore,amount=100,x=5,y=6}}
check(not cache.resume(data),"legacy cache representation should fall back to a full replan")
data,state=fixture();data.choices.output_balance_choice=nil
check(not cache.resume(data),"removing a saved option retained obsolete output geometry")
data,state=fixture();state._preview_environment=nil;state._beacon_logistics=true
cache.begin(state)
check(not state._preview_environment,"logistics beacon layout created an unused output cache")
print("Preview output cache: "..count.." reuse, invalidation, diagnostics and isolation checks passed")

-- Preindexing is independent of the mutable world and cannot grant a cache hit.
do
 local placement=require("mpp.balancer_placement")
 local original=placement.index_mine
 local passes=0
 placement.index_mine=function(snapshot,part)
  assert(snapshot.planned and not snapshot._collected_ghosts)
  passes=passes+1
  part.mask={rows={[1]={[1]=true}},x1=1,x2=1,y1=1,y2=1}
  part.index=passes+1
  return passes==6
 end
 local d=fixture()
 local basis=d.preview.output_basis
 local ore=basis.environment.resources
 for i=2,7000 do
  ore.entities[i]={valid=true,amount=100,position={x=5,y=6}}
  ore.amounts[i],ore.x[i],ore.y[i]=100,5,6
 end
 local running,pending=cache.resume(d,true)
 assert(not running and pending and passes==4 and not basis.mask and basis.mask_work.index==5)
 running,pending=cache.resume(d,true)
 assert(not running and pending and passes==6 and basis.mask and not basis.mask_work)
 ore.entities[7000].amount=99
 running,pending=cache.resume(d,true)
 assert(not running and not pending,"prepared mask bypassed final resource checks")
 d.preview.resource_check,d.preview.world_check=nil,nil
 ore.entities[7000].amount=100
 repeat running,pending=cache.resume(d,true) until not pending
 assert(running and passes==6,"validated topology was indexed twice")
 placement.index_mine=original
 print("First placement cache: staged occupancy, invalidation and reuse passed")
end
