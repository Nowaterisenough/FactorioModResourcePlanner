local util = require("util")
local current_version = require("mpp.version")
local conf = {}
local preview = require("mpp.preview")
local terrain = require("mpp.terrain")
local belt_load = require("mpp.belt_load")
local mining_output = require("mpp.mining_output")

---@alias FilteredEntityStatus
---| "auto_hidden" marked hidden automaticall
---| "user_hidden" marked hidden by user
---| false not hidden

---@class PlayerData
---@field quality_pickers boolean Show quality pickers
---@field advanced boolean Preserve in migrations
---@field blueprint_add_mode boolean Preserve in migrations
---@field entity_filtering_mode boolean Preserve in migrations
---@field gui PlayerGui
---@field blueprint_items LuaInventory Preserve in migrations
---@field choices PlayerChoices Preserve in migrations
---@field blueprints PlayerGuiBlueprints 
---@field last_state MinimumPreservedState? Preserve in migrations
---@field filtered_entities table<string, FilteredEntityStatus> string is of format "category:name"
---@field tick_expires integer When was gui closed, for undo button disabling
---@field selection_collection LuaEntity[] Selected resources
---@field preview table? Pending rendering-only plan
---@field input_mode "select"|"output"? Active cursor tool, independent of the layout choices
---@field selection_cache table<number, table<number, true>> Acceleration structure
---@field selection_render LuaRenderObject[] Selection overlay
---@field belt_planner_blueprint LuaItemStack?
---@field belt_planner_stack BeltPlannerSpecification[]
---@field belt_planner_direction defines.direction? World direction of the belt output target
---@field belt_cursor_direction defines.direction? Visible direction preserved when rebuilding the cursor blueprint

---@class PlayerChoices
---@field layout_choice string
---@field mining_layout_choice string
---@field mining_output_choice string
---@field blueprint_choice LuaItemStack? Currently selected blueprint (flow)
---@field direction_choice DirectionString
---@field miner_choice string
---@field miner_quality_choice string
---@field pole_choice string
---@field pole_quality_choice string
---@field lamp_choice boolean
---@field belt_choice string
---@field belt_quality_choice string
---@field space_belt_choice string
---@field space_belt_quality_choice string
---@field logistics_choice string
---@field logistics_quality_choice string
---@field terrain_mode_choice "avoid"|"fill"
---@field cliff_mode_choice "avoid"|"remove"
---@field space_landfill_choice string
---@field coverage_choice boolean
---@field start_choice boolean
---@field remove_entities_choice boolean
---@field remove_trees_choice boolean
---@field remove_rocks_choice boolean
---@field fill_ice_choice boolean
---@field fill_water_choice boolean
---@field fill_lava_choice boolean
---@field fill_oil_ocean_choice boolean
---@field fill_other_choice boolean
---@field pipes_enabled_choice boolean
---@field pipe_choice string
---@field pipe_quality_choice string
---@field module_choice string
---@field module_quality_choice string
---@field beacon_choice string
---@field beacon_quality_choice string
---@field beacon_module_choice string
---@field beacon_module_quality_choice string
---@field beacon_density_choice number Target towers affecting each drill; zero fills available space
---@field show_non_electric_miners_choice boolean
---@field force_pipe_placement_choice boolean
---@field print_debug_info_choice boolean
---@field statistics_choice boolean
---@field dumb_power_connectivity_choice boolean
---@field debugging_choice string Debugging only value
---@field ore_filtering_choice boolean
---@field ore_filter_resource_choice string
---@field balancer_choice boolean
---@field belt_planner_choice boolean
---@field output_balance_choice boolean
---@field output_belt_count_choice number
---@field output_station_choice boolean
---@field station_sync_choice boolean
---@field station_chest_choice string
---@field station_chest_quality_choice string
---@field station_inserter_choice string
---@field station_inserter_quality_choice string
---@field output_locomotive_count_choice number
---@field output_wagon_count_choice number
---@field output_loading_side_choice "single"|"double"
---@field belt_merge_choice boolean
---@field belt_load_min_choice number
---@field belt_load_max_choice number

---@class PlayerGui
---@field section table<MppSettingSections, LuaGuiElement>
---@field tables table<string, LuaGuiElement>
---@field selections table<string, LuaGuiElement>
---@field quality_toggle LuaGuiElement
---@field advanced_settings LuaGuiElement
---@field filtering_settings LuaGuiElement
---@field undo_button LuaGuiElement
---@field layout_dropdown LuaGuiElement
---@field beacon_density LuaGuiElement?
---@field beacon_arrangement LuaGuiElement?
---@field beacon_group LuaGuiElement?
---@field layout_values string[]
---@field unified boolean
---@field workflow_version integer
---@field oil_mode boolean
---@field settings_body LuaGuiElement
---@field ore_filter_resource LuaGuiElement
---@field ore_filter_resources string[]
---@field oil_settings_root LuaGuiElement
---@field blueprint_add_button LuaGuiElement
---@field blueprint_add_section LuaGuiElement
---@field blueprint_receptacle LuaGuiElement

---@class PlayerGuiBlueprints All subtables are indexed by blueprint's item number
---@field mapping table<number, LuaItemStack>
---@field flow table<number, LuaGuiElement> Root blueprint element
---@field button table<number, LuaGuiElement> Blueprint button toggle
---@field delete table<number, LuaGuiElement> Blueprint delete button
---@field cache table<number, EvaluatedBlueprint>
---@field original_id table<number, number> Inventory blueprint id to 

---Small hack have proper typing in all other places
---@type LuaGuiElement
local nil_element_placeholder = nil
---@type LuaInventory
local nil_inventory_placeholder = nil

---@type PlayerData
conf.default_config = {
	quality_pickers = false,
	advanced = false,
	entity_filtering_mode = false,
	blueprint_add_mode = false,
	blueprint_items = nil_inventory_placeholder,
	filtered_entities = {},
	tick_expires = 0,
	selection_collection = {},
	selection_render = {},
	selection_cache = {},
	belt_planner_stack = {},

	choices = {
		layout_choice = "simple",
		mining_layout_choice = "simple",
		mining_output_choice = "belt",
		direction_choice = "north",
		miner_choice = "electric-mining-drill",
		miner_quality_choice = "normal",
		pole_choice = "medium-electric-pole",
		pole_quality_choice = "normal",
		belt_choice = "transport-belt",
		belt_quality_choice = "normal",
		space_belt_choice = "se-space-transport-belt",
		space_belt_quality_choice = "normal",
		lamp_choice = false,
		lightning_rod_choice = false,
		lamp_entity_choice = "small-lamp",
		lamp_quality_choice = "normal",
		logistics_choice = "passive-provider-chest",
		logistics_quality_choice = "normal",
		terrain_mode_choice = "fill",
		cliff_mode_choice = "remove",
		space_landfill_choice = "se-space-platform-scaffold",
		coverage_choice = false,
		start_choice = false,
		remove_entities_choice = true,
		remove_trees_choice = true,
		remove_rocks_choice = true,
		fill_water_choice = true,
		fill_ice_choice = true,
		fill_lava_choice = true,
		fill_oil_ocean_choice = true,
		fill_other_choice = false,
		pipes_enabled_choice = true,
		pipe_choice = "pipe",
		pipe_quality_choice = "normal",
		equipment_modules = {},
		module_choice = "none",
		module_quality_choice = "normal",
		beacon_choice = "none",
		beacon_quality_choice = "normal",
		beacon_module_choice = "speed-module-3",
		beacon_module_quality_choice = "normal",
		beacon_density_choice = 4,
		blueprint_choice = nil,
		dumb_power_connectivity_choice = false,
		debugging_choice = "none",
		ore_filtering_choice = false,
		ore_filter_resource_choice = "none",
		belt_planner_choice = false,
		output_balance_choice = false,
		output_belt_count_choice = 8,
		output_station_choice = false,
		station_sync_choice = false,
		oil_output_station_choice = false,
		station_chest_choice = "steel-chest",
		station_chest_quality_choice = "normal",
		station_inserter_choice = "bulk-inserter",
		station_inserter_quality_choice = "normal",
		output_locomotive_count_choice = 2,
		output_wagon_count_choice = 4,
		output_rear_count_choice = 1,
		output_loading_side_choice = "double",
		belt_merge_choice = false,
		belt_load_min_choice = 0.8,
		belt_load_max_choice = 1,
		balancer_choice = false,

		-- non layout/convienence/advanced settings
		show_non_electric_miners_choice = false,
		force_pipe_placement_choice = false,
		print_debug_info_choice = false,
		statistics_choice = true,
	},

	gui = {
		section = {},
		tables = {},
		selections = {},
		advanced_settings = nil_element_placeholder,
		filtering_settings = nil_element_placeholder,
		blueprint_add_button = nil_element_placeholder,
		blueprint_add_section = nil_element_placeholder,
		blueprint_receptacle = nil_element_placeholder,
		layout_dropdown = nil_element_placeholder,
		quality_toggle = nil_element_placeholder,
		undo_button = nil_element_placeholder,
	},

	blueprints = {
		mapping = {},
		cache = {},
		flow = {},
		button = {},
		delete = {},
		original_id = {},
	}
}

local function pass_same_type(old, new)
	if type(old) == type(new) then
		return old
	end
	return new
end

function conf.migrate_statistics_choice(choices)
	if choices.statistics_choice == nil then
		if choices.print_placement_info_choice ~= nil or choices.display_lane_filling_choice ~= nil then
			choices.statistics_choice = choices.print_placement_info_choice == true or choices.display_lane_filling_choice == true
		else
			choices.statistics_choice = conf.default_config.choices.statistics_choice
		end
	end
	choices.print_placement_info_choice = nil
	choices.display_lane_filling_choice = nil
end

function conf.migrate_terrain_choices(choices)
	if choices.cliff_mode_choice == nil then
		choices.cliff_mode_choice = terrain.avoid_cliffs(choices) and "avoid" or "remove"
	end
	if choices.terrain_mode_choice == nil then
		choices.terrain_mode_choice = terrain.avoid_tiles(choices) and "avoid" or "fill"
	end
	if choices.remove_entities_choice == nil then
		choices.remove_entities_choice = not terrain.retain_entities(choices)
	end
	if choices.fill_ice_choice==nil then choices.fill_ice_choice=choices.fill_water_choice end
	for _, setting in ipairs(terrain.tile_choices) do
		if choices[setting] == nil then choices[setting] = choices.terrain_mode_choice == "fill" end
	end
	for _, setting in ipairs{"remove_trees_choice", "remove_rocks_choice"} do
		if choices[setting] == nil then choices[setting] = choices.remove_entities_choice end
	end
	choices.deconstruction_choice = nil
	choices.avoid_cliffs_choice = nil
	choices.avoid_water_choice = nil
	choices.avoid_obstacles_choice = nil
	choices.landfill_choice = nil
end

---quality choices
local quality_settings = {
	"miner_quality",
	"belt_quality",
	"space_belt_quality",
	"pole_quality",
	"logistics_quality",
	"station_chest_quality",
	"station_inserter_quality",
	"module_quality",
	"beacon_quality",
	"beacon_module_quality",
	"pipe_quality",
}

---@param player LuaPlayer
---@return List<string>
function conf.get_locked_qualities(player)
	local force = player.force
	local locked_qualities = List()
	for name, quality in pairs(prototypes.quality) do
		if quality.hidden then goto skip_quality end
		if force.is_quality_unlocked(quality) then goto skip_quality end
		locked_qualities:push(name)
		::skip_quality::
	end
	return locked_qualities
end

function conf.update_player_data(player_index)
	---@type PlayerData
	local old_config = storage.players[player_index]
	local new_config = table.deepcopy(conf.default_config) --[[@as PlayerData]]

	new_config.quality_pickers = pass_same_type(old_config.quality_pickers, new_config.quality_pickers)
	new_config.advanced = pass_same_type(old_config.advanced, new_config.advanced)
	new_config.blueprint_add_mode = pass_same_type(old_config.blueprint_add_mode, new_config.blueprint_add_mode)
	new_config.blueprint_items = old_config.blueprint_items or game.create_inventory(1)
	new_config.last_state = old_config.last_state
	new_config.oil_settings = old_config.oil_settings
	if new_config.oil_settings then new_config.oil_settings.gui = {selections = {}} end
	new_config.filtered_entities = old_config.filtered_entities or new_config.filtered_entities
	-- new_config.selection_render = old_config.selection_render
	-- new_config.selection_cache = old_config.selection_cache
	-- new_config.selection_collection = old_config.selection_collection
	
	for _, quality_name in pairs(conf.get_locked_qualities(game.get_player(player_index) --[[@as LuaPlayer]])) do
		for _, quality_setting in pairs(quality_settings) do
			local concat = quality_setting..":"..quality_name
			if new_config.filtered_entities[concat] == nil then
				new_config.filtered_entities[concat] = "auto_hidden"
			end
		end
	end

	local old_choices = old_config.choices or {}
	mining_output.migrate(old_choices)
	old_choices.output_rear_count_choice = old_choices.output_rear_count_choice or 0
	conf.migrate_statistics_choice(old_choices)
	conf.migrate_terrain_choices(old_choices)
	belt_load.migrate_choices(old_choices)
	for key, new_choice in pairs(new_config.choices) do
		new_config.choices[key] = pass_same_type(old_choices[key], new_choice)
	end
	new_config.choices.statistics_choice = old_choices.statistics_choice

	storage.players[player_index] = new_config
end

function conf.update_player_quality_data(player_index)
	local player_data = storage.players[player_index]
	mining_output.migrate(player_data.choices)
	conf.migrate_statistics_choice(player_data.choices)
	conf.migrate_terrain_choices(player_data.choices)
	belt_load.migrate_choices(player_data.choices)
	if player_data.last_state then
		conf.migrate_statistics_choice(player_data.last_state)
		conf.migrate_terrain_choices(player_data.last_state)
		belt_load.migrate_choices(player_data.last_state)
	end
	local filtered_entities = player_data.filtered_entities
	for _, quality_name in pairs(conf.get_locked_qualities(game.get_player(player_index) --[[@as LuaPlayer]])) do
		for _, quality_setting in pairs(quality_settings) do
			local concat = quality_setting..":"..quality_name
			if filtered_entities[concat] == nil then
				filtered_entities[concat] = "auto_hidden"
			end
		end
	end
	
	local choices = player_data.choices
	local quality_prototypes = prototypes.quality
	for _, setting in ipairs(quality_settings) do
		local setting_name = setting.."_choice"
		local choice = choices[setting_name]
		if quality_prototypes[choice] == nil then
			choices[setting_name] = "normal"
		end
	end
end

function conf.initialize_storage()
	storage.players = {}
	---@type State[]
	storage.tasks = {}
	storage.immediate_tasks = {}
	storage.version = current_version
	conf.initialize_deconstruction_filter()

	for _, player in pairs(game.players) do
		conf.initialize_global(player.index)
	end
end

---@param player_index number
function conf.initialize_global(player_index)
	local old_data = storage.players[player_index]
	local new_data = table.deepcopy(conf.default_config) --[[@as PlayerData]]
	storage.players[player_index] = new_data
	
	for _, quality_name in pairs(conf.get_locked_qualities(game.get_player(player_index) --[[@as LuaPlayer]])) do
		for _, quality_setting in pairs(quality_settings) do
			local concat = quality_setting..":"..quality_name
			if old_data and old_data.filtered_entities[concat] == true then
				new_data.filtered_entities[concat] = "user_hidden"
			else
				new_data.filtered_entities[concat] = "auto_hidden"
			end
		end
	end
	
	if old_data and old_data.blueprint_items then
		new_data.blueprint_items = old_data.blueprint_items
	else
		new_data.blueprint_items = game.create_inventory(1)
	end
end

---@param force LuaForce
---@param qualities string[]
function conf.unhide_qualities_for_force(force, qualities)
	local game_players = game.players
	for index, player_data in pairs(storage.players) do
		local player = game_players[index]
		if player.force ~= force then goto skip_player end
		local filtered_entities = player_data.filtered_entities
		for _, quality_setting in pairs(quality_settings) do
			for _, quality_name in ipairs(qualities) do
				local concat = quality_setting..":"..quality_name
				if filtered_entities[concat] == "auto_hidden" then
					filtered_entities[concat] = false
				end
			end
		end
		::skip_player::
	end
end

function conf.initialize_deconstruction_filter()
	if storage.script_inventory then
		storage.script_inventory.destroy()
	end

	---@type LuaInventory
	local inventory = game.create_inventory(2)
	do
		---@type LuaItemStack
		local basic = inventory[1]
		basic.set_stack("deconstruction-planner")
		basic.tile_selection_mode = defines.deconstruction_item.tile_selection_mode.never
	end

	do
		---@type LuaItemStack
		local ghosts = inventory[2]
		ghosts.set_stack("deconstruction-planner")
		ghosts.entity_filter_mode = defines.deconstruction_item.entity_filter_mode.whitelist
		ghosts.entity_filters = {"entity-ghost", "tile-ghost"}
	end

	storage.script_inventory = inventory
end

script.on_event(defines.events.on_player_created, function(e)
	---@cast e EventData.on_player_created
	conf.initialize_global(e.player_index)
end)

script.on_event(defines.events.on_player_removed, function(e)
	---@cast e EventData.on_player_removed
	preview.remove_player(e.player_index)
	local data = storage.players[e.player_index]
	if data and data.blueprint_items and data.blueprint_items.valid then
		data.blueprint_items.destroy()
	end
	storage.players[e.player_index] = nil
end)

return conf
