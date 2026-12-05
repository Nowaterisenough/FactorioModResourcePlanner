local simple = require("layouts.simple")
local util = require("mpp.mpp_util")
local junction = require("mpp.rail_junction")
local station = require("mpp.train_station")
local obstacles = require("mpp.obstacles")
local modules = require("mpp.module_slots")
local builder = require("mpp.builder")
local belt_planner = require("mpp.belt_planner")
local layout = table.deepcopy(simple)
local N,S = defines.direction.north,defines.direction.south
layout.name = "direct_train"
layout.translation = {"mpp.settings_layout_choice_direct_train"}
layout.defaults.miner = "big-mining-drill"
local r = layout.restrictions
r.miner_size = {5,5}
r.pole_length = {7,1e4}
r.coverage_tuning,r.pole_zero_gap,r.beacon_available = false,false,false
r.belt_available,r.belt_planner_available,r.belt_merging_available,r.lane_filling_info_available = false,false,false,false

function layout:restriction_miner(miner)
	return miner.name == self.defaults.miner
end

function layout:validate(state)
	if state.miner_choice ~= self.defaults.miner then return false,{"mpp.direct_train_drill"} end
	if not station.valid_choices(state) then return false,{"mpp.output_station_count_error",8,16} end
	return true
end

function layout:initialize(state)
	simple.initialize(self,state)
	-- A long consist can project well beyond the ore selection at either end.
	local c = state.coords
	local margin = 7*(state.output_locomotive_count_choice+state.output_rear_count_choice)+64
	state._belt_search_area={{c.x1-margin,c.y1-margin},{c.x2+margin,c.y2+margin}}
end

local function reachable_ore(grid,center_x,center_y)
	local tile=grid:get_tile(center_x-2,center_y-2)
	return tile and not tile.forbidden and tile.neighbors_outer or 0
end

-- Positions are relative to the stop's rail. The cargo center is on a tile
-- boundary, so the drill sits half a tile to its left and 3.5 tiles off-track.
local function platform(state,first_x,upper_y,world)
	local first = station.cargo_center(state,1)
	local anchor_x,anchor_y=first_x-first+.5,upper_y+3.5
	-- Drill grid coordinates snap to tile centres. Convert the same offset back
	-- to planner space for pieces (especially rails) that require exact positions.
	local dx,dy=util.coord_convert[state.direction_choice](.5,.5,0,0)
	local specs={}
	local function add(name,x,y,dir,extra)
		local spec={name=name,grid_x=anchor_x+x+dx,grid_y=anchor_y+y+dy,direction=dir or N}
		for k,v in pairs(extra or {}) do spec[k]=v end
		if spec.station_rail and util.bp_direction[state.direction_choice][spec.direction]>=S then
			spec.direction=(spec.direction+S)%16
		end
		specs[#specs+1]=spec
		return spec
	end
	station.add_track(state,add)
	for side=1,state.output_loading_side_choice=="single" and 1 or 2 do
		local sign=side==1 and -1 or 1
		local row_y=upper_y+(side-1)*7
		for i=1,state.output_wagon_count_choice do
			local x=first_x+7*(i-1)
			if reachable_ore(state.grid,x,row_y)==0 then return end
			local cargo=station.cargo_center(state,i)
			add(state.miner_choice,cargo-.5,sign*3.5,side==1 and S or N,
				{thing="miner",quality=state.miner_quality_choice})
			if state.pole_choice~="none" then
				add(state.pole_choice,cargo+2.5,sign*3.5,N,{quality=state.pole_quality_choice})
				if state.lamp_choice then add("small-lamp",cargo+2.5,sign*2.5,N,{thing="lamp"}) end
			end
		end
		-- Each occupied side has one continuous external fluid inlet along the
		-- back ports of the drills, accessible from either end of that row.
		if state.pipe_choice~="none" and (state.requires_fluid or state.force_pipe_placement_choice) then
			local last=station.cargo_center(state,state.output_wagon_count_choice)
			for x=first-1.5,last+.5 do
				add(state.pipe_choice,x,sign*6.5,N,{quality=state.pipe_quality_choice})
			end
		end
	end
	for _,spec in ipairs(specs) do
		local px,py=world(spec.grid_x,spec.grid_y)
		local dir=util.bp_direction[state.direction_choice][spec.direction]
		if not obstacles.can_place(state,spec.name,{x=px,y=py},dir) then return end
	end
	return specs
end

function layout:prepare_layout_attempts(state)
	return "find_platform"
end

-- Each selected side of every wagon must have a drill that reaches ore. Parallel platforms
-- occupy disjoint strips, so the best longitudinal offset can be selected
-- independently for each rail row, even on a slanted or irregular patch.
local function row_score(state,x,y,sides)
	local score=0
	for wagon=0,state.output_wagon_count_choice-1 do
		for side=0,sides-1 do
			local ore=reachable_ore(state.grid,x+wagon*7,y+side*7)
			if ore==0 then return 0 end
			score=score+ore
		end
	end
	return score
end

local function best_row(state,y,sides,world)
	local c=state.coords
	local length=7*(state.output_wagon_count_choice-1)
	local candidates={}
	local first=-5
	local rx,ry=world(first+.5-station.cargo_center(state,1),y+3.5)
	-- Skip the off-grid rail rows, then visit only the on-grid offsets.
	local along,across=rx,ry
	if not c.is_horizontal then along,across=ry,rx end
	if (across+.5)%2~=1 then return end
	if (along+.5)%2~=1 then first=first+1 end
	for x=first,c.tw+6-length,2 do
		local score=row_score(state,x,y,sides)
		if score>0 then
			candidates[#candidates+1]={x=x,score=score,distance=math.abs(2*x+length-c.tw-1)}
		end
	end
	-- Building and checking an entire station is more expensive than scoring
	-- its ore. Only try lower-ranked positions when an obstacle forces it.
	table.sort(candidates,function(a,b)
		if a.score~=b.score then return a.score>b.score end
		if a.distance~=b.distance then return a.distance<b.distance end
		return a.x<b.x
	end)
	for _,candidate in ipairs(candidates) do
		if platform(state,candidate.x,y,world) then return candidate.x,candidate.score end
	end
end

-- Each throat begins at the outer edge of the platform rails. These are
-- native rail centers in the rotated planner grid, including its snap offset.
local function join_platforms(state,platforms,world)
	local ends={{},{}}
	for i=#platforms,1,-1 do
		local first,last
		for _,spec in ipairs(platforms[i]) do
			if spec.station_rail then
				first=first or spec
				last=spec
			elseif spec.station_signal then
				-- Regular after the entry switches, chain before the exit switches.
				spec.name=spec.name=="rail-signal" and "rail-chain-signal" or "rail-signal"
			end
		end
		ends[1][#ends[1]+1]={x=first.grid_x,y=first.grid_y}
		ends[2][#ends[2]+1]={x=last.grid_x,y=last.grid_y}
	end
	local rotate=util.bp_direction[state.direction_choice]
	local area=state._belt_search_area
	local function allowed(name,x,y,dir)
		local px,py=world(x,y)
		local x1,y1,x2,y2=obstacles.entity_bounds(name,px,py,rotate[dir])
		return x1>=area[1][1] and y1>=area[1][2] and x2<=area[2][1] and y2<=area[2][2]
			and obstacles.can_place(state,name,{x=px,y=py},rotate[dir])
	end
	for side,lanes in ipairs(ends) do
		local pieces,port=junction.plan(lanes,side==1 and -1 or 1,allowed)
		if not pieces then return false end
		for _,spec in ipairs(pieces) do
			if (spec.name=="straight-rail" or spec.name=="half-diagonal-rail") and rotate[spec.direction]>=S then
				spec.direction=(spec.direction+S)%16
			end
			state.builder_platform[#state.builder_platform+1]=spec
		end
		local x,y=world(port.x,port.y)
		state[side==1 and "direct_exit" or "direct_entry"]={x=x,y=y,width=port.width,direction=rotate[port.direction]}
	end
	return true
end

function layout:find_platform(state)
	local c=state.coords
	local world=util.reverter_delegate(c,state.direction_choice)
	local sides=state.output_loading_side_choice=="single" and 1 or 2
	local pipes=state.pipe_choice~="none" and (state.requires_fluid or state.force_pipe_placement_choice)
	-- The rail occupies two tiles, each drill row five, and each optional
	-- rear pipe header one. Round the total strip width up to the rail grid.
	local pitch=2*math.ceil((2+sides*(pipes and 6 or 5))/2)
	local rows=state.direct_rows or {}
	local first_y=state.direct_rows and state.direct_next_y or -5-7*(sides-1)
	state.direct_rows=rows
	local last_y=math.min(c.th+6,first_y+math.max(1,math.floor(8192*state.performance_scaling/((c.tw+12)*state.output_wagon_count_choice))))
	local empty={count=0,score=0}
	for y=first_y,last_y do
		local skip=rows[y-1] or empty
		local prior=rows[y-pitch] or empty
		local x,score=best_row(state,y,sides,world)
		-- Choose the most distinct loading tracks. Among equally dense plans,
		-- prefer the one with more ore in reach of its drills.
		if x and (prior.count+1>skip.count or prior.count+1==skip.count and prior.score+score>skip.score) then
			rows[y]={count=prior.count+1,score=prior.score+score,x=x,y=y}
		else rows[y]=skip end
	end
	if last_y<c.th+6 then state.direct_next_y=last_y+1;return true end
	local row=rows[last_y]
	local platforms={}
	while row and row.x do
		local specs=platform(state,row.x,row.y,world)
		if not specs then break end
		platforms[#platforms+1]=specs
		row=rows[row.y-pitch]
	end
	state.direct_track_count=rows[last_y].count
	state.direct_rows,state.direct_next_y=nil,nil
	if #platforms==0 or #platforms~=state.direct_track_count then
		state.preview_error={"mpp.direct_train_space"}
		if not state.preview_only then state.player.print(state.preview_error) end
		return false
	end
	state.builder_platform={}
	for i=#platforms,1,-1 do
		for _,spec in ipairs(platforms[i]) do table.insert(state.builder_platform,spec) end
	end
	if #platforms>1 and not join_platforms(state,platforms,world) then
		state.builder_platform=nil
		state.preview_error={"mpp.direct_train_junction_space"}
		if not state.preview_only then state.player.print(state.preview_error) end
		return false
	end
	return "place_platform"
end

function layout:place_platform(state)
	local create=builder.create_entity_builder(state,{do_deconstruction=true})
	local plan=modules.plan(state,prototypes.entity[state.miner_choice],state.miner_quality_choice)
	local drills=state.direct_drills_placed or 0
	local first=state.direct_next_spec or 1
	local last=math.min(#state.builder_platform,first+math.max(1,math.floor(256*state.performance_scaling))-1)
	local batch={}
	for i=first,last do
		local spec=state.builder_platform[i]
		local ghost=create(spec)
		if spec.thing=="miner" then
			drills=drills+1
			if ghost and plan then ghost.insert_plan=plan end
		end
		batch[#batch+1]=spec
	end
	belt_planner.place_landfill(state,batch)
	if last<#state.builder_platform then
		state.direct_next_spec=last+1
		state.direct_drills_placed=drills
		return true
	end
	if not state.preview_only and state.statistics_choice then
		state.player.print({"mpp.direct_train_result",drills,state.output_wagon_count_choice*(state.direct_track_count or 1)})
	end
	return false
end

return layout
