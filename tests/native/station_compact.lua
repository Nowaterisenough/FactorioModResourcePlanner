-- Compare actual chest inventories over a steady delivery window, after the belts have filled.
local station = require("mpp.train_station")
local cases = {
    {belt="fast-transport-belt", side="single", direction=0, mirror=false},
    {belt="transport-belt", side="double", direction=4, mirror=true},
    {belt="fast-transport-belt", side="double", direction=8, mirror=false},
    {belt="express-transport-belt", side="single", direction=12, mirror=true},
}
local index, source, chests, baseline, started = 0

local function start_case(c)
    local layout = assert(station.geometry(1, {output_wagon_count_choice=1, output_loading_side_choice=c.side}, c.belt))
    local surface = game.create_surface("compact-loader-"..index, {width=128, height=128})
    surface.generate_with_lab_tiles = true
    surface.request_to_generate_chunks({0,0}, 2)
    surface.force_generate_chunk_requests()
    surface.create_global_electric_network()
    local power = surface.create_entity{name="electric-energy-interface", position={40,40}, force="player"}
    power.power_production = 1e8
    chests = {}
    for _, piece in ipairs(layout.specs) do
        -- Leave the wagon-facing arms out so the chests retain everything delivered.
        if not (prototypes.entity[piece.name].type=="inserter" and math.abs(piece.y)==1.5) then
            local p = station.transform_piece(piece, c.direction, c.mirror)
            local spec = {name=p.name, position={p.x+1,p.y+1}, direction=p.direction, type=p.type, force="player"}
            assert(surface.can_place_entity(spec), "overlap placing "..p.name)
            local e = assert(surface.create_entity(spec))
            if e.type=="container" then chests[#chests+1] = e end
            if e.type=="inserter" then e.inserter_stack_size_override = 1 end
        end
    end
    assert(#chests==(c.side=="single" and 6 or 12))
    local x,y = station.transform(layout.inputs[1].x, layout.inputs[1].y, c.direction, c.mirror)
    local port = {x+1,y+1}
    source = surface.find_entity(c.belt, port) or assert(surface.create_entity{name=c.belt, position=port, direction=c.direction, force="player"})
    baseline, started = {}, game.tick
end

script.on_nth_tick(1, function()
    if not source then
        index = index+1
        if not cases[index] then
            log("PLACEMENT COMPLETE: compact station chest balance PASS")
            script.on_nth_tick(1,nil)
            return
        end
        game.speed = 16
        start_case(cases[index])
    end
    local elapsed = game.tick-started
    if elapsed%12==0 then
        for lane=1,2 do assert(source.get_transport_line(lane).insert_at_back{name="iron-ore",count=1}) end
    end
    if elapsed==1800 then
        for i,chest in ipairs(chests) do baseline[i] = chest.get_item_count("iron-ore") end
    elseif elapsed==9000 then
        local counts = {}
        for i,chest in ipairs(chests) do counts[i] = chest.get_item_count("iron-ore")-baseline[i] end
        log("PLACEMENT compact station "..cases[index].belt.." "..cases[index].side.." "..helpers.table_to_json(counts))
        -- Two items every twelve ticks for 7200 ticks, with a small allowance for arm and belt timing.
        for _,count in ipairs(counts) do assert(math.abs(count-1200/#chests)<=2, "unequal chest delivery") end
        source = nil
    end
end)
