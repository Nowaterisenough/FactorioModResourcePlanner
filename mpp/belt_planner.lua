local builder = require("mpp.builder")
local util = require("mpp.mpp_util")
local obstacles = require("mpp.obstacles")
local EAST, NORTH, SOUTH, WEST, ROTATION = util.directions()
local floor, min, max, abs = math.floor, math.min, math.max, math.abs
local terrain = require("mpp.terrain")
local output_balancer = require("mpp.output_balancer")
local placement = require("mpp.balancer_placement")
local train_station = require("mpp.train_station")
local belt_load = require("mpp.belt_load")
local forced_build = require("mpp.forced_build")
local belt_planner = {}
local blueprint_name = "mpp-blueprint-belt-planner"
local station_cursor_version = 13
local fluid_output = require("oil.output")
local search_directions={WEST,NORTH,SOUTH,EAST}

---@class BeltinatorState : TaskState
---@field belt_specification BeltPlannerSpecification
---@field belt_target {position: MapPosition, direction: defines.direction}
---@field belt_x number
---@field belt_y number
---@field belt_direction defines.direction
---@field belt_choice string
---@field belt_quality_choice string?
---@field planned GhostSpecification[]?
---@field grid Grid?
---@field _collected_ghosts LuaEntity[]?
---@field _belt_routing boolean

local function key(x, y) return x..","..y end

local function grid_position(state, position)
	local c=state.coords
	local origin=util.revert_world(c.gx,c.gy,state.direction_choice,0,0,c.tw,c.th)
	return util.coord_convert[state.direction_choice](position.x-floor(origin[1])-0.5,
		position.y-floor(origin[2])-0.5,0,0)
end

function belt_planner.clear_belt_planner_stack(data)
	for _, spec in pairs(data.belt_planner_stack) do
		for _, object in pairs(spec._renderables or {}) do
			if object.valid then object.destroy() end
		end
	end
	data.belt_planner_stack = {}
end

function belt_planner.push_belt_planner_step(player, spec)
	local index = type(player) == "number" and player or player.index
	table.insert(storage.players[index].belt_planner_stack, spec)
end

local function orient_cursor_entities(entities, direction)
	local delta = util.direction_coord[direction]
	for i, entity in ipairs(entities) do
		entity.direction = direction
		entity.position = {x=-delta.y*(i-0.5)-delta.x*0.5, y=delta.x*(i-0.5)-delta.y*0.5}
	end
	return entities
end

local function cursor_direction(entities, event)
	local direction = entities[1].direction or NORTH
	if event.flip_horizontal then direction = (-direction) % ROTATION end
	if event.flip_vertical then direction = (SOUTH-direction) % ROTATION end
	return (direction + (event.direction or NORTH)) % ROTATION
end

local function configure_station_grid(stack)
	stack.blueprint_snap_to_grid={x=2,y=2}
	stack.blueprint_absolute_snapping=true
	stack.blueprint_position_relative_to_grid={x=0,y=0}
end

local function station_grid_matches(stack)
	local grid=stack.blueprint_snap_to_grid
	local offset=stack.blueprint_position_relative_to_grid
	return grid and grid.x==2 and grid.y==2 and stack.blueprint_absolute_snapping
		and offset and offset.x==0 and offset.y==0
end

local function station_cursor_entities(layout,direction,mirror)
	if layout.fluid_station then return fluid_output.cursor_entities(layout.fluid_station,direction,mirror) end
	return train_station.cursor_entities(layout,direction,mirror)
end

local function set_station_cursor(data,stack,layout,direction,signature,label)
	data.belt_cursor_station_signature=signature
	data.belt_cursor_station_layout=layout
	data.belt_cursor_station_variants=nil
	data.belt_cursor_restore=nil
	stack.set_blueprint_entities({})
	stack.set_blueprint_entities(station_cursor_entities(layout,direction,data.belt_cursor_mirror))
	configure_station_grid(stack)
	stack.label=label
	return stack
end

local function queue_station_cursor(data,stack)
	local layout=data.belt_cursor_station_layout
	if not layout then return end
	data.belt_cursor_restore={entities=station_cursor_entities(layout,data.belt_cursor_direction,
		data.belt_cursor_mirror),tick=game.tick+1,station=true,label=stack.label}
	stack.set_blueprint_entities({})
	script.on_event(defines.events.on_tick,task_runner_handler)
end

function belt_planner.rotate_cursor(player, event, reverse)
	local stack = player.cursor_stack
	if not stack or not stack.valid_for_read or stack.name ~= blueprint_name then return false end
	local data = storage.players[player.index]
	local entities = stack.get_blueprint_entities() or {}
	local direction = data.belt_cursor_direction
		or ((entities[1] and entities[1].direction or NORTH) + (event.cursor_direction or NORTH)) % ROTATION
	data.belt_cursor_direction = (direction + (reverse and -EAST or EAST)) % ROTATION
	if data.belt_cursor_station_layout then queue_station_cursor(data,stack) end
	return true
end

function belt_planner.flip_cursor(player, horizontal)
	local stack = player.cursor_stack
	if not stack or not stack.valid_for_read or stack.name ~= blueprint_name then return end
	local data = storage.players[player.index]
	local entities = stack.get_blueprint_entities() or {}
	local direction = data.belt_cursor_direction or (entities[1] and entities[1].direction) or NORTH
	data.belt_cursor_direction = ((horizontal and 0 or SOUTH)-direction) % ROTATION
	if data.belt_cursor_station_layout then
		data.belt_cursor_mirror=not data.belt_cursor_mirror
		queue_station_cursor(data,stack)
	end
	return true
end

local function station_cursor_geometry(spec)
	local inputs=train_station.core_inputs(spec.count,spec.station_choices,spec.belt_choice)
	return train_station.geometry(inputs,spec.station_choices,spec.belt_choice)
end

function belt_planner.update_blueprint(player, spec, station_layout)
	local stack = player.cursor_stack
	if not stack or not stack.valid_for_read or stack.name ~= blueprint_name then return end
	local entities = stack.get_blueprint_entities() or {}
	local data = storage.players[player.index]
	if spec.fluid_station then
		local choices=spec.fluid_station
		local heads=choices.output_locomotive_count_choice or 2
		local wagons=choices.output_wagon_count_choice or 4
		local rear=choices.output_rear_count_choice or 0
		local direction=data.belt_cursor_direction or NORTH
		local signature=table.concat({"oil",station_cursor_version,heads,wagons,rear,choices.pipe_choice,
			choices.pipe_quality_choice,direction,tostring(data.belt_cursor_mirror)},":")
		if data.belt_cursor_station_signature==signature and #entities>0 and station_grid_matches(stack) then return stack end
		local label=heads.." [item=locomotive] + "..wagons.." [item=fluid-wagon]"..(rear>0 and " + "..rear.." [item=locomotive]" or "")
		return set_station_cursor(data,stack,{fluid_station=choices},direction,signature,label)
	end
	if spec.station_choices then
		local layout,err=station_layout
		if not layout then layout,err=station_cursor_geometry(spec) end
		if not layout then
			data.belt_cursor_station_layout=nil
			data.belt_cursor_station_signature=nil
			data.belt_cursor_station_variants=nil
			belt_planner.release_cursor(data,player)
			player.print(err)
			return
		end
		local direction=data.belt_cursor_direction or NORTH
		local choices = spec.station_choices
		local signature=table.concat({station_cursor_version,spec.count,layout.locomotives,layout.rear or 0,layout.wagons,layout.outputs,spec.belt_choice,
			choices.pole_choice or "medium-electric-pole",choices.pole_quality_choice or "normal",
			choices.station_chest_choice or "",choices.station_chest_quality_choice or "normal",
			choices.station_inserter_choice or "",choices.station_inserter_quality_choice or "normal",
			tostring(choices.station_sync_choice==true),
			direction,tostring(data.belt_cursor_mirror)},":")
		if data.belt_cursor_station_signature==signature and #entities==#layout.specs and station_grid_matches(stack) then return stack end
		local label=layout.locomotives.." [item=locomotive] + "..layout.wagons.." [item=cargo-wagon]"..((layout.rear or 0)>0 and " + "..layout.rear.." [item=locomotive]" or "").." | "..layout.outputs.." [item="..spec.belt_choice.."]"
		return set_station_cursor(data,stack,layout,direction,signature,label)
	end
	if data.belt_cursor_station_layout then
		stack.set_blueprint_entities({});entities={}
		stack.blueprint_snap_to_grid=nil
		stack.blueprint_absolute_snapping=false
		data.belt_cursor_station_layout=nil;data.belt_cursor_station_signature=nil;data.belt_cursor_station_variants=nil
	end
	local quality = spec.belt_quality_choice or "normal"
	local count = spec.output_count or spec.count
	if #entities == count and entities[1].name == spec.belt_choice
		and (entities[1].quality or "normal") == quality then return stack end
	local direction = data.belt_cursor_direction or (entities[1] and entities[1].direction) or NORTH
	entities = {}
	for i=1,count do
		entities[i] = {entity_number=i, name=spec.belt_choice, quality=quality,
			position={x=i-0.5,y=0.5}, direction=NORTH,
			tags={mpp_belt_planner=i==1 and "main" or "delete"}}
	end
	data.belt_cursor_restore = nil
	data.belt_cursor_direction = direction
	stack.set_blueprint_entities(orient_cursor_entities(entities, direction))
	stack.label = count.." x [entity="..spec.belt_choice.."]"
	return stack
end

function belt_planner.give_blueprint(state, spec)
	local player = state.player
	local layout,err
	if spec.station_choices then
		layout,err=station_cursor_geometry(spec)
		if not layout then return nil,err end
	end
	local stack = player.cursor_stack
	if not stack or not stack.valid_for_read or stack.name ~= blueprint_name then
		if not player.clear_cursor() then return end
		player.cursor_stack.set_stack(blueprint_name)
		local data = storage.players[player.index]
		data.belt_cursor_direction = data.belt_cursor_direction
			or (data.preview and data.preview.belt_target and data.preview.belt_target.direction)
			or data.belt_planner_direction or NORTH
	end
	player.cursor_stack_temporary = true
	return belt_planner.update_blueprint(player, spec, layout)
end

function belt_planner.take_cursor_target(player, event)
	local stack = player.cursor_stack
	if not stack or not stack.valid_for_read or stack.name ~= blueprint_name then return end
	local entities = stack.get_blueprint_entities()
	if not entities or #entities == 0 then return end
	local data = storage.players[player.index]
	if data.belt_cursor_station_layout then
		local direction=((data.belt_cursor_direction or NORTH)+(event.direction or NORTH))%ROTATION
		data.belt_cursor_direction=direction
		data.belt_planner_direction=direction
		queue_station_cursor(data,stack)
		return {position={x=floor(event.position.x/2)*2+1,y=floor(event.position.y/2)*2+1},
			direction=direction,mirror=data.belt_cursor_mirror==true}
	end
	local direction = cursor_direction(entities, event)
	local delta = util.direction_coord[direction]
	if not delta then return end
	local half_width = (#entities-1)/2
	local position = {x=floor(event.position.x+delta.y*half_width)+0.5,
		y=floor(event.position.y-delta.x*half_width)+0.5}
	-- Empty the blueprint before construction so blocked clicks also select a target without issuing orders.
	data.belt_cursor_direction = direction
	data.belt_planner_direction = direction
	-- Clearing resets the engine's held rotation, so bake the visible direction into the restored entities.
	data.belt_cursor_restore = {entities=orient_cursor_entities(entities, direction), tick=game.tick+1}
	stack.set_blueprint_entities({})
	return {position=position, direction=direction}
end

function belt_planner.has_pending_cursor()
	for _, data in pairs(storage.players or {}) do
		if data.belt_cursor_restore then return true end
	end
	return false
end

function belt_planner.restore_cursors()
	for index, data in pairs(storage.players) do
		local pending = data.belt_cursor_restore
		if pending and game.tick >= pending.tick then
			data.belt_cursor_restore = nil
			local player = game.get_player(index)
			local stack = player and player.cursor_stack
			if stack and stack.valid_for_read and stack.name == blueprint_name
				and not stack.get_blueprint_entities() then
				local station=pending.station or data.belt_cursor_station_layout
				stack.set_blueprint_entities(pending.entities)
				if station then
					-- Clearing entities also clears the blueprint's absolute rail grid.
					configure_station_grid(stack)
					if pending.label then stack.label=pending.label end
					player.cursor_stack_temporary=true
				end
			end
		end
	end
end

function belt_planner.release_cursor(data, player)
	data.belt_cursor_restore = nil
	player = player or data.preview and game.get_player(data.preview.player_index)
		or data.last_state and data.last_state.player
	if not player then return end
	local stack = player.cursor_stack
	if stack and stack.valid_for_read and (stack.name == blueprint_name or stack.name == "mpp-belt-planner") then
		player.clear_cursor()
	end
end

---@return BeltinatorState?, LocalisedString?
function belt_planner.create_state(spec, target, choices)
	local outputs=choices.output_station_choice and train_station.output_count(choices)
		or choices.output_balance_choice and output_balancer.output_count(spec,choices)
	local loss=spec.lane_capacity and belt_load.loss_percent(spec,spec.lane_capacity,outputs)
	local c, pos = spec.coords, target.position
	local range = (choices.output_balance_choice or choices.output_station_choice) and 512 or 100
	-- Large patches still need room outside their boundary for a many-belt outlet.
	if pos.x<c.gx-range or pos.x>c.gx+c.w+range
		or pos.y<c.gy-range or pos.y>c.gy+c.h+range then
		return nil, {"mpp.msg_belt_planner_err_too_far"}
	end
	local x,y = grid_position(spec,pos)
	local direction = util.clamped_rotation(-defines.direction[spec.direction_choice]-EAST, target.direction)
	return train_station.copy_choices(choices, {
		type="belt_planner", player=spec.player, surface=spec.surface, coords=c,
		preview_warning=belt_load.output_warning(spec.minimum_output_count,outputs,loss),
		direction_choice=spec.direction_choice, belt_specification=spec,
		belt_x=floor(x+0.5), belt_y=floor(y+0.5), belt_direction=direction,
		belt_choice=spec.belt_choice, belt_quality_choice=spec.belt_quality_choice,
		belt_target=target, _belt_routing=true,
		planned=spec.outlet_reserved or spec.ore_filter_reserved,
		_force_build_mode=choices._force_build_mode,
		output_balance_choice=choices.output_balance_choice==true,
		output_belt_count_choice=choices.output_belt_count_choice or output_balancer.default_count,
		cliff_mode_choice=choices.cliff_mode_choice, terrain_mode_choice=choices.terrain_mode_choice,
		space_landfill_choice=choices.space_landfill_choice,
		avoid_obstacles_choice=choices.avoid_obstacles_choice,
		avoid_cliffs_choice=choices.avoid_cliffs_choice, avoid_water_choice=choices.avoid_water_choice,
		remove_entities_choice=choices.remove_entities_choice,
		remove_trees_choice=choices.remove_trees_choice, remove_rocks_choice=choices.remove_rocks_choice,
		fill_water_choice=choices.fill_water_choice, fill_lava_choice=choices.fill_lava_choice,
		fill_oil_ocean_choice=choices.fill_oil_ocean_choice, fill_ice_choice=choices.fill_ice_choice, fill_other_choice=choices.fill_other_choice,
		deconstruction_choice=choices.deconstruction_choice, landfill_choice=choices.landfill_choice,
		_previous_state=choices._previous_state, _collected_ghosts=choices._collected_ghosts,
		_deconstruction_orders=choices._deconstruction_orders,
	})
end

local function world(state, x, y)
	local c = state.coords
	local pos = util.revert_world(c.gx,c.gy,state.direction_choice,x,y,c.tw,c.th)
	return {x=pos[1], y=pos[2]}
end

-- Track arrival direction and penalize turns so equal-length routes use long straight runs.
local function path(start, finish, finish_direction, allowed, bounds, penalty, budget, progress)
	local heap, best, allowed_cells = {}, {}, {}
	local penalties=penalty and {}
	local turn_cost = 8
	local sequence,heap_size = 0,0
	local stride=math.ceil(bounds.x2-bounds.x1)+3
	local function node_key(x,y,direction)
		return ((y-bounds.y1)*stride+x-bounds.x1)*4+direction/4
	end
	local function estimate(x,y,direction)
		local dx,dy=finish.x-x,finish.y-y
		local distance=abs(dx)+abs(dy)
		if distance==0 then return 0,0 end
		local horizontal=dx>0 and EAST or WEST
		local vertical=dy>0 and SOUTH or NORTH
		local turns
		if dx==0 then turns=direction==vertical and 0 or 1
		elseif dy==0 then turns=direction==horizontal and 0 or 1
		else turns=(direction==horizontal or direction==vertical) and 1 or 2 end
		return distance+turns*turn_cost,distance
	end
	-- Heap entries and predecessor links are integer indices in dense columns.
	local scores,turn_counts,distances,xs,ys,arrivals,costs,parents,keys={},{},{},{},{},{},{},{},{}
	local saved=progress and progress.search
	if saved then
		heap,best,allowed_cells,penalties=saved.heap,saved.best,saved.allowed_cells,saved.penalties
		scores,turn_counts,distances=saved.scores,saved.turn_counts,saved.distances
		xs,ys,arrivals,costs,parents,keys=saved.xs,saved.ys,saved.arrivals,saved.costs,saved.parents,saved.keys
		sequence,heap_size=saved.sequence,saved.heap_size
	end
	local function before(a,b)
		if scores[a]~=scores[b] then return scores[a]<scores[b] end
		if turn_counts[a]~=turn_counts[b] then return turn_counts[a]<turn_counts[b] end
		if distances[a]~=distances[b] then return distances[a]<distances[b] end
		return a<b
	end
	local function push(score,turns,distance,x,y,dir,cost,parent,key)
		sequence=sequence+1
		local node=sequence
		scores[node],turn_counts[node],distances[node]=score,turns,distance
		xs[node],ys[node],arrivals[node]=x,y,dir
		costs[node],parents[node],keys[node]=cost,parent,key
		heap_size=heap_size+1
		local i = heap_size
		while i>1 do
			local parent=floor(i/2)
			if not before(node,heap[parent]) then break end
			heap[i]=heap[parent];i=parent
		end
		heap[i]=node
	end
	local function pop()
		local node, tail = heap[1],heap[heap_size]
		heap[heap_size]=nil
		heap_size=heap_size-1
		if heap_size>0 then
			local i=1
			-- The tail usually belongs near a leaf; descend first, then sift it back up.
			while i*2<=heap_size do
				local child=i*2
				if child<heap_size and before(heap[child+1],heap[child]) then child=child+1 end
				heap[i]=heap[child]; i=child
			end
			while i>1 do
				local parent=floor(i/2)
				if not before(tail,heap[parent]) then break end
				heap[i]=heap[parent];i=parent
			end
			heap[i]=tail
		end
		return node
	end
	if not saved then
		if start.x==finish.x and start.y==finish.y and WEST==(finish_direction+SOUTH)%ROTATION then return end
		local distance=abs(start.x-finish.x)+abs(start.y-finish.y)
		if budget and (budget.remaining<=0 or budget.total and budget.total.remaining<=0) then return end
		if distance>0 then
			-- A sealed destination cannot be reached, regardless of turns or congestion costs.
			local entry=false
			for _,dir in ipairs(search_directions) do
				if dir~=(finish_direction+SOUTH)%ROTATION then
					local delta=util.direction_coord[dir]
					local x,y=finish.x-delta.x,finish.y-delta.y
					if x==start.x and y==start.y then entry=true;break end
					if x>=bounds.x1 and x<=bounds.x2 and y>=bounds.y1 and y<=bounds.y2 then
						local cell=node_key(x,y,dir)-dir/4
						local passable=not not allowed(x,y)
						allowed_cells[cell]=passable
						if passable then entry=true;break end
					end
				end
			end
			if not entry then return end
		end
		local cost=distance==0 and WEST~=finish_direction and turn_cost or 0
		local k=node_key(start.x,start.y,WEST)
		best[k]=cost
		push(cost+estimate(start.x,start.y,WEST),0,distance,start.x,start.y,WEST,cost,nil,k)
	end
	local visits=0
	local limit=min(131072,budget and budget.remaining or math.huge,budget and budget.total and budget.total.remaining or math.huge)
	while heap_size>0 and visits<limit do
		if progress and visits>=256 then
			progress.search={heap=heap,best=best,allowed_cells=allowed_cells,penalties=penalties,scores=scores,
				turn_counts=turn_counts,distances=distances,xs=xs,ys=ys,arrivals=arrivals,costs=costs,parents=parents,
				keys=keys,sequence=sequence,heap_size=heap_size}
			return nil,true
		end
		local node=pop()
		local nx,ny,arrival,previous_cost=xs[node],ys[node],arrivals[node],costs[node]
		if previous_cost==best[keys[node]] then
			visits=visits+1
			if budget then
				budget.remaining=budget.remaining-1
				if budget.total then budget.total.remaining=budget.total.remaining-1 end
			end
			if nx==finish.x and ny==finish.y then
				local result={}
				while node do result[#result+1]={x=xs[node],y=ys[node]}; node=parents[node] end
				local ordered={}
				for i=#result,1,-1 do ordered[#ordered+1]=result[i] end
				return ordered
			end
			for direction_index=1,4 do
				local dir=search_directions[direction_index]
				if dir==(arrival+SOUTH)%ROTATION then goto continue end
				local delta=util.direction_coord[dir]
				local x,y=nx+delta.x,ny+delta.y
				if x==finish.x and y==finish.y and dir==(finish_direction+SOUTH)%ROTATION then goto continue end
				if x<bounds.x1 or x>bounds.x2 or y<bounds.y1 or y>bounds.y2 then goto continue end
				local k=node_key(x,y,dir)
				local cell=k-dir/4
				local extra=0
				if penalties then
					extra=penalties[cell]
					if extra==nil then extra=penalty(x,y);penalties[cell]=extra end
				end
				local turning=dir~=arrival
				local turns=turn_counts[node]+(turning and 1 or 0)
				local cost=previous_cost+1+(turning and turn_cost or 0)+extra
				if x==finish.x and y==finish.y and dir~=finish_direction then
					cost=cost+turn_cost
					turns=turns+1
				end
				if not best[k] or cost<best[k] then
					-- Occupancy and congestion are fixed within a search, independent of arrival direction.
					local passable=allowed_cells[cell]
					if passable==nil then passable=allowed(x,y);allowed_cells[cell]=passable end
					if not passable then goto continue end
					local remaining,distance=estimate(x,y,dir)
					best[k]=cost
					push(cost+remaining,turns,distance,x,y,dir,cost,node,k)
				end
				::continue::
			end
		end
	end
end

local function straight_segments(points, allowed, compact)
 -- These paths contain only a few axis-aligned segments. Detect self-crossings
 -- on segments (excluding the shared turning cell), not with a hash per tile.
 local first=points[1]
 local segments={{first.x,first.y,first.x,first.y}}
 for i=2,#points do
  local previous,finish=points[i-1],points[i]
  local dx,dy=finish.x-previous.x,finish.y-previous.y
  if dx~=0 and dy~=0 then return end
  local distance=abs(dx)+abs(dy)
  if distance%1~=0 then compact=false end
  if distance>0 then
   local x,y=previous.x+dx/distance,previous.y+dy/distance
   local x1,y1,x2,y2=min(x,finish.x),min(y,finish.y),max(x,finish.x),max(y,finish.y)
   for _,other in ipairs(segments) do
    if x1<=other[3] and x2>=other[1] and y1<=other[4] and y2>=other[2] then return end
   end
   segments[#segments+1]={x1,y1,x2,y2}
  end
 end
 local route=compact and {points=points} or {}
 local function append(x,y)
  if not allowed(x,y) then return false end
  if not compact then route[#route+1]={x=x,y=y} end
  return true
 end
 if not append(first.x,first.y) then return end
 for i=2,#points do
  local previous,finish=points[i-1],points[i]
  local dx,dy=finish.x-previous.x,finish.y-previous.y
  local distance=abs(dx)+abs(dy)
  if distance>0 then
   local sx,sy=dx/distance,dy/distance
   for step=1,distance do
    if not append(previous.x+sx*step,previous.y+sy*step) then return end
   end
  end
 end
 return route
end

-- Move across the rows in one straight run, as close to the mouth as
-- possible. With matching headings this needs two corners; a perpendicular
-- outlet needs only the corner that starts the transverse run.
local function single_shift_path(start, finish, dir, free)
	if finish.x>start.x then return end
	if dir~=WEST then
		if (finish.y-start.y)*util.direction_coord[dir].y<0 then return end
		return straight_segments({start,{x=finish.x,y=start.y},finish},free)
	end
	if start.y==finish.y then return straight_segments({start,finish},free) end
	-- Find the overlap of the clear longitudinal runs at each end. A bend
	-- column is viable only if its whole transverse segment is free as well.
	local nearest=start.x
	for x=finish.x,start.x do
		if not free(x,finish.y) then nearest=x-1;break end
	end
	local step=finish.y>start.y and 1 or -1
	for x=start.x,finish.x,-1 do
		if not free(x,start.y) then break end
		if x<=nearest then
			local clear=true
			for y=start.y+step,finish.y-step,step do
				if not free(x,y) then clear=false;break end
			end
			if clear then
				return straight_segments({start,{x=x,y=start.y},{x=x,y=finish.y},finish},free)
			end
		end
	end
end

-- A side exit can turn near the drills and move into its final row along the
-- side of the mine. Keep each of those runs straight. For a given departure,
-- the clear runs from the source and terminal bound the available crossover.
local function side_outlet_path(start, finish, dir, free, budget, outer_x, gather_y)
	local side=util.direction_coord[dir].y
	local width=(finish.y-start.y)*side
	if width<=0 then return end
	local minimum=width
	for d=width,1,-1 do
		if not free(finish.x,start.y+d*side) then break end
		minimum=d
	end
	local gather=max(minimum,min(width,(gather_y-start.y)*side))
	local best, best_area, first_column
	for x=start.x,outer_x,-1 do
		-- Allow one belt's width of clearance if it opens a longer run along
		-- the mine. The rectangle between that run and the terminal row is
		-- the space this lane frees compared with making the turn downstream.
		if first_column and x<first_column-1 then break end
		if not free(x,start.y) then break end
		local maximum=0
		for d=1,width do
			if not free(x,start.y+d*side) then break end
			maximum=d
		end
		if x==finish.x and maximum==width then
			return straight_segments({start,{x=x,y=start.y},finish},free)
		end
		local preferred=min(maximum,gather)
		-- Prefer crossing by the mine edge. If it is blocked, first try the
		-- nearer rows, then the remaining rows towards the terminal.
		for k=0,maximum-minimum do
			local d=preferred-k
			if d<minimum then d=preferred+(minimum-d) end
			local y=start.y+d*side
			local clear=true
			for bx=min(x,finish.x),max(x,finish.x) do
				if not free(bx,y) then clear=false;break end
			end
			if clear then
				local area=(x-finish.x)*min(d,gather)
				if not best or area>best_area then
					best={start,{x=x,y=start.y},{x=x,y=y},{x=finish.x,y=y},finish}
					best_area=area
				end
				first_column=first_column or x
				break
			end
			if budget.remaining<=0 or budget.total.remaining<=0 then break end
		end
	end
	-- The three clearance scans above already checked all four runs.
	if best then return straight_segments(best,function() return true end) end
end

local function mine_outlet_path(start, finish, dir, allowed, budget, outer_x, gather_y)
	local function free(x,y)
		if budget.remaining<=0 or budget.total.remaining<=0 then return false end
		budget.remaining=budget.remaining-1
		budget.total.remaining=budget.total.remaining-1
		return x==start.x and y==start.y or allowed(x,y)
	end
	if gather_y then
		local route=side_outlet_path(start,finish,dir,free,budget,outer_x,gather_y)
		if route then return route end
	end
	local direct=single_shift_path(start,finish,dir,free)
	if direct or dir==WEST or gather_y then return direct end
	return side_outlet_path(start,finish,dir,free,budget,outer_x,start.y)
end

-- Monotone moves retain minimum belt length; vertical-first search postpones outward expansion.
local function edge_path(start, finish, allowed, key, budget, progress)
	if finish.x>start.x then return end
	local step=finish.y>start.y and 1 or -1
	local xs,ys,stages,dead={start.x},{start.y},{0},{}
	local depth=1
	local saved=progress and progress.search
	if saved then xs,ys,stages,dead,depth=saved.xs,saved.ys,saved.stages,saved.dead,saved.depth end
	local steps=0
	while depth>0 do
		if progress and steps>=512 then
			progress.search={xs=xs,ys=ys,stages=stages,dead=dead,depth=depth};return nil,true
		end
		steps=steps+1
		local x,y=xs[depth],ys[depth]
		if x==finish.x and y==finish.y then
			local route={}
			for i=1,depth do route[i]={x=xs[i],y=ys[i]} end
			return route
		end
		local phase=stages[depth]
		if phase==0 then
			if budget.remaining<=0 or budget.total and budget.total.remaining<=0 then return end
			budget.remaining=budget.remaining-1
			if budget.total then budget.total.remaining=budget.total.remaining-1 end
		end
		stages[depth]=phase+1
		local nx,ny=x,y
		if phase==0 and y~=finish.y then ny=y+step
		elseif phase==1 and x>finish.x then nx=x-1
		elseif phase>=2 then dead[key(x,y)]=true;depth=depth-1;goto continue
		else goto continue end
		if not dead[key(nx,ny)] and allowed(nx,ny) then
			depth=depth+1;xs[depth],ys[depth],stages[depth]=nx,ny,0
		end
		::continue::
	end
end

local function prepare_bundle(state,reverse,negotiate,corners,context,edge_priority,lane_band,key)
	local spec,dir=state.belt_specification,state.belt_direction
	local occupied, reserved, sources, outputs, result = {}, {}, {}, {}, {}
	local x1,y1,x2,y2 = state.belt_x,state.belt_y,state.belt_x,state.belt_y
	local exit_x,exit_y=state.belt_x,state.belt_y
	local output_y1,output_y2=math.huge,-math.huge
	local source_left=math.huge
	local function reserve(x,y,lane)
		local k=key(x,y)
		if reserved[k] and reserved[k]~=lane then return false end
		reserved[k]=lane
		return true
	end
	local function occupy_cell(gx,gy)
		occupied[key(gx,gy)]=true
		-- Include the full station, even when ports sit inside its bounds.
		x1,y1=min(x1,gx),min(y1,gy)
		x2,y2=max(x2,gx),max(y2,gy)
	end
	local function occupy(box,offsets,ox,oy)
		for x=floor(box.left_top.x+0.001),math.ceil(box.right_bottom.x-0.001)-1 do
			for y=floor(box.left_top.y+0.001),math.ceil(box.right_bottom.y-0.001)-1 do
				local gx,gy=grid_position(state,{x=x+0.5,y=y+0.5})
				gx,gy=floor(gx+0.5),floor(gy+0.5)
				occupy_cell(gx,gy)
				if offsets then offsets[#offsets+1]={gx-ox,gy-oy} end
			end
		end
	end
	if context.occupied_count then
		for k=1,context.occupied_count do occupied[k]=true end
		x1,y1,x2,y2=context.bounds[1],context.bounds[2],context.bounds[3],context.bounds[4]
	else
		-- Integer translations have identical footprints in the routing grid.
		-- Transform each prototype/direction/alignment once, then translate its
		-- occupied cells. Fractional alignment stays part of the key for rails
		-- and off-grid prototypes; actual ghost bounding boxes remain live below.
		local footprints={}
		for _, entity in ipairs(state.planned or {}) do
			if prototypes.entity[entity.name] then
				local gx,gy=entity.grid_x,entity.grid_y
				local direction=entity.direction or NORTH
				local shapes=footprints[entity.name]
				if not shapes then shapes={};footprints[entity.name]=shapes end
				local rotations=shapes[direction]
				if not rotations then rotations={};shapes[direction]=rotations end
				local fx,fy=gx%1,gy%1
				local alignments=rotations[fx]
				if not alignments then alignments={};rotations[fx]=alignments end
				local offsets=alignments[fy]
				if offsets then
					for _,offset in ipairs(offsets) do occupy_cell(floor(gx+offset[1]+.5),floor(gy+offset[2]+.5)) end
				else
					offsets={};alignments[fy]=offsets
					local pos=world(state,gx,gy)
					occupy(obstacles.entity_box(entity.name,pos,util.bp_direction[state.direction_choice][direction]),offsets,gx,gy)
				end
			end
		end
		for _, ghost in pairs(not state._mine_mask and state._collected_ghosts or {}) do
			if ghost.valid and ghost.type=="entity-ghost" then occupy(ghost.bounding_box) end
		end
		local mask=state._mine_mask
		if mask then x1,y1,x2,y2=min(x1,mask.x1),min(y1,mask.y1),max(x2,mask.x2),max(y2,mask.y2) end
		-- Geometry gets the first contiguous cell IDs, before reservations or routes allocate more.
		context.occupied_count=#occupied
		context.bounds={x1,y1,x2,y2}
	end
	for i, belt in ipairs(spec) do
		local start={x=belt.x_start-1, y=belt.y}
		local finish={x=state.belt_x, y=state.belt_y}
		if state.belt_input_targets then finish=state.belt_input_targets[i]
		elseif dir==WEST then finish.y=finish.y+i-spec.count
		-- Reversing the output direction also reverses row order, keeping the bundle uncrossed.
		elseif dir==EAST then finish.y=finish.y+spec.count-i
		elseif dir==NORTH then finish.x=finish.x+spec.count-i
		else finish.x=finish.x-spec.count+i end
		sources[i],outputs[i]=start,finish
		output_y1,output_y2=min(output_y1,finish.y),max(output_y2,finish.y)
		if state.belt_input_targets then
			-- The station anchor is a rail stop, not the balancer's input band.
			if i==1 then exit_x,exit_y=finish.x,finish.y
			elseif dir==NORTH then exit_x=min(exit_x,finish.x)
			elseif dir==SOUTH then exit_x=max(exit_x,finish.x)
			elseif dir==WEST then exit_y=max(exit_y,finish.y)
			else exit_y=min(exit_y,finish.y) end
		end
		source_left=min(source_left,start.x)
		if not corners and start.x==finish.x and start.y==finish.y then
			return false,{"mpp.msg_obstacle_route_failed"},{routes=result,failed_lane=i,reason="overlap"}
		end
		if not reserve(start.x,start.y,i) or (not corners and not reserve(start.x-1,start.y,i)) then
			return false,{"mpp.msg_obstacle_route_failed"},{routes=result,failed_lane=i,reason="overlap"}
		end
		local delta=util.direction_coord[dir]
		for step=-1,1 do
			if corners and step==-1 then goto next_reservation end
			if not reserve(finish.x+delta.x*step,finish.y+delta.y*step,step==1 and -i or i) then
				return false,{"mpp.msg_obstacle_route_failed"},{routes=result,failed_lane=i,reason="overlap"}
			end
			::next_reservation::
		end
		x1,y1=min(x1,start.x,finish.x),min(y1,start.y,finish.y)
		x2,y2=max(x2,start.x,finish.x),max(y2,start.y,finish.y)
	end
	local perpendicular_backwards=0
	if (dir==NORTH or dir==SOUTH) and output_y1==output_y2 then
		local dy=util.direction_coord[dir].y
		for i=1,spec.count do
			if (sources[i].y-(outputs[i].y-dy))*dy>0 then perpendicular_backwards=perpendicular_backwards+1 end
		end
	end
	local middle_turn_ranks
	if dir==WEST and exit_x<source_left and output_y2>=spec[1].y and output_y1<=spec[spec.count].y then
		local ordered,south_rank=true,0
		for i=1,spec.count do
			if i>1 and outputs[i].y<outputs[i-1].y then ordered=false;break end
			if outputs[i].y>sources[i].y then south_rank=south_rank+1 end
		end
		if ordered then
			-- Gather above and below the outlet separately, with the nearest row on the inside.
			middle_turn_ranks={}
			local north_rank=0
			for i=1,spec.count do
				if outputs[i].y>sources[i].y then middle_turn_ranks[i]=south_rank;south_rank=south_rank-1
				elseif outputs[i].y<sources[i].y then north_rank=north_rank+1;middle_turn_ranks[i]=north_rank
				else middle_turn_ranks[i]=0 end
			end
		end
	end
	local padding=max(negotiate and 48 or 16,spec.count+4)
	local bounds={x1=x1-padding,y1=y1-padding,x2=x2+padding,y2=y2+padding}
	state._belt_search_margin=padding+max(0,-x1,-y1,x2-state.coords.tw,y2-state.coords.th)+2
	local corner1,corner2=world(state,bounds.x1,bounds.y1),world(state,bounds.x2,bounds.y2)
	state._belt_search_area={{min(corner1.x,corner2.x)-1,min(corner1.y,corner2.y)-1},
		{max(corner1.x,corner2.x)+1,max(corner1.y,corner2.y)+1}}
	local departures,arrivals
	if lane_band then
		-- A straight band through a narrow shore needs nested bends at both
		-- ends. Independent shortest paths can consume the other lanes' space.
		local function ranks(points)
			local positive=0
			for i,p in ipairs(points) do if lane_band+i-1>p.y then positive=positive+1 end end
			local result,negative={},0
			for i,p in ipairs(points) do
				if lane_band+i-1>p.y then result[i]=positive;positive=positive-1
				elseif lane_band+i-1<p.y then negative=negative+1;result[i]=negative
				else result[i]=0 end
			end
			return result
		end
		departures,arrivals=ranks(sources),ranks(outputs)
		for i=2,spec.count do
			if outputs[i].x~=outputs[1].x or outputs[i].y<=outputs[i-1].y then
				return false,{"mpp.msg_obstacle_route_failed"}
			end
		end
	end
	local order={}
	for i=1,spec.count do order[i]=i end
	if dir==SOUTH or (dir==EAST and exit_y>=spec[spec.count].y) then
		for i=1,floor(spec.count/2) do order[i],order[spec.count-i+1]=order[spec.count-i+1],order[i] end
	end
	if reverse then
		for i=1,floor(spec.count/2) do order[i],order[spec.count-i+1]=order[spec.count-i+1],order[i] end
	end
	if edge_priority and dir==WEST then
		table.sort(order,function(a,b)
			local shift_a,shift_b=outputs[a].y-sources[a].y,outputs[b].y-sources[b].y
			if abs(shift_a)~=abs(shift_b) then return abs(shift_a)<abs(shift_b) end
			-- Route tied neighbours from the inside out, even when the inner
			-- outlet is recessed. Otherwise an outer turn can cut off its exit.
			if shift_a~=shift_b then return shift_a<shift_b end
			if shift_a>0 then return a>b end
			return a<b
		end)
	end
	return {
		occupied=occupied,reserved=reserved,sources=sources,outputs=outputs,
		x1=x1,y1=y1,x2=x2,y2=y2,
		exit_x=exit_x,exit_y=exit_y,output_y1=output_y1,output_y2=output_y2,
		source_left=source_left,perpendicular_backwards=perpendicular_backwards,middle_turn_ranks=middle_turn_ranks,bounds=bounds,
		departures=departures,arrivals=arrivals,order=order,
	}
end

local function route_bundle(state, reverse, negotiate, outer_corridor, backward_budget, context, edge_priority, lane_band)
	local spec, dir = state.belt_specification, state.belt_direction
	local corners=negotiate or backward_budget or edge_priority
	context=context or {}
	local rows=context.cell_rows or {}
	context.cell_rows=rows
	local function key(x,y)
		local row=rows[y]
		if not row then row={};rows[y]=row end
		local id=row[x]
		if not id then context.cell_count=(context.cell_count or 0)+1;id=context.cell_count;row[x]=id end
		return id
	end
	local bundle=context.bundle
	if not bundle then
		local err,diagnostic
		bundle,err,diagnostic=prepare_bundle(state,reverse,negotiate,corners,context,edge_priority,lane_band,key)
		if not bundle then return false,err,diagnostic end
		if context.sliced then context.bundle=bundle end
	end
	local occupied,reserved,sources,outputs=bundle.occupied,bundle.reserved,bundle.sources,bundle.outputs
	local x1,y1,x2,y2=bundle.x1,bundle.y1,bundle.x2,bundle.y2
	local exit_x,exit_y,output_y1,output_y2=bundle.exit_x,bundle.exit_y,bundle.output_y1,bundle.output_y2
	local source_left,perpendicular_backwards,middle_turn_ranks,bounds=bundle.source_left,bundle.perpendicular_backwards,bundle.middle_turn_ranks,bundle.bounds
	local departures,arrivals,order=bundle.departures,bundle.arrivals,bundle.order
	local safe_cache,grid_clear=context.safe or {},context.grid_clear or {}
	context.safe,context.grid_clear=safe_cache,grid_clear
	local can_place
	local convert=util.reverter_delegate(state.coords,state.direction_choice)
	local probe={}
	local function safe(x,y,k)
		if safe_cache[k]==nil then
			can_place=can_place or obstacles.placement_checker(state,state.belt_choice,NORTH)
			probe.x,probe.y=convert(x,y)
			safe_cache[k]=can_place(probe)
		end
		return safe_cache[k]
	end
	local completed,result=bundle.completed or {},bundle.result or {}
	local lane_routes, usage, history = bundle.lanes or {}, bundle.usage or {}, bundle.history or {}
	local budget=bundle.budget or backward_budget or edge_priority and {remaining=65536} or negotiate and {remaining=262144} or nil
	if budget and budget~=context.budget then budget.total=context.budget else budget=context.budget end
	for pass=bundle.pass or 1,negotiate and 32 or 1 do
		if not bundle.next_lane then result,completed={},{} end
		for lane=bundle.next_lane or 1,#order do
			local i=order[lane]
			local start,finish=sources[i],outputs[i]
			local delta=util.direction_coord[dir]
			local approach={x=finish.x-delta.x,y=finish.y-delta.y}
			local routing=false
			local function allowed(x,y)
				local k=key(x,y)
				local own_start=x==start.x and y==start.y
				if (reserved[k] and reserved[k]~=i) or (not (own_start and not routing) and (occupied[k] or state._mine_mask and state._mine_mask.rows[y] and state._mine_mask.rows[y][x])) then return false end
				if not own_start then
					local clear=grid_clear[k]
					if clear==nil then
						local tile=state.grid and state.grid:get_tile(x,y) or state._mine_tiles and state._mine_tiles[y] and state._mine_tiles[y][x]
						clear=not tile or not tile.built_thing
						grid_clear[k]=clear
					end
					if not clear then return false end
				end
				return safe(x,y,k)
			end
			local route,pending
			if not bundle.search then
				if not allowed(start.x,start.y) or not allowed(finish.x,finish.y)
					or (not corners and (not allowed(start.x-1,start.y) or not allowed(approach.x,approach.y))) then
					return false,{"mpp.msg_obstacle_route_failed"},{routes=result,completed=completed,failed_lane=i,reason="blocked"}
				end
				-- The fast pass uses straight endpoints; replanning also permits endpoint corners.
				occupied[key(start.x,start.y)]=true
				if not corners then occupied[key(finish.x,finish.y)]=true end
				routing=true
				if lane_band then
					local row=lane_band+i-1
					local departure=source_left-departures[i]-1
					local arrival=finish.x+arrivals[i]+1
					if departure>=arrival then
						route=straight_segments({{x=start.x-1,y=start.y},{x=departure,y=start.y},
							{x=departure,y=row},{x=arrival,y=row},{x=arrival,y=finish.y},approach},allowed,context.sliced and not corners)
					end
					if not route then return false,{"mpp.msg_obstacle_route_failed"} end
				end
				if not route and not corners and dir==WEST and exit_x<source_left
					and (middle_turn_ranks or output_y2<spec[1].y or output_y1>spec[spec.count].y) then
					local rank=middle_turn_ranks and middle_turn_ranks[i] or (output_y2<spec[1].y and i or spec.count-i+1)
					local column=source_left-rank-1
					if approach.x<=column then
						route=straight_segments({{x=start.x-1,y=start.y},{x=column,y=start.y},
							{x=column,y=approach.y},approach},allowed,context.sliced and not corners)
					end
				end
				-- Outputs behind the mine need nested U-shaped corridors rather than one lane enclosing the others.
				local top=output_y1
				if not route and not corners and dir==WEST and exit_x>=source_left and (output_y2<spec[1].y or top>spec[spec.count].y) then
					local above=output_y2<spec[1].y
					local rank=above and i or spec.count-i+1
					local column=source_left-rank-1
					local outer_top=state.belt_input_targets and y1 or top
					local outer_bottom=state.belt_input_targets and y2 or exit_y
					local row=above and min(top,spec[1].y,outer_top)-rank or max(exit_y,spec[spec.count].y,outer_bottom)+rank
					local far_column=max(exit_x+1,source_left,state.belt_input_targets and x2+1 or exit_x+1)+rank
					route=straight_segments({{x=start.x-1,y=start.y},{x=column,y=start.y},
						{x=column,y=row},{x=far_column,y=row},{x=far_column,y=approach.y},approach},allowed,context.sliced and not corners)
				end
				-- Opposite-facing exits use nested, parallel corridors when the output band is outside the rows.
				if not route and not corners and dir==EAST and (output_y2<spec[1].y or output_y1>spec[spec.count].y) then
					-- Inputs may face back toward a station in front of the mine. Turn
					-- beyond that input band instead of searching for each U-shaped lane.
					local column=min(source_left,approach.x+1)-(exit_y<spec[1].y and i or spec.count-i+1)
					if approach.x>=column then
						route=straight_segments({{x=start.x-1,y=start.y},{x=column,y=start.y},
							{x=column,y=approach.y},approach},allowed,context.sliced and not corners)
					end
				end
				-- Perpendicular ports in front of the mine use a direct bend or nested U turns.
				-- The output band can cut through the source rows; validate each corridor before
				-- falling back to search, including earlier lanes and the balancer footprint.
				if not route and not corners and approach.x<source_left and output_y1==output_y2 and (dir==NORTH or dir==SOUTH) then
					if (start.y-approach.y)*delta.y<=0 then
						route=straight_segments({{x=start.x-1,y=start.y},{x=approach.x,y=start.y},approach},allowed,context.sliced and not corners)
					else
						local rank=dir==NORTH and i-1 or spec.count-i
						local column=source_left-perpendicular_backwards+rank
						local row=approach.y-delta.y*rank
						if approach.x<column then
							route=straight_segments({{x=start.x-1,y=start.y},{x=column,y=start.y},
								{x=column,y=row},{x=approach.x,y=row},approach},allowed,context.sliced and not corners)
						end
					end
				end
				-- A perpendicular outlet needs nested bends; the nearest lane must leave room for the outer lanes.
				if not route and not corners and exit_x>=source_left and
					((dir==SOUTH and exit_y-spec.count>spec[spec.count].y)
					or (dir==NORTH and exit_y+spec.count<spec[1].y)) then
					local rank=dir==SOUTH and spec.count-i+1 or i
					local column=source_left-rank
					local row=dir==SOUTH and exit_y-i or exit_y+spec.count-i+1
					route=straight_segments({{x=start.x-1,y=start.y},{x=column,y=start.y},
						{x=column,y=row},{x=approach.x,y=row},approach},allowed,context.sliced and not corners)
				end
				if outer_corridor then
					-- Inward-facing ports need nested bends beyond the entire mine and station.
					local rank=dir==NORTH and spec.count-i+1 or i
					local column=source_left-rank
					local row=dir==NORTH and y2+rank or y1-rank
					route=straight_segments({{x=start.x-1,y=start.y},{x=column,y=start.y},
						{x=column,y=row},{x=approach.x,y=row},approach},allowed,context.sliced and not corners)
				end
			end
			routing=true
			local progress=context.sliced and bundle or nil
			if edge_priority=="single-shift" then
				local gather_y
				if not state.belt_input_targets and spec.count>1 then
					if dir==NORTH then gather_y=sources[1].y-1
					elseif dir==SOUTH then gather_y=sources[spec.count].y+1 end
				end
				route=mine_outlet_path(start,finish,dir,allowed,budget,min(source_left,finish.x)-spec.count,gather_y)
			elseif edge_priority then
				-- Prefer the vertical move while it can reach the outlet; widen only at obstructions.
				route,pending=edge_path(start,finish,allowed,key,budget,progress)
			elseif negotiate then
				for _,node in ipairs(not bundle.search and lane_routes[i] or {}) do
					local k=key(node.x,node.y)
					usage[k]=usage[k]-1
				end
				-- Temporarily permit shared cells while replanning, then price congested corridors out of the bundle.
				route,pending=path({x=start.x,y=start.y},finish,dir,allowed,bounds,function(x,y)
					local k=key(x,y)
					return (history[k] or 0)+(usage[k] or 0)*(8+pass*4)
				end,budget,progress)
			elseif backward_budget then
				-- East-facing inputs can be searched westward from the constrained port.
				route,pending=path(finish,start,EAST,function(x,y)
					return (x==start.x and y==start.y) or allowed(x,y)
				end,bounds,nil,budget,progress)
				if route then
					for j=1,floor(#route/2) do route[j],route[#route-j+1]=route[#route-j+1],route[j] end
				end
			elseif not outer_corridor then
				if not route then route,pending=path({x=start.x-1,y=start.y},approach,dir,allowed,bounds,nil,budget,progress) end
			end
			if pending then
				bundle.pass,bundle.next_lane=pass,lane
				bundle.result,bundle.completed,bundle.budget=result,completed,budget
				bundle.lanes,bundle.usage,bundle.history=lane_routes,usage,history
				return nil
			end
			bundle.search=nil
			if not route then
				return false,{"mpp.msg_obstacle_route_failed"},{routes=result,completed=completed,failed_lane=i,reason="route"}
			end
			local function emit(x,y,direction)
				local k=key(x,y)
				if negotiate then usage[k]=(usage[k] or 0)+1 else occupied[k]=true end
				result[#result+1]={name=state.belt_choice,quality=state.belt_quality_choice,
					thing="belt",grid_x=x,grid_y=y,direction=direction}
			end
			if route.points then
				-- All tiles were checked in straight_segments. Expand directly into
				-- belt specs, without creating a temporary node for every tile.
				local points=route.points
				emit(start.x,start.y,WEST)
				for j=2,#points do
					local a,b=points[j-1],points[j]
					local dx,dy=b.x-a.x,b.y-a.y
					local n=abs(dx)+abs(dy)
					if n>0 then
						local direction=dx<0 and WEST or dx>0 and EAST or dy<0 and NORTH or SOUTH
						local step=util.direction_coord[direction]
						for k=0,n-1 do emit(a.x+step.x*k,a.y+step.y*k,direction) end
					end
				end
				emit(approach.x,approach.y,dir)
				emit(finish.x,finish.y,dir)
			else
				if not corners then
					table.insert(route,1,start)
					route[#route+1]=finish
				elseif negotiate then lane_routes[i]=route end
				for index,node in ipairs(route) do
					local direction=dir
					local next=route[index+1]
					if next then
						if next.x<node.x then direction=WEST
						elseif next.x>node.x then direction=EAST
						elseif next.y<node.y then direction=NORTH
						elseif next.y>node.y then direction=SOUTH end
					end
					emit(node.x,node.y,direction)
				end
			end
			completed[i]=true
			if context.sliced and lane<#order then
				bundle.pass,bundle.next_lane=pass,lane+1
				bundle.result,bundle.completed,bundle.budget=result,completed,budget
				bundle.lanes,bundle.usage,bundle.history=lane_routes,usage,history
				return nil
			end
		end
		bundle.next_lane=nil
		local conflicts=false
		for k,count in pairs(usage) do
			if count>1 then
				conflicts=true
				history[k]=(history[k] or 0)+8*(count-1)
			end
		end
		if not conflicts then return true,result end
		if budget and budget.remaining<=0 then break end
	end
	-- Tentative shared routes must never reach the builder or appear as valid preview entities.
	return false,{"mpp.msg_obstacle_route_failed"},{routes={},failed_lane=1,reason="route"}
end

local function plan_routes(state,request_budget,context)
	context=context or {budget=request_budget}
	local attempts=context.attempts
	local local_outlets=state.belt_specification[1] and state.belt_specification[1].local_outlet
	if not attempts then
		attempts={}
		local function add(options) attempts[#attempts+1]=options end
		if local_outlets and state.belt_direction~=EAST then add{edge="single-shift"} end
		if not local_outlets and state.belt_direction==WEST and not state.belt_input_targets then add{edge=true} end
		add{primary=true}
		if state.belt_specification.count>1 then add{reverse=true} end
		if local_outlets and state.belt_direction==WEST and not state.belt_input_targets then add{edge=true} end
		if state.belt_direction==WEST and state.belt_input_targets then
			local anchor=state.belt_input_targets[1].y
			for offset=0,32 do add{band=anchor+(offset%2==1 and -math.ceil(offset/2) or offset/2)} end
		end
		if state.belt_direction==NORTH or state.belt_direction==SOUTH then add{outer=true} end
		if state.interchangeable_belt_inputs and state.belt_direction==EAST then
			context.backward={remaining=65536}
			for offset=1,min(#state.belt_input_targets-1,8) do add{offset=offset} end
		end
		add{negotiate=true}
		context.attempts=attempts
	end
	for index=context.next_attempt or 1,#attempts do
		local a=attempts[index]
		if not (a.reverse and context.diagnostic.reason=="overlap" or a.offset and context.backward.remaining<=0) then
			local candidate=state
			if a.offset then
				candidate={};for k,v in pairs(state) do candidate[k]=v end
				local targets=state.belt_input_targets
				candidate.belt_input_targets={}
				for i=1,#targets do candidate.belt_input_targets[i]=targets[(i+a.offset-1)%#targets+1] end
			end
			local ok,result,details=route_bundle(candidate,a.reverse,a.negotiate,a.outer,a.offset and context.backward,context,a.edge,a.band)
			if ok==nil then return nil end
			context.bundle=nil
			if ok then return true,result end
			if a.primary then context.reason,context.diagnostic=result,details
			elseif a.reverse and #details.routes>#context.diagnostic.routes then context.diagnostic=details end
		end
		context.next_attempt=index+1
		if context.sliced then return nil end
	end
	local result,diagnostic=context.reason,context.diagnostic
	if not state.preview_only then return false,result end
	local spec, dir = state.belt_specification, state.belt_direction
	local delta=util.direction_coord[dir]
	diagnostic.issues={}
	for i, belt in ipairs(spec) do
		if not (diagnostic.completed and diagnostic.completed[i]) then
			local start={x=belt.x_start-1,y=belt.y}
			local finish={x=state.belt_x,y=state.belt_y}
			if state.belt_input_targets then finish=state.belt_input_targets[i]
			elseif dir==WEST then finish.y=finish.y+i-spec.count
			elseif dir==EAST then finish.y=finish.y+spec.count-i
			elseif dir==NORTH then finish.x=finish.x+spec.count-i
			else finish.x=finish.x-spec.count+i end
			local approach={x=finish.x-delta.x,y=finish.y-delta.y}
			local padding=max(16,spec.count+4)
			local bounds={x1=min(start.x,finish.x)-padding,y1=min(start.y,finish.y)-padding,
				x2=max(start.x,finish.x)+padding,y2=max(start.y,finish.y)+padding}
			-- This relaxed route is explanatory only; every segment stays red and Apply remains disabled.
			local route=path({x=start.x-1,y=start.y},approach,dir,function(x,y)
				return x~=finish.x or y~=finish.y
			end,bounds,nil,context.budget) or {approach}
			table.insert(route,1,start)
			route[#route+1]=finish
			for index,node in ipairs(route) do
				local direction=dir
				local next=route[index+1]
				if next then for candidate,step in pairs(util.direction_coord) do
					if next.x-node.x==step.x and next.y-node.y==step.y then direction=candidate; break end
				end end
				diagnostic.routes[#diagnostic.routes+1]={name=state.belt_choice,quality=state.belt_quality_choice,
					grid_x=node.x,grid_y=node.y,direction=direction,preview_blocked=true}
			end
			local reason="mpp.preview_issue_connection"
			if diagnostic.reason=="overlap" then reason="mpp.preview_issue_overlap"
			elseif not obstacles.can_place(state,state.belt_choice,world(state,finish.x,finish.y),NORTH)
				or not obstacles.can_place(state,state.belt_choice,world(state,approach.x,approach.y),NORTH) then
				reason="mpp.preview_issue_output"
			end
			local box=obstacles.entity_box(state.belt_choice,world(state,finish.x,finish.y),NORTH)
			diagnostic.issues[#diagnostic.issues+1]={position={x=(box.left_top.x+box.right_bottom.x)/2,
				y=(box.left_top.y+box.right_bottom.y)/2},reason={reason,i}}
		end
	end
	return false, result, diagnostic
end

local function balance_source(state)
	local count=state.belt_specification.count
	local inputs=state.output_station_choice and train_station.core_inputs(count,state,state.belt_choice)
		or output_balancer.core_inputs(count,state.output_belt_count_choice or output_balancer.default_count,state.belt_choice)
	if inputs==count then return state end
	local splitter=output_balancer.equipment(state.belt_choice)
	if not splitter then return state end
	local source,joins=placement.fold_outlets(state,inputs,splitter)
	if not source then
		local err={"mpp.output_balance_blocked"}
		return nil,err,{routes={},issues={{position=joins,reason=err}}}
	end
	return source,joins
end

function belt_planner.plan(state)
	local budget={remaining=131072}
	local function route(connection) return plan_routes(connection,budget) end
	local planner=state.output_station_choice and train_station or state.output_balance_choice and output_balancer
	if not planner then return plan_routes(state,budget) end
	local source,joins,details=balance_source(state)
	if not source then return false,joins,details end
	local ok,result,diagnostic=planner.plan(source,route)
	if joins then
		local specs=ok and result or diagnostic.routes
		for _,piece in ipairs(joins) do specs[#specs+1]=piece end
		state.balanced_output_count=source.balanced_output_count
	end
	return ok,result,diagnostic
end

-- Each phase owns plain data so saving or joining during a route preserves
-- both lane reservations and the shared search budget.
function belt_planner.start_plan(state)
	local mask={rows={},x1=math.huge,y1=math.huge,x2=-math.huge,y2=-math.huge}
	return {state=state,mask=mask,ignored={},index=1,phase="mine",budget={remaining=131072}}
end

function belt_planner.step_plan(job)
	local state=job.state
	local planner=state.output_station_choice and train_station or state.output_balance_choice and output_balancer
	if job.phase=="mine" then
		if not state._mine_mask and not placement.index_mine(state,job) then return end
		state._mine_mask=state._mine_mask or job.mask
		local source={}
		for k,v in pairs(state) do source[k]=v end
		source.planned={}
		source._route_chunks={};source._route_ignored=job.ignored
		state._route_ignored=job.ignored
		job.source=source;job.phase="fold";return
	end
	local source=job.source
	if job.phase=="fold" then
		if planner then
			local connection,joins,details=balance_source(source)
			if not connection then return false,joins,details end
			job.source,job.joins=connection,joins
		end
		job.phase="prepare";return
	end
	if job.phase=="prepare" then
		if planner then
			job.preparation=job.preparation or {}
			local stage,err,diag=planner.prepare(source,job.preparation)
			if stage==nil then return end
			if not stage then return false,err,diag end
			job.preparation=nil
			stage.turn={};job.stage=stage
		end
		job.context={budget=job.budget,sliced=true};job.phase="route";return
	end
	if job.phase=="route" then
		local connection=job.stage and job.stage.connection or source
		local ok,routes,diag=plan_routes(connection,job.budget,job.context)
		if ok==nil then return end
		if not ok and planner==train_station and not job.first_failure and #connection.belt_input_targets>1 then
			job.first_failure={reason=routes,details=diag}
			local inputs=connection.belt_input_targets
			for i=1,floor(#inputs/2) do inputs[i],inputs[#inputs-i+1]=inputs[#inputs-i+1],inputs[i] end
			job.context={budget=job.budget,sliced=true};return
		end
		if not ok and job.first_failure then
			local first=job.first_failure
			if #(first.details and first.details.routes or {})>=#(diag and diag.routes or {}) then diag=first.details end
			routes=first.reason
		end
		job.ok,job.routes,job.diagnostic=ok,routes,diag
		job.context=nil;job.phase="finish";return
	end
	local ok,routes,diag=job.ok,job.routes,job.diagnostic
	if planner then ok,routes,diag=planner.finish(source,job.stage,ok,routes,diag) end
	if ok==nil then return end
	if job.joins then
		local parts=ok and routes or diag.routes
		for _,p in ipairs(job.joins) do parts[#parts+1]=p end
	end
	state.balanced_output_count=source.balanced_output_count
	return ok,routes,diag
end

-- Queued direct outputs use the same resumable solver as previews. The
-- synchronous entry point is retained for callers that already own the tick.
function belt_planner.layout(state,incremental)
	if not state._direct_build then
		if state._native_build_mode then state.preview_only=true;state._preview_specs=state._preview_specs or {} end
		local ok,specs
		if incremental then
			state._direct_route=state._direct_route or belt_planner.start_plan(state)
			ok,specs=belt_planner.step_plan(state._direct_route)
			if ok==nil then return end
			state._direct_route=nil
		else ok,specs=belt_planner.plan(state) end
		if not ok then state.player.print(specs);return false end
		state._direct_build={index=1,specs=specs}
	end
	local job=state._direct_build
	local last=incremental and min(job.index+95,#job.specs) or #job.specs
	if state._route_ignored then state._route_chunks={} end
	local create=builder.create_entity_builder(state,{do_deconstruction=true})
	for i=job.index,last do
		local placed=create(job.specs[i])
		if placed and not state.preview_only and state._route_ignored and placed.unit_number then state._route_ignored[placed.unit_number]=true end
	end
	job.index=last+1
	if last<#job.specs then return end
	belt_planner.place_landfill(state,job.specs)
	state._direct_build=nil
	if state._native_build_mode then return forced_build.apply(state,state._native_build_mode) end
	return true
end

function belt_planner.place_landfill(state, specs)
	if terrain.avoid_tiles(state) then return end
	state._belt_landfill = state._belt_landfill or {}
	local tiles
	if state.surface.find_tiles_filtered then
		-- A conservative query needs only centers and one extent per entity type.
		-- Build exact, snapped footprints only when this corridor contains hazards.
		local x1,y1,x2,y2=math.huge,math.huge,-math.huge,-math.huge
		local extents,margin={},0
		local convert
		for _,spec in ipairs(specs or {}) do
			local pos=spec.position
			local x,y
			if pos then x,y=pos.x or pos[1],pos.y or pos[2]
			else
				convert=convert or util.reverter_delegate(state.coords,state.direction_choice)
				x,y=convert(spec.grid_x,spec.grid_y)
			end
			x1,y1,x2,y2=min(x1,x),min(y1,y),max(x2,x),max(y2,y)
			local name=spec.inner_name or spec.name
			if not extents[name] then
				local box=obstacles.entity_box(name,{x=0,y=0},NORTH)
				extents[name]=true
				margin=max(margin,abs(box.left_top.x)+1,abs(box.left_top.y)+1,
					abs(box.right_bottom.x)+1,abs(box.right_bottom.y)+1)
			end
		end
		if x1==math.huge then return end
		tiles={}
		for _,tile in pairs(terrain.find_hazard_tiles(state.surface,{{x1-margin,y1-margin},{x2+margin,y2+margin}})) do
			if terrain.blocked_tile(tile) then
				local pos=tile.position
				local row=tiles[pos.y] or {};tiles[pos.y]=row;row[pos.x]=tile
			end
		end
		if not next(tiles) then return end
	end
	local boxes={}
	for _, spec in ipairs(specs or {}) do
		local pos=spec.position or world(state,spec.grid_x,spec.grid_y)
		pos={x=pos.x or pos[1],y=pos.y or pos[2]}
		local dir=spec.inner_name and spec.direction or util.bp_direction[state.direction_choice][spec.direction or NORTH]
		local box=obstacles.entity_box(spec.inner_name or spec.name,pos,dir)
		boxes[#boxes+1]={floor(box.left_top.x+0.001),floor(box.left_top.y+0.001),
			math.ceil(box.right_bottom.x-0.001)-1,math.ceil(box.right_bottom.y-0.001)-1}
	end
	-- Keep the original specification/cell order and deduplication, including
	-- splitter footprints and overlapping routes. The query never fills gaps
	-- between the routed entities, and is refreshed on every call.
	for _,box in ipairs(boxes) do
		for x=box[1],box[3] do for y=box[2],box[4] do
			local tile
			if tiles then tile=tiles[y] and tiles[y][x] else tile=state.surface.get_tile{x=x,y=y} end
			if tile then
				local pos=tile.position
				local k=key(pos.x,pos.y)
				local cover=terrain.cover_tile(tile,state)
				if not state._belt_landfill[k] and terrain.blocked_tile(tile) and not terrain.blocks_tile(tile,state) and cover then
					state._belt_landfill[k]=true
					local ghost={name="tile-ghost",inner_name=cover.name,position=pos,force=state.player.force,
						player=state.player,raise_built=true}
					if state.preview_only then builder.record_preview(state,ghost)
					else
						local entity=state.surface.create_entity(ghost)
						if entity and state._collected_ghosts then table.insert(state._collected_ghosts,entity) end
					end
				end
			end
		end end
	end
end

return belt_planner
