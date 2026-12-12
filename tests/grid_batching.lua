-- Run both grid callbacks on a one-tile-wide ore strip. Each resource must
-- contribute to the outer coverage of exactly 5 x 5 possible drill positions.
defines={direction={north=0,east=4,south=8,west=12}}
script={active_mods={},feature_flags={},register_metatable=function() end}
prototypes={entity={},quality={}}
function table_size(t) local n=0; for _ in pairs(t) do n=n+1 end; return n end
function table.deepcopy(value)
	if type(value)~="table" then return value end
	local result={}
	for k,v in pairs(value) do result[k]=table.deepcopy(v) end
	return result
end
require("mpp.global_extends")
local simple=require("layouts.simple")
local layout=setmetatable({prepare_layout_attempts=function() return "done" end},{__index=simple})

local function run_batch(step,state)
	local result
	repeat result=step(layout,state) until result~=true
	return result
end

-- A strip of n resources creates n+4 horizontal convolution entries. Exercise
-- the one-remaining-item boundary independently on the first and second pass.
for _,n in ipairs{0,1,1639,1640,1641,3279,1636,3275} do
	local state={resources={},coords={x1=0,y1=0,gx=0,gy=0,w=n,h=1},direction_choice="west",
		performance_scaling=1,miner={size=3,area=5,area_sq=25,extent_negative=-1,extent_positive=3}}
	for i=1,n do state.resources[i]={valid=true,name="ore",amount=i,position={x=i-.5,y=.5}} end
	assert(run_batch(layout.initialize_grid,state)=="preprocess_grid")
	assert(run_batch(layout.process_grid,state)=="process_grid_convolution")
	assert(#state.resource_tiles==n,"resource skipped in strip of "..n)
	assert(run_batch(layout.process_grid_convolution,state)=="done")
	local coverage=0
	for _,row in pairs(state.grid) do
		for _,tile in pairs(row) do coverage=coverage+tile.neighbors_outer end
	end
	assert(coverage==25*n,"incomplete drill coverage in strip of "..n)
end
print("Grid batching: resource and convolution boundaries passed")

for _,legacy in ipairs{false,true} do
	local state={resources={},coords={x1=0,y1=0,gx=0,gy=0,w=4,h=2},direction_choice="west",
		performance_scaling=.0005,miner={size=3,area=5,area_sq=25,extent_negative=-1,extent_positive=3}}
	for index=1,4 do state.resources[index]={valid=true,position={x=index-.5,y=.5},amount=index} end
	state.resources[5]={valid=true,position={x=1.5,y=1.5},amount=10}
	assert(run_batch(layout.initialize_grid,state)=="preprocess_grid")
	assert(layout:process_grid(state)==true)
	if legacy then
		local pending={}
		for _,tile in ipairs(state.convolution_cache) do pending[tile]=true end
		state.convolution_cache=pending
	end
	assert(run_batch(layout.process_grid,state)=="process_grid_convolution")
	local seen={}
	for _,tile in ipairs(state.convolution_cache) do
		assert(not seen[tile] and tile.convolve_outer>0,"duplicate or empty convolution target")
		seen[tile]=true
	end
	assert(#state.convolution_cache==13,"missing overlapping convolution target")
	assert(run_batch(layout.process_grid_convolution,state)=="done")
	local outer,inner=0,0
	for _,row in pairs(state.grid) do
		for _,tile in pairs(row) do
			outer=outer+tile.neighbors_outer
			inner=inner+tile.neighbors_inner
		end
	end
	assert(outer==125 and inner==45 and state.grid[-1][1].neighbors_amount==20,"partial grid changed drill coverage or yield")
end

do
	local builder=require("mpp.builder")
	local planner=require("mpp.belt_planner")
	local original_builder,original_landfill=builder.create_entity_builder,planner.place_landfill
	local fills=0
	builder.create_entity_builder=function(state,options)
		assert(options.diagnostic and options.do_deconstruction)
		return function(spec)
			assert(spec.index==#state._preview_specs,"connection order changed across batches")
			state._preview_specs[#state._preview_specs+1]=spec
		end
	end
	planner.place_landfill=function(state,connections)
		assert(#state._preview_specs==#connections+1,"landfill ran before all connections")
		fills=fills+1
		state._preview_specs[#state._preview_specs+1]={name="tile-ghost"}
	end
	for _,count in ipairs{0,1,255,256,257,512,513} do
		local state={preview_only=true,_apply_after_preview=true,performance_scaling=.5,
			_preview_specs={{name="miner"}},builder_belt_connections={}}
		for index=1,count do state.builder_belt_connections[index]={index=index} end
		local before=fills
		for batch=1,math.max(1,math.ceil(count/256)) do
			local result=layout:placement_belt_connections(state)
			if batch*256<count then
				assert(result==true and #state._preview_specs==batch*256+1 and fills==before,"Apply validation exceeded its budget")
				state=table.deepcopy(state)
			else
				assert(result=="placement_poles" and not state._connection_index and fills==before+1)
				assert(state._output_preview_range[1]==2 and state._output_preview_range[2]==count+2,"incomplete connection range")
			end
		end
	end
	do
		local initial={{-900,-900},{900,900}}
		local state={preview_only=true,_apply_after_preview=true,performance_scaling=.01,
			_preview_specs={{name="miner"}},builder_belt_connections={},_belt_search_area=initial,
			remove_entities_choice=false,direction_choice="west",coords={gx=0,gy=0,tw=250,th=20}}
		prototypes.entity.belt={tile_width=1,tile_height=1,has_flag=function() return false end,
			collision_box={left_top={x=-.4,y=-.4},right_bottom={x=.4,y=.4}}}
		for index=1,10 do
			state.builder_belt_connections[index]={name="belt",grid_x=index<=5 and index or index+200,grid_y=8}
		end
		builder.create_entity_builder=function(job)
			return function(piece)
				local area=job._belt_search_area
				assert(area[2][1]-area[1][1]<12 and area[1][1]<piece.grid_x-1 and area[2][1]>piece.grid_x,
					"connection scan missed its batch or included distant belts")
				job._preview_specs[#job._preview_specs+1]=piece
			end
		end
		assert(layout:placement_belt_connections(state)==true and state._belt_search_area==initial)
		assert(layout:placement_belt_connections(state)=="placement_poles" and state._belt_search_area==initial)
	end
	builder.create_entity_builder=function(state)
		return function(spec)
			state.placed=state.placed+1
			assert(state.placed==spec.index,"belt batch skipped or duplicated a placement")
		end
	end
	for _,mode in ipairs{"preview","validate","build"} do
		local state={preview_only=mode~="build",_apply_after_preview=mode=="validate",performance_scaling=.5,
			placed=0,builder_belts={}}
		for index=1,1025 do state.builder_belts[index]={index=index} end
		if mode~="preview" then
			assert(layout:placement_belts(state)==true and state.placed==512)
			state=table.deepcopy(state)
			assert(layout:placement_belts(state)==true and state.placed==1024)
		end
		assert(layout:placement_belts(state)=="placement_belt_connections" and state.placed==1025 and not state._internal_belt_index)
	end
	builder.create_entity_builder,planner.place_landfill=original_builder,original_landfill
end

local util=require("mpp.mpp_util")
for _,direction in ipairs{"north","east","south","west"} do
	local coords={gx=-800.5,gy=-67.25,tw=900,th=60}
	local state={player={force={}},coords=coords,direction_choice=direction,remove_trees_choice=true,
		remove_entities_choice=false,builder_belts={},surface={},preview_only=true}
	for index=1,256 do state.builder_belts[index]={grid_x=index*3,grid_y=10} end
	state.builder_belts[1].extent_w=1.5
	state.builder_belts[128].extent_h=2
	local function tree(column,row)
		local world_x,world_y=util.revert_ex(coords.gx,coords.gy,direction,column,row,coords.tw,coords.th)
		local entity={type="tree",valid=true,x=world_x,y=world_y,prototype={type="tree",collision_mask={layers={player=true}}}}
		entity.to_be_deconstructed=function() return entity.ordered end
		entity.order_deconstruction=function() entity.ordered=true end
		return entity
	end
	local first,last,gap=tree(1.75,10),tree(384,11.75),tree(7.5,10)
	local entities={}
	local scans,checks=0,0
	state.surface.find_entities_filtered=function(query)
		if query.invert then
			assert(query.limit==1 and not query.force)
			scans=scans+1
		else
			assert(query.force[1]==state.player.force and query.force[2]=="neutral")
			checks=checks+1
		end
		local matches={}
		local low,high=query.area.left_top,query.area.right_bottom
		for _,entity in ipairs(entities) do
			if low.x<entity.x and entity.x<high.x and low.y<entity.y and entity.y<high.y then
				matches[#matches+1]=entity
				if #matches==query.limit then break end
			end
		end
		return matches
	end
	assert(layout:deconstruct_layout(state)=="placement_miners" and scans==0 and checks==0)
	state.preview_only=false
	assert(layout:deconstruct_layout(state)=="placement_miners" and scans==2 and checks==0,"empty land scanned per belt")
	entities={last,gap,first}
	layout:deconstruct_layout(state)
	assert(scans==4 and checks==128 and not gap.ordered,"demolition escaped the actual footprints")
	assert(#state._deconstruction_orders==2 and state._deconstruction_orders[1]==first and state._deconstruction_orders[2]==last,
		"rotated footprint or demolition order changed")
end

-- A 13x13 mining area allows three rows of three 5x5 drills to share one ore tile.
local capacity_rows=require("layouts.capacity_rows")
for _,direction in ipairs{"north","south","east","west"} do
	for _,overfill in ipairs{false,true} do
		local state={resources={{valid=true,name="ore",amount=100,position={x=.5,y=.5}}},
			coords={x1=.5,y1=.5,gx=-.5,gy=-.5,w=1,h=1},direction_choice=direction,
			performance_scaling=1,coverage_choice=overfill,miner_stride=5,_capacity_tight_big=true,_capacity_gap=1,
			miner={size=5,size_sq=25,area=13,area_sq=169,extent_negative=-4,extent_positive=8,middle=2,x=2,y=2}}
		capacity_rows:initialize_grid(state)
		local step="process_grid"
		while step~="prepare_miner_layout" do
			local result=capacity_rows[step](capacity_rows,state)
			if result~=true then step=result end
		end
		assert(#state.best_attempt.miners==(overfill and 9 or 1),"wrong single-tile drill count in "..direction)
		for _,miner in ipairs(state.best_attempt.miners) do assert(miner.tile.neighbors_outer==1) end
	end
end
