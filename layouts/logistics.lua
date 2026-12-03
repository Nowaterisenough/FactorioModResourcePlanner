local simple = require("layouts.simple")
local compact = require("layouts.compact")

---@class LogisticsLayout : CompactLayout
local layout = table.deepcopy(compact)

layout.name = "logistics"
layout.translation = {"", "[entity=passive-provider-chest] ", {"mpp.settings_layout_choice_logistics"}}

layout.restrictions.belt_available = false
layout.restrictions.belt_merging_available = false
layout.restrictions.belt_planner_available = false
layout.restrictions.pole_zero_gap = false
layout.restrictions.logistics_available = true
layout.restrictions.lane_filling_info_available = false

layout.do_power_pole_joiners = true

---@param self LogisticsLayout
---@param state SimpleState
function layout:prepare_belt_layout(state)
	local G, M, P = state.grid, state.miner, state.pole
	local chests,occupied = {},{}
	state.builder_belts=chests
	for _,drill in ipairs(state.best_attempt.miners) do
		local drop=M.output_rotated[drill.direction]
		local x,y=drill.x+drop.x,drill.y+drop.y
		local row=occupied[y] or {};occupied[y]=row
		if not row[x] then
			row[x]=true
			chests[#chests+1]={name=state.logistics_choice,quality=state.logistics_quality_choice,
				thing="container",grid_x=x,grid_y=y}
			G:build_thing_simple(x,y,"container")
		end
	end

	if (
		self.do_power_pole_joiners
		and state.pole_choice ~= "none"
		and state.pole_choice ~= "zero_gap"
		and M.size * 2 + 1 >= math.floor(P.wire)
		and M.size < (P.wire - 1) * 2
		and state.power_grid:get_y_gap() < P.wire * 2
	) then
		state.belts=state.belts or self:_process_mining_drill_lanes(state)
		return "prepare_power_pole_joiners"
	end
	
	return self.name=="simple_chests" and "prepare_lamp_layout" or "expensive_deconstruct"
end

function layout:prepare_power_pole_joiners(state)
	simple.prepare_power_pole_joiners(self, state)
	return "expensive_deconstruct"
end

---@param self SimpleLayout
---@param state SimpleState
---@return CallbackState
function layout:finish(state)
	if state.preview_only then return false end
	if state.statistics_choice and state.player.valid then
		state.player.print({"mpp.msg_print_info_miner_placement_no_lanes", #state.best_attempt.miners, #state.resources})
	end
	return false
end

return layout
