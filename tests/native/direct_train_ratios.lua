-- Exercise the planner and a scheduled train stopping at the generated stop.
local direct_util=require("mpp.mpp_util")
local direct_forced=require("mpp.forced_build")
local direct_rods=require("mpp.lightning_rods")
local direct_cases={}
for _,heads in ipairs{1,2,4} do for _,wagons in ipairs{1,2,4,8} do
 direct_cases[#direct_cases+1]={"west",heads,wagons,0,"double"}
end end
for _,case in ipairs{{1,3,0},{2,6,0},{1,7,0},{1,9,0},{1,4,1},{2,4,1},{2,8,2},{4,16,0},{8,16,8}} do
 direct_cases[#direct_cases+1]={"west",case[1],case[2],case[3],"double"}
end
local report={cases={},sample_ticks=600,mining_productivity_bonus=0,loading_sides=2,fuel="rocket-fuel"}
local connections=require("mpp.pole_connections")
local direct_index,direct_live=0,nil
local function direct_run(state)
 for _=1,20000 do
  local layout=algorithm.layouts[state.layout_choice]
  local result=layout:tick(state)
  if result==false then return end
  if result~=true then state._callback=assert(result) end
 end
 error("planner did not finish")
end
-- Only the two common ends are extended by the test railway.
local function direct_test_line(surface,force,entry,exit,facing,cars)
 assert(entry.direction==(facing+4)%16 and exit.direction==(facing+12)%16,"both mainlines must be perpendicular to the platforms")
 assert(entry.width==13 and exit.width==13,"flat ground should use the tightest native quarter turn")
 local function at(port,n)
  local d=direct_util.direction_coord[port.direction]
  return {x=port.x+d.x*n,y=port.y+d.y*n}
 end
 for _,lane in ipairs{{entry,-1},{exit,1}} do
  local port=lane[1]
  for n=2,7*cars+22,2 do
   local pos=at(port,n*lane[2]);assert(surface.create_entity{name="straight-rail",direction=port.direction%8,position=pos,force=force})
  end
 end
 local d=direct_util.direction_coord[exit.direction]
 local p=at(exit,2*math.ceil((7*cars+12)/2));local end_stop=assert(surface.create_entity{name="train-stop",direction=exit.direction,position={p.x-2*d.y,p.y+2*d.x},force=force})
 end_stop.backer_name="Verification exit";assert(end_stop.connected_rail)
 return {surface=surface,force=force,entry=entry,exit_stop=end_stop,facing=entry.direction}
end

local function direct_dispatch(line,stop,case)
 local wagons,head={};local consist={};local d=direct_util.direction_coord[line.facing]
 for i=1,case[2]+case[3]+case[4] do
  local wagon=i>case[2] and i<=case[2]+case[3];local n=8+7*(i-1)
  local entity=assert(line.surface.create_entity{name=wagon and "cargo-wagon" or "locomotive",position={line.entry.x-d.x*n,line.entry.y-d.y*n},direction=(i>case[2]+case[3] and line.facing+8 or line.facing)%16,force=line.force})
  if wagon then wagons[#wagons+1]=entity else entity.get_fuel_inventory().insert{name="rocket-fuel",count=3} end
  consist[#consist+1]=entity;head=head or entity
 end
 assert(#head.train.carriages==#consist,"incomplete train")
 for _,e in ipairs(consist) do assert(e.train.id==head.train.id,"uncoupled rolling stock") end
 head.train.schedule={current=1,records={{station=stop.backer_name,wait_conditions={{type="time",ticks=18000}}},{station=line.exit_stop.backer_name,wait_conditions={{type="time",ticks=18000}}}}};head.train.manual_mode=false
 return {head=head,stop=stop,wagons=wagons,consist=consist}
end

local function direct_begin(case)
 local label=case[2].."-"..case[3]..(case[4]>0 and "-"..case[4] or "");log("RATIO BEGIN "..label)
 local player=game.get_player(1);conf.initialize_global(player.index)
 player.set_controller{type=defines.controllers.god};local force=player.force;force.research_all_technologies();force.mining_drill_productivity_bonus=0
 assert(force.mining_drill_productivity_bonus==0)
 local surface=game.planets.fulgora.surface or game.planets.fulgora.create_surface()
 -- The external verification stop and lead tracks are outside the protected mine.
 surface.daytime=0;surface.freeze_daytime=true
 local area={{-155,-82},{155,288}}
 if direct_index==1 then
  surface.request_to_generate_chunks({0,96},7);surface.force_generate_chunk_requests()
 end
 for _,e in pairs(surface.find_entities_filtered{area=area,type={"locomotive","cargo-wagon"}}) do e.destroy() end
 for _,e in pairs(surface.find_entities_filtered{area=area}) do e.destroy() end
 if direct_index==1 then
  local tiles={};for y=-82,287 do for x=-155,154 do tiles[#tiles+1]={name="fulgoran-sand",position={x,y}} end end;surface.set_tiles(tiles)
 end
 player.teleport({130,90},surface)
 local ore="scrap";local resources={}
 local function patch(radius)
  for _,e in ipairs(resources) do e.destroy() end;resources={}
  for y=-26,26 do for x=-radius+1,radius-1 do
   if (x/radius)^4+(y/27)^6 < 1+.09*math.sin(.51*x+.39*y) then
    resources[#resources+1]=assert(surface.create_entity{name=ore,position={x+.5,y+.5},amount=10000})
   end
  end end
 end
 patch(22)
 local data=storage.players[player.index];local c=data.choices
 c.layout_choice="direct_train";c.mining_layout_choice=c.layout_choice;c.miner_choice="big-mining-drill";c.lightning_rod_choice=true
 c.direction_choice,c.output_locomotive_count_choice,c.output_wagon_count_choice,c.output_rear_count_choice,c.output_loading_side_choice=table.unpack(case)
 c.lamp_choice=true;c.belt_merge_choice=true;c.output_station_choice=true;c.beacon_choice="beacon"
 gui.show_interface(player)
 assert(data.gui.station_options.visible and not data.gui.output_mode_row.visible)
 assert(data.gui.equipment_rows.lightning_rod.button.toggled)
 local function plan(preview_only)
  local state,err=algorithm.on_player_selected_area{player_index=player.index,surface=surface,entities=resources,preview_only=preview_only}
  assert(state,helpers.table_to_json(err or {}));direct_run(state);assert(not state.preview_error,helpers.table_to_json(state.preview_error or {}));return state
 end
 local preview=assert(algorithm.on_player_selected_area{player_index=player.index,surface=surface,entities=resources,preview_only=true})
 direct_run(preview)
 local original=not preview.preview_error;local state=preview
 if not original then
  assert(preview.preview_error[1]=="mpp.direct_train_space" and #preview._preview_specs==0,"unexpected preview failure "..helpers.table_to_json(preview.preview_error))
  patch(71);state=plan(true)
 end
 local ghosts=direct_index%2==0 and plan(false)._collected_ghosts or nil
 if not ghosts then assert(direct_forced.apply(state,defines.build_mode.superforced));ghosts=state._collected_ghosts end
 while storage.pole_jobs do connections.tick() end
 local counted={};local function id(name,p) return name..":"..p.x..","..p.y end
 for _,ghost in ipairs(ghosts) do counted[id(ghost.ghost_name,ghost.position)]=true end
 for _,spec in ipairs(state._preview_specs) do assert(counted[id(spec.inner_name,spec.position)],"Apply missed "..id(spec.inner_name,spec.position)) end
 assert(#ghosts==#state._preview_specs)
 local drills,rods,poles,stops={},{},{},{}
 for _,ghost in ipairs(ghosts) do
  local n=ghost.ghost_name;local _,e=ghost.silent_revive{raise_revive=true};assert(e,"revive "..n)
  if n=="train-stop" then stops[#stops+1]=e elseif n=="big-mining-drill" then drills[#drills+1]=e
  elseif n=="lightning-rod" then rods[#rods+1]=e elseif e.type=="electric-pole" then poles[#poles+1]=e end
  assert(e.type~="transport-belt" and e.type~="inserter" and e.type~="container")
 end
 assert(#stops==state.direct_track_count and #stops>=3,"expected several independent tracks")
 local sides=case[5]=="double" and 2 or 1
 assert(#drills==case[3]*#stops*sides,"missing drill on a selected side");assert(#rods>0,"no rods")
 for _,stop in ipairs(stops) do assert(stop.connected_rail,"disconnected stop") end
 for _,s in ipairs(state._preview_specs) do
  local covered=false
  for _,rod in ipairs(rods) do if (rod.position.x-s.position.x)^2+(rod.position.y-s.position.y)^2<=225 then covered=true end end
  assert(covered,"unprotected "..s.inner_name)
 end
 local supply=surface.create_entity{name="electric-energy-interface",position={145,-60},force=force}
 supply.power_production=1e11;supply.electric_buffer_size=1e11;supply.energy=1e11
 local source=surface.create_entity{name="big-electric-pole",position={147,-60},force=force}
 assert(source.get_wire_connector(defines.wire_connector_id.pole_copper,true).connect_to(poles[1].get_wire_connector(defines.wire_connector_id.pole_copper,true),false,defines.wire_origin.script))
 local line=direct_test_line(surface,force,state.direct_entry,state.direct_exit,stops[1].direction,case[2]+case[3]+case[4])
 table.sort(stops,function(a,b) return a.position.y<b.position.y end)
 for _,stop in ipairs(stops) do assert(stop.backer_name==stops[1].backer_name and stop.trains_limit==1) end
 log("JUNCTION test rows="..#stops.." width="..state.direct_entry.width)
 local result={formation=label,front_locomotives=case[2],wagons=case[3],rear_locomotives=case[4],original_patch_fits=original,patch_width=original and 43 or 141,patch_height=53,tracks=#stops,drills=#drills,exited=0,ore_tiles=#resources,entry=state.direct_entry,exit=state.direct_exit}
 return {line=line,stops=stops,trains={},ore=ore,drills=drills,sides=sides,last=game.tick,result=result}

end
script.on_nth_tick(1,function()
 if not direct_live then
  direct_index=direct_index+1;local case=direct_cases[direct_index]
  if not case then if direct_index==#direct_cases+1 then log("PLACEMENT COMPLETE: consist ratio matrix") end;return end
  direct_live=direct_begin(case);game.speed=16
 else
  local a=direct_live
  local latest=a.trains[#a.trains]
  if game.tick-a.last>2400 then error("train stuck, phase="..tostring(a.leaving).." car="..#a.trains.." state="..tostring((a.leaving and a.trains[a.leaving] or latest).head.train.state)) end
  if a.leaving then
   local train=a.trains[a.leaving].head.train
   if train.station==a.line.exit_stop then
    assert(#train.carriages==#a.trains[a.leaving].consist,"lost cars on departure");a.result.exited=a.result.exited+1
    for _,car in ipairs(train.carriages) do car.destroy() end
    a.leaving=a.leaving+1;a.last=game.tick
    if a.leaving>#a.trains then
     assert(a.result.exited==a.result.tracks);report.cases[#report.cases+1]=a.result
     helpers.write_file("consist-results.json",helpers.table_to_json(report),false);log("RATIO PASS "..helpers.table_to_json(a.result));direct_live=nil;return
    end
    a.trains[a.leaving].head.train.go_to_station(2)
   end
   return
  end
  if latest and not latest.head.train.station then return end
  if #a.trains<#a.stops then
   a.trains[#a.trains+1]=direct_dispatch(a.line,a.stops[#a.trains+1],direct_cases[direct_index]);a.last=game.tick;return
  end
  if not a.baseline then
   a.baseline={};a.measure_at=game.tick
   for _,t in ipairs(a.trains) do for _,w in ipairs(t.wagons) do a.baseline[w.unit_number]=w.get_item_count(a.ore) end end
   return
  end
  if game.tick-a.measure_at<report.sample_ticks then return end
  local minimum,maximum=math.huge,0;local total=0
  local feeders,docked={},{}
  for _,drill in ipairs(direct_live.drills) do
   local wagon=drill.drop_target
   assert(wagon and wagon.name=="cargo-wagon","missed cargo wagon")
   local directions=feeders[wagon.unit_number] or {}
   assert(not directions[drill.direction],"two drills on the same side of a wagon")
   directions[drill.direction]=true;feeders[wagon.unit_number]=directions
  end
  for _,train in ipairs(direct_live.trains) do
   local stop=assert(train.head.train.station)
   assert(stop.backer_name==a.stops[1].backer_name and not docked[stop.unit_number],"incorrect platform assignment")
   docked[stop.unit_number]=true
   local c=direct_cases[direct_index];local p=train.head.position
   for i,e in ipairs(train.consist) do
    assert(e.train.id==train.head.train.id and math.abs(e.position.y-p.y)<.05 and math.abs(e.position.x-p.x-7*(i-1))<.1,"car not aligned at stop")
    assert(e.orientation==(i>c[2]+c[3] and .25 or .75),"incorrect parked stock orientation")
   end
   for _,wagon in ipairs(train.wagons) do
    local delta=wagon.get_item_count(a.ore)-a.baseline[wagon.unit_number];assert(delta>0,"wagon not loading during measurement")
    minimum=math.min(minimum,delta);maximum=math.max(maximum,delta);total=total+delta
    local directions=feeders[wagon.unit_number] or {}
    assert(table_size(directions)==direct_live.sides,"wagon missing a feed from a selected side")
    if direct_live.sides==2 then
     assert(directions[(stop.direction+4)%16] and directions[(stop.direction+12)%16],"drills do not face each other")
    end
   end
  end
  a.result.min_per_wagon=minimum;a.result.max_per_wagon=maximum;a.result.total_items=total;a.result.wagons_checked=#a.trains*a.result.wagons
  log("PLACEMENT direct train PASS "..direct_cases[direct_index][1].." simultaneous trains="..#direct_live.trains)
  a.leaving=1;a.last=game.tick;a.trains[1].head.train.go_to_station(2)
 end
end)
