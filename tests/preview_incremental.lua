-- Compare retained belt geometry with fresh construction and current world checks.
game={tick=1}
defines={direction={north=0}}
local player={force={}}
local surface={}
local coords={gx=71,gy=-5,tw=128,th=128}
local observed={}
local shared,blocked
local function probe(p)
 assert(p.x%1==0 and p.y%1==0,"used snapped coordinates in a builder check")
end
package.loaded["mpp.obstacles"]={
 shared_entity=function(state,name,p,d,q)
  probe(p)
  return shared==p.x and {} or nil
 end,
 placement_checker=function(state,name,d)
  return function(p)
   probe(p)
   observed[p.x]=true
   return not (blocked and p.x==blocked)
  end
 end,
}
package.loaded["mpp.mpp_util"]={
 bp_direction={west={[0]=0,[4]=4}},
 reverter_delegate=function(c)
  return function(x,y) return c.gx+x,c.gy+y end
 end
}
package.loaded["mpp.belt_planner"]={place_landfill=function() end}
package.loaded["mpp.builder"]={
 create_entity_builder=function(state)
  return function(piece)
   local x,y=state.coords.gx+piece.grid_x,state.coords.gy+piece.grid_y
   piece.inner_name=piece.name;piece.name="entity-ghost"
   piece.player=state.player;piece.force=state.player.force
   piece.position={x=x+.5,y=y+.5}
   piece.preview_blocked=x==blocked or nil
   piece.preview_existing=x==shared or nil
   state._preview_specs[#state._preview_specs+1]=piece
   return piece
  end
 end
}
local work=require("mpp.preview_construction")
local function run(previous,keep,mutate)
 local state={preview_only=true,surface=surface,player=player,belt_choice="express",direction_choice="west",
  _route_ignored={},coords=coords,_preview_specs={}}
 local raw={}
 for x=1,600 do raw[x]={name="express",thing="belt",direction=4,quality="normal",grid_x=x,grid_y=-2} end
 if mutate then mutate(raw,state) end
 local job=work.begin(state,raw,false,previous)
 job.keep_routes=keep
 local steps=0
 repeat
  game.tick=game.tick+1
  steps=steps+1
 until work.step(job,64)
 assert(steps<=12)
 assert(#state._preview_specs==600)
 for i,p in ipairs(raw) do
  if keep then assert(p.name=="express" and not p.position,"applied route was mutated")
  else assert(p==state._preview_specs[i],"cached route was not materialized in order") end
 end
 return job
end
for _,keep in ipairs{true,false} do
 shared=nil;blocked=nil
 local base=run(nil,keep)
 local prior=base.belts
 local warm=run(prior,keep)
 assert(warm.reused==600)
 for i=1,600 do assert(observed[coords.gx+i] and base.state._preview_specs[i]==warm.state._preview_specs[i]) end
 shared=coords.gx+103;blocked=coords.gx+447
 local change=run(prior,keep,function(t)
  t[7].direction=0
  t[38].quality="rare"
  t[504].filter="iron-ore"
  t[520].preview_blocked=true
 end)
 local result=change.state._preview_specs
 assert(change.reused==594)
 assert(result[7].direction==0 and result[38].quality=="rare" and result[504].filter)
 assert(result[103].preview_existing and result[447].preview_blocked)
 assert(not base.state._preview_specs[103].preview_existing and not base.state._preview_specs[447].preview_blocked)
 local shifted=run(prior,keep,function(_,state) state.coords={gx=1,gy=0,tw=128,th=128} end)
 assert(not shifted.reused)
 assert(not run(prior,keep,function(_,state) state.surface={} end).reused)
 assert(not run(prior,keep,function(_,state) state.player={force={}} end).reused)
end
print("Incremental preview checks passed for both output modes")
