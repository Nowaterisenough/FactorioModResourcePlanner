local capacity = require("mpp.belt_capacity")
local common = require("layouts.common")
local util = require("mpp.mpp_util")
local outlets = {}
local N, S, W = defines.direction.north, defines.direction.south, defines.direction.west
local min, max = math.min, math.max

-- The three collection gaps occupy consecutive rows in each six-tile repeat.
-- Give each a pair of rows at the lip so even three separate one-sided exits fit.
local function bands(state)
	local result, band = {}, nil
	for _, belt in ipairs(state.belts) do
		if belt.is_output then
			local base = state._staggered_big_drills and belt.y - (belt.y - state.best_attempt.sy + 1) % 6
			if not band or band.base ~= base then
				band = {base=base}
				result[#result+1] = band
			end
			band[#band+1] = belt
		end
	end
	return result
end

-- Straight 2-to-1 splitters preserve each lane. Only single-sided feeds may
-- use the two side-loading branches when a straight join cannot use both lanes.
local function merge_strategy(group, belt, limit)
	local left = group.throughput1 + belt.throughput1
	local right = group.throughput2 + belt.throughput2
	if min(left, right) > 0 and max(left, right) <= limit + 1e-8 then
		return "straight", left, right
	end
	local half = (left + right)/2
	if half <= limit + 1e-8 and min(group.throughput1, group.throughput2, belt.throughput1, belt.throughput2) == 0 then
		return "side-load", half, half
	end
end

local function groups(state, band)
	local result, group = {}, nil
	local limit = capacity.merge_limit(state)
	for _, belt in ipairs(band) do
		local strategy, left, right
		if group and (state._staggered_big_drills or #group < 2)
			and (capacity.merge_candidate(state, group) or capacity.merge_candidate(state, belt)) then
			strategy, left, right = merge_strategy(group, belt, limit)
		end
		if strategy then
			group[#group+1] = belt
			group.junctions[#group.junctions+1] = strategy
			group.throughput1, group.throughput2 = left, right
		else
			group = {belt, junctions={}, throughput1=belt.throughput1, throughput2=belt.throughput2}
			result[#result+1] = group
		end
	end
	return result
end

-- The last receiving tile and the mouth of the last tunnel must stay on the
-- incoming belt. Coordinates increase towards the drills (flow is west).
local function first_obstacle(state, y, start, finish)
	local row = state.grid[y]
	if row then
		for x=start,finish do
			if row[x] and row[x].built_thing then return x end
		end
	end
end

local function collector_mouth(state, belt)
	if belt.collector_mouth then return belt.collector_mouth end
	local obstacle = first_obstacle(state, belt.y, belt.x_start, belt.x1)
	return obstacle and obstacle-1 or belt.x1
end

local function collector_run(env, belt, x1, x2)
	if x1 > x2 then return end
	local start = max(x1, belt.x_start)
	if start <= x2 then env.place_interleaved_belt_west(start, x2, belt.y) end
	if x1 < start then env.place_horizontal_belt(x1, min(start-1,x2), belt.y, W) end
end

local function feed(env, belt, x)
	if belt.collector_mouth then
		if x+1 < belt.collector_mouth then env.place_horizontal_belt(x+1,belt.collector_mouth-1,belt.y,W) end
	else collector_run(env, belt, x+1, belt.x2) end
end

-- Junctions use relative x and absolute collector rows. Test the same tiles
-- that will be built, so a drill alongside a straight splitter costs no space.
local function add(shape, x, y, direction)
	shape[#shape+1] = {x=x, y=y, direction=direction or W}
end

local function shift(shape, x, from, to)
	local step = from < to and 1 or -1
	for y=from,to-step,step do add(shape, x, y, step == 1 and S or N) end
	add(shape, x, to)
end

local function side_load_branches(shape, x, y, side)
	local toward, away = side == 1 and N or S, side == 1 and S or N
	add(shape, x-1, y, toward)
	add(shape, x-1, y-side)
	add(shape, x-2, y-side, away)
	add(shape, x-1, y+side)
	add(shape, x-2, y+side, toward)
	add(shape, x-2, y)
	return x-3
end

local function merge_shape(y, other_y, side, strategy)
	local shape, x, adjacent = {}, 0, y+side
	if other_y ~= adjacent then
		shift(shape, x, other_y, adjacent)
		add(shape, x, y)
		x = x-1
	end
	add(shape, x, (y+adjacent)/2)
	if strategy == "side-load" then return shape, side_load_branches(shape, x, y, side) end
	shape[#shape+1] = {x=x-1,y=adjacent,reserved=true}
	add(shape, x-1, y)
	return shape, x-2
end

local function fits(state, shape, x)
	for _, tile in ipairs(shape) do
		for y=math.floor(tile.y),math.ceil(tile.y) do
			local cell = state.grid:get_tile(x+tile.x, y)
			if cell and cell.built_thing then return false end
		end
	end
	return true
end

local function place_shape(state, env, name, shape, x)
	for _, tile in ipairs(shape) do
		local bx, y = x+tile.x, tile.y
		if tile.reserved then
			local reserved = state._outlet_reserved
			reserved[#reserved+1] = {name=state.belt_choice,grid_x=bx,grid_y=y,direction=W}
			state.grid:build_thing_simple(bx, y, "outlet-reserved")
		elseif y % 1 ~= 0 then
			local specs = env.builder_belts
			specs[#specs+1] = {name=name, quality=state.belt_quality_choice, thing="belt", direction=W,
				grid_x=bx, grid_y=y, extent_w=.5, extent_h=1}
		else
			env.create_belt(bx, y, tile.direction)
		end
	end
end

-- Expose the last westbound tile of the junction. The output router can
-- turn on the very next tile, even when the next drill row protrudes further.
local function finish_output(belt, x, y)
	local source_y = belt.y
	belt.x_start, belt.y = x, y
	belt.local_outlet = true
	if source_y ~= y then
		belt.overlay_line = {{x,y}, {x,source_y}, {belt.x2,source_y}}
	end
end

-- A terminating feed can join before a drill further downstream on its row.
-- Leave room for its last input belt, the splitter and its unused output.
local function nearest_join(state, belt, middle, limit_x)
	local x = min(limit_x, belt.x1-1)
	while first_obstacle(state,belt.y,x-1,x+1) or first_obstacle(state,middle.y,x-1,x+1) do x=x-1 end
	return x
end

-- Join the outer rows through the middle row. The second splitter can take
-- the first one's output directly, with each unused port kept clear.
local function staggered_positions(state, first, middle, last, prefer)
	local limit = capacity.merge_limit(state)
	if not (capacity.merge_candidate(state, first) or capacity.merge_candidate(state, middle)) then return end
	-- The first splitter may carry one loaded lane: the last collector
	-- supplies the other lane before the combined belt leaves the mine.
	local left,right = first.throughput1+middle.throughput1,first.throughput2+middle.throughput2
	if max(left,right) > limit+1e-8 then return end
	if not (capacity.merge_candidate(state,{throughput1=left,throughput2=right}) or capacity.merge_candidate(state,last)) then return end
	local a = nearest_join(state, first, middle, middle.x1-1)
	local b = nearest_join(state, last, middle, a-1)
	local mid_exit = min(b-1,collector_mouth(state,middle))
	local last_exit = min(b-1,collector_mouth(state,last))
	local use_last = last_exit > mid_exit or (last_exit == mid_exit and prefer == last)
	return {first=first,last=last,first_x=a,final_x=b,target=use_last and last or middle,exit=max(mid_exit,last_exit)}
end

local function prefer_join(a,b,preferred_row)
	if not a then return b end
	if not b then return a end
	-- First pull the outlet in, then each splitter. Keep the original
	-- output row when both mirror images occupy the same space.
	for _,key in ipairs{"exit","final_x","first_x"} do
		if a[key] ~= b[key] then return a[key] > b[key] and a or b end
	end
	return b.target == preferred_row and b or a
end

local function direct_splitter_outlet(state)
	-- A standalone mine marks its active port with a belt. With a selected
	-- destination, the router can use that tile for the first corner.
	state._direct_splitter_outlets=state.belt_planner_choice==true and state.belt_target~=nil
	return state._direct_splitter_outlets
end

local function build_staggered_merge(state, env, name, group, side)
	if #group ~= 3 or group[3].y-group[1].y ~= 2
		or group.junctions[1] ~= "straight" or group.junctions[2] ~= "straight" then return false end
	local middle = group[2]
	local prefer = group[side == 1 and 1 or 3]
	local top = staggered_positions(state,group[1],middle,group[3],prefer)
	local bottom = staggered_positions(state,group[3],middle,group[1],prefer)
	local best = prefer_join(top,bottom,prefer)
	if not best then return false end
	local a,b,first,last = best.first_x,best.final_x,best.first,best.last
	local target = best.target
	local unused = target == middle and last or middle
	feed(env, first, a)
	feed(env, middle, a)
	feed(env, last, b)
	place_shape(state, env, name, {{x=0,y=(first.y+middle.y)/2}, {x=-1,y=first.y,reserved=true}}, a)
	collector_run(env, middle, b+1, a-1)
	place_shape(state, env, name, {{x=0,y=(last.y+middle.y)/2}, {x=-1,y=unused.y,reserved=true}}, b)
	local exit=best.exit
	if exit==b-1 and direct_splitter_outlet(state) then exit=b end
	collector_run(env, target, exit, b-1)
	local rate = common.get_belt_capacity_multiplier(state)
	local left,right=0,0
	for _,belt in ipairs(group) do
		left,right=left+min(rate,belt.throughput1),right+min(rate,belt.throughput2)
		if belt~=target then
			belt.is_output=false
			belt.merge_direction=belt.y<target.y and S or N
		end
	end
	target.merged_throughput1,target.merged_throughput2=group.throughput1,group.throughput2
	target.delivered_throughput1,target.delivered_throughput2=min(rate,left),min(rate,right)
	finish_output(target,exit,target.y)
	return true
end

local function build_merged(state, env, name, group, side)
	if build_staggered_merge(state, env, name, group, side) then return end
	local index = side == 1 and 1 or #group
	local target = group[index]
	local lane_capacity = common.get_belt_capacity_multiplier(state)
	local left, right = min(target.throughput1,lane_capacity), min(target.throughput2,lane_capacity)
	local next_x = collector_mouth(state, target)-1
	for step, strategy in ipairs(group.junctions) do
		local source = group[index + step*side]
		local shape, exit = merge_shape(target.y, source.y, side, strategy)
		local x = min(next_x, collector_mouth(state, source)-1)
		while not fits(state, shape, x) do x=x-1 end
		if step == 1 then feed(env, target, x)
		elseif next_x > x then env.place_horizontal_belt(x+1, next_x, target.y, W) end
		feed(env, source, x)
		if step==#group.junctions and strategy=="straight" and direct_splitter_outlet(state) then
			table.remove(shape) -- The external route supplies the belt at the active port.
			exit=exit+1
		end
		place_shape(state, env, name, shape, x)
		next_x = x+exit
		source.is_output = false
		source.merge_direction = side == 1 and N or S
		left = left + min(source.throughput1,lane_capacity)
		right = right + min(source.throughput2,lane_capacity)
		if strategy == "side-load" then left, right = (left+right)/2, (left+right)/2 end
		left, right = min(left,lane_capacity), min(right,lane_capacity)
	end
	target.merged_throughput1, target.merged_throughput2 = group.throughput1, group.throughput2
	target.delivered_throughput1, target.delivered_throughput2 = left, right
	finish_output(target, next_x+1, target.y)
end

local function balance_single(state, belt, limit)
	local total = belt.throughput1 + belt.throughput2
	return capacity.merge_candidate(state, belt) and total > 0 and total/2 <= limit+1e-8
		and min(belt.throughput1, belt.throughput2) == 0
end

local function single_shape(state, belt, top, step_aside, balance)
	local shape, x, y = {}, 0, belt.y
	if step_aside then
		shift(shape, x, y, top)
		y, x = top, x-1
	end
	if balance then
		if state._staggered_big_drills or belt.collector_mouth then
			add(shape, x, top+.5)
			y = belt.throughput1 > 0 and top or top+1
			local branch = y == top and top+1 or top
			add(shape, x-1, branch, branch > y and N or S)
			add(shape, x-1, y)
			x = x-2
		else
			add(shape, x, y+.5)
			x = side_load_branches(shape, x, y, 1)
		end
	end
	return shape, x, y
end

local function single_position(state, belt, shape, exit, y, nearest)
	local x = min(collector_mouth(state, belt)-1, nearest or math.huge)
	if y ~= belt.y then
		-- The shifted outlet needs a clear run from the junction to x_start.
		local obstacle = first_obstacle(state, y, belt.x_start, x+exit)
		if obstacle then x = obstacle-1-exit end
	end
	while not fits(state, shape, x) do x=x-1 end
	return x
end

local function build_single(state, env, name, belt, top, step_aside, balance, nearest)
	local shape, exit, y = single_shape(state, belt, top, step_aside, balance)
	local x = single_position(state, belt, shape, exit, y, nearest)
	feed(env, belt, x)
	place_shape(state, env, name, shape, x)
	if balance then
		local rate = (belt.throughput1 + belt.throughput2)/2
		belt.merged_throughput1, belt.merged_throughput2 = rate, rate
		local lane_capacity = common.get_belt_capacity_multiplier(state)
		local delivered = (min(belt.throughput1,lane_capacity) + min(belt.throughput2,lane_capacity))/2
		belt.delivered_throughput1, belt.delivered_throughput2 = delivered, delivered
	end
	finish_output(belt, x+exit+1, y)
	return x
end

local function unmerged(state, env, belt)
	belt.local_outlet = true
	belt.x_start = collector_mouth(state, belt)
	if not belt.collector_mouth then env.make_interleaved_output_belt(belt) end
end

local function build(state, env, name)
	if not name then
		for _, belt in ipairs(state.belts) do
			if belt.is_output then unmerged(state, env, belt) end
		end
		return
	end
	state._outlet_reserved = {}
	local limit = capacity.merge_limit(state)
	for _, band in ipairs(bands(state)) do
		local turn_x
		-- Build the last collector's turn first if the middle splitter needs
		-- its row. The middle junction can then stop immediately after the turn.
		local partition = groups(state, band)
		for i=#partition,1,-1 do
			local group = partition[i]
			local first = group[1]
			local phase = state._staggered_big_drills and first.y-band.base
			local top = phase and phase > 0 and first.y or first.y-1
			if #group > 1 then
				build_merged(state, env, name, group, top < first.y and 1 or -1)
			else
				local previous = partition[i-1]
				local step_aside = phase == 2 and previous and #previous == 1 and previous[1].y == first.y-1
					and balance_single(state, previous[1], limit)
				local balance = balance_single(state, first, limit)
				if not phase and previous and previous[#previous].y == first.y-1 then top=first.y end
				if step_aside then
					turn_x = build_single(state, env, name, first, top+1, true, balance)
				elseif balance then
					build_single(state, env, name, first, top, false, true, phase == 1 and turn_x and turn_x-1 or nil)
				else
					unmerged(state, env, first)
				end
			end
		end
	end
end

local function finish(state,env)
	local name=state.belt_merge_choice and capacity.ratios(state)>0 and util.splitter_for(state.belt_choice)
	build(state,env,name)
	state.builder_belts=env.builder_belts
	common.commit_built_tiles_to_grid(state.grid,env.builder_belts,"belt")
	-- Joiner poles and lamps are placed later. Keep the first tile free for
	-- the external connection even when the player chooses its target later.
	for _,belt in ipairs(state.belts) do if belt.is_output then
		local tile=state.grid:get_tile(belt.x_start-1,belt.y)
		if tile and not tile.built_thing then tile.built_thing="outlet" end
	end end
end

-- Preserve the receiving lines (including sparse drill feeders and inline
-- tunnels) and give the junction builder only the exposed end of each line.
function outlets.prepare(state, mode)
	local env,built = common.create_belt_building_environment(state,true)
	if mode ~= "interleaved" then
		for _,belt in ipairs(state.belts) do if belt.is_output then
			belt.x_start = collector_mouth(state,belt)
			belt.collector_mouth = belt.x_start
			if mode == "sparse" then env.make_sparse_output_belt(belt)
			else env.make_output_belt(belt) end
		end end
		common.commit_built_tiles_to_grid(state.grid,built,"belt")
	end
	finish(state,env)
end

-- A split row already has native turns, side-loading junctions and paired
-- tunnels. Trim only its unused westbound tail, stopping at any incoming
-- branch or required tunnel. Other lanes can pass beneath these collectors.
function outlets.finish_capacity(state)
	if state.preview_error or not state.builder_belts then return end
	local rows,removed={},{}
	for _,e in ipairs(state.builder_belts) do
		local row=rows[e.grid_y] or {};rows[e.grid_y]=row;row[e.grid_x]=e
	end
	for _,belt in ipairs(state.belts) do if belt.is_output then
		local y=belt.y
		local limit=belt.capacity_weave and belt.x1-1 or belt.x1
		if not belt.capacity_pair and y~=belt.source_y then limit=min(limit,belt.turn_x) end
		local x=belt.x_start
		local row=rows[y]
		while x<limit do
			local e=row and row[x]
			local above=rows[y-1] and rows[y-1][x]
			local below=rows[y+1] and rows[y+1][x]
			if not e or e.direction~=W or e.type or (above and above.direction==S) or (below and below.direction==N) then break end
			removed[e]=true
			state.grid:build_thing_simple(x,y,nil)
			x=x+1
		end
		belt.x_start,belt.collector_mouth=x,x
	end end
	local env,built=common.create_belt_building_environment(state,true)
	for _,e in ipairs(state.builder_belts) do if not removed[e] then built[#built+1]=e end end
	finish(state,env)
end

return outlets
