local table_insert = table.insert
local min, max = math.min, math.max
local floor, ceil = math.floor, math.ceil

-- broke: implement power pole connection calculation yourself
-- woke: place ghosts to make factorio calculate the connections

---@class PowerPoleGrid
---@field [number] table<number, GridPole>
local pole_grid_mt = {}
pole_grid_mt.__index = pole_grid_mt
script.register_metatable("mpp.pole_grid", pole_grid_mt)

---@class GridPole
---@field ix number Position in the pole grid
---@field iy number Position in the pole grid
---@field grid_x number Position in the full grid
---@field grid_y number Position in the full grid
---@field built boolean? Does the pole need to be built
---@field entity LuaEntity? Pole ghost LuaEntity
---@field has_consumers boolean Does pole cover any powered items
---@field backtracked boolean
---@field connections table<GridPole, true>
---@field set_id number?
---@field no_light boolean?

function pole_grid_mt.new()
	local new = {
		_max_x = 1,
		_max_y = 1,
	}
	return setmetatable(new, pole_grid_mt)
end

---@param x number
---@param y number
---@param p GridPole
function pole_grid_mt:set_pole(x, y, p)
	if p.connections == nil then p.connections = {} end
	if not self[y] then self[y] = {} end
	self._max_x = max(self._max_x, x)
	self._max_y = max(self._max_y, y)
	self[y][x] = p
end

---@param p GridPole
function pole_grid_mt:add_pole(p)
	self:set_pole(p.ix, p.iy, p)
end

---@param x number
---@param y number
---@return GridPole | nil
function pole_grid_mt:get_pole(x, y)
	if self[y] then return self[y][x] end
end

---@param p1 GridPole
---@param p2 GridPole
---@param struct PoleStruct
---@return boolean
function pole_grid_mt:pole_reaches(p1, p2, struct)
	local x, y = p1.grid_x - p2.grid_x, p1.grid_y - p2.grid_y
	return (x * x + y * y) ^ 0.5 <= (struct.wire)
end

---@param p1 GridPole
---@param p2 GridPole
---@return integer
---@return integer
function pole_grid_mt:get_pole_midpoint(p1, p2)
	local x1, y1 = p1.grid_x, p1.grid_y
	local x2, y2 = p2.grid_x, p2.grid_y
	return floor(x1+(x2-x1)/2), floor(y1+(y2-y1)/2)
end

---@param struct PoleStruct
---@return table<number, table<GridPole, true>>
function pole_grid_mt:find_connectivity(struct)
	local all_poles = {}
	for row_index = 1, self._max_y do
		local row = self[row_index]
		for column = 1, row and self._max_x or 0 do
			local pole = row[column]
			if not pole then goto continue end
			all_poles[#all_poles+1] = pole
			pole.set_id = nil
			local right = row[column+1]
			local bottom = self:get_pole(column, row_index+1)
			if right and self:pole_reaches(pole, right, struct) then
				pole.connections[right], right.connections[pole] = true, true
			end
			if bottom and self:pole_reaches(pole, bottom, struct) then
				pole.connections[bottom], bottom.connections[pole] = true, true
			end
			::continue::
		end
	end

	local sets = {[0]={}}
	for _, start in ipairs(all_poles) do
		if start.has_consumers and not start.set_id then
			local component = #sets+1
			sets[component] = {}
			start.set_id = component
			local queue = {start}
			for _, pole in ipairs(queue) do
				for other in pairs(pole.connections) do
					if other.has_consumers and not other.set_id then
						other.set_id = component
						queue[#queue+1] = other
					end
				end
			end
		end
	end

	local completed_depth = {}
	local function append_in_layout_order(pole, origin, depth)
		if completed_depth[pole] and completed_depth[pole] >= depth then return end
		sets[pole.set_id or 0][pole] = true
		if depth>0 and pole.has_consumers then
			for other in pairs(pole.connections) do
				if other~=origin then append_in_layout_order(other, origin, depth-1) end
			end
		end
		completed_depth[pole] = depth
	end
	for _, pole in ipairs(all_poles) do append_in_layout_order(pole, pole, 5) end
	return sets
end

---List of sets
---set at index 0 are unconnected power poles
---@alias PoleConnectivity table<number, table<GridPole, true>>

---@param connectivity PoleConnectivity
---@return GridPole[]
function pole_grid_mt:ensure_connectivity(connectivity)
	---@type GridPole[]
	local connected = {}
	local unconnecteds_set = connectivity[0]

	-- connect trivial power poles
	for connector_pole in pairs(unconnecteds_set) do
		--Set id is key and value is merge marker
		local different_sets = {} --[[@as table<number, boolean>]]
		for connection in pairs(connector_pole.connections) do
			if connection.set_id ~= nil then
				different_sets[connection.set_id] = true
			end
		end
		if table_size(different_sets) < 2 then goto skip_pole end

		local target_set_id = different_sets[1] and 1 or next(different_sets)
		local target_set = connectivity[target_set_id]

		for source_set_id in pairs(different_sets) do
			if source_set_id == target_set_id then goto skip_merge_set end
			local source_set = connectivity[source_set_id]

			if different_sets[source_set_id] == true then
				for source_pole in pairs(source_set) do
					target_set[source_pole], source_set[source_pole] = true, nil
					source_pole.set_id = target_set_id
					different_sets[source_set_id] = false
				end
			end
			::skip_merge_set::
		end

		connector_pole.built = true
		connector_pole.set_id = target_set_id
		target_set[connector_pole] = true
		unconnecteds_set[connector_pole] = nil
		
		::skip_pole::
	end

	for set_id, pole_set in pairs(connectivity) do
		if set_id == 0 then goto continue_set end

		for pole in pairs(pole_set) do table_insert(connected, pole) end

		::continue_set::
	end

	return connected
end

function pole_grid_mt:get_y_gap()
	if self._max_y < 2 or self._max_x < 1 then return 1/0 end
	local p1, p2 = self[1][1], self[2][1]
	return p2.grid_y - p1.grid_y
end

return pole_grid_mt
