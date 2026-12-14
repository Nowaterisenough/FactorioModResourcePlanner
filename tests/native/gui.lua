local terrain_options_test=require("mpp.terrain")
local gui_oil_config=require("oil.config")
-- Run with scripts/test_placement.py --scene gui. Exercises actual LuaGui controls.
local gui_test_tick, gui_test_phase
local function gui_test_click(p, element)
 script.get_event_handler(defines.events.on_gui_click){player_index=p.index,element=element,button=defines.mouse_button_type.left}
end
local function gui_test_check(p, element, state)
 if element.tags.mpp_terrain_option then
  if element.toggled~=state then gui_test_click(p,element) end
  return
 end
 element.state=state
 script.get_event_handler(defines.events.on_gui_checked_state_changed){player_index=p.index,element=element}
end
local function gui_test_dropdown(p, element, index)
 element.selected_index=index
 script.get_event_handler(defines.events.on_gui_selection_state_changed){player_index=p.index,element=element}
end
local function gui_test_capture(p, name)
 game.take_screenshot{player=p, resolution=p.display_resolution,show_gui=true,show_entity_info=false,
  anti_alias=true,path="gui-"..name..".png"}
end
local function find_tag(root,key,wanted)
 if root.tags[key]==wanted then return root end
 for _,child in ipairs(root.children) do
  local result=find_tag(child,key,wanted);if result then return result end
 end
end
local function select_machine(p,d,name,quality,items,role)
 gui_test_click(p,d.gui.equipment_rows[role or "miner"].button)
 local ed=d.gui.equipment_editor
 local i;for k,v in ipairs(ed.options) do if v.name==name then i=k;break end end
 assert(i,"missing candidate "..name)
 gui_test_click(p,assert(find_tag(ed.entities,"mpp_pick_entity",i)))
 gui_test_click(p,assert(find_tag(ed.qualities,"mpp_pick_quality",quality)))
 if items then
  for k,slot in ipairs(ed.slots.children) do
   slot.elem_value=items[k]
   script.get_event_handler(defines.events.on_gui_elem_changed){player_index=p.index,element=slot}
  end
 end
 gui_test_click(p,assert(find_tag(ed.settings,"mpp_pick_confirm",true)))
 assert(not d.gui.equipment_editor)
end
-- The production drill builders must request only the two configured modules, including the gap.
local function check_big_drills(p,d)
 local surface=game.create_surface("gui-big-drill-slots",{width=160,height=160,autoplace_controls={}})
 surface.request_to_generate_chunks({0,0},2);surface.force_generate_chunk_requests()
 for _,e in pairs(surface.find_entities()) do e.destroy() end
 local tiles={};for x=-35,35 do for y=-35,35 do tiles[#tiles+1]={name="grass-1",position={x,y}} end end;surface.set_tiles(tiles)
 local resources={}
 for x=-10,10 do for y=-10,10 do resources[#resources+1]=surface.create_entity{name="iron-ore",amount=2000,position={x+.5,y+.5}} end end
 local c=d.choices;local beacon,merge=c.beacon_choice,c.belt_merge_choice;c.beacon_choice="none";c.belt_merge_choice=false
 for _,preview_only in ipairs{true,false} do
  local state,err=algorithm.on_player_selected_area{player_index=p.index,surface=surface,entities=resources,preview_only=preview_only}
  assert(state,helpers.table_to_json(err or {}));local done=false
  for _=1,10000 do
   local step=algorithm.layouts[state.layout_choice]:tick(state)
   if step==false then done=true;break end
   if type(step)=="string" then state._callback=step end
  end
  assert(done and not state.preview_error,helpers.table_to_json(state.preview_error or {}))
  local drills=0
  for _,e in ipairs(preview_only and state._preview_specs or state._collected_ghosts) do
   if (preview_only and e.inner_name or not preview_only and e.ghost_name)=="big-mining-drill" then
    local found={};local plan=e.insert_plan
    for _,request in ipairs(plan) do for _,at in ipairs(request.items.in_inventory) do found[at.stack]=request.id end end
    assert(found[0].name=="productivity-module" and found[0].quality=="epic" and not found[1])
    assert(found[2].name=="speed-module" and found[2].quality=="rare" and not found[3]);drills=drills+1
   end
  end
  assert(drills>0);algorithm.cleanup_last_state{last_state=state,gui={}}
 end
 c.beacon_choice,c.belt_merge_choice=beacon,merge;game.delete_surface(surface)
 log("GUI BIG DRILL: mixed slot qualities preserved in preview and construction")
end
local function gui_test_oil_placement(p,station)
 local surface=game.create_surface(station and "gui-oil-station" or "gui-oil-outlet",{width=160,height=160,autoplace_controls={}})
 surface.request_to_generate_chunks({0,0},2);surface.force_generate_chunk_requests()
 for _,e in pairs(surface.find_entities()) do e.destroy() end
 local tiles={}
 for x=-70,70 do for y=-70,70 do tiles[#tiles+1]={name="grass-1",position={x,y}} end end
 surface.set_tiles(tiles)
 local resources={}
 for _,pos in ipairs{{0,0},{12,8}} do
  resources[#resources+1]=assert(surface.create_entity{name="crude-oil",position=pos,amount=100000})
 end
 for _,preview_only in ipairs{true,false} do
  local state,err=algorithm.on_player_selected_area{player_index=p.index,surface=surface,entities=resources,preview_only=preview_only,
   belt_target={position=station and {x=-19,y=-15} or {x=18.5,y=8.5},direction=defines.direction.north}}
  assert(state,"oil quality test could not select resources: "..helpers.table_to_json(err or {}))
  local layout=algorithm.layouts.oil
  local completed=false
  for _=1,2000 do
   local next_step=layout:tick(state)
   if next_step==false then completed=true;break end
   if type(next_step)=="string" then state._callback=next_step end
  end
  assert(completed and not state.preview_error,"oil output planning: "..helpers.table_to_json(state.preview_error or {}))
  local pumps,poles,pipes=0,0,0
  local counts={};local outlet=false
  for _,entry in ipairs(preview_only and state._preview_specs or state._collected_ghosts) do
   local name=preview_only and entry.inner_name or entry.valid and entry.ghost_name
   if name then counts[name]=(counts[name] or 0)+1 end
   if name=="pipe" or name=="pipe-to-ground" then pipes=pipes+1 end
   if name=="pipe" and entry.position.x==18.5 and entry.position.y==8.5 then outlet=true end
   if name and prototypes.entity[name] and prototypes.entity[name].type=="electric-pole" then
    if name==storage.players[p.index].choices.pole_choice then poles=poles+1
    else assert(station and name=="medium-electric-pole","unexpected field pole") end
   end
   if preview_only and entry.inner_name=="pumpjack" or not preview_only and entry.valid and entry.ghost_name=="pumpjack" then
    local quality=preview_only and entry.quality or entry.quality.name
    assert(quality=="epic","oil quality badge differs from placed pumpjack")
    local plan=entry.insert_plan
    assert(plan and #plan==1 and plan[1].id.name=="speed-module" and plan[1].id.quality=="rare")
    assert(#plan[1].items.in_inventory==1 and plan[1].items.in_inventory[1].stack==1,"pumpjack slot order")
    pumps=pumps+1
   end
  end
  assert(pipes>0,"required oil pipe missing")
  if station then
   assert(counts["train-stop"]==1 and counts["storage-tank"]==9 and counts.pump==12 and counts["medium-electric-pole"]==5 and counts["straight-rail"],"incomplete fluid loading station")
  else assert(outlet and not counts["train-stop"],"direct output did not connect at selected tile") end
  assert(pumps==#resources,"oil quality test lost pumpjacks")
  assert(poles>0,"oil test did not place selected poles")
  algorithm.cleanup_last_state{last_state=state,gui={}}
 end
 game.delete_surface(surface)
 log("GUI OIL QUALITY PASS: mixed module slots, independent qualities, preview and placed epic pumpjacks")
end
script.on_nth_tick(1,function()
 local p=game.get_player(1)
 if not gui_test_tick then
  conf.initialize_global(p.index)
  p.set_controller{type=defines.controllers.god}
  p.force.research_all_technologies()
  p.teleport({0,0});p.zoom=.5
  local d=storage.players[p.index];local c=d.choices
  c.layout_choice="compact";c.mining_layout_choice="compact"
  c.miner_choice="big-mining-drill";c.miner_quality_choice="legendary"
  c.module_choice="speed-module-3";c.module_quality_choice="legendary"
  c.beacon_choice="beacon";c.beacon_module_choice="speed-module-3"
  c.belt_choice="turbo-transport-belt";c.pole_choice="medium-electric-pole"
  c.terrain_mode_choice="avoid";c.cliff_mode_choice="avoid";c.remove_entities_choice=false
  for _,key in ipairs(terrain_options_test.tile_choices) do c[key]=false end
  c.remove_trees_choice=false;c.remove_rocks_choice=false
  c.output_balance_choice=true;c.output_belt_count_choice=8;c.belt_merge_choice=true
  c.belt_load_min_choice=.8;c.belt_load_max_choice=1.1
  gui.show_interface(p)
  -- Changing collection must preserve both the layout and the saved belt settings.
  for _,name in ipairs(d.gui.layout_values) do assert(not name:find("logistics")) end
  select_machine(p,d,"buffer-chest","rare",nil,"mining_output")
  assert(c.layout_choice=="compact" and c.logistics_choice=="buffer-chest" and c.logistics_quality_choice=="rare" and not d.gui.output_settings_root.visible)
  assert(not d.gui.belt_load_root.visible and not d.gui.output_tool.enabled)
  select_machine(p,d,"express-transport-belt","normal",nil,"mining_output")
  assert(d.gui.output_settings_root.visible and c.belt_choice=="express-transport-belt" and c.mining_output_choice=="belt" and c.output_balance_choice and c.belt_merge_choice)
  for _,name in ipairs{"big-electric-pole","substation"} do
   c.pole_choice=name;gui.show_interface(p)
   assert(c.pole_choice=="medium-electric-pole","legacy mining pole was not normalized")
   assert(d.gui.equipment_rows.pole.button.elem_value.name==c.pole_choice)
  end
  assert(d.gui.settings_body.type=="scroll-pane")
  assert(d.gui.tables.terrain.column_count==1,"terrain settings should stack fill and clear rows")
  assert(not d.gui.selections.misc.force_pipe_placement,"redundant forced-pipe checkbox is still shown")
  assert(d.gui.equipment_rows.pipe.root.visible and d.gui.equipment_rows.pipe.button.sprite=="entity/"..c.pipe_choice,"pipe icon selection was removed")
  for _,child in pairs(p.gui.screen.mpp_settings_frame.children) do assert(child.type~="tabbed-pane") end
  local old=p.gui.screen.mpp_settings_frame
  local current_version=d.gui.workflow_version
  d.gui.workflow_version=18;gui.show_interface(p)
  assert(not old.valid and d.gui.workflow_version==current_version,"old GUI not rebuilt")
  assert(d.gui.equipment_rows.miner.button.elem_value.name=="big-mining-drill")
  local slots=d.gui.equipment_rows.miner.summary.children
  assert(#slots==prototypes.entity["big-mining-drill"].get_inventory_size(defines.inventory.mining_drill_modules,"legendary"))
  assert(slots[#slots].elem_value.name=="speed-module-3", "old module settings must fill the drill")
  select_machine(p,d,"big-mining-drill","legendary",{[1]={name="productivity-module",quality="epic"},[3]={name="speed-module",quality="rare"}})
  assert(d.gui.equipment_rows.miner.summary.children[2].elem_value==nil)
  check_big_drills(p,d)
  assert(c.remove_entities_choice==false and c.belt_load_max_choice==1.1,"GUI migration changed settings")
  local row=d.gui.equipment_rows
  for _,role in ipairs{"pipe","pole","lamp"} do assert(row[role].root.parent==row.mining_output.root.parent) end
  c.lamp_quality_choice="rare";c.pipe_quality_choice="epic"
  gui_test_click(p,row.lamp.button)
  assert(c.lamp_choice and row.lamp.button.toggled and not d.gui.equipment_editor)
  gui_test_click(p,row.pipe.button)
  assert(not c.pipes_enabled_choice and not row.pipe.button.toggled and row.lamp.button.toggled)
  gui.show_interface(p)
  assert(not row.pipe.button.toggled and not d.gui.equipment_editor and row.pipe.button.sprite=="entity/pipe")
  gui_test_click(p,row.lamp.button);gui_test_click(p,row.pipe.button)
  assert(not c.lamp_choice and row.pipe.button.toggled and not row.lamp.button.toggled)
  assert(not d.gui.equipment_editor and c.pipe_quality_choice=="epic" and c.lamp_quality_choice=="rare")
  select_machine(p,d,"turbo-transport-belt","rare",nil,"mining_output")
  assert(c.belt_quality_choice=="rare")
  assert(d.gui.selections.misc.remove_entities.type=="sprite-button")
  gui_test_check(p,d.gui.selections.misc.remove_entities,true)
  assert(c.remove_entities_choice==true)
  gui_test_check(p,d.gui.selections.misc.remove_entities,false)
  assert(c.remove_entities_choice==false)
  for _,key in ipairs{"cliff_mode","fill_water","fill_lava","fill_oil_ocean","fill_ice","remove_trees","remove_rocks"} do
   assert(d.gui.selections.misc[key].type=="sprite-button","not a terrain icon: "..key)
   gui_test_check(p,d.gui.selections.misc[key],true)
   assert(c[key.."_choice"]==(key=="cliff_mode" and "remove" or true))
   assert(not c.remove_entities_choice,"independent control changed facility removal")
   gui_test_check(p,d.gui.selections.misc[key],false)
  end
  assert(c.cliff_mode_choice=="avoid" and not c.fill_lava_choice and not c.remove_trees_choice)
  local filter=d.gui.equipment_rows.ore_filter_resource
  assert(filter.title.type=="label" and filter.button.enabled and filter.button.elem_value==nil)
  for attempt=1,2 do
   gui_test_click(p,filter.button)
   local ed=d.gui.equipment_editor
   for i,entry in ipairs(ed.options) do if entry.name=="iron-ore" then gui_test_click(p,assert(find_tag(ed.entities,"mpp_pick_entity",i)));break end end
   gui_test_click(p,assert(find_tag(ed.settings,"mpp_pick_confirm",true)))
   assert(c.ore_filtering_choice and filter.button.elem_value=="iron-ore")
   if attempt==1 then
    script.get_event_handler(defines.events.on_gui_click){player_index=p.index,element=filter.button,button=defines.mouse_button_type.right}
    assert(not c.ore_filtering_choice and c.ore_filter_resource_choice=="none" and filter.button.elem_value==nil)
   end
  end
  gui_test_check(p,d.gui.belt_load_toggle,false)
  assert(not c.belt_merge_choice and not d.gui.belt_load_fields.max.enabled)
  gui_test_check(p,d.gui.belt_load_toggle,true)
  assert(c.belt_merge_choice and d.gui.belt_load_fields.max.enabled)
  gui_test_check(p,d.gui.output_modes.station,true)
  assert(c.output_station_choice and d.gui.output_train_fields.wagon.enabled and not d.gui.output_count.enabled)
  gui_test_check(p,d.gui.output_modes.balance,true)
  assert(not c.output_station_choice and not d.gui.output_train_fields.wagon.enabled and d.gui.output_count.enabled)
  -- Opening terrain options must keep both the layout and output accessible.
  gui_test_click(p,d.gui.groups.other.arrow)
  assert(d.gui.groups.other.fields.visible and d.gui.groups.layout.fields.visible and d.gui.groups.output.fields.visible)
  assert(d.gui.equipment_rows.miner.root.visible and d.gui.section.terrain.visible and d.gui.output_settings_root.visible)
  gui_test_click(p,d.gui.groups.other.arrow)
  gui_test_click(p,d.gui.select_tool)
  assert(d.input_mode=="select")
  local close=assert(find_tag(p.gui.screen.mpp_settings_frame.mpp_titlebar,"mpp_close",true))
  gui_test_click(p,close)
  assert(not p.gui.screen.mpp_settings_frame.visible and not d.input_mode)
  gui.show_interface(p)
  p.gui.screen.mpp_settings_frame.location={24,64}
  gui_test_tick=game.tick+30;gui_test_phase=1
  log("GUI DISPLAY: "..p.display_resolution.width.."x"..p.display_resolution.height.." scale="..p.display_scale)
  log("GUI CHECKS PASS: migration, checkboxes, independent terrain, output settings, single-page groups and close")
  return
 end
 if game.tick<gui_test_tick then return end
 local d=storage.players[p.index]
 if gui_test_phase==1 then
  gui_test_capture(p,"equipment")
 elseif gui_test_phase==2 then
  gui_test_check(p,d.gui.output_modes.station,true)
  gui_test_check(p,d.gui.selections.misc.remove_entities,true)
 elseif gui_test_phase==3 then
  gui_test_check(p,d.gui.selections.misc.fill_water,true)
  assert(d.gui.selections.misc.fill_water.icons.mark.visible and d.gui.selections.misc.fill_water.icons.material.sprite=="item/landfill")
  assert(not d.gui.selections.misc.fill_lava.icons.mark.visible)
  gui_test_check(p,d.gui.selections.misc.fill_ice,true)
  local ice=d.gui.selections.misc.fill_ice
  assert(ice.icons.mark.visible and ice.icons.material.sprite=="item/ice-platform")
  gui_test_capture(p,"station")
 elseif gui_test_phase==4 then
  gui_test_click(p,d.gui.groups.layout.arrow)
  assert(not d.gui.groups.layout.fields.visible and d.gui.groups.output.fields.visible)
  gui_test_check(p,d.gui.station_sync,true)
  assert(d.choices.station_sync_choice and d.gui.station_sync.enabled)
  gui_test_capture(p,"station-focus")
 elseif gui_test_phase==5 then
  gui_test_check(p,d.gui.station_sync,false)
  gui_test_click(p,d.gui.groups.layout.arrow)
  select_machine(p,d,"pumpjack","epic",{[2]={name="speed-module",quality="rare"}})
  assert(d.choices.layout_choice=="oil" and d.gui.equipment_rows["pipe-to-ground"].root.visible and d.gui.output_settings_root.visible and not d.gui.equipment_rows.pipe.root.visible)
  for _,name in ipairs{"big-electric-pole","substation"} do
   select_machine(p,d,name,"rare",nil,"pole")
   assert(d.choices.pole_choice==name and gui_oil_config.get(d).choices.pole_choice==name,"oil pole choice was not retained")
  end
  local oil=gui_oil_config.get(d)
  for _,key in ipairs{"pipe-to-ground","heat-pipe"} do
   local control=d.gui.equipment_rows[key].button
   assert(control.type=="sprite-button" and control.toggled)
   gui_test_click(p,control);assert(oil.choices[key.."_choice"]=="none" and not control.toggled)
   gui_test_click(p,control);assert(oil.choices[key.."_choice"]==key and control.toggled and not d.gui.equipment_editor)
  end
  assert(d.gui.equipment_rows.miner.button.elem_value.quality=="epic")
  assert(d.gui.equipment_rows.miner.summary.children[2].elem_value.quality=="rare")
  assert(d.choices.miner_quality_choice=="legendary")
  gui_test_check(p,d.gui.output_modes.direct,true);gui_test_oil_placement(p,false)
  gui_test_check(p,d.gui.output_modes.station,true);gui_test_oil_placement(p,true)
 elseif gui_test_phase==6 then
  gui_test_capture(p,"oil")
 elseif gui_test_phase==7 then
  select_machine(p,d,"big-mining-drill","legendary")
  assert(d.choices.layout_choice~="oil" and d.gui.output_settings_root.visible)
  assert(d.choices.pole_choice=="medium-electric-pole","returning to mining retained an unsupported pole")
  log("GUI POLE MODES PASS: disabled mining poles, legacy choices, oil substation placement and switching back")
  assert(d.gui.equipment_rows.miner.summary.children[1].elem_value.name=="productivity-module")
  assert(d.gui.equipment_rows.miner.summary.children[3].elem_value.quality=="rare")
 elseif gui_test_phase==8 then
  local surface=game.create_surface("gui-summary",{width=256,height=256,autoplace_controls={}})
  surface.request_to_generate_chunks({0,0},4);surface.force_generate_chunk_requests()
  for _,e in pairs(surface.find_entities()) do e.destroy() end
  local tiles={};for x=-90,90 do for y=-60,60 do tiles[#tiles+1]={name="grass-1",position={x,y}} end end
  surface.set_tiles(tiles);p.teleport({0,0},surface);p.zoom=.65
  local resources={}
  for x=-12,19 do for y=-14,13 do
   resources[#resources+1]=surface.create_entity{name="iron-ore",amount=2000,position={x+.5,y+.5}}
  end end
  local c=d.choices
  c.direction_choice="east";c.belt_merge_choice=false;c.beacon_choice="none";c.ore_filtering_choice=false
  c.output_station_choice=false;c.output_balance_choice=false;c.statistics_choice=false
  gui.show_interface(p)
  assert(preview.select{player_index=p.index,surface=surface,entities=resources})
 elseif gui_test_phase==9 then
  local v=d.preview
  if v.refresh_at or v.render_job or #storage.tasks>0 then return end
  assert(v.ready and v.summary.drills>0 and v.summary.delivered>0 and v.summary.production>=v.summary.delivered)
  assert(d.gui.summary.root.visible and d.gui.preview_apply.visible and not d.gui.preview_force.visible)
  gui_test_click(p,d.gui.summary.toggle)
  assert(d.gui.summary.details.visible and #d.gui.summary.details.children>0)
  gui_test_capture(p,"summary")
 elseif gui_test_phase==10 then
  gui_test_click(p,d.gui.output_tool)
  assert(d.input_mode=="output" and preview.set_belt_target(d,{position={x=48.5,y=.5},direction=defines.direction.east}))
 elseif gui_test_phase==11 then
  local v=d.preview
  if v.refresh_at or v.render_job or #storage.tasks>0 then return end
  assert(v.ready and v.summary.entities>v.previous_summary.entities and d.gui.clear_output.visible)
  gui_test_click(p,d.gui.fold_button)
  assert(d.preview==v and d.input_mode=="output" and not d.gui.settings_content.visible)
  assert(d.gui.summary.root.visible and not d.gui.summary.details.visible and d.gui.preview_apply.enabled)
  gui_test_capture(p,"folded")
 elseif gui_test_phase==12 then
  gui_test_click(p,d.gui.clear_output)
  assert(d.preview and not d.preview.belt_target and not d.input_mode and not d.gui.preview_apply.enabled)
 elseif gui_test_phase==13 then
  local v=d.preview
  if v.refresh_at or v.render_job or #storage.tasks>0 then return end
  assert(v.ready and v.summary.entities<v.previous_summary.entities and not d.gui.clear_output.visible)
  gui_test_click(p,d.gui.fold_button)
  assert(d.gui.settings_content.visible and d.gui.summary.details.visible)
  gui_test_capture(p,"restored")
 elseif gui_test_phase==14 then
  gui_test_click(p,d.gui.preview_cancel)
  assert(not d.preview and not d.gui.summary.root.visible and not d.gui.preview_apply.visible)
  log("GUI SCENE COMPLETE: compact mining, station and oil captured")
 end
 gui_test_phase=gui_test_phase+1;gui_test_tick=game.tick+30
end)
