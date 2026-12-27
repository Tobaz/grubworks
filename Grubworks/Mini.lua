local _, ns = ...

-- The small window, to leave open while you run around. One view has the crafting
-- queue; the other has the materials it needs and where to get them.

local WIDTH = 330
local ROW_HEIGHT = 24
local MAX_ROWS = 14
local TOP, BOTTOM = 28, 74 -- room for the title, and for the button
local VIEW_QUEUE, VIEW_MATERIALS = 1, 2
local MOVING_SECONDS = 5 -- how often the nearest vendors are worked out again

local ui = ns.ui
local mini, ticker

-- Rows -----------------------------------------------------------------------

local function LayoutRow(button)
	button.Name:SetFontObject(ui.FONTS.GameFontHighlightSmall)
	button.Value:SetFontObject(ui.FONTS.GameFontHighlightSmall)
	button.Value:ClearAllPoints()
	button.Value:SetPoint("RIGHT", -6, 0)
	button.Icon:SetSize(18, 18)
	button.IconBorder:SetSize(20, 20)
	button.laidOut = true
end

-- A queued item or a component. data: { id = recipeID, row, count, step = bool, nothingToBuy }
local function InitCraftRow(button, data)
	local row = data.row
	button.Icon:Show()
	button.IconBorder:Show()
	button.Icon:ClearAllPoints()
	button.Icon:SetPoint("LEFT", 14, 0)
	button.Icon:SetTexture(row.icon)
	button.IconBorder:SetVertexColor(ui.QualityColor(row.quality))
	button.Value:SetText(ui.QueueStatus(data.id, data.count, data.nothingToBuy, true, data.guid))
	button.Name:ClearAllPoints()
	button.Name:SetPoint("LEFT", 38, 0)
	button.Name:SetPoint("RIGHT", button.Value, "LEFT", -6, 0)
	button.Name:SetText(("%dx %s"):format(data.count, row.name or "..."))
	button.Name:SetTextColor(ui.QualityColor(row.quality))
	button:SetScript("OnEnter", function(self)
		ui.ShowRowTooltip(self, row)
		GameTooltip:AddLine(" ")
		if data.step then
			ui.AddCraftHint(data.id, ns.GetStepCraft(data.id, data.count), true)
		else
			ui.AddCraftHint(data.id, ns.GetEntryCraft(data.id))
		end
		GameTooltip:Show()
	end)
	button:SetScript("OnLeave", GameTooltip_Hide)
	button:SetScript("OnClick", function()
		if row.link and HandleModifiedItemClick(row.link) then
			return
		end
		PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		if data.step then
			ns.CraftStep(data.id, data.count)
		else
			ns.CraftEntry(data.id)
		end
	end)
end

local function InitRow(button, data)
	if not button.laidOut then
		LayoutRow(button)
	end
	if data.row then
		InitCraftRow(button, data)
		return
	end
	local info = data.line and ns.GetItem(data.line.id)
	button.Icon:SetShown(data.line ~= nil)
	button.IconBorder:SetShown(data.line ~= nil)
	button.Icon:ClearAllPoints()
	button.Icon:SetPoint("LEFT", 14, 0)
	button.Name:ClearAllPoints()
	button.Name:SetPoint("LEFT", data.line and 38 or data.vendor and 14 or 6, 0)
	button.Name:SetPoint("RIGHT", button.Value, "LEFT", -6, 0)
	button.Value:SetText(data.line and (ui.CountText(data.line)) or data.value or "")
	if data.line then
		button.Icon:SetTexture(info and info.icon or QUESTION_MARK_ICON)
		button.IconBorder:SetVertexColor(ui.QualityColor(info and info.quality))
		button.Name:SetText(info and info.name or "...")
		button.Name:SetTextColor(ui.QualityColor(info and info.quality))
	else
		button.Name:SetText(data.text)
		button.Name:SetTextColor((data.vendor and HIGHLIGHT_FONT_COLOR or NORMAL_FONT_COLOR):GetRGB())
	end

	button:SetScript("OnEnter", function(self)
		if data.line then
			ui.ShowMaterialTooltip(self, data.line)
		elseif data.vendor then
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText(ns.DescribeVendor(data.vendor))
			GameTooltip:AddLine("Click to mark on your map.", 0.1, 1, 0.1)
			GameTooltip:Show()
		end
	end)
	button:SetScript("OnLeave", GameTooltip_Hide)
	button:SetScript("OnClick", function()
		if info and info.link and HandleModifiedItemClick(info.link) then
			return
		end
		if data.lines then
			PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
			ns.MarkVendors(data.lines)
		end
	end)
end

-- Contents -------------------------------------------------------------------

-- Components first, because they have to be crafted first, and then the queue.
-- With work for several characters, the same for one character after the other.
local function BuildQueueRows(plan)
	local rows, nothingToBuy = {}, true
	for _, line in ipairs(plan.buy) do
		nothingToBuy = nothingToBuy and line.count == 0
	end
	local function Add(id, count, step, guid)
		local row = ui.FindRow(id)
		if row then
			rows[#rows + 1] = { id = id, row = row, count = count, step = step, nothingToBuy = nothingToBuy, guid = guid }
		end
	end
	local groups = ns.GetQueueGroups(plan.steps)
	if #groups > 1 or groups[1] and not groups[1].mine then
		for _, group in ipairs(groups) do
			rows[#rows + 1] = { text = group.name, value = not group.mine and "Log in to craft" or nil }
			for _, step in ipairs(group.steps) do
				Add(step.recipe.id, step.crafts, true, group.guid)
			end
			for _, entry in ipairs(group.entries) do
				Add(entry.id, entry.count, nil, group.guid)
			end
		end
		return rows
	end
	if #plan.steps > 0 then
		rows[#rows + 1] = { text = "Components" }
		for _, step in ipairs(plan.steps) do
			Add(step.recipe.id, step.crafts, true)
		end
		rows[#rows + 1] = { text = "Queue" }
	end
	for _, entry in ipairs(ns.GetQueue()) do
		Add(entry.id, entry.count)
	end
	return rows
end

-- Sorts a plan into the places to go: first what still has to be bought, then
-- what you own but do not carry, since the game only crafts from your bags.
local function BuildMaterialRows(plan)
	local rows, vendor, auction, collect, ready = {}, {}, {}, {}, {}
	for _, line in ipairs(plan.buy) do
		local list = ready
		if line.count > 0 then
			list = line.how == "vendor" and vendor or auction
		elseif select(2, ui.CountText(line)) then
			list = collect
		end
		list[#list + 1] = line
	end
	local function Section(heading, lines, value)
		if #lines > 0 then
			rows[#rows + 1] = { text = heading, value = value }
			for _, line in ipairs(lines) do
				rows[#rows + 1] = { line = line }
			end
		end
	end

	if HasNewMail() then
		rows[#rows + 1] = { text = "Mailbox", value = "New mail" }
	end
	local total, partial = 0, false
	for _, line in ipairs(auction) do
		total, partial = total + (line.cost or 0), partial or not line.cost or line.short
	end
	Section("Auction House", auction, ui.Money(total) .. (partial and "+" or ""))
	local stops, unknown = ns.GetVendorStops(vendor)
	if #vendor > 0 then
		rows[#rows + 1] = { text = "Vendors" }
	end
	for _, stop in ipairs(stops) do
		local distance = stop.vendor.distance
		local map = C_Map.GetMapInfo(stop.vendor.map)
		rows[#rows + 1] = { text = stop.vendor.name, vendor = stop.vendor, lines = stop.lines,
			value = distance < math.huge and ("%d yd"):format(distance) or map and map.name or "" }
		for _, line in ipairs(stop.lines) do
			rows[#rows + 1] = { line = line, lines = stop.lines }
		end
	end
	Section("Vendor unknown", unknown)
	Section("* Bank, mail or other characters", collect)
	Section("In your bags", ready)
	return rows, #stops > 0, #auction > 0, total, partial
end

local function Place()
	mini:ClearAllPoints()
	local saved = ns.db.miniPosition
	if saved then
		mini:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", saved[1], saved[2])
	else
		mini:SetPoint("RIGHT", UIParent, "RIGHT", -260, 60)
	end
end

function ns.RefreshMini()
	if not mini or not mini:IsShown() then
		return
	end
	local plan, left = ns.GetQueuePlan(), 0
	for _, entry in ipairs(ns.GetQueue()) do
		if ns.GetRecipe(entry.id) then
			left = left + entry.count
		end
	end
	local view, rows, moving = ns.charDB.miniView or VIEW_QUEUE, nil, false
	local label, note, enabled
	if view == VIEW_QUEUE then
		rows = BuildQueueRows(plan)
		label, note, enabled = ui.DescribeNext(plan)
	else
		local total, partial
		rows, moving, enabled, total, partial = BuildMaterialRows(plan)
		label = ui.ShopLabel()
		note = enabled and "To buy at the auction house: " .. ui.Money(total) .. (partial and "+" or "") or ""
	end
	if left == 0 then
		rows = { { text = "Your crafting queue is empty." }, { text = GRAY_FONT_COLOR:WrapTextInColorCode(ns.GetEmptyPitch()) } }
	end
	PanelTemplates_SetTab(mini, view)
	mini.TitleContainer.TitleText:SetText(left > 0 and ("Grubworks: %d to craft"):format(left) or "Grubworks")
	mini.Rows:SetDataProvider(CreateDataProvider(rows), ScrollBoxConstants.RetainScrollPosition)
	mini:SetHeight(TOP + BOTTOM + math.min(#rows, MAX_ROWS) * ROW_HEIGHT)
	mini.Button:SetText(label)
	mini.Button:SetEnabled(enabled)
	mini.Note:SetText(note)

	-- Distances only change while you move, and only matter with a vendor to visit.
	if moving and not ticker then
		ticker = C_Timer.NewTicker(MOVING_SECONDS, function()
			if not GameTooltip:IsShown() then -- do not pull a row away under the mouse
				ns.RefreshMini()
			end
		end)
	elseif not moving and ticker then
		ticker:Cancel()
		ticker = nil
	end
end

-- Window ---------------------------------------------------------------------

local function Create()
	mini = CreateFrame("Frame", "GrubworksMiniFrame", UIParent, "DefaultPanelFlatTemplate")
	mini:Hide()
	mini:SetSize(WIDTH, 200)
	mini:SetToplevel(true)
	mini:SetClampedToScreen(true)
	mini:EnableMouse(true)
	mini:SetMovable(true)
	mini:RegisterForDrag("LeftButton")
	mini:SetScript("OnDragStart", mini.StartMoving)
	mini:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		-- By the top left corner, so the window grows and shrinks downwards.
		ns.db.miniPosition = { self:GetLeft(), self:GetTop() }
		Place()
	end)

	local close = CreateFrame("Button", nil, mini, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", 1, 0)
	close:SetFrameLevel(510)
	close:SetScript("OnClick", function()
		ns.HideMini()
	end)
	local expand = CreateFrame("Button", nil, mini)
	expand:SetSize(24, 24)
	expand:SetFrameLevel(510)
	expand:SetPoint("RIGHT", close, "LEFT", 0, 0)
	expand:SetNormalAtlas("RedButton-Expand")
	expand:SetPushedAtlas("RedButton-Expand-Pressed")
	expand:SetHighlightAtlas("RedButton-Highlight", "ADD")
	expand:SetScript("OnClick", function()
		PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		ns.switching = true -- same goblin, no need to greet again
		ns.OpenQueue()
		ns.switching = false
	end)

	mini.Rows = ui.CreateList(mini, "GrubworksMiniRowTemplate", InitRow, true)
	mini.Rows:SetPoint("TOPLEFT", 10, -TOP)
	mini.Rows:SetPoint("BOTTOMRIGHT", -20, BOTTOM - 4)

	mini.Note = ui.Label(mini, "GameFontHighlightSmall", "BOTTOM", 2, 46)
	mini.Note:SetWidth(WIDTH - 24)
	mini.Note:SetWordWrap(false)
	mini.Button = CreateFrame("Button", nil, mini, "UIPanelButtonTemplate")
	ui.StyleButton(mini.Button)
	mini.Button:SetSize(WIDTH - 24, 30)
	mini.Button:SetPoint("BOTTOM", 2, 10)
	mini.Button:SetScript("OnClick", function()
		PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		if (ns.charDB.miniView or VIEW_QUEUE) == VIEW_QUEUE then
			ns.CraftNext()
		else
			ns.ShopForPlan(ns.GetQueuePlan(), "Crafting Queue")
		end
	end)

	for index, name in ipairs({ "Queue", "Materials" }) do
		local tab = CreateFrame("Button", nil, mini, "PanelTabButtonTemplate", index)
		tab:SetText(name)
		tab:SetScript("OnClick", function()
			PlaySound(SOUNDKIT.IG_CHARACTER_INFO_TAB)
			ns.charDB.miniView = index
			ns.RefreshMini()
		end)
		if index == 1 then
			tab:SetPoint("TOPLEFT", mini, "BOTTOMLEFT", 12, 2)
		end
	end
	PanelTemplates_SetNumTabs(mini, 2)
end

-- fromWindow: shrinking the full window, rather than opening this one.
function ns.ShowMini(fromWindow)
	if not mini then
		Create()
	end
	Place()
	ns.switching = fromWindow
	ns.HideWindow()
	ns.switching = false
	ns.charDB.mini = true
	mini:Show()
	ns.RefreshMini()
end

function ns.HideMini()
	ns.charDB.mini = nil
	if mini then
		mini:Hide()
	end
	if ticker then
		ticker:Cancel()
		ticker = nil
	end
end

function ns.ToggleMini()
	if mini and mini:IsShown() then
		ns.HideMini()
	else
		ns.ShowMini()
	end
end

ns.On("PLAYER_LOGIN", function()
	if ns.charDB.mini then
		ns.ShowMini()
	end
end)
ns.On("UPDATE_PENDING_MAIL", function()
	ns.RefreshMini()
end)
ns.On("ZONE_CHANGED_NEW_AREA", function()
	ns.RefreshMini()
end)
