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
		if ok~=nil or job.phase~=phase then return ok,routes,details end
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

function work.begin(state,routes,checked)
	return {state=state,routes=routes or {},next_spec=1,checked_tick=checked and game.tick,phase="entities"}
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
		local last=math.min(#job.routes,job.next_spec+(limit or work.budget)-1)
		if state._route_ignored then state._route_chunks={}
		elseif job.checked_tick~=game.tick then work.search_area(job,job.next_spec,last) end
		local create=builder.create_entity_builder(state,{diagnostic=true,obstacles_checked=job.checked_tick==game.tick})
		for i=job.next_spec,last do
			local spec=job.routes[i]
			if job.keep_routes then
				local copy={};for k,v in pairs(spec) do copy[k]=v end
				spec=copy
			end
			create(spec)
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
