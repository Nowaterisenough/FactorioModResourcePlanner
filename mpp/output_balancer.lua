local util = require("mpp.mpp_util")
local obstacles = require("mpp.obstacles")
local wide = require("mpp.balancer_wide")
local placement = require("mpp.balancer_placement")
local balancer = {}
local N,E,S,W = defines.direction.north,defines.direction.east,defines.direction.south,defines.direction.west
local cache = {}

balancer.default_count = 8
balancer.max_count = 32
balancer.max_inputs = 128

function balancer.core_input_limit(outputs)
	return outputs==24 and 24 or math.max(balancer.max_count,outputs)
end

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

local reference_layouts = require("mpp.balancer_blueprints")
local matrix_layouts = require("mpp.balancer_matrix")
local function choose_matrix(inputs,outputs,reach)
	local row=matrix_layouts[inputs]
	local variants=row and row[outputs]
	if not variants then return end
	for _,entry in ipairs(variants) do
		if entry.reach<=reach then return entry end
	end
end
local single_tier_cache={}
local function single_tier_tunnels(entry)
 if single_tier_cache[entry]~=nil then return single_tier_cache[entry] end
 local cells,claimed={},{}
 for _,e in ipairs(entry.entities) do if e[1]=="underground" then cells[key(e[2],e[3])]=e end end
 for _,e in pairs(cells) do if e[5]=="input" then
  local d=util.direction_coord[e[4]];local output
  for distance=1,entry.reach do
   local other=cells[key(e[2]+d.x*distance,e[3]+d.y*distance)]
   if other and other[5]=="output" and other[4]==e[4] then output=other;break end
  end
  if not output or claimed[output] then single_tier_cache[entry]=false;return false end
  claimed[output]=true
 end end
 for _,e in pairs(cells) do if e[5]=="output" and not claimed[e] then single_tier_cache[entry]=false;return false end end
 single_tier_cache[entry]=true;return true
end

local function choose_reference(inputs,outputs,reach,matrix,exact_inputs)
	local best,best_score
	for _,entry in ipairs(reference_layouts) do
		if not entry.disabled and entry.n>=inputs and entry.m==outputs and entry.reach<=reach
			and (not exact_inputs or entry.n==inputs) and single_tier_tunnels(entry) then
			local min_x,max_x,min_y,max_y=math.huge,-math.huge,math.huge,-math.huge
			for _,e in ipairs(entry.entities) do min_x=math.min(min_x,e[2]);max_x=math.max(max_x,e[2]);min_y=math.min(min_y,e[3]);max_y=math.max(max_y,e[3]) end
			local area=(max_x-min_x+1)*(max_y-min_y+1)
			local score=matrix and (entry.n-inputs)*1000000+area*100+#entry.entities+(entry.tu and 0 or .1)
				or (entry.n-inputs)*1000000+(entry.tu and 0 or 100000)+area*100+#entry.entities
			if not best_score or score<best_score then best,best_score=entry,score end
		end
	end
	return best
end

local function geometry(inputs, outputs, belt_name, preference)
	local matrix=preference=="matrix" or preference=="station" or inputs<=8 and outputs<=8
	local cache_key = inputs..":"..outputs..":"..belt_name..":"..tostring(matrix)..(preference=="station" and ":station" or "")
	if cache[cache_key] then return cache[cache_key] end
	local splitter, underground, reach = equipment(belt_name)
	if not splitter or not reach or reach<2 then return nil,{"mpp.output_balance_equipment"} end
	-- Preserve independent mining feeds. When they exceed the reference book's
	-- input width, fold them outside the mine before the normal output balancer.
	-- The final output count is unchanged; each fold preserves both belt sides.
	local fold_width=balancer.core_input_limit(outputs)
	if inputs>fold_width then
		local channels=math.max(fold_width,math.ceil(inputs/2))
		local core,err=geometry(channels,outputs,belt_name,preference)
		if not core then return nil,err end
		local specs,keepout,ports={},{},{}
		-- Compact feedback cores keep their return loops to the right. Fold
		-- incoming pairs on the left, so no input must fan across those loops.
		if core.compact_input_folds or preference=="station" then
			for _,piece in ipairs(core.specs) do specs[#specs+1]=piece end
			for _,point in ipairs(core.keepout) do keepout[#keepout+1]=point end
			local pairs=inputs-channels
			local front=core.inputs[1].y-pairs-3
			local function add(name,x,y,dir) specs[#specs+1]={name=name,x=x,y=y,direction=dir or S} end
			for i,port in ipairs(core.inputs) do
				local paired=i<=pairs
				local x=port.x-(paired and pairs-i+1 or 0)
				if paired then
					add(splitter,x+.5,front)
					ports[#ports+1]={x=x,y=front-1};ports[#ports+1]={x=x+1,y=front-1}
					keepout[#keepout+1]={x=x+1,y=front+1}
				else add(belt_name,x,front);ports[#ports+1]={x=x,y=front-1} end
				local turn=front+2+(paired and pairs-i or 0)
				for y=front+1,turn-1 do add(belt_name,x,y) end
				for column=x,port.x-1 do add(belt_name,column,turn,E) end
				for y=turn,port.y do add(belt_name,port.x,y) end
			end
			local result={specs=specs,keepout=keepout,inputs=ports,output_y=core.output_y,
				width=core.width+pairs,extent=math.max(core.extent+pairs+4,math.abs(ports[1].x)),
				source_label=core.source_label.." + input folds",reference_count=core.reference_count,compact_input_folds=true}
			cache[cache_key]=result
			return result
		end
		for _,piece in ipairs(core.specs) do specs[#specs+1]=piece end
		for _,point in ipairs(core.keepout) do keepout[#keepout+1]=point end
		local front,offset=math.huge,0
		for i,port in ipairs(core.inputs) do front=math.min(front,port.y);offset=math.max(offset,port.x-3*(i-1)) end
		local direct=true
		for i=2,#core.inputs do
			if core.inputs[i].x-core.inputs[i-1].x<2 or core.inputs[i].y~=core.inputs[1].y then direct=false end
		end
		front=front-channels-3
		local pairs=inputs-channels
		local function add(name,x,y,dir)
			specs[#specs+1]={name=name,x=x,y=y,direction=dir or S}
		end
		for i,port in ipairs(core.inputs) do
			if direct then
				if i<=pairs then
					add(splitter,port.x+.5,port.y-1,S)
					ports[#ports+1]={x=port.x,y=port.y-2};ports[#ports+1]={x=port.x+1,y=port.y-2}
					keepout[#keepout+1]={x=port.x+1,y=port.y}
				else add(belt_name,port.x,port.y-1,S);ports[#ports+1]={x=port.x,y=port.y-2} end
				add(belt_name,port.x,port.y,S)
			else
				local x=offset+3*(i-1)
				if i<=pairs then
					add(splitter,x+.5,front,S)
					ports[#ports+1]={x=x,y=front-1};ports[#ports+1]={x=x+1,y=front-1}
					keepout[#keepout+1]={x=x+1,y=front+1}
				else add(belt_name,x,front,S);ports[#ports+1]={x=x,y=front-1} end
				local turn=front+i
				for y=front+1,turn-1 do add(belt_name,x,y,S) end
				for column=x,port.x+1,-1 do add(belt_name,column,turn,W) end
				for y=turn,port.y do add(belt_name,port.x,y,S) end
			end
		end
		local result={specs=specs,keepout=keepout,inputs=ports,output_y=core.output_y,
			width=direct and core.width or math.max(core.width,offset+3*channels),extent=direct and core.extent+2 or math.max(core.extent,offset+3*channels,core.output_y-front+2),
			source_label=core.source_label.." + input folds",reference_count=core.reference_count}
		cache[cache_key]=result
		return result
	end
	local use_16_fallback=inputs>=9 and inputs<=16 and outputs<=16
	local entry=choose_matrix(inputs,outputs,reach)
	if not entry then
		if inputs<=8 and outputs<=8 then return nil,{"mpp.output_balance_reference_equipment",inputs,outputs} end
		entry=choose_reference(inputs,outputs,reach,matrix,use_16_fallback)
	end
	-- Keep return paths beside the square core instead of crossing the whole
	-- input bundle. Lower-tier belts use the compatible compositional core.
	if outputs==24 and (inputs>6 or not matrix and not entry) then
		if reach>=9 then
			local core,err=geometry(32,32,belt_name,"matrix")
			if not core then return nil,err end
			entry=wide.feedback(24,core,belt_name,splitter,underground)
		else
			local core,err=geometry(8,8,belt_name,"matrix")
			if not core then return nil,err end
			local mixer,mix_err=geometry(3,3,belt_name,"matrix")
			if not mixer then return nil,mix_err end
			entry=wide.reference(24,core,belt_name,splitter,underground,mixer)
		end
	end
	-- Extend the small matrix with equal two-way branches instead of oversized feedback loops.
	if matrix and inputs<=8 and outputs>8 and outputs%2==0 and (not entry or entry.n~=inputs) and not (outputs==24 and inputs>6) then
		local core,err=geometry(inputs,outputs/2,belt_name,"matrix")
		if not core then return nil,err end
		local specs,keepout={},{}
		for _,piece in ipairs(core.specs) do specs[#specs+1]=piece end
		for _,p in ipairs(core.keepout) do keepout[#keepout+1]=p end
		local channels=outputs/2
		local start_y=core.output_y
		for _,piece in ipairs(core.specs) do start_y=math.max(start_y,math.ceil(piece.y)) end
		local branch_y=start_y+channels
		for i=0,channels-1 do
			local row=start_y+channels-i
			for y=core.output_y+1,row-1 do specs[#specs+1]={name=belt_name,x=i,y=y,direction=S} end
			for x=i,2*i-1 do specs[#specs+1]={name=belt_name,x=x,y=row,direction=E} end
			for y=row,branch_y do specs[#specs+1]={name=belt_name,x=2*i,y=y,direction=S} end
			specs[#specs+1]={name=splitter,x=2*i+.5,y=branch_y+1,direction=S}
			for x=2*i,2*i+1 do specs[#specs+1]={name=belt_name,x=x,y=branch_y+2,direction=S} end
		end
		local output_y=branch_y+2
		local result={specs=specs,inputs=core.inputs,output_y=output_y,width=outputs,keepout=keepout,
			source_label=core.source_label.." + 1_2",reference_count=core.reference_count+channels,
			extent=math.max(core.extent+output_y-core.output_y,outputs)}
		cache[cache_key]=result
		return result
	end

	local adapting=entry==nil
	local width=1
	while width<math.max(inputs,outputs) do width=width*2 end
	if adapting then
		entry=choose_reference(width,width,reach,matrix,use_16_fallback)
		if not entry and (use_16_fallback or (width>32 and width<=128)) then
			-- Compose the requested square when the book has none for this belt tier.
			local half,err=geometry(width/2,width/2,belt_name,"matrix")
			if not half then return nil,err end
			entry=wide.reference(width,half,belt_name,splitter,underground)
		end
	end
	if not entry then return nil,{"mpp.output_balance_reference_equipment",inputs,outputs} end
	local specs,occupied,keepout={},{},{}
	local names={belt=belt_name,splitter=splitter,underground=underground}
	local function add(name,x,y,direction,kind,input_priority,output_priority,filter)
		local spec={name=name,x=x,y=y,direction=direction or S,type=kind,input_priority=input_priority,output_priority=output_priority,filter=filter}
		local cells={{x,y}}
		if name==splitter then
			cells=(spec.direction==N or spec.direction==S) and {{x-.5,y},{x+.5,y}} or {{x,y-.5},{x,y+.5}}
		end
		for _,p in ipairs(cells) do assert(not occupied[key(p[1],p[2])],"overlapping blueprint entities");occupied[key(p[1],p[2])]=true end
		specs[#specs+1]=spec
		return spec
	end
	local function belt(x,y,dir) return add(belt_name,x,y,dir) end
	local function tunnel(x1,y1,x2,y2,dir)
		add(underground,x1,y1,dir,"input");add(underground,x2,y2,dir,"output")
	end
	for _,e in ipairs(entry.entities) do add(names[e[1]],e[2],e[3],e[4],e[5],e[6],e[7],e[8]) end
	local y=entry.outputs[1][2]
	local output_y=y
	local power=outputs
	while power>1 and power%2==0 do power=power/2 end
	local reducing=adapting and entry.m>outputs and power==1
	local contiguous=true
	for i=1,outputs do if entry.outputs[i][1]~=i-1 then contiguous=false end end
	if not contiguous then output_y=y+outputs+1 end
	if reducing then
		local channels=entry.outputs
		while #channels>outputs do
			local count=#channels/2
			for i=0,count-1 do
				local x=channels[2*i+1][1]
				assert(channels[2*i+2][1]==x+1,"reference outputs are not adjacent")
				add(splitter,x+.5,y,S)
				keepout[#keepout+1]={x=x+1,y=y+1}
			end
			for i=0,count-1 do
				local x=channels[2*i+1][1]
				for row=y+1,y+i do belt(x,row) end
				for column=x,i+1,-1 do belt(column,y+i+1,W) end
				for row=y+i+1,y+count+1 do belt(i,row) end
			end
			channels={}
			for i=0,count-1 do channels[#channels+1]={i,y+count+2} end
			y=y+count+2
		end
		output_y=y
		for i=0,outputs-1 do belt(i,output_y) end
	else for i=0,outputs-1 do
		local x=entry.outputs[i+1][1]
		if contiguous then belt(x,y)
		else
			for row=y,y+i-1 do belt(x,row) end
			for column=x,i+1,-1 do belt(column,y+i,W) end
			for row=y+i,output_y do belt(i,row) end
		end
	end end
	local input_ports={}
	for i=1,inputs do input_ports[i]={x=entry.inputs[i][1],y=entry.inputs[i][2]} end
	if adapting and entry.m>outputs and not reducing then
		width=entry.n
		local prefix_y=entry.inputs[1][2]-width-3
		local prefix_x=0
		for i=0,width-1 do prefix_x=math.max(prefix_x,entry.inputs[i+1][1]-4*i) end
		for i=0,width-1 do
			local x=prefix_x+4*i
			add(splitter,x+.5,prefix_y,S)
			keepout[#keepout+1]={x=x+1,y=prefix_y+1}
			local turn=prefix_y+1+i
			local destination=entry.inputs[i+1]
			for row=prefix_y+1,turn-1 do belt(x,row) end
			for column=x,destination[1]+1,-1 do belt(column,turn,W) end
			for row=turn,destination[2] do belt(destination[1],row) end
			if i<inputs then input_ports[i+1]={x=x,y=prefix_y-1} end
		end
		local free={}
		for i=inputs,width-1 do free[#free+1]=i end
		for i=0,inputs-1 do free[#free+1]=i end
		local selected_ports={}
		for i=1,width-outputs do selected_ports[i]=free[i] end
		table.sort(selected_ports)
		local feedback={}
		for i=outputs,width-1 do
			local port=selected_ports[i-outputs+1]
			local target={x=prefix_x+4*port+(port<inputs and 1 or 0),y=prefix_y-1}
			local source=entry.outputs[i+1]
			local row=y+1+width-1-i
			local column=4*width+4*(i-outputs)+2
			for r=source[2],row-1 do belt(source[1],r) end
			for x=source[1],column-1 do belt(x,row,E) end
			for r=row,y+width-outputs+2 do belt(column,r) end
			feedback[#feedback+1]={source={x=column,y=y+width-outputs+2},target=target}
		end
		for i,connection in ipairs(feedback) do
			local source,target=connection.source,connection.target
			local column=8*width+4*i+4
			local row=source.y+3*(#feedback-i)+1
			local top=prefix_y-3-3*i
			for y1=source.y+1,row-1 do belt(source.x,y1) end
			for x=source.x,column-1 do belt(x,row,E) end
			belt(column,row,N)
			local crossings={}
			for j=i+1,#feedback do crossings[feedback[j].source.y+3*(#feedback-j)+1]=true end
			local cursor=row-1
			while cursor>top do
				if crossings[cursor-1] then tunnel(column,cursor,column,cursor-2,N);cursor=cursor-3
				else belt(column,cursor,N);cursor=cursor-1 end
			end
			belt(column,top,W);crossings={}
			for j=i+1,#feedback do crossings[feedback[j].target.x]=true end
			cursor=column-1
			while cursor>target.x do
				if crossings[cursor-1] then tunnel(cursor,top,cursor-2,top,W);cursor=cursor-3
				else belt(cursor,top,W);cursor=cursor-1 end
			end
			for y1=top,target.y do belt(target.x,y1) end
		end
		if inputs>outputs then
			-- Feedback into an occupied input can enclose the next input behind its return belt.
			-- Bring external feeds ahead of those loops without changing the reference core.
			local front=prefix_y-3-3*#feedback-2
			for _,port in ipairs(input_ports) do
				local row=front
				while row<=port.y do
					if occupied[key(port.x,row+1)] and row<port.y then
						local exit=row+2
						while occupied[key(port.x,exit)] do exit=exit+1 end
						assert(exit<=port.y and exit-row<=reach,"feedback crossing exceeds underground reach")
						tunnel(port.x,row,port.x,exit,S)
						row=exit+1
					else belt(port.x,row);row=row+1 end
				end
				port.y=front-1
			end
		end
	end
	if outputs==1 and inputs==2 then keepout[#keepout+1]={x=1,y=1} end
	-- Reserve the reference footprint so ingress routes cannot enter an empty splitter outlet.
	local min_x,max_x,min_y,max_y=math.huge,-math.huge,math.huge,-math.huge
	for _,piece in ipairs(specs) do min_x=math.min(min_x,math.floor(piece.x));max_x=math.max(max_x,math.ceil(piece.x));min_y=math.min(min_y,math.floor(piece.y));max_y=math.max(max_y,math.ceil(piece.y)) end
	local reserve_x1,reserve_x2,reserve_y1,reserve_y2=math.huge,-math.huge,math.huge,-math.huge
	for _,e in ipairs(entry.entities) do reserve_x1=math.min(reserve_x1,math.floor(e[2]));reserve_x2=math.max(reserve_x2,math.ceil(e[2]));reserve_y1=math.min(reserve_y1,math.floor(e[3]));reserve_y2=math.max(reserve_y2,math.ceil(e[3])) end
	for x=reserve_x1,reserve_x2 do for row=reserve_y1,reserve_y2 do
		if not occupied[key(x,row)] then keepout[#keepout+1]={x=x,y=row} end
	end end
	local extent=math.max(math.abs(min_x),math.abs(max_x),math.abs(min_y-output_y),math.abs(max_y-output_y))
	local result={specs=specs,inputs=input_ports,output_y=output_y,width=width,keepout=keepout,source_label=entry.label,
		source=entry.source,lane=entry.lane,reference_count=#entry.entities,extent=extent,compact_input_folds=entry.compact_input_folds}
	cache[cache_key]=result
	return result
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
	local combined={}
	for _,piece in ipairs(ok and routes or diagnostic and diagnostic.routes or {}) do combined[#combined+1]=piece end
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
