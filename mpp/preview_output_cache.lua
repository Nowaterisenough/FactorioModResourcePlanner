local util = require("mpp.mpp_util")
local terrain = require("mpp.terrain")
local obstacles = require("mpp.obstacles")
local bounds = require("mpp.preview_bounds")
local planner = require("mpp.belt_planner")
local train_station = require("mpp.train_station")
local common = require("layouts.common")
local work=require("mpp.preview_construction")
local renderer=require("mpp.preview_renderer")
local placement=require("mpp.balancer_placement")
local cache = {}
local geometry_revision = 40

local function equal(a,b)
	if a==b then return true end
	if type(a)~="table" or type(b)~="table" then return false end
	for k,v in pairs(a) do if not equal(v,b[k]) then return false end end
	for k in pairs(b) do if a[k]==nil then return false end end
	return true
end

local function options(choices)
	local result=table.deepcopy(choices)
	-- Activating the output tool alone does not change the mining layout.
	result.belt_planner_choice=nil
	return result
end

local output_options={belt_planner_choice=true,output_balance_choice=true,output_belt_count_choice=true}
for _, field in ipairs(train_station.output_choice_fields) do output_options[field] = true end
local function mining_output_budget(choices)
	if not choices.belt_merge_choice then return nil end
	return choices.output_station_choice and train_station.output_count(choices)
		or choices.output_balance_choice and (choices.output_belt_count_choice or 8) or nil
end

local function same_options(saved,choices)
	-- Station length and equivalent balancer/station outputs only change the
	-- outlet. A different capacity budget can change the mining corridors.
	if mining_output_budget(saved)~=mining_output_budget(choices) then return false end
	for k,v in pairs(choices) do
		if not output_options[k] and not equal(saved[k],v) then return false end
	end
	for k in pairs(saved) do if not output_options[k] and choices[k]==nil then return false end end
	return true
end

local function world(state,area,choices,result,seen)
	result=result or {entities={},tiles={},force=state.player.force.index,
		productivity=state.player.force.mining_drill_productivity_bonus,
		stack=state.player.force.belt_stack_size_bonus,effects=table.deepcopy(state.surface.global_effect)}
	for _,e in pairs(obstacles.find_candidates(state.surface,area)) do
		if e.valid and not (seen and seen[e]) and obstacles.blocks_layout(e,choices) then
			if seen then seen[e]=true end
			local p,b=e.position,e.bounding_box
			local row=table.concat({e.name,e.type=="entity-ghost" and e.ghost_name or "",p.x,p.y,e.direction,
				e.quality.name,e.force.index,b.left_top.x,b.left_top.y,b.right_bottom.x,b.right_bottom.y},":")
			result.entities[row]=(result.entities[row] or 0)+1
		end
	end
	for _,tile in pairs(terrain.find_hazard_tiles(state.surface,area)) do
		local position=tile.position
		result.tiles[position.x..","..position.y]=tile.name
	end
	return result
end

local function resources_match(snapshot,first,last)
	-- Older development saves have per-resource records; rebuild their basis.
	local entities,amounts,columns,rows=snapshot.entities,snapshot.amounts,snapshot.x,snapshot.y
	if not entities then return false end
	for i=first or 1,last or #entities do
		local entity=entities[i]
		if not entity.valid or entity.amount~=amounts[i] then return false end
		local p=entity.position
		if p.x~=columns[i] or p.y~=rows[i] then return false end
	end
	return true
end

local function trimmed(state,target,choices)
	return not state._capacity_rows and choices.belt_planner_choice==true and target~=nil
		and not choices.belt_merge_choice and not choices.output_balance_choice and not choices.output_station_choice
		and target.direction==util.bp_direction[state.direction_choice][defines.direction.west]
end

local function environment(state,data,positions)
	local c=state.coords
	local margin=state.miner.area+32
	local area={{c.x1-margin,c.y1-margin},{c.x2+margin,c.y2+margin}}
	if state._apply_after_preview and state.belt_target then
		local p=state.belt_target.position
		area={{math.min(c.x1,p.x)-margin,math.min(c.y1,p.y)-margin},{math.max(c.x2,p.x)+margin,math.max(c.y2,p.y)+margin}}
		local rendered=data.preview.sprite_renderings
		if rendered and rendered.area and rendered.surface==state.surface and rendered.revision==state.preview_revision
			and rendered.revision==data.preview.revision then
			for axis=1,2 do
				area[1][axis]=math.min(area[1][axis],rendered.area[1][axis])
				area[2][axis]=math.max(area[2][axis],rendered.area[2][axis])
			end
		end
	end
	local resources=positions or {x={},y={}}
	resources.entities,resources.amounts=state.resources,{}
	for i,e in ipairs(state.resources) do
		if not e.valid then return end
		resources.amounts[i]=e.amount
		if not positions then
			local pos=e.position
			resources.x[i],resources.y[i]=pos.x,pos.y
		end
	end
	local choices=options(data.choices)
	return {geometry_revision=geometry_revision,area=area,resources=resources,
		choices=choices,world=world(state,area,choices)}
end

function cache.begin(state)
	local positions=state._resource_positions
	state._resource_positions=nil
	if state.lightning_rod_choice or not state.preview_only or state._force_build_mode or state._preview_environment or state._apply_environment
		or state.layout_choice=="blueprints" or state.layout_choice=="oil" then return end
	local data=storage.players[state.player.index]
	if not data or not data.preview then return end
	if state._apply_after_preview then
		if not state._native_build_mode then state._apply_environment=environment(state,data,positions) end
	elseif not state._beacon_logistics then state._preview_environment=environment(state,data,positions) end
end

function cache.can_build(state,data)
	local env=state._apply_environment
	if not env or state.player.surface~=state.surface or state.requires_fluid and not state.player.force.mining_with_fluid
		or (state._obstacle_skipped or 0)>0 or not equal(env.choices,options(data.choices))
		or not resources_match(env.resources) or not equal(env.world,world(state,env.area,env.choices)) then return false end
	local groups,lower,upper={},env.area[1],env.area[2]
	for _,spec in ipairs(state._preview_specs) do
		local pos=spec.position
		local column,row=pos.x or pos[1],pos.y or pos[2]
		if spec.name=="entity-ghost" then
			bounds.include(groups,spec,column,row)
		elseif column<lower[1] or row<lower[2] or column+1>upper[1] or row+1>upper[2] then
			return false
		end
	end
	local area=bounds.area(groups)
	return not area or area[1][1]>=lower[1] and area[1][2]>=lower[2]
		and area[2][1]<=upper[1] and area[2][2]<=upper[2]
end

function cache.capture(state)
	local environment=state._preview_environment
	if not environment or environment.geometry_revision~=geometry_revision or state.preview_error or state._apply_after_preview
		or state.beacon_choice~="none" and not state._beacon_rows then return end
	-- Save only routing occupancy, not the ore convolution grid or discarded attempts.
	local occupied={}
	for y,row in pairs(state.grid) do
		for x,tile in pairs(row) do if tile.built_thing then
			occupied[y]=occupied[y] or {};occupied[y][x]={built_thing=tile.built_thing}
		end end
	end
	local planned={}
	for _,list in ipairs{state.builder_miners or {},state.builder_pipes or {},state.builder_belts or {},
		state.builder_power_poles or {},state.builder_lamps or {},state.builder_beacons or {},state.builder_all or {},
		state._outlet_reserved or state._ore_filter_reserved or {}} do
		for _,spec in ipairs(list) do
			planned[#planned+1]={name=spec.name,grid_x=spec.grid_x,grid_y=spec.grid_y,direction=spec.direction,type=spec.type}
		end
	end
	state._output_basis={geometry_revision=geometry_revision,occupied=occupied,planned=planned,trimmed=trimmed(state,state.belt_target,state),
		environment=environment,_capacity_rows=state._capacity_rows,local_outlets=state._local_outlets,
		direct_splitter_outlets=state._direct_splitter_outlets}
end

function cache.complete(state,draft)
	if state._from_output_cache or not state._output_basis or state.preview_error
		or (state._obstacle_skipped or 0)>0 or not state._output_preview_range then return end
	local basis=state._output_basis
	if basis.geometry_revision~=geometry_revision then return end
	local env=basis.environment
	if not resources_match(env.resources) or not equal(env.world,world(state,env.area,env.choices)) then return end
	local range=state._output_preview_range
	basis.before,basis.after,basis.static_specs={},{},{}
	for i,spec in ipairs(state._preview_specs) do
		-- The full planner deduplicates shared mining/output landfill. A layout
		-- captured with landfill needs the full path so none of those tiles are lost.
		if spec.name=="tile-ghost" then return end
		if i<range[1] or i>range[2] then
			local list=i<range[1] and basis.before or basis.after
			list[#list+1]=spec;basis.static_specs[spec]=true
		end
	end
	basis.spec=common.create_belt_planner_specification(state)
	if not basis.spec then return end
	basis.state={}
	for _,key in ipairs{"player","surface","resources","coords","direction_choice","belt_choice","belt_quality_choice",
		"belts","belt","miner","belt_count","statistics_choice","beacon_summary","preview_warning","_previous_state"} do
		basis.state[key]=state[key]
	end
	local attempt=state.best_attempt
	basis.state.best_attempt={sx=attempt.sx,sy=attempt.sy,
		heuristics=attempt.heuristics and {unconsumed=attempt.heuristics.unconsumed}}
	draft.output_basis=basis
end

function cache.resume(data,incremental)
	local draft=data.preview
	local basis=draft.output_basis
	if not basis or basis.geometry_revision~=geometry_revision or not draft.belt_target then return end
	local env,source=basis.environment,basis.state
	if not source.surface.valid or source.surface~=draft.surface or not source.player.valid
		or (basis.direct_splitter_outlets~=nil and basis.direct_splitter_outlets~=(data.choices.belt_planner_choice==true))
		or not same_options(env.choices,data.choices) then return end
	-- A layout that chose every outlet locally never used the direction-dependent
	-- tail trim. Older saves without this flag still require the comparison.
	if not basis.local_outlets and basis.trimmed~=trimmed({_capacity_rows=basis._capacity_rows,
		direction_choice=source.direction_choice},draft.belt_target,data.choices) then return end
	local snapshot=env.resources
	if not snapshot.entities then return end
	local first=draft.resource_check or 1
	local last=incremental and math.min(first+3071,#snapshot.entities) or #snapshot.entities
	if not resources_match(snapshot,first,last) then return end
	draft.resource_check=last+1
	-- Only precalculate the immutable mine footprint. World and resource
	-- checks must still finish before a route can consume this mask.
	if incremental and last<#snapshot.entities and not basis.mask then
		local part=basis.mask_work
		if not part then
			part=planner.start_plan{coords=source.coords,direction_choice=source.direction_choice,planned=basis.planned}
			basis.mask_work=part
		end
		for _=1,4 do
			if placement.index_mine(part.state,part) then
				basis.mask=part.mask;basis.mask_work=nil
				break
			end
		end
	end
	local area=env.area
	if incremental and area[2][2]-area[1][2]>64 then
		local scan=draft.world_check or {y=area[1][2],seen={}}
		draft.world_check=scan
		if scan.y<area[2][2] then
			local stop=math.min(area[2][2],scan.y+48)
			scan.result=world(source,{{area[1][1],scan.y},{area[2][1],stop}},env.choices,scan.result,scan.seen)
			scan.y=stop
		end
		if scan.y<area[2][2] or last<#snapshot.entities then return nil,true end
		draft.world_check=nil
		if not equal(env.world,scan.result) then return end
	else
		if last<#snapshot.entities then return nil,true end
		if not equal(env.world,world(source,area,env.choices)) then return end
	end
	draft.resource_check=nil
	local state={}
	for k,v in pairs(data.choices) do state[k]=v end
	for k,v in pairs(source) do state[k]=v end
	state.type="layout";state.layout_choice="simple";state._callback="refresh_output";state.tick=0
	state.preview_only=true;state.preview_revision=draft.revision;state.belt_target=table.deepcopy(draft.belt_target)
	state._from_output_cache=true;state._output_basis=basis;state._preview_specs={};state._render_objects={}
	return state
end

function cache.refresh(state)
	local basis=state._output_basis
	if not state._output_work then
		local connection,err
		if state._routing_job then connection=state._routing_job.state
		else connection,err=planner.create_state(basis.spec,state.belt_target,state) end
		local routes,issues={},{}
		if connection then
			connection.preview_only=true
			connection.planned=basis.planned
			connection._mine_tiles=basis.occupied
			connection._mine_mask=basis.mask
			if not state._routing_job then
				state._routing_job=planner.start_plan(connection)
				if basis.mask_work then
					state._routing_job.mask=basis.mask_work.mask
					state._routing_job.index=basis.mask_work.index
					basis.mask_work=nil
				end
			end
			local ok,result,diagnostic=work.route(state._routing_job)
			basis.mask=connection._mine_mask
			if ok==nil then return true end
			state._routing_job=nil
			if ok then routes=result;state.balanced_output_count=connection.balanced_output_count
			else err=result;routes=diagnostic and diagnostic.routes or {};issues=diagnostic and diagnostic.issues or {} end
			connection._preview_specs={}
			state._output_work=work.begin(connection,routes,false,not err and basis.belt_cache)
		end
		if err and #issues==0 then issues={{position=state.belt_target.position,reason=err}} end
		state._preview_issues=issues;state.preview_error=err
		if #routes>work.budget then return true end
	end
	if state._output_work then
		if not work.step(state._output_work,work.budget*4) then
			if not state.preview_error then
				-- Leave room to index the mine prefix when a batch reuses belts.
				local capacity=state._output_work.previous and 9 or 6
				state._render_prep=renderer.prepare_output(state._render_prep,basis.before,state._output_work.state._preview_specs,work.budget*capacity)
			end
			return true
		end
		if not state.preview_error then basis.belt_cache=state._output_work.belts end
		state._preview_specs=state._output_work.state._preview_specs
		state._output_work=nil
	end
	local combined={}
	for _,spec in ipairs(basis.before) do combined[#combined+1]=spec end
	for _,spec in ipairs(state._preview_specs) do combined[#combined+1]=spec end
	for _,spec in ipairs(basis.after) do combined[#combined+1]=spec end
	state._preview_specs=combined
	return "finish"
end

return cache
