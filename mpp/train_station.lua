local util = require("mpp.mpp_util")
local obstacles = require("mpp.obstacles")
local balancer = require("mpp.output_balancer")
local bank = require("mpp.station_balancers")
local placement = require("mpp.balancer_placement")
local sync = require("mpp.station_sync")
local station = {}
local N,E,S,W = defines.direction.north,defines.direction.east,defines.direction.south,defines.direction.west

station.default_locomotives = 2
station.default_wagons = 4
station.max_locomotives = 8
station.max_wagons = 16

local function integer(value,maximum,minimum)
	return type(value)=="number" and value==math.floor(value) and value>=(minimum or 1) and value<=maximum
end

function station.valid_choices(choices)
	return integer(choices.output_locomotive_count_choice or 2,station.max_locomotives)
		and integer(choices.output_wagon_count_choice or 4,station.max_wagons)
		and integer(choices.output_rear_count_choice or 0,station.max_locomotives,0)
end

function station.through_loading(choices,belt_name)
	local name=belt_name or choices.belt_choice
	return choices.output_loading_side_choice~="single"
		and (name=="express-transport-belt" or name=="turbo-transport-belt")
end

function station.output_count(choices,belt_name)
	return (choices.output_wagon_count_choice or 4)*(station.through_loading(choices,belt_name) and bank.feeds_per_wagon
		or choices.output_loading_side_choice=="single" and 1 or 2)
end

function station.core_inputs(inputs,choices,belt_name)
	return balancer.core_inputs(inputs,station.output_count(choices,belt_name),belt_name)
end

station.output_choice_fields = {"output_station_choice", "output_locomotive_count_choice", "output_wagon_count_choice", "output_rear_count_choice",
	"output_loading_side_choice", "station_sync_choice", "station_chest_choice", "station_chest_quality_choice",
	"station_inserter_choice", "station_inserter_quality_choice"}

function station.copy_choices(choices, target)
	target = target or {}
	for _, field in ipairs(station.output_choice_fields) do target[field] = choices[field] end
	target.pole_choice = choices.pole_choice
	target.pole_quality_choice = choices.pole_quality_choice
	return target
end

local equipment_types = {
	chest = {{filter="type", type="container"}, {filter="type", type="logistic-container"}},
	inserter = {{filter="type", type="inserter"}},
}
local equipment_options = {}

local function reaches_tile(position, y)
	local dx, dy = position.x or position[1], position.y or position[2]
	return math.floor(dx + 0.5) == 0 and math.floor(dy + 0.5) == y
end

function station.equipment_options(kind)
	if equipment_options[kind] then return equipment_options[kind] end
	local options = {names={}, filters={}}
	for name, proto in pairs(prototypes.get_entity_filtered(equipment_types[kind])) do
		if not util.check_filtered(proto) and proto.tile_width == 1 and proto.tile_height == 1
			and (kind == "chest" or (reaches_tile(proto.inserter_pickup_position, -1) and reaches_tile(proto.inserter_drop_position, 1))) then
			options.names[name] = true
			options.filters[#options.filters+1] = {filter="name", name=name}
			if not options.default or name < options.default then options.default = name end
		end
	end
	local preferred = kind == "chest" and {"steel-chest"} or {"bulk-inserter", "fast-inserter"}
	for _, name in ipairs(preferred) do
		if options.names[name] then options.default = name; break end
	end
	equipment_options[kind] = options
	return options
end

function station.equipment_choice(choices, kind)
	local options = station.equipment_options(kind)
	local name = choices["station_"..kind.."_choice"]
	local quality = choices["station_"..kind.."_quality_choice"] or "normal"
	if not script.feature_flags.quality or not prototypes.quality[quality] then quality = "normal" end
	return options.names[name] and name or options.default, quality
end

function station.cargo_center(choices,index)
	return 3+7*((choices.output_locomotive_count_choice or 2)+index-1)
end

function station.add_track(choices,add)
	local left=-4
	local cars=(choices.output_locomotive_count_choice or 2)+(choices.output_wagon_count_choice or 4)+(choices.output_rear_count_choice or 0)
	local right=math.ceil((7*cars+2)/2)*2
	for x=left,right,2 do add("straight-rail",x,0,E,{station_rail=true}) end
	add("train-stop",0,-2,W,{station_control=true,station_name="Resource loading"})
	if prototypes.entity["rail-signal"] and prototypes.entity["rail-chain-signal"] then
		add("rail-signal",left+2.5,-1.5,E,{station_control=true,station_signal=true})
		add("rail-chain-signal",right-2.5,-1.5,E,{station_control=true,station_signal=true})
	end
end

function station.geometry(inputs,choices,belt_name,weights)
	if not station.valid_choices(choices) then return nil,{"mpp.output_station_count_error",station.max_locomotives,station.max_wagons} end
	local heads,wagons=choices.output_locomotive_count_choice or 2,choices.output_wagon_count_choice or 4
	local double=choices.output_loading_side_choice~="single"
	local through=station.through_loading(choices,belt_name)
	local outputs=station.output_count(choices,belt_name)
	local reference,err
 if through then reference,err=bank.geometry(inputs,wagons,belt_name,weights)
 else reference,err=balancer.entrance_geometry(inputs,outputs,belt_name,"matrix") end
	if not reference then return nil,err end
	local chest, chest_quality = station.equipment_choice(choices, "chest")
	local inserter, inserter_quality = station.equipment_choice(choices, "inserter")
	if not chest then return nil,{"mpp.output_station_equipment", {"mpp.output_station_chest"}} end
	if not inserter then return nil,{"mpp.output_station_equipment", {"mpp.output_station_inserter"}} end
	local pole = choices.pole_choice or "medium-electric-pole"
	if pole == "none" or pole == "zero_gap" then pole = nil end
	local pole_quality = choices.pole_quality_choice or "normal"
	if not script.feature_flags.quality or not prototypes.quality[pole_quality] then pole_quality = "normal" end
	for _,name in ipairs{"straight-rail","train-stop",pole} do
		if not prototypes.entity[name] then return nil,{"mpp.output_station_equipment",name} end
	end
	local specs,keepout={},{}
	local underground=util.belt_struct(belt_name).related_underground_belt
	local function cargo_x(i) return station.cargo_center(choices,i) end
	-- Keep the belt module beside the wagons; locomotives may project beyond it.
	local bx,by=cargo_x(1)-outputs-3.5,-8.5-wagons
	if double and bx<=.5 and bx+wagons-1>=-.5 then bx=-wagons-1.5 end
	local tail=0
	for _,piece in ipairs(reference.specs) do tail=math.max(tail,piece.y-reference.output_y) end
	if through then bx,by=cargo_x(1)-2.5,-5.5 end
	by=by-tail
	local function add(name,x,y,direction,extra)
		local spec={name=name,x=x,y=y,direction=direction or N,thing="belt"}
		for k,v in pairs(extra or {}) do spec[k]=v end
		specs[#specs+1]=spec
		return spec
	end
	local function belt(x,y,direction) return add(belt_name,x,y,direction) end
	for _,piece in ipairs(reference.specs) do
		add(piece.name,bx+piece.x,by+piece.y-reference.output_y,piece.direction,
			{type=piece.type,input_priority=piece.input_priority,output_priority=piece.output_priority,filter=piece.filter})
	end
	for _,p in ipairs(reference.keepout) do keepout[#keepout+1]={x=bx+p.x,y=by+p.y-reference.output_y} end
	local ports={}
	for _,p in ipairs(reference.inputs) do ports[#ports+1]={x=bx+p.x,y=by+p.y-reference.output_y} end
	local stage=reference.stage or {first=1,last=#reference.specs,first_reserved=1}
	local stage_outputs={}
	if reference.stage then
		for _,p in ipairs(stage.outputs) do stage_outputs[#stage_outputs+1]={x=bx+p.x,y=by+p.y-reference.output_y} end
	else
		for i=0,outputs-1 do stage_outputs[#stage_outputs+1]={x=bx+i,y=by} end
	end
	local last_reserved=#keepout
	local loading_inputs={}
	if through then
		-- Six parallel feeds per wagon enter from one side. The blue/green
		-- tunnel spans both chest rows and the rail; both endpoints are picked
		-- by the loading arms, so no second belt bundle crosses the station.
		for i=0,outputs-1 do
			local offset,wagon=bank.feed_position(i)
			local tx=bx+offset
			add(underground,tx,-4.5,S,{type="input"})
			add(underground,tx,4.5,S,{type="output"})
			loading_inputs[#loading_inputs+1]={x=tx,y=-4.5,wagon=wagon,side=-1}
		end
	else
		for i=0,wagons-1 do
			local sx=bx+(double and wagons or 0)+i
			local row=-8.5-i
			local first=cargo_x(i+1)-.5
			for y=by+1,row-1 do belt(sx,y,S) end
			for x=sx,first-1 do belt(x,row,E) end
			for y=row,-7.5 do belt(first,y,S) end
		end
		if double then
			for i=0,wagons-1 do
				local column=bx+i
				local wagon=wagons-i
				local row=8.5+wagons-1-i
				local first=cargo_x(wagon)-.5
				for y=by+1,-4.5 do belt(column,y,S) end
				add(underground,column,-3.5,S,{type="input"})
				add(underground,column,1.5,S,{type="output"})
				for y=2.5,row-1 do belt(column,y,S) end
				for x=column,first-1 do belt(x,row,E) end
				for y=row,7.5,-1 do belt(first,y,N) end
			end
		end
		local splitter=assert(balancer.equipment(belt_name))
		for _,side in ipairs(double and {-1,1} or {-1}) do
			for wagon=1,wagons do
				local center=cargo_x(wagon)
				local function feed(name,x,y,dir)
					if side==1 then y=-y;dir=(S-dir)%16 end
					return add(name,x,y,dir)
				end
				-- Split into four equal branches: three feed chest pairs, one loops
				-- back into the unused input of the first splitter.
				feed(splitter,center,-6.5,S)
				feed(splitter,center-1,-5.5,S)
				feed(belt_name,center+.5,-5.5,E)
				feed(splitter,center+1.5,-6,E)
				feed(belt_name,center+2.5,-5.5,S)
				feed(belt_name,center+2.5,-6.5,N)
				feed(belt_name,center+2.5,-7.5,W)
				feed(belt_name,center+1.5,-7.5,W)
				feed(belt_name,center+.5,-7.5,S)
				for pair=-2,2,2 do
					feed(splitter,center+pair,-4.5,S)
				end
				for x=center-2.5,center+2.5 do for y=-7.5,-4.5 do
					keepout[#keepout+1]={x=x,y=side==-1 and y or -y}
				end end
				loading_inputs[#loading_inputs+1]={x=center-.5,y=side*7.5,wagon=wagon,side=side}
			end
		end
	end
	station.add_track(choices,add)
	local loaders=choices.station_sync_choice and wagons>1 and {}
	for _,side in ipairs(double and {-1,1} or {-1}) do
		-- Vanilla inserters pick up to the north and drop to the south at direction zero.
		local direction=side==-1 and N or S
		for i=1,wagons do
			if loaders then loaders[i]=loaders[i] or {} end
			for offset=-2.5,2.5 do
				local x=cargo_x(i)+offset
				local loader=add(inserter,x,side*1.5,direction)
				loader.quality=inserter_quality
				local buffer=add(chest,x,side*2.5,N)
				buffer.quality=chest_quality
				local feeder=add(inserter,x,side*3.5,direction)
				feeder.quality=inserter_quality
				if loaders then loaders[i][#loaders[i]+1]={arm=loader,chest=buffer,feeder=feeder} end
			end
		end
		if pole then
			for i=0,wagons do add(pole,cargo_x(1)-3.5+7*i,side*2.5,N).quality = pole_quality end
		end
	end
	if loaders then
		local missing=sync.add(add,loaders,cargo_x(1)-3.5,through)
		if missing then return nil,{"mpp.output_station_equipment",missing} end
	end
	local extent=0
	for _,p in ipairs(specs) do extent=math.max(extent,math.abs(p.x),math.abs(p.y)) end
	return {specs=specs,inputs=ports,loading_inputs=loading_inputs,keepout=keepout,outputs=outputs,extent=extent,
		stage=stage,stage_outputs=stage_outputs,last_stage_reserved=last_reserved,
		locomotives=heads,rear=choices.output_rear_count_choice or 0,wagons=wagons,double=double,through_loading=through,reference=reference.source_label,groups=reference.groups,shared=reference.shared}
end

function station.transform(x,y,direction,mirror)
	if mirror then x=-x end
	local delta=util.direction_coord[direction]
	return delta.y*x+delta.x*y,-delta.x*x+delta.y*y
end

local function reflected(priority)
	if priority=="left" then return "right" end
	if priority=="right" then return "left" end
	return priority
end

local function transformed(piece,direction,mirror)
	local y=piece.station_control and mirror and -piece.y or piece.y
	local x,ty=station.transform(piece.x,y,direction,mirror)
	local dir=((mirror and -piece.direction or piece.direction)+direction-S)%16
	if piece.station_rail then dir=dir%8 end
	local input,output=piece.input_priority,piece.output_priority
	if mirror then input,output=reflected(input),reflected(output) end
	return x,ty,dir,piece.station_stock and dir/16 or piece.orientation,input,output
end

function station.transform_piece(piece,direction,mirror)
	local result={}
	for k,v in pairs(piece) do result[k]=v end
	result.x,result.y,result.direction,result.orientation,result.input_priority,result.output_priority=transformed(piece,direction,mirror)
	return result
end

function station.cursor_entities(layout,direction,mirror)
	local entities,indices={},{}
	for i,piece in ipairs(layout.specs) do
		local x,y,facing,orientation,input,output=transformed(piece,direction,mirror)
		local p=piece
		-- Rail blueprint coordinates use odd tile centers within the absolute two-tile grid.
		entities[i]={entity_number=i,name=p.name,quality=p.quality,position={x=x+1,y=y+1},direction=facing,
			orientation=orientation,type=p.type,input_priority=input,output_priority=output,filter=p.filter,
			tags={mpp_station_cursor=true}}
		if p.station_circuit then sync.blueprint(indices,entities[i],p.station_circuit) end
	end
	return entities
end

function station.prepare(state,progress)
	local layout,err
	if progress then layout=progress.layout end
	if not layout then
		layout,err=station.geometry(state.belt_specification.count,state,state.belt_choice)
		if progress then progress.layout=layout end
	end
	if not layout then return false,err,{routes={},issues={{position=state.belt_target.position,reason=err}}} end
	state._belt_search_margin=math.max(state._belt_search_margin or 0,layout.extent+16)
	local anchor=state.belt_target.position
	local direction,mirror=state.belt_target.direction,state.belt_target.mirror==true
	local c=state.coords
	local origin=util.revert_world(c.gx,c.gy,state.direction_choice,0,0,c.tw,c.th)
	local belt_x,belt_y=math.floor(origin[1])+.5,math.floor(origin[2])+.5
	local function grid(x,y,rail)
		return util.coord_convert[state.direction_choice](x-(rail and origin[1] or belt_x),y-(rail and origin[2] or belt_y),0,0)
	end
	local function world_direction(dir) return util.clamped_rotation(-defines.direction[state.direction_choice]-E,dir) end
	local entities,issues,stage_issues,moving={},{},{},{}
	local first=1
	if progress then
		if progress.entities then entities,issues,stage_issues,moving=progress.entities,progress.issues,progress.stage_issues,progress.moving
		else progress.entities,progress.issues,progress.stage_issues,progress.moving=entities,issues,stage_issues,moving end
		first=progress.index or 1
	end
	local last=progress and math.min(first+127,#layout.specs) or #layout.specs
	for i=first,last do
		local piece=layout.specs[i]
		local px,py,facing,orientation,input,output=transformed(piece,direction,mirror)
		local p=piece
		local x,y=grid(anchor.x+px,anchor.y+py,p.station_rail)
		local spec={name=p.name,quality=p.quality,grid_x=x,grid_y=y,direction=world_direction(facing),
			type=p.type,orientation=orientation,thing=p.thing,input_priority=input,
			output_priority=output,filter=p.filter,station_name=p.station_name,station_stock=p.station_stock,station_rail=p.station_rail,
			station_circuit=p.station_circuit}
		if i>=layout.stage.first and i<=layout.stage.last then moving[spec]=true end
		if not obstacles.can_place(state,p.name,{x=anchor.x+px,y=anchor.y+py},facing) then
			spec.preview_blocked=true
			local list=moving[spec] and stage_issues or issues
			list[#list+1]={position={x=anchor.x+px,y=anchor.y+py},reason={"mpp.output_station_blocked"}}
		end
		entities[#entities+1]=spec
	end
	if last<#layout.specs then progress.index=last+1;return end
	local connection={}
	for k,v in pairs(state) do connection[k]=v end
	connection.output_station_choice=false
	connection.output_balance_choice=false
	connection.planned={}
	for _,p in ipairs(state.planned or {}) do connection.planned[#connection.planned+1]=p end
	for _,p in ipairs(entities) do connection.planned[#connection.planned+1]=p end
	for i,p in ipairs(layout.keepout) do
		local x,y=station.transform(p.x,p.y,direction,mirror)
		local gx,gy=grid(anchor.x+x,anchor.y+y)
		local reserved={name=state.belt_choice,grid_x=gx,grid_y=gy,direction=N}
		connection.planned[#connection.planned+1]=reserved
		if i>=layout.stage.first_reserved and i<=layout.last_stage_reserved then moving[reserved]=true end
	end
	connection.belt_input_targets={}
	connection.interchangeable_belt_inputs=true
	for i,p in ipairs(layout.inputs) do
		local x,y=station.transform(p.x,p.y,direction,mirror)
		local gx,gy=grid(anchor.x+x,anchor.y+y)
		connection.belt_input_targets[i]={x=math.floor(gx+.5),y=math.floor(gy+.5)}
	end
	-- The global stage balances any source assignment; preserve bundle order
	-- after reflection before trying alternate routes.
	table.sort(connection.belt_input_targets,function(a,b)
		if state.belt_direction==W then return a.y<b.y end
		if state.belt_direction==E then return a.y>b.y end
		if state.belt_direction==N then return a.x>b.x end
		return a.x<b.x
	end)
	local outputs={}
	for _,p in ipairs(layout.stage_outputs) do
		local x,y=station.transform(p.x,p.y,direction,mirror)
		local gx,gy=grid(anchor.x+x,anchor.y+y)
		outputs[#outputs+1]={x=gx,y=gy}
	end
	return {connection=connection,entities=entities,issues=issues,stage_issues=stage_issues,moving=moving,outputs=outputs,count=layout.outputs}
end

function station.finish(state,stage,ok,routes,diagnostic)
	local connection,entities,issues,stage_issues=stage.connection,stage.entities,stage.issues,stage.stage_issues
	if ok and #issues==0 then
		local distance
		routes,distance=placement.at_turn(connection,routes,stage.moving,stage.outputs,stage.turn)
		if not routes then return end
		if distance then stage_issues={} end
	end
	for _,issue in ipairs(stage_issues) do issues[#issues+1]=issue end
	-- A completed sliced route is owned by the job. The synchronous
	-- API and partial diagnostics still receive a separate list.
	local combined
	if ok and stage.turn then combined=routes
	else
		combined={}
		for _,p in ipairs(ok and routes or diagnostic and diagnostic.routes or {}) do combined[#combined+1]=p end
	end
	for _,p in ipairs(entities) do combined[#combined+1]=p end
	if not ok or #issues>0 then
		for _,issue in ipairs(diagnostic and diagnostic.issues or {}) do issues[#issues+1]=issue end
		return false,not ok and routes or {"mpp.output_station_blocked"},{routes=combined,issues=issues}
	end
	state.balanced_output_count=stage.count
	return true,combined
end

function station.plan(state,route)
	local stage,err,details=station.prepare(state)
	if not stage then return false,err,details end
	local connection=stage.connection
	local ok,routes,diagnostic=route(connection)
	if not ok and connection.interchangeable_belt_inputs and #connection.belt_input_targets>1 then
		-- Either input order has the same balance; reflection can put the shorter ingress on the other side.
		local targets=connection.belt_input_targets
		for i=1,math.floor(#targets/2) do targets[i],targets[#targets-i+1]=targets[#targets-i+1],targets[i] end
		local retry,other,details=route(connection)
		if retry then ok,routes,diagnostic=retry,other,details
		elseif #(details and details.routes or {})>#(diagnostic and diagnostic.routes or {}) then diagnostic=details end
	end

	return station.finish(state,stage,ok,routes,diagnostic)
end

return station
