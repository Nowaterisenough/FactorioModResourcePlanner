local pole_connections = require("mpp.pole_connections")
local mpp_util = require("mpp.mpp_util")
local belt_planner = require("mpp.belt_planner")
local train_station = require("mpp.train_station")
local preview = require("mpp.preview")

local task_runner = {}

local function mining_patch_step(state)
	local layout = algorithm.layouts[state.layout_choice]

	local last_callback = state._callback
	---@type TickResult
	local tick_result

	if state._forced_applied then
		tick_result=false
	elseif state.preview_only then
		local success
		success,tick_result=pcall(layout.tick,layout,state)
		if not success then
			log("Planner preview failed: "..tostring(tick_result))
			state.preview_error={"mpp.preview_failed"}
			tick_result=false
		end
	elseif not debugadapter then
		tick_result = layout:tick(state)
	else
		local success
		success, tick_result = pcall(layout.tick, layout, state)
		if success == false then
			game.print(tick_result)
			tick_result = false
		end
	end

	if last_callback == tick_result then
		if debugadapter then
			table.remove(storage.tasks, 1)
		else
			error("Layout "..state.layout_choice.." step "..tostring(tick_result).." called itself again")
		end
	elseif tick_result == nil then
		if debugadapter then
			game.print(("Callback for layout %s after call %s has no result"):format(state.layout_choice, state._callback))
			table.remove(storage.tasks, 1)

			---@type PlayerData
			local player_data = storage.players[state.player.index]
			player_data.last_state = nil
			if state._preview_rectangle and state._preview_rectangle.valid then
				state._preview_rectangle.destroy()
			end
			mpp_util.update_undo_button(player_data)
		else
			error("Layout "..state.layout_choice.." missing a callback name")
		end
	elseif tick_result == false then
		if state.preview_only then
			preview.dispose_task(state)
			preview.complete(state)
			table.remove(storage.tasks,1)
			return
		end
		if state._from_preview and state.preview_error then
			local data=storage.players[state.player.index]
			preview.dispose_task(state)
			table.remove(storage.tasks,1)
			data.last_state=state._undo_state
			if data.preview and not state._preview_detached then
				data.preview.applying=false
				preview.invalidate(data,state.preview_error)
			end
			return
		end
		if not state._forced_applied then pole_connections.connect(state) end
		local player = state.player
		if state._obstacle_skipped and state._obstacle_skipped > 0 then
			player.print({"mpp.msg_obstacle_skipped",state._obstacle_skipped})
		end
		if state.blueprint then state.blueprint.clear() end
		if state.blueprint_inventory then state.blueprint_inventory.destroy() end
		if state._preview_rectangle and state._preview_rectangle.valid then
			state._preview_rectangle.destroy()
		end
		
		---@type PlayerData
		local player_data = storage.players[player.index]
		state._previous_state = nil
		state._undo_state = nil
		player_data.tick_expires = math.huge
		if debugadapter then
			player_data.last_state = state
		else
			player_data.last_state = train_station.copy_choices(state, {
				type = state.type,
				player = state.player,
				surface = state.surface,
				resource_count = #state.resources,
				coords = state.coords,
				layout_choice = state.layout_choice,
				_beacon_logistics = state._beacon_logistics,
				direction_choice = state.direction_choice,
				belts = state.belts,
				belt_choice = state.belt_choice,
				belt_quality_choice = state.belt_quality_choice,
				belt_merge_choice = state.belt_merge_choice,
				belt_load_min_choice = state.belt_load_min_choice,
				belt_load_max_choice = state.belt_load_max_choice,
				belt = state.belt_merge_choice and state.belt or nil,
				miner = state.belt_merge_choice and state.miner or nil,
				output_balance_choice = state.output_balance_choice,
				output_belt_count_choice = state.output_belt_count_choice,
				balanced_output_count = state.balanced_output_count,
				belt_planner_belts = state.belt_planner_belts,
				_preview_rectangle = state._preview_rectangle,
				_collected_ghosts = state._collected_ghosts,
				_deconstruction_orders = state._deconstruction_orders,
				avoid_obstacles_choice = state.avoid_obstacles_choice,
				avoid_cliffs_choice = state.avoid_cliffs_choice,
				avoid_water_choice = state.avoid_water_choice,
				cliff_mode_choice = state.cliff_mode_choice,
				terrain_mode_choice = state.terrain_mode_choice,
				remove_entities_choice = state.remove_entities_choice,
				remove_trees_choice = state.remove_trees_choice,
				remove_rocks_choice = state.remove_rocks_choice,
				fill_water_choice = state.fill_water_choice,
				fill_lava_choice = state.fill_lava_choice,
				fill_oil_ocean_choice = state.fill_oil_ocean_choice,
				fill_ice_choice=state.fill_ice_choice, fill_other_choice = state.fill_other_choice,
				_outlet_reserved = state._outlet_reserved or state._ore_filter_reserved,
				_render_objects = state._render_objects,
				_lane_info_rendering = state._lane_info_rendering,
			})
		end

		state.player.play_sound{path="utility/build_blueprint_large"}
		table.remove(storage.tasks, 1)
		mpp_util.update_undo_button(player_data)
		if state._from_preview then preview.applied(state) end
	elseif tick_result ~= true then
		state._callback = tick_result
	end
end

local batchable_preview_steps={process_grid=true,process_grid_convolution=true,layout_attempts=true}

function task_runner.mining_patch_task(state)
	-- These steps already have deterministic work budgets and usually finish
	-- well below a frame. Do not spend a full game tick on every small batch,
	-- or run the following unbounded routing/placement step in the same frame.
	local callback=state._callback
	local ranking=callback=="layout_attempts" and not state.debug_dump
	local batches=state.preview_only and (ranking or not state._apply_after_preview and batchable_preview_steps[callback]) and 4 or 1
	for _=1,batches do
		mining_patch_step(state)
		if storage.tasks[1]~=state or state._callback~=callback then break end
	end
end

---@param state BeltinatorState
function task_runner.belt_plan_task(state)
	return belt_planner.layout(state,true)
end

return task_runner
