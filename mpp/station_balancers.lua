local balancer=require("mpp.output_balancer")
local bank={feeds_per_wagon=6}
local E,S,W=defines.direction.east,defines.direction.south,defines.direction.west

-- Every wagon receives the same number of equally supplied channels from
-- one global balancer. Use enough channels to preserve all incoming capacity
-- up to the six-belt loading capacity of each wagon.
function bank.channels(inputs,wagons)
 return math.min(bank.feeds_per_wagon,math.ceil(inputs/wagons))
end

function bank.feed_position(index)
 local wagon=math.floor(index/bank.feeds_per_wagon)
 return 7*wagon+index%bank.feeds_per_wagon,wagon+1
end

-- Schedule only the bends that would intersect a neighbour's straight stem.
-- Independent wagon groups share rows instead of using a 24-row staircase.
local function bend_rows(sources,targets)
 local rows,depth={},0
 local function visit(i)
  if rows[i] then return rows[i] end
  local x,tx=sources[i],targets[i]
  local row=x==tx and 0 or 1
  if tx<x then
   for j=i-1,1,-1 do if sources[j]>=tx then row=math.max(row,visit(j)+1) else break end end
  elseif tx>x then
   for j=i+1,#sources do if sources[j]<=tx then row=math.max(row,visit(j)+1) else break end end
  end
  rows[i]=row;depth=math.max(depth,row)
  return row
 end
 for i=1,#sources do visit(i) end
 return rows,depth
end

-- Rows at an aligned module boundary can be deleted only when every port
-- has an ordinary forward belt and no other footprint or reserved cell.
local function straight_rows(specs,keepout,start,step,left,width,belt_name)
 local rows={}
 for _,p in ipairs(specs) do
  for y=math.floor(p.y),math.ceil(p.y) do
   if p.name==belt_name and p.direction==S and p.y==y and p.x>=left and p.x<left+width then
    rows[y]=(rows[y] or 0)+1
   else rows[y]=-math.huge end
  end
 end
 for _,p in ipairs(keepout) do rows[p.y]=-math.huge end
 local count=0
 while rows[start+step*count]==width do count=count+1 end
 return count
end

local geometry_cache,cache_order={},{}
local function build(inputs,wagons,belt_name,layout,prefix,sideways)
 local sources,targets={},{}
 local module_count=prefix and wagons or 1
 local module_outputs=bank.feeds_per_wagon*(prefix and 1 or wagons)
 local left,right=math.huge,-math.huge
 for _,piece in ipairs(layout.specs) do left=math.min(left,math.floor(piece.x));right=math.max(right,math.ceil(piece.x)) end
 for _,port in ipairs(layout.inputs) do left=math.min(left,port.x);right=math.max(right,port.x) end
 local pitch=math.max(7,right-left+1)
 for module=1,module_count do
  local start=(module-1)*pitch-left
  for lane=0,module_outputs-1 do
   local index=#sources
   sources[index+1]=start+lane
   targets[index+1]=bank.feed_position(index)
  end
 end
 local best,offset,best_distance=math.huge,0,math.huge
 for shift=-pitch*module_count,7*wagons do
  local moved,distance={},0
  for i,x in ipairs(sources) do moved[i]=x+shift;distance=distance+math.abs(moved[i]-targets[i]) end
  local _,depth=bend_rows(moved,targets)
  if depth<best or depth==best and distance<best_distance then best,offset,best_distance=depth,shift,distance end
 end
 for i,x in ipairs(sources) do sources[i]=x+offset end
 local rows,depth=bend_rows(sources,targets)
 local output_y=-depth
 local specs,keepout,ports={},{},{}
 local function add(name,x,y,direction,extra)
  local p={name=name,x=x,y=y,direction=direction or S}
  for k,v in pairs(extra or {}) do if k~="x" and k~="y" and k~="direction" then p[k]=v end end
  specs[#specs+1]=p
 end
 local function belt(x,y,direction) add(belt_name,x,y,direction) end
 local function connect(xs,xt,levels,from,to)
  for i,x in ipairs(xs) do
   local tx=xt[i]
   if x==tx then for y=from+1,to do belt(x,y) end
   else
    local turn=from+levels[i]
    for y=from+1,turn-1 do belt(x,y) end
    local step=x<tx and 1 or -1
    for col=x,tx-step,step do belt(col,turn,step==1 and E or W) end
    for y=turn,to do belt(tx,y) end
   end
  end
 end
 local front=math.huge
 for module=1,module_count do
  local dx,dy=(module-1)*pitch-left+offset,output_y-layout.output_y
  for _,p in ipairs(layout.specs) do add(p.name,p.x+dx,p.y+dy,p.direction,p) end
  for _,p in ipairs(layout.keepout) do keepout[#keepout+1]={x=p.x+dx,y=p.y+dy} end
  for _,p in ipairs(layout.inputs) do
   ports[#ports+1]={x=p.x+dx,y=p.y+dy,group=module}
   front=math.min(front,p.y+dy)
  end
 end
 for _,p in ipairs(ports) do
  for y=front+1,p.y do belt(p.x,y) end
  p.y=front
 end
 if prefix then
  -- All local inputs are supplied by the global stage, not just stations
  -- with fewer input belts than wagons. A large station keeps multiple
  -- channels per wagon instead of throttling the whole station to four.
  if sideways then
   -- Small global cores fit beside the wagon modules, in front of the
   -- locomotive section. Turn their outputs east and fan directly into
   -- the local inputs; this avoids stacking two cores and a tall fan-out.
   local dx,dy=ports[1].x-2,front-2
   local left,top=math.huge,math.huge
   local function rotated(p) return dx+p.y-prefix.output_y,dy-p.x end
   for _,p in ipairs(prefix.specs) do
    local x,y=rotated(p)
    left=math.min(left,math.floor(x));top=math.min(top,math.floor(y))
    add(p.name,x,y,(p.direction-4)%16,p)
   end
   for _,p in ipairs(prefix.keepout) do
    local x,y=rotated(p);keepout[#keepout+1]={x=x,y=y}
   end
   for i,port in ipairs(ports) do
    local row=dy-(i-1)
    for x=dx+1,port.x-1 do belt(x,row,E) end
    for y=row,front do belt(port.x,y) end
   end
   local inlets={}
   for i,p in ipairs(prefix.inputs) do
    local x,y=rotated(p);inlets[i]={x=x,y=y}
    left=math.min(left,x);top=math.min(top,y)
   end
   ports={}
   for i,p in ipairs(inlets) do
    local x=left-inputs+i-1
    for y=top,p.y-1 do belt(x,y) end
    for col=x,p.x do belt(col,p.y,E) end
    ports[i]={x=x,y=top-1}
   end
  else
   local xs,xt={},{}
   local dx=ports[1].x
   for i,p in ipairs(ports) do xs[i]=dx+i-1;xt[i]=p.x end
   local levels,d=bend_rows(xs,xt)
   local tail=0
   for _,p in ipairs(prefix.specs) do tail=math.max(tail,p.y-prefix.output_y) end
   local bottom=front-d-tail-1
   local end_row=prefix.output_y
   local aligned=d==0 and tail==0
   if aligned then
    -- The two banks have the same port columns. Mate the last active row
    -- of the global balancer directly to the first active wagon row.
    local width=#ports
    local old_front=front
    local local_rows=straight_rows(specs,keepout,front+1,1,dx,width,belt_name)
    local global_rows=straight_rows(prefix.specs,prefix.keepout,end_row,-1,0,width,belt_name)
    -- Preserve at least one input/output entity on a pass-through template.
    for _,port in ipairs(prefix.inputs) do global_rows=math.min(global_rows,end_row-port.y-1) end
    end_row=end_row-math.max(0,global_rows)
    front=front+local_rows
    if local_rows>0 then
     local kept={}
     for _,piece in ipairs(specs) do if piece.y<=old_front or piece.y>front then kept[#kept+1]=piece end end
     specs=kept
    end
    bottom=front
   end
   local dy=bottom-end_row
   for _,p in ipairs(prefix.specs) do if p.y<=end_row or not aligned then add(p.name,p.x+dx,p.y+dy,p.direction,p) end end
   for _,p in ipairs(prefix.keepout) do keepout[#keepout+1]={x=p.x+dx,y=p.y+dy} end
   for _,x in ipairs(xs) do
    for y=bottom+1,bottom+tail do belt(x,y) end
   end
   if not aligned then connect(xs,xt,levels,bottom+tail,front) end
   ports={}
   for _,p in ipairs(prefix.inputs) do ports[#ports+1]={x=p.x+dx,y=p.y+dy} end
  end
 end
 local stage={first=1,last=#specs,first_reserved=1,outputs={}}
 for _,x in ipairs(sources) do stage.outputs[#stage.outputs+1]={x=x,y=output_y} end
 connect(sources,targets,rows,output_y,0)
 local label=layout.source_label
 if prefix then label=prefix.source_label.." + "..wagons.." × "..label end
 local channels=not prefix and wagons>1 and bank.feeds_per_wagon or #layout.inputs
 return {specs=specs,keepout=keepout,inputs=ports,stage=stage,output_y=0,channels_per_wagon=channels,shared=true,
  source_label=label}
end

function bank.geometry(inputs,wagons,belt_name,weights)
 local key=belt_name..":"..inputs..":"..wagons
 local layout=geometry_cache[key]
 if not layout then
  local direct,err=balancer.geometry(inputs,bank.feeds_per_wagon*wagons,belt_name)
  if direct then
   layout=build(inputs,wagons,belt_name,direct)
  elseif wagons>1 then
   local fallback_error
   for channels=bank.channels(inputs,wagons),bank.feeds_per_wagon-1 do
    local outputs=wagons*channels
    local sideways=outputs<=8 and inputs<=8
    local geometry=sideways and balancer.geometry or balancer.entrance_geometry
    local prefix,reason=geometry(inputs,outputs,belt_name)
    if prefix then
     local module
     module,reason=balancer.geometry(channels,bank.feeds_per_wagon,belt_name)
     if module then layout=build(inputs,wagons,belt_name,module,prefix,sideways);break end
    end
    fallback_error=fallback_error or reason
   end
   err=fallback_error or err
  end
  if not layout then return nil,err end
  geometry_cache[key]=layout;cache_order[#cache_order+1]=key
  if #cache_order>16 then geometry_cache[table.remove(cache_order,1)]=nil end
 end
 local result={}
 for k,v in pairs(layout) do result[k]=v end
 local total=0
 for i=1,inputs do total=total+(weights and weights[i] or 1) end
 result.groups={}
 for i=1,wagons do result.groups[i]={count=layout.channels_per_wagon,load=total/wagons} end
 return result
end

return bank
