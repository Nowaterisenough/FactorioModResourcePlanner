local obstacles=require("mpp.obstacles")
local bounds={}

function bounds.include(groups,spec,column,row)
	local name,direction=spec.inner_name,spec.direction or defines.direction.north
	local rotations=groups[name]
	if not rotations then rotations={};groups[name]=rotations end
	local extent=rotations[direction]
	if not extent then
		rotations[direction]={column,row,column,row}
		return
	end
	if column<extent[1] then extent[1]=column elseif column>extent[3] then extent[3]=column end
	if row<extent[2] then extent[2]=row elseif row>extent[4] then extent[4]=row end
end

function bounds.area(groups)
	local left,top,right,bottom=math.huge,math.huge,-math.huge,-math.huge
	for name,rotations in pairs(groups) do
		for direction,extent in pairs(rotations) do
			local x1,y1,x2,y2=obstacles.entity_bounds(name,extent[1],extent[2],direction)
			if extent[3]~=extent[1] or extent[4]~=extent[2] then
				local _,_,last_x,last_y=obstacles.entity_bounds(name,extent[3],extent[4],direction)
				x2,y2=last_x,last_y
			end
			left,top=math.min(left,x1),math.min(top,y1)
			right,bottom=math.max(right,x2),math.max(bottom,y2)
		end
	end
	if left~=math.huge then return {{left,top},{right,bottom}} end
end

return bounds
