local util = require("mpp.mpp_util")
local obstacles = require("mpp.obstacles")
local preview_bounds = require("mpp.preview_bounds")
local renderer = {}
local N,E,S,W,ROTATION = defines.direction.north,defines.direction.east,defines.direction.south,defines.direction.west,16
local names={[2]="northeast",[6]="southeast",[10]="southwest",[14]="northwest",[N]="north",[E]="east",[S]="south",[W]="west"}
local directions={N,E,S,W}
local rail_layers={"rail-stone-path-lower","rail-stone-path","rail-tie","rail-screw","rail-metal"}
local pipe_shapes={[0]="single",[1]="ending_up",[2]="ending_right",[4]="ending_down",[8]="ending_left",
	[5]="straight_vertical",[10]="straight_horizontal",[3]="corner_up_right",[9]="corner_up_left",
	[6]="corner_down_right",[12]="corner_down_left",[7]="t_right",[11]="t_up",[13]="t_left",[14]="t_down",[15]="cross"}
local function key(x,y) return x..","..y end
local function position(pos) return pos.x or pos[1],pos.y or pos[2] end
local sprite_paths={}
local artworks={entity={},tile={}}
local entity_shapes={}

local function grid_at(grid,x,y)
	local row=grid[y]
	return row and row[x]
end

local function flat_at(grid,x,y) return grid[key(x,y)] end

local function grid_set(grid,x,y,value,only_empty)
	local row=grid[y]
	if not row then row={};grid[y]=row end
	if not only_empty or not row[x] then row[x]=value end
end

local function topology_shape(shapes,kind,direction,endpoint)
	local by_type=shapes[kind]
	if not by_type then by_type={};shapes[kind]=by_type end
	local by_direction=by_type[direction]
	if not by_direction then by_direction={};by_type[direction]=by_direction end
	local k=endpoint or false
	local shape=by_direction[k]
	if not shape then shape={type=kind,direction=direction,kind=endpoint};by_direction[k]=shape end
	return shape
end

local function entity_shape(name)
	local shape=entity_shapes[name]
	if not shape then
		local proto=prototypes.entity[name]
		if not proto then return end
		-- Only prototype data is cached here; world neighbors are rebuilt on every render.
		shape={type=proto.type,ports={}}
		local boxes=proto.fluidbox_prototypes or {}
		for _,direction in ipairs(directions) do
			local ports={}
			for _,box in pairs(boxes) do
				for _,connection in pairs(box.pipe_connections) do
					if connection.connection_type=="normal" then
						local offset=connection.positions[direction/4+1]
						if offset then
							local x,y=position(offset)
							ports[#ports+1]={x=x,y=y,facing=(connection.direction+direction)%ROTATION}
						end
					end
				end
			end
			shape.ports[direction]=ports
		end
		entity_shapes[name]=shape
	end
	return shape
end

local function color_key(color)
	return table.concat({color.r or color[1] or 0,color.g or color[2] or 0,
		color.b or color[3] or 0,color.a or color[4] or 1},",")
end

local function valid_sprite(path)
	local valid=sprite_paths[path]
	if valid==nil then
		-- Sprite prototypes are fixed for this script lifetime, including missing variants.
		valid=helpers.is_valid_sprite_path(path)
		sprite_paths[path]=valid
	end
	return valid
end

local function artwork(spec,tile,variant)
	local name=(tile and "tile-" or "")..spec.inner_name
	local cache=tile and artworks.tile or artworks.entity
	local options=cache[spec.inner_name]
	if not options then options={};cache[spec.inner_name]=options end
	local direction=spec.direction or N
	local k=direction+(spec.mirror and ROTATION or 0)
	local facing=options[k]
	if not facing then facing={};options[k]=facing end
	local result=facing[variant]
	if result then return result end
	result={}
	local prefix="mpp-preview-"..name.."-"
	local base=prefix..variant
	local horizontal=direction==N or direction==S
	local sx=spec.mirror and horizontal and -1 or 1
	local sy=spec.mirror and not horizontal and -1 or 1
	if spec.mirror and valid_sprite(base.."-flipped-1") then base=base.."-flipped";sx,sy=1,1 end
	if not valid_sprite(base.."-1") then base=prefix..(names[direction] or "north") end
	local function append(prefix,x_scale,y_scale,orientation,render_layer)
		local index=1
		while valid_sprite(prefix..index) do
			result[#result+1]={sprite=prefix..index,sx=x_scale,sy=y_scale,orientation=orientation or 0,render_layer=render_layer or "cursor"}
			index=index+1
		end
	end
	local kind=not tile and entity_shape(spec.inner_name).type
	if kind=="straight-rail" or kind=="curved-rail-a" or kind=="curved-rail-b" or kind=="half-diagonal-rail" then
		-- Native rail layers keep neighboring beds below every tie and metal segment.
		for _,layer in ipairs(rail_layers) do append(prefix..(names[direction] or "north").."-"..layer.."-",sx,sy,0,layer) end
	end
	if #result==0 then
		if valid_sprite(base.."-1") then append(base.."-",sx,sy)
		elseif tile then result.rectangle=true
		else
			local box=obstacles.entity_box(spec.inner_name,{x=0,y=0},spec.direction)
			local sprite="entity/"..spec.inner_name
			if valid_sprite(sprite) then
				result[1]={sprite=sprite,sx=sx*(box.right_bottom.x-box.left_top.x)/2,
					sy=sy*(box.right_bottom.y-box.left_top.y)/2,orientation=0,render_layer="cursor"}
			end
		end
	end
	if not tile and entity_shape(spec.inner_name).type=="inserter" then
		append("mpp-preview-"..spec.inner_name.."-hand-",1,1,direction/16)
	end
	for _,style in ipairs(result) do
		style.key=style.sprite..":"..style.sx..":"..style.sy..":"..style.orientation..":"..style.render_layer
	end
	facing[variant]=result
	return result
end

local function add_topology(job,shape,x,y,direction,kind,mirror,only_empty)
	if not shape then return end
	direction=direction or N
	local nodes,ports,shapes=job.nodes,job.ports,job.shapes
	grid_set(nodes,x,y,topology_shape(shapes,shape.type,direction,kind),only_empty)
	if shape.type=="splitter" then
		local delta=util.direction_coord[direction]
		local belt=topology_shape(shapes,"transport-belt",direction)
		grid_set(nodes,x-delta.y/2,y+delta.x/2,belt,only_empty)
		grid_set(nodes,x+delta.y/2,y-delta.x/2,belt,only_empty)
	end
	for _,port in ipairs(shape.ports[direction] or {}) do
		local px,py,facing=port.x,port.y,port.facing
		if mirror then
			if direction==N or direction==S then px=-px; facing=(-facing)%ROTATION
			else py=-py; facing=(S-facing)%ROTATION end
		end
		local connections=grid_at(ports,x+px,y+py)
		if not connections then connections={};grid_set(ports,x+px,y+py,connections) end
		connections[facing]=true
	end
end

local function preview_areas(specs,check_obstacles,first,last,planned)
	local x1,y1,x2,y2=math.huge,math.huge,-math.huge,-math.huge
	local groups=check_obstacles and {}
	for i=first or 1,last or #specs do
		local spec=specs[i]
		local x,y=position(spec.position)
		x1,y1,x2,y2=math.min(x1,x),math.min(y1,y),math.max(x2,x),math.max(y2,y)
		if planned and spec.name=="entity-ghost" then
			add_topology(planned,entity_shape(spec.inner_name),x,y,spec.direction,spec.type,spec.mirror)
		end
		if groups and spec.name=="entity-ghost" and not spec.preview_existing and not spec.preview_blocked then
			preview_bounds.include(groups,spec,x,y)
		end
	end
	local neighbor_area=x1~=math.huge and {{x1-4,y1-4},{x2+4,y2+4}} or nil
	return neighbor_area,groups and preview_bounds.area(groups)
end

local function topology(draft,neighbor_area,job,first,last)
	if neighbor_area then
		job.neighbors=draft.surface.find_entities_filtered{area=neighbor_area,
			type={"transport-belt","underground-belt","splitter","pipe","pipe-to-ground","heat-pipe",
				"mining-drill","assembling-machine","furnace","storage-tank","entity-ghost"}}
	end
	local neighbors=job.neighbors
	if neighbors then
		local start=job.neighbor_index or 1
		local finish=math.min(#neighbors,start+(last-first))
		for i=start,finish do
			local entity=neighbors[job.planned_first and #neighbors-i+1 or i]
			if entity.valid then
				local ghost=entity.type=="entity-ghost"
				local shape=entity_shape(ghost and entity.ghost_name or entity.name)
				if shape then
					local kind=shape.type=="underground-belt" and entity.belt_to_ground_type or nil
					local x,y=position(entity.position)
					add_topology(job,shape,x,y,entity.direction,kind,entity.mirroring,job.planned_first)
				end
			end
		end
		if finish<#neighbors then job.neighbor_index=finish+1;return false end
		job.neighbors=nil
	end
	for i=first,math.min(last,#draft.specs) do
		local spec=draft.specs[i]
		if spec.name=="entity-ghost" then
			local x,y=position(spec.position)
			add_topology(job,entity_shape(spec.inner_name),x,y,spec.direction,spec.type,spec.mirror)
		end
	end
	return true
end

function renderer.variant(spec,nodes,ports,lookup)
	lookup=lookup or flat_at
	local shape=entity_shape(spec.inner_name)
	local direction=spec.direction or N
	local name=names[direction] or "north"
	local x,y=position(spec.position)
	if shape.type=="underground-belt" then return name.."-"..(spec.type or "input") end
	if shape.type=="transport-belt" then
		-- A straight feed rules out a curve even if a side branch joins here.
		local delta=util.direction_coord[direction]
		local back=lookup(nodes,x-delta.x,y-delta.y)
		if back and back.direction==direction and (back.type=="transport-belt" or
			back.type=="underground-belt" and back.kind=="output") then
			local front=lookup(nodes,x+delta.x,y+delta.y)
			if front and (front.type=="transport-belt" or front.type=="underground-belt") then return name end
			return "ending_"..name
		end
		local count,incoming=0,nil
		for _,dir in ipairs(directions) do
			local delta=util.direction_coord[dir]
			local other=lookup(nodes,x-delta.x,y-delta.y)
			if other and (other.type=="transport-belt" or other.type=="underground-belt" and other.kind=="output")
				and other.direction==dir and dir~=(direction+S)%ROTATION then count=count+1;incoming=dir end
		end
		-- Atlas curve names describe the entry side, opposite to the incoming belt's movement.
		if count==1 and incoming~=direction then return names[(incoming+S)%ROTATION].."_to_"..name end
		local front=lookup(nodes,x+delta.x,y+delta.y)
		if count==0 then return "starting_"..name end
		if not front or (front.type~="transport-belt" and front.type~="underground-belt") then return "ending_"..name end
		return name
	end
	if shape.type=="pipe" or shape.type=="heat-pipe" then
		local mask=0
		for index,dir in ipairs(directions) do
			local delta=util.direction_coord[dir]
			local nx,ny=x+delta.x,y+delta.y
			local other=lookup(nodes,nx,ny)
			local connected=other and other.type==shape.type
			if shape.type=="pipe" then
				local facing=lookup(ports,nx,ny)
				connected=facing and facing[(dir+S)%ROTATION] or connected
			end
			if connected then mask=mask+2^(index-1) end
		end
		return pipe_shapes[mask]
	end
	return name
end

local function prepare_specs(prep,specs,first,last)
	if first>last then return end
	local area=preview_areas(specs,false,first,last,prep.planned_first and prep)
	local bounds=prep.neighbor_area
	if not bounds then prep.neighbor_area=area else
		for axis=1,2 do
			bounds[1][axis]=math.min(bounds[1][axis],area[1][axis])
			bounds[2][axis]=math.max(bounds[2][axis],area[2][axis])
		end
	end
end

function renderer.prepare_output(prep,before,output,limit)
	prep=prep or {nodes={},ports={},shapes={},bounds_index=1,planned_first=true}
	local first=prep.bounds_index
	local last=math.min(first+limit-1,#before+#output)
	prepare_specs(prep,before,first,math.min(last,#before))
	prepare_specs(prep,output,math.max(1,first-#before),last-#before)
	prep.bounds_index=last+1
	return prep
end

function renderer.begin(draft,choices,prepared)
	local prep=prepared or {nodes={},ports={},shapes={}}
	local area,obstacle_area
	if not prepared and #draft.specs<=192 then
		area,obstacle_area=preview_areas(draft.specs,obstacles.active(choices))
		topology(draft,area,prep,1,math.huge)
	elseif not prepared then prep.bounds_index=1;prep.planned_first=true end
	local objects={}
	-- Handles and their metadata must survive save/load and multiplayer joins together.
	local previous=draft.sprite_renderings
	local reusable=previous and previous.surface==draft.surface and previous.player_index==draft.player_index
		and previous.entries
	local entries,retained={},{}
	local styles={}
	local previous_styles=previous and previous.styles or {}
	local constants=prototypes.utility_constants or {}
	local allowed=constants.building_buildable_tint or {0.4,1,0.4,1}
	local blocked=constants.building_not_buildable_tint or {1,0.4,0.4,1}
	local allowed_key,blocked_key=color_key(allowed),color_key(blocked)
	return {nodes=prep.nodes,ports=prep.ports,prep=prep.bounds_index and prep,objects=objects,reusable=reusable,entries=entries,retained=retained,
		records={},previous_records=reusable and previous.records,styles=styles,previous_styles=previous_styles,allowed=allowed,blocked=blocked,
		allowed_key=allowed_key,blocked_key=blocked_key,choices=choices,obstacle_area=obstacle_area,next_spec=1,
		area=area,revision=draft.revision}
end

-- The job contains plain tables and LuaRenderObjects only, so interrupted
-- rendering can continue after saving/loading without a coroutine or closure.
function renderer.step(draft,job,limit,fresh_limit)
	local prep=job.prep
	if prep then
		local size=(limit or 192)*4
		if prep.bounds_index then
			local first=prep.bounds_index
			local last=math.min(#draft.specs,first+size-1)
			prepare_specs(prep,draft.specs,first,last)
			if last<#draft.specs then prep.bounds_index=last+1;return end
			job.area=prep.neighbor_area
			prep.bounds_index=nil;prep.topology_index=prep.planned_first and #draft.specs+1 or 1
			if obstacles.active(job.choices) then
				local check={};for k,v in pairs(job.choices) do check[k]=v end
				check.surface=draft.surface;check._route_chunks={};job.obstacles=check
			end
		end
		local first=prep.topology_index
		local last=first+size-1
		local done=topology(draft,prep.neighbor_area,prep,first,last)
		prep.neighbor_area=nil
		if not done then return end
		if last<#draft.specs then prep.topology_index=last+1;return end
		job.prep=nil
		if limit~=math.huge then return end
	end
	if job.box_next then
		-- Older saves can resume halfway through building their bounds array.
		local _,area=preview_areas(draft.specs,true)
		job.obstacle_area=area
		job.box_next,job.boxes=nil,nil
	end
	if job.obstacle_area then
		local index=obstacles.collect(draft.surface,job.obstacle_area,nil,job.choices)
		if next(index.tiles) or #index.boxes>0 then job.selected_obstacles=index end
		job.obstacle_area=nil
		if #draft.specs>(limit or 4096) then return end
	end
	local player=game.get_player(draft.player_index)
	local nodes,ports=job.nodes,job.ports
	local objects,reusable,entries,retained=job.objects,job.reusable,job.entries,job.retained
	local styles,previous_styles=job.styles,job.previous_styles
	local allowed,blocked=job.allowed,job.blocked
	local allowed_key,blocked_key=job.allowed_key,job.blocked_key
	local selected_obstacles=job.selected_obstacles
	local force=player.force
	local can_place_entity=draft.surface.can_place_entity
	local probe={force=force,build_check_type=defines.build_check_type.blueprint_ghost,forced=true}
	local prefix=job.retained_prefix
	local previous_objects=prefix and draft.renderings
	local function retain(entry)
		if previous_objects and #objects==prefix and previous_objects[prefix+1]==entry[1] then
			prefix=prefix+1
		else
			retained[entry[2]]=true
		end
	end
	local sprite_request=fresh_limit and {surface=draft.surface,players={player},light_mode="glow"}
	local function draw(style,pos,tint)
		local stored=styles[style.key]
		if not stored then
			-- Keep stored table sharing independent of local prototype caches after a join/load.
			stored=previous_styles[style.key] or {sprite=style.sprite,sx=style.sx,sy=style.sy,orientation=style.orientation,render_layer=style.render_layer}
			styles[style.key]=stored
		end
		style=stored
		local x,y=position(pos)
		local color=tint==blocked and blocked_key or allowed_key
		local entry=reusable and reusable[#entries+1]
		-- Compact records: object, id, style, x, y, color. Thousands survive until Apply/Cancel.
		if entry and entry[1].valid then
			local object=entry[1]
			local old=entry[3]
			if old~=style then
				if old.sprite~=style.sprite then object.sprite=style.sprite end
				if old.sx~=style.sx then object.x_scale=style.sx end
				if old.sy~=style.sy then object.y_scale=style.sy end
				if old.orientation~=style.orientation then object.orientation=style.orientation end
				if (old.render_layer or "cursor")~=style.render_layer then object.render_layer=style.render_layer end
			end
			if entry[4]~=x or entry[5]~=y then object.target=pos end
			if entry[6]~=color then object.color=tint end
			retain(entry)
			entry[3],entry[4],entry[5],entry[6]=style,x,y,color
		else
			-- Reuse the ordered prefix only, so replacing an invalid handle preserves layer order.
			reusable=nil
			local request=sprite_request or {surface=draft.surface,players={player},light_mode="glow"}
			request.sprite,request.target,request.tint=style.sprite,pos,tint
			request.x_scale,request.y_scale=style.sx,style.sy
			request.orientation,request.render_layer=style.orientation,style.render_layer
			local object=rendering.draw_sprite(request)
			entry={object,object.id,style,x,y,color}
		end
		entries[#entries+1]=entry
		objects[#objects+1]=entry[1]
	end
	local budget=limit or 192
	local discount=fresh_limit and draft.belt_target and draft.output_change
	local max_visits=discount and math.floor(budget*1.5) or budget
	local last=math.min(#draft.specs,job.next_spec+max_visits-1)
	local spent=0
	for i=job.next_spec,last do
		if spent>=budget or fresh_limit and not reusable and spent>=fresh_limit then last=i-1;break end
		local spec=draft.specs[i]
		local x,y=position(spec.position)
		local pos=spec.position.x and spec.position or {x=x,y=y}
		local tile=spec.name=="tile-ghost"
		spent=spent+1
		local variant=tile and "north" or renderer.variant(spec,nodes,ports,grid_at)
		local tint=spec.preview_blocked and blocked or allowed
		if not tile and not spec.preview_blocked and not spec.preview_existing then
			probe.name,probe.position,probe.direction=spec.inner_name,pos,spec.direction
			if job.obstacles and not obstacles.can_place(job.obstacles,spec.inner_name,pos,spec.direction)
				or selected_obstacles and obstacles.blocked_bounds(selected_obstacles,obstacles.entity_bounds(spec.inner_name,x,y,spec.direction))
				or can_place_entity and not can_place_entity(probe) then tint=blocked end
		end
		local old=job.previous_records and job.previous_records[i]
		local start=#entries+1
		if reusable and old and old.spec==spec and old.first==start and old.variant==variant and old.blocked==(tint==blocked) then
			local valid=true
			for j=start,old.last do if reusable[j][7] or not reusable[j][1].valid then valid=false;break end end
			if valid then
				for j=start,old.last do
					local entry=reusable[j];retain(entry);entries[j]=entry;objects[#objects+1]=entry[1]
				end
				job.records[i]=old
				if discount then
					spent=spent-.5+math.min(1,(old.last-start)*.125)
				end
				goto next_spec
			end
		end
		if not tile and entity_shape(spec.inner_name).type=="mining-drill" then spent=spent+4 end
		local layers=artwork(spec,tile,variant)
		local existing=discount and reusable and reusable[start]
		local unchanged=existing and #layers==1 and not layers.rectangle and not tile and
			not existing[7] and existing[4]==x and existing[5]==y and existing[6]==(tint==blocked and blocked_key or allowed_key)
			and existing[3]==previous_styles[layers[1].key] and existing[1].valid
		local target=tile and {x+0.5,y+0.5} or pos
		if layers.rectangle then
			objects[#objects+1]=rendering.draw_rectangle{surface=draft.surface,players={player},
				left_top={x,y},right_bottom={x+1,y+1},filled=true,draw_on_ground=true,color={0.2,0.5,0.2,0.5}}
		end
		if unchanged then
			retain(existing)
			styles[layers[1].key]=existing[3]
			entries[start]=existing;objects[#objects+1]=existing[1]
			spent=spent-.5
		else
			for _,style in ipairs(layers) do draw(style,target,tint) end
		end
		if fresh_limit and not reusable and #layers>1 then spent=spent+#layers-1 end
		if job.records and draft.output_basis and draft.output_basis.static_specs and draft.output_basis.static_specs[spec] and not layers.rectangle then
			job.records[i]={spec=spec,first=start,last=#entries,variant=variant,blocked=tint==blocked}
		end
		::next_spec::
	end
	job.reusable=reusable
	job.retained_prefix=prefix
	job.next_spec=last+1
	if last<#draft.specs then return end
	local labels={}
	for _,issue in ipairs(draft.issues or {}) do
		local x,y=position(issue.position)
		if issue.left_top then
			objects[#objects+1]=rendering.draw_rectangle{surface=draft.surface,players={player},
				left_top=issue.left_top,right_bottom=issue.right_bottom,filled=not issue.outline,width=issue.outline and 3 or nil,
				color={1,0.15,0.1,0.3},draw_on_ground=true}
		else
			objects[#objects+1]=rendering.draw_circle{surface=draft.surface,players={player},
				target={x,y},radius=0.7,color={1,0.15,0.1,1},width=3,filled=false,draw_on_ground=false}
		end
		local crowded=false
		for _,label in ipairs(labels) do if (label.x-x)^2+(label.y-y)^2<16 then crowded=true; break end end
		if issue.reason and not crowded and #labels<8 then
			objects[#objects+1]=rendering.draw_text{surface=draft.surface,players={player},text=issue.reason,
				target={x,y-1.5},color={1,0.25,0.15,1},alignment="center",scale=0.9,scale_with_zoom=true,
				render_layer="cursor",font="default-bold"}
			labels[#labels+1]={x=x,y=y}
		end
	end
	draft.sprite_renderings={surface=draft.surface,player_index=draft.player_index,entries=entries,styles=styles,records=job.records,
		area=job.area,revision=job.revision}
	return objects,retained,prefix
end

function renderer.render(draft,choices)
	local job=renderer.begin(draft,choices)
	local objects,retained
	repeat objects,retained=renderer.step(draft,job,math.huge) until objects
	return objects,retained
end

return renderer
