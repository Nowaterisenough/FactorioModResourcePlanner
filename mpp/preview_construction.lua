local builder=require("mpp.builder")
local planner=require("mpp.belt_planner")
local util=require("mpp.mpp_util")
local obstacles=require("mpp.obstacles")
local work={}
work.budget=192

-- Only the two output previews share this scheduler. Keep construction
-- and Apply validation on their original budgets. Stop on phase changes,
-- retries and adjustment of a translated balancer. A* gets at most two
-- 256-node slices. Straight corridors can finish up to three short lanes.
local batches={mine=4,prepare=3,route=3,finish=5}
function work.route(job)
	local phase=job.phase
	local current=job.context and job.context.bundle
	local first=current and current.result and #current.result or 0
	local budget=job.budget and job.budget.remaining
	for i=1,batches[phase] or 1 do
		local ok,routes,details=planner.step_plan(job)
		if ok~=nil then return ok,routes,details end
		if job.phase~=phase then
			-- Ordinary outputs have neither a balancing stage nor a station.
			if job.state and not job.state.output_station_choice and not job.state.output_balance_choice then
				if phase=="mine" and job.phase=="fold" then
					planner.step_plan(job)
					return planner.step_plan(job)
				elseif phase=="route" and job.phase=="finish" then
					return planner.step_plan(job)
				end
			end
			return
		end
		if phase=="route" then
			local bundle=job.context.bundle
			if not bundle or (bundle.result and #bundle.result-first>=960) then break end
			if i>=2 and job.budget.remaining~=budget then break end
		elseif phase=="finish" then
			local turn=job.stage and job.stage.turn
			if not turn or turn.output_index then break end
		end
	end
end

function work.begin(state,routes,checked,previous)
	local job={state=state,routes=routes or {},next_spec=1,checked_tick=checked and game.tick,phase="entities"}
	-- Only independent output previews and validated mine snapshots enter
	-- this path. Retain geometry, never the result of a placement query.
	if state.preview_only and state._route_ignored and #job.routes>=512 then
		local c=state.coords
		job.belts={gx=c.gx,gy=c.gy,tw=c.tw,th=c.th,rotation=state.direction_choice,surface=state.surface}
		if previous and previous.gx==c.gx and previous.gy==c.gy and previous.tw==c.tw and previous.th==c.th
			and previous.rotation==state.direction_choice and previous.surface==state.surface then
			job.previous=previous
		end
	end
	return job
end

function work.search_area(job,first,last,state)
	state=state or job.state
	local c=state.coords
	local x1,y1,x2,y2=math.huge,math.huge,-math.huge,-math.huge
	local margin=0
	job.extents=job.extents or {}
	for i=first,last do
		local spec=job.routes[i]
		local pos=util.revert_world(c.gx,c.gy,state.direction_choice,spec.grid_x,spec.grid_y,c.tw,c.th)
		local x,y=pos[1],pos[2]
		x1,y1,x2,y2=math.min(x1,x),math.min(y1,y),math.max(x2,x),math.max(y2,y)
		local extent=job.extents[spec.name]
		if not extent then
			local box=obstacles.entity_box(spec.name,{x=0,y=0},defines.direction.north)
			extent=math.max(math.abs(box.left_top.x),math.abs(box.left_top.y),math.abs(box.right_bottom.x),math.abs(box.right_bottom.y))+1
			job.extents[spec.name]=extent
		end
		margin=math.max(margin,extent)
	end
	if x1~=math.huge then state._belt_search_area={{x1-margin,y1-margin},{x2+margin,y2+margin}} end
end

function work.step(job,limit)
	local state=job.state
	if job.phase=="entities" then
		local budget=limit or work.budget
		local cap=job.previous and math.floor(budget*1.5) or budget
		local last=math.min(#job.routes,job.next_spec+cap-1)
		if state._route_ignored then state._route_chunks={}
		elseif job.checked_tick~=game.tick then work.search_area(job,job.next_spec,last) end
		local create=builder.create_entity_builder(state,{diagnostic=true,obstacles_checked=job.checked_tick==game.tick})
		local directions=job.previous and util.bp_direction[state.direction_choice]
		local belts,previous=job.belts,job.previous
		local convert=previous and util.reverter_delegate(state.coords,state.direction_choice)
		local force=previous and state.player.force
		local probe={}
		local checkers={}
		local spent=0
		for i=job.next_spec,last do
			if spent>=budget then last=i-1;break end
			local spec=job.routes[i]
			local x,y=spec.grid_x,spec.grid_y
			local plain=belts and spec.name==state.belt_choice and spec.thing=="belt" and not spec.preview_blocked
				and not (spec.type or spec.orientation or spec.filter or spec.input_priority or spec.output_priority or spec.mirror or spec.station_rail
					or spec.station_circuit or spec.items or spec.pickup_position or spec.drop_position)
			local out
			if plain and previous then
				local old=previous[y] and previous[y][x]
				local dir=directions[spec.direction or defines.direction.north]
				if old and old.inner_name==spec.name and old.direction==dir and old.quality==spec.quality
					and old.player==state.player and old.force==force then
					-- Probe the original world coordinates before prototype snapping,
					-- just as the builder does. The retained preview position is snapped.
					probe.x,probe.y=convert(x,y)
					if not obstacles.shared_entity(state,spec.name,probe,dir,spec.quality) then
						local check=checkers[dir]
						if not check then check=obstacles.placement_checker(state,spec.name,dir);checkers[dir]=check end
						if check(probe) then
							out=old
							state._preview_specs[#state._preview_specs+1]=old
							job.reused=(job.reused or 0)+1
						end
					end
				end
			end
			if out then
				spent=spent+.5
				if not job.keep_routes then job.routes[i]=out end
			else
				spent=spent+1
				if job.keep_routes then
					-- Reserve the builder fields alongside the route data so the copy
					-- need not grow several times. Retain any extra modded fields.
					local copy={name=spec.name,quality=spec.quality,thing=spec.thing,direction=spec.direction,
						grid_x=x,grid_y=y,inner_name=spec.name,player=state.player,raise_built=true}
					for k,v in pairs(spec) do copy[k]=v end
					spec=copy
				end
				out=create(spec)
			end
			if plain and out and not out.preview_existing and not out.preview_blocked then
				local row=belts[y]
				if not row then row={};belts[y]=row end
				row[x]=out
			end
		end
		job.next_spec=last+1
		if last<#job.routes then return false end
		job.phase="fill"
		if #job.routes>work.budget then return false end
	end
	planner.place_landfill(state,job.routes)
	return true
end

return work
