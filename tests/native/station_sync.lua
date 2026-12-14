-- Starve an entire wagon, then just one arm, and check each pickup tick.
-- Repeat with the ore still held by the inserters from the previous train.
local station = require('mpp.train_station')
local sync = require('mpp.station_sync')
local cases = {
    {side='double', direction=8, mirror=false, belt='express-transport-belt', batch=144},
    {side='single', direction=4, mirror=true, belt='fast-transport-belt', batch=72},
}

local function build(surface, force, layout, c)
    local state = {}
    if c.mirror then
        local inventory = game.create_inventory(1)
        local stack = inventory[1]
        stack.set_stack{name='blueprint'}
        local entities = station.cursor_entities(layout, c.direction, c.mirror)
        stack.set_blueprint_entities(entities, false)
        stack.blueprint_snap_to_grid={1,1}
        stack.blueprint_absolute_snapping=true
        stack.blueprint_position_relative_to_grid={0,0}
        local ghosts = stack.build_blueprint{surface=surface,force=force,position={0,0},
            build_mode=defines.build_mode.forced,skip_fog_of_war=false}
        inventory.destroy()
        assert(#ghosts==#entities)
    else
        for _,p in ipairs(layout.specs) do
            local ghost = assert(surface.create_entity{name='entity-ghost',inner_name=p.name,
                position={p.x+1,p.y+1},type=p.type,direction=p.direction,force=force})
            if p.station_circuit then sync.place(state,ghost,p.station_circuit) end
        end
    end
    local stop
    c.buffers={}
    c.slow={}
    c.feeds={}
    for _,p in ipairs(layout.specs) do
        local q = station.transform_piece(p,c.direction,c.mirror)
        local ghost = assert(surface.find_entity('entity-ghost',{q.x+1,q.y+1}),p.name)
        local _,e = ghost.silent_revive()
        assert(e,p.name)
        if e.type=='train-stop' then stop=e end
        if p.y==-4.5 and p.type=='input' then c.feeds[#c.feeds+1]=e end
        if e.type=='container' then
            c.buffers[#c.buffers+1]=e
            if p.x<station.cargo_center({},4)-3 then
                e.insert{name='iron-ore',count=1200}
            else
                c.slow[#c.slow+1]=e
            end
        end
    end
    return stop
end

local function start(c)
    local force = game.forces.player
    local surface = game.create_surface('sync-'..c.side,{width=256,height=256})
    surface.generate_with_lab_tiles=true
    surface.request_to_generate_chunks({0,0},4)
    surface.force_generate_chunk_requests()
    surface.create_global_electric_network()
    local power = surface.create_entity{name='electric-energy-interface',position={-65,65},force=force}
    power.power_production=1e9
    local layout = assert(station.geometry(4,{station_sync_choice=true,output_loading_side_choice=c.side},c.belt))
    local stop = build(surface,force,layout,c)
    stop.backer_name='Sync '..c.side
    for x=47,95,2 do
        local rail = station.transform_piece({x=x-1,y=0,direction=4,station_rail=true},c.direction,c.mirror)
        assert(surface.create_entity{name='straight-rail',position={rail.x+1,rail.y+1},direction=rail.direction,force=force})
    end
    c.wagons={}
    for i=0,5 do
        local car = station.transform_piece({x=33+7*i,y=0,direction=12,station_stock=true},c.direction,c.mirror)
        local e = assert(surface.create_entity{name=i<2 and 'locomotive' or 'cargo-wagon',
            position={car.x+1,car.y+1},orientation=car.orientation,force=force})
        if i<2 then e.insert{name='nuclear-fuel',count=1} else c.wagons[#c.wagons+1]=e end
    end
    c.train=c.wagons[1].train
    c.train.schedule={current=1,records={{station=stop.backer_name,wait_conditions={{type='time',ticks=36000}}}}}
    c.train.manual_mode=false
end

local function check(c,elapsed)
    if c.done then return end
    local amounts={}
    for i,wagon in ipairs(c.wagons) do amounts[i]=wagon.get_item_count('iron-ore') end
    local low,high=math.min(table.unpack(amounts)),math.max(table.unpack(amounts))
    assert(low==high, 'uneven wagons '..helpers.table_to_json(amounts))
    if c.refill then
        for _,belt in ipairs(c.feeds) do
            belt.get_transport_line(1).insert_at_back{name='iron-ore',count=1}
        end
        if low>=100 then c.done=true end
        return
    end
    if c.previous then
        local picked
        for i,e in ipairs(c.buffers) do
            local delta=c.previous[i]-e.get_item_count('iron-ore')
            assert(not picked or picked==delta, 'partial grab at '..elapsed..' '..c.side..' '..delta..' '..tostring(picked))
            picked=delta
        end
    end
    if elapsed==900 then
        log('PLACEMENT '..c.side..' starved '..helpers.table_to_json(amounts))
        assert(high==0)
        for i=2,#c.slow do c.slow[i].insert{name='iron-ore',count=1200} end
    elseif elapsed==1100 then
        assert(high==0)
        c.slow[1].insert{name='iron-ore',count=1}
    elseif elapsed==1200 then
        log('PLACEMENT '..c.side..' single grab '..helpers.table_to_json(amounts))
        assert(high==c.batch/12)
        c.slow[1].insert{name='iron-ore',count=1200}
    elseif c.restart==elapsed then
        for _,wagon in ipairs(c.wagons) do wagon.get_inventory(defines.inventory.cargo_wagon).clear() end
        c.train.manual_mode=false
    elseif low==2000 and not c.restart then
        c.train.manual_mode=true
        c.restart=elapsed+150
    elseif low==2000 and elapsed>c.restart then
        log('PLACEMENT '..c.side..' second load '..helpers.table_to_json(amounts))
        if c.side=='double' then
            assert(#c.feeds==24)
            for _,e in ipairs(c.buffers) do e.get_inventory(defines.inventory.chest).clear() end
            for _,wagon in ipairs(c.wagons) do wagon.get_inventory(defines.inventory.cargo_wagon).clear() end
            c.refill=true
        else
            c.done=true
        end
    end
    c.previous={}
    for i,e in ipairs(c.buffers) do c.previous[i]=e.get_item_count('iron-ore') end
end

local started
script.on_nth_tick(1,function()
    if not started then
        game.forces.player.research_all_technologies()
        for _,c in ipairs(cases) do start(c) end
        started=game.tick
        game.speed=32
    end
    local elapsed=game.tick-started
    for _,c in ipairs(cases) do check(c,elapsed) end
    if cases[1].done and cases[2].done then
        log('PLACEMENT COMPLETE: synchronized wagon loading PASS')
        script.on_nth_tick(1,nil)
    end
    assert(elapsed<12000,'station failed to finish loading')
end)
