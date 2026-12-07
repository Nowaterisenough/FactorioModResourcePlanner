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
local function verify(n,m,belt_name,preference)
	belt_name=belt_name or "express-transport-belt"
	local layout,err=balancer.geometry(n,m,belt_name,preference)
	assert(layout,"cannot generate "..n.." -> "..m..": "..tostring(err and err[1]))
	if n<=8 and m<=8 then
		local rn,rm=layout.source_label:match("^(%d+)_(%d+)")
		assert(tonumber(rn)==n and tonumber(rm)==m,"matrix substituted "..n.." -> "..m.." with "..layout.source_label)
		local source
		for _,entry in ipairs(templates[n][m]) do if entry.label==layout.source_label then source=entry end end
		assert(source and #source.entities==layout.reference_count)
		assert(#layout.inputs==n and #layout.specs==#source.entities+m,"matrix acquired adapters")
		for i,e in ipairs(source.entities) do
			local actual=layout.specs[i]
			assert(actual.x==e[2] and actual.y==e[3] and actual.direction==e[4]
				and actual.type==e[5] and actual.input_priority==e[6] and actual.output_priority==e[7]
				and actual.filter==e[8],"blueprint topology changed")
		end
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
for n=1,8 do for m=1,8 do verify(n,m) end end
for n=1,8 do for m=1,8 do verify(n,m,"fast-transport-belt") end end
for n=1,8 do for m=1,8 do
	if n==5 and m==8 or n==6 and m==5 or n==7 and m==5 or n==8 and m==7 then
		local layout,err=balancer.geometry(n,m,"transport-belt")
		assert(not layout and err[1]=="mpp.output_balance_reference_equipment","unsupported yellow template was substituted")
	else verify(n,m,"transport-belt") end
end end
for _,pair in ipairs{{1,16},{4,16},{8,16},{16,8},{16,16},{3,12},{12,6},{9,8},{8,9},{1,32},{32,8}} do verify(pair[1],pair[2]) end
for _,belt in ipairs{"fast-transport-belt","express-transport-belt"} do
	verify(12,4,belt)
	local layout=assert(balancer.entrance_geometry(12,4,belt))
	assert(layout.source_label=="12-4 TU balancer" and #layout.inputs==12)
end
-- Missing 9..16-input designs use the square core and expose only the requested ports.
for _,belt in ipairs{"transport-belt","fast-transport-belt","express-transport-belt"} do
	for _,mode in ipairs{"mine","station"} do
		local square=assert(balancer.entrance_geometry(16,16,belt,mode))
		local fallback=assert(balancer.entrance_geometry(11,4,belt,mode))
		assert(fallback.source_label==square.source_label and #fallback.inputs==11)
		verify(11,4,belt,mode)
	end
end
for _,pair in ipairs{{26,24},{31,23}} do
	verify(pair[1],pair[2])
	local layout=assert(balancer.geometry(pair[1],pair[2],"express-transport-belt"))
	local occupied={}
	local left,top,right,bottom=math.huge,math.huge,-math.huge,-math.huge
	for _,piece in ipairs(layout.specs) do
		for x=math.floor(piece.x),math.ceil(piece.x) do for y=math.floor(piece.y),math.ceil(piece.y) do
			occupied[key(x,y)]=true
			left,top,right,bottom=math.min(left,x),math.min(top,y),math.max(right,x),math.max(bottom,y)
		end end
	end
	for _,point in ipairs(layout.keepout) do occupied[key(point.x,point.y)]=true end
	left,top,right,bottom=left-2,top-2,right+2,bottom+2
	local queue,seen,head={{left,top}},{[key(left,top)]=true},1
	while queue[head] do
		local point=queue[head];head=head+1
		for _,step in ipairs{{-1,0},{1,0},{0,-1},{0,1}} do
			local x,y=point[1]+step[1],point[2]+step[2]
			local k=key(x,y)
			if x>=left and x<=right and y>=top and y<=bottom and not occupied[k] and not seen[k] then
				seen[k]=true;queue[#queue+1]={x,y}
			end
		end
	end
	for _,port in ipairs(layout.inputs) do
		assert(seen[key(port.x,port.y)] and seen[key(port.x,port.y-1)],"feedback encloses an external input in "..pair[1].." -> "..pair[2])
		cases=cases+1
	end
end
for n=1,8 do for m=10,32,2 do verify(n,m,"express-transport-belt","matrix") end end
assert(not balancer.valid_count(0) and not balancer.valid_count(33) and not balancer.valid_count(1.5))
assert(balancer.output_count({count=5},{output_balance_choice=false})==5)
assert(balancer.output_count({count=5},{output_balance_choice=true})==8)
local compact=assert(balancer.geometry(6,8,"transport-belt"))
assert(compact.source_label=="6_8_balancer" and compact.reference_count==77,"6-to-8 reference blueprint was replaced by a generated matrix")
assert(#compact.specs==85,"reference layout acquired unnecessary stages")
local three_to_eight=assert(balancer.geometry(3,8,"transport-belt"))
assert(three_to_eight.source_label=="3_8_balancer" and three_to_eight.reference_count==44,
	"3-to-8 output does not match the matrix blueprint")
local three_to_ten=assert(balancer.geometry(3,10,"express-transport-belt","matrix"))
assert(three_to_ten.source_label=="3_5_balancer + 1_2" and #three_to_ten.specs<150,
	"five double-sided wagons use an oversized feedback adapter")
local two_to_eight=assert(balancer.geometry(2,8,"transport-belt"))
assert(two_to_eight.source_label=="2_8_balancer" and two_to_eight.reference_count==21)
assert(balancer.geometry(1,1,"transport-belt").reference_count==11)
assert(balancer.geometry(2,2,"transport-belt").reference_count==16)
for _,n in ipairs{33,39,64,65,128} do for _,m in ipairs{8,24,32} do verify(n,m) end end
for inputs=9,20 do verify(inputs,4) end
for _,pair in ipairs{{4,66},{24,36},{32,66},{32,96}} do verify(pair[1],pair[2],"express-transport-belt","matrix") end
-- Compact station cores must not regress to the wide permutation grid.
for _,limits in ipairs{{24,41,49,1800},{30,47,59,2100},{34,51,63,2200}} do
 local layout=assert(balancer.geometry(limits[1],24,"express-transport-belt","matrix"))
 local left,top,right,bottom=math.huge,math.huge,-math.huge,-math.huge
 for _,p in ipairs(layout.specs) do
  left=math.min(left,math.floor(p.x));right=math.max(right,math.ceil(p.x))
  top=math.min(top,math.floor(p.y));bottom=math.max(bottom,math.ceil(p.y))
 end
 assert(right-left+1<=limits[2] and bottom-top+1<=limits[3] and #layout.specs<=limits[4],
  "24-feed station balancer expanded beyond its compact footprint")
end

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

-- Wide mine outlets feed the 32-way core around a north turn. The old folded
-- template put all twelve joins on that turn, 37 tiles before the main core.
do
 local planner=require("mpp.belt_planner")
 local sources={count=44}
 for i=1,sources.count do sources[i]={x_start=105+(i%4)*2,y=22+2*i,local_outlet=true} end
 local state={coords={gx=0,gy=0,tw=160,th=150},belt_specification=sources,
  direction_choice="west",belt_direction=N,belt_x=-25,belt_y=-72,belt_target={position={x=-26,y=-73}},
  belt_choice="express-transport-belt",output_balance_choice=true,output_belt_count_choice=32}
 local ok,parts=planner.plan(state);assert(ok and state.balanced_output_count==32)
 local cells,joins={},{}
 for _,p in ipairs(parts) do
  for x=math.floor(p.grid_x),math.ceil(p.grid_x) do for y=math.floor(p.grid_y),math.ceil(p.grid_y) do
   assert(not cells[key(x,y)],"wide mine route overlaps a mouth or the core");cells[key(x,y)]=p
  end end
  if p.name=="express-splitter" and p.grid_x>60 then joins[#joins+1]=p end
 end
 assert(#joins==12,"wide bundle did not merge at the twelve collector pairs")
 for i=1,12 do
  local a,b=sources[2*i-1],sources[2*i]
  local mouth=cells[key(math.min(a.x_start,b.x_start)-2,a.y)]
  assert(mouth and mouth.name=="express-splitter" and mouth.direction==W,"misplaced mine-mouth splitter")
 end
 -- At the tightest turn the belt changes from west to north immediately
 -- before entering the core; the output bank ends at the clicked row.
 local y=sources[1].y
 local saw_turn=false
 for x=state.belt_x,state.belt_x+31 do
  local corner,core=cells[key(x,y)],cells[key(x,y-1)]
  local before=cells[key(x+1,y)]
  if corner and corner.direction==N and before and before.direction==W and core and core.name=="express-splitter" then saw_turn=true end
  assert(cells[key(x,state.belt_y)].direction==N)
 end
 assert(saw_turn,"main balancer does not start at the bend")
 local blocked_y=sources[1].y
 state.grid={get_tile=function(_,x,row) if x<105 and row==blocked_y then return {built_thing="drill"} end end}
 local success,_,diagnostic=planner.plan(state)
 assert(not success and #diagnostic.issues>0,"blocked mouth silently rebuilt a remote splitter bank")
end
print("Output balancer OK: "..cases.." physical flow shares, tunnel pairing, geometry and outlet bend placement")
