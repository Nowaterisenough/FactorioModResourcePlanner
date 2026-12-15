local util = require("mpp.mpp_util")
local obstacles = require("mpp.obstacles")
local placement = require("mpp.balancer_placement")
local balancer = {}
local N,E,S,W = defines.direction.north,defines.direction.east,defines.direction.south,defines.direction.west
local cache = {}

balancer.default_count = 8
balancer.max_count = 32
balancer.max_inputs = 128

function balancer.valid_count(value)
	return type(value)=="number" and value==math.floor(value) and value>=1 and value<=balancer.max_count
end

function balancer.output_count(spec, choices)
	return choices.output_balance_choice and (choices.output_belt_count_choice or balancer.default_count) or spec.count
end

local function key(x,y) return x..","..y end

local function equipment(name)
	local belt = prototypes.entity[name]
	local underground = util.belt_struct(name).related_underground_belt
	local preferred = name:gsub("transport%-belt", "splitter")
	local splitter = prototypes.entity[preferred]
	if not splitter or splitter.type~="splitter" or splitter.belt_speed~=belt.belt_speed then
		splitter = nil
		for _, proto in pairs(prototypes.entity) do
			if proto.type=="splitter" and proto.belt_speed==belt.belt_speed
				and proto.tile_width==2 and proto.tile_height==1 then
				if not splitter or proto.name<splitter.name then splitter=proto end
			end
		end
	end
	if not splitter or not underground then return end
	return splitter.name, underground, prototypes.entity[underground].max_underground_distance
end

local matrix = require("mpp.balancer_matrix")

local function geometry(inputs, outputs, belt_name, preference)
	local require_tu = preference == "tu"
	local cache_key = table.concat({belt_name, inputs, outputs, tostring(require_tu)}, ":")
	if cache[cache_key] then return cache[cache_key] end
	local variants = matrix[inputs] and matrix[inputs][outputs]
	if not variants then return nil,{"mpp.output_balance_missing",inputs,outputs} end
	local splitter, underground, reach = equipment(belt_name)
	if not splitter then return nil,{"mpp.output_balance_equipment"} end
	local max_area = inputs == 32 and outputs == 32 and 864 or 830
	local entry
	for _,variant in ipairs(variants) do
		if variant.area <= max_area and variant.reach <= reach and (not require_tu or variant.tu) then
			entry = variant
			break
		end
	end
	if not entry then
		if variants[1].area > max_area then return nil,{"mpp.output_balance_area",inputs,outputs,variants[1].area,max_area} end
		return nil,{"mpp.output_balance_reference_equipment",inputs,outputs}
	end

	local specs, occupied, ports, keepout = {}, {}, {}, {}
	local names = {belt=belt_name,splitter=splitter,underground=underground}
	local left,right,top,bottom = math.huge,-math.huge,math.huge,-math.huge
	for _,e in ipairs(entry.entities) do
		specs[#specs+1] = {name=names[e[1]],x=e[2],y=e[3],direction=e[4],type=e[5],
			input_priority=e[6],output_priority=e[7],filter=e[8]}
		for x=math.floor(e[2]),math.ceil(e[2]) do for y=math.floor(e[3]),math.ceil(e[3]) do
			occupied[key(x,y)] = true
			left,right = math.min(left,x),math.max(right,x)
			top,bottom = math.min(top,y),math.max(bottom,y)
		end end
	end
	for x=left,right do for y=top,bottom do
		if not occupied[key(x,y)] then keepout[#keepout+1] = {x=x,y=y} end
	end end
	for i,p in ipairs(entry.inputs) do ports[i] = {x=p[1],y=p[2]} end
	local output_y = entry.outputs[1][2]-1
	if entry.source == "single-splitter" then
		output_y = output_y+1
		for x=0,outputs-1 do specs[#specs+1] = {name=belt_name,x=x,y=output_y,direction=S} end
		if outputs==1 then keepout[#keepout+1] = {x=1,y=output_y} end
	end
	local result = {specs=specs,inputs=ports,output_y=output_y,keepout=keepout,width=right-left+1,
		extent=math.max(math.abs(left),math.abs(right),math.abs(top-output_y),math.abs(bottom-output_y)),
		source_label=entry.label,source=entry.source,tu=entry.tu,lane=entry.lane,reference_count=#entry.entities}
	cache[cache_key] = result
	return result
end

function balancer.core_inputs(inputs,outputs,belt_name)
	if inputs<=balancer.max_count or inputs>balancer.max_inputs then return inputs end
	if geometry(inputs,outputs,belt_name) then return inputs end
	return balancer.max_count
end

-- Some reference blueprints start with a full row of ordinary input belts.
-- The incoming route can supply those cells itself, including its last bend.
local function trim_input_row(layout,belt_name)
	local front=layout.inputs[1].y+1
	if front>=layout.output_y then return layout end
	local available={}
	for _,p in ipairs(layout.specs) do
		if math.floor(p.y)<=front then
			if p.y~=front or p.name~=belt_name or p.direction~=S then return layout end
			available[p.x]=true
		end
	end
	for _,p in ipairs(layout.keepout) do if p.y<=front then return layout end end
	for _,p in ipairs(layout.inputs) do
		if p.y~=front-1 or not available[p.x] then return layout end
	end
	local result={}
	for k,v in pairs(layout) do result[k]=v end
	result.inputs,result.specs={},{}
	for _,p in ipairs(layout.inputs) do result.inputs[#result.inputs+1]={x=p.x,y=front} end
	for _,p in ipairs(layout.specs) do
		if p.y~=front then result.specs[#result.specs+1]=p end
	end
	return result
end

local entrance_cache={}
function balancer.entrance_geometry(inputs,outputs,belt_name,preference)
	local layout,err=geometry(inputs,outputs,belt_name,preference)
	if not layout then return nil,err end
	if not entrance_cache[layout] then entrance_cache[layout]=trim_input_row(layout,belt_name) end
	return entrance_cache[layout]
end

function balancer.prepare(state)
	local inputs,outputs=state.belt_specification.count,state.output_belt_count_choice or balancer.default_count
	local function failure(err)
		return false,err,{routes={},issues={{position=state.belt_target.position,reason=err}}}
	end
	if not balancer.valid_count(outputs) then return failure{"mpp.output_balance_count_error",balancer.max_count} end
	if inputs>balancer.max_inputs then return failure{"mpp.output_balance_input_count_error",balancer.max_inputs} end
	local layout,err=balancer.entrance_geometry(inputs,outputs,state.belt_choice)
	if not layout then return failure(err) end
	state._belt_search_margin=math.max(state._belt_search_margin or 0,layout.extent+16)
	local delta=util.direction_coord[state.belt_direction]
	local function grid(x,y)
		local lateral=outputs-1-x
		return state.belt_x-delta.y*lateral+delta.x*(y-layout.output_y),
			state.belt_y+delta.x*lateral+delta.y*(y-layout.output_y)
	end
	local entities,issues={},{}
	for _,piece in ipairs(layout.specs) do
		local x,y=grid(piece.x,piece.y)
		local dir=(piece.direction+state.belt_direction-S)%16
		local spec={name=piece.name,quality=state.belt_quality_choice,grid_x=x,grid_y=y,direction=dir,type=piece.type,thing="belt",input_priority=piece.input_priority,output_priority=piece.output_priority,filter=piece.filter}
		local c=state.coords
		local pos=util.revert_world(c.gx,c.gy,state.direction_choice,x,y,c.tw,c.th)
		local world_direction=util.bp_direction[state.direction_choice][dir]
		if not obstacles.can_place(state,piece.name,{x=pos[1],y=pos[2]},world_direction) then
			spec.preview_blocked=true
			local box=obstacles.entity_box(piece.name,{x=pos[1],y=pos[2]},world_direction)
			issues[#issues+1]={position={x=(box.left_top.x+box.right_bottom.x)/2,y=(box.left_top.y+box.right_bottom.y)/2},reason={"mpp.output_balance_blocked"}}
		end
		entities[#entities+1]=spec
	end
	local connection={}
	for k,v in pairs(state) do connection[k]=v end
	connection.output_balance_choice=false
	connection.planned={}
	for _,piece in ipairs(state.planned or {}) do connection.planned[#connection.planned+1]=piece end
	local moving={}
	for _,piece in ipairs(entities) do connection.planned[#connection.planned+1]=piece;moving[piece]=true end
	for _,point in ipairs(layout.keepout) do
		local x,y=grid(point.x,point.y)
		local reserved={name=state.belt_choice,grid_x=x,grid_y=y,direction=N}
		connection.planned[#connection.planned+1]=reserved;moving[reserved]=true
	end
	connection.belt_input_targets={}
	for i,port in ipairs(layout.inputs) do
		local x,y=grid(port.x,port.y)
		connection.belt_input_targets[i]={x=x,y=y}
	end
	local ports={}
	for i=0,outputs-1 do
		local x,y=grid(i,layout.output_y)
		ports[#ports+1]={x=x,y=y}
	end
	return {connection=connection,entities=entities,issues=issues,moving=moving,outputs=ports,count=outputs}
end

function balancer.finish(state,stage,ok,routes,diagnostic)
	local connection,entities,issues=stage.connection,stage.entities,stage.issues
	if ok then
		local distance
		routes,distance=placement.at_turn(connection,routes,stage.moving,stage.outputs,stage.turn)
		if not routes then return end
		if distance then issues={} end
	end
	-- A completed sliced route is owned by the job. The synchronous
	-- API and partial diagnostics still receive a separate list.
	local combined
	if ok and stage.turn then combined=routes
	else
		combined={}
		for _,p in ipairs(ok and routes or diagnostic and diagnostic.routes or {}) do combined[#combined+1]=p end
	end
	for _,piece in ipairs(entities) do combined[#combined+1]=piece end
	if not ok or #issues>0 then
		for _,issue in ipairs(diagnostic and diagnostic.issues or {}) do issues[#issues+1]=issue end
		return false,not ok and routes or {"mpp.output_balance_blocked"},{routes=combined,issues=issues}
	end
	state.balanced_output_count=stage.count
	return true,combined
end

balancer.geometry = geometry
balancer.equipment = equipment
function balancer.plan(state,route)
	local stage,err,details=balancer.prepare(state)
	if not stage then return false,err,details end
	local connection=stage.connection
	local ok,routes,diagnostic=route(connection)
	return balancer.finish(state,stage,ok,routes,diagnostic)
end

return balancer
