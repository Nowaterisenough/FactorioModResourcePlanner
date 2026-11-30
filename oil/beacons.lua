-- Pack the grid around pumpjacks after pipes and heat have claimed their tiles.
local obstacles = require("mpp.obstacles")
local packing = {}
local floor, ceil = math.floor, math.ceil

local function key(x, y) return x..","..y end

-- Strict overlap matches the native beacon supply area. Each footprint's grid
-- parity also matters for even-sized or rectangular modded beacons.
local function sites_around(job, well, box, reach, px, py)
  local pos = job.positions[well]
  local target = obstacles.entity_box(job.names.pump, pos, job.placements[well].direction)
  return {
    x1 = floor(target.left_top.x-reach-box.right_bottom.x-px)+1+px,
    y1 = floor(target.left_top.y-reach-box.right_bottom.y-py)+1+py,
    x2 = ceil(target.right_bottom.x+reach-box.left_top.x-px)-1+px,
    y2 = ceil(target.right_bottom.y+reach-box.left_top.y-py)-1+py,
  }
end

local function choose(search, job, site)
  job.beacons[#job.beacons+1] = site.pos
  for _,well in ipairs(site.wells) do search.counts[well]=(search.counts[well] or 0)+1 end
  -- Only neighbouring anchors can collide with the tower we just selected.
  for x=site.pos.x-search.width+1,site.pos.x+search.width-1 do
    for y=site.pos.y-search.height+1,site.pos.y+search.height-1 do
      local neighbour=search.by_position[key(x,y)]
      if neighbour then neighbour.blocked=true end
    end
  end
end

local function pack_well(search, job, well)
  local counts,shared={},{}
  local best,most,gain=nil,0,0
  for _,site in ipairs(well) do
    if not site.blocked then
      local phase=site.phase
      counts[phase]=(counts[phase] or 0)+1
      shared[phase]=(shared[phase] or 0)+#site.wells
      if counts[phase]>most or counts[phase]==most and shared[phase]>gain then
        best,most,gain=phase,counts[phase],shared[phase]
      end
    end
  end
  for _,site in ipairs(well) do
    if site.phase==best and not site.blocked then choose(search,job,site) end
  end
end

function packing.step(job, free)
  local proto=prototypes.entity[job.names.beacon]
  local receiver=prototypes.entity[job.names.pump].effect_receiver
  if receiver and not receiver.uses_beacon_effects then return true,{"mpp-oil.beacon_no_position"} end
  local box=proto.collision_box
  local b=job.beacon_search
  if not b or not b.stage then
    job.beacons={} -- Restart any search saved by an older planner.
    b={stage="index",i=1,sites={},by_position={},wells={},order={},counts={},width=proto.tile_width,height=proto.tile_height}
    job.beacon_search=b
  end
  if b.stage=="index" then
    local reach=proto.get_supply_area_distance(job.qualities.beacon)
    local px,py=b.width%2/2,b.height%2/2
    for _=1,512 do
      if not b.rect then
        b.rect=sites_around(job,b.i,box,reach,px,py)
        b.x,b.y=b.rect.x1,b.rect.y1
        b.wells[b.i]={}; b.order[b.i]=b.i
      end
      local x,y=b.x,b.y
      local k=key(x,y)
      local site=b.by_position[k]
      if site==nil then
        local pos={x=x,y=y}
        if free(job,pos,box) then
          site={pos=pos,wells={},phase=(floor(x)%b.width)*b.height+floor(y)%b.height}
          b.sites[#b.sites+1]=site
        else site=false end
        b.by_position[k]=site
      end
      if site then
        site.wells[#site.wells+1]=b.i
        local well=b.wells[b.i]; well[#well+1]=site
      end
      b.x=x+1
      if b.x>b.rect.x2 then b.x=b.rect.x1; b.y=y+1 end
      if b.y>b.rect.y2 then
        b.rect=nil; b.i=b.i+1
        if b.i>#job.positions then
          table.sort(b.order,function(l,r)
            local nl,nr=#b.wells[l],#b.wells[r]
            return nl<nr or nl==nr and l<r
          end)
          b.stage="pack"; b.i=1; break
        end
      end
    end
  elseif b.stage=="pack" then
    -- Give the most constrained wells first choice of a tightly packed grid.
    pack_well(b,job,b.wells[b.order[b.i]])
    b.i=b.i+1
    if b.i>#b.order then b.stage="fill"; b.i=1 end
  else
    for i=b.i,math.min(b.i+127,#b.sites) do
      local site=b.sites[i]
      if not site.blocked then choose(b,job,site) end
      b.i=i+1
    end
    if b.i>#b.sites then
      job.beacon_search=nil
      if #job.beacons==0 then return true,{"mpp-oil.beacon_no_position"} end
      local covered=0
      for _ in pairs(b.counts) do covered=covered+1 end
      return true,{"mpp-oil.beacon_coverage",#job.beacons,covered,#job.positions}
    end
  end
end

return packing
