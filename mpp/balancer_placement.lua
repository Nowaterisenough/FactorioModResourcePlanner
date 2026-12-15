local util = require("mpp.mpp_util")
local obstacles = require("mpp.obstacles")
local floor, ceil, min = math.floor, math.ceil, math.min
local placement = {}

local function put(rows,x,y,value)
	local row=rows[y]
	if not row then row={};rows[y]=row end
	row[x]=value
end
local function get(rows,x,y) return rows[y] and rows[y][x] end

-- Record the mine footprint once. Routing attempts add their own station and
-- belt reservations on top of this read-only grid.
function placement.index_mine(state,job)
	local c,rotation=state.coords,state.direction_choice
	local origin=util.revert_world(c.gx,c.gy,rotation,0,0,c.tw,c.th)
	local convert=util.coord_convert[rotation]
	local mask=job.mask
	local ox,oy=floor(origin[1]),floor(origin[2])
	local to_world=util.reverter_delegate(c,rotation)
	local function mark(x1,y1,x2,y2)
		-- Axis-aligned boxes remain rectangles under the four grid rotations.
		local left,top=floor(x1+.001),floor(y1+.001)
		local right,bottom=ceil(x2-.001)-1,ceil(y2-.001)-1
		if left>right or top>bottom then return end
		local ax,ay=convert(left-ox,top-oy,0,0)
		local bx,by=convert(right-ox,bottom-oy,0,0)
		if ax>bx then ax,bx=bx,ax end
		if ay>by then ay,by=by,ay end
		mask.x1,mask.x2=min(mask.x1,ax),math.max(mask.x2,bx)
		mask.y1,mask.y2=min(mask.y1,ay),math.max(mask.y2,by)
		for y=ay,by do
			local row=mask.rows[y]
			if not row then row={};mask.rows[y]=row end
			for x=ax,bx do row[x]=true end
		end
	end
	local planned,ghosts=state.planned or {},state._collected_ghosts or {}
	local last=min(job.index+191,#planned+#ghosts)
	for i=job.index,last do
		if i<=#planned then
			local p=planned[i]
			if prototypes.entity[p.name] then
				local x,y=to_world(p.grid_x,p.grid_y)
				mark(obstacles.entity_bounds(p.name,x,y,util.bp_direction[rotation][p.direction or 0]))
			end
		else
			local ghost=ghosts[i-#planned]
			if ghost.valid then
				if ghost.unit_number then job.ignored[ghost.unit_number]=true end
				if ghost.type=="entity-ghost" then
					local b=ghost.bounding_box
					mark(b.left_top.x,b.left_top.y,b.right_bottom.x,b.right_bottom.y)
				end
			end
		end
	end
	job.index=last+1
	return last==#planned+#ghosts
end

-- Both mine-mouth joins and the moving stage use the same mine-local occupancy grid.
local function placement_grid(connection,moving,progress)
	local c,rotation=connection.coords,connection.direction_choice
	local origin=util.revert_world(c.gx,c.gy,rotation,0,0,c.tw,c.th)
	local convert=util.coord_convert[rotation]
	local fixed,stage,cells,parts={},{},{},{}
	if progress then
		if progress.fixed then fixed,stage,cells,parts=progress.fixed,progress.stage,progress.cells,progress.parts
		else progress.fixed,progress.stage,progress.cells,progress.parts=fixed,stage,cells,parts end
	end
	local function mark(box,mask)
		for wx=floor(box.left_top.x+.001),ceil(box.right_bottom.x-.001)-1 do
			for wy=floor(box.left_top.y+.001),ceil(box.right_bottom.y-.001)-1 do
				local x,y=convert(wx-floor(origin[1]),wy-floor(origin[2]),0,0)
				if mask==stage and not get(stage,x,y) then cells[#cells+1]={x=x,y=y} end
				put(mask,x,y,true)
			end
		end
	end
	local function world(x,y)
		local p=util.revert_world(c.gx,c.gy,rotation,x,y,c.tw,c.th)
		return {x=p[1],y=p[2]}
	end
	local planned=connection.planned or {}
	local first=progress and progress.index or 1
	local last=progress and min(#planned,first+191) or #planned
	for i=first,last do
		local p=planned[i]
		if prototypes.entity[p.name] then
			local facing=util.bp_direction[rotation][p.direction or defines.direction.north]
			mark(obstacles.entity_box(p.name,world(p.grid_x,p.grid_y),facing),moving and moving[p] and stage or fixed)
			if moving and moving[p] then parts[#parts+1]={spec=p,facing=facing} end
		end
	end
	if progress then progress.index=last+1;if last<#planned then return end end
	for _,ghost in pairs(not connection._mine_mask and connection._collected_ghosts or {}) do
		if ghost.valid and ghost.type=="entity-ghost" then mark(ghost.bounding_box,fixed) end
	end
	local function occupied(x,y)
		local tile=connection.grid and connection.grid:get_tile(x,y) or connection._mine_tiles and get(connection._mine_tiles,x,y)
		return get(fixed,x,y) or connection._mine_mask and get(connection._mine_mask.rows,x,y) or tile and tile.built_thing
	end
	return occupied,world,fixed,stage,cells,parts
end

-- Collector coordinates always flow west in the mine-local frame. Reduce the
-- bundle at its mouths, before routing the remaining channels to the corner.
function placement.fold_outlets(state,width,splitter)
	local spec=state.belt_specification
	local occupied,world,fixed=placement_grid(state)
	local built,planned={},{}
	for _,p in ipairs(state.planned or {}) do planned[#planned+1]=p end
	local west,north=defines.direction.west,defines.direction.north
	local function piece(x,y,dir,name)
		return {name=name or state.belt_choice,quality=state.belt_quality_choice,thing="belt",grid_x=x,grid_y=y,direction=dir}
	end
	local function join(a,b)
		local adjacent=b.y==a.y+1
		local mouth=min(a.x_start,b.x_start)-1
		-- Try the lip first, then a short straight lead if the turn is obstructed.
		for turn=mouth,mouth-8,-1 do
			local x=adjacent and turn or turn-1
			local parts={piece(x,a.y+.5,west,splitter)}
			for i=x+1,a.x_start-1 do parts[#parts+1]=piece(i,a.y,west) end
			for i=turn+1,b.x_start-1 do parts[#parts+1]=piece(i,b.y,west) end
			if not adjacent then
				for y=b.y,a.y+2,-1 do parts[#parts+1]=piece(turn,y,north) end
				parts[#parts+1]=piece(turn,a.y+1,west)
			end
			local clear=true
			for _,p in ipairs(parts) do
				for y=floor(p.grid_y),ceil(p.grid_y) do
					local mark=occupied(p.grid_x,y)
					local at_mouth=(y==a.y and p.grid_x==a.x_start-1) or (y==b.y and p.grid_x==b.x_start-1)
					if mark and not (mark=="outlet" and at_mouth) then clear=false;break end
				end
				if not clear or not obstacles.can_place(state,p.name,world(p.grid_x,p.grid_y),util.bp_direction[state.direction_choice][p.direction]) then clear=false;break end
			end
			if clear and not occupied(x-1,a.y) and not occupied(x-1,a.y+1) then
				for _,p in ipairs(parts) do
					built[#built+1]=p;planned[#planned+1]=p
					for y=floor(p.grid_y),ceil(p.grid_y) do put(fixed,p.grid_x,y,true) end
				end
				-- Keep the unused splitter outlet closed, including during reroutes.
				planned[#planned+1]=piece(x-1,a.y+1,west)
				put(fixed,x-1,a.y+1,true)
				return {x_start=x,y=a.y,is_output=true,local_outlet=true}
			end
		end
	end
	while spec.count>width do
		local count=math.max(width,ceil(spec.count/2))
		local reduced={count=count}
		local index=1
		for i=1,count do
			if i<=spec.count-count then
				reduced[i]=join(spec[index],spec[index+1])
				if not reduced[i] then
					return nil,world(min(spec[index].x_start,spec[index+1].x_start)-1,spec[index].y)
				end
				index=index+2
			else
				reduced[i]=spec[index];index=index+1
			end
		end
		spec=reduced
	end
	local connection={}
	for k,v in pairs(state) do connection[k]=v end
	connection.planned,connection.belt_specification=planned,spec
	return connection,built
end

-- Move only the balancing stage. Keep the last corner on every incoming
-- lane, and extend the stage's straight outputs to their original ports.
function placement.at_turn(connection,routes,moving,outputs,progress)
	local dir=connection.belt_direction
	local d=util.direction_coord[dir]
	local inputs=connection.belt_input_targets
	local belts,starts,trim={},{},{}
	if progress then
		belts=progress.belts or {};progress.belts=belts
		starts=progress.starts or {};progress.starts=starts
		trim=progress.trim or {};progress.trim=trim
	end
	local first=progress and progress.route_index or 1
	local last=progress and min(first+767,#routes) or #routes
	for i=first,last do local p=routes[i];put(belts,p.grid_x,p.grid_y,p) end
	if progress then progress.route_index=last+1;if last<#routes then return end end
	local distance=progress and progress.distance or math.huge
	if not progress or not progress.distance then
		for _,b in ipairs(connection.belt_specification) do put(starts,b.x_start-1,b.y,true) end
		for _,port in ipairs(inputs) do
			local x,y=port.x,port.y
			local length=0
			local p=get(belts,x,y)
			while p and p.direction==dir and not get(starts,x,y) do
				local previous=get(belts,x-d.x,y-d.y)
				if not previous or previous.direction~=dir then break end
				length=length+1;trim[p]=length
				x,y,p=x-d.x,y-d.y,previous
			end
			distance=min(distance,length)
			if distance==0 then return routes end
		end
		if distance==math.huge then return routes end

		if progress then progress.distance=distance end
	end
	local occupied,world,_,stage,cells,parts=placement_grid(connection,moving,progress)
	if not occupied then return end
	local rotation=connection.direction_choice
	local facing=util.bp_direction[rotation][dir]
	local needed_trim=progress and progress.needed_trim or {}
	local start=progress and progress.output_index or 1
	if distance==0 then return routes end
	local batch=math.max(4,min(32,floor(256/distance)))
	local last_output=progress and min(start+batch-1,#outputs) or #outputs
	for i=start,last_output do
		local p=outputs[i]
		for step=1,distance do
			local x,y=p.x-d.x*(step-1),p.y-d.y*(step-1)
			-- Check the new belt against both banks: fixed objects in world
			-- coordinates, and return loops relative to the translated stage.
			local belt=get(belts,x,y)
			if occupied(x,y) or (belt and not trim[belt]) or get(stage,p.x+d.x*step,p.y+d.y*step)
				or not obstacles.can_place(connection,connection.belt_choice,world(x,y),facing) then
				distance=step-1;break
			end
			if belt then needed_trim[step]=math.max(needed_trim[step] or 0,trim[belt]) end
		end
	end
	if progress then
		progress.needed_trim,progress.output_index,progress.distance=needed_trim,last_output+1,distance
		if last_output<#outputs then return end
	end
	for step=1,distance do needed_trim[step]=math.max(needed_trim[step] or 0,needed_trim[step-1] or 0) end
	local function fits(offset)
		if needed_trim[offset]>offset then return false end
		for _,p in ipairs(cells) do
			local x,y=p.x-d.x*offset,p.y-d.y*offset
			local belt=get(belts,x,y)
			if occupied(x,y) or belt and (trim[belt] or math.huge)>offset then return false end
		end
		for _,part in ipairs(parts) do
			local p=part.spec
			if not obstacles.can_place(connection,p.name,world(p.grid_x-d.x*offset,p.grid_y-d.y*offset),part.facing) then return false end
		end
		return true
	end
	while distance>0 and not fits(distance) do
		distance=distance-1
		if progress then progress.distance=distance;return end
	end
	if distance==0 then return routes end
	for _,part in ipairs(parts) do
		local p=part.spec
		p.grid_x,p.grid_y=p.grid_x-d.x*distance,p.grid_y-d.y*distance
		p.preview_blocked=nil
	end
	local kept={}
	for _,p in ipairs(routes) do if (trim[p] or math.huge)>distance then kept[#kept+1]=p end end
	for _,p in ipairs(outputs) do for step=0,distance-1 do
		kept[#kept+1]={name=connection.belt_choice,quality=connection.belt_quality_choice,thing="belt",
			grid_x=p.x-d.x*step,grid_y=p.y-d.y*step,direction=dir}
	end end
	return kept,distance
end
return placement
