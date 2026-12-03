local common = require("layouts.common")
local beacon_rows = require("mpp.beacon_rows")
local staggered = {}
local N, S = defines.direction.north, defines.direction.south
local size, pitch = 5, 6

-- Three touching drill columns descend by one tile each. Their one-tile gaps
-- carry three parallel belts, which tunnel under the other two columns.
function staggered.attempt(layout, state, offset, rank_only)
	local sx, sy = offset[1], offset[2]
	local miner, coords = state.miner, state.coords
	local accept = layout:_get_miner_placement_heuristic(state)
	local margin = common.drill_scan_margin(state, size-1)
	local short_wire=state.pole_choice~="none" and state.pole.wire^2<5^2+8^2
	local result = {sx=sx, sy=sy, heuristics=common.init_heuristic_values(),
		bx=math.huge, by=math.huge, b2x=-math.huge, b2y=-math.huge, price=0}
	local count_only=rank_only and not state.debug_dump
	-- Counted probes use the same per-tick budget as capacity-row ranking.
	local probe_cost=count_only and 4 or miner.area
	if not count_only then result.miners,result.postponed,result.lane_layout={},{},{} end
	local H=result.heuristics
	local line,drills=0,0
	local first_row,first_column=false,false
	for y=sy,coords.th+margin,pitch do
		line=line+1
		if not count_only then result.lane_layout[line] = {y=y, row_index=line} end
		for x=sx,coords.tw+margin,size do
			local column = (x-sx)/size
			local top = y+column%3
			local tile = state.grid:get_tile(x,top)
			result.price = result.price+probe_cost
			if tile and not tile.forbidden and tile.neighbors_outer>0 then
				local placed=accept(tile)
				if placed then
					result.bx,result.by=math.min(result.bx,x-1),math.min(result.by,top-1)
					result.b2x,result.b2y=math.max(result.b2x,x+size-1),math.max(result.b2y,top+size-1)
					if count_only then
						drills=drills+1
						H.inner_neighbor_sum=H.inner_neighbor_sum+tile.neighbors_inner
						H.outer_neighbor_sum=H.outer_neighbor_sum+tile.neighbors_outer
						first_row=first_row or line==1
						first_column=first_column or column==0
					else common.add_heuristic_values(H,miner,tile) end
				end
				if not count_only then
					-- Short wires need a bridge in each neighbouring column.
					local group=short_wire and column or math.floor(column/3)
					local list=placed and result.miners or result.postponed
					list[#list+1]={x=x,y=top,origin_x=x+miner.x,origin_y=top+miner.y,tile=tile,
						line=line,column=column+1,direction=(line+group)%2==1 and S or N}
				end
			end
		end
	end
	if count_only then
		common.layout_density(result,H,coords,drills,line)
		H.penalty=(drills==0 and 1 or 0)+(first_row and 0 or 1)+(first_column and 0 or 1)
	else common.finalize_heuristic_values(result,H,coords) end
	return result
end

function staggered.collectors(state)
	local attempt=state.best_attempt
	local rows,belts={},{}
	local production=common.mining_production_calculator(state)
	for _,drill in ipairs(attempt.miners) do
		local drop=state.miner.output_rotated[drill.direction]
		local x,y=drill.x+drop.x,drill.y+drop.y
		local belt=rows[y]
		if not belt then
			belt={y=y,x_start=attempt.sx-2,x_entry=drill.x,x1=x,x2=x,x_end=drill.x+size-1,
				has_drills=true,is_output=true,lane1={},lane2={},throughput1=0,throughput2=0}
			rows[y]=belt; belts[#belts+1]=belt
		end
		belt.x_entry,belt.x1=math.min(belt.x_entry,drill.x),math.min(belt.x1,x)
		belt.x2,belt.x_end=math.max(belt.x2,x),math.max(belt.x_end,drill.x+size-1)
		local rate=production(drill)/state.belt.speed
		if drill.direction==S then
			belt.lane1[#belt.lane1+1]=drill;belt.throughput1=belt.throughput1+rate
		else
			belt.lane2[#belt.lane2+1]=drill;belt.throughput2=belt.throughput2+rate
		end
	end
	table.sort(belts,function(a,b) return a.y<b.y end)
	for i,belt in ipairs(belts) do
		belt.index=i
		belt.merged_throughput1,belt.merged_throughput2=belt.throughput1,belt.throughput2
	end
	return belts
end

function staggered.power(state)
	local grid,poles,lamps=state.grid,{},{}
	state.builder_power_poles,state.builder_lamps=poles,lamps
	if state.pole_choice=="none" then return end
	local function place(x,y,name,quality,thing,list)
		local tile=grid:get_tile(x,y)
		if not tile or tile.built_thing then return end
		grid:build_thing_simple(x,y,thing)
		list[#list+1]={name=name,quality=quality,thing=thing,grid_x=x,grid_y=y,no_light=true}
	end
	for _,drill in ipairs(state.best_attempt.miners) do
		-- Two back-to-back drills share this pocket, opposite their drop tiles.
		local y=drill.y+(drill.direction==S and -1 or size)
		place(drill.x+2,y,state.pole_choice,state.pole_quality_choice,"pole",poles)
	end
	beacon_rows.prune_poles(state)
	if state.lamp_choice then
		-- Freed pole pockets can take lamps without obstructing a drill drop.
		local radius=math.floor(state.pole.supply_area_distance or state.pole.radius)
		for _,candidate in ipairs(poles) do
			local x,y=candidate.grid_x,candidate.grid_y
			if grid:find_thing(x-radius,y-radius,"pole",2*radius) then
				place(x,y,"small-lamp",nil,"lamp",lamps)
			end
		end
	end
end

return staggered
