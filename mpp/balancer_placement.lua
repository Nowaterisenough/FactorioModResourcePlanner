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

-- Both mine-mouth joins and the moving stage use the same mine-local occupancy grid.
local function placement_grid(connection,moving)
	local c,rotation=connection.coords,connection.direction_choice
	local origin=util.revert_world(c.gx,c.gy,rotation,0,0,c.tw,c.th)
	local convert=util.coord_convert[rotation]
	local fixed,stage,cells,parts={},{},{},{}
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
	for _,p in ipairs(connection.planned or {}) do
		if prototypes.entity[p.name] then
			local facing=util.bp_direction[rotation][p.direction or defines.direction.north]
			mark(obstacles.entity_box(p.name,world(p.grid_x,p.grid_y),facing),moving and moving[p] and stage or fixed)
			if moving and moving[p] then parts[#parts+1]={spec=p,facing=facing} end
		end
	end
	for _,ghost in pairs(connection._collected_ghosts or {}) do
		if ghost.valid and ghost.type=="entity-ghost" then mark(ghost.bounding_box,fixed) end
	end
	local function occupied(x,y)
		local tile=connection.grid and connection.grid:get_tile(x,y)
		return get(fixed,x,y) or tile and tile.built_thing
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
function placement.at_turn(connection,routes,moving,outputs)
	local dir=connection.belt_direction
	local d=util.direction_coord[dir]
	local inputs=connection.belt_input_targets
	local belts,starts,trim={},{},{}
	for _,p in ipairs(routes) do put(belts,p.grid_x,p.grid_y,p) end
	for _,b in ipairs(connection.belt_specification) do put(starts,b.x_start-1,b.y,true) end
	local distance=math.huge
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

	local occupied,world,_,stage,cells,parts=placement_grid(connection,moving)
	local rotation=connection.direction_choice
	local facing=util.bp_direction[rotation][dir]
	local needed_trim={}
	for _,p in ipairs(outputs) do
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
	while distance>0 and not fits(distance) do distance=distance-1 end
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
