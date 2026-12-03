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
	for _,p in ipairs(connection.planned) do
		if prototypes.entity[p.name] then
			local facing=util.bp_direction[rotation][p.direction or defines.direction.north]
			mark(obstacles.entity_box(p.name,world(p.grid_x,p.grid_y),facing),moving[p] and stage or fixed)
			if moving[p] then parts[#parts+1]={spec=p,facing=facing} end
		end
	end
	for _,ghost in pairs(connection._collected_ghosts or {}) do
		if ghost.valid and ghost.type=="entity-ghost" then mark(ghost.bounding_box,fixed) end
	end
	local function occupied(x,y)
		local tile=connection.grid and connection.grid:get_tile(x,y)
		return get(fixed,x,y) or tile and tile.built_thing
	end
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
