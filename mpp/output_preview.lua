local pole_connections = require("mpp.pole_connections")
local planner = require("mpp.belt_planner")
local train_station = require("mpp.train_station")
local builder = require("mpp.builder")
local common = require("layouts.common")
local capacity = require("mpp.belt_capacity")
local forced_build = require("mpp.forced_build")
local obstacles=require("mpp.obstacles")
local util=require("mpp.mpp_util")
local work=require("mpp.preview_construction")
local summary=require("mpp.preview_summary")
local renderer=require("mpp.preview_renderer")
local output = {}

function output.begin(data,player)
	local source=data.last_state
	if not source or source.surface~=player.surface then return false end
	local spec=common.create_belt_planner_specification(source)
	if not spec then return false end
	data.preview={player_index=player.index,surface=source.surface,resources={},resource_count=source.resource_count or #(source.resources or {}),
		revision=0,renderings={},specs={},issues={},output_only=true,source_spec=spec,belt_specification=spec}
	return true
end

local function prepare(data,preview_only,mode)
	local draft,source=data.preview,data.last_state
	if not draft.belt_target then return nil,{"mpp.preview_empty"} end
	local choices={}
	for k,v in pairs(data.choices) do choices[k]=v end
	choices._force_build_mode=mode
	choices._previous_state=source
	choices._collected_ghosts=source._collected_ghosts or {}
	choices._deconstruction_orders=source._deconstruction_orders
	local state,err=planner.create_state(draft.source_spec,draft.belt_target,choices)
	if not state then return nil,err end
	state.preview_warning=capacity.output_warning(source,data.choices)
	state.output_only=true
	state.preview_only=preview_only
	state._preview_specs={}
	return state
end

function output.start_refresh(data)
	local draft=data.preview
	draft.output_job=nil
	if not draft.belt_target then draft.ready=false;draft.error=nil;draft.warning=nil;draft.specs={};draft.issues={};return end
	local state,err=prepare(data,true)
	draft.error=err;draft.warning=state and state.preview_warning;draft.route_preview=nil
	draft.issues=err and {{position=draft.belt_target.position,reason=err}} or {}
	draft.specs={};draft.ready=false;draft.entity_count=0;draft.tile_count=0
	if state then draft.output_job={routing=planner.start_plan(state)} end
end

function output.step_refresh(data,limit)
	local draft=data.preview
	local job=draft.output_job
	if not job then return true end
	if job.routing then
		local ok,result,diag=work.route(job.routing)
		if ok==nil then return false end
		local state=job.routing.state
		local routes=ok and result or diag and diag.routes or {}
		if not ok then draft.error=result;draft.issues=diag and diag.issues or {{position=draft.belt_target.position,reason=result}} end
		job=work.begin(state,routes,false,ok and draft.belt_cache);draft.output_job=job
		if ok then draft.route_preview={revision=draft.revision,routes=routes,count=state.balanced_output_count,ignored=state._route_ignored};job.keep_routes=true end
		return false
	end
	local size=limit or math.floor(work.budget*5/3)
	if not work.step(job,size) then
		if not draft.error and limit~=math.huge then
			job.render_prep=renderer.prepare_output(job.render_prep,{},job.state._preview_specs,math.floor(size*1.5))
		end
		return false
	end
	if not draft.error then draft.belt_cache=job.belts end
	draft.specs=job.state._preview_specs
	draft.output_job=nil
	draft.ready=not draft.error and #draft.specs>0
	summary.collect(draft,data.last_state,job.state.balanced_output_count)
	return true,job.render_prep
end

function output.refresh(data)
	output.start_refresh(data)
	while not output.step_refresh(data,math.huge) do end
	return data.preview.ready
end

local function finish_build(data,state,mode)
	if not mode then pole_connections.connect(state) end
	local source=data.last_state
	for _,object in pairs(state._render_objects or {}) do
		source._render_objects=source._render_objects or {};source._render_objects[#source._render_objects+1]=object
	end
	source._collected_ghosts=state._collected_ghosts
	source._deconstruction_orders=state._deconstruction_orders
	source.balanced_output_count=state.balanced_output_count
	train_station.copy_choices(data.choices,source)
	source.output_balance_choice=data.choices.output_balance_choice
	source.output_belt_count_choice=data.choices.output_belt_count_choice
	return true
end

-- Own only newly issued orders while building. This makes it possible to
-- unwind an interrupted batch without touching the previously applied mine.
function output.rollback(job)
	if not job or not job.owns_build then return end
	local state=job.build
	for _,ghost in ipairs(state._collected_ghosts) do if ghost.valid then ghost.destroy() end end
	for _,entity in ipairs(state._deconstruction_orders) do
		if entity.valid then entity.cancel_deconstruction(job.force) end
	end
end

local function own_build(state,ignored,count)
	state.balanced_output_count=count
	state._collected_ghosts={};state._deconstruction_orders={}
	state._route_ignored={};state._owned_ghost_units={}
	for id in pairs(ignored or {}) do state._route_ignored[id]=true;state._owned_ghost_units[id]=true end
	state._owned_ghost_list=state._collected_ghosts;state._owned_ghost_scan_length=0
end

function output.step_build(data)
	local draft=data.preview
	local job=draft.output_job
	local state=job.build
	local function fail(err)
		output.rollback(job)
		draft.applying=false;draft.ready=false;draft.output_job=nil;draft.route_preview=nil;draft.error=err
		draft.issues={{position=draft.belt_target.position,reason=err}}
		return "failed"
	end
	local function replan(force)
		if job.owns_build then output.rollback(job) end
		local next_state,err=prepare(data,job.mode~=nil,force)
		if not next_state then return fail(err) end
		job.build=next_state;job.routing=planner.start_plan(next_state);job.phase="route"
		job.owns_build=false;job.next_spec=1;job.force_attempt=force
	end
	local function blocked()
		if not job.retried then job.retried=true;return replan(job.force_attempt) end
		return fail({"mpp.msg_obstacle_route_failed"})
	end
	if job.phase=="route" then
		local ok,routes=planner.step_plan(job.routing)
		if ok==nil then return end
		if not ok then
			if job.mode and not job.force_attempt and not job.facility then return replan(job.mode) end
			return fail(routes)
		end
		job.routing=nil;job.routes=routes;job.phase="check"
		own_build(state,state._route_ignored,state.balanced_output_count);job.owns_build=true
		return
	end
	if job.phase=="fill" then
		planner.place_landfill(state,job.routes)
		if job.mode and not forced_build.apply(state,job.mode) then return fail({"mpp.preview_force_empty"}) end
		local source=data.last_state
		source._collected_ghosts=source._collected_ghosts or {}
		for _,ghost in ipairs(state._collected_ghosts) do source._collected_ghosts[#source._collected_ghosts+1]=ghost end
		source._deconstruction_orders=source._deconstruction_orders or {}
		for _,e in ipairs(state._deconstruction_orders) do source._deconstruction_orders[#source._deconstruction_orders+1]=e end
		state._collected_ghosts=source._collected_ghosts;state._deconstruction_orders=source._deconstruction_orders
		job.owns_build=false
		finish_build(data,state,job.mode);draft.output_job=nil
		return "built"
	end
	local last=math.min(job.next_spec+95,#job.routes)
	state._route_chunks={}
	local create=job.phase=="build" and builder.create_entity_builder(state,{do_deconstruction=true})
	local c=state.coords
	for i=job.next_spec,last do
		local p=job.routes[i]
		if create then
			local copy={};for k,v in pairs(p) do copy[k]=v end
			local placed=create(copy)
			if not placed then return blocked() end
			if placed.unit_number and placed==state._collected_ghosts[#state._collected_ghosts] then
				state._route_ignored[placed.unit_number]=true
			end
		else
			local pos=util.revert_world(c.gx,c.gy,state.direction_choice,p.grid_x,p.grid_y,c.tw,c.th)
			if not obstacles.can_place(state,p.name,{x=pos[1],y=pos[2]},util.bp_direction[state.direction_choice][p.direction or 0]) then return blocked() end
		end
	end
	job.next_spec=last+1
	if last==#job.routes then
		job.next_spec=1;job.phase=job.phase=="check" and "build" or "fill"
	end
end

function output.apply(data,mode,facility_removal,queued)
	if data.choices.remove_entities_choice then
		facility_removal=facility_removal or mode==nil
		mode=defines.build_mode.superforced
	end

	local draft=data.preview
	local route=draft.route_preview
	local force=not facility_removal and draft.error and mode or nil
	local state,err=prepare(data,mode~=nil,force)
	if not state then draft.error=err;draft.ready=false;return false end
	local job={build=state,force=state.player.force,mode=mode,facility=facility_removal,force_attempt=force,next_spec=1}
	if not draft.error and route and route.revision==draft.revision and #route.routes>0 then
		own_build(state,route.ignored,route.count);job.owns_build=true
		job.routes=route.routes;job.phase="check"
	else job.routing=planner.start_plan(state);job.phase="route" end
	draft.applying=true;draft.ready=false;draft.output_job=job
	if queued then return true end
	local action
	repeat action=output.step_build(data) until action
	draft.applying=false
	return action=="built"
end

return output
