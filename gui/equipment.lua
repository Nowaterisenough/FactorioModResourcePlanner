local mining_output = require("mpp.mining_output")
local ore_filter = require("mpp.ore_filter")
local common = require("layouts.common")
local compatibility = require("mpp.compatibility")
local algorithm = require('algorithm')
local oil = require('oil.config')
local enums = require('mpp.enums')
local util = require('mpp.mpp_util')
local modules = require('mpp.module_slots')
local picker = {}

local function value(button)
	local v = button.elem_value
	if type(v)=='string' then return {name=v, quality='normal'} end
	return v
end

local function set_value(button, v)
	if v and not script.feature_flags.quality then button.elem_value=v.name else button.elem_value=v end
end

local function slot(parent, kind, tags)
	return parent.add{type='choose-elem-button', elem_type=script.feature_flags.quality and kind..'-with-quality' or kind, tags=tags}
end

local function mark_empty(button, size)
	if button.empty_icon then button.empty_icon.destroy() end
	if button.elem_value then return end
	local icon=button.add{type='sprite', name='empty_icon', sprite='utility/empty_module_slot', ignored_by_interaction=true}
	icon.style.size=size; icon.style.stretch_image_to_widget_size=true
	button.style.horizontal_align='center'; button.style.vertical_align='center'
end

local lightning=require("mpp.lightning_rods")
local section_keys={lightning_rod="entity-name.lightning-rod",mining_output='mpp.mining_output_label',ore_filter_resource='mpp.preference_ore_filtering',lamp='entity-name.small-lamp',['heat-pipe']='entity-name.heat-pipe',['pipe-to-ground']='entity-name.pipe-to-ground'}
local toggle_defaults={lightning_rod="lightning-rod",pipe='pipe',lamp='small-lamp',['pipe-to-ground']='pipe-to-ground',['heat-pipe']='heat-pipe'}
local oil_local={['heat-pipe']=true,['pipe-to-ground']=true}
local function category_options(data,role)
	local layout=algorithm.get_mining_layout(data)
	local r=layout.restrictions
	local is_oil=data.choices.layout_choice=='oil'
	if oil_local[role] or role=='pole' and is_oil then return oil.get_section(role).values end
	local kind=({belt='transport-belt',space_belt='transport-belt',pole='electric-pole',logistics='logistic-container'})[role]
	local list={}
	local filters={{filter='type',type=kind}}
	if role=='logistics' then filters[2]={filter='type',type='container',mode='or'} end
	for name,proto in pairs(prototypes.get_entity_filtered(filters)) do
		local allowed=not util.check_filtered(proto) and not util.check_entity_hidden(data,role,proto)
		if allowed and (role=='belt' or role=='space_belt') then
			allowed=not common.is_belt_restricted(util.belt_struct(name),r) and (role~='space_belt' or compatibility.is_buildable_in_space(name))
		elseif allowed and role=='pole' then
			local pole=util.pole_struct(name,data.choices.pole_quality_choice)
			allowed=not pole.filtered and not common.is_pole_restricted(pole,r)
		elseif allowed and role=='logistics' then
			allowed=proto.tile_width==1 and proto.tile_height==1 and proto.get_inventory_size(defines.inventory.chest)>0
		end
		if allowed then list[#list+1]=proto end
	end
	return list
end

local function belt_key(player)
	return compatibility.is_space(player.surface.index) and 'space_belt' or 'belt'
end

local function output_key(data,player)
	return mining_output.uses_chests(data.choices) and 'logistics' or belt_key(player)
end

local function options(data, role, player)
	local result={}
	if role=='mining_output' then
		for _,key in ipairs{belt_key(player),'logistics'} do
			for _,p in ipairs(category_options(data,key)) do result[#result+1]={name=p.name,collection=key} end
		end
	elseif role=='ore_filter_resource' then
		for _,entry in ipairs(ore_filter.resource_filters()) do result[#result+1]={name=entry.name} end
	elseif role~='miner' and role~='beacon' then
		for _,p in ipairs(category_options(data,role)) do result[#result+1]={name=p.name} end
	elseif role=='beacon' then
		for _,p in ipairs(oil.get_section('beacon').values) do result[#result+1]={name=p.name} end
	else
		for name,p in pairs(enums.get_available_miners()) do
			if not util.check_filtered(p) and not util.miner_struct(name).filtered and not util.check_entity_hidden(data,'miner',p) then
				result[#result+1]={name=name}
			end
		end
		-- A fluid category owns its extractor selection. Keep that category on each
		-- candidate so choosing a pumpjack updates the same key used by oil planning.
		local active=oil.get_extractor_section(data)
		local extractors={}
		for _,section in ipairs(oil.get_sections()) do
			if section.category then
				for _,p in ipairs(section.values) do
					if not extractors[p.name] or section==active then extractors[p.name]=section.name end
				end
			end
		end
		for name,category in pairs(extractors) do result[#result+1]={name=name, extractor=category} end
	end
	table.sort(result,function(a,b)
		if a.collection~=b.collection then return b.collection=='logistics' end
		if (a.extractor~=nil)~=(b.extractor~=nil) then return not a.extractor end
		local x,y=prototypes.entity[a.name],prototypes.entity[b.name]
		if x.order~=y.order then return x.order<y.order end
		return a.name<b.name
	end)
	return result
end

local function active(data, role)
	local is_oil=data.choices.layout_choice=='oil'
	local choices=(oil_local[role] or is_oil and (role=='miner' or role=='beacon')) and oil.get(data).choices or data.choices
	local key=role
	if role=='miner' and is_oil then
		local section=oil.get_extractor_section(data)
		if not section then return choices,nil,'normal' end
		key=section.name
	end
	return choices,prototypes.entity[choices[key..'_choice'] or 'none'],choices[key..'_quality_choice'] or 'normal'
end

function picker.add_row(root,data,role)
	local row=root.add{type='flow',direction='horizontal'}
	row.style.vertical_align='center';row.style.horizontal_spacing=8
	local title=row.add{type='label',caption={'mpp.settings_'..role..'_label'},style='heading_2_label'}
	title.style.width=62
	local button=slot(row,'entity',{mpp_equipment=role});button.locked=true;button.tooltip={'gui.select-upgrade'}
	local summary=row.add{type='table',column_count=7,style='slot_table'}
	data.gui.equipment_rows[role]={root=row,title=title,button=button,summary=summary}
end

function picker.add_accessory(parent,data,role)
	local root=parent.add{type='flow',direction='horizontal'}
	root.style.horizontal_spacing=2;root.style.vertical_align='center'
	local title=root.add{type='label',caption={section_keys[role] or 'mpp.settings_'..role..'_label'}}
	title.style.single_line=true;title.style.horizontally_squashable=true;title.tooltip=title.caption
	root.style.horizontally_squashable=true
	local button
	if toggle_defaults[role] then
		button=root.add{type='sprite-button', style='slot_button', tags={mpp_equipment_toggle=role},
			mouse_button_filter={'left'}}
	elseif role=='ore_filter_resource' then
		button=root.add{type='choose-elem-button',elem_type='entity',tags={mpp_equipment=role},
			tooltip={'',{'mpp.ore_filter_resource_tooltip'},'\n',{'mpp.label_right_click_to_clear'}}}
		button.locked=true
	else
		button=slot(root,'entity',{mpp_equipment=role})
		button.locked=true
	end
	button.style.size=32
	data.gui.equipment_rows[role]={root=root,title=title,button=button}
end

function picker.optional(data,role)
	if role=='pole' and data.choices.layout_choice=='oil' and data.choices.oil_output_station_choice then return false end
	return role=='ore_filter_resource' or role=='beacon' or oil_local[role] or role=='pole' and (data.choices.layout_choice=='oil' or algorithm.get_mining_layout(data).restrictions.pole_omittable)
end

function picker.disable(data,role)
	local choices=active(data,role)
	choices[role..'_choice']='none'
	if role=='ore_filter_resource' then choices.ore_filtering_choice=false end
end

function picker.toggle(data,role,enabled)
	if role=='pipe' then data.choices.pipes_enabled_choice=enabled
	elseif role=='lamp' then data.choices.lamp_choice=enabled
	elseif role=='lightning_rod' then data.choices.lightning_rod_choice=enabled
	else
		local settings=oil.get(data);local key=role..'_choice'
		settings.last_optional=settings.last_optional or {}
		if not enabled then settings.last_optional[role]=settings.choices[key];settings.choices[key]='none';return end
		local name=settings.last_optional[role] or toggle_defaults[role]
		if not oil.is_available(role,name) then
			local first=oil.get_section(role).values[1];name=first and first.name or 'none'
		end
		settings.choices[key]=name
	end
end

function picker.refresh_protection(player,data)
	local row=data.gui.protection_row
	if not row or not row.valid then return end
	local rod=data.gui.equipment_rows.lightning_rod
	row.visible=lightning.available(player.surface)
	if row.visible then
		rod.button.sprite="entity/lightning-rod"
		rod.button.toggled=data.choices.lightning_rod_choice==true
		rod.button.tooltip={"mpp.lightning_rod_tooltip"}
	end
end

function picker.refresh_accessories(player,data)
	local layout=algorithm.get_mining_layout(data);local r=layout.restrictions;local c=data.choices
	local is_oil=c.layout_choice=='oil'
	local lamps=r.lamp_available or layout.name=='super_compact' and util.miner_struct(c.miner_choice).size==5 and (util.pole_struct(c.pole_choice,c.pole_quality_choice).wire or 0)>=10
	local filter=data.gui.equipment_rows.ore_filter_resource
	filter.root.visible=not is_oil
	local resource=c.ore_filter_resource_choice
	if not c.ore_filtering_choice or not ore_filter.product(resource) then
		c.ore_filtering_choice=false
		c.ore_filter_resource_choice='none'
	end
	filter.button.elem_value=c.ore_filtering_choice and resource or nil
	local visible={mining_output=not is_oil and mining_output.available(layout.name),pipe=not is_oil,pole=true,lamp=not is_oil and lamps,['pipe-to-ground']=is_oil,['heat-pipe']=is_oil}
	for role,show in pairs(visible) do
		local row=data.gui.equipment_rows[role];row.root.visible=show==true
		if show and toggle_defaults[role] then
			local selected=oil_local[role] and oil.get(data).choices[role..'_choice']
			local name=selected or (role=='pipe' and c.pipe_choice or c.lamp_entity_choice)
			local proto=prototypes.entity[name or 'none'] or prototypes.entity[toggle_defaults[role]]
			row.button.sprite=proto and 'entity/'..proto.name or 'utility/questionmark'
			row.button.enabled=proto~=nil
			row.button.toggled=(selected~=nil and selected~='none') or (role=='pipe' and c.pipes_enabled_choice~=false) or (role=='lamp' and c.lamp_choice==true)
			row.button.tooltip=oil_local[role] and {section_keys[role]} or {role=='pipe' and 'mpp.toggle_pipes' or 'mpp.choice_lamp'}
		elseif show then
			local key=role=='mining_output' and output_key(data,player) or role
			local choices,proto,quality=active(data,key)
			local entries=options(data,key);local valid=false
			for _,entry in ipairs(entries) do if proto and entry.name==proto.name then valid=true;break end end
			if not valid and not (picker.optional(data,role) and not proto) then
				local selected=entries[1] and entries[1].name or 'none'
				for _,entry in ipairs(entries) do if entry.name==layout.defaults[key] then selected=entry.name;break end end
				choices[key..'_choice']=selected
				proto=prototypes.entity[selected]
			end
			set_value(row.button,proto and {name=proto.name,quality=quality or 'normal'})
			row.button.tooltip=picker.optional(data,role) and {'',{'gui.select-upgrade'},'\n',{'mpp.label_right_click_to_clear'}} or {'gui.select-upgrade'}
		end
	end
end

function picker.refresh(data,role)
	local row=data.gui.equipment_rows[role]
	local choices,proto,quality=active(data,role)
	set_value(row.button,proto and {name=proto.name,quality=quality})
	row.summary.clear()
	if not proto then return end
	local profile=modules.profile(choices,proto,quality)
	if not profile.enabled then return end
	for i=1,modules.capacity(proto,quality) do
		local b=slot(row.summary,'item',{mpp_equipment_slot=role});b.locked=true;b.style.size=32
		local entry=profile.slots[i]
		if modules.valid_slot(entry) and modules.allowed(proto,prototypes.item[entry.name]) then set_value(b,entry) end
		mark_empty(b,24)
	end
end

local function read_choice(data,ed,option)
	local is_oil=option.extractor~=nil or oil_local[ed.role] or ed.role=='beacon' and ed.oil
	local choices=is_oil and oil.get(data).choices or data.choices
	local proto=prototypes.entity[option.name]
	local key=option.collection or option.extractor or ed.role
	local saved=not option.collection and choices.equipment_modules and choices.equipment_modules[option.name]
	local quality=saved and saved.quality or choices[key..'_quality_choice'] or 'normal'
	if not prototypes.quality[quality] or not ed.player.force.is_quality_unlocked(quality) then quality='normal' end
	local profile=(ed.role=='miner' or ed.role=='beacon') and table.deepcopy(modules.profile(choices,proto,quality)) or {}
	profile.quality=quality
	return profile
end

local function draw(data, ed)
	local grid=ed.entities;grid.clear()
	local category, category_grid
	for i,option in ipairs(ed.options) do
		local p=prototypes.entity[option.name]
		local query=ed.search.text:lower()
		local text=(option.name..' '..(ed.names[option.name] or '')):lower()
		if text:find(query,1,true) then
			if option.collection and option.collection~=category then
				category=option.collection
				grid.add{type='label',caption={'mpp.settings_'..category..'_label'}}
				category_grid=grid.add{type='table',column_count=10,style='slot_table'}
			end
			local b=(category_grid or grid).add{type='sprite-button',style='slot_button',sprite='entity/'..option.name,tooltip=p.localised_name,tags={mpp_pick_entity=i}}
			b.toggled=option==ed.selected
		end
	end
	ed.qualities.clear();ed.settings.clear()
	local option=ed.selected
	local profile=option and ed.drafts[option.name]
	if profile and ed.role~='ore_filter_resource' and script.feature_flags.quality then
		for _,q in ipairs(util.quality_list()) do
			if ed.player.force.is_quality_unlocked(q.value) then
				local b=ed.qualities.add{type='sprite-button',style='button',sprite='quality/'..q.value,tooltip=prototypes.quality[q.value].localised_name,tags={mpp_pick_quality=q.value}}
				b.style.size=28;b.style.padding=0;b.toggled=profile.quality==q.value
			end
		end
	end
	local proto=option and prototypes.entity[option.name]
	local n=proto and (ed.role=='miner' or ed.role=='beacon') and modules.capacity(proto,profile.quality) or 0
	if n>0 then
		ed.settings.add{type='label',caption={'gui-upgrade.entity-settings'}}
		ed.settings.add{type='checkbox',name='use_slots',caption={'',{'gui-upgrade.module-slots'},' [img=info]'},tooltip={'gui-upgrade.module-slots-description'},state=profile.enabled,tags={mpp_pick_enabled=true}}
	end
	local foot=ed.settings.add{type='flow',direction='horizontal'};foot.style.horizontally_stretchable=true;foot.style.vertical_align='bottom'
	if n>0 then
		local filters={}
		for name,item in pairs(prototypes.get_item_filtered{{filter='type',type='module'}}) do
			if modules.allowed(proto,item) then filters[#filters+1]={filter='name',name=name} end
		end
		local slots=foot.add{type='table',name='slots',column_count=8,style='slot_table'};ed.slots=slots;slots.visible=profile.enabled
		for i=1,n do
			local b=slot(slots,'item',{mpp_pick_slot=i});b.elem_filters=filters;b.enabled=#filters>0
			local entry=profile.slots[i]
			if modules.valid_slot(entry) and modules.allowed(proto,prototypes.item[entry.name]) then set_value(b,entry) end
			mark_empty(b,32)
		end
	end
	foot.add{type='empty-widget'}.style.horizontally_stretchable=true
	foot.add{type='sprite-button',style='item_and_count_select_confirm',sprite='utility/check_mark_dark_green',tooltip={'gui.confirm'},enabled=option~=nil,tags={mpp_pick_confirm=true}}
end

function picker.close(data)
	local ed=data.gui.equipment_editor
	data.gui.equipment_editor=nil
	if ed and ed.frame.valid then ed.frame.destroy() end
end

function picker.open(player,data,role)
	picker.close(data)
	local w=player.gui.screen.add{type='frame',name='mpp_equipment_editor',direction='vertical'};w.style.width=448
	local parent=player.gui.screen.mpp_settings_frame;local pos=parent.location;local scale=player.display_scale
	w.location={math.max(0,math.min(pos.x+(parent.style.minimal_width+10)*scale,player.display_resolution.width-448*scale)),math.max(0,math.min(pos.y+50*scale,player.display_resolution.height-460*scale))}
	local bar=w.add{type='flow',direction='horizontal'};bar.style.horizontally_stretchable=true;bar.drag_target=w
	bar.add{type='label',style='frame_title',caption={section_keys[role] or 'gui.select-upgrade'},ignored_by_interaction=true}
	local grip=bar.add{type='empty-widget',style='draggable_space_header'};grip.style.horizontally_stretchable=true;grip.style.height=24;grip.drag_target=w
	bar.add{type='sprite-button',style='frame_action_button',sprite='utility/search',tooltip={'gui.search'},tags={mpp_pick_search=true}}
	bar.add{type='sprite-button',style='frame_action_button',sprite='utility/close',tooltip={'gui.close'},tags={mpp_pick_close=true}}
	local search=w.add{type='textfield',visible=false,tags={mpp_pick_query=true}};search.style.horizontally_stretchable=true
	local body=w.add{type='frame',direction='vertical',style='inside_shallow_frame_with_padding'}
	local pane=body.add{type='scroll-pane',style='deep_slots_scroll_pane',horizontal_scroll_policy='never'}
	pane.style.width=400;pane.style.height=math.min(208,math.max(80,math.floor(player.display_resolution.height/scale)-280));pane.style.padding=0
	local entities=role=='mining_output' and pane.add{type='flow',direction='vertical'}
		or pane.add{type='table',column_count=10,style='slot_table'}
	local qualities=w.add{type='flow',direction='horizontal'};qualities.style.horizontal_spacing=0;qualities.visible=script.feature_flags.quality and role~='ore_filter_resource'
	local lower=w.add{type='frame',direction='vertical',style='inside_shallow_frame_with_padding'}
	local settings=lower.add{type='flow',direction='vertical'};settings.style.horizontally_stretchable=true
	local ed={player=player,role=role,oil=data.choices.layout_choice=='oil',frame=w,entities=entities,qualities=qualities,settings=settings,search=search,options=options(data,role,player),drafts={},names={},translations={}}
	data.gui.equipment_editor=ed
	local _,proto=active(data,role=='mining_output' and output_key(data,player) or role)
	for _,option in ipairs(ed.options) do
		if proto and option.name==proto.name then ed.selected=option;ed.drafts[option.name]=read_choice(data,ed,option) end
		local ticket=player.request_translation(prototypes.entity[option.name].localised_name)
		if ticket then ed.translations[ticket]=option.name end
	end
	draw(data,ed);player.opened=w
end

-- A draft is owned by one player's editor. Only confirmation can change a live plan.
function picker.click(data,tags)
	local ed=data.gui.equipment_editor
	if not ed then return end
	if tags.mpp_pick_close then picker.close(data)
	elseif tags.mpp_pick_search then
		ed.search.visible=not ed.search.visible
		if ed.search.visible then ed.search.focus() else ed.search.text='';draw(data,ed) end
	elseif tags.mpp_pick_entity then
		local option=ed.options[tags.mpp_pick_entity];ed.selected=option
		ed.drafts[option.name]=ed.drafts[option.name] or read_choice(data,ed,option);draw(data,ed)
	elseif tags.mpp_pick_quality and ed.selected then
		ed.drafts[ed.selected.name].quality=tags.mpp_pick_quality;draw(data,ed)
	elseif tags.mpp_pick_confirm and ed.selected then
		local option=ed.selected;local profile=ed.drafts[option.name]
		if ed.role=='ore_filter_resource' then
			data.choices.ore_filter_resource_choice=option.name
			data.choices.ore_filtering_choice=true
			picker.close(data);return ed.role
		end
		local is_oil=option.extractor~=nil or oil_local[ed.role] or ed.role=='beacon' and ed.oil
		local dest=is_oil and oil.get(data) or data
		local key=option.collection or option.extractor or ed.role
		if ed.role=='miner' or ed.role=='beacon' then
			dest.choices.equipment_modules=dest.choices.equipment_modules or {}
			dest.choices.equipment_modules[option.name]=profile
		end
		dest.choices[key..'_choice']=option.name
		dest.choices[key..'_quality_choice']=profile.quality
		if is_oil then dest.qualities[key]=profile.quality end
		if option.collection then dest.choices.mining_output_choice=key=='logistics' and 'chest' or 'belt' end
		if option.extractor then
			if data.choices.layout_choice~='oil' then data.choices.mining_layout_choice=data.choices.layout_choice end
			data.choices.layout_choice='oil';dest.extractor_category=option.extractor
		elseif ed.role=='miner' then algorithm.select_miner(data,option.name) end
		picker.close(data);return ed.role
	end
end

function picker.change(data,element)
	local ed=data.gui.equipment_editor
	if not ed then return end
	local tags=element.tags
	if tags.mpp_pick_query then draw(data,ed);return end
	local profile=ed.selected and ed.drafts[ed.selected.name]
	if tags.mpp_pick_enabled then profile.enabled=element.state;ed.slots.visible=profile.enabled
	elseif tags.mpp_pick_slot then profile.slots[tags.mpp_pick_slot]=value(element);mark_empty(element,32) end
end

script.on_event(defines.events.on_string_translated,function(event)
	local data=storage.players[event.player_index];local ed=data and data.gui.equipment_editor
	if not ed or not ed.frame.valid then return end
	local name=ed.translations[event.id]
	if name then
		ed.translations[event.id]=nil
		if event.translated then ed.names[name]=event.result;if ed.search.text~='' then draw(data,ed) end end
	end
end)
script.on_event(defines.events.on_gui_closed,function(event)
	local data=storage.players[event.player_index];local ed=data and data.gui.equipment_editor
	if ed and event.element==ed.frame then picker.close(data) end
end)

return picker
