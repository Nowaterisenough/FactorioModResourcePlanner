-- Layout IDs in saved tasks describe the actual planner. Player settings keep
-- the drill arrangement and the way its output is collected independently.
local output = {}
local chest_layouts = {
	simple="simple_chests", compact="logistics", super_compact="compact_logistics",
	sparse="sparse_logistics", pipe="pipe_chests",
}
local arrangements = {}
for layout,chests in pairs(chest_layouts) do arrangements[chests]=layout end

function output.arrangement(name) return arrangements[name] or name end
function output.available(name) return chest_layouts[output.arrangement(name)]~=nil end

function output.uses_chests(choices)
	local name=choices.layout_choice
	return arrangements[name]~=nil or (chest_layouts[name]~=nil and choices.mining_output_choice=="chest")
end

function output.local_collection(choices)
	return choices.layout_choice=="direct_train" or output.uses_chests(choices)
end

function output.layout(choices)
	local name=choices.layout_choice
	return output.uses_chests(choices) and (chest_layouts[name] or name) or name
end

function output.migrate(choices)
	local name=choices.layout_choice=="oil" and choices.mining_layout_choice or choices.layout_choice
	if arrangements[name] then choices.mining_output_choice="chest" end
	choices.layout_choice=output.arrangement(choices.layout_choice)
	choices.mining_layout_choice=output.arrangement(choices.mining_layout_choice)
	choices.mining_output_choice=choices.mining_output_choice or "belt"
end

return output
