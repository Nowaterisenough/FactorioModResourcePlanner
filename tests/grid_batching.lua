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
