local mining_output = require("mpp.mining_output")
local equipment = require("gui.equipment")
local summary = require("gui.summary")
local algorithm = require("algorithm")
local mpp_util = require("mpp.mpp_util")
local blueprint_meta = require("mpp.blueprintmeta")
local compatibility = require("mpp.compatibility")
local input_mode = require("mpp.input_mode")
local oil_config = require("oil.config")
local preview = require("mpp.preview")
local beacons = require("mpp.beacons")
local output_balancer = require("mpp.output_balancer")
local belt_planner = require("mpp.belt_planner")
local train_station = require("mpp.train_station")
local conf = require("configuration")
local belt_capacity = require("mpp.belt_capacity")
local fill_warnings = require("mpp.fill_warnings")

local layouts = algorithm.layouts

local gui = {}
local workflow_version = 41

local direction_sprites = {
	north = "virtual-signal/up-arrow",
	east = "virtual-signal/right-arrow",
	south = "virtual-signal/down-arrow",
	west = "virtual-signal/left-arrow",
}

--[[
	tag explanations:
	mpp_action - a choice between several settings for a "*_choice"
	mpp_toggle - a toggle for a boolean "*_choice"
]]

---@alias MppTagAction
---| "mpp_action"
---| "mpp_toggle"
---| "mpp_terrain_mode"
---| "mpp_blueprint_add_mode"
---| "mpp_blueprint_receptacle"
---| "mpp_fake_blueprint_button"
---| "mpp_delete_blueprint_button"
---| "mpp_drop_down"
---| "mpp_undo"

---@alias MppSettingSections
---| "layout"
---| "direction"
---| "miner"
---| "miner_quality"
---| "belt"
---| "belt_quality"
---| "space_belt"
---| "space_belt_quality"
---| "logistics"
---| "logistics_quality"
---| "pole"
---| "pole_quality"
---| "misc"
---| "debugging"

---@type table<MppSettingSections, true>
local entity_sections = {
	miner = true,
	belt=true,
	space_belt=true,
	logistics=true,
	pole=true,
	pipe=true,
	beacon=true,
}

---@class SettingValueEntry
---@field type string|nil Button type
---@field value string Value name
---@field tooltip LocalisedString
---@field caption LocalisedString?
---@field caption_width integer?
---@field icon SpritePath
---@field icon_enabled SpritePath?
---@field order string?
---@field sort number[]?
---@field default number? For "drop-down" element
---@field refresh boolean? Update selections when clicked?
---@field filterable boolean? Can entity be hidden
---@field disabled boolean? Is button disabled
---@field no_quality boolean? Don't show quality badge
---@field shown_quality string? Override the section's quality badge for this entry

---@class SettingValueEntryPrototype : SettingValueEntry
---@field action "mpp_prototype" Action tag override
---@field elem_type string
---@field elem_filters PrototypeFilter?
---@field elem_value string?|table?

---@class TagsSimpleChoiceButton
---@field value string
---@field default string
---@field mpp_filterable boolean

---@class SettingSectionCreateOptions
---@field direction? GuiDirection
---@field column_count? number
---@field caption? LocalisedString
---@field secondary? boolean

---Creates a setting section (label + table)
---Can be hidden
---@param player_data PlayerData
---@param root any
---@param name MppSettingSections
---@param opts? SettingSectionCreateOptions
---@return LuaGuiElement
---@return LuaGuiElement
---@return LuaGuiElement?
local function create_setting_section(player_data, root, name, opts)
	opts = opts or {}
	local section = root.add{type="flow", direction="vertical", style="mpp_section"}
	if opts.secondary then
		section.style.natural_width = 0
		section.style.horizontally_stretchable = true
	end
	player_data.gui.section[name] = section
	section.add{type="label", name="section_label", style="subheader_caption_label", visible=not opts.secondary, caption=opts.caption or {"mpp.settings_"..name.."_label"}}
	local row = section.add{type="flow", name="selection_row", direction="vertical"}
	row.style.vertical_spacing = 2
	local table_root = row.add{
		type="table",
		direction=opts.direction or "horizontal",
		style="filter_slot_table",
		column_count=opts.column_count or 6,
	}
	player_data.gui.tables[name] = table_root
	
	return table_root, section
end

local function style_helper_selection(check)
	if check then return "yellow_slot_button" end
	return "slot_button"
end

local function setting_toggle_icon(name, enabled)
	return "mpp_setting_"..name..(enabled and "_enabled" or "_disabled")
end

local function style_helper_blueprint_toggle(check)
	return check and "mpp_blueprint_mode_button_active" or "mpp_blueprint_mode_button"
end

---@param player_data PlayerData
local function helper_undo_available(player_data)
	return player_data.last_state and #player_data.last_state._collected_ghosts > 0
end

---@class SettingSelectorOptions
---@field style_func? fun(bool, bool): string first param to check if is currently selected, second param if is filtered
---@field shown_quality? string Adds quality badge on the icon
---@field alternate_visibility? true Don't show the eye if setting is filtered
---@field optional? boolean Clicking the active choice or right-clicking disables the equipment
---@field icon_only? boolean Use equipment-style buttons without preference captions

---@param player_data PlayerData global player GUI reference object
---@param root LuaGuiElement
---@param action_type string Default action tag
---@param action MppSettingSections
---@param values (SettingValueEntry | SettingValueEntryPrototype)[]
---@param opts? SettingSelectorOptions
local function create_setting_selector(player_data, root, action_type, action, values, opts)
	opts = opts or {}
	local action_class = {}
	player_data.gui.selections[action] = action_class
	root.clear()
	local selected = player_data.choices[action.."_choice"]
	if #values == 0 then
		root.add{type="label", caption={"mpp.label_no_available_choices"}}
		return
	end

	local style_helper = opts.style_func or style_helper_selection
	
	for _, value in ipairs(values) do

		local is_filtered = mpp_util.get_entity_hidden(player_data, action, value.value)
		if not player_data.entity_filtering_mode and is_filtered then
			goto continue
		end

		local action_type_override = value.action or action_type
		local toggle_value = action_type == "mpp_toggle" and player_data.choices[value.value.."_choice"]
		local style_check = value.value == selected or toggle_value
		if value.selected ~= nil then style_check = value.selected end
		local button_root = root
		if action == "misc" and value.type ~= "choose-elem-button" and not opts.icon_only then
			local checked = toggle_value == true
			local control = root.add{type="checkbox", state=checked,
				caption={"mpp.preference_"..value.value}, tooltip=mpp_util.wrap_tooltip(value.tooltip),
				tags={mpp_checkbox=value.value}, enabled=not value.disabled}
			action_class[value.value] = control
			goto continue
		end
		if action == "misc" and not opts.icon_only then
			button_root = root.add{type="flow", direction="horizontal", style="mpp_preference_row"}
			button_root.add{type="label", caption={"mpp.icon_"..value.value}}
		end
		local button
		if value.type == "choose-elem-button" then
			---@type LuaGuiElement
			button = button_root.add{
				type="choose-elem-button",
				style=style_helper(value.elem_value ~= nil),
				tooltip=mpp_util.wrap_tooltip(value.tooltip),
				elem_type=value.elem_type,
				elem_filters=value.elem_filters,
				tags={[action_type_override]=action, value=value.value, default=value.default},
			}
			button.elem_value = value.elem_value
			local fake_placeholder = button.add{
				type="sprite",
				sprite=value.icon,
				ignored_by_interaction=true,
				style="mpp_fake_item_placeholder",
				visible=not value.elem_value,
			}
		else
			local icon = value.icon
			if style_check and value.icon_enabled then icon = value.icon_enabled end
			local tooltip = value.tooltip
			if opts.optional then tooltip = {"", tooltip, "\n", {"mpp.label_optional_equipment_toggle"}} end
			---@type LuaGuiElement
			button = button_root.add{
				type="sprite-button",
				style=style_helper(style_check, is_filtered),
				sprite=icon,
				tags={
					[action_type_override]=action,
					value=value.value,
					default=value.default,
					refresh=value.refresh,
					mpp_icon_default=value.icon,
					mpp_icon_enabled=value.icon_enabled,
					mpp_filterable=value.filterable,
					mpp_optional=opts.optional,
				},
				tooltip=mpp_util.tooltip_entity_not_available(value.disabled, tooltip),
				enabled=not value.disabled,
			}
			if is_filtered and not opts.alternate_visibility then
				---@type LuaGuiElement
				local hidden =  button.add{
					type="sprite",
					style="mpp_filtered_entity",
					name="filtered",
					sprite="mpp_entity_filtered_overlay",
					ignored_by_interaction=true,
				}
			end
			local shown_quality = value.shown_quality or opts.shown_quality
			if not value.no_quality and shown_quality and script.feature_flags.quality then
				local flow = button.add{
					type="flow",
					direction = "vertical",
				}
				flow.style.size = 40
				local padding = flow.add{
					type="sprite",
					resize_to_sprite = false,
					ignored_by_interaction = true,
				}
				padding.style.height = 14
				local quality_badge = flow.add{
					type = "sprite",
					style = "mpp_quality_badge",
					resize_to_sprite = false,
					name = "quality_badge",
					sprite = "quality/"..shown_quality,
					ignored_by_interaction = true,
					enabled=not value.disabled,
				}
			end
		end

		action_class[value.value] = button

		::continue::
	end
end

---@param player_data PlayerData
---@param button LuaGuiElement
local function set_player_blueprint(player_data, button)
	local choices = player_data.choices
	local player_blueprints = player_data.blueprints
	local blueprint_number = button.tags.mpp_fake_blueprint_button
	local blueprint_flow = player_blueprints.flow[button.parent.index]

	local current_blueprint = choices.blueprint_choice
	if current_blueprint == blueprint_number then
		return nil
	end
	
	if current_blueprint and current_blueprint.valid then
		local current_blueprint_button = player_blueprints.button[current_blueprint.item_number]
		current_blueprint_button.style = "mpp_fake_blueprint_button"
	end
	
	local blueprint = player_blueprints.mapping[blueprint_number]
	button.style = "mpp_fake_blueprint_button_selected"
	choices.blueprint_choice = blueprint
end

---@param player_data PlayerData
---@param table_root LuaGuiElement
---@param blueprint_item LuaItemStack
---@param cursor_stack LuaItemStack|nil
local function create_blueprint_entry(player_data, table_root, blueprint_item, cursor_stack)
	local blueprint_line = table_root.add{type="flow"}
	local item_number = blueprint_item.item_number --[[@as number]]
	player_data.blueprints.flow[item_number] = blueprint_line
	player_data.blueprints.mapping[item_number] = blueprint_item
	
	local blueprint_button = blueprint_line.add{
		type="button",
		style=(player_data.choices.blueprint_choice == blueprint_item and "mpp_fake_blueprint_button_selected" or "mpp_fake_blueprint_button"),
		tags={mpp_fake_blueprint_button=item_number},
	}
	player_data.blueprints.button[item_number] = blueprint_button

	local icons = blueprint_item.preview_icons or blueprint_item.default_icons
	
	local function sprite_path(signal)
		local sprite = signal.name
		if signal.type == "virtual" then
			sprite = "virtual-signal/"..sprite --wube pls
		elseif signal.type then
			sprite = signal.type .. "/" .. sprite
		else
			sprite = "entity/" .. sprite
		end
		if not helpers.is_valid_sprite_path(sprite) then
			return "item/item-unknown"
		end
		return sprite
	end
	
	if table_size(icons) > 1 then
		local fake_table = blueprint_button.add{
			type="table",
			style="mpp_fake_blueprint_table",
			direction="horizontal",
			column_count=2,
			tags={mpp_fake_blueprint_table=true},
			ignored_by_interaction=true,
		}

		for k, v in pairs(icons) do
			local sprite = sprite_path(v.signal)
			fake_table.add{
				type="sprite",
				sprite=(sprite),
				style="mpp_fake_blueprint_sprite",
				tags={mpp_fake_blueprint_sprite=true},
			}
		end
	else
		local bp_signal = ({next(icons)})[2].signal --[[@as SignalID]]
		local sprite = sprite_path(bp_signal)
		blueprint_button.add{
			type="sprite",
			sprite=(sprite),
			ignored_by_interaction=true,
			style="mpp_fake_item_placeholder_blueprint",
			tags={mpp_fake_blueprint_sprite=true},
		}
	end

	local delete_button = blueprint_line.add{
		type="sprite-button",
		sprite="mpp_cross",
		style="mpp_delete_blueprint_button",
		tags={mpp_delete_blueprint_button=item_number},
		tooltip=mpp_util.wrap_tooltip{"gui.delete-blueprint-record"},
	}
	player_data.blueprints.delete[item_number] = delete_button

	local label, tooltip = mpp_util.blueprint_label(blueprint_item)
	blueprint_line.add{
		type="label",
		caption=label,
		tooltip=mpp_util.wrap_tooltip(tooltip),
	}

	local cached = player_data.blueprints.cache[item_number]
	if not cached then
		cached = blueprint_meta:new(blueprint_item)
		player_data.blueprints.cache[item_number] = cached
	else
		if not cached:check_valid() then
			blueprint_button.style = "mpp_fake_blueprint_button_invalid"
			if player_data.choices.blueprint_choice == blueprint_item then
				player_data.choices.blueprint_choice = nil
			end
		end
	end
	if cursor_stack and cursor_stack.valid and cached.valid then
		player_data.blueprints.original_id[item_number] = cursor_stack.item_number
	end

	if not player_data.choices.blueprint_choice and cached.valid then
		set_player_blueprint(player_data, blueprint_button)
	end
end

local panel_width=448

local function update_fold(ui)
	ui.settings_content.visible=not ui.collapsed
	ui.fold_button.sprite=ui.collapsed and "utility/expand" or "utility/collapse"
	ui.fold_button.tooltip={ui.collapsed and "mpp.panel_expand" or "mpp.panel_collapse"}
end

local function set_group_open(ui, name, open)
	local group = ui.groups[name]
	ui.group_open[name] = open
	group.fields.visible = open
	group.arrow.sprite = open and "utility/collapse" or "utility/expand"
end

local function settings_group(parent,ui,name,caption)
	local group=parent.add{type="flow",direction="vertical"}
	group.style.horizontally_stretchable=true
	group.style.vertical_spacing=6
	local tags={mpp_group=name}
	local row=group.add{type="flow",direction="horizontal",tags=tags}
	row.style.horizontally_stretchable=true;row.style.vertical_align="center"
	local arrow=row.add{type="sprite-button",style="transparent_button",tags=tags}
	arrow.style.size=22
	local title=row.add{type="label",style="subheader_caption_label",caption=caption,tags=tags}
	row.add{type="line",direction="horizontal",tags=tags}.style.horizontally_stretchable=true
	title.style.left_padding=0
	local fields=group.add{type="flow",direction="vertical"}
	fields.style.left_margin=12
	fields.style.vertical_spacing=7
	fields.style.horizontally_stretchable=true
	ui.groups[name]={fields=fields,arrow=arrow}
	set_group_open(ui,name,ui.group_open[name])
	return fields,title,group
end

---@param player LuaPlayer
function gui.create_interface(player)
	---@type LuaGuiElement
	local frame = player.gui.screen.add{type="frame", name="mpp_settings_frame", direction="vertical"}
	---@type PlayerData
	local player_data = storage.players[player.index]
	local player_gui = player_data.gui
	player_gui.section, player_gui.tables, player_gui.selections = {}, {}, {}
	frame.style.width = panel_width

	local titlebar = frame.add{type="flow", name="mpp_titlebar", direction="horizontal"}
	titlebar.style.vertical_align = "center"
	titlebar.drag_target = frame
	titlebar.add{type="label", style="frame_title", caption={"mpp.settings_frame"}, ignored_by_interaction=true}
	local drag = titlebar.add{type="empty-widget", style="draggable_space_header"}
	drag.style.horizontally_stretchable = true
	drag.style.height = 24
	drag.drag_target = frame
	player_gui.fold_button=titlebar.add{type="sprite-button",style="frame_action_button",tags={mpp_fold=true}}
	titlebar.add{type="sprite-button", style="frame_action_button", sprite="utility/close",
		hovered_sprite="utility/close", clicked_sprite="utility/close", tooltip={"gui.close"}, tags={mpp_close=true}}
	player_gui.quality_toggle, player_gui.advanced_settings, player_gui.filtering_settings = nil, nil, nil
	player_gui.unified = true
	player_gui.workflow_version = workflow_version
	player_gui.oil_mode = player_data.choices.layout_choice == "oil"
	local content = frame.add{type="frame", direction="vertical", style="inside_shallow_frame_with_padding"}
	player_gui.settings_content=content
	update_fold(player_gui)
	local scroll = content.add{type="scroll-pane", direction="vertical", style="mpp_settings_scroll",
		horizontal_scroll_policy="never", vertical_scroll_policy="auto"}
	player_gui.settings_body = scroll
	local body = scroll.add{type="flow", direction="vertical"}
	body.style.vertical_spacing = 12
	body.style.horizontally_stretchable = true
	player_gui.groups = {}
	player_gui.group_open = player_gui.group_open or {layout=true,output=true,other=false}
	local layout_fields,layout_heading=settings_group(body,player_gui,"layout",{"mpp.settings_layout_label"})
	player_gui.layout_heading=layout_heading
	player_gui.equipment_rows = {}
	local mining = layout_fields.add{type="flow", direction="vertical", style="mpp_section"}
	player_gui.mining_settings_root = mining
	local layout_row = mining.add{type="flow", direction="horizontal", style="mpp_preference_row"}
	equipment.add_row(layout_fields, player_data, "miner")
	player_gui.beacon_group = layout_fields.add{type="flow",direction="vertical"}
	equipment.add_row(player_gui.beacon_group, player_data, "beacon")
	local accessories=layout_fields.add{type="table",column_count=3}
	accessories.style.horizontal_spacing=14
	accessories.style.vertical_spacing=6
	for _,role in ipairs{"mining_output","pipe-to-ground","pipe","pole","heat-pipe","ore_filter_resource","lamp","lightning_rod"} do
		equipment.add_accessory(accessories,player_data,role)
	end
	player_gui.protection_row=player_gui.equipment_rows.lightning_rod.root

	do -- layout selection
		layout_row.add{type="label",caption={"mpp.layout_short"}}.style.width=62

		local choices = List()
		local index = 1
		player_gui.layout_values = {}
		for _, layout in ipairs(layouts) do
			if layout.name ~= "oil" and (layout.name ~= "direct_train" or prototypes.entity["big-mining-drill"]) then
				choices:push(mining_output.available(layout.name) and {"mpp.settings_layout_choice_"..layout.name} or layout.translation)
				player_gui.layout_values[#choices] = layout.name
				if algorithm.get_mining_layout(player_data).name == layout.name then index = #choices end
			end
		end

		local flow = layout_row.add{type="flow", direction="horizontal"}

		player_gui.layout_dropdown = flow.add{
			type="drop-down",
			items=choices,
			style="mpp_quality_dropdown",
			selected_index=index --[[@as uint]],
			tags={mpp_drop_down="layout", mpp_value_map="layout", default=1},
		}

		player_gui.layout_dropdown.style.width = 112
		player_gui.blueprint_add_button = flow.add{
			type="sprite-button",
			name="blueprint_add_button",
			sprite=setting_toggle_icon("blueprint_add", player_data.blueprint_add_mode),
			style=style_helper_blueprint_toggle(),
			tooltip=mpp_util.wrap_tooltip{"mpp.blueprint_add_mode"},
			tags={mpp_blueprint_add_mode=true},
		}
		player_gui.blueprint_add_button.visible = algorithm.get_mining_layout(player_data).name == "blueprints"
	end

	do -- Direction selection
		layout_row.add{type="label",caption={"mpp.settings_direction_short_label"},tooltip=mpp_util.wrap_tooltip{"mpp.label_rotate_keybind_tip"}}
		local table_root=layout_row.add{type="table",style="slot_table",column_count=4}
		create_setting_selector(player_data, table_root, "mpp_action", "direction", {
			{value="north", icon=direction_sprites.north},
			{value="east", icon=direction_sprites.east},
			{value="south", icon=direction_sprites.south},
			{value="west", icon=direction_sprites.west},
		})
	end

	player_gui.oil_beacon_result=player_gui.beacon_group.add{type="label",visible=false}
	player_gui.oil_beacon_result.style.single_line=false
	player_gui.oil_beacon_result.style.horizontally_squashable=true

	do -- Blueprint settings
		---@type LuaGuiElement, LuaGuiElement
		--local table_root, section = create_setting_section(player_data, frame, "blueprints")
		local section = mining.add{type="flow", direction="vertical"}
		player_data.gui.section["blueprints"] = section
		section.add{type="label", style="subheader_caption_label", caption={"mpp.settings_blueprints_label"}}

		local root = section.add{type="flow", direction="vertical"}
		player_data.gui.tables["blueprints"] = root

		player_gui.blueprint_add_section = section.add{
			type="flow",
			direction="horizontal",
		}

		player_gui.blueprint_receptacle = player_gui.blueprint_add_section.add{
			type="sprite-button",
			sprite="mpp_blueprint_add",
			tags={mpp_blueprint_receptacle=true},
		}
		local blueprint_label = player_gui.blueprint_add_section.add{
			type="label",
			caption={"mpp.label_add_blueprint", },
		}
		player_gui.blueprint_add_section.visible = player_data.blueprint_add_mode

		for i = 1, #player_data.blueprint_items do
			---@type LuaItemStack
			local item = player_data.blueprint_items[i]
			if item.valid and item.is_blueprint then
				create_blueprint_entry(player_data, root, item)
			end
		end
	end

	local capacity_root=layout_fields.add{type="flow",direction="horizontal",style="mpp_preference_row"}
	local output,_,output_group=settings_group(body,player_gui,"output",{"mpp.output_settings_label"})
	player_gui.output_settings_root=output_group
	local other=settings_group(body,player_gui,"other",{"mpp.other_options"})
	local _,misc=create_setting_section(player_data,other,"misc",{column_count=2})
	misc.section_label.visible=false
	player_gui.tables.misc.style.horizontal_spacing=12
	local _,terrain=create_setting_section(player_data,other,"terrain",{column_count=1})
	terrain.section_label.visible=false
	create_setting_section(player_data,other,"debugging")
	local output_row=output.add{type="flow",direction="horizontal",style="mpp_preference_row"}
	output_row.style.horizontal_spacing=14
	player_gui.output_mode_row=output_row
	player_gui.output_modes={}
	for _,mode in ipairs{{"direct","mpp.output_direct"},{"balance","mpp.output_balance_label"},{"station","mpp.output_station_label"}} do
		local radio=output_row.add{type="radiobutton",state=false,caption={mode[2]},tags={mpp_output_mode=mode[1]}}
		radio.style.minimal_width=110
		player_gui.output_modes[mode[1]]=radio
	end
	player_gui.output_balance_root=output.add{type="flow",direction="horizontal",style="mpp_preference_row"}
	player_gui.output_count=player_gui.output_balance_root.add{type="textfield",text="8",numeric=true,
		allow_decimal=false,allow_negative=false,lose_focus_on_confirm=true,tags={mpp_output_count=true}}
	player_gui.output_count.style.width=44
	player_gui.output_balance_root.add{type="label",caption={"mpp.output_balance_unit"}}
	player_gui.belt_load_root=capacity_root
	player_gui.belt_load_toggle=capacity_root.add{type="checkbox",state=false,caption={"mpp.belt_load_label"},
		tooltip={"mpp.belt_load_tooltip"},tags={mpp_belt_load=true}}
	local capacity_row=capacity_root.add{type="flow",direction="horizontal",style="mpp_preference_row"}
	player_gui.belt_load_fields={}
	for _,bound in ipairs{"min","max"} do
		capacity_row.add{type="label",caption={"mpp.belt_load_"..bound}}
		local field=capacity_row.add{type="textfield",text=bound=="min" and "0.8" or "1",numeric=true,allow_decimal=true,
			allow_negative=false,lose_focus_on_confirm=true,tags={mpp_belt_load_bound=bound},tooltip={"mpp.belt_load_tooltip"}}
		field.style.width=48;field.style.height=28
		player_gui.belt_load_fields[bound]=field
	end
	player_gui.capacity_fields=capacity_row
	local station=output.add{type="flow",direction="vertical"}
	station.style.vertical_spacing=8
	player_gui.station_options=station
	local train_row=station.add{type="table",column_count=3}
	train_row.style.horizontal_spacing=14
	player_gui.output_train_fields={}
	for _,field in ipairs{{"locomotive","[virtual-signal=left-arrow][item=locomotive]",2},{"wagon",player_gui.oil_mode and "[item=fluid-wagon]" or "[item=cargo-wagon]",4},{"rear","[item=locomotive][virtual-signal=right-arrow]",0}} do
		local cell=train_row.add{type="flow",direction="horizontal",style="mpp_preference_row"}
		local label=cell.add{type="label",caption=field[2],tooltip={"mpp.output_"..field[1].."_label"}}
		label.style.width=54
		label.style.horizontal_align="center"
		local input=cell.add{type="textfield",text=tostring(field[3]),numeric=true, tooltip={"mpp.output_"..field[1].."_label"},
			allow_decimal=false,allow_negative=false,lose_focus_on_confirm=true,tags={mpp_output_train_count=field[1]}}
		input.style.width=48;player_gui.output_train_fields[field[1]]=input
	end
	local loading_row=station.add{type="flow",direction="horizontal",style="mpp_preference_row"}
	player_gui.station_sides=loading_row
	loading_row.add{type="label",caption={"mpp.output_loading_label"}}.style.width=62
	player_gui.output_loading_buttons={}
	for _,side in ipairs{"single","double"} do
		local button=loading_row.add{type="button",caption={"mpp.output_loading_"..side},tags={mpp_output_loading=side}}
		button.style.minimal_width=70;button.style.height=30
		player_gui.output_loading_buttons[side]=button
	end
	player_gui.station_sync=loading_row.add{type="checkbox",state=false,caption={"mpp.output_station_sync"},
		tooltip={"mpp.output_station_sync_tooltip"},tags={mpp_station_sync=true}}
	player_gui.station_sync.style.left_margin=22
	local equipment_row = station.add{type="flow",direction="horizontal",style="mpp_preference_row"}
	equipment_row.style.horizontal_spacing=14
	player_gui.station_cargo_equipment=equipment_row
	player_gui.station_equipment = {}
	for _, kind in ipairs{"chest", "inserter"} do
		local cell=equipment_row.add{type="flow",direction="horizontal",style="mpp_preference_row"}
		local label=cell.add{type="label",caption={"mpp.output_station_"..kind}}
		label.style.width=62
		label.style.single_line=false
		player_gui.station_equipment[kind] = cell.add{type="choose-elem-button",style="slot_button",
			elem_type=script.feature_flags.quality and "entity-with-quality" or "entity",
			elem_filters=train_station.equipment_options(kind).filters,tags={mpp_station_equipment=kind}}
	end

	local footer=frame.add{type="flow",direction="vertical"}
	footer.style.vertical_spacing = 8
	footer.style.horizontally_stretchable = true
	summary.create(footer,player_gui)
	player_gui.preview_status=footer.add{type="label",caption="",visible=false}
	player_gui.preview_status.style.single_line=false
	player_gui.preview_status.style.maximal_width=panel_width-24
	player_gui.preview_progress=footer.add{type="progressbar",value=0,visible=false}
	player_gui.preview_progress.style.horizontally_stretchable=true
	local tools=footer.add{type="flow",direction="horizontal",style="mpp_preference_row"}
	tools.style.horizontally_stretchable=true
	tools.style.horizontal_spacing=4
	player_gui.select_tool=tools.add{type="button",caption={"mpp.tool_select"},tooltip={"mpp.tool_select_tooltip"},tags={mpp_input_mode="select"}}
	player_gui.output_tool=tools.add{type="button",caption={"mpp.tool_output"},
		tooltip={player_gui.oil_mode and "mpp.oil_output_hint" or "mpp.output_tool_tooltip"},enabled=false,tags={mpp_input_mode="output"}}
	player_gui.clear_output=tools.add{type="button",caption={"mpp.tool_clear_output"},tags={mpp_clear_output=true},visible=false}
	local spacer=tools.add{type="empty-widget"}
	spacer.style.horizontally_stretchable=true
	local actions=tools.add{type="flow",direction="horizontal"}
	actions.style.horizontal_spacing=3
	player_gui.preview_force=actions.add{type="button",caption={"mpp.preview_force"},tooltip={"mpp.preview_force_tooltip"},enabled=false,tags={mpp_preview_force=true}}
	player_gui.preview_cancel=actions.add{type="button",style="button",caption={"mpp.preview_cancel"},enabled=false,tags={mpp_preview_cancel=true}}
	player_gui.undo_button=actions.add{type="button",caption={"mpp.tool_undo"},tooltip=mpp_util.wrap_tooltip{"controls.undo"},
		enabled=helper_undo_available(player_data),tags={mpp_undo=true}}
	player_gui.preview_apply=actions.add{type="button",style="confirm_button",caption={"mpp.preview_apply"},enabled=false,tags={mpp_preview_apply=true}}
	for _, button in ipairs{player_gui.select_tool, player_gui.output_tool, player_gui.clear_output, player_gui.preview_apply, player_gui.preview_force, player_gui.preview_cancel, player_gui.undo_button} do
		button.style.minimal_width = 0
		button.style.horizontally_squashable = true
		button.style.left_padding = 6
		button.style.right_padding = 6
		button.style.height = 32
	end

end

---@param player_data PlayerData
local function update_direction_section(player_data)
	local section = player_data.gui.selections.direction
	local choice = player_data.choices.direction_choice
	
	for key, element in pairs(section) do
		element.style = style_helper_selection(key == choice)
		element.style.size=32
		element.sprite = direction_sprites[key]
	end
end

gui.update_direction_section = update_direction_section

-- Use native sprites when installed. Base-only games still retain the independent options.
local terrain_rows = {
	{"fill", {"fill_water", "fluid/water"}, {"fill_lava", "fluid/lava", "fluid/steam"},
		{"fill_oil_ocean", "fluid/heavy-oil"}, {"fill_ice", "item/ice", "fluid/ammoniacal-solution"}},
	{"clear", {"cliff_mode", "entity/cliff", "item/stone", "item/cliff-explosives"}, {"remove_entities", "entity/assembling-machine-1", "item/deconstruction-planner", "item/construction-robot"},
		{"remove_trees", "entity/tree-01", "item/wood", "item/construction-robot"}, {"remove_rocks", "entity/big-rock", "item/stone", "item/construction-robot"}},
}

local function fill_sprite(row,name,sprite,size)
	local icon=row.add{type="sprite",name=name,sprite=sprite,ignored_by_interaction=true}
	icon.style.size=size
	icon.style.stretch_image_to_widget_size=true
	return icon
end

local function add_terrain_icons(button,sprite,method)
	button.style.width=62
	local icons=button.add{type="flow",name="icons",direction="horizontal",ignored_by_interaction=true}
	icons.style.horizontal_spacing=0;icons.style.vertical_align="center"
	fill_sprite(icons,"terrain",sprite,30)
	local mark=fill_sprite(icons,"mark","mpp_fill_mark",30)
	mark.style.left_margin=-30;mark.visible=button.toggled
	local material=fill_sprite(icons,"material",method,22)
	material.style.left_margin=2
	local badge=fill_sprite(icons,"warning","utility/warning_icon",14)
	badge.style.left_margin=-14;badge.style.top_margin=-20;badge.visible=false
end

local function terrain_controls(data, values, selections)
	local root=data.gui.tables.terrain
	root.clear()
	local available={}
	for _,v in ipairs(values) do available[v.value]=v end
	for _,group in ipairs(terrain_rows) do
		local row=root.add{type="flow",direction="horizontal",style="mpp_preference_row"}
		row.add{type="label",caption={"mpp.terrain_"..group[1]}}.style.width=62
		for i=2,#group do
			local name,sprite,fallback,method=table.unpack(group[i])
			local option=available[name]
			if option then
				local selected=data.choices[name.."_choice"]
				local image=helpers.is_valid_sprite_path(sprite) and sprite or fallback
				local button=row.add{type="sprite-button",style="slot_button",tags={mpp_terrain_option=name},
					tooltip=mpp_util.wrap_tooltip{"",{"mpp.preference_"..name},"\n",option.tooltip}}
				button.toggled=selected==true or selected=="remove"
				selections[name]=button
				add_terrain_icons(button,image,method)
			end
		end
	end
	if available.space_landfill then
		local target=root.add{type="flow"}
		create_setting_selector(data,target,"mpp_toggle","misc",{available.space_landfill})
		selections.space_landfill=data.gui.selections.misc.space_landfill
	end
end

---@param player_data PlayerData
function gui.update_terrain_warnings(player)
	local data = storage.players[player.index]
	if data and data.gui then equipment.refresh_protection(player,data) end
	local selections = data and data.gui and data.gui.selections and data.gui.selections.misc
	if not selections or not selections.fill_water or not selections.fill_water.valid then return end
	local warnings, materials = fill_warnings.for_player(player, data.choices)
	for _, name in ipairs{"fill_water", "fill_lava", "fill_oil_ocean", "fill_ice"} do
		local control = selections[name]
		if control and control.valid then
			local warning = warnings[name.."_choice"]
			local items=materials[name.."_choice"] or {}
			control.icons.warning.visible=warning~=nil
			control.icons.material.sprite=items[1] and "item/"..items[1] or nil
			local description={"",{"mpp.preference_"..name},"\n",{"mpp.choice_"..name}}
			for _,item in ipairs(items) do
				description[#description+1]={"","\n[item="..item.."] ",prototypes.item[item].localised_name}
			end
			if warning then description[#description+1]="\n\n";description[#description+1]=warning end
			control.tooltip=mpp_util.wrap_tooltip(description)
		end
	end
end

local function update_misc_selection(player)
	local player_data = storage.players[player.index]
	local choices = player_data.choices
	local layout = algorithm.get_mining_layout(player_data)
	local values = List() --[[@as List<SettingValueEntry>]]

	values:push{value="cliff_mode", terrain=true, tooltip={"mpp.choice_clear_cliffs"}}
	for _, name in ipairs{"fill_water", "fill_lava", "fill_oil_ocean", "fill_ice"} do
		if name~="fill_ice" or prototypes.tile["ammoniacal-ocean"] or prototypes.tile["brash-ice"] then
			values:push{value=name, terrain=true, tooltip={"mpp.choice_"..name}}
		end
	end

	if layout.restrictions.deconstruction_omit_available then
		values:push{
			value="remove_entities", terrain=true,
			tooltip={"mpp.choice_remove_entities"},
			icon="item/deconstruction-planner",
		}
		for _, name in ipairs{"remove_trees", "remove_rocks"} do
			values:push{value=name, terrain=true, tooltip={"mpp.choice_"..name}}
		end
	end

	if compatibility.is_space(player.surface_index) and layout.restrictions.landfill_omit_available then
		local existing_choice = choices.space_landfill_choice
		if not prototypes.tile[existing_choice] then
			existing_choice = "se-space-platform-scaffold"
			choices.space_landfill_choice = existing_choice
		end

		values:push{
			action="mpp_prototype",
			value="space_landfill",
			icon=("item/"..existing_choice),
			elem_type="item",
			elem_filters={
				{filter="name", name="se-space-platform-scaffold"},
				{filter="name", name="se-space-platform-plating", mode="or"},
				{filter="name", name="se-spaceship-floor", mode="or"},
			},
			elem_value = choices.space_landfill_choice,
			type="choose-elem-button",
		}
	end

	if layout.restrictions.coverage_tuning then
		values:push{
			value="coverage",
			tooltip={"mpp.choice_coverage"},
			icon=setting_toggle_icon("coverage"),
			icon_enabled=setting_toggle_icon("coverage", true),
		}
	end

	if layout.restrictions.start_alignment_tuning then
		values:push{
			value="start",
			tooltip={"mpp.choice_start"},
			icon=setting_toggle_icon("start"),
			icon_enabled=setting_toggle_icon("start", true),
		}
	end

	if layout.restrictions.placement_info_available or layout.restrictions.lane_filling_info_available then
		values:push{
			value="statistics",
			tooltip={"mpp.choice_statistics"},
			icon=setting_toggle_icon("print_placement_info"),
			icon_enabled=setting_toggle_icon("print_placement_info", true),
		}
	end

	if player_data.advanced and false then
		values:push{
			value="dumb_power_connectivity",
			tooltip={"mpp.dumb_power_connectivity"},
			icon=("entity/medium-power-pole"),
		}
	end

	local groups = {misc=List(), terrain=List()}
	for _, value in ipairs(values) do
		if value.terrain or value.value=="space_landfill" then
			groups.terrain:push(value)

		elseif choices.layout_choice~="oil" then groups.misc:push(value) end
	end
	player_data.gui.section.misc.visible = #groups.misc>0
	local root=player_data.gui.tables.misc
	root.style.vertical_spacing=4
	create_setting_selector(player_data,root,"mpp_toggle","misc",groups.misc)
	local selections=player_data.gui.selections.misc
	terrain_controls(player_data,groups.terrain,selections)
	player_data.gui.selections.misc = selections
	gui.update_terrain_warnings(player)
end

---@param player_data PlayerData
local function update_blueprint_selection(player_data)
	local choices = player_data.choices
	local player_blueprints = player_data.blueprints
	player_data.gui.section["blueprints"].visible = algorithm.get_mining_layout(player_data).name == "blueprints"
	player_data.gui["blueprint_add_section"].visible = player_data.blueprint_add_mode
	player_data.gui["blueprint_add_button"].style = style_helper_blueprint_toggle(player_data.blueprint_add_mode)
	player_data.gui["blueprint_add_button"].sprite = setting_toggle_icon("blueprint_add", player_data.blueprint_add_mode)

	for key, value in pairs(player_blueprints.delete) do
		value.visible = player_data.blueprint_add_mode
	end
end

local function update_debugging_selection(player_data)

	local is_debugging = not not debugadapter
	player_data.gui.section["debugging"].visible = is_debugging
	if not is_debugging then
		return
	end

	---@type SettingValueEntry[]
	local values = {
		{
			value="draw_clear_rendering",
			tooltip="Clear rendering",
			icon=("mpp_no_entity"),
		},
		{
			value="draw_drill_struct",
			tooltip="Draw drill struct overlay",
			icon=("entity/electric-mining-drill"),
		},
		{
			value="draw_raw_drill_struct",
			tooltip="Draw drill struct overlay",
			icon=("entity/electric-mining-drill"),
		},
		{
			value="draw_pole_layout_simple",
			tooltip="Draw power pole layout",
			icon=("entity/medium-electric-pole"),
		},
		{
			value="draw_pole_layout_interleaved",
			tooltip="Draw power pole layout compact",
			icon=("entity/medium-electric-pole"),
		},
		{
			value="draw_built_things",
			tooltip="Draw built tile values",
			icon=("mpp_print_placement_info_enabled"),
		},
		{
			value="draw_drill_convolution",
			tooltip="Draw a drill convolution preview",
			icon=("mpp_debugging_grid_convolution"),
		},
		{
			value="draw_power_grid",
			tooltip="Draw power grid connectivity",
			icon=("entity/substation"),
		},
		{
			value="draw_pole_joiner",
			tooltip="Draw power pole joiner",
			icon=("entity/substation"),
		},
		{
			value="draw_centricity",
			tooltip="Draw layout centricity",
			icon=("mpp_plus"),
		},
		{
			value="draw_blueprint_data",
			tooltip="Draw blueprint entities",
			icon=("item/blueprint"),
		},
		{
			value="draw_deconstruct_preview",
			tooltip="Draw deconstruct preview",
			icon=("item/deconstruction-planner"),
		},
		{
			value="draw_can_place_entity",
			tooltip="Draw entity placement checks",
			icon=("item/blueprint"),
		},
		{
			value="draw_inserter_rotation_preview",
			tooltip="Draw inserter rotation preview",
			icon=("item/inserter"),
		},
		{
			value="draw_cliff_collisions",
			tooltip="Draw cliff collisions (area select)",
			icon=("entity/cliff"),
		},
		{
			value="draw_consumed_resources",
			tooltip="Draw consumed resource tiles",
			icon=("entity/copper-ore"),
		},
		{
			value="draw_belt_specification",
			tooltip="Draw belt specification",
			icon=("item/transport-belt"),
		}
	}

	local debugging_section = player_data.gui.section["debugging"]
	debugging_section.visible = #values > 0

	local table_root = player_data.gui.tables["debugging"]
	create_setting_selector(player_data, table_root, "mpp_action", "debugging", values)
end

---@param player_data PlayerData
local function update_station_equipment(player, choices, kind, button)
	local name, quality = train_station.equipment_choice(choices, kind)
	if not player.force.is_quality_unlocked(quality) then quality = "normal" end
	choices["station_"..kind.."_choice"] = name
	choices["station_"..kind.."_quality_choice"] = quality
	button.elem_value = script.feature_flags.quality and name and {name=name, quality=quality} or name
end

local function update_selections(player)
	---@type PlayerData
	local player_data = storage.players[player.index]
	if player_data.gui.oil_mode ~= (player_data.choices.layout_choice == "oil") then
		local frame = player.gui.screen.mpp_settings_frame
		local location = frame.location
		equipment.close(player_data)
		frame.destroy()
		gui.create_interface(player)
		player.gui.screen.mpp_settings_frame.location = location
	end
	oil_config.get(player_data)
	local is_oil=player_data.choices.layout_choice=="oil"
	player_data.gui.mining_settings_root.visible=not is_oil
	player_data.gui.equipment_rows.miner.title.caption={"mpp.settings_miner_label"}
	update_direction_section(player_data)
	player_data.gui.layout_heading.caption={is_oil and "mpp.settings_oil_label" or "mpp.settings_layout_label"}
	if player_data.gui.layout_dropdown.valid then
		for index, name in ipairs(player_data.gui.layout_values) do
			if name == algorithm.get_mining_layout(player_data).name then
				player_data.gui.layout_dropdown.selected_index = index
				break
			end
		end
	end
	player_data.gui.blueprint_add_button.visible = algorithm.get_mining_layout(player_data).name == "blueprints"
	mpp_util.update_undo_button(player_data)
	equipment.refresh(player_data,"miner")
	equipment.refresh_accessories(player,player_data)
	local drill=prototypes.entity[player_data.choices.miner_choice]
	local layout=algorithm.get_mining_layout(player_data)
	player_data.gui.beacon_group.visible=is_oil or (layout.restrictions.beacon_available and drill and (not drill.effect_receiver or drill.effect_receiver.uses_beacon_effects)) or false
	equipment.refresh(player_data,"beacon")
	update_blueprint_selection(player_data)
	update_misc_selection(player)
	local chests=mining_output.uses_chests(player_data.choices)
	local can_output=not is_oil and layout.restrictions.belt_available and not chests
	local choices=player_data.choices
	if choices.output_station_choice==nil then choices.output_station_choice=false end
	if not train_station.valid_choices(choices) then
		choices.output_locomotive_count_choice=2;choices.output_wagon_count_choice=4;choices.output_rear_count_choice=0
	end
	choices.output_loading_side_choice=choices.output_loading_side_choice or "double"
	if choices.output_balance_choice==nil then choices.output_balance_choice=false end
	if not output_balancer.valid_count(choices.output_belt_count_choice) then choices.output_belt_count_choice=8 end
	local direct_train=choices.layout_choice=="direct_train"
	player_data.gui.output_mode_row.visible=not direct_train
	player_data.gui.output_settings_root.visible=can_output or is_oil or direct_train
	player_data.gui.output_modes.balance.visible=not is_oil
	player_data.gui.output_modes.direct.caption={is_oil and "mpp.oil_direct" or "mpp.output_direct"}
	player_data.gui.station_sides.visible=not is_oil
	player_data.gui.station_cargo_equipment.visible=not is_oil and not direct_train
	local can_capacity=can_output and choices.layout_choice~="blueprints"
	player_data.gui.belt_load_root.visible=can_capacity
	player_data.gui.belt_load_toggle.state=choices.belt_merge_choice==true
	for _,bound in ipairs{"min","max"} do
		local field=player_data.gui.belt_load_fields[bound]
		field.text=tostring(choices["belt_load_"..bound.."_choice"])
		field.enabled=can_capacity and choices.belt_merge_choice==true
	end
	player_data.belt_load_invalid=not belt_capacity.valid_range(belt_capacity.ratios(choices))
	choices.output_rear_count_choice=choices.output_rear_count_choice or 0
	for kind, button in pairs(player_data.gui.station_equipment) do
		update_station_equipment(player, choices, kind, button)
	end

	if not player_data.output_count_invalid or choices.output_station_choice then
		player_data.gui.output_count.text=tostring(choices.output_station_choice and train_station.output_count(choices) or choices.output_belt_count_choice)
	end
	for field,element in pairs(player_data.gui.output_train_fields) do
		if not (player_data.output_station_invalid_fields or {})[field] then
			element.text=tostring(choices["output_"..field.."_count_choice"])
		end
	end
	player_data.gui.output_count.enabled=can_output and choices.output_balance_choice
	update_debugging_selection(player_data)
	preview.update_gui(player_data)
end

function gui.update_quality_sections(player_data)
	local row=player_data.gui.equipment_rows and player_data.gui.equipment_rows.miner
	local root=row and row.button or player_data.gui.tables.miner
	if root and root.valid then
		local player = game.get_player(root.player_index)
		if player_data.gui.workflow_version ~= workflow_version then gui.show_interface(player)
		else update_selections(player) end
	end
end

function gui.update_oil_settings(player)
	local data = storage.players[player.index]
	local root = data.gui.settings_body
	if root and root.valid then
		if data.gui.workflow_version ~= workflow_version then gui.show_interface(player)
		else update_selections(player) end
	end
end

---@param player LuaPlayer
function gui.show_interface(player)
	---@type LuaGuiElement
	local frame = player.gui.screen["mpp_settings_frame"]
	local player_data = storage.players[player.index]
	mining_output.migrate(player_data.choices)
	conf.migrate_statistics_choice(player_data.choices)
	conf.migrate_terrain_choices(player_data.choices)
	belt_capacity.migrate_choices(player_data.choices)
	player_data.blueprint_add_mode = false
	player_data.entity_filtering_mode = false
	local location = frame and frame.location
	if frame and player_data.gui.workflow_version ~= workflow_version then
		for name, status in pairs(player_data.filtered_entities) do
			if status == "user_hidden" then player_data.filtered_entities[name] = nil end
		end
		frame.destroy()
		frame = nil
	end
	if frame then
		frame.visible = true
	else
		gui.create_interface(player)
		if location then player.gui.screen.mpp_settings_frame.location = location end
	end
	update_selections(player)
end

---@param player LuaPlayer
local function abort_blueprint_mode(player)
	local player_data = storage.players[player.index]
	if not player_data.blueprint_add_mode then return end
	player_data.blueprint_add_mode = false
	update_blueprint_selection(player_data)
	local cursor_stack = player.cursor_stack
	if cursor_stack == nil then return end
	player.clear_cursor()
	input_mode.reconcile(player_data, player)
end

---@param player LuaPlayer
function gui.hide_interface(player)
	---@type LuaGuiElement
	local frame = player.gui.screen["mpp_settings_frame"]
	local player_data = storage.players[player.index]
	equipment.close(player_data)
	player_data.blueprint_add_mode = false
	preview.cancel(player_data)
	input_mode.idle(player_data, player)
	if frame then
		frame.visible = false
	end
end

local function update_output_cursor(player,data)
	preview.update_gui(data)
	if data.input_mode=="output" then
		local spec=input_mode.output_specification(data,player)
		if spec then belt_planner.update_blueprint(player,spec) end
	end
end

-- TODO: refactor this into handlers

---@param event EventDataGuiClick
local function on_gui_click(event)
	local player = game.get_player(event.player_index) --[[@as LuaPlayer]]
	---@type PlayerData
	local player_data = storage.players[event.player_index]
	local evt_ele_tags = event.element.tags
	local ours=false
	for key in pairs(evt_ele_tags) do
		if type(key)=="string" and key:sub(1,4)=="mpp_" then ours=true; break end
	end
	if not ours then return end
	if evt_ele_tags.mpp_station_equipment then return end -- The picker commits on_gui_elem_changed.
	if evt_ele_tags.mpp_drop_down or evt_ele_tags.mpp_checkbox then return end
	if evt_ele_tags.mpp_close then gui.hide_interface(player); algorithm.on_gui_close(player_data); return end
	if evt_ele_tags.mpp_group then
		local name=evt_ele_tags.mpp_group
		local ui=player_data.gui
		set_group_open(ui,name,not ui.group_open[name])
		return
	end
	if evt_ele_tags.mpp_fold or evt_ele_tags.mpp_summary then
		local ui=player_data.gui
		if evt_ele_tags.mpp_fold then
			ui.collapsed=not ui.collapsed
			update_fold(ui)
		else
			ui.summary_expanded=not ui.summary_expanded
		end
		summary.update(player_data)
		return
	end
	if player_data.preview and player_data.preview.applying then return end
	if evt_ele_tags.mpp_equipment_toggle then
		if event.button~=defines.mouse_button_type.left then return end
		local enabled=not event.element.toggled
		local role=evt_ele_tags.mpp_equipment_toggle
		equipment.toggle(player_data,role,enabled)
		event.element.toggled=enabled
		preview.request(player_data)
		return
	end
	if evt_ele_tags.mpp_terrain_option then
		local name=evt_ele_tags.mpp_terrain_option
		local enabled=not event.element.toggled
		event.element.toggled=enabled
		if event.element.icons then event.element.icons.mark.visible=enabled end
		player_data.choices[name.."_choice"]=name=="cliff_mode" and (enabled and "remove" or "avoid") or enabled
		preview.request(player_data)
		return
	end
	if evt_ele_tags.mpp_equipment or evt_ele_tags.mpp_equipment_slot then
		local role=evt_ele_tags.mpp_equipment or evt_ele_tags.mpp_equipment_slot
		if event.button==defines.mouse_button_type.right and evt_ele_tags.mpp_equipment and equipment.optional(player_data,role) then
			equipment.disable(player_data,role)
			update_selections(player);preview.request(player_data)
		elseif event.button==defines.mouse_button_type.left then equipment.open(player,player_data,role) end
		return
	end
	if player_data.gui.equipment_editor then
		local changed=equipment.click(player_data,evt_ele_tags)
		if changed then
			abort_blueprint_mode(player)
			if changed=="miner" then algorithm.clear_selection(player_data) end
			update_selections(player);preview.request(player_data)
			if changed=="mining_output" and mining_output.uses_chests(player_data.choices) and player_data.input_mode=="output" then
				input_mode.idle(player_data,player)
			elseif changed=="pole" or changed=="mining_output" then update_output_cursor(player,player_data) end
		end
		return
	end
	if evt_ele_tags.mpp_input_mode then
		abort_blueprint_mode(player)
		local mode = evt_ele_tags.mpp_input_mode
		if player_data.input_mode == mode or event.button == defines.mouse_button_type.right then
			input_mode.idle(player_data, player)
		elseif mode == "select" then input_mode.select(player_data, player)
		elseif player_data.preview or input_mode.begin_output_preview(player_data, player) then
			preview.give_belt_planner(player_data)
		end
		return
	end
	if evt_ele_tags.mpp_clear_output then preview.clear_output(player_data); return end
	if evt_ele_tags.mpp_preview_apply or evt_ele_tags.mpp_preview_force then
		local mode=(event.shift or evt_ele_tags.mpp_preview_force) and
			(event.control and defines.build_mode.superforced or defines.build_mode.forced) or nil
		preview.apply(player_data,mode); return
	end
	if evt_ele_tags.mpp_preview_cancel then preview.cancel(player_data); return end
	if evt_ele_tags.mpp_output_loading then
		player_data.choices.output_loading_side_choice=evt_ele_tags.mpp_output_loading
		player_data.gui.output_count.text=tostring(train_station.output_count(player_data.choices))
		preview.request(player_data,true)
		preview.update_gui(player_data)
		if player_data.input_mode=="output" then input_mode.output(player_data,player) end
		return
	end
	if evt_ele_tags["mpp_action"] then
		if evt_ele_tags.mpp_action == "pole" and not event.element.enabled then return end
		abort_blueprint_mode(player)

		local action = evt_ele_tags["mpp_action"]
		local value = evt_ele_tags["value"]
		local choice = action.."_choice"
		local last_value = player_data.choices[choice]
		local entity = action..":"..value

		if choice == "miner_choice" or choice == "blueprint_choice" then
			algorithm.clear_selection(player_data)
		end

		if player_data.gui.selections[action][last_value] then
			player_data.gui.selections[action][last_value].style = style_helper_selection(false)
		end

		player_data.filtered_entities[entity] = false
		local disabled = evt_ele_tags.mpp_optional and (last_value == value or event.button == defines.mouse_button_type.right)
		player_data.choices[choice] = disabled and "none" or value
		if action=="miner" then algorithm.select_miner(player_data,value) end
		if action=="direction" then update_direction_section(player_data) else update_selections(player) end
	elseif evt_ele_tags["mpp_terrain_mode"] then
		abort_blueprint_mode(player)
		local value = evt_ele_tags.value
		local key = value.."_choice"
		local other = value == "cliff_mode" and "remove" or "fill"
		player_data.choices[key] = player_data.choices[key] == "avoid" and other or "avoid"
		update_selections(player)
	elseif evt_ele_tags["mpp_toggle"] then
		abort_blueprint_mode(player)
		
		local action = evt_ele_tags["mpp_toggle"]
		local value = evt_ele_tags["value"]
		local last_value = player_data.choices[value.."_choice"]

		if evt_ele_tags.mpp_icon_enabled then
			if not last_value then
				event.element.sprite = evt_ele_tags.mpp_icon_enabled --[[@as string]]
			else
				event.element.sprite = evt_ele_tags.mpp_icon_default --[[@as string]]
			end
		end

		player_data.choices[value.."_choice"] = not last_value
		event.element.style = style_helper_selection(not last_value)
		if value == "statistics" and player_data.last_state then
			for _, object in pairs(player_data.last_state._render_objects or {}) do
				if object.valid and object.only_in_alt_mode then object.visible = not last_value end
			end
		end
		if evt_ele_tags.refresh then update_selections(player) end
	elseif evt_ele_tags["mpp_blueprint_add_mode"] then
		player_data.blueprint_add_mode = not player_data.blueprint_add_mode
		input_mode.idle(player_data, player)
		player.clear_cursor()
		player_data.gui["blueprint_add_section"].visible = player_data.blueprint_add_mode
		player_data.gui["blueprint_add_button"].style = style_helper_blueprint_toggle(player_data.blueprint_add_mode)
		player_data.gui["blueprint_add_button"].sprite = setting_toggle_icon("blueprint_add", player_data.blueprint_add_mode)
		update_blueprint_selection(player_data)
	elseif evt_ele_tags["mpp_blueprint_receptacle"] then
		local cursor_stack = player.cursor_stack
		if (
			not cursor_stack or
			not cursor_stack.valid or
			not cursor_stack.valid_for_read or
			not cursor_stack.is_blueprint
		) then
			if cursor_stack and not cursor_stack.is_blueprint then
				player.print({"mpp.msg_blueprint_valid"})
			end
			return nil
		elseif not mpp_util.validate_blueprint(player, cursor_stack) then
			return nil
		end

		local player_blueprints = player_data.blueprint_items
		local pending_slot = player_blueprints.find_empty_stack()
		
		---@param bp LuaItemStack
		local function check_existing(bp)
			for k, v in pairs(player_data.blueprints.original_id) do
				if v == bp.item_number then return true end
			end
		end
		if check_existing(cursor_stack) then
			player.print({"mpp.msg_blueprint_existing"})
			return nil
		end

		if pending_slot == nil then
			player_blueprints.resize(#player_blueprints+1--[[@as uint16]])
			pending_slot = player_blueprints.find_empty_stack()
		end
		
		if pending_slot then
			pending_slot.set_stack(cursor_stack)
			local blueprint_table = player_data.gui.tables["blueprints"]
			create_blueprint_entry(player_data, blueprint_table, pending_slot, cursor_stack)
		else
			player.print({"mpp.msg_blueprint_fatal_error"}, {r=1,g=0,b=0})
		end

	elseif evt_ele_tags["mpp_fake_blueprint_button"] then
		local button = event.element
		if button.style.name ~= "mpp_fake_blueprint_button_invalid" then
			set_player_blueprint(player_data, button)
			abort_blueprint_mode(player)
		end
	elseif evt_ele_tags["mpp_delete_blueprint_button"] then
		local choices = player_data.choices
		local deleted_number = evt_ele_tags["mpp_delete_blueprint_button"]
		local player_blueprints = player_data.blueprints
		if choices.blueprint_choice and choices.blueprint_choice.item_number == deleted_number then
			choices.blueprint_choice = nil
		end
		player_blueprints.mapping[deleted_number].clear()
		player_blueprints.flow[deleted_number].destroy()

		player_blueprints.mapping[deleted_number] = nil
		player_blueprints.flow[deleted_number] = nil
		player_blueprints.button[deleted_number] = nil
		player_blueprints.delete[deleted_number] = nil
		player_blueprints.cache[deleted_number] = nil
		player_blueprints.original_id[deleted_number] = nil
	elseif evt_ele_tags["mpp_undo"] then
		if player_data.preview then return end
		local state = player_data.last_state
		if not state then return end
		input_mode.idle(player_data, player)
		algorithm.cleanup_last_state(player_data)
		preview.update_gui(player_data)
		return
	end
	preview.request(player_data)
end
script.on_event(defines.events.on_gui_click, on_gui_click)

---@param event EventDataGuiSelectionStateChanged
local function on_gui_selection_state_changed(event)
	local player = game.get_player(event.player_index) --[[@as LuaPlayer]]
	local element = event.element
	local evt_ele_tags = element.tags
	if evt_ele_tags["mpp_drop_down"] == nil then return end
	local action = evt_ele_tags["mpp_drop_down"]
	local value_map = evt_ele_tags["mpp_value_map"]
	
	abort_blueprint_mode(player)
	---@type PlayerData
	local player_data = storage.players[event.player_index]
	if player_data.preview and player_data.preview.applying then return end

	local value
	if value_map == "layout" then
		value = player_data.gui.layout_values[element.selected_index]
	elseif value_map == "beacon_density" then
		value = beacons.density_values[element.selected_index]
	else
		return
	end
	if action == "layout" then
		if value=="direct_train" then
			algorithm.select_miner(player_data,"big-mining-drill")
			if player_data.input_mode=="output" then input_mode.idle(player_data,player) end
		end
		player_data.choices.mining_layout_choice = value
		if player_data.choices.layout_choice ~= "oil" then player_data.choices.layout_choice = value end
		algorithm.clear_selection(player_data)
	else
		player_data.choices[action.."_choice"] = value
	end
	update_selections(player)
	preview.request(player_data)
end
script.on_event(defines.events.on_gui_selection_state_changed, on_gui_selection_state_changed)

---@param event EventData.on_gui_elem_changed
local function on_gui_elem_changed(event)
	local element = event.element
	local player = game.get_player(event.player_index) --[[@as LuaPlayer]]
	---@type PlayerData
	local player_data = storage.players[event.player_index]
	if player_data.preview and player_data.preview.applying then return end
	local evt_ele_tags = element.tags
	if evt_ele_tags.mpp_pick_slot then equipment.change(player_data,element);return end
	if evt_ele_tags.mpp_station_equipment then
		local kind = evt_ele_tags.mpp_station_equipment
		local value = element.elem_value
		local name = type(value) == "table" and value.name or value
		local quality = type(value) == "table" and value.quality or "normal"
		if element.enabled and train_station.equipment_options(kind).names[name] and player.force.is_quality_unlocked(quality) then
			player_data.choices["station_"..kind.."_choice"] = name
			player_data.choices["station_"..kind.."_quality_choice"] = quality
			preview.request(player_data,true)
			update_output_cursor(player,player_data)
		else
			update_station_equipment(player,player_data.choices,kind,element)
		end
	elseif evt_ele_tags["mpp_prototype"] then
		local action = evt_ele_tags.value
		local old_choice = player_data.choices[action.."_choice"]
		local old_quality_choice = player_data.choices[action.."_choice"]
		local elem_value = element.elem_value
		if type(elem_value) == "string" then
			element.children[1].visible = false
			player_data.choices[action.."_choice"] = elem_value or "none"
		elseif elem_value then
			local choice = elem_value.name
			local quality_choice = element.elem_value.quality
			element.children[1].visible = false
			player_data.choices[action.."_choice"] = choice or "none"
			player_data.choices[action.."_quality_choice"] = quality_choice or "normal"
		else
			element.children[1].visible = true
			player_data.choices[action.."_choice"] = "none"
			player_data.choices[action.."_quality_choice"] = "normal"
		end
		update_selections(player)
		preview.request(player_data)
	end
end

script.on_event(defines.events.on_gui_elem_changed, on_gui_elem_changed)

script.on_event(defines.events.on_gui_checked_state_changed,function(event)
	local data=storage.players[event.player_index]
	if not data or (data.preview and data.preview.applying) then return end
	if event.element.tags.mpp_pick_enabled then equipment.change(data,event.element);return end
	if event.element.tags.mpp_station_sync then
		data.choices.station_sync_choice=event.element.state
		preview.request(data,true)
		update_output_cursor(game.get_player(event.player_index),data)
		return
	end
	if event.element.tags.mpp_checkbox then
		abort_blueprint_mode(game.get_player(event.player_index))
		local value=event.element.tags.mpp_checkbox
		data.choices[value.."_choice"]=value=="cliff_mode" and (event.element.state and "remove" or "avoid") or event.element.state
		if value=="statistics" and data.last_state then
			for _,object in pairs(data.last_state._render_objects or {}) do
				if object.valid and object.only_in_alt_mode then object.visible=event.element.state end
			end
		end
		preview.request(data)
		return
	end
	if event.element.tags.mpp_belt_load then
		data.choices.belt_merge_choice=event.element.state
		for _,field in pairs(data.gui.belt_load_fields) do field.enabled=event.element.state end
		preview.request(data)
		update_output_cursor(game.get_player(event.player_index),data)
		return
	end
	local mode=event.element.tags.mpp_output_mode
	if not mode then return end
	if data.choices.layout_choice=="oil" then
		data.choices.oil_output_station_choice=mode=="station"
		if mode=="station" and (data.choices.pole_choice=="none" or data.choices.pole_choice=="zero_gap") then
			data.choices.pole_choice=oil_config.station_pole() or "none"
		end
	else
		data.choices.output_station_choice=mode=="station"
		data.choices.output_balance_choice=mode=="balance"
	end
	update_selections(game.get_player(event.player_index))
	preview.request(data,true)
	update_output_cursor(game.get_player(event.player_index),data)
end)

script.on_event(defines.events.on_gui_text_changed, function(event)
	local data = storage.players[event.player_index]
	if data and event.element.tags.mpp_pick_query then equipment.change(data,event.element);return end
	if data and event.element.tags.mpp_belt_load_bound and not (data.preview and data.preview.applying) then
		local fields=data.gui.belt_load_fields
		local lower,upper=tonumber(fields.min.text),tonumber(fields.max.text)
		local valid=belt_capacity.valid_range(lower,upper)
		data.belt_load_invalid=not valid
		if valid then data.choices.belt_load_min_choice=lower;data.choices.belt_load_max_choice=upper end
		for _,field in pairs(fields) do
			field.tooltip=valid and {"mpp.belt_load_tooltip"} or {"mpp.belt_load_invalid"}
		end
		if data.choices.belt_merge_choice then preview.request(data) end
		return
	end
	if data and event.element.tags.mpp_output_train_count and not (data.preview and data.preview.applying) then
		local field=event.element.tags.mpp_output_train_count
		local value=tonumber(event.element.text)
		local maximum=field=="wagon" and train_station.max_wagons or train_station.max_locomotives
		local valid=value and value==math.floor(value) and value>=(field=="rear" and 0 or 1) and value<=maximum
		data.output_station_invalid_fields=data.output_station_invalid_fields or {}
		data.output_station_invalid_fields[field]=not valid or nil
		data.output_station_count_invalid=next(data.output_station_invalid_fields)~=nil
		if valid then data.choices["output_"..field.."_count_choice"]=value end
		event.element.tooltip=valid and {"mpp.output_station_tooltip"} or {"mpp.output_station_count_error",8,16}
		if data.choices.layout_choice=="direct_train" then
			preview.request(data,false,true)
		elseif data.choices.output_station_choice or (data.choices.layout_choice=="oil" and data.choices.oil_output_station_choice) then
			data.gui.output_count.text=tostring(train_station.output_count(data.choices))
			preview.request(data,true,true)
			update_output_cursor(game.get_player(event.player_index),data)
			if not data.output_station_count_invalid and data.input_mode=="output" then input_mode.output(data,game.get_player(event.player_index)) end
		end
		return
	end
	if data and event.element.tags.mpp_output_count and not (data.preview and data.preview.applying) then
		local count=tonumber(event.element.text)
		if output_balancer.valid_count(count) then
			data.output_count_invalid=false
			data.choices.output_belt_count_choice=count
			event.element.tooltip={"mpp.output_balance_tooltip"}
			preview.request(data,true,true)
			update_output_cursor(game.get_player(event.player_index),data)
		else
			data.output_count_invalid=true
			event.element.tooltip={"mpp.output_balance_count_error",output_balancer.max_count}
			preview.invalidate(data,event.element.tooltip)
			update_output_cursor(game.get_player(event.player_index),data)
		end
		return
	end

end)

script.on_event({defines.events.on_player_display_resolution_changed, defines.events.on_player_display_scale_changed}, function(event)
	local player = game.get_player(event.player_index)
	local data = storage.players[event.player_index]
	local body = data and data.gui.settings_body
	if body and body.valid then
		summary.resize(data.gui,player)
	end
end)

return gui
