local direction = defines.direction
local mpp_util = require("mpp.mpp_util")
local obstacles = require("mpp.obstacles")
local terrain = require("mpp.terrain")
local station_sync = require("mpp.station_sync")
local EAST, NORTH, SOUTH, WEST, ROTATION = mpp_util.directions()
local coord_revert_world = mpp_util.revert_world
local builder = {}

local quality_enabled = script.feature_flags.quality
local preview_shapes = {}

function builder.record_preview(state, spec)
	if spec.name == "entity-ghost" then
		local shape=preview_shapes[spec.inner_name]
		if not shape then
			local proto=prototypes.entity[spec.inner_name]
			local ok,value=pcall(function() return proto.supports_direction end)
			local directional=ok and value==true
			if not ok then directional=proto.type~="electric-pole" and proto.type~="lamp"
				and proto.type~="beacon" and proto.type~="pipe" and proto.type~="heat-pipe"
				and proto.type~="container" and proto.type~="logistic-container" and proto.type~="furnace" end
			shape={directional=directional,off_grid=proto.has_flag("placeable-off-grid"),width=proto.tile_width,height=proto.tile_height}
			preview_shapes[spec.inner_name]=shape
		end
		if not shape.directional and not spec.station_stock then spec.direction=direction.north end
		local pos = spec.position
		local x,y = pos.x or pos[1],pos.y or pos[2]
		if not shape.off_grid and not spec.station_rail then
			local w,h = shape.width,shape.height
			if spec.direction == direction.east or spec.direction == direction.west then w,h = h,w end
			local ox,oy = (w % 2)/2,(h % 2)/2
			x,y = math.floor(x+0.5-ox)+ox,math.floor(y+0.5-oy)+oy
		end
		spec.position = {x=x,y=y}
	end
	state._preview_specs[#state._preview_specs+1] = spec
	return spec
end

---@class GhostSpecification : LuaSurface.create_entity_param.entity_ghost
---@field inner_name? nil
---@field position? nil
---@field grid_x number Grid x coordinate
---@field grid_y number Grid x coordinate
---@field radius number? Object radius or default to 0.5 if nil
---@field extent_w number? Object extent from origin, converted from radius if nil
---@field extent_h number? Object extent from origin, converted from radius if nil
---@field thing GridBuilding Enum for the grid
---@field items table<string, number>? Item requests
---@field pickup_position MapPosition.0?
---@field drop_position MapPosition.0?

---@class PowerPoleGhostSpecification : GhostSpecification
---@field no_light boolean
---@field ix number
---@field iy number

---@alias EntityBuilderFunction fun(ghost: GhostSpecification, check_allowed: boolean?): LuaEntity?

---@class EntityBuilderOptions
---@field do_deconstruction boolean?
---@field diagnostic boolean? Capture rejected entities for a failed preview without changing the world or grid
---@field obstacles_checked boolean? Successful output plan checked these specs synchronously in this tick (preview only)

--- Builder for a convenience function that automatically translates
--- internal grid state for a surface.create_entity call
---@param state MinimumPreservedState | State | BeltinatorState
---@param opts EntityBuilderOptions?
---@return EntityBuilderFunction
function builder.create_entity_builder(state, opts)
	opts = opts or {}
	-- Only callers immediately materializing a successful preview route can
	-- reuse its obstacle checks. Apply and later ticks always validate again.
	local checked_tick=opts.obstacles_checked and state.preview_only and game.tick
	local placement_checkers={}
	local function can_place(name,position,direction)
		local facing=placement_checkers[name]
		if not facing then facing={};placement_checkers[name]=facing end
		local entry=facing[direction]
		if not entry or entry.tick~=game.tick then
			entry={tick=game.tick,check=obstacles.placement_checker(state,name,direction)};facing[direction]=entry
		end
		return entry.check(position)
	end
	local c = state.coords
	local grid = state.grid
	local DIR = state.direction_choice
	local surface = state.surface
	local gx, gy, tw, th = c.gx, c.gy, c.tw, c.th
	local direction_conv = mpp_util.bp_direction[state.direction_choice]
	local collected_ghosts = state._collected_ghosts
	-- local is_space = state.is_space

	
	local _player = state.player
	local _force = _player.force
	local _build_check_type = defines.build_check_type.blueprint_ghost
	local probe={}
	local convert=state.preview_only and opts.diagnostic and state._route_ignored and mpp_util.reverter_delegate(c,DIR)
	
	return function(ghost, check_allowed)
		-- Validation and construction can share the planned placement lists.
		if state._apply_environment then ghost=table.deepcopy(ghost) end
		ghost.raise_built = true
		ghost.player = _player
		ghost.force = _force
		---@diagnostic disable-next-line: assign-type-mismatch
		if ghost.thing=="lamp" then
			ghost.name=state.lamp_entity_choice or ghost.name
			ghost.quality=state.lamp_quality_choice or ghost.quality
		end
		ghost.inner_name = ghost.name
		ghost.name="entity-ghost"
		local position
		if convert and state.preview_only and not check_allowed then
			-- record_preview stores a separate snapped position for each entity.
			probe.x,probe.y=convert(ghost.grid_x,ghost.grid_y)
			position=probe
		else
			position=coord_revert_world(gx,gy,DIR,ghost.grid_x,ghost.grid_y,tw,th)
			probe.x,probe.y=position[1],position[2]
		end
		---@diagnostic disable-next-line: assign-type-mismatch
		ghost.position = position
		ghost.direction=direction_conv[ghost.direction or defines.direction.north]
		local shared=obstacles.shared_entity(state,ghost.inner_name,probe,ghost.direction,ghost.quality)
		ghost.preview_existing=shared~=nil or nil
		if not shared and not (state.preview_only and checked_tick and checked_tick==game.tick)
			and not can_place(ghost.inner_name,probe,ghost.direction) then
			state._obstacle_skipped = (state._obstacle_skipped or 0) + 1
			if not (opts.diagnostic and state.preview_only) then return end
			ghost.preview_blocked=true
		end
		
		if not quality_enabled then ghost.quality = nil end
		
		local pickup, drop = ghost.pickup_position, ghost.drop_position
		if pickup then
			local x, y = mpp_util.rotate((pickup.x or pickup[1]), (pickup.y or pickup[2]), direction[DIR])
			ghost.pickup_position = {x=x, y=y}
		end
		if drop then
			local x, y = mpp_util.rotate((drop.x or drop[1]), (drop.y or drop[2]), direction[DIR])
			ghost.drop_position = {x=x, y=y}
		end

		--local can_place = surface.can_place_entity(ghost)
		if check_allowed and not surface.can_place_entity{
			name = ghost.inner_name,
			-- name = "entity-ghost",
			-- inner_name = ghost.inner_name,
			force = _force,
			position = position,
			direction = ghost.direction,
			build_check_type = _build_check_type,
			--forced = true,
		} then
			return
		end
		
		if opts.do_deconstruction and not state.preview_only and not shared then
			terrain.deconstruct(state,obstacles.entity_box(ghost.inner_name,probe,ghost.direction))
		end

		local result
		if state.preview_only then result = builder.record_preview(state,ghost)
		elseif shared then result=shared
		else result = surface.create_entity(ghost) end
		if result then
			if not state.preview_only then
				if ghost.input_priority then result.splitter_input_priority=ghost.input_priority end
				if ghost.output_priority then result.splitter_output_priority=ghost.output_priority end
				if ghost.filter and prototypes.entity[ghost.inner_name].type=="splitter" then result.splitter_filter=ghost.filter end
				if ghost.station_name then result.backer_name=ghost.station_name;result.trains_limit=1 end
				if ghost.station_circuit then station_sync.place(state,result,ghost.station_circuit) end
			end
			if ghost.thing and grid and not opts.diagnostic then
				grid:build_specification(ghost)
			end
			
			if collected_ghosts and not state.preview_only and not shared then
				collected_ghosts[#collected_ghosts+1] = result
			end
		end
		return result
	end
end

return builder
