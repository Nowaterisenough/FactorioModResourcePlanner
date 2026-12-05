-- Modern ground rail extensions, relative to the socket facing out of the
-- previous rail. Measured with LuaRailEnd.get_rail_extensions("rail").
-- Each entry gives entity, facing, entity center and next socket displacement.
local straight,half,a,b="straight-rail","half-diagonal-rail","curved-rail-a","curved-rail-b"
local quadrant={
 [0]={[-1]={a,0,0,-2,-1,-5},[0]={straight,0,0,-1,0,-2},[1]={a,2,0,-2,1,-5}},
 [1]={[-1]={a,10,1,-3,1,-5},[0]={half,2,1,-2,2,-4},[1]={b,2,1,-2,3,-4}},
 [2]={[-1]={b,10,2,-2,3,-4},[0]={straight,2,1,-1,2,-2},[1]={b,12,2,-2,4,-3}},
 [3]={[-1]={b,4,2,-1,4,-3},[0]={half,4,2,-1,4,-2},[1]={a,12,3,-1,5,-1}},
}
local junction={}
local extensions,bounds={},{}
for heading=0,15 do
 local quarter=math.floor(heading/4)
 local function rotate(x,y)
  for _=1,quarter do x,y=-y,x end
  return x,y
 end
 local moves={};extensions[heading]=moves
 for turn,piece in pairs(quadrant[heading%4]) do
  local name=piece[1]
  local direction=(piece[2]+quarter*4)%((name==straight or name==half) and 8 or 16)
  local x,y=rotate(piece[3],piece[4]);local dx,dy=rotate(piece[5],piece[6])
  moves[turn]={name=name,direction=direction,x=x,y=y,dx=dx,dy=dy}
  bounds[name]=bounds[name] or {}
  -- These arcs are monotone on both axes. Reserve the swept strip between
  -- the sockets, including the train clearance on either side of the rail.
  bounds[name][direction]={math.min(0,dx)-x-1,math.min(0,dy)-y-1,math.max(0,dx)-x+1,math.max(0,dy)-y+1}
 end
end
junction.bounds=bounds

-- Each station track turns towards local south and meets the same perpendicular
-- mainline. Walking four successive native curves gives the tightest quarter
-- turn. The old straight and each new curve meet socket to socket.
local function ladder(lanes, edge, outward, add)
 local main_x,first_y,last_y
 for _,lane in ipairs(lanes) do
  local x,y=edge+outward,lane.y
  local heading=outward==1 and 4 or 12
  for _=1,4 do
   local step=extensions[heading][outward]
   if not add(step.name,x+step.x,y+step.y,step.direction) then return end
   x,y=x+step.dx,y+step.dy
   heading=(heading+outward)%16
  end
  main_x,first_y,last_y=x,first_y or y,y
 end
 -- The uppermost curve starts the mainline. Each lower curve is a turnout
 -- on that same straight track. Both external connections are at the bottom.
 local port_y=last_y+1
 for y=first_y+1,port_y,2 do
  if not add(straight,main_x,y,0) then return end
 end
 local entrance=outward==1
 local signal=entrance and "rail-chain-signal" or "rail-signal"
 if not add(signal,main_x+outward*1.5,port_y+.5,entrance and 8 or 0) then return end
 return {x=main_x,y=port_y,direction=entrance and 0 or 8}
end

-- Align staggered platforms to their outermost end. Try the innermost column
-- first, moving the whole ladder out by one rail only if clearance requires it.
function junction.plan(lanes,outward,allowed)
 local edge=lanes[1].x
 for _,lane in ipairs(lanes) do
  edge=outward==1 and math.max(edge,lane.x) or math.min(edge,lane.x)
 end
 local platform_edge=edge
 local specs={}
 local function add(name,x,y,dir)
  if not allowed(name,x,y,dir) then return false end
  specs[#specs+1]={name=name,grid_x=x,grid_y=y,direction=dir,station_rail=bounds[name] and true or nil}
  return true
 end
 local stride=2*outward
 for _,lane in ipairs(lanes) do
  for x=lane.x+stride,edge,stride do
   if not add(straight,x,lane.y,4) then return end
  end
 end
 while true do
  local aligned=#specs
  local port=ladder(lanes,edge,outward,add)
  if port then
   port.width=math.abs(port.x-platform_edge)-1
   return specs,port
  end
  for i=#specs,aligned+1,-1 do specs[i]=nil end
  edge=edge+stride
  for _,lane in ipairs(lanes) do
   if not add(straight,edge,lane.y,4) then return end
  end
 end
end

return junction
