local _, ns = ...

-- The Materials tab: what crafting materials cost now compared with usual, to
-- spot the cheap ones.

local MEDIAN_DAYS, AVERAGE_DAYS = 14, 21
local FEW_DAYS = 3 -- a median of fewer days than this is marked with ~
local SPEED_DAYS = 30
local OLD_DAYS = 1 -- not seen for longer than this: likely sold out, or the scan is old
local MAX_USES = 12 -- recipes listed on a tooltip
local PERCENT_CHOICES = { 5, 10, 15, 20, 25, 30, 40, 50 }
local PROFESSIONS = { 171, 164, 333, 202, 165, 197, 185, 129, 186 }

local ui = ns.ui
local state = ui.state
local sorted = { key = "change", ascending = true }
local frame, list, panel, headers

-- These rows reuse the recipe row, so each column borrows one of its fields.
local COLUMNS = {
	{ key = "name", label = NAME, width = 230, min = 165, ascending = true },
	{ key = "price", label = "Price", width = 90, field = "Cost", ascending = true, help = "The lowest price on the auction house." },
	{ key = "median", label = "Value", width = 90, field = "Sells", drop = 7,
		help = "What it usually costs: the 14-day median of its lowest price each day." },
	{ key = "change", label = "vs Value", width = 82, field = "Margin", ascending = true,
		help = "How far the price is below or above its value (the 14-day median). A ~ means there are fewer than three days of scans to go on." },
	{ key = "listed", label = "Listed", width = 64, field = "Last", drop = 6, help = "How many were on the auction house at the last scan." },
	{ key = "onHand", label = "On Hand", width = 76, field = "OnHand", drop = 5, help = "In the bags and banks of all your characters." },
	{ key = "useCount", label = "Used In", width = 66, field = "Sold", drop = 2, help = "How many of the recipes you know use it." },
	{ key = "paid", label = "Paid", width = 88, field = "Price", drop = 4, ascending = true,
		help = "What each of the ones you have cost you on average." },
	{ key = "best", label = "Best Profit", width = 98, field = "Profit", drop = 1,
		help = "Profit per craft of the most profitable recipe you know that uses it." },
	{ key = "speedRank", label = "Sell Speed", width = 88, field = "Make", drop = 3,
		help = "How quickly it sells. From your own sales when there are enough, otherwise a guess (~) from how the listings change." },
}

-- Data -----------------------------------------------------------------------

local priced, uses = {}, nil -- both cleared when prices or recipes change

function ns.ClearMaterials()
	wipe(priced)
	uses = nil
end

-- itemID -> the recipes you know that use it, most profitable first.
local function GetUses(itemID)
	if not uses then
		uses = {}
		for _, row in ipairs(ns.GetCraftRows()) do
			for _, reagent in ipairs(row.recipe.learned and row.recipe.reagents or {}) do
				uses[reagent[1]] = uses[reagent[1]] or {}
				table.insert(uses[reagent[1]], row)
			end
		end
		for _, rows in pairs(uses) do
			table.sort(rows, function(a, b)
				local order = ns.Compare(ui.BestProfit(a), ui.BestProfit(b), false)
				if order == nil then
					return a.recipe.id < b.recipe.id
				end
				return order
			end)
		end
	end
	return uses[itemID] or {}
end

local function GetPrices(itemID)
	if not priced[itemID] then
		local price = ns.AuctionPrice(itemID)
		local median, _, days = ns.GetRecentPrices(itemID, MEDIAN_DAYS)
		local rows, checked = GetUses(itemID), ns.GetDepthAge(itemID)
		local age = price and Auctionator.API.v1.GetAuctionAgeByItemID(ns.CALLER, itemID) or nil
		if age and checked and checked < 86400 then
			age = 0 -- looked up on its own since the last scan
		end
		local info = ns.GetItem(itemID)
		local speed = info and ns.Pricing.OwnSpeed(ns.db.sales[info.name], GetServerTime(), SPEED_DAYS)
			or ns.Pricing.MarketSpeed(ns.GetPriceHistory(itemID))
		priced[itemID] = {
			speed = speed, speedRank = speed and speed.rank,
			price = price, median = median, days = days or 0, listed = ns.GetListedCount(itemID),
			change = price and median and price / median - 1 or nil,
			age = age, vendor = ns.VendorPrice(itemID), useCount = #rows, best = rows[1] and ui.BestProfit(rows[1]),
		}
	end
	return priced[itemID]
end

-- Cheap enough to stand out, not old news, and not cheaper at a vendor anyway.
function ns.IsDeal(material, percent)
	return material.change ~= nil and material.change <= -percent / 100 + 1e-9
		and (material.age or 0) <= OLD_DAYS
		and not (material.vendor and material.vendor <= material.price)
end

-- Professions ----------------------------------------------------------------

-- state.usedBy: nil for your own professions, "any", or a set of skill lines.
local PRIMARY = { [164] = true, [165] = true, [171] = true, [186] = true, [197] = true, [202] = true, [333] = true }

-- The set to show, or nil for every profession. Without a primary crafting
-- profession of your own there is nothing to narrow it down to.
local function WantedProfessions()
	if state.usedBy == "any" then
		return nil
	elseif state.usedBy then
		return state.usedBy
	end
	local mine, primary = {}, false
	for _, profession in ipairs(ns.GetShownProfessions()) do
		mine[profession.skillLine] = true
		primary = primary or PRIMARY[profession.skillLine]
	end
	return primary and mine or nil
end

-- skillLine: nil for the All Professions tab.
function ns.IsMaterialProfession(skillLine)
	if not skillLine then
		return state.usedBy == nil
	end
	return type(state.usedBy) == "table" and state.usedBy[skillLine] == true
end

-- add: keep what was picked before, and picking it again takes it off.
function ns.PickMaterialProfession(skillLine, add)
	local picked = {}
	if add and type(state.usedBy) == "table" then
		picked = CopyTable(state.usedBy)
	end
	if skillLine then
		picked[skillLine] = not picked[skillLine] or nil
	end
	state.usedBy = next(picked) and picked or nil
	ns.RefreshWindow()
end

local function CollectIDs()
	local ids, wanted = {}, WantedProfessions()
	local onlyKnown = ns.db.options.dealsKnown
	if not onlyKnown then
		for skillLine in pairs(wanted or { [0] = true }) do
			for itemID in pairs(ns.GetBundledReagents(skillLine ~= 0 and skillLine or nil)) do
				ids[itemID] = true
			end
		end
	end
	for _, row in ipairs(ns.GetCraftRows()) do
		if (not wanted or wanted[row.profession.skillLine]) and (row.recipe.learned or not onlyKnown) then
			for _, reagent in ipairs(row.recipe.reagents) do
				ids[reagent[1]] = true
			end
		end
	end
	return ids
end

local function BuildMaterial(itemID)
	local info, prices = ns.GetItem(itemID), GetPrices(itemID)
	local _, onHand = ns.GetHolders(itemID)
	return setmetatable({ id = itemID, info = info, name = info and info.name or "...", onHand = onHand, paid = ns.GetPaid(itemID),
		deal = ns.IsDeal(prices, ns.db.options.dealPercent) }, { __index = prices })
end

local function PassesFilters(material)
	local options, info = ns.db.options, material.info
	if info and (info.bind == Enum.ItemBind.OnAcquire or info.bind == Enum.ItemBind.Quest) then
		return false -- never on the auction house
	end
	if options.dealsFavorites and not ns.db.favoriteMaterials[material.id] then
		return false
	end
	return (material.deal or not options.dealsOnly) and not (options.dealsNoVendor and material.vendor)
		and (state.search == "" or material.name:lower():find(state.search, 1, true) ~= nil)
end

local function CompareMaterials(a, b)
	local favoriteA, favoriteB = ns.db.favoriteMaterials[a.id] or false, ns.db.favoriteMaterials[b.id] or false
	if favoriteA ~= favoriteB then
		return favoriteA
	end
	local order = ns.Compare(a[sorted.key], b[sorted.key], sorted.ascending)
	if order == nil then
		order = ns.Compare(a.name, b.name, true)
	end
	if order == nil then
		return a.id < b.id
	end
	return order
end

-- Text -----------------------------------------------------------------------

local function Gray(text)
	return GRAY_FONT_COLOR:WrapTextInColorCode(text)
end

-- Green when cheap, gray around the usual price, red when dear. Full color at
-- twice the percentage that makes something a deal.
local function ChangeColor(change)
	local strength = math.min(1, math.abs(change) / (ns.db.options.dealPercent / 50))
	local function Blend(target)
		return 0.6 + (target - 0.6) * strength
	end
	if change < 0 then
		return CreateColor(Blend(0.1), Blend(1), Blend(0.1))
	end
	return CreateColor(Blend(1), Blend(0.2), Blend(0.2))
end

local function ChangeText(material)
	if not material.change then
		return Gray("--")
	end
	local percent = math.floor(math.abs(material.change) * 100 + 0.5)
	local text = (percent == 0 and "" or material.change < 0 and "-" or "+") .. percent .. "%"
	return ChangeColor(material.change):WrapTextInColorCode((material.days < FEW_DAYS and "~" or "") .. text)
end

local function ProfitText(row, money)
	local profit = ui.BestProfit(row)
	if not profit then
		return Gray("no price")
	end
	return (profit > 0 and GREEN_FONT_COLOR or RED_FONT_COLOR):WrapTextInColorCode(money(profit))
end

local function DaysText(days)
	return Gray(("(%d %s seen)"):format(days, days == 1 and "day" or "days"))
end

local function ShowTooltip(owner, material)
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	ns.ownTooltip = true
	GameTooltip:SetItemByID(material.id)
	ns.ownTooltip = false
	GameTooltip:AddLine(" ")
	ui.AddMoneyLine("Lowest price", material.price)
	if material.median then
		ui.AddMoneyLine("Value: 14-day median " .. DaysText(material.days), material.median)
		local _, average, days = ns.GetRecentPrices(material.id, AVERAGE_DAYS)
		ui.AddMoneyLine("21-day average " .. DaysText(days), average)
		GameTooltip:AddDoubleLine("Price compared with its value", ChangeText(material), 1, 0.82, 0, 1, 1, 1)
	end
	if material.vendor then
		ui.AddMoneyLine("Vendor price", material.vendor)
	end
	if material.paid then
		ui.AddMoneyLine("You paid (each)", material.paid)
		if material.price then
			ui.AddMoneyLine("Profit from reselling one", material.price * ns.Pricing.AUCTION_KEEP - material.paid)
		end
	end
	if material.age and material.age > OLD_DAYS then
		GameTooltip:AddLine(("Last seen on the auction house %d days ago."):format(material.age), 1, 0.5, 0.25, true)
	end
	ui.AddHolderLines(material.id, true)
	ui.AddSpeedLines(material)

	local rows = GetUses(material.id)
	GameTooltip:AddLine(" ")
	if #rows == 0 then
		GameTooltip:AddLine("None of the recipes you know use this.", 0.6, 0.6, 0.6)
	else
		GameTooltip:AddDoubleLine("Used in", "Profit per craft", 1, 0.82, 0, 1, 0.82, 0)
	end
	for index = 1, math.min(#rows, MAX_USES) do
		GameTooltip:AddDoubleLine("  " .. (rows[index].name or "..."), ProfitText(rows[index], ns.TooltipMoney), 1, 1, 1, 1, 1, 1)
	end
	if #rows > MAX_USES then
		GameTooltip:AddLine(("  and %d more. Open the row with the plus to see them all."):format(#rows - MAX_USES), 0.6, 0.6, 0.6)
	end
	GameTooltip:AddLine(ns.IsAuctionHouseOpen() and "Click to search for it at the auction house." or "Click for details.", 0.1, 1, 0.1)
	GameTooltip:Show()
end

local function ToggleFavorite(itemID)
	ns.db.favoriteMaterials[itemID] = not ns.db.favoriteMaterials[itemID] or nil
	ns.RefreshWindow()
end

StaticPopupDialogs.GRUBWORKS_CLEAR_TRADES = {
	text = "Delete the purchase and sale history of %s? This cannot be undone.",
	button1 = YES,
	button2 = NO,
	OnAccept = function(_, name)
		ns.ClearTrades(name)
	end,
	timeout = 0,
	whileDead = 1,
	hideOnEscape = 1,
}

-- Panel ----------------------------------------------------------------------

local selected -- itemID

local function InitTradeRow(button, day)
	button.Icon:Hide()
	button.IconBorder:Hide()
	button.Name:SetFontObject(ui.FONTS.GameFontHighlightSmall)
	button.Name:ClearAllPoints()
	button.Name:SetPoint("LEFT", 8, 0)
	button.Value:SetFontObject(ui.FONTS.GameFontHighlightSmall)
	button.Value:ClearAllPoints()
	button.Value:SetPoint("RIGHT", -8, 0)
	local bought = day.kind == "buys"
	local when = day.key == 0 and "Older" or ui.DayName(day.key):match(", (.+)$")
	button.Name:SetText(("%s: %s %s"):format(when, bought and "bought" or "sold", BreakUpLargeNumbers(day.n)))
	button.Value:SetText(ui.Money((bought and day.c or day.p) / day.n) .. Gray(" each"))
	button:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(day.key == 0 and "Older" or ui.DayName(day.key))
		if bought then
			ui.AddMoneyLine(("Bought %s for"):format(BreakUpLargeNumbers(day.n)), day.c)
		else
			ui.AddMoneyLine(("Sold %s for"):format(BreakUpLargeNumbers(day.n)), day.p)
			ui.AddMoneyLine("After the auction house cut", day.c)
		end
		GameTooltip:Show()
	end)
	button:SetScript("OnLeave", GameTooltip_Hide)
end

local function UpdatePanel()
	panel.Content:SetShown(selected ~= nil)
	panel.Hint:SetShown(selected == nil)
	if not selected then
		return
	end
	local material = BuildMaterial(selected)
	local info, trades = material.info, ns.GetTrades(material.name)
	panel.Icon:SetTexture(info and info.icon)
	panel.IconBorder:SetVertexColor(ui.QualityColor(info and info.quality))
	panel.Name:SetText(material.name)
	panel.Name:SetTextColor(ui.QualityColor(info and info.quality))
	panel.PriceValue:SetText(ui.Money(material.price))
	panel.MedianValue:SetText(ui.Money(material.median))
	panel.OnHandValue:SetText(BreakUpLargeNumbers(material.onHand))
	panel.PaidValue:SetText(ui.Money(material.paid))
	panel.SellAboveValue:SetText(ui.Money(material.paid and math.ceil(material.paid / ns.Pricing.AUCTION_KEEP)))
	panel.BoughtValue:SetText(trades and BreakUpLargeNumbers(trades.bought) or 0)
	panel.SoldValue:SetText(trades and BreakUpLargeNumbers(trades.sold) or 0)
	panel.ProfitValue:SetText((trades and trades.rough and "~" or "") .. ui.Money(trades and trades.profit))
	panel.HistoryLabel:SetText(trades and "Purchases and sales" or "No purchases or sales seen yet.")
	panel.History:SetDataProvider(CreateDataProvider(trades and trades.days or {}), ScrollBoxConstants.RetainScrollPosition)
	panel.Star:SetNormalAtlas(ns.db.favoriteMaterials[selected] and "auctionhouse-icon-favorite" or "auctionhouse-icon-favorite-off")
	panel.Ticker:SetText(ns.IsInTicker(selected) and "Remove from Ticker" or "Add to Ticker")
end

local function CreatePanel()
	panel = ui.CreateInset(frame, "auctionhouse-background-sell-left")
	panel:SetPoint("TOPRIGHT", -6, -60)
	panel:SetPoint("BOTTOMLEFT", frame.Floor, "TOPRIGHT", -6 - ui.DETAIL_WIDTH, 0)
	panel.Hint = ui.Label(panel, "GameFontNormal", "CENTER")
	panel.Hint:SetWidth(ui.DETAIL_WIDTH - 60)
	panel.Hint:SetText("Select a material to see what you bought and sold.")

	local content = CreateFrame("Frame", nil, panel)
	content:SetAllPoints()
	panel.Content = content
	panel.Icon = content:CreateTexture(nil, "ARTWORK")
	panel.Icon:SetSize(40, 40)
	panel.Icon:SetPoint("TOPLEFT", 12, -12)
	panel.IconBorder = content:CreateTexture(nil, "OVERLAY")
	panel.IconBorder:SetAtlas("auctionhouse-itemicon-border-white")
	panel.IconBorder:SetAllPoints(panel.Icon)
	panel.Name = ui.Label(content, "GameFontNormal", "LEFT", panel.Icon, "RIGHT", 8, 0)
	panel.Name:SetPoint("RIGHT", content, "RIGHT", -36, 0)
	panel.Name:SetJustifyH("LEFT")
	panel.Name:SetMaxLines(2)

	panel.Star = CreateFrame("Button", nil, content)
	panel.Star:SetSize(20, 20)
	panel.Star:SetPoint("TOPRIGHT", -12, -12)
	panel.Star:SetHighlightAtlas("auctionhouse-icon-favorite-off", "ADD")
	panel.Star:SetScript("OnClick", function()
		PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		ToggleFavorite(selected)
	end)

	local y = -64
	local function ValueLine(text)
		ui.Label(content, "GameFontNormalSmall", "TOPLEFT", 14, y):SetText(text)
		local value = ui.Label(content, "GameFontHighlightSmall", "TOPRIGHT", -14, y)
		y = y - 22
		return value
	end
	panel.PriceValue = ValueLine("Lowest price")
	panel.MedianValue = ValueLine("Value (14-day median)")
	panel.OnHandValue = ValueLine("On hand, all characters")
	panel.PaidValue = ValueLine("You paid (each)")
	panel.SellAboveValue = ValueLine("Sell above, for the 5% cut")
	panel.BoughtValue = ValueLine("Bought")
	panel.SoldValue = ValueLine("Sold")
	panel.ProfitValue = ValueLine("Profit from sales")
	local divider = content:CreateTexture(nil, "ARTWORK")
	divider:SetAtlas("Options_HorizontalDivider")
	divider:SetPoint("TOPLEFT", 12, y - 6)
	divider:SetPoint("TOPRIGHT", -12, y - 6)
	divider:SetHeight(1)
	panel.HistoryLabel = ui.Label(content, "GameFontNormal", "TOPLEFT", 14, y - 18)
	panel.History = ui.CreateList(content, "GrubworksDayRowTemplate", InitTradeRow, true)
	panel.History:SetPoint("TOPLEFT", 8, y - 46)
	panel.History:SetPoint("BOTTOMRIGHT", -22, 48)

	local function PanelButton(width, onClick, ...)
		local button = CreateFrame("Button", nil, content, "UIPanelButtonTemplate")
		ui.StyleButton(button)
		button:SetSize(width, 28)
		button:SetPoint(...)
		button:SetScript("OnClick", function()
			PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
			onClick()
		end)
		return button
	end
	PanelButton(138, function()
		ns.SearchItem(selected)
	end, "BOTTOMLEFT", 10, 11):SetText("Search Auctions")
	panel.Ticker = PanelButton(174, function()
		ns.SetInTicker(selected, not ns.IsInTicker(selected))
		UpdatePanel()
	end, "BOTTOMRIGHT", -10, 11)
end

-- List -----------------------------------------------------------------------

local expanded = {} -- itemID -> true
local listWidth = 0

-- data: a material, or a line of details under one.
local function UpdateHighlight(button, data)
	button.SelectedHighlight:SetShown(not data.detail and data.id == selected)
end

local function ToggleExpanded(itemID)
	expanded[itemID] = not expanded[itemID] or nil
	ns.UpdateMaterials()
end

-- What shows under an open row: { detail = true, text = } or { detail = true, use = row, count = }
local function AddDetails(rows, material)
	local function Add(text, value)
		rows[#rows + 1] = { detail = true, text = text, value = value }
	end
	local _, average = ns.GetRecentPrices(material.id, AVERAGE_DAYS)
	local facts = {}
	if average then
		facts[#facts + 1] = "21-day average " .. ui.Money(average)
	end
	if material.vendor then
		facts[#facts + 1] = "Vendor price " .. ui.Money(material.vendor)
	end
	if material.age then
		facts[#facts + 1] = material.age == 0 and "Seen today" or ("Last seen %d %s ago"):format(material.age, material.age == 1 and "day" or "days")
	end
	Add(#facts > 0 and table.concat(facts, "    ") or Gray("Never seen on the auction house."))

	local holders = {}
	for _, holder in ipairs((ns.GetHolders(material.id, true))) do
		holders[#holders + 1] = ui.HolderName(holder) .. " " .. BreakUpLargeNumbers(holder.count)
	end
	if #holders > 0 then
		Add("Who has it: " .. table.concat(holders, ", "))
	end

	local uses = GetUses(material.id)
	if #uses == 0 then
		Add(Gray("None of the recipes you know use this."))
		return
	end
	Add(("Used in %d of the recipes you know"):format(#uses), "Profit per craft")
	for _, row in ipairs(uses) do
		local count = 0
		for _, reagent in ipairs(row.recipe.reagents) do
			count = count + (reagent[1] == material.id and reagent[2] or 0)
		end
		rows[#rows + 1] = { detail = true, use = row, count = count }
	end
end

local function ShowMenu(owner, material)
	MenuUtil.CreateContextMenu(owner, function(_, root)
		root:CreateTitle(material.name)
		root:CreateButton("Search auctions", function()
			ns.SearchItem(material.id)
		end)
		root:CreateButton(ns.db.favoriteMaterials[material.id] and "Remove from favorites" or "Add to favorites", function()
			ToggleFavorite(material.id)
		end)
		if ns.GetTrades(material.name) then
			root:CreateButton("Clear purchase and sale history", function()
				StaticPopup_Show("GRUBWORKS_CLEAR_TRADES", material.name, nil, material.name)
			end)
		end
		local ticking = ns.IsInTicker(material.id)
		root:CreateButton(ticking and "Remove from price ticker" or "Add to price ticker", function()
			ns.SetInTicker(material.id, not ticking)
			UpdatePanel()
		end)
	end)
end

local function CreateRowParts(button)
	button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	-- The game's own row highlight, as a hint of green.
	button.Deal = button:CreateTexture(nil, "OVERLAY", nil, -1)
	button.Deal:SetAtlas("auctionhouse-ui-row-select")
	button.Deal:SetAllPoints()
	button.Deal:SetBlendMode("ADD")
	button.Deal:SetDesaturated(true)
	button.Deal:SetVertexColor(0.1, 1, 0.1, 0.12)
	button.Star = button:CreateTexture(nil, "OVERLAY", nil, 2)
	button.Star:SetAtlas("auctionhouse-icon-favorite")
	button.Star:SetSize(14, 14)
	button.Star:SetPoint("CENTER", button.Icon, "TOPLEFT", 2, -2)
	button.Expand = CreateFrame("Button", nil, button)
	button.Expand:SetSize(18, 18)
	button.Expand:SetPoint("LEFT", 3, 0)
end

-- Rows are reused for both kinds of line, so each kind undoes the other's changes.
local function LayoutRow(button, isDetail)
	if isDetail then
		if button.detailWidth ~= listWidth then
			for _, column in ipairs(COLUMNS) do
				if column.field then
					button[column.field]:Hide()
				end
			end
			button.Icon:SetPoint("LEFT", 44, 0)
			button.From:SetFontObject(ui.FONTS.GameFontHighlightSmall)
			button.From:ClearAllPoints()
			button.From:SetPoint("RIGHT", -12, 0)
			button.From:SetJustifyH("RIGHT")
			button.From:SetWidth(150)
			button.From:Show()
			button.Name:SetFontObject(ui.FONTS.GameFontHighlightSmall)
			button.detailWidth, button.layout = listWidth, nil
		end
		return
	end
	if button.detailWidth then
		button.Icon:Show()
		button.IconBorder:Show()
		button.detailWidth = nil
	end
	if not button.layout then
		button.Icon:SetPoint("LEFT", 24, 0)
		button.Name:ClearAllPoints()
		button.Name:SetPoint("LEFT", button.Icon, "RIGHT", 5, 0)
	end
	ui.LayoutBorrowedRow(button, COLUMNS)
	button.Name:SetWidth(COLUMNS[1].actual - 60)
end

local function InitDetailRow(button, data)
	local row = data.use
	button.Deal:Hide()
	button.Star:Hide()
	button.Expand:Hide()
	button.Icon:SetShown(row ~= nil)
	button.IconBorder:SetShown(row ~= nil)
	button.Name:ClearAllPoints()
	if row then
		button.Icon:SetTexture(row.icon)
		button.IconBorder:SetVertexColor(ui.QualityColor(row.quality))
		button.Name:SetPoint("LEFT", button.Icon, "RIGHT", 5, 0)
		button.Name:SetWidth(listWidth - 250)
		button.Name:SetText(row.name .. Gray((" (uses %d)"):format(data.count)))
		button.Name:SetTextColor(ui.QualityColor(row.quality))
		button.From:SetText(ProfitText(row, ui.Money))
	else
		button.Name:SetPoint("LEFT", 28, 0)
		button.Name:SetWidth(listWidth - (data.value and 200 or 50))
		button.Name:SetText(data.text)
		button.Name:SetTextColor(HIGHLIGHT_FONT_COLOR:GetRGB())
		button.From:SetText(data.value or "")
	end
	button:SetScript("OnEnter", row and function(self)
		ui.ShowRowTooltip(self, row)
		GameTooltip:AddLine("Click to open this recipe.", 0.1, 1, 0.1)
		GameTooltip:Show()
	end or nil)
	button:SetScript("OnLeave", GameTooltip_Hide)
	button:SetScript("OnClick", row and function()
		if row.link and HandleModifiedItemClick(row.link) then
			return
		end
		PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		ui.ShowRecipe(row)
	end or nil)
end

local function InitRow(button, material)
	if not button.Deal then
		CreateRowParts(button)
	end
	LayoutRow(button, material.detail)
	UpdateHighlight(button, material)
	if material.detail then
		InitDetailRow(button, material)
		return
	end
	local info = material.info
	button.Deal:SetShown(material.deal)
	button.Star:SetShown(ns.db.favoriteMaterials[material.id] == true)
	button.Expand:Show()
	button.Expand:SetNormalAtlas(expanded[material.id] and "Professions-recipe-header-collapse" or "Professions-recipe-header-expand")
	button.Expand:SetScript("OnClick", function()
		PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		ToggleExpanded(material.id)
	end)
	button.Icon:SetTexture(info and info.icon)
	button.IconBorder:SetVertexColor(ui.QualityColor(info and info.quality))
	button.Name:SetText(material.name)
	button.Name:SetTextColor(ui.QualityColor(info and info.quality))
	button.Cost:SetText(ui.Money(material.price))
	button.Last:SetText(material.listed and BreakUpLargeNumbers(material.listed) or Gray("--"))
	button.Sells:SetText(ui.Money(material.median))
	button.Margin:SetText(ChangeText(material))
	button.OnHand:SetText(material.onHand > 0 and BreakUpLargeNumbers(material.onHand) or Gray("--"))
	button.Price:SetText(ui.Money(material.paid))
	button.Make:SetText(ui.Speed(material.speed))
	button.Sold:SetText(material.useCount > 0 and material.useCount or Gray("--"))
	button.Profit:SetText(material.best and ProfitText(GetUses(material.id)[1], ui.Money) or Gray("--"))
	button:SetScript("OnEnter", function(self)
		ShowTooltip(self, material)
	end)
	button:SetScript("OnLeave", GameTooltip_Hide)
	button:SetScript("OnClick", function(self, mouseButton)
		GameTooltip:Hide()
		if mouseButton == "RightButton" then
			ShowMenu(self, material)
			return
		end
		if info and info.link and HandleModifiedItemClick(info.link) then
			return
		end
		PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		selected = material.id
		if ns.IsAuctionHouseOpen() then
			list.Rows:ForEachFrame(UpdateHighlight)
			UpdatePanel()
			ns.SearchItem(material.id)
		else
			ToggleExpanded(material.id)
		end
	end)
end

function ns.UpdateMaterials()
	local materials = {}
	for itemID in pairs(CollectIDs()) do
		local material = BuildMaterial(itemID)
		if PassesFilters(material) then
			materials[#materials + 1] = material
		end
	end
	table.sort(materials, CompareMaterials)
	local rows = {}
	for _, material in ipairs(materials) do
		rows[#rows + 1] = material
		if expanded[material.id] then
			AddDetails(rows, material)
		end
	end
	ui.UpdateSortHeaders(headers, COLUMNS, sorted)
	list.Rows:SetDataProvider(CreateDataProvider(rows), ScrollBoxConstants.RetainScrollPosition)
	list.Empty:SetShown(#materials == 0)
	if ns.db.options.dealsOnly then
		list.Empty:SetText(ns.WithPitch(("Nothing is %d%% below its value right now. Run an Auctionator scan for fresh prices, or check your filters.")
			:format(ns.db.options.dealPercent)))
	else
		list.Empty:SetText(ns.WithPitch("No materials match."))
	end
	UpdatePanel()
end

function ns.SetMaterialsShown(shown)
	list:SetShown(shown)
	panel:SetShown(shown)
end

-- width: what the list has room for.
function ns.LayoutMaterials(width)
	listWidth = width
	ns.FitColumns(COLUMNS, width)
	ui.PlaceSortHeaders(headers, COLUMNS, list)
	list.Empty:SetWidth(width - 60)
end

function ns.RelayoutMaterials()
	list.Rows:ForEachFrame(InitRow) -- a new width moves everything
end

function ns.CreateMaterials(window)
	frame = window
	list = ui.CreateInset(frame, "auctionhouse-background-index")
	list:SetPoint("TOPLEFT", 4, -79)
	list:SetPoint("BOTTOMRIGHT", frame.Floor, "TOPRIGHT", -ui.DETAIL_WIDTH - 30, 0)
	headers = ui.CreateSortHeaders(list, COLUMNS, sorted)
	list.Rows = ui.CreateList(list, "GrubworksRecipeRowTemplate", InitRow)
	list.Rows:SetPoint("TOPLEFT", 4, -5)
	list.Rows:SetPoint("BOTTOMRIGHT", -4, 4)
	list.Empty = ui.Label(list, "GameFontNormal", "TOP", 0, -60)
	CreatePanel()
end

-- Filter menu ----------------------------------------------------------------

local function SavePercent(editBox)
	local percent = tonumber(editBox:GetText())
	if percent and percent >= 1 and percent <= 99 then
		ns.db.options.dealPercent = math.floor(percent)
		ns.RefreshWindow()
	else
		ns.Print("Enter a number from 1 to 99.")
	end
end

StaticPopupDialogs.GRUBWORKS_DEAL = {
	text = "Count a material as a deal when it is this many percent below its value:",
	button1 = ACCEPT,
	button2 = CANCEL,
	hasEditBox = 1,
	maxLetters = 2,
	OnShow = function(dialog)
		dialog:GetEditBox():SetText(ns.db.options.dealPercent)
		dialog:GetEditBox():SetFocus()
	end,
	OnAccept = function(dialog)
		SavePercent(dialog:GetEditBox())
	end,
	OnHide = function(dialog)
		dialog:GetEditBox():SetText("")
	end,
	EditBoxOnEnterPressed = function(editBox)
		SavePercent(editBox)
		editBox:GetParent():Hide()
	end,
	EditBoxOnEscapePressed = function(editBox)
		editBox:GetParent():Hide()
	end,
	timeout = 0,
	hideOnEscape = 1,
}

function ns.FillMaterialsMenu(root)
	local options = ns.db.options
	local function Toggle(label, key)
		root:CreateCheckbox(label, function()
			return options[key]
		end, function()
			options[key] = not options[key]
			ns.RefreshWindow()
		end)
	end

	local mine = {}
	for _, profession in ipairs(ns.GetProfessionList()) do
		mine[profession.skillLine] = profession.name
	end
	local usedBy = root:CreateButton("Used by")
	local function Preset(label, value)
		usedBy:CreateRadio(label, function()
			return state.usedBy == value
		end, function()
			state.usedBy = value
			ns.RefreshWindow()
		end)
	end
	Preset("My professions", nil)
	Preset("Any profession", "any")
	usedBy:CreateDivider()
	for _, skillLine in ipairs(PROFESSIONS) do
		usedBy:CreateCheckbox(mine[skillLine] or C_TradeSkillUI.GetTradeSkillDisplayName(skillLine), function()
			return ns.IsMaterialProfession(skillLine)
		end, function()
			ns.PickMaterialProfession(skillLine, true)
		end)
	end

	root:CreateCheckbox("Include other characters' recipes", ns.ShowsAlts, ns.ToggleAlts)
	Toggle("Only show deals", "dealsOnly")
	Toggle("Only show favorites", "dealsFavorites")
	Toggle("Only materials my recipes use", "dealsKnown")
	Toggle("Hide materials that vendors sell", "dealsNoVendor")

	local percent = root:CreateButton(("A deal is below value by: %d%%"):format(options.dealPercent))
	for _, choice in ipairs(PERCENT_CHOICES) do
		percent:CreateRadio(choice .. "%", function(value)
			return options.dealPercent == value
		end, function(value)
			options.dealPercent = value
			ns.RefreshWindow()
		end, choice)
	end
	percent:CreateDivider()
	percent:CreateButton("Other...", function()
		StaticPopup_Show("GRUBWORKS_DEAL")
	end)
end
