local capacity = require("mpp.belt_capacity")
local common = require("layouts.common")
local outlets = {}
local N, S, W = defines.direction.north, defines.direction.south, defines.direction.west
local min, max = math.min, math.max

-- The three collection gaps occupy consecutive rows in each six-tile repeat.
-- Give each a pair of rows at the lip so even three separate one-sided exits fit.
local function bands(state)
	local result, band = {}, nil
	for _, belt in ipairs(state.belts) do
		if belt.has_drills then
			local base = belt.y - (belt.y - state.best_attempt.sy + 1) % 6
			if not band or (state._staggered_big_drills and band.base ~= base)
				or (not state._staggered_big_drills and belt.y - band[#band].y > 8) then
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

-- Stop after the last underground exit, clear of the drills, poles and lamps
-- in this outlet's own strip of the patch. All coordinates face west locally.
local function lip(state, group, top, bottom)
	local edge = math.huge
	for _, belt in ipairs(group) do edge = min(edge, belt.x_entry, belt.x1) end
	for y=top,bottom do
		local row = state.grid[y]
		if row then
			for x=state.best_attempt.sx-2,edge-1 do
				if row[x] and row[x].built_thing then edge = x; break end
			end
		end
	end
	return edge-2
end

local function feed(env, belt, x)
	local start = max(x+1, belt.x_start)
	env.place_interleaved_belt_west(start, belt.x2, belt.y)
	if x+1 < start then env.place_horizontal_belt(x+1, start-1, belt.y, W) end
end

local function shift(env, x, from, to)
	if from < to then env.place_vertical_belt(x, from, to-1, S)
	elseif from > to then env.place_vertical_belt(x, to+1, from, N) end
	env.create_belt(x, to, W)
end

local function splitter(state, env, name, x, y1, y2)
	local specs = env.builder_belts
	specs[#specs+1] = {name=name, quality=state.belt_quality_choice, thing="belt", direction=W,
		grid_x=x, grid_y=(y1+y2)/2, extent_w=.5, extent_h=1}
end

local function side_load_branches(env, x, y, side)
	local toward, away = side == 1 and N or S, side == 1 and S or N
	env.create_belt(x-1, y, toward)
	env.create_belt(x-1, y-side, W)
	env.create_belt(x-2, y-side, away)
	env.create_belt(x-1, y+side, W)
	env.create_belt(x-2, y+side, toward)
	env.create_belt(x-2, y, W)
	return x-3
end

local function merge(state, env, name, x, y, other_y, side, strategy)
	local adjacent = y+side
	if other_y ~= adjacent then
		shift(env, x, other_y, adjacent)
		env.create_belt(x, y, W)
		x = x-1
	end
	splitter(state, env, name, x, y, adjacent)
	if strategy == "side-load" then return side_load_branches(env, x, y, side) end
	-- Keep the unused port clear, including when the output router is run later.
	local reserved = state._outlet_reserved
	reserved[#reserved+1] = {name=state.belt_choice,grid_x=x-1,grid_y=adjacent,direction=W}
	state.grid:build_thing_simple(x-1, adjacent, "outlet-reserved")
	env.create_belt(x-1, y, W)
	return x-2
end

local function finish_output(env, belt, x, y)
	local source_y = belt.y
	belt.x_start, belt.y = min(belt.x_start,x), y
	env.place_horizontal_belt(belt.x_start, x, y, W)
	if source_y ~= y then
		belt.overlay_line = {{belt.x_start,y}, {x+1,y}, {x+1,source_y}, {belt.x2,source_y}}
	end
end

local function build_merged(state, env, name, group, x, side)
	local index = side == 1 and 1 or #group
	local target = group[index]
	local lane_capacity = common.get_belt_capacity_multiplier(state)
	local left, right = min(target.throughput1,lane_capacity), min(target.throughput2,lane_capacity)
	feed(env, target, x)
	for step, strategy in ipairs(group.junctions) do
		local source = group[index + step*side]
		feed(env, source, x)
		x = merge(state, env, name, x, target.y, source.y, side, strategy)
		source.is_output = false
		source.merge_direction = side == 1 and N or S
		left = left + min(source.throughput1,lane_capacity)
		right = right + min(source.throughput2,lane_capacity)
		if strategy == "side-load" then left, right = (left+right)/2, (left+right)/2 end
		left, right = min(left,lane_capacity), min(right,lane_capacity)
	end
	target.merged_throughput1, target.merged_throughput2 = group.throughput1, group.throughput2
	target.delivered_throughput1, target.delivered_throughput2 = left, right
	finish_output(env, target, x, target.y)
end

local function build_single(state, env, name, group, x, top, step_aside, balance)
	local belt = group[1]
	local y = belt.y
	feed(env, belt, x)
	if step_aside then
		shift(env, x, y, top)
		y, x = top, x-1
	end
	if balance then
		if state._staggered_big_drills then
			-- A south-facing drill loads the northern lane of a westbound belt.
			-- Keep half on that lane and side-load the other half onto the empty one.
			splitter(state, env, name, x, top, top+1)
			y = belt.throughput1 > 0 and top or top+1
			local branch = y == top and top+1 or top
			env.create_belt(x-1, branch, branch > y and N or S)
			env.create_belt(x-1, y, W)
			x = x-2
		else
			-- Shorter tunnels use the older motif with inline drill drops. Feed both
			-- sides explicitly so the junction also works for those drop orientations.
			splitter(state, env, name, x, y, y+1)
			x = side_load_branches(env, x, y, 1)
		end
		local rate = (belt.throughput1 + belt.throughput2)/2
		belt.merged_throughput1, belt.merged_throughput2 = rate, rate
		local lane_capacity = common.get_belt_capacity_multiplier(state)
		local delivered = (min(belt.throughput1,lane_capacity) + min(belt.throughput2,lane_capacity))/2
		belt.delivered_throughput1, belt.delivered_throughput2 = delivered, delivered
	end
	finish_output(env, belt, x, y)
end

function outlets.build(state, env, name)
	state._outlet_reserved = {}
	local limit = capacity.merge_limit(state)
	for _, band in ipairs(bands(state)) do
		local turn_x
		for _, group in ipairs(groups(state, band)) do
			local first, last = group[1], group[#group]
			local phase = state._staggered_big_drills and first.y-band.base
			local top = phase and phase > 0 and first.y or first.y-1
			if #group > 1 then
				local edge = lip(state, group, top, last.y+1)
				build_merged(state, env, name, group, edge, top < first.y and 1 or -1)
			else
				local total = first.throughput1 + first.throughput2
				local balance = capacity.merge_candidate(state, first) and total > 0 and total/2 <= limit+1e-8
					and min(first.throughput1, first.throughput2) == 0
				local step_aside = phase == 2 and turn_x ~= nil
				if balance or step_aside then
					local x = lip(state, group, top, first.y+1)
					-- The middle of three independent exits needs the last collector's row.
					-- Move that collector one tile aside before placing either splitter.
					if phase == 1 and band[#band].y == first.y+1 then
						turn_x = min(x, lip(state, {band[#band]}, first.y+1, first.y+3))
						x = turn_x-1
					elseif step_aside then
						x, top = turn_x, top+1
					end
					build_single(state, env, name, group, x, top, step_aside, balance)
				else
					env.make_interleaved_output_belt(first)
				end
			end
		end
	end
end

return outlets
