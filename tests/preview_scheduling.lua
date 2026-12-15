-- Coalesce budgeted preview steps without running heavy successors or another
-- player's queued work in the same scheduling slot.
package.loaded["mpp.pole_connections"]={}
package.loaded["mpp.train_station"]={}
package.loaded["mpp.mpp_util"]={}
package.loaded["mpp.belt_planner"]={}
local completed=0
package.loaded["mpp.preview"]={dispose_task=function() end,complete=function() completed=completed+1 end}
local calls,result=0,true
algorithm={layouts={simple={tick=function(_,state)
 calls=calls+1
 if calls==6 and result==true then return "prepare_connections" end
 return result
end}}}
local runner=require("mpp.task_runner")
local state={layout_choice="simple",preview_only=true,_callback="layout_attempts"}
storage={tasks={state}}
runner.mining_patch_task(state)
assert(calls==4 and state._callback=="layout_attempts","small preview work still waits one tick per batch")
runner.mining_patch_task(state)
assert(calls==6 and state._callback=="prepare_connections","batch crossed into its heavy successor")
runner.mining_patch_task(state);assert(calls==7,"unbounded route step batched")
state._callback="process_grid";state._apply_after_preview=true
runner.mining_patch_task(state);assert(calls==8,"Apply validation budget changed")
state._apply_after_preview=nil;state.preview_only=false
runner.mining_patch_task(state);assert(calls==9,"actual construction budget changed")
state.preview_only=true;result=false
local other={layout_choice="simple",preview_only=true,_callback="layout_attempts"}
storage.tasks[2]=other
runner.mining_patch_task(state)
assert(calls==10 and completed==1 and storage.tasks[1]==other,"batch consumed the next player's job")
result=true
other._apply_after_preview=true
runner.mining_patch_task(other)
assert(calls==14,"Apply stalled on individual ranking batches")
other.debug_dump=true
runner.mining_patch_task(other)
assert(calls==15,"full debug geometry used the scoring-only batch limit")
other.debug_dump=false
result="prepare_miner_layout"
runner.mining_patch_task(other)
assert(calls==16 and other._callback=="prepare_miner_layout","Apply ran placement in the ranking tick")
-- Group only bounded work within one phase and yield on retry.
package.loaded["mpp.builder"]={}
package.loaded["mpp.obstacles"]={}
local planner=package.loaded["mpp.belt_planner"]
local work=require("mpp.preview_construction")
local function steps(phase,action)
	local job={phase=phase,budget={remaining=131072},context={bundle={result={}}},stage={turn={}}}
	local n=0
	planner.step_plan=function(current)
		assert(job==current)
		n=n+1
		if action then return action(current) end
	end
	local ok,routes,details=work.route(job)
	return n,ok,routes,details
end
assert(steps("mine")==4 and steps("prepare")==3 and steps("finish")==5)
assert(steps("mine",function(j) j.phase="fold" end)==1)
assert(steps("route")==3)
assert(steps("route",function(j) j.budget.remaining=j.budget.remaining-256 end)==2)
assert(steps("route",function(j) j.context.bundle=nil end)==1)
assert(steps("route",function(j)
	local items=j.context.bundle.result
	for i=1,960 do items[i]=i end
end)==1)
assert(steps("finish",function(j) j.stage.turn.output_index=2 end)==1)
local diagnostic={}
local n,ok,reason,actual=steps("route",function() return false,"blocked",diagnostic end)
assert(n==1 and ok==false and reason=="blocked" and actual==diagnostic)
print("Preview scheduling: bounded batches, heavy-step boundaries, Apply and player isolation passed")
