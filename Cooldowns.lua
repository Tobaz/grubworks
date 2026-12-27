local _, ns = ...

-- The Cooldowns tab: crafts that can only be made every so often, on all your
-- characters, when each is ready again and what it would earn.

local LONG = 60 -- seconds; anything shorter is not worth tracking
local WRAP = 2 ^ 32 / 1000 -- the game's clock starts over after this many seconds

local ui = ns.ui
local sorted = { key = "readyAt", ascending = true }
local frame, list, panel, headers

local COLUMNS = {
	{ key = "name", label = NAME, width = 230, min = 165, ascending = true },
	{ key = "who", label = "Crafter", width = 96, field = "Crafter", ascending = true },
	{ key = "readyAt", label = "Ready", width = 96, field = "Last", ascending = true, help = "When it can be crafted again." },
	{ key = "profit", label = "Profit", width = 88, field = "Profit", help = "What one craft would earn." },
	{ key = "cost", label = "Materials", width = 94, field = "Cost", drop = 2, ascending = true, help = "What the materials for one craft cost." },
	{ key = "have", label = "Have Mats", width = 90, field = "CanMake", drop = 1,
		help = "Whether your characters have the materials for one craft between them." },
}

-- Reading them ---------------------------------------------------------------

-- Seconds until a recipe of this character is ready, and whether the game answered.
local function ReadRemaining(recipeID)
	local remaining, answered = 0, false
	local cooldown, _, charges = C_TradeSkillUI.GetRecipeCooldown(recipeID)
	if cooldown and not issecretvalue(cooldown) and (charges or 0) == 0 then
		remaining = cooldown
	end
	local info = C_Spell.GetSpellCooldown(recipeID)
	if info and not issecretvalue(info.startTime) and not issecretvalue(info.duration) then
		answered = true
		if info.startTime > 0 and info.duration > LONG then
			local start = info.startTime
			if start > GetTime() + LONG then
				start = start - WRAP
			end
			remaining = math.max(remaining, start + info.duration - GetTime())
		end
	end
	return remaining > 0 and remaining or 0, answered
end

local justCrafted -- a recipe whose cooldown must have started

local function ReadCooldowns()
	local guid, now = UnitGUID("player"), GetServerTime()
	local saved = ns.db.cooldowns[guid] or {}
	ns.db.cooldowns[guid] = saved
	for id, known in pairs(ns.db.known) do
		if known.cd and known.by[guid] then
			local remaining, answered = ReadRemaining(id)
			if remaining == 0 and id == justCrafted and GetSpellBaseCooldown then
				remaining = (GetSpellBaseCooldown(id) or 0) / 1000
				remaining = remaining > LONG and remaining or 0
			end
			if remaining > 0 then
				saved[id] = now + remaining
			elseif answered and ((saved[id] or 0) <= now or known.skill == ns.GetOpenSkillLine()) then
				-- Only believed over an earlier answer while the profession is open.
				saved[id] = 0
			end
		end
	end
	justCrafted = nil
	ns.WatchCooldowns()
	ns.RefreshOwned()
end

local ReadSoon = ns.Debounce(1, ReadCooldowns)

function ns.OnCooldownCraft(recipeID)
	justCrafted = recipeID
	ReadSoon()
end

ns.On("TRADE_SKILL_SHOW", ReadSoon)

-- Seconds until a character can craft this again, as far as is known.
function ns.GetCooldownWait(recipeID, guid)
	local latest, kind = 0, ns.COOLDOWN_RECIPES[recipeID]
	for id, readyAt in pairs(ns.db.cooldowns[guid or UnitGUID("player")] or {}) do
		if id == recipeID or kind == "transmute" and ns.COOLDOWN_RECIPES[id] == kind then
			latest = math.max(latest, readyAt)
		end
	end
	return math.max(0, latest - GetServerTime())
end

-- The list -------------------------------------------------------------------

-- One entry for each cooldown of each character. Transmutes share theirs:
-- { guid, kind, key, mine, recipes, readyAt = server time, 0 for ready now, nil if never read }
local function GetEntries()
	local entries, byKey, now, me = {}, {}, GetServerTime(), UnitGUID("player")
	for id, known in pairs(ns.db.known) do
		for guid in pairs(known.cd and known.by or {}) do
			local kind = ns.COOLDOWN_RECIPES[id] == "transmute" and "transmute" or id
			local key = guid .. ":" .. kind
			local entry = byKey[key]
			if not entry then
				entry = { guid = guid, kind = kind, key = key, mine = guid == me, recipes = {} }
				byKey[key] = entry
				entries[#entries + 1] = entry
			end
			table.insert(entry.recipes, known)
			local saved = ns.db.cooldowns[guid] and ns.db.cooldowns[guid][id]
			if saved then
				entry.readyAt = math.max(entry.readyAt or 0, saved > now and saved or 0)
			end
		end
	end
	return entries
end

-- The same with the best (or picked) recipe of each, its row and its profit.
function ns.GetCooldowns()
	local entries = GetEntries()
	for _, entry in ipairs(entries) do
		entry.choices = {}
		for _, recipe in ipairs(entry.recipes) do
			local row = ui.FindRow(recipe.id)
			if row then
				table.insert(entry.choices, { id = recipe.id, row = row, profit = ui.BestProfit(row) })
			end
		end
		table.sort(entry.choices, function(a, b)
			local order = ns.Compare(a.profit, b.profit, false)
			if order == nil then
				return a.id < b.id
			end
			return order
		end)
		local pick = entry.choices[1]
		for _, choice in ipairs(entry.choices) do
			if choice.id == ns.db.cooldownPick[entry.key] then
				pick, entry.picked = choice, true
			end
		end
		if pick then
			entry.id, entry.row, entry.profit, entry.cost, entry.name = pick.id, pick.row, pick.profit, pick.row.cost, pick.row.name
			local stock = ns.GetMaterialsOnHand(pick.row.recipe)
			entry.have = stock.craftsAll > 0 and 2 or stock.any and 1 or 0
		end
		entry.who, entry.label = ns.GetCharacterName(entry.guid)
	end
	return entries
end

function ns.CountReadyCooldowns()
	local ready = 0
	for _, entry in ipairs(GetEntries()) do
		ready = ready + (entry.readyAt == 0 and 1 or 0)
	end
	return ready
end

-- "2d 3h", "3h 12m", "12m"
function ns.FormatWait(seconds)
	local minutes = math.max(1, math.ceil(seconds / 60))
	if minutes >= 1440 then
		return ("%dd %dh"):format(math.floor(minutes / 1440), math.floor(minutes % 1440 / 60))
	elseif minutes >= 60 then
		return ("%dh %dm"):format(math.floor(minutes / 60), minutes % 60)
	end
	return minutes .. "m"
end

local function ReadyText(entry)
	if not entry.readyAt then
		return GRAY_FONT_COLOR:WrapTextInColorCode("Unknown")
	elseif entry.readyAt == 0 then
		return GREEN_FONT_COLOR:WrapTextInColorCode("Ready")
	end
	return ns.FormatWait(entry.readyAt - GetServerTime())
end

-- One of everything that is ready and earns something, less what is queued already.
function ns.QueueReadyCooldowns()
	local wanted, order, added = {}, {}, 0
	for _, entry in ipairs(ns.GetCooldowns()) do
		if entry.readyAt == 0 and entry.id and ((entry.profit or 0) > 0 or entry.picked) then
			if not wanted[entry.id] then
				order[#order + 1] = entry.id
			end
			wanted[entry.id] = (wanted[entry.id] or 0) + 1
		end
	end
	for _, id in ipairs(order) do
		local missing = wanted[id] - ns.QueuedCount(id)
		if missing > 0 then
			ns.QueueAdd(id, missing)
			added = added + missing
		end
	end
	return added
end

-- Telling you ----------------------------------------------------------------

local function Describe(entry)
	local recipe = entry.recipes[1]
	local info = ns.GetItem(recipe.out)
	local name = entry.kind == "transmute" and "Transmute" or info and info.name or recipe.name
	return ("%s (%s)"):format(name, select(2, ns.GetCharacterName(entry.guid)))
end

local watch = 0

-- Wakes up once, when the next cooldown is over.
function ns.WatchCooldowns()
	watch = watch + 1
	local mine, now, soonest = watch, GetServerTime(), nil
	for _, entry in ipairs(GetEntries()) do
		if (entry.readyAt or 0) > now and (not soonest or entry.readyAt < soonest.readyAt) then
			soonest = entry
		end
	end
	if soonest then
		C_Timer.After(soonest.readyAt - now + 1, function()
			if mine ~= watch then
				return
			end
			if ns.db.options.cooldownNotice then
				ns.Print(Describe(soonest) .. " is ready again.")
			end
			ns.WatchCooldowns()
			ns.RefreshOwned()
		end)
	end
end

ns.On("PLAYER_LOGIN", function()
	C_Timer.After(5, function()
		ReadCooldowns()
		local ready = {}
		for _, entry in ipairs(GetEntries()) do
			if entry.readyAt == 0 then
				ready[#ready + 1] = Describe(entry)
			end
		end
		if #ready > 0 and ns.db.options.cooldownNotice then
			table.sort(ready)
			if #ready > 6 then
				ready[6] = ("and %d more"):format(#ready - 5)
			end
			ns.Print("Cooldowns ready: " .. table.concat(ready, ", ", 1, math.min(6, #ready)))
		end
	end)
end)

-- The tab --------------------------------------------------------------------

local function ShowMenu(owner, entry)
	MenuUtil.CreateContextMenu(owner, function(_, root)
		root:CreateTitle(entry.row.name)
		root:CreateButton("Add 1 to crafting queue", function()
			ns.QueueAdd(entry.id, 1)
		end)
		if #entry.choices > 1 then
			root:CreateDivider()
			root:CreateTitle("Use this cooldown for")
			local function Choice(label, id)
				root:CreateRadio(label, function()
					return ns.db.cooldownPick[entry.key] == id
				end, function()
					ns.db.cooldownPick[entry.key] = id
					ns.RefreshWindow()
				end)
			end
			Choice("Whatever earns the most", nil)
			for _, choice in ipairs(entry.choices) do
				Choice(("%s  %s"):format(choice.row.name, ui.Money(choice.profit)), choice.id)
			end
		end
	end)
end

local HAVE = {
	[0] = function() return GRAY_FONT_COLOR:WrapTextInColorCode("No") end,
	function() return YELLOW_FONT_COLOR:WrapTextInColorCode("Some") end,
	function() return GREEN_FONT_COLOR:WrapTextInColorCode("Yes") end,
}

local function InitRow(button, entry)
	ui.LayoutBorrowedRow(button, COLUMNS)
	local row = entry.row
	button.Icon:SetTexture(row.icon)
	button.IconBorder:SetVertexColor(ui.QualityColor(row.quality))
	button.Name:SetText(row.name)
	button.Name:SetTextColor(ui.QualityColor(row.quality))
	button.Crafter:SetText(entry.label)
	button.Last:SetText(ReadyText(entry))
	button.Profit:SetText(ui.Money(entry.profit))
	button.Profit:SetTextColor(((entry.profit or 0) > 0 and GREEN_FONT_COLOR or HIGHLIGHT_FONT_COLOR):GetRGB())
	button.Cost:SetText(ui.Money(entry.cost))
	button.CanMake:SetText(HAVE[entry.have or 0]())
	button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	button:SetScript("OnEnter", function(self)
		ui.ShowRowTooltip(self, row)
		GameTooltip:AddLine(" ")
		if not entry.readyAt then
			GameTooltip:AddLine(("The cooldown is read when you log in to %s."):format(entry.label), 1, 0.5, 0.25, true)
		end
		if #entry.choices > 1 then
			GameTooltip:AddLine(("One of %d transmutes that share this cooldown. Right-click to pick another."):format(#entry.choices), 1, 1, 1, true)
		end
		GameTooltip:AddLine("Click to add 1 to your crafting queue.", 0.1, 1, 0.1, true)
		GameTooltip:Show()
	end)
	button:SetScript("OnLeave", GameTooltip_Hide)
	button:SetScript("OnClick", function(self, mouseButton)
		if mouseButton == "RightButton" then
			GameTooltip:Hide()
			ShowMenu(self, entry)
		elseif not (row.link and HandleModifiedItemClick(row.link)) then
			PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
			ns.QueueAdd(entry.id, 1)
		end
	end)
end

function ns.UpdateCooldowns()
	local shown, ready, waiting, soonest = {}, 0, 0, nil
	for _, entry in ipairs(ns.GetCooldowns()) do
		if entry.row then
			shown[#shown + 1] = entry
		end
		if entry.readyAt == 0 then
			ready = ready + 1
			waiting = waiting + math.max(0, entry.profit or 0)
		elseif entry.readyAt and (not soonest or entry.readyAt < soonest.readyAt) then
			soonest = entry
		end
	end
	table.sort(shown, function(a, b)
		local left, right = a[sorted.key], b[sorted.key]
		if type(left) == "string" and type(right) == "string" then
			left, right = left:lower(), right:lower()
		end
		local order = ns.Compare(left, right, sorted.ascending)
		if order == nil then
			order = ns.Compare(a.profit, b.profit, false)
		end
		if order == nil then
			return a.key < b.key
		end
		return order
	end)
	ui.UpdateSortHeaders(headers, COLUMNS, sorted)
	list.Rows:SetDataProvider(CreateDataProvider(shown), ScrollBoxConstants.RetainScrollPosition)
	list.Empty:SetShown(#shown == 0)
	if #shown == 0 then
		list.Empty:SetText(ns.WithPitch("None of your characters knows a craft with a cooldown yet, such as a transmute or Mooncloth. "
			.. "Open the profession once on a character that does."))
	end
	panel.Ready:SetText(ready)
	panel.Waiting:SetText(ui.Money(waiting))
	panel.Next:SetText(soonest and ns.FormatWait(soonest.readyAt - GetServerTime()) or "--")
	panel.NextName:SetText(soonest and Describe(soonest) or "")
	panel.Queue:SetEnabled(ready > 0)
	panel.Notice:SetChecked(ns.db.options.cooldownNotice)
end

function ns.SetCooldownsShown(shown)
	list:SetShown(shown)
	panel:SetShown(shown)
end

function ns.LayoutCooldowns(width)
	ns.FitColumns(COLUMNS, width)
	ui.PlaceSortHeaders(headers, COLUMNS, list)
	list.Empty:SetWidth(width - 60)
end

function ns.RelayoutCooldowns()
	list.Rows:ForEachFrame(function(button)
		ui.LayoutBorrowedRow(button, COLUMNS)
	end)
end

function ns.CreateCooldowns(window)
	frame = window
	list = ui.CreateInset(frame, "auctionhouse-background-index")
	list:SetPoint("TOPLEFT", 4, -79)
	list:SetPoint("BOTTOMRIGHT", frame.Floor, "TOPRIGHT", -ui.DETAIL_WIDTH - 30, 0)
	headers = ui.CreateSortHeaders(list, COLUMNS, sorted)
	list.Rows = ui.CreateList(list, "GrubworksRecipeRowTemplate", InitRow)
	list.Rows:SetPoint("TOPLEFT", 4, -5)
	list.Rows:SetPoint("BOTTOMRIGHT", -4, 4)
	list.Empty = ui.Label(list, "GameFontNormal", "TOP", 0, -60)

	panel = ui.CreateInset(frame, "auctionhouse-background-sell-left")
	panel:SetPoint("TOPRIGHT", -6, -60)
	panel:SetPoint("BOTTOMLEFT", frame.Floor, "TOPRIGHT", -6 - ui.DETAIL_WIDTH, 0)
	local function ValueLine(text, y)
		ui.Label(panel, "GameFontNormalSmall", "TOPLEFT", 14, y):SetText(text)
		return ui.Label(panel, "GameFontHighlightSmall", "TOPRIGHT", -14, y)
	end
	panel.Ready = ValueLine("Ready now", -18)
	panel.Waiting = ValueLine("Profit waiting", -42)
	panel.Next = ValueLine("Next one in", -66)
	panel.NextName = ui.Label(panel, "GameFontDisableSmall", "TOPRIGHT", -14, -88)
	panel.NextName:SetWidth(ui.DETAIL_WIDTH - 28)
	panel.NextName:SetJustifyH("RIGHT")
	panel.NextName:SetWordWrap(false)
	local help = ui.Label(panel, "GameFontHighlightSmall", "TOPLEFT", 14, -126)
	help:SetWidth(ui.DETAIL_WIDTH - 28)
	help:SetJustifyH("LEFT")
	help:SetText("Click a craft to add it to your queue. Each character's cooldowns are read when you log in to it and when it crafts.")

	panel.Notice = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
	panel.Notice:SetSize(26, 26)
	panel.Notice:SetPoint("BOTTOMLEFT", 10, 46)
	panel.Notice:SetScript("OnClick", function(self)
		PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		ns.db.options.cooldownNotice = self:GetChecked() and true or false
	end)
	ui.Label(panel, "GameFontHighlightSmall", "LEFT", panel.Notice, "RIGHT", 4, 0):SetText("Tell me in chat when one is ready")

	panel.Queue = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
	ui.StyleButton(panel.Queue)
	panel.Queue:SetSize(190, 28)
	panel.Queue:SetPoint("BOTTOM", 0, 11)
	panel.Queue:SetText("Queue All Ready")
	panel.Queue:SetScript("OnClick", function()
		PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		if ns.QueueReadyCooldowns() == 0 then
			ns.Print("Nothing to add: what is ready is queued already, or would not earn anything.")
		end
	end)
end
