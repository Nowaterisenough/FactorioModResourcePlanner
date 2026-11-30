-- Add fluid outputs as terminals of the pumpjack routing tree. Rail anchors use
-- the native two-tile grid. Local +X runs from the stop towards the rear engine.
local output={}
output.station_entities={rail="straight-rail", stop="train-stop", tank="storage-tank", loader="pump",
	signal="rail-signal", chain="rail-chain-signal", service_pole="medium-electric-pole"}

local function rotate(x,y,turns)
	for _=1,turns do x,y=-y,x end
	return x,y
end

function output.geometry(state,bounds,target)
	target=target or state.belt_target
	if not state.oil_output_station_choice then
		if target then return {},target.position end
		return {}
	end
	local pos=target and target.position or {x=bounds.max_x+6,y=bounds.min_y}
	local ax,ay=math.floor(pos.x/2)*2+1,math.floor(pos.y/2)*2+1
	local turns=target and math.floor(target.direction/4)%4 or 0
	local function world(x,y)
		local dx,dy=rotate(target and target.mirror and -x or x,y,turns)
		return {x=ax+dx,y=ay+dy}
	end
	local pieces={}
	local function add(kind,x,y,dir)
		dir=dir or 0
		if target and target.mirror then
			dir=-dir
			-- Stops and signals belong on the driving side of the track. Tank
			-- connections swap diagonals when reflected across the track axis.
			if kind=='stop' or kind=='signal' or kind=='chain' then y=-y end
			if kind=='tank' then dir=dir+4 end
		end
		pieces[#pieces+1]={kind=kind,position=world(x,y),direction=(dir+4*turns)%16}
	end
	local heads=state.output_locomotive_count_choice or 2
	local wagons=state.output_wagon_count_choice or 4
	local rear=state.output_rear_count_choice or 0
	local last=math.ceil((7*(heads+wagons+rear)+2)/2)*2
	for x=-4,last,2 do add('rail',x,0,4) end
	add('stop',0,-2,12)
	add('signal',-1.5,-1.5,4);add('chain',last-2.5,-1.5,4)
	-- Measured at the west-facing crude-oil loading stop on Nauvis (-457, -765)
	-- in 千倍科技. Positions here are relative to the track, two tiles south of the stop.
	local first=3+7*heads
	for i=0,wagons-1 do
		local center=first+7*i
		for _,offset in ipairs{-2.5,-.5,1.5} do add('loader',center+offset,-2,8) end
		add('service_pole',center-3.5,-2.5)
	end
	add('service_pole',first+7*wagons-3.5,-2.5)
	for x=first-3,first+7*(wagons-1)+1 do add('pipe',x+.5,-3.5) end

	-- Fit whole 3x3 tanks within the end pole tiles; alternate their diagonal ports.
	local front_pole=first-3.5
	local span=7*wagons+1
	local tanks=math.floor(span/3)
	local left=front_pole+1+math.floor((span-3*tanks)/2)
	for column=0,tanks-1 do
		add('tank',left+3*column,-5.5,column%2==0 and 4 or 0)
	end
	return pieces,world(front_pole,-3.5),{world(front_pole,-2.5),world(front_pole+7*wagons,-2.5)}
end

function output.cursor_entities(choices,direction,mirror)
	local pieces=output.geometry(choices,nil,{position={x=1,y=1},direction=direction,mirror=mirror})
	local entities={}
	for i,piece in ipairs(pieces) do
		local pipe=piece.kind=='pipe'
		entities[i]={entity_number=i, name=pipe and choices.pipe_choice or output.station_entities[piece.kind],
			quality=pipe and choices.pipe_quality_choice or nil,position=piece.position,
			direction=piece.direction,tags={mpp_station_cursor=true}}
	end
	return entities
end

return output
