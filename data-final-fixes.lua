require("prototypes.preview")

-- Lightning properties are data-stage only. Runtime placement also checks the
-- rod's build conditions, including conditions added by other mods.
local rod = (data.raw["lightning-attractor"] or {})["lightning-rod"]
if rod then
	local planets = {}
	for name,planet in pairs(data.raw.planet or {}) do
		if planet.lightning_properties then planets[name]=true end
	end
	data:extend{{type="mod-data",name="mpp-lightning-protection",data={planets=planets,reach=rod.range_elongation}}}
end
