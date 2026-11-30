-- Equipment profiles are keyed by entity prototype. Slot indices are one-based here
-- and zero-based in Factorio's item insertion plans.
local modules = {}

function modules.allowed(proto, item)
	if not proto or not item or item.type ~= 'module' then return false end
	if proto.allowed_module_categories and not proto.allowed_module_categories[item.category] then return false end
	if proto.allowed_effects then
		for effect, bonus in pairs(item.get_module_effects('normal')) do
			if bonus > 0 and not proto.allowed_effects[effect] then return false end
		end
	end
	return true
end

function modules.inventory(proto)
	return proto.type == 'beacon' and defines.inventory.beacon_modules or defines.inventory.mining_drill_modules
end

function modules.capacity(proto, quality)
	return proto.get_inventory_size(modules.inventory(proto), quality or 'normal') or 0
end

function modules.profile(choices, proto, quality)
	local saved = choices.equipment_modules and choices.equipment_modules[proto.name]
	if saved then return saved end
	-- Previous versions applied a single module to every slot of the selected building.
	local key = proto.type == 'beacon' and 'beacon_module' or 'module'
	local item = prototypes.item[choices[key..'_choice'] or 'none']
	local slots = {}
	if modules.allowed(proto, item) then
		local item_quality = choices[key..'_quality_choice'] or 'normal'
		for i = 1, modules.capacity(proto, quality) do slots[i] = {name=item.name, quality=item_quality} end
	end
	return {enabled=true, slots=slots}
end

function modules.valid_slot(slot)
	return slot and prototypes.item[slot.name] and (not slot.quality or slot.quality=='normal' or prototypes.quality[slot.quality])
end

function modules.plan(choices, proto, quality)
	if not proto then return end
	local profile = modules.profile(choices, proto, quality)
	if not profile.enabled or not next(profile.slots) then return end
	local groups, plan = {}, {}
	local inventory = modules.inventory(proto)
	for i = 1, modules.capacity(proto, quality) do
		local slot = profile.slots[i]
		if modules.valid_slot(slot) and modules.allowed(proto, prototypes.item[slot.name]) then
			local tier = slot.quality or 'normal'
			local qualities = groups[slot.name] or {}
			groups[slot.name] = qualities
			local request = qualities[tier]
			if not request then
				request = {id={name=slot.name, quality=tier}, items={in_inventory={}}}
				qualities[tier] = request
				plan[#plan+1] = request
			end
			local targets = request.items.in_inventory
			targets[#targets+1] = {inventory=inventory, stack=i-1}
		end
	end
	if #plan>0 then return plan end
end

function modules.effects(choices, proto, quality)
	local result = {speed=0, productivity=0}
	for _, request in ipairs(modules.plan(choices, proto, quality) or {}) do
		local effects = prototypes.item[request.id.name].get_module_effects(request.id.quality)
		local count = #request.items.in_inventory
		result.speed = result.speed + (effects.speed or 0) * count
		result.productivity = result.productivity + (effects.productivity or 0) * count
	end
	return result
end

return modules
