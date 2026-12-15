local mining_output = require("mpp.mining_output")
local progress = require("mpp.preview_progress")
local summary = require("mpp.preview_summary")
local summary_gui = require("gui.summary")
local preview_renderer = require("mpp.preview_renderer")
local belt_planner = require("mpp.belt_planner")
local common = require("layouts.common")
local diagnostics = require("mpp.preview_diagnostics")
local input_mode = require("mpp.input_mode")
local output_preview = require("mpp.output_preview")
local output_cache = require("mpp.preview_output_cache")
local forced_build = require("mpp.forced_build")

local preview = {}
local render,finish_render

local function destroy(objects)
	for _, object in pairs(objects or {}) do
		if object.valid then object.destroy() end
	end
end

local function destroy_batch(objects,retained,first)
	local last=math.min(#objects,first+255)
	for index=first,last do
		local object=objects[index]
		if object.valid and not (retained and retained[object.id]) then object.destroy() end
	end
	return last+1
end

-- Detached handles never participate in a later reuse pass. Reclaim them in
-- bounded batches, including when an unfinished preview is superseded.
local function retire(objects,retained,prefix)
	local first=(prefix or 0)+1
	if not objects or first>#objects then return end
	if #objects-first<256 then destroy_batch(objects,retained,first);return end
	storage.preview_cleanup=storage.preview_cleanup or {}
	local jobs=storage.preview_cleanup
	jobs[#jobs+1]={objects=objects,retained=retained,index=first}
	script.on_event(defines.events.on_tick,task_runner_handler)
end

local function cleanup_step()
	local jobs=storage.preview_cleanup
	if not jobs then return end
	local job=jobs[1]
	job.index=destroy_batch(job.objects,job.retained,job.index)
	if job.index>#job.objects then table.remove(jobs,1);if #jobs==0 then storage.preview_cleanup=nil end end
end

local function cancel_render(draft)
	if draft then
		if draft.output_job and draft.output_job.build then output_preview.rollback(draft.output_job) end
		draft.output_job=nil
	end
	if not draft or not draft.render_job then return end
	-- Old handles may have been reused; keep them until the next redraw, but
	-- immediately remove newly allocated layers from an abandoned revision.
	if draft.sprite_renderings then draft.sprite_renderings.records=nil end
	retire(draft.render_job.objects,draft.render_job.retained,draft.render_job.retained_prefix)
	draft.render_job=nil
end

function preview.dispose_task(state)
	if state.blueprint and state.blueprint.valid and state.blueprint.valid_for_read then state.blueprint.clear() end
	if state.blueprint_inventory and state.blueprint_inventory.valid then state.blueprint_inventory.destroy() end
	if state._preview_rectangle and state._preview_rectangle.valid then state._preview_rectangle.destroy() end
	destroy(state._render_objects)
end

function preview.remove_player(player_index)
	-- on_player_removed runs after the LuaPlayer becomes invalid. Dispose only
	-- owned resources here; normal cancellation also touches the cursor and GUI.
	for _, tasks in pairs{storage.tasks, storage.immediate_tasks} do
		for index=#tasks,1,-1 do
			local state=tasks[index]
			if not state.player.valid or state.player.index==player_index then
				if state.oil_job and not state.preview_only then algorithm.layouts.oil:rollback(state) end
				preview.dispose_task(state)
				table.remove(tasks,index)
			end
		end
	end
	local data=storage.players[player_index]
	if not data then return end
	if data.preview then
		cancel_render(data.preview)
		retire(data.preview.renderings)
		data.preview=nil
	end
	if data.last_state then preview.dispose_task(data.last_state) end
	destroy(data.selection_render)
end

local function stop_tasks(player_index)
	for index=#storage.tasks,1,-1 do
		local state=storage.tasks[index]
		if state.preview_only and state.player.index==player_index then
			preview.dispose_task(state)
			table.remove(storage.tasks,index)
		end
	end
end

function preview.update_gui(data)
	input_mode.update_gui(data)
	local ui,draft=data.gui,data.preview
	if not ui.preview_apply or not ui.preview_apply.valid then return end
	summary_gui.update(data)
	local collection=ui.equipment_rows and ui.equipment_rows.mining_output
	if collection then collection.button.enabled=not (draft and draft.applying) end
	if ui.oil_beacon_result and ui.oil_beacon_result.valid then
		local result=draft and draft.ready and draft.oil_beacon_result
		ui.oil_beacon_result.visible=result~=nil and result~=false
		ui.oil_beacon_result.caption=result or ""
	end
	if ui.preview_status and ui.preview_status.valid then
		local status=draft and (draft.applying and {"mpp.preview_applying"}
			or draft.error or draft.output_only and not draft.belt_target and {"mpp.output_pick_hint"}
			or not draft.ready and {"mpp.preview_updating"} or draft.warning)
		ui.preview_status.visible=status~=nil and status~=false
		ui.preview_status.caption=status or ""
		ui.preview_status.style.font_color=draft and draft.error and {1,0.35,0.25} or {1,0.85,0.4}
	end
	progress.update(data,true)
	ui.preview_apply.enabled=draft~=nil and draft.ready==true and not draft.applying
	ui.preview_apply.visible=draft~=nil
	if ui.preview_force and ui.preview_force.valid then
		ui.preview_force.enabled=draft~=nil and not draft.applying and not draft.refresh_at and not draft.render_job and not draft.output_job
			and (draft.ready or draft.error~=nil) and #(draft.specs or {})>0
		ui.preview_force.visible=ui.preview_force.enabled and draft.error~=nil
		if ui.preview_force.visible then ui.preview_apply.visible=false end
	end
	ui.preview_cancel.visible=draft~=nil
	ui.preview_cancel.enabled=draft~=nil and not draft.applying
	if ui.belt_load_toggle and ui.belt_load_toggle.valid then
		local enabled=not (draft and (draft.applying or draft.output_only))
		ui.belt_load_toggle.enabled=enabled
		for _,field in pairs(ui.belt_load_fields) do field.enabled=enabled and data.choices.belt_merge_choice==true end
	end
	if ui.output_modes and ui.output_modes.direct.valid then
		local enabled=not (draft and draft.applying)
		local oil=data.choices.layout_choice=="oil"
		local direct_train=data.choices.layout_choice=="direct_train"
		local train=direct_train or oil and data.choices.oil_output_station_choice or not oil and data.choices.output_station_choice
		local mode=train and "station" or not oil and data.choices.output_balance_choice and "balance" or "direct"
		for key,button in pairs(ui.output_modes) do button.state=key==mode;button.enabled=enabled end
		ui.output_balance_root.visible=mode=="balance"
		ui.output_count.enabled=enabled and mode=="balance"
		ui.station_options.visible=train
		if ui.station_sync then
			ui.station_sync.visible=not oil and not direct_train
			ui.station_sync.state=data.choices.station_sync_choice==true
			ui.station_sync.enabled=enabled and (data.choices.output_wagon_count_choice or 4)>1
		end
		ui.capacity_fields.visible=data.choices.belt_merge_choice==true
		for _,field in pairs(ui.output_train_fields) do field.enabled=enabled and train end
		for kind,button in pairs(ui.station_equipment) do button.enabled=enabled and data.choices["station_"..kind.."_choice"]~=nil end
		for side,button in pairs(ui.output_loading_buttons) do
			button.enabled=enabled;button.toggled=side==(data.choices.output_loading_side_choice or "double")
		end
	end
	ui.undo_button.visible=not draft and data.last_state~=nil
	ui.undo_button.enabled=ui.undo_button.visible and #(data.last_state._collected_ghosts or {})>0
	ui.preview_apply.tooltip=draft and draft.error
		and {"",draft.error,"\n",{"mpp.preview_diagnostics_hint"}} or {"mpp.preview_apply_tooltip"}
end

function preview.cancel(data,force,keep_selection)
	if not data then return true end
	if data.preview and data.preview.applying and not force then return false end
	if force and data.preview then
		for _,state in ipairs(storage.tasks) do
			if state._from_preview and state.player.index==data.preview.player_index then state._preview_detached=true end
		end
	end
	stop_tasks(data.preview and data.preview.player_index or -1)
	if data.preview then cancel_render(data.preview);retire(data.preview.renderings) end
	if not (keep_selection and data.input_mode == "select") then input_mode.idle(data) end
	data.preview=nil
	preview.update_gui(data)
	return true
end

function preview.invalidate(data,err)
	if not data.preview or data.preview.applying then return end
	local draft=data.preview
	cancel_render(draft)
	stop_tasks(draft.player_index)
	draft.revision=draft.revision+1
	draft.refresh_at=nil
	draft.ready=false
	draft.error=err
	draft.specs=draft.specs or {}
	local pos=draft.belt_target and draft.belt_target.position or draft.specs[1] and draft.specs[1].position
	draft.issues=pos and {{position=pos,reason=err}} or diagnostics.resource_issues(draft.resources,err,true)
	render(data,draft)
	preview.update_gui(data)
end

function preview.request(data,output_change,typing)
	local draft=data.preview
	if not draft or draft.applying then return end
	if not output_change then draft.output_basis=nil end
	draft.resource_check,draft.world_check=nil,nil
	draft.output_change=output_change==true
	local oil=data.choices.layout_choice=="oil"
	local belts=not oil and not mining_output.local_collection(data.choices)
	if not belts and not oil and draft.output_only then preview.cancel(data);return end
	if belts and data.choices.belt_merge_choice and data.belt_load_invalid then
		preview.invalidate(data,{"mpp.belt_load_invalid"});return
	end
	if (data.choices.layout_choice=="direct_train" or oil and data.choices.oil_output_station_choice or belts and data.choices.output_station_choice) and data.output_station_count_invalid then
		preview.invalidate(data,{"mpp.output_station_count_error",8,16});return
	end
	if belts and not data.choices.output_station_choice and data.choices.output_balance_choice and data.output_count_invalid then
		preview.invalidate(data,{"mpp.output_balance_count_error",32});return
	end
	if not data.choices.belt_planner_choice or (not oil and not belts) then
		draft.belt_target=nil
		if data.input_mode == "output" then input_mode.idle(data) end
	end
	stop_tasks(draft.player_index)
	cancel_render(draft)
	draft.revision=draft.revision+1
	draft.ready=false
	draft.error=nil
	draft.warning=nil
	-- Output clicks are discrete commands; only rapidly edited settings need debouncing.
	draft.refresh_at=game.tick+(output_change and not typing and 1 or 8)
	preview.update_gui(data)
	script.on_event(defines.events.on_tick,task_runner_handler)
end

function preview.give_belt_planner(data)
	if mining_output.local_collection(data.choices) then return false end
	local draft=data.preview
	if not draft or draft.applying then return false end
	data.choices.belt_planner_choice=true
	return input_mode.output(data, game.get_player(draft.player_index))
end

function preview.clear_output(data)
	local draft=data.preview
	if not draft or draft.applying or not draft.belt_target then return end
	if draft.output_only then return preview.cancel(data) end
	input_mode.idle(data)
	draft.belt_target=nil
	preview.request(data)
end

function preview.set_belt_target(data, target)
	local draft=data.preview
	if mining_output.local_collection(data.choices) or not draft or draft.applying or (not draft.belt_specification and data.choices.layout_choice~="oil") then return false end
	local previous=draft.belt_target
	if previous and previous.position.x==target.position.x and previous.position.y==target.position.y
		and previous.direction==target.direction and (previous.mirror or false)==(target.mirror or false)
		and not draft.error then return true end
	draft.belt_target=target
	preview.request(data,true)
	return true
end

function preview.select(event,append)
	local data=storage.players[event.player_index]
	if data.preview and data.preview.applying then return false end
	local selected,seen,representatives={},{},{}
	local function add(entities)
		for _,entity in pairs(entities or {}) do
			if entity.valid and entity.type=="resource" and entity.surface==event.surface then
				local name=entity.name
				local rows=seen[name]
				if not rows then
					rows={};seen[name]=rows
					representatives[#representatives+1]=entity
				end
				local pos=entity.position
				local row=rows[pos.y]
				if not row then row={};rows[pos.y]=row end
				if not row[pos.x] then
					selected[#selected+1]=entity
					row[pos.x]=true
				end
			end
		end
	end
	if append and data.preview then add(data.preview.resources) else add(data.selection_collection) end
	add(event.entities)
	if #selected==0 then return false end
	preview.cancel(data,false,true)
	-- Applied ghosts belong to the world. Reselecting only replaces the draft;
	-- keep the last applied plan available for output editing and explicit Undo.
	algorithm.clear_selection(data)
	algorithm.select_resource_layout(data,representatives)
	data.preview={player_index=event.player_index,surface=event.surface,resources=selected,revision=0,renderings={}}
	preview.request(data)
	return true
end

function preview.has_pending()
	if storage.preview_cleanup then return true end
	for _,data in pairs(storage.players or {}) do
		if data.preview and (data.preview.refresh_at or data.preview.render_job or data.preview.output_job) then return true end
	end
	return false
end

function preview.tick()
	cleanup_step()
	for _,data in pairs(storage.players) do
		local draft=data.preview
		if draft and draft.render_job then
			local job=draft.render_job
			local limit,fresh=192
			-- The renderer can lose its reusable prefix mid-batch. Keep the
			-- smaller allocation limit even if one of the old handles is invalid.
			if not draft.error and not job.prep then
				if draft.output_only then limit,fresh=384,192
				elseif job.state and job.state._from_output_cache then limit,fresh=576,256 end
			end
			local objects,retained=preview_renderer.step(draft,job,limit,fresh)
			if objects then
				retire(draft.renderings,retained,job.retained_prefix);draft.renderings=objects
				draft.render_job=nil;draft.ready=job.ready
				finish_render(data,draft,job.state)
			end
		end
		if draft and draft.output_job and draft.output_job.build then
			local ok,action=pcall(output_preview.step_build,data)
			if not ok then
				log("Output construction failed: "..tostring(action));output_preview.rollback(draft.output_job)
				draft.applying=false;draft.output_job=nil;preview.invalidate(data,{"mpp.preview_failed"})
			elseif action=="built" then
				input_mode.idle(data,game.get_player(draft.player_index));draft.applying=false;preview.cancel(data)
			elseif action=="failed" then render(data,draft);preview.update_gui(data) end
			goto next_player
		elseif draft and draft.output_job then
			local ok,done,prepared=pcall(output_preview.step_refresh,data)
			if not ok then
				log("Output preview construction failed: "..tostring(done))
				draft.output_job=nil;draft.ready=false;draft.error={"mpp.preview_failed"}
			end
			if not ok or done then render(data,draft,nil,prepared) end
		end
		if draft and draft.refresh_at and game.tick>=draft.refresh_at then
			draft.refresh_at=nil
			if draft.output_only then
				local ok,err=pcall(output_preview.start_refresh,data)
				if not ok then log("Output preview validation failed: "..tostring(err));draft.ready=false;draft.error={"mpp.preview_failed"} end
				if not draft.output_job then render(data,draft) end
			else
				local reused,pending
				if draft.output_change then reused,pending=output_cache.resume(data,true) end
				if pending then draft.refresh_at=game.tick+1;goto next_player end
				if reused then
					storage.tasks[#storage.tasks+1]=reused
					goto next_player
				end
				draft.output_basis=nil;draft.resource_check=nil;draft.world_check=nil
				local resources=draft.resources
				local count=0
				for index,entity in ipairs(resources) do
					if entity.valid then
						count=count+1
						if count~=index then resources[count]=entity end
					end
				end
				for index=#resources,count+1,-1 do resources[index]=nil end
				local state,err
				if #resources>0 and draft.surface.valid then
					local ok
					ok,state,err=pcall(algorithm.on_player_selected_area,{
						player_index=draft.player_index,entities=resources,surface=draft.surface,
						preview_only=true,preview_revision=draft.revision,
						belt_target=data.choices.belt_planner_choice and draft.belt_target or nil,
					})
					if not ok then log("Preview validation failed: "..tostring(state)); state=nil; err={"mpp.preview_failed"} end
				end
				if state then storage.tasks[#storage.tasks+1]=state
				else
					draft.error=err or {"mpp.msg_miner_err_0"}
					draft.specs={}
					draft.issues=diagnostics.resource_issues(resources,draft.error,true)
					render(data,draft)
					preview.update_gui(data)
				end
			end
		end
		::next_player::
		if game.tick%4==0 then progress.update(data) end
	end
end

finish_render = function(data,draft,state)
	if draft.ready and draft.pending_summary then
		draft.previous_summary=draft.summary
		draft.summary=draft.pending_summary
	end
	draft.pending_summary=nil
	if state and (draft.ready or (#draft.specs>0 and state.belts and state.belt)) then
		state._render_objects=List()
		common.display_lane_filling(state)
		for _,object in pairs(state._render_objects) do draft.renderings[#draft.renderings+1]=object end
	end
	preview.update_gui(data)
	if data.input_mode=="output" then
		local player=game.get_player(draft.player_index)
		local spec=state and draft.belt_specification or input_mode.output_specification(data,player)
		if spec then belt_planner.update_blueprint(player,spec)
		elseif state then input_mode.idle(data,player) end
	end
end

render = function(data,draft,state,prepared)
	cancel_render(draft)
	if #(draft.specs or {})>192 then
		local job=preview_renderer.begin(draft,data.choices,prepared or state and not draft.error and state._render_prep)
		if state then state._render_prep=nil end
		job.retained_prefix=0
		job.ready=draft.ready;job.state=state
		draft.ready=false;draft.render_job=job
		preview.update_gui(data)
		script.on_event(defines.events.on_tick,task_runner_handler)
	else
		local objects,retained=preview_renderer.render(draft,data.choices)
		retire(draft.renderings,retained)
		draft.renderings=objects
		finish_render(data,draft,state)
	end
end

local function commit(data)
	local draft=data.preview
	local undo_state=data.last_state
	algorithm.clear_selection(data)
	local state,err=algorithm.on_player_selected_area{player_index=draft.player_index,entities=draft.resources,surface=draft.surface,
		belt_target=data.choices.belt_planner_choice and draft.belt_target or nil}
	if not state then
		draft.applying=false
		preview.invalidate(data,err)
		return false
	end
	state._from_preview=true
	state._undo_state=undo_state
	storage.tasks[#storage.tasks+1]=state
	return true
end

function preview.complete(state)
	local data=storage.players[state.player.index]
	local draft=data and data.preview
	if not draft or draft.revision~=state.preview_revision or (draft.applying and not state._apply_after_preview) then return end
	draft.error=state.preview_error
	draft.warning=state.preview_warning
	local captured, diagnostic_error=pcall(diagnostics.capture,state)
	if not captured then
		log("Preview diagnostics failed: "..tostring(diagnostic_error))
		state._preview_issues=diagnostics.resource_issues(state.resources,state.preview_error,true)
	end
	draft.belt_specification=common.create_belt_planner_specification(state)
	output_cache.complete(state,draft)
	draft.specs=state._preview_specs or {}
	draft.issues=state._preview_issues or {}
	draft.resource_count=#state.resources
	draft.beacon_summary=state.beacon_summary
	draft.oil_beacon_result=state.oil_beacon_result
	summary.collect(draft,state,state.balanced_output_count)
	if #draft.specs==0 and not draft.error then draft.error={"mpp.preview_empty"} end
	if draft.error and #draft.specs==0 and #draft.issues==0 then
		draft.issues=diagnostics.resource_issues(draft.resources,draft.error,true)
	end
	draft.ready=not draft.error
	if state._apply_after_preview then
		if draft.error and state._native_build_mode and not state._force_build_mode and not state._facility_removal then
			-- Preserve the displayed safe route whenever it still validates. Only a
			-- blocked output needs a second, coherent plan that ignores world obstacles.
			draft.applying=false
			if preview.apply(data,state._native_build_mode) then return end
		end
		if draft.ready then
			if state._native_build_mode then
				-- This is a new mine. Output-only edits retain ownership separately.
				local ok,result=pcall(forced_build.apply,state,state._native_build_mode)
				if ok and result then
					algorithm.on_gui_close(data)
					state.preview_only=false;state._forced_applied=true;state._from_preview=true
					storage.tasks[#storage.tasks+1]=state
					return
				end
				if not ok then log("Forced blueprint build failed: "..tostring(result)) end
				draft.applying=false;draft.error={"mpp.preview_force_empty"};draft.ready=false
				for _,object in pairs(state._render_objects or {}) do draft.renderings[#draft.renderings+1]=object end
				preview.update_gui(data);return
			end
			if state._apply_environment and output_cache.can_build(state,data) then
				algorithm.clear_selection(data)
				algorithm.on_gui_close(data)
				state._undo_state=data.last_state
				data.last_state=nil
				state._apply_environment,state._apply_after_preview,state._preview_specs=nil,nil,nil
				state.fill_tiles,state.fill_tile_progress,state._belt_landfill=nil,nil,nil
				state._from_preview,state.preview_only,state._callback=true,false,"deconstruct_layout"
				state._render_objects=List()
				storage.tasks[#storage.tasks+1]=state
				return
			end
			if commit(data) then
				-- Keep the current overlay until the queued build finishes or reports a failure.
				preview.update_gui(data)
				return
			end
		else draft.applying=false end
	end
	render(data,draft,state)
end

function preview.apply(data,mode)
	local draft=data.preview
	if mode~=nil and mode~=defines.build_mode.forced and mode~=defines.build_mode.superforced then return false end
	if not draft or draft.applying or draft.refresh_at or draft.render_job or draft.output_job then return false end
	if not draft.ready and not (mode and draft.error and #(draft.specs or {})>0) then return false end
	local facility_removal=mode==nil and data.choices.remove_entities_choice==true
	-- Clear also applies to explicit Shift/Force clicks. Keep facility_removal
	-- limited to ordinary Apply so only a manual force can relax route validation.
	if data.choices.remove_entities_choice then mode=defines.build_mode.superforced end
	local player=game.get_player(draft.player_index)
	if not player or player.surface~=draft.surface then return false end
	if draft.output_only then
		if output_preview.apply(data,mode,facility_removal,true) then
			if draft.output_job then
				preview.update_gui(data);script.on_event(defines.events.on_tick,task_runner_handler)
			else input_mode.idle(data,player);preview.cancel(data) end
			return true
		end
		render(data,draft);preview.update_gui(data);return false
	end
	input_mode.idle(data, player)
	for _,entity in ipairs(draft.resources) do
		if not entity.valid then preview.request(data);return false end
	end
	-- Recheck the entire route before any construction or deconstruction begins.
	local state,err=algorithm.on_player_selected_area{player_index=draft.player_index,entities=draft.resources,surface=draft.surface,
		preview_only=true,preview_revision=draft.revision,
		force_build_mode=draft.error and mode or nil,
		belt_target=data.choices.belt_planner_choice and draft.belt_target or nil}
	if not state then preview.invalidate(data,err); return false end
	state._apply_after_preview=true
	state._native_build_mode=mode
	state._facility_removal=facility_removal
	draft.applying=true
	storage.tasks[#storage.tasks+1]=state
	preview.update_gui(data)
	script.on_event(defines.events.on_tick,task_runner_handler)
	return true
end

function preview.applied(state)
	local data=storage.players[state.player.index]
	if data.preview and not state._preview_detached then data.preview.applying=false; preview.cancel(data) end
end

input_mode.begin_output_preview=function(data,player)
	local begun=output_preview.begin(data,player)
	if begun then preview.update_gui(data) end
	return begun
end
input_mode.invalidate_output=preview.invalidate

return preview
