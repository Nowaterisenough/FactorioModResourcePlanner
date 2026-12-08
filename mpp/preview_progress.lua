-- The ranges describe planning stages. Within each stage use completed work,
-- so pausing the game or waiting in the queue never advances the indicator.
local progress={}
local function fraction(index,total)
	return math.min(1,math.max(0,(index or 1)-1)/math.max(1,total))
end

local function route_progress(job)
	if job.phase=="mine" then
		return .12*fraction(job.index,#(job.state.planned or {})+#(job.state._collected_ghosts or {}))
	elseif job.phase=="fold" then return .13
	elseif job.phase=="prepare" then
		local prep=job.preparation
		return .16+(prep and prep.layout and .14*fraction(prep.index,#prep.layout.specs) or 0)
	elseif job.phase=="route" then
		local bundle=job.context and job.context.bundle
		return .30+(bundle and .62*fraction(bundle.next_lane,#bundle.order) or 0)
	end
	return .95
end

local function task_for(draft)
	for _,task in ipairs(storage.tasks or {}) do
		if task.player and task.player.valid~=false and task.player.index==draft.player_index
			and (task.preview_revision==draft.revision or draft.applying and task._from_preview) then return task end
	end
end

local function current(data,draft)
	if not draft then
		for _,task in ipairs(storage.immediate_tasks or {}) do
			if data.gui.preview_progress.player_index==task.player.index then
				if task._direct_build then return task,"build",.65+.34*fraction(task._direct_build.index,#task._direct_build.specs) end
				return task,"route",task._direct_route and .65*route_progress(task._direct_route) or .01
			end
		end
		return
	end
	if (draft.error or draft.ready) and not draft.applying then return end
	local render=draft.render_job
	if render then
		local n=#(draft.specs or {})
		local prep=render.prep
		local part=prep and (prep.bounds_index and .08*fraction(prep.bounds_index,n) or .08+.12*fraction(prep.topology_index,n))
			or .20+.80*fraction(render.next_spec,n)
		return draft,"render",.72+.27*part
	end
	local output=draft.output_job
	local task=task_for(draft)
	local routing=output and output.routing or task and (task._routing_job or task._connection_job)
	if routing then return draft,"route",.13+.41*route_progress(routing) end
	if output and output.build then
		local part=fraction(output.next_spec,#(output.routes or {}))
		if output.phase=="check" then return draft,"check",.01+.30*part end
		return draft,"build",output.phase=="fill" and .99 or .31+.67*part
	end
	local work=output or task and task._output_work
	if work then return draft,"prepare",.54+.17*fraction(work.next_spec,#(work.routes or {})) end
	if draft.refresh_at then
		local basis=draft.output_basis
		local resources=basis and basis.environment and basis.environment.resources
		return draft,"check",.01+.11*fraction(draft.resource_check,resources and resources.entities and #resources.entities or 1)
	end
	if draft.applying then return draft,"build",task and not task.preview_only and .75 or .02 end
	if task then return draft,"prepare",.08 end
end

function progress.update(data,refresh_caption)
	local ui,draft=data.gui,data.preview
	local bar=ui and ui.preview_progress
	-- An open panel can survive a mod update in a save. Insert the new
	-- control in its footer without forcing the user to reopen the planner.
	if not bar and ui and ui.preview_status and ui.preview_status.valid and ui.preview_status.parent then
		bar=ui.preview_status.parent.add{type="progressbar",index=2,value=0,visible=false}
		bar.style.horizontally_stretchable=true;ui.preview_progress=bar
	end
	if not bar or not bar.valid then return end
	local owner,stage,value=current(data,draft)
	if not owner then
		if bar.visible then
			bar.visible=false
			if not draft and ui.preview_status and ui.preview_status.valid then ui.preview_status.visible=false end
		end
		ui.progress_stage=nil
		return
	end
	local mode=draft and draft.applying or false
	if owner.progress_revision~=owner.revision or owner.progress_applying~=mode then
		owner.progress_value=nil
		owner.progress_revision,owner.progress_applying=owner.revision,mode
	end
	-- Retries can revisit a stage. Keep the displayed fraction monotonic for
	-- this target, and reserve completion for the ready/finished transition.
	value=math.max(owner.progress_value or 0,math.floor(value*100)/100)
	owner.progress_value=value
	if not bar.visible then bar.visible=true end
	if bar.value~=value then bar.value=value end
	if ui.preview_status and ui.preview_status.valid and (refresh_caption or ui.progress_stage~=stage) then
		ui.progress_stage=stage
		ui.preview_status.visible=true
		ui.preview_status.caption={"mpp.progress_"..stage}
	end
end

return progress
