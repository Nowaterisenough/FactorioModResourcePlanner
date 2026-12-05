local obstacles = require("mpp.obstacles")
local builder = require("mpp.builder")
local rods = {}
local name = "lightning-rod"
local floor,ceil = math.floor,math.ceil
local cached_settings
local function protection()
	if not cached_settings then
		local entry=prototypes.mod_data["mpp-lightning-protection"]
		cached_settings=entry and entry.data
	end
	return cached_settings
end

function rods.available(surface)
	local proto=prototypes.entity[name]
	if not proto then return false end
	local config=protection()
	if not config or not surface.planet or not config.planets[surface.planet.name] then return false end
	if surface.ignore_surface_conditions then return true end
	for _,condition in pairs(proto.surface_conditions or {}) do
		local value=surface.get_property(condition.property)
		if condition.min and value<condition.min or condition.max and value>condition.max then return false end
	end
	return true
end

-- Use the final world placements so station rails, output routes and blueprint
-- buildings occupy the same tiles during preview and construction.
function rods.place(state)
	if not rods.available(state.surface) then return end
	local reach=protection().reach
	if not reach or reach<=0 then return end
	local occupied,groups,ordered,planned_rods={},{},{},{}
	local function key(x,y) return x..","..y end
	local function group_key(x,y) return key(floor(x/reach),floor(y/reach)) end
	for _,spec in ipairs(state.preview_only and state._preview_specs or state._collected_ghosts) do
		if (state.preview_only or spec.valid) and spec.name=="entity-ghost" then
			local entity_name=state.preview_only and spec.inner_name or spec.ghost_name
			local p=spec.position
			local x,y=p.x or p[1],p.y or p[2]
			if entity_name==name then planned_rods[#planned_rods+1]={x=x,y=y} end
			local x1,y1,x2,y2=obstacles.entity_bounds(entity_name,x,y,spec.direction)
			for tx=floor(x1+.001),ceil(x2-.001)-1 do
				for ty=floor(y1+.001),ceil(y2-.001)-1 do occupied[key(tx,ty)]=true end
			end
			local id=group_key(x,y)
			if not groups[id] then groups[id]={};ordered[#ordered+1]=groups[id] end
			local group=groups[id]
			group[#group+1]={x=x,y=y}
		end
	end
	local nearby={}
	local function protect(p)
		for x=floor((p.x-reach)/reach),floor((p.x+reach)/reach) do
			for y=floor((p.y-reach)/reach),floor((p.y+reach)/reach) do
				local id=key(x,y)
				nearby[id]=nearby[id] or {}
				nearby[id][#nearby[id]+1]=p
			end
		end
	end
	for _,pos in ipairs(planned_rods) do protect(pos) end
	local function covered(p)
		for _,rod in ipairs(nearby[group_key(p.x,p.y)] or {}) do
			if (rod.x-p.x)^2+(rod.y-p.y)^2<=reach^2 then return true end
		end
	end
	local function place_near(cx,cy,targets)
		for ring=0,reach do
			for dy=-ring,ring do for dx=-ring,ring do
				if math.max(math.abs(dx),math.abs(dy))==ring then
					local x,y=floor(cx)+dx,floor(cy)+dy
					local pos={x=x+.5,y=y+.5}
					local fits=not occupied[key(x,y)]
					for _,p in ipairs(targets) do
						if not fits or (p.x-pos.x)^2+(p.y-pos.y)^2>reach^2 then fits=false;break end
					end
					if fits and state.surface.can_place_entity{name=name,position=pos,force=state.player.force} then
						local spec={name="entity-ghost",inner_name=name,position=pos,force=state.player.force,player=state.player,raise_built=true}
						local rod
						if state.preview_only then rod=builder.record_preview(state,spec)
						else rod=state.surface.create_entity(spec);if rod then table.insert(state._collected_ghosts,rod) end end
						if rod then occupied[key(x,y)]=true;protect(pos);return true end
					end
				end
			end end
		end
	end
	local missed=false
	local existing={}
	for _,group in ipairs(ordered) do
		local first=group[1]
		local bx,by=floor(first.x/reach)*reach,floor(first.y/reach)*reach
		local area={{bx-reach,by-reach},{bx+2*reach,by+2*reach}}
		local function include_existing(entities)
			for _,entity in pairs(entities) do
				local p=entity.position
				if not existing[entity.unit_number] and not occupied[key(floor(p.x),floor(p.y))]
					and not entity.to_be_deconstructed(state.player.force) then
					existing[entity.unit_number]=true
					protect(p)
				end
			end
		end
		include_existing(state.surface.find_entities_filtered{area=area,name=name,force=state.player.force})
		include_existing(state.surface.find_entities_filtered{area=area,ghost_name=name,force=state.player.force})
		local targets,sx,sy={},0,0
		for _,p in ipairs(group) do
			if not covered(p) then targets[#targets+1]=p;sx=sx+p.x;sy=sy+p.y end
		end
		if #targets>0 and not place_near(sx/#targets,sy/#targets,targets) then
			for _,p in ipairs(targets) do
				if not covered(p) and not place_near(p.x,p.y,{p}) then missed=true end
			end
		end
	end
	if missed then
		local warning={"mpp.lightning_rod_space"}
		state.preview_warning=state.preview_warning and {"",state.preview_warning,"\n",warning} or warning
		if not state.preview_only then state.player.print(warning) end
	end
end

return rods
