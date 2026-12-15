local load = require("mpp.belt_load")
local common = require("layouts.common")

local summary = {}

-- Count the final preview, including routed belts and station equipment. Keep
-- only counts in the draft so comparisons never retain the previous layout.
function summary.collect(draft, state, output_count)
	local result = {materials={}, drills=0, beacons=0, stations=0, chests=0, tiles=0}
	local previous
	for _, spec in ipairs(draft.specs) do
		local tile = spec.name == "tile-ghost"
		if tile then result.tiles = result.tiles + 1 end
		local name = spec.inner_name
		if name then
			local quality = spec.quality or "normal"
			if not previous or previous.name~=name or previous.quality~=quality or previous.tile~=tile then
				local key = (tile and "tile/" or "entity/") .. name .. "/" .. quality
				previous = result.materials[key]
				if not previous then
					previous = {name=name, quality=quality, tile=tile, count=0}
					result.materials[key] = previous
				end
			end
			previous.count=previous.count+1
		end
	end
	result.entities = #draft.specs - result.tiles
	draft.tile_count, draft.entity_count = result.tiles, result.entities
	for _, entry in pairs(result.materials) do
		local proto = not entry.tile and prototypes.entity[entry.name]
		local kind = proto and proto.type
		if kind == "mining-drill" then result.drills = result.drills + entry.count
		elseif kind == "beacon" then result.beacons = result.beacons + entry.count
		elseif kind == "train-stop" then result.stations = result.stations + entry.count
		elseif kind == "container" or kind == "logistic-container" then result.chests = result.chests + entry.count end
	end
	result.oil = state.layout_choice == "oil"
	local attempt = state.best_attempt
	local missed = attempt and attempt.heuristics and attempt.heuristics.unconsumed
	if missed and draft.resource_count > 0 then
		result.missed = missed
		result.coverage = 100 * (1 - missed / draft.resource_count)
	end
	local spec = draft.belt_specification
	if spec and spec.count and spec.count > 0 then
		result.inputs = spec.count
		result.outputs = output_count or spec.count
		if state.belt and state.belt.speed and state.miner then
			local capacity = common.get_belt_capacity_multiplier(state)
			local total, delivered, loss = load.totals(state.belts, capacity, output_count)
			result.production = total * state.belt.speed
			result.delivered = delivered * state.belt.speed
			result.loss = loss
		end
	end
	draft.pending_summary = result
end

return summary
