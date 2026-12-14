local sync = {}
local function signal(name)
	return {type="virtual",name="signal-"..name}
end
local ready,stocked,hand_size,clock,go=signal("R"),signal("F"),signal("S"),signal("C"),signal("G")
local everything=signal("everything")

local function free_slots(index)
	return signal(string.sub("ABCDEFGHIJKL",index,index))
end

local function constant_output(id,value)
	return {signal=id,copy_count_from_input=false,constant=value or 1}
end

-- The station is appended to a variable number of mine and route entities.
-- Keep local IDs, and attach each edge to the endpoint built last.
local function wire(a,port,b,other_port)
	local left,right=a.station_circuit,b.station_circuit
	if left.id<right.id then
		left,right=right,left
		port,other_port=other_port,port
	end
	left.wires[#left.wires+1]={port,right.id,other_port}
end

function sync.add(add,loaders,first_gap,through)
	local first=loaders[1][1]
	local arm=prototypes.entity[first.arm.name]
	local chest=prototypes.entity[first.chest.name]
	local slots=chest.get_inventory_size(defines.inventory.chest,first.chest.quality)
	if not slots or chest.get_max_circuit_wire_distance(first.chest.quality)<5 then return chest.name end
	if arm.get_max_circuit_wire_distance(first.arm.quality)<4 then return arm.name end
	if not prototypes.entity["decider-combinator"] then return "decider-combinator" end
	local next_id=0
	local function configure(piece,behavior)
		next_id=next_id+1
		piece.station_circuit={id=next_id,behavior=behavior,wires={}}
		return piece
	end
	local ports=defines.wire_connector_id
	local red,green=ports.circuit_red,ports.circuit_green
	local input,output=ports.combinator_input_green,ports.combinator_output_green
	local read_red={red=true,green=false}
	local loader_behavior={circuit_enabled=true,circuit_read_hand_contents=true,output_networks=read_red,
		circuit_hand_read_mode=defines.control_behavior.inserter.hand_read_mode.hold,
		circuit_set_stack_size=true,stack_control_input_signal=hand_size,
		circuit_condition={first_signal=go,comparator=">",constant=0}}
	-- Each chest reports free slots under its own signal on a wagon-local bus.
	-- An empty chest reports the full inventory size, a full chest emits zero.
	local previous
	for _,row in ipairs(loaders) do
		for index,pair in ipairs(row) do
			local free=free_slots(index)
			configure(pair.arm,loader_behavior)
			configure(pair.chest,{read_contents=false,read_empty_slots=true,empty_slots_signal=free})
			if through and index<=6 then
				-- When the near chest is ahead, let ore through the tunnel to its mate.
				configure(pair.feeder,{circuit_enabled=true,circuit_condition={
					first_signal=free,comparator="≥",second_signal=free_slots(index+6)}})
				wire(pair.chest,red,pair.feeder,red)
			end
			local neighbour=index==7 and row[1] or row[index-1]
			if neighbour then wire(pair.chest,red,neighbour.chest,red) end
			local other=neighbour and neighbour.arm or previous
			if other then
				wire(pair.arm,green,other,green)
				wire(pair.arm,red,other,red)
			end
		end
		previous=row[6].arm
	end
	local function decider(x,y,conditions,outputs)
		return configure(add("decider-combinator",x,y),{decider_conditions={conditions=conditions,outputs=outputs}})
	end
	for i,row in ipairs(loaders) do
		local x=first_gap+7*(i-1)
		local nonempty=decider(x,-4,{{first_signal=everything,comparator="<",constant=slots}},{constant_output(ready)})
		local reserve=decider(x,row[7] and 4 or -6,{{first_signal=everything,comparator="<",constant=slots-1}},{constant_output(stocked)})
		wire(row[1].chest,red,nonempty,ports.combinator_input_red)
		wire(nonempty,ports.combinator_input_red,reserve,ports.combinator_input_red)
		wire(nonempty,output,reserve,output)
		wire(nonempty,output,row[1].arm,green)
	end
	local tail=first_gap+7*#loaders
	-- Let every hand return to the pickup position after the last drop,
	-- including inserters left holding surplus when the previous train filled.
	local return_ticks=math.ceil(.5/arm.get_inserter_rotation_speed(first.arm.quality))+1
	local timer=decider(tail,-4,{{first_signal=everything,first_signal_networks=read_red,comparator="=",constant=0}},
		{{signal=clock,copy_count_from_input=true},constant_output(clock)})
	local release=decider(tail+1,-4,{
		{first_signal=ready,comparator="=",constant=#loaders},
		{first_signal=clock,comparator="≥",constant=return_ticks,compare_type="and"},
	},{constant_output(go)})
	-- With only one occupied slot the chest may contain a single item. A zero
	-- hand-size signal limits all arms to one, 255 allows their researched limit.
	local size=decider(tail+2,-4,{{first_signal=stocked,comparator="=",constant=#loaders}},{constant_output(hand_size,255)})
	wire(previous,red,timer,ports.combinator_input_red)
	wire(previous,green,timer,input)
	for _,device in ipairs{timer,release,size} do wire(device,input,device,output) end
	wire(timer,input,release,input)
	wire(release,input,size,input)
	size.station_circuit.last=true
end

function sync.blueprint(indices,entity,circuit)
	local id=entity.entity_number
	indices[circuit.id]=id
	entity.control_behavior=circuit.behavior
	entity.wires={}
	for _,edge in ipairs(circuit.wires) do
		entity.wires[#entity.wires+1]={id,edge[1],indices[edge[2]],edge[3]}
	end
end

function sync.place(state,entity,circuit)
	local behavior=circuit.behavior
	if behavior then
		local control=entity.get_or_create_control_behavior()
		if behavior.circuit_enabled then
			control.circuit_condition=behavior.circuit_condition
			control.circuit_enable_disable=true
			if behavior.circuit_read_hand_contents then
				control.circuit_read_hand_contents=true
				control.circuit_hand_read_mode=behavior.circuit_hand_read_mode
				control.output_networks=behavior.output_networks
				control.circuit_set_stack_size=true
				control.circuit_stack_control_signal=behavior.stack_control_input_signal
			end
		elseif behavior.read_empty_slots then
			control.read_contents=false
			control.read_empty_slots=true
			control.empty_slots_signal=behavior.empty_slots_signal
		else
			control.parameters=behavior.decider_conditions
		end
	end
	state._station_circuit=state._station_circuit or {}
	state._station_circuit[circuit.id]=entity
	for _,edge in ipairs(circuit.wires) do
		local other=state._station_circuit[edge[2]]
		if other and other.valid then
			entity.get_wire_connector(edge[1],true).connect_to(other.get_wire_connector(edge[3],true),false)
		end
	end
	if circuit.last then state._station_circuit=nil end
end

return sync
