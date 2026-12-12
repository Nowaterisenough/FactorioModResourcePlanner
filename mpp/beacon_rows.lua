local util = require("mpp.mpp_util")
local obstacles = require("mpp.obstacles")
local rows = {}
local floor, ceil, min, max = math.floor, math.ceil, math.min, math.max

function rows.bounds(state,spec)
	local coords,rotation=state.coords,state.direction_choice
	local column,row=util.coord_revert[rotation](spec.grid_x-.5,spec.grid_y-.5,coords.tw,coords.th)
	local direction=util.bp_direction[rotation][spec.direction or defines.direction.north]
	return obstacles.entity_bounds(spec.name,coords.gx+column,coords.gy+row,direction)
end

function rows.position(state, spec)
	local left,top,right,bottom=rows.bounds(state,spec)
	return {x=(left+right)/2,y=(top+bottom)/2},{left_top={x=left,y=top},right_bottom={x=right,y=bottom}}
end

local function overlap(a,b)
	return a.left_top.x<b.right_bottom.x and b.left_top.x<a.right_bottom.x
		and a.left_top.y<b.right_bottom.y and b.left_top.y<a.right_bottom.y
end

function rows.specifications(state, attempt, selected)
	local proto = prototypes.entity[state.beacon_choice]
	local w,h,gap = proto.tile_width,proto.tile_height,state.beacon_pipe_gap
	local distance = proto.get_supply_area_distance(state.beacon_quality_choice or "normal")
	-- Index actual drills: sparse rows need no empty towers, and alternate phases
	-- only examine nearby consumers even on a large ore patch.
	local buckets,boxes = {},{}
	local cell_size = max(w,h,state.miner.size)+2*distance
	for i,miner in ipairs(attempt.miners) do
		local _,box=rows.position(state,{name=state.miner_choice,grid_x=miner.origin_x,grid_y=miner.origin_y})
		boxes[i]=box
		for x=floor(box.left_top.x/cell_size),floor(box.right_bottom.x/cell_size) do
			for y=floor(box.left_top.y/cell_size),floor(box.right_bottom.y/cell_size) do
				local key=x..","..y
				buckets[key]=buckets[key] or {};buckets[key][#buckets[key]+1]=i
			end
		end
	end
	local strips = {}
	for _,miner in ipairs(attempt.miners) do
		for _,x in ipairs{miner.x-w-gap,miner.x+state.miner.size+gap} do
			local strip = strips[x] or {x=x,y1=miner.y,y2=miner.y+state.miner.size}
			strip.y1,strip.y2 = min(strip.y1,miner.y),max(strip.y2,miner.y+state.miner.size)
			strips[x] = strip
		end
	end
	local ordered = {}
	for _,strip in pairs(strips) do ordered[#ordered+1] = strip end
	table.sort(ordered,function(a,b) return a.x<b.x end)
	local specs = {}
	local corridors={}
	if state._capacity_tight_big then
		for i=1,#attempt.lane_layout,2 do
			local start=attempt.lane_layout[i].y+state.miner.size
			local following=attempt.lane_layout[i+1]
			local gap=state._capacity_row_gaps and state._capacity_row_gaps[i] or 1
			corridors[#corridors+1]={start,following and following.y or start+gap}
		end
	end
	local function clear_corridor(y)
		for _,c in ipairs(corridors) do if y<c[2] and y+h>c[1] then return false end end
		return true
	end
	for _,strip in ipairs(ordered) do
		local y1 = attempt.sy+floor((strip.y1-attempt.sy)/h)*h
		local y2 = attempt.sy+ceil((strip.y2-attempt.sy)/h)*h
		local positions={}
		if state._capacity_tight_big then
			-- Pack each side of the belt corridor independently. Spread the
			-- remainder between towers so both ends of a drill block get coverage.
			local first,last=strip.y1-h+1,strip.y2+h-1
			local function segment(a,b)
				local count=floor((b-a)/h)
				for i=0,count-1 do
					positions[#positions+1]=a+(count==1 and floor((b-a-h)/2) or floor(i*(b-a-h)/(count-1)))
				end
			end
			for _,c in ipairs(corridors) do
				if c[1]>first then segment(first,min(last,c[1])) end
				first=max(first,c[2]);if first>=last then break end
			end
			if first<last then segment(first,last) end
		else for y=y1,y2-1,h do positions[#positions+1]=y end end
		local function phase(offset)
			local candidates,covered,effects,blocked = {},{},0,false
			for _,row in ipairs(positions) do
				local y=row+offset
				local spec={name=state.beacon_choice,quality=state.beacon_quality_choice,thing="beacon",
					grid_x=strip.x+(w-1)/2,grid_y=y+(h-1)/2,extent_w=w/2,extent_h=h/2,row_x=strip.x,row_y=y}
				local _,box=rows.position(state,spec)
				local area={left_top={x=box.left_top.x-distance,y=box.left_top.y-distance},
					right_bottom={x=box.right_bottom.x+distance,y=box.right_bottom.y+distance}}
				local affected,collision={},false
				for x=floor(area.left_top.x/cell_size),floor(area.right_bottom.x/cell_size) do
					for by=floor(area.left_top.y/cell_size),floor(area.right_bottom.y/cell_size) do
						for _,i in ipairs(buckets[x..","..by] or {}) do
							if overlap(area,boxes[i]) then affected[i]=true end
							if overlap(box,boxes[i]) then collision=true end
						end
					end
				end
				if next(affected) and not collision and clear_corridor(y) then
					if selected and obstacles.blocked_box(selected,box) then blocked=true
					else
						candidates[#candidates+1]=spec
						for i in pairs(affected) do covered[i]=true;effects=effects+1 end
					end
				end
			end
			local count=0;for _ in pairs(covered) do count=count+1 end
			return candidates,count,effects,blocked
		end
		local best,coverage,effects,blocked=phase(0)
		if blocked then
			for shift=1,h-1 do for _,offset in ipairs{-shift,shift} do
				local candidate,c,e=phase(offset)
				if c>coverage or c==coverage and e>effects then best,coverage,effects=candidate,c,e end
			end end
		end
		for _,spec in ipairs(best) do specs[#specs+1]=spec end
	end
	return specs
end

function rows.reserve(state)
	local selected
	if obstacles.active(state) then
		selected = obstacles.get(setmetatable({_belt_routing=true},{__index=state}))
	end
	state.builder_beacons = rows.specifications(state,state.best_attempt,selected)
	for _,spec in ipairs(state.builder_beacons) do
		for y=spec.row_y,spec.row_y+prototypes.entity[state.beacon_choice].tile_height-1 do
			for x=spec.row_x,spec.row_x+prototypes.entity[state.beacon_choice].tile_width-1 do
				state.grid:build_thing_simple(x,y,"beacon")
			end
		end
	end
	-- A narrow drill cannot reach ore underneath the centre of a full beacon strip.
	local reachable = {}
	local M = state.miner
	for _,miner in ipairs(state.best_attempt.miners) do
		for y=miner.y+M.extent_negative,miner.y+M.extent_positive do
			for x=miner.x+M.extent_negative,miner.x+M.extent_positive do reachable[x..","..y] = true end
		end
	end
	for _,tile in ipairs(state.resource_tiles or {}) do
		if not reachable[tile.x..","..tile.y] then
			local c = state.coords
			local p = util.revert_world(c.gx,c.gy,state.direction_choice,tile.x,tile.y,c.tw,c.th)
			state._preview_issues = state._preview_issues or {}
			state._preview_issues[#state._preview_issues+1] = {position={x=floor(p[1])+0.5,y=floor(p[2])+0.5},
				left_top={x=floor(p[1]),y=floor(p[2])},right_bottom={x=floor(p[1])+1,y=floor(p[2])+1},
				reason={"mpp.beacon_row_unreachable"}}
		end
	end
end

function rows.prune_poles(state)
	local poles = state.builder_power_poles
	if #poles==0 then return end
	local radius,reach = state.pole.supply_area_distance or state.pole.radius,state.pole.wire
	local size = max(1,reach)
	local nodes,buckets,counts,empty = {},{},{},{}
	local reach_squared=reach*reach
	for i,spec in ipairs(poles) do
		local left,top,right,bottom=rows.bounds(state,spec)
		local node = {x=(left+right)/2,y=(top+bottom)/2,neighbors={},consumers={},active=true}
		nodes[i] = node
		local column,row = floor(node.x/size),floor(node.y/size)
		for bx=column-1,column+1 do
			local cells=buckets[bx] or empty
			for by=row-1,row+1 do
				for _,index in ipairs(cells[by] or empty) do
					local other=nodes[index]
					local dx,dy=node.x-other.x,node.y-other.y
					if dx*dx+dy*dy<=reach_squared then
						node.neighbors[#node.neighbors+1]=index
						other.neighbors[#other.neighbors+1]=i
					end
				end
			end
		end
		local cells=buckets[column]
		if not cells then cells={};buckets[column]=cells end
		local bucket=cells[row]
		if not bucket then bucket={};cells[row]=bucket end
		bucket[#bucket+1]=i
	end
	for _,list in ipairs{state.builder_miners or {},state.builder_beacons or {}} do
		for _,spec in ipairs(list) do
			if prototypes.entity[spec.name].electric_energy_source_prototype then
				local left,top,right,bottom=rows.bounds(state,spec)
				local c = #counts+1;counts[c]=0
				local first_row,last_row=floor((top-radius)/size),floor((bottom+radius)/size)
				for column=floor((left-radius)/size),floor((right+radius)/size) do
					local cells=buckets[column] or empty
					for row=first_row,last_row do
						for _,index in ipairs(cells[row] or empty) do
							local node=nodes[index]
							if node.x+radius>left and node.x-radius<right
								and node.y+radius>top and node.y-radius<bottom then
								node.consumers[#node.consumers+1]=c;counts[c]=counts[c]+1
							end
						end
					end
				end
			end
		end
	end
	-- Delete sparse outer poles first, retaining every consumer and every necessary wire bridge.
	local order = {};for i=1,#nodes do order[i]=i end
	table.sort(order,function(a,b)
		local na,nb=nodes[a],nodes[b]
		if #na.consumers~=#nb.consumers then return #na.consumers<#nb.consumers end
		if #na.neighbors~=#nb.neighbors then return #na.neighbors<#nb.neighbors end
		return a<b
	end)
	local budget = max(65536,#nodes*64)
	-- Reuse dense scratch arrays across deletion probes. Consumer coverage only
	-- decreases, so a sole supplier can be permanently excluded from later probes.
	local wanted,seen,queue,probe={},{},{},0
	local function removable(i)
		local node=nodes[i]
		if node.required then return false end
		for _,c in ipairs(node.consumers) do if counts[c]<=1 then node.required=true;return false end end
		probe=probe+1
		local remaining,first=0
		for _,j in ipairs(node.neighbors) do if nodes[j].active then
			wanted[j]=probe;remaining=remaining+1;first=first or j
		end end
		if remaining<=1 then return true end
		local head,tail=1,1
		queue[1]=first;seen[first],seen[i]=probe,probe
		wanted[first]=nil;remaining=remaining-1
		while head<=tail do
			if budget<=0 then return false end
			budget=budget-1
			local current=nodes[queue[head]];head=head+1
			for _,j in ipairs(current.neighbors) do
				if nodes[j].active and seen[j]~=probe then
					seen[j]=probe;tail=tail+1;queue[tail]=j
					if wanted[j]==probe then
						wanted[j]=nil;remaining=remaining-1
						if remaining==0 then return true end
					end
				end
			end
		end
		return false
	end
	local changed=true
	while changed do
		changed=false
		for _,i in ipairs(order) do
			local node=nodes[i]
			if node.active and removable(i) then
				node.active=false;changed=true
				for _,c in ipairs(node.consumers) do counts[c]=counts[c]-1 end
			end
		end
	end
	local kept={}
	for i,spec in ipairs(poles) do
		if nodes[i].active then kept[#kept+1]=spec
		else state.grid:build_thing_simple(spec.grid_x,spec.grid_y,nil) end
	end
	state.builder_power_poles=kept
end

function rows.finish(state)
	local proto = prototypes.entity[state.beacon_choice]
	local distance = proto.get_supply_area_distance(state.beacon_quality_choice or "normal")
	local counts = {}
	local covered,lowest,highest,total = 0,math.huge,0,0
	local towers = {}
	for _,spec in ipairs(state.builder_beacons or {}) do
		if not spec.preview_blocked then
			local _,box = rows.position(state,spec)
			towers[#towers+1] = {left_top={x=box.left_top.x-distance,y=box.left_top.y-distance},
				right_bottom={x=box.right_bottom.x+distance,y=box.right_bottom.y+distance}}
			total = total+1
		end
	end
	for _,miner in ipairs(state.best_attempt.miners) do
		local _,box = rows.position(state,{name=state.miner_choice,grid_x=miner.origin_x,grid_y=miner.origin_y})
		local count = 0
		for _,area in ipairs(towers) do if overlap(area,box) then count=count+1 end end
		counts[miner] = count
		if count>0 then covered=covered+1 end
		lowest,highest = min(lowest,count),max(highest,count)
	end
	state._beacon_counts = counts
	state._beacons_prepared = true
	state.beacon_summary = {total,covered,#state.best_attempt.miners,lowest==math.huge and 0 or lowest,highest}
end

return rows
