-- Verify the generated entities, not an abstract network separate from the layout.
defines={direction={north=0,east=4,south=8,west=12}}
script={active_mods={},feature_flags={},register_metatable=function() end}
prototypes={entity={},quality={},item={}}
function table_size(t) local n=0;for _ in pairs(t) do n=n+1 end;return n end
function table.deepcopy(t)
	if type(t)~="table" then return t end
	local copy={};for k,v in pairs(t) do copy[k]=table.deepcopy(v) end;return copy
end
local function prototype(name,kind,w,h)
	prototypes.entity[name]={name=name,type=kind,tile_width=w,tile_height=h,belt_speed=0.03125,
		collision_box={left_top={x=-w/2+0.1,y=-h/2+0.1},right_bottom={x=w/2-0.1,y=h/2-0.1}},
		has_flag=function() return false end,max_underground_distance=5}
end
prototype("transport-belt","transport-belt",1,1)
prototype("underground-belt","underground-belt",1,1)
prototype("splitter","splitter",2,1)
prototypes.entity["transport-belt"].related_underground_belt=prototypes.entity["underground-belt"]
prototype("express-transport-belt","transport-belt",1,1)
prototype("express-underground-belt","underground-belt",1,1)
prototype("express-splitter","splitter",2,1)
for _,name in ipairs{"express-transport-belt","express-underground-belt","express-splitter"} do prototypes.entity[name].belt_speed=0.09375 end
prototypes.entity["express-underground-belt"].max_underground_distance=9
prototypes.entity["express-transport-belt"].related_underground_belt=prototypes.entity["express-underground-belt"]
prototype("fast-transport-belt","transport-belt",1,1)
prototype("fast-underground-belt","underground-belt",1,1)
prototype("fast-splitter","splitter",2,1)
for _,name in ipairs{"fast-transport-belt","fast-underground-belt","fast-splitter"} do prototypes.entity[name].belt_speed=.0625 end
prototypes.entity["fast-underground-belt"].max_underground_distance=7
prototypes.entity["fast-transport-belt"].related_underground_belt=prototypes.entity["fast-underground-belt"]
require("mpp.global_extends")
local balancer=require("mpp.output_balancer")
local templates=require("mpp.balancer_matrix")
local util=require("mpp.mpp_util")
local N,E,S,W=defines.direction.north,defines.direction.east,defines.direction.south,defines.direction.west
local cases=0
local priority_cases=0
local function key(x,y) return x..","..y end
local function splitter_count(specs)
	local count=0
	for _,piece in ipairs(specs) do
		if prototypes.entity[piece.name].type=="splitter" then count=count+1 end
	end
	return count
end

local function output_state(inputs,outputs,belt)
	local sources={count=inputs}
	for index=1,inputs do sources[index]={x_start=105,y=22+2*index,local_outlet=true} end
	return {coords={gx=0,gy=0,tw=160,th=150},belt_specification=sources,
		direction_choice="west",belt_direction=W,belt_x=-25,belt_y=37,belt_target={position={x=-26,y=36}},
		belt_choice=belt,output_balance_choice=true,output_belt_count_choice=outputs}
end

local function verify(n,m,belt_name,preference)
	belt_name=belt_name or "express-transport-belt"
	local layout,err=balancer.geometry(n,m,belt_name,preference)
	assert(layout,"cannot generate "..n.." -> "..m..": "..tostring(err and err[1]))
	local source
	for _,entry in ipairs(templates[n][m]) do if entry.label==layout.source_label then source=entry end end
	assert(source and #source.entities==layout.reference_count and #layout.inputs==n)
	assert(balancer.core_inputs(n,m,belt_name)==n,"available blueprint changed the number of input belts")
	local stage=assert(balancer.prepare(output_state(n,m,belt_name)))
	assert(#stage.connection.belt_input_targets==n and #stage.outputs==m,"direct balancer port count changed")
	assert(splitter_count(stage.entities)==splitter_count(layout.specs),"extra splitters inserted before the exact blueprint")
	assert(#layout.specs==#source.entities+(source.source=="single-splitter" and m or 0))
	for i,e in ipairs(source.entities) do
		local actual=layout.specs[i]
		assert(actual.x==e[2] and actual.y==e[3] and actual.direction==e[4]
			and actual.type==e[5] and actual.input_priority==e[6] and actual.output_priority==e[7]
			and actual.filter==e[8],"blueprint topology changed")
	end
	local cells,nodes,exits={}, {},{}
	local function kind(entity) return entity and prototypes.entity[entity.name].type end
	local function ports(entity)
		if kind(entity)~="splitter" then return {{entity.x,entity.y}} end
		if entity.direction==N or entity.direction==S then return {{entity.x-.5,entity.y},{entity.x+.5,entity.y}} end
		return {{entity.x,entity.y-.5},{entity.x,entity.y+.5}}
	end
	for _,entity in ipairs(layout.specs) do
		for _,point in ipairs(ports(entity)) do
			local k=key(point[1],point[2])
			assert(not cells[k],"overlap in "..n.." -> "..m.." at "..k)
			cells[k]=entity
		end
		if kind(entity)=="splitter" then nodes[#nodes+1]=entity;entity.node=#nodes end
	end
	-- Whole-belt absorption cannot model lane filters/sideloads; native tests cover these.
	if layout.lane then return end
	for i=0,m-1 do exits[cells[key(i,layout.output_y)]]=i+1 end
	local function accepts(entity,dir)
		if not entity then return false end
		if kind(entity)=="splitter" or entity.type=="input" then return entity.direction==dir end
		return entity.direction~=(dir+S)%16
	end
	local claimed_tunnels={}
	local function step(entity)
		local delta=util.direction_coord[entity.direction]
		if entity.type=="input" then
			for distance=1,prototypes.entity[entity.name].max_underground_distance do
				local target=cells[key(entity.x+delta.x*distance,entity.y+delta.y*distance)]
				if target and target.type=="output" and target.direction==entity.direction then
     assert(not claimed_tunnels[target] or claimed_tunnels[target]==entity,"two inputs steal one underground output")
     claimed_tunnels[target]=entity;return target
    end
			end
			error("underground input is unpaired in "..n.." -> "..m.." at "..key(entity.x,entity.y))
		end
		local target=cells[key(entity.x+delta.x,entity.y+delta.y)]
		return accepts(target,entity.direction) and target or nil
	end
	local function trace(entity)
		local seen={}
		while entity and kind(entity)~="splitter" and not exits[entity] do
			assert(not seen[entity],"belt-only loop in "..n.." -> "..m)
			seen[entity]=true;entity=step(entity)
		end
		assert(entity,"unconnected belt in "..n.." -> "..m)
		return entity
	end
	local matrix={}
	for i,node in ipairs(nodes) do
		local row={};matrix[i]=row
		for j=1,#nodes+m do row[j]=0 end
		row[i]=1
		local targets={}
		local delta=util.direction_coord[node.direction]
		for _,port in ipairs(ports(node)) do
			local target=cells[key(port[1]+delta.x,port[2]+delta.y)]
			if accepts(target,node.direction) then targets[#targets+1]=trace(target) end
		end
		assert(#targets>0,"splitter has no connected exit")
		for _,target in ipairs(targets) do
			if exits[target] then row[#nodes+exits[target]]=row[#nodes+exits[target]]+1/#targets
			else row[target.node]=row[target.node]-1/#targets end
		end
	end
	-- Solve absorption probabilities through the physical feedback circuits.
	for column=1,#nodes do
		local pivot=column
		for i=column+1,#nodes do if math.abs(matrix[i][column])>math.abs(matrix[pivot][column]) then pivot=i end end
		matrix[column],matrix[pivot]=matrix[pivot],matrix[column]
		local scale=matrix[column][column]
		assert(math.abs(scale)>1e-12,"feedback has no reachable exit")
		for j=column,#nodes+m do matrix[column][j]=matrix[column][j]/scale end
		for i=1,#nodes do
			if i~=column then
				local amount=matrix[i][column]
				for j=column,#nodes+m do matrix[i][j]=matrix[i][j]-amount*matrix[column][j] end
			end
		end
	end
	local priority=false
	for _,entity in ipairs(layout.specs) do if entity.output_priority and entity.output_priority~="none" then priority=true end end
	for _,port in ipairs(layout.inputs) do
		local first=cells[key(port.x,port.y+1)]
		local target=trace(first)
		for output=1,m do
			local share=exits[target] and (exits[target]==output and 1 or 0) or matrix[target.node][#nodes+output]
			if not priority then
				assert(math.abs(share-1/m)<1e-9,"unequal flow in "..n.." -> "..m..": "..share)
				cases=cases+1
			else priority_cases=priority_cases+1 end
		end
	end
end
local available={}
for _,tier in ipairs{{"transport-belt",5},{"fast-transport-belt",7},{"express-transport-belt",9}} do
	local total=0
	for n=1,32 do for m=1,32 do
		local eligible=false
		for _,entry in ipairs(templates[n] and templates[n][m] or {}) do
			local allowed=entry.area<=830 or (n==32 and m==32 and entry.area==864)
			if allowed and entry.reach<=tier[2] then eligible=true end
		end
		if eligible then
			verify(n,m,tier[1]);total=total+1
		else
			local layout,err=balancer.geometry(n,m,tier[1]);assert(not layout and err)
		end
	end end
	available[tier[1]]=total
end
assert(available["express-transport-belt"]==104)
assert(balancer.geometry(21,11,"express-transport-belt")==nil)
local _,missing=balancer.geometry(32,7,"express-transport-belt");assert(missing[1]=="mpp.output_balance_missing")
local _,short_reach=balancer.entrance_geometry(32,32,"fast-transport-belt");assert(short_reach[1]=="mpp.output_balance_reference_equipment")
for _,case in ipairs{{8,12,"8-12 balancer"},{9,4,"9-4 balancer"},{12,4,"12-4 TU balancer"},{16,8,"16-8 TU balancer"},{32,32,"32-32 balancer (32x25)"}} do
	local layout=assert(balancer.entrance_geometry(case[1],case[2],"express-transport-belt"))
	assert(layout.source_label==case[3])
end
assert(not balancer.valid_count(0) and not balancer.valid_count(33) and not balancer.valid_count(1.5))
assert(balancer.output_count({count=5},{output_balance_choice=false})==5)
assert(balancer.output_count({count=5},{output_balance_choice=true})==8)
-- Two lanes finish turning at different distances from a fixed delivery point.
-- The nearer bend limits the whole splitter. A blocked side pocket can force
-- it downstream even when both carrying lanes are clear.
local placement=require("mpp.balancer_placement")
for _,dir in ipairs{N,E,S,W} do for _,blocked in ipairs{false,true} do
 local d=util.direction_coord[dir]
 local function point(lane,row) return {x=20+lane*d.y+row*d.x,y=20-lane*d.x+row*d.y} end
 local function piece(name,lane,row)
  local p=point(lane,row)
  return {name=name,grid_x=p.x,grid_y=p.y,direction=dir}
 end
 local splitter=piece("splitter",.5,0)
 local pocket=piece("transport-belt",2,0)
 local outputs={point(0,0),point(1,0)}
 local routes={}
 for lane=0,1 do for row=(lane==0 and -7 or -10),-1 do
  routes[#routes+1]=piece("transport-belt",lane,row)
 end end
 local obstacle=point(2,-6)
 local state={coords={gx=1,gy=1,tw=64,th=64},direction_choice="west",belt_direction=dir,
  belt_specification={},belt_choice="transport-belt",planned={splitter,pocket},belt_input_targets={point(0,-1),point(1,-1)},
  grid={get_tile=function(_,x,y) if blocked and x==obstacle.x and y==obstacle.y then return {built_thing="drill"} end end}}
 local result,offset=placement.at_turn(state,routes,{[splitter]=true,[pocket]=true},outputs)
 assert(offset==(blocked and 5 or 6),"balancer misses first clear row after the last bend")
 local expected=point(.5,-offset)
 assert(splitter.grid_x==expected.x and splitter.grid_y==expected.y,"splitter was left at the station")
 local cells={}
 for _,p in ipairs(result) do
  local k=key(p.grid_x,p.grid_y);assert(not cells[k],"relocated balancer has duplicate belts");cells[k]=p
 end
 for lane=0,1 do for row=(lane==0 and -7 or -10),0 do
  local p=point(lane,row);local belt=cells[key(p.x,p.y)]
  if row==-offset then assert(not belt,"belt overlaps relocated splitter")
  else assert(belt and belt.direction==dir,"translation broke the path to the original delivery point") end
 end end
end end

local planner=require("mpp.belt_planner")
for _,pair in ipairs{{3,8},{8,4},{9,4},{12,4},{16,8},{33,32,32}} do
	local inputs,outputs,core_inputs=pair[1],pair[2],pair[3] or pair[1]
	local belt="express-transport-belt"
	local expected=splitter_count(assert(balancer.geometry(core_inputs,outputs,belt)).specs)+inputs-core_inputs
	local synchronous=output_state(inputs,outputs,belt)
	local ok,parts=planner.plan(synchronous)
	assert(ok and synchronous.balanced_output_count==outputs and splitter_count(parts)==expected,
		"synchronous plan added a balancing stage")
	local sliced=output_state(inputs,outputs,belt)
	local job=planner.start_plan(sliced)
	for step=1,2000 do
		ok,parts=planner.step_plan(job)
		if ok~=nil then break end
	end
	assert(ok and #job.stage.connection.belt_input_targets==core_inputs)
	assert(splitter_count(job.joins or {})==inputs-core_inputs,"unexpected mine outlet merges")
	assert(sliced.balanced_output_count==outputs and splitter_count(parts)==expected,
		"incremental plan added a balancing stage")
end
-- The mining planner propagates equipment and missing-reference errors before routing.
for _,example in ipairs{{32,32,"mpp.output_balance_reference_equipment"},{21,11,"mpp.output_balance_missing"}} do
 local state=output_state(example[1],example[2],"fast-transport-belt")
 local ok,err,diagnostic=planner.plan(state)
 assert(not ok and err[1]==example[3] and #diagnostic.routes==0)
end
print("Output balancer OK: "..cases.." physical flow shares, tunnel pairing, geometry and outlet bend placement")
