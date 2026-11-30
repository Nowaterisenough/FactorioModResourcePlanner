-- Build the real oil preview on a separate surface and feed the projected pole network
-- from one electric-energy-interface. Every wagon must receive oil produced by
-- the field after a fueled train reaches the native train stop.
local connections=require("mpp.pole_connections")
local test_poles,test_stop
local vendor=require('oil.vendor.planner')
local station_pumps,station_wagons,station_train,station_source={},{},nil,nil
script.on_nth_tick(1,function(event)
 if not station_train then
  storage.oil_station_test_start=event.tick
  local s=game.create_surface('fluid-station-delivery',{width=256,height=160,autoplace_controls={}});s.request_to_generate_chunks({40,0},4);s.force_generate_chunk_requests()
  for _,ent in pairs(s.find_entities_filtered{area={{-50,-45},{100,35}}}) do ent.destroy() end
  local tiles={};for y=-45,35 do for x=-50,100 do tiles[#tiles+1]={name='grass-1',position={x,y}} end end;s.set_tiles(tiles)
  local patches={};for _,pos in ipairs{{-14,-15},{-3,-6},{4,-16}} do patches[#patches+1]=s.create_entity{name='crude-oil',position=pos,amount=400000} end
  local state={surface=s,player={force=game.forces.player,mod_settings={}},preview_only=true,resources=patches,_collected_ghosts={},oil_output_station_choice=true,output_rear_count_choice=1,
   belt_target={position={x=1,y=1},direction=0},oil_settings={choices={['basic-fluid_pumpjack_choice']='pumpjack',pipe_choice='pipe',['pipe-to-ground_choice']='pipe-to-ground',['heat-pipe_choice']='none',beacon_choice='none',pole_choice='none'},qualities={}}}
  local specs={};for i=1,10000 do
   local result=vendor.step(state,{message=function(msg) if msg[1]~='mpp-oil.msg_count_patches' then log(helpers.table_to_json(msg)) end end,module_plan=function() end,on_preview=function(spec) specs[#specs+1]=spec end,on_blocked=function() error('unexpected blocked oil output') end})
   if result~=nil then assert(result);break end
  end
  local poles,tanks,jacks={},{},{};local stop;local service_poles=0
  local front,rear=math.huge,-math.huge
  for _,q in ipairs(specs) do
   local spec={name=q.inner_name,position=q.position,direction=q.direction,force='player'};assert(s.can_place_entity(spec),q.inner_name..' '..helpers.table_to_json(q.position));local ent=assert(s.create_entity(spec));
   if ent.type=='storage-tank' then tanks[#tanks+1]=ent end
   if ent.type=='pump' then station_pumps[#station_pumps+1]=ent end
   if ent.type=='mining-drill' then jacks[#jacks+1]=ent end
   if ent.type=='electric-pole' then
    poles[#poles+1]=ent
    if ent.name=='medium-electric-pole' and ent.position.y==-1.5 and ent.position.x>=14.5 and ent.position.x<=42.5 then
     service_poles=service_poles+1;front=math.min(front,ent.position.x);rear=math.max(rear,ent.position.x)
    end
    assert(ent.name~='big-electric-pole','unexpected transmission pole in tank row')
   end
   if ent.type=='train-stop' then stop=ent;ent.backer_name='Oil Load Test';assert(ent.connected_rail) end
  end
  assert(service_poles==5 and #station_pumps==12 and #tanks==9 and #jacks==3)
  test_stop=stop;test_poles=poles;connections.connect{surface=s,player={force=game.forces.player},_collected_ghosts=poles}
  local source_pos=assert(s.find_non_colliding_position('electric-energy-interface',poles[1].position,7,.5));station_source=assert(s.create_entity{name='electric-energy-interface',position=source_pos,force='player'});
  station_source.power_production=1e8;station_source.electric_buffer_size=1e9;station_source.energy=1e9
  local system=tanks[1].get_fluid_segment_id(1)
  for _,tank in ipairs(tanks) do
   assert(tank.position.y==tanks[1].position.y and tank.position.x-1>=front and tank.position.x+1<=rear,'tank extends beyond the loading line')
   assert(tank.get_fluid_segment_id(1)==system,"disconnected buffer tank")
  end
  for x=55,95,2 do s.create_entity{name='straight-rail',position={x,1},direction=4,force='player'} end
  for i=0,6 do
   local loco=i<2 or i==6;local ent=assert(s.create_entity{name=loco and 'locomotive' or 'fluid-wagon',position={34+7*i,1},direction=i==6 and 4 or 12,orientation=i==6 and .25 or .75,force='player'});if loco then ent.insert{name='nuclear-fuel',count=1} else station_wagons[#station_wagons+1]=ent end
  end
  station_train=station_wagons[1].train;station_train.schedule={current=1,records={{station='Oil Load Test',wait_conditions={{type='time',ticks=36000}}}}};station_train.manual_mode=false;game.speed=10
  log('OIL STATION NETWORK: '..#poles..' connected poles, '..#station_pumps..' pumps')
 end
 if event.tick%30==0 then
  if event.tick>30 then
   local net=test_poles[1].electric_network_id;assert(net and station_source.electric_network_id==net,'external source disconnected')
   for _,pole in ipairs(test_poles) do assert(pole.electric_network_id==net,'disconnected oil field pole') end
   for _,pump in ipairs(station_pumps) do assert(pump.electric_network_id==net and pump.energy>0,'unpowered pump '..helpers.table_to_json(pump.position)) end
   if test_stop.prototype.electric_energy_source_prototype then assert(test_stop.electric_network_id==net,'disconnected station') end
  end
  local filled=true;local amounts={};for _,w in ipairs(station_wagons) do local n=w.get_fluid_count('crude-oil');amounts[#amounts+1]=n;if n<=0 then filled=false end end
  if filled then log('PLACEMENT COMPLETE: powered pumps loaded all four fluid wagons '..helpers.table_to_json(amounts));script.on_nth_tick(1,nil);return end
 end
 if storage.oil_station_test_start and event.tick-storage.oil_station_test_start>2400 then error('unloaded; train state '..station_train.state..' position '..helpers.table_to_json(station_wagons[1].position)..' pump status '..station_pumps[1].status) end
end)
