local cache_test=require("mpp.preview_output_cache")
require("mpp.preview_construction").budget=128 -- force several serializable construction batches in this fixture
local renderer=require("mpp.preview_renderer")
local render_step=renderer.step
renderer.step=function(draft,job,limit)
 if draft.render_job==job then limit=math.min(limit,128) end
 return render_step(draft,job,limit)
end
local original_refresh=cache_test.refresh
cache_test.refresh=function(state)
 if not state._output_work and not state._routing_job then storage.preview_cache_test.refreshes=storage.preview_cache_test.refreshes+1 end
 return original_refresh(state)
end
local created_save=false
local checkpoints={saved=true,["saved-route"]=true,["saved-output"]=true,["saved-rank"]=true,["saved-apply"]=true}
local original_runner=task_runner_handler
task_runner_handler=function(event)
 local t=storage.preview_cache_test
 if t and checkpoints[t.phase] then
  if created_save then return end
  local d=storage.players[1]
  if t.phase=="saved" then
   assert(d.preview.render_job and not d.preview.ready,"unfinished rendering job lost during save/reload")
   assert(d.preview.render_job.retained_prefix==t.render_prefix,"reused sprite prefix changed on reload")
   assert(not preview.apply(d) and not preview.apply(d,defines.build_mode.superforced),"Apply accepted a partial restored render")
   t.phase="resume-render"
  elseif t.phase=="saved-route" then
   assert(storage.tasks[1]._routing_job.context.bundle.next_lane>1,"route reservations lost on reload")
   t.phase="reloaded"
  elseif t.phase=="saved-rank" then
   local task=storage.tasks[1]
   assert(task._callback=="layout_attempts" and task.attempt_index==t.rank_index
    and #task.saved_attempts==t.rank_count and not task.saved_attempts[1].miners,"candidate ranking changed on reload")
   t.phase="applied"
  elseif t.phase=="saved-apply" then
   local task=storage.tasks[1]
   assert(task._apply_after_preview and task._connection_index==t.apply_index and task._connection_first==t.apply_first,
    "Apply validation lost its position on reload")
   t.phase="applied"
  else
   assert(storage.tasks[1] and storage.tasks[1]._output_work,"unfinished output construction lost during save/reload")
   assert(storage.tasks[1]._render_prep.bounds_index==t.prepared_index,"staged topology changed on reload")
   t.phase="reloaded"
  end
 end
 return original_runner(event)
end

local function snapshot(specs)
 local result={}
 for _,s in ipairs(specs) do if s.name=="entity-ghost" then
  local p=s.position
  result[#result+1]=helpers.table_to_json{name=s.inner_name,x=p.x or p[1],y=p.y or p[2],
   direction=s.direction,quality=s.quality or "normal",kind=s.type,
   input_priority=s.input_priority or "none",output_priority=s.output_priority or "none",filter=s.filter}
 end end
 table.sort(result);return table.concat(result,"\n")
end
local function start()
 local p=game.get_player(1)
 conf.initialize_global(p.index);p.set_controller{type=defines.controllers.god}
 local surface=game.create_surface("preview-output-cache-test",{width=400,height=400,autoplace_controls={}})
 surface.request_to_generate_chunks({0,0},6);surface.force_generate_chunk_requests()
 for _,e in pairs(surface.find_entities()) do e.destroy() end
 local tiles={};for x=-180,180 do for y=-180,180 do tiles[#tiles+1]={name="grass-1",position={x,y}} end end
 surface.set_tiles(tiles);p.teleport({0,0},surface)
 p.force.research_all_technologies();p.force.mining_drill_productivity_bonus=4;p.force.belt_stack_size_bonus=3
 local d=storage.players[1];local c=d.choices
 c.layout_choice="compact";c.direction_choice="west";c.miner_choice="big-mining-drill";c.miner_quality_choice="normal"
 c.module_choice="speed-module-3";c.module_quality_choice="normal";c.beacon_choice="none"
 c.belt_choice="express-transport-belt";c.belt_quality_choice="normal";c.pole_choice="medium-electric-pole";c.pole_quality_choice="normal"
 c.belt_merge_choice=true;c.belt_load_min_choice=0.8;c.belt_load_max_choice=1.1
 c.belt_planner_choice=true;c.output_balance_choice=true;c.output_belt_count_choice=8;c.output_station_choice=false
 c.terrain_mode_choice="fill";c.cliff_mode_choice="remove";c.remove_entities_choice=false;c.remove_trees_choice=true
 local resources={}
 for x=0,119 do for y=0,95 do resources[#resources+1]=surface.create_entity{name="iron-ore",position={x+.5,y+.5},amount=100000} end end
 storage.preview_cache_test={phase="base",refreshes=0,surface=surface,resources=resources,changes=0}
 gui.show_interface(p)
 preview.select{player_index=1,surface=surface,entities=resources}
 game.speed=20
end
script.on_nth_tick(1,function()
 if not storage.preview_cache_test then start();return end
 local t=storage.preview_cache_test;local d=storage.players[1];local v=d.preview;local p=game.get_player(1)
 if t.phase=="done" or checkpoints[t.phase] and created_save then return end
 local task=storage.tasks[1]
 local route=task and task._routing_job
 if t.phase=="applied" and not t.rank_index and task and task._callback=="layout_attempts" and task.attempt_index>1 then
  t.rank_index,t.rank_count=task.attempt_index,#task.saved_attempts
  t.phase="saved-rank";created_save=true
  game.server_save("preview-output-cache-checkpoint")
  log("OUTPUT CACHE CHECKPOINT REQUESTED DURING RANKING")
  return
 end
 if t.phase=="applied" and not t.apply_index and task and task._apply_after_preview and task._connection_index then
  assert(task._connection_first and #task._preview_specs>=task._connection_first,"empty validation batch")
  t.apply_index,t.apply_first=task._connection_index,task._connection_first
  t.phase="saved-apply";created_save=true
  game.server_save("preview-output-cache-checkpoint")
  log("OUTPUT CACHE CHECKPOINT REQUESTED DURING APPLY VALIDATION")
  return
 end
 if t.phase=="reloaded" and not t.route_saved and route and route.context and route.context.bundle and route.context.bundle.next_lane then
  t.route_saved=true;t.phase="saved-route";created_save=true
  game.server_save("preview-output-cache-checkpoint")
  log("OUTPUT CACHE CHECKPOINT REQUESTED DURING ROUTING")
  return
 end
 if t.phase=="reloaded" and storage.tasks[1] and storage.tasks[1]._output_work
  and storage.tasks[1]._output_work.next_spec>1 and not t.output_saved then
  t.prepared_index=task._render_prep.bounds_index
  assert(t.prepared_index>1,"output construction did not prepare any topology")
  t.output_saved=true;t.phase="saved-output";created_save=true
  game.server_save("preview-output-cache-checkpoint")
  log("OUTPUT CACHE CHECKPOINT REQUESTED DURING CONSTRUCTION")
  return
 end
 if t.phase=="full" and v and v.render_job and v.render_job.next_spec>1 then
  assert(snapshot(v.specs)==t.expected,"cached and full planning differ before render save")
  t.render_prefix=v.render_job.retained_prefix
  assert(t.render_prefix>0,"redraw did not retain the previous sprite prefix")
  t.phase="saved";created_save=true
  game.server_save("preview-output-cache-checkpoint")
  log("OUTPUT CACHE CHECKPOINT REQUESTED DURING RENDER")
  return
 end
 if #storage.tasks>0 or v and (v.refresh_at or v.render_job or v.output_job) then return end
 if t.phase=="base" then
  assert(v.ready and v.output_basis,"initial mining basis missing")
  preview.set_belt_target(d,{position={x=-90.5,y=18.5},direction=defines.direction.west});t.phase="cached"
 elseif t.phase=="cached" then
  assert(v.ready and t.refreshes==1,"initial output did not reuse mining geometry")
  t.expected=snapshot(v.specs);preview.request(d);t.phase="full"
 elseif t.phase=="full" then
  error("save/reload fixture did not produce a chunked render: "..#v.specs.." specs, error="..serpent.line(v.error))
 elseif t.phase=="resume-render" then
  assert(v.ready and v.output_basis and snapshot(v.specs)==t.expected,"resumed rendering changed the mining layout")
  t.before=t.refreshes
  preview.set_belt_target(d,{position={x=-94.5,y=20.5},direction=defines.direction.west});t.phase="reloaded"
 elseif t.phase=="reloaded" then
  assert(v.ready and t.refreshes==t.before+1,"reloaded cache was not reusable")
  t.expected=snapshot(v.specs);preview.request(d);t.phase="reload-full"
 elseif t.phase=="reload-full" then
  assert(v.ready and snapshot(v.specs)==t.expected,"reloaded cache changed geometry")
  log("OUTPUT CACHE RELOAD PASS")
  t.phase="mutate"
 elseif t.phase=="mutate" then
  assert(v.ready,"mutation left invalid output: "..helpers.table_to_json(v.error or {}))
  t.changes=t.changes+1
  if t.changes==1 then
   t.blocker=t.surface.create_entity{name="steel-chest",position={x=-15.5,y=-15.5},force=p.force}
  elseif t.changes==2 then p.force.mining_drill_productivity_bonus=p.force.mining_drill_productivity_bonus+0.125
  elseif t.changes==3 then t.resources[1].amount=t.resources[1].amount-1
  elseif t.changes==4 then d.choices.output_belt_count_choice=16
  elseif t.changes==5 then d.choices.belt_load_max_choice=1.2
  else
   for _,piece in ipairs(v.specs) do
    if piece.inner_name=="big-mining-drill" then
     t.tree=t.surface.create_entity{name="tree-01",position=piece.position,force="neutral"}
     break
    end
   end
   assert(t.tree and not t.tree.to_be_deconstructed(p.force),"missing tree before Apply")
   t.expected=snapshot(v.specs);assert(preview.apply(d));t.phase="applied";return
  end
  t.before=t.refreshes
  preview.set_belt_target(d,{position={x=-94.5-t.changes,y=20.5},direction=defines.direction.west});t.phase="invalidated"
 elseif t.phase=="invalidated" then
  assert(v.ready,"invalidated preview failed: "..helpers.table_to_json(v.error or {}))
  assert(t.refreshes==t.before,"mining change reused stale cache")
  t.expected=snapshot(v.specs);preview.request(d);t.phase="mutation-full"
 elseif t.phase=="mutation-full" then
  assert(v.ready and snapshot(v.specs)==t.expected,"invalidation differs from a full replan")
  t.phase="mutate"
 elseif t.phase=="applied" then
  assert(t.rank_index,"Apply did not yield during ranking")
  assert(t.apply_index,"Apply validation never yielded between connection batches")
  assert(not v and d.last_state,"Apply did not complete")
  assert(t.tree.valid and t.tree.to_be_deconstructed(p.force),"occupied drill footprint skipped deconstruction")
  local actual={}
  for _,e in pairs(t.surface.find_entities_filtered{type="entity-ghost"}) do
   actual[#actual+1]={name="entity-ghost",inner_name=e.ghost_name,position=e.position,direction=e.direction,quality=e.quality.name,
    type=e.ghost_type=="underground-belt" and e.belt_to_ground_type or nil,
    input_priority=e.ghost_type=="splitter" and e.splitter_input_priority or nil,
    output_priority=e.ghost_type=="splitter" and e.splitter_output_priority or nil,
    filter=e.ghost_type=="splitter" and e.splitter_filter or nil}
  end
  helpers.write_file("cache-expected.txt",t.expected,false);helpers.write_file("cache-actual.txt",snapshot(actual),false)
  assert(snapshot(actual)==t.expected,"cached preview and Apply differ")
  script.get_event_handler(defines.events.on_gui_click){player_index=1,element=d.gui.undo_button,button=defines.mouse_button_type.left}
  assert(t.surface.count_entities_filtered{type="entity-ghost"}==0,"Undo leaked ghosts")
  assert(t.tree.valid and not t.tree.to_be_deconstructed(p.force),"Undo left a tree marked for deconstruction")
  t.phase="done"
  log("OUTPUT CACHE COMPLETE: reload, five invalidations, full-plan parity, Apply and Undo")
 end
end)
