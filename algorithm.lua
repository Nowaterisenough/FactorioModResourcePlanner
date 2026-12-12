local lightning_rods = require("mpp.lightning_rods")
local mining_output = require("mpp.mining_output")
local ore_filter = require("mpp.ore_filter")
local enums = require("mpp.enums")
local mpp_util = require("mpp.mpp_util")
local compatibility = require("mpp.compatibility")
local oil_config = require("oil.config")
local common = require("layouts.common")
local beacons = require("mpp.beacons")
local belt_capacity = require("mpp.belt_capacity")

local floor, ceil = math.floor, math.ceil
local min, max = math.min, math.max
local table_insert = table.insert

local algorithm = {}

---@type table<string, Layout>
local layouts = {}
algorithm.layouts = layouts
local function require_layout(layout)
	layouts[layout] = require("layouts."..layout)
	layouts[#layouts+1] = layouts[layout]
end
require_layout("simple")
require_layout("compact")
require_layout("super_compact")
require_layout("sparse")
require_layout("pipe")
-- Keep the original task IDs so existing saves can resume their builds.
layouts.logistics = require("layouts.logistics")
layouts.compact_logistics = require("layouts.compact_logistics")
layouts.sparse_logistics = require("layouts.sparse_logistics")
for _,base in ipairs{layouts.simple,layouts.pipe} do
	local chests = table.deepcopy(base)
	chests.name = mining_output.layout{layout_choice=base.name,mining_output_choice="chest"}
	chests.restrictions.belt_available=false
	chests.restrictions.uses_underground_belts=false
	chests.restrictions.belt_merging_available=false
	chests.restrictions.belt_planner_available=false
	chests.restrictions.lane_filling_info_available=false
	chests.restrictions.logistics_available=true
	chests.prepare_belt_layout=layouts.logistics.prepare_belt_layout
	chests.finish=layouts.logistics.finish
	layouts[chests.name]=chests
end
require_layout("direct_train")
require_layout("blueprints")
require_layout("oil")
layouts.beacon_rows = require("layouts.beacon_rows")
layouts.capacity_rows = require("layouts.capacity_rows")

function algorithm.get_mining_layout(player_data)
	local choices = player_data.choices
	local name = choices.layout_choice == "oil" and choices.mining_layout_choice or choices.layout_choice
	return name ~= "oil" and layouts[mining_output.arrangement(name)] or layouts.simple
end

function algorithm.select_miner(player_data,name)
	local choices=player_data.choices
	local layout=algorithm.get_mining_layout(player_data)
	local miner=mpp_util.miner_struct(name)
	if not layout.restrictions.miner_available or common.is_miner_restricted(miner,layout.restrictions)
		or not layout:restriction_miner(miner) then
		for _,candidate in ipairs{layouts.compact,layouts.simple,layouts.sparse} do
			if not common.is_miner_restricted(miner,candidate.restrictions) and candidate:restriction_miner(miner) then
				layout=candidate; break
			end
		end
	end
	choices.miner_choice=name
	choices.layout_choice=layout.name
	choices.mining_layout_choice=layout.name
end

---@alias TaskType
---| "layout"
---| "belt_planner"

---@class TaskState
---@field type TaskType
---@field direction_choice string
---@field player LuaPlayer
---@field surface LuaSurface
---@field coords Coords

---@class MinimumPreservedState : TaskState
---@field layout_choice string
---@field resources LuaEntity[] Filtered resources
---@field belts BaseBeltSpecification[]
---@field belt_planner_belts BeltPlannerSpecification
---@field belt_choice string
---@field _previous_state MinimumPreservedState?
---@field _collected_ghosts LuaEntity[]
---@field _preview_rectangle? LuaRenderObject LuaRendering.draw_rectangle
---@field _lane_info_rendering LuaRenderObject[]
---@field _render_objects List<LuaRenderObject> LuaRendering objects

---@class State : MinimumPreservedState
---@field _callback string -- callback to be used in the tick
---@field tick number
---@field is_space boolean
---@field resource_tiles GridTile
---@field found_resources LuaEntity[] Resource name -> resource category mapping
---@field resource_counts {name: string, count: number}[] Highest count resource first
---@field requires_fluid boolean
---@field mod_version string
---@field performance_scaling number
---
---@field layout_choice string
---@field direction_choice string
---@field miner_choice string
---@field miner_quality_choice string
---@field pole_choice string
---@field pole_quality_choice string
---@field belt_choice string Belt name
---@field belt_quality_choice string
---@field space_belt_choice string
---@field space_belt_quality_choice string
---@field lamp_choice boolean Lamp placement
---@field coverage_choice boolean
---@field logistics_choice string
---@field logistics_quality_choice string
---@field terrain_mode_choice "avoid"|"fill"
---@field cliff_mode_choice "avoid"|"remove"
---@field space_landfill_choice string
---@field start_choice boolean
---@field remove_entities_choice boolean
---@field pipe_choice string
---@field pipe_quality_choice string
---@field module_choice string
---@field module_quality_choice string
---@field force_pipe_placement_choice boolean
---@field statistics_choice boolean
---@field ore_filtering_choice boolean
---@field ore_filtering_selected string?
---@field belt_planner_choice boolean
---@field belt_merge_choice boolean
---@field balancer_choice boolean
---
---@field grid Grid
---@field convolution_cache GridTile[]
---@field deconstruct_specification DeconstructSpecification
---@field miner MinerStruct
---@field pole PoleStruct
---@field belt BeltStruct
---@field blueprint_choice LuaGuiElement
---@field blueprint_inventory LuaInventory
---@field blueprint LuaItemStack
---@field cache EvaluatedBlueprint

--- Return value for layout callbacks
--- string	- name of next callback
--- true	- repeat the current callback
--- false	- job is finished
---@alias CallbackState string|boolean

---@param event EventData.on_player_selected_area
---@return State|nil
---@return LocalisedString error status
local function create_state(event)
	---@diagnostic disable-next-line: missing-fields
	local state = {} --[[@as State]]
	state.type = "layout"
	state._callback = "start"
	state.tick = 0
	state.mod_version = script.active_mods["resource-planner"]
	state._preview_rectangle = nil
	state._collected_ghosts = {}
	state._deconstruction_orders = {}
	state.preview_only = event.preview_only == true
	state.preview_revision = event.preview_revision
	state._force_build_mode = event.force_build_mode
	state.belt_target = event.belt_target and util.copy(event.belt_target)
	state._preview_specs = state.preview_only and {} or nil
	state._render_objects = List()
	state._lane_info_rendering = {}
	state.performance_scaling = max(0.01, settings.global["mpp-performance-scaling"].value --[[@as number]])

	---@type PlayerData
	local player_data = storage.players[event.player_index]

	-- game state properties
	state.surface = event.surface
	state.is_space = compatibility.is_space(event.surface.index)
	state.player = game.get_player(event.player_index)

	-- fill in player option properties
	local player_choices = player_data.choices
	belt_capacity.migrate_choices(player_choices)
	for k, v in pairs(player_choices) do
		state[k] = util.copy(v)
	end
	if state.lightning_rod_choice then state.lightning_rod_choice=lightning_rods.available(state.surface) end
	state.layout_choice=mining_output.layout(state)
	if mining_output.local_collection(state) then
		state.belt_merge_choice,state.belt_planner_choice=false,false
		state.output_station_choice,state.output_balance_choice=false,false
		state.belt_target=nil
	end
	local layout = layouts[state.layout_choice]
	if state.belt_merge_choice and layout.restrictions.belt_merging_available
		and not belt_capacity.valid_range(belt_capacity.ratios(state)) then
		return nil,{"mpp.belt_load_invalid"}
	end
	if beacons.enabled(state) then
		state._mining_layout_choice = state.layout_choice
		state._beacon_logistics = layout.restrictions.logistics_available
		state.layout_choice = "beacon_rows"
		if state._beacon_logistics then state.belt_planner_choice=false end
	end
	if layout.restrictions.pole_available and state.pole_choice ~= "none" and state.pole_choice ~= "zero_gap" then
		local pole = mpp_util.pole_struct(state.pole_choice, state.pole_quality_choice)
		if common.is_pole_restricted(pole, layout.restrictions) then
			state.pole_choice = layout.defaults.pole
			if not state.preview_only then
				state.player.print({"mpp.msg_mining_pole_fallback", prototypes.entity[state.pole_choice].localised_name})
			end
		end
	end

	if state.is_space then
		if prototypes.entity["se-space-pipe"] then
			state.pipe_choice = "se-space-pipe"
		else
			state.pipe_choice = "none"
		end

		state.belt_choice = state.space_belt_choice
		state.belt_quality_choice = state.space_belt_quality_choice
	end

	-- Keep the player's pipe type and quality for the next time piping is enabled.
	if state.layout_choice~="oil" and state.pipes_enabled_choice==false then state.pipe_choice="none" end

	state.debug_dump = mpp_util.get_dump_state(event.player_index)

	if state.layout_choice == "blueprints" then
		local blueprint = player_data.choices.blueprint_choice
		if blueprint == nil then
			return nil, {"mpp.msg_unselected_blueprint"}
		end
		-- state.blueprint_inventory = game.create_inventory(1)
		-- state.blueprint = state.blueprint_inventory.find_empty_stack()
		-- state.blueprint.set_stack(blueprint)
		state.cache = player_data.blueprints.cache[blueprint.item_number]
		state.miner_choice = state.cache.miner_name
	end

	return state
end

---Filters resource entity list and returns patch coordinates and size
---@param entities LuaEntity[]
---@param available_resource_categories table<string, true>
---@return Coords @bounds of found resources
---@return LuaEntity[] @Filtered entities
---@return table<string, string> @key:resource name; value:resource category
---@return {name: string, count: number}[] @resource counts table
local function process_entities(entities, available_resource_categories, resource_filter, positions)
	local filtered, found_resources, counts, eligible = List(), {}, {}, {}
	local x1, y1 = math.huge, math.huge
	local x2, y2 = -math.huge, -math.huge
	local _, cached_resource_categories = enums.get_available_miners()
	for _, entity in pairs(entities) do
		local name = entity.name
		if not found_resources[name] then
			local category = entity.prototype.resource_category
			found_resources[name] = category
			eligible[name] = available_resource_categories[category]
				and (resource_filter ~= nil or cached_resource_categories[category] and enums.is_solid_resource(name))
		end
		if eligible[name] and (not resource_filter or resource_filter(entity)) then
			counts[name] = 1 + (counts[name] or 0)
			local index = #filtered+1
			filtered[index] = entity
			local position = entity.position
			local x, y = position.x, position.y
			if positions then positions.x[index],positions.y[index]=x,y end
			if x < x1 then x1 = x end
			if y < y1 then y1 = y end
			if x2 < x then x2 = x end
			if y2 < y then y2 = y end
		end
	end

	local resource_counts = {}
	for k, v in pairs(counts) do table.insert(resource_counts, {name=k, count=v}) end
	table.sort(resource_counts, function(a, b) return a.count > b.count end)

	local coords = {
		x1 = x1, y1 = y1, x2 = x2, y2 = y2,
		ix1 = floor(x1), iy1 = floor(y1),
		ix2 = ceil(x2), iy2 = ceil(y2),
		gx = x1 - 1, gy = y1 - 1,
	}
	coords.w, coords.h = coords.ix2 - coords.ix1, coords.iy2 - coords.iy1
	return coords, filtered, found_resources, resource_counts
end

---@param player_data PlayerData
---@return table<string, true>
local function get_miner_categories(player_data)
	local layout = layouts[player_data.choices.layout_choice]
	if layout.get_resource_categories then
		return layout:get_resource_categories(player_data)
	elseif player_data.choices.layout_choice == "blueprints" then
		local item=player_data.choices.blueprint_choice
		local bp=item and item.valid and item.valid_for_read and player_data.blueprints.cache[item.item_number]
		return bp and bp:get_resource_categories() or {}
	else
		local miner=prototypes.entity[player_data.choices.miner_choice]
		return miner and miner.resource_categories or {}
	end
end

function algorithm.select_resource_layout(player_data, entities)
	local fluid, solid = false, false
	for _, entity in pairs(entities) do
		if entity.valid and entity.type == "resource" then
			if oil_config.is_fluid_resource(entity) then fluid = true else solid = true end
		end
	end
	local choices = player_data.choices
	if fluid and not solid and choices.layout_choice ~= "oil" then
		choices.mining_layout_choice = choices.layout_choice
		choices.layout_choice = "oil"
		algorithm.clear_selection(player_data)
		return true
	elseif solid and not fluid and choices.layout_choice == "oil" then
		local previous = choices.mining_layout_choice
		choices.layout_choice = layouts[previous] and previous ~= "oil" and previous or "simple"
		algorithm.clear_selection(player_data)
		return true
	end
	return false
end

---@param resources LuaEntity[]
---@param cache table<number, table<number, true>>
---@return LuaEntity[]
local function find_new_resources(resources, cache)
	local new = {}
	for _, resource in pairs(resources) do
		local pos = resource.position
		local x, y = floor(pos.x), floor(pos.y)
		local row = cache[y]
		if row == nil then
			cache[y] = {[x] = true}
			table_insert(new, resource)
		elseif row[x] == nil then
			row[x] = true
			table_insert(new, resource)
		end
	end
	return new
end

--- Algorithm hook
--- Returns nil if it fails
---@param event EventData.on_player_selected_area
function algorithm.on_player_selected_area(event)
	local player = game.get_player(event.player_index)
	---@type PlayerData
	local player_data = storage.players[event.player_index]
	local state, err = create_state(event)
	if not state then return nil, err end
	local layout = layouts[state.layout_choice]

	if layout.restrictions.miner_available and state.miner_choice == "none" then
		return nil, {"mpp.msg_miner_err_3"}
	end

	local direction = state.direction_choice
	local collected_resources = event.entities
	if not state.preview_only then
		collected_resources = player_data.selection_collection
		local new = find_new_resources(event.entities, player_data.selection_cache)
		for _, resource in pairs(new) do table_insert(collected_resources, resource) end
		algorithm.clear_selection(player_data)
	end

	local layout_categories = get_miner_categories(player_data)
	if state.preview_only and layout.restrictions.belt_planner_available and state.layout_choice~="blueprints"
		and not state._force_build_mode and not state.lightning_rod_choice then
		state._resource_positions={x={},y={}}
	end
	local coords, filtered, found_resources, resource_counts = process_entities(collected_resources, layout_categories,
		layout.resource_filter, state._resource_positions)
	state.coords = coords
	coords.is_horizontal = direction == "east" or direction == "west"
	coords.is_vertical = not coords.is_horizontal
	state.resources = filtered
	state.found_resources = found_resources
	state.requires_fluid = false
	state.resource_counts = resource_counts

	if #state.resources == 0 then
		if state.layout_choice == "oil" then return nil, {"mpp-oil.msg_no_patches"} end
		for resource, category in pairs(state.found_resources) do
			if not layout_categories[category] then
				local miner_name = prototypes.entity[state.miner_choice].localised_name
				local resource_name = prototypes.entity[resource].localised_name
				return nil, {"", {"mpp.msg_miner_err_2_1"}, " \"", miner_name, "\" ", {"mpp.msg_miner_err_2_2"}, " \"", resource_name, "\""}
			end
		end

		return nil, {"mpp.msg_miner_err_0"}
	end

	local filter_ok, filter_error = ore_filter.select(state)
	if not filter_ok then return nil, filter_error end
	state.ore_filter_with_splitters = state.ore_filtering_choice and layout.restrictions.belt_available
		and not layout.restrictions.logistics_available

	if state.ore_filtering_selected then
		local proto = prototypes.entity[state.ore_filtering_selected]
		state.requires_fluid = not not proto.mineable_properties.required_fluid
	else
		for _, t in pairs(resource_counts) do
			local proto = prototypes.entity[t.name]
			if proto.mineable_properties.required_fluid then
				state.requires_fluid = true
				break
			end
		end
	end

	if state.requires_fluid and not player.force.mining_with_fluid then
		return nil, {"cant-build-reason.mining-with-fluid-not-available"}
	end

	local validation_layout = layouts[state._mining_layout_choice or state.layout_choice]
	local validation_result, error = validation_layout:validate(state)
	if not validation_result then return nil, error end

	if not state.preview_only and player_data.last_state then
		-- Each applied selection is independent, even when its bounds overlap.
		-- Retire only the old overlays; ghosts and demolition orders need Undo.
		algorithm.on_gui_close(player_data)
		player_data.last_state = nil
	end

	layout:initialize(state)

	-- "Progress" bar
	local c = state.coords
	state._preview_rectangle = rendering.draw_rectangle{
		surface=state.surface,
		left_top={state.coords.ix1, state.coords.iy1},
		right_bottom={state.coords.ix1 + c.w, state.coords.iy1 + c.h},
		filled=false, color={0, 0.8, 0.3, 1},
		width = 8,
		draw_on_ground = true,
		players={state.player},
	}

	return state
end

function algorithm.on_player_alt_selected_area(event)
	---@type PlayerData
	local player_data = storage.players[event.player_index]

	local selection_collection = player_data.selection_collection
	local selection_render = player_data.selection_render

	local layout_categories = get_miner_categories(player_data)

	local layout = layouts[player_data.choices.layout_choice]
	local coords, filtered, found_resources, resource_counts = process_entities(event.entities, layout_categories, layout.resource_filter)

	local new = find_new_resources(filtered, player_data.selection_cache)

	for _, resource in pairs(new) do
		local pos = resource.position
		local square = rendering.draw_rectangle{
			left_top = {pos.x-.5, pos.y-.5},
			right_bottom = {pos.x+.5, pos.y+.5},
			color = {0, 0, 0.3, .3},
			players = {event.player_index},
			surface = event.surface,
			filled = true,
			draw_on_ground = true,
		}
		table_insert(selection_render, square)
		table_insert(selection_collection, resource)
	end

end

---Sets renderables timeout
---@param player_data PlayerData
function algorithm.on_gui_open(player_data)
	local last_state = player_data.last_state
	if last_state == nil or last_state._render_objects == nil then return end

	local ttl = mpp_util.get_display_duration(last_state.player.index)
	if ttl > 0 then
		for _, renderObject in ipairs(last_state._render_objects) do
			if renderObject.valid then
				renderObject.time_to_live = 0
			end
		end
	end
end

---Sets renderables timeout
---@param player_data PlayerData
function algorithm.on_gui_close(player_data)
	local last_state = player_data.last_state
	if last_state == nil or last_state._render_objects == nil then return end

	local ttl = mpp_util.get_display_duration(last_state.player.index)
	if ttl > 0 then
		for _, renderObject in ipairs(last_state._render_objects) do
			if renderObject.valid then
				renderObject.time_to_live = ttl
			end
		end
	else
		for _, renderObject in ipairs(last_state._render_objects) do
			if renderObject.valid then
				renderObject.destroy()
			end
		end
	end
end

---@param player_data PlayerData
function algorithm.cleanup_last_state(player_data)
	local state = player_data.last_state
	if not state then return end

	local force, ply = state.player.force, state.player
	for _, entity in pairs(state._deconstruction_orders or {}) do
		if entity.valid then entity.cancel_deconstruction(force, ply) end
	end
	
	if type(state._collected_ghosts) == "table" then
		for _, ghost in pairs(state._collected_ghosts) do
			if ghost.valid and (ghost.type == "entity-ghost" or ghost.type == "tile-ghost") then
				ghost.order_deconstruction(force, ply)
			end
		end
		state._collected_ghosts = {}
	end

	if type(state._render_objects) == "table" then
		for _, renderObject in ipairs(state._render_objects) do
			if renderObject.valid then
				renderObject.destroy()
			end
		end
		state._render_objects = List()
	end

	if state._preview_rectangle and state._preview_rectangle.valid then
		state._preview_rectangle.destroy()
	end
	mpp_util.update_undo_button(player_data)

	player_data.last_state = nil
end

---@param player_data PlayerData
function algorithm.clear_selection(player_data)
	for k, renderObject in pairs(player_data.selection_render or {}) do
		-- rendering.destroy(v)
		if renderObject.valid then
			renderObject.destroy()
		end
	end
	player_data.selection_render = {}
	player_data.selection_collection = {}
	player_data.selection_cache = {}
end

return algorithm
