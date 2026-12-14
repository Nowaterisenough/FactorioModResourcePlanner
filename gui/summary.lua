local summary = {}

function summary.create(footer, ui)
	local root = footer.add{type="flow", direction="vertical", visible=false}
	root.style.horizontally_stretchable = true
	local row = root.add{type="flow", direction="horizontal"}
	row.style.vertical_align = "center"
	row.style.horizontally_stretchable = true
	local headline = row.add{type="label", tooltip={"mpp.summary_hint"}}
	headline.style.horizontally_squashable = true
	headline.style.single_line = false
	local toggle = row.add{type="button", caption={"mpp.summary_details"}, tags={mpp_summary=true}}
	toggle.style.minimal_width = 0
	toggle.style.height = 26
	local details = root.add{type="scroll-pane", direction="vertical", horizontal_scroll_policy="never"}
	details.style.maximal_height = 144
	details.style.horizontally_stretchable = true
	ui.summary = {root=root, headline=headline, toggle=toggle, details=details}
end

function summary.resize(ui, player)
	local reserve = 180
	if ui.summary and ui.summary.root.visible then
		reserve = reserve + 64
		if ui.summary.details.visible then reserve = reserve + 148 end
	end
	local height = math.floor(player.display_resolution.height / player.display_scale)
	ui.settings_body.style.maximal_height = math.max(100, math.min(660, height - reserve))
end

local function value(current, previous, rate)
	local text = rate and string.format("%.1f", current) or tostring(current)
	if previous and math.abs(current - previous) >= (rate and 0.05 or 1) then
		local delta = string.format(rate and "%+.1f" or "%+d", current - previous)
		text = text .. " [color=#a7c9ec](" .. delta .. ")[/color]"
	end
	return text
end

local function headline(draft, result, previous)
	local line = {""}
	local function add(key, text)
		if #line > 1 then line[#line+1] = "   ·   " end
		line[#line+1] = {"mpp.summary_" .. key, text}
	end
	if draft.output_only then
		add("added", value(result.entities, previous.entities))
	else
		add(result.oil and "wells" or "drills", value(result.drills, previous.drills))
		if result.beacons > 0 then add("beacons", value(result.beacons, previous.beacons)) end
	end
	if result.inputs then
		local count = result.inputs == result.outputs and result.inputs or result.inputs .. " → " .. result.outputs
		add("belts", count)
		if result.delivered then
			add("rate", value(result.delivered, previous.delivered, true))
			if result.loss >= 0.05 then
				line[#line+1] = {"", "  [color=#ffb053]", {"mpp.summary_loss", string.format("%.1f", result.loss)}, "[/color]"}
			end
		end
	elseif result.chests > 0 then
		add("chests", result.chests)
	end
	if result.stations > 0 then add("stations", result.stations) end
	return line
end

local function show_details(pane, result, previous)
	pane.clear()
	if result.production then
		pane.add{type="label", caption={"mpp.summary_capacity", value(result.production, previous.production, true),
			string.format("%.1f", result.delivered), string.format("%.1f", result.loss)}}
	end
	if result.coverage then
		pane.add{type="label", caption={"mpp.summary_coverage", string.format("%.1f", result.coverage), result.missed}}
	end
	pane.add{type="label", caption={"mpp.summary_counts", value(result.entities, previous.entities), value(result.tiles, previous.tiles)}}
	local keys = {}
	for key in pairs(result.materials) do keys[#keys+1] = key end
	table.sort(keys, function(a, b)
		local x, y = result.materials[a].count, result.materials[b].count
		if x == y then return a < b end
		return x > y
	end)
	local grid = pane.add{type="table", column_count=3}
	for _, key in ipairs(keys) do
		local item = result.materials[key]
		local proto = (item.tile and prototypes.tile or prototypes.entity)[item.name]
		local old = previous.materials and previous.materials[key]
		local sprite = (item.tile and "tile/" or "entity/") .. item.name
		local quality = item.quality ~= "normal" and "[quality=" .. item.quality .. "] " or ""
		grid.add{type="sprite", sprite=sprite}.style.size = 22
		grid.add{type="label", caption={"", quality, proto.localised_name}}.style.maximal_width = 238
		grid.add{type="label", caption=value(item.count, old and old.count)}
	end
end

function summary.update(data)
	local ui, draft = data.gui.summary, data.preview
	if not ui or not ui.root.valid then return end
	local result = draft and draft.ready and not draft.applying and draft.summary
	ui.root.visible = result and true or false
	ui.details.visible = data.gui.summary_expanded == true and not data.gui.collapsed
	summary.resize(data.gui, game.get_player(ui.root.player_index))
	if not result then return end
	local previous = draft.previous_summary or {}
	ui.headline.style.width = data.gui.collapsed and 420 or 350
	ui.headline.caption = headline(draft, result, previous)
	ui.toggle.visible = not data.gui.collapsed
	ui.toggle.toggled = ui.details.visible
	if ui.details.visible then show_details(ui.details, result, previous) end
end

return summary
