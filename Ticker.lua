local _, ns = ...

-- The price ticker along the bottom of the window. Items are drawn as plain
-- text on one strip, so scrolling only ever moves a single frame.

local DEFAULT_ITEMS = { 2770, 2447, 10940 } -- Copper Ore, Peacebloom, Strange Dust
local HEIGHT, GAP = 26, 36
local SPEED = 40 -- pixels per second
local AD_ICON = "|TInterface\\AddOns\\Grubworks\\Icon.png:16:16|t "
local MEDIAN_DAYS, AVERAGE_DAYS = 14, 21 -- 21 is as long as Auctionator keeps prices

local ui = ns.ui
local ticker, strip, floor
local texts = {}
local shown = { items = {}, widths = {}, positions = {}, length = 0 }
local offset, hovered = 0, nil
local ad, adSeen -- the line now on the strip, and whether it has been in sight

-- The list -------------------------------------------------------------------

local function Items()
	return ns.db.tickerItems or DEFAULT_ITEMS
end

function ns.IsInTicker(itemID)
	return tContains(Items(), itemID) and true or false
end

function ns.SetInTicker(itemID, wanted)
	if ns.IsInTicker(itemID) == wanted then
		return
	end
	local items = CopyTable(Items()) -- the defaults themselves stay as they are
	if wanted then
		items[#items + 1] = itemID
	else
		tDeleteItem(items, itemID)
		ns.db.tickerPaid[itemID], ns.db.tickerTrack[itemID] = nil, nil
	end
	ns.db.tickerItems = items
	ns.RefreshTicker()
end

-- The game only knows items by name once it has loaded them, so when a name is
-- unknown, load everything recipes use and look once more.
local function FindByName(name)
	local itemID = C_Item.GetItemInfoInstant(name)
	if itemID then
		return itemID
	end
	local missing, seen = {}, {}
	for id in ns.GetData("recipes"):gmatch("(%d+):%d") do
		if not seen[id] then
			seen[id] = true
			local known = C_Item.GetItemNameByID(tonumber(id))
			if known and known:lower() == name:lower() then
				return tonumber(id)
			elseif not known then
				missing[#missing + 1] = tonumber(id)
			end
		end
	end
	return nil, missing
end

local function AddByText(text)
	text = strtrim(text)
	if text == "" then
		return
	end
	local typed = tonumber(text) or tonumber(text:match("item:(%d+)"))
	if typed then
		if C_Item.GetItemInfoInstant(typed) then
			ns.SetInTicker(typed, true)
		else
			ns.Print("There is no item with that number.")
		end
		return
	end
	local itemID, missing = FindByName(text)
	if itemID then
		ns.SetInTicker(itemID, true)
		return
	end
	for _, id in ipairs(missing) do
		C_Item.RequestLoadItemDataByID(id)
	end
	C_Timer.After(#missing > 0 and 2 or 0, function()
		itemID = FindByName(text)
		if itemID then
			ns.SetInTicker(itemID, true)
		else
			ns.Print(("Could not find \"%s\". Check the spelling, or drag the item onto the ticker."):format(text))
		end
	end)
end

StaticPopupDialogs.GRUBWORKS_TICKER = {
	text = "Item to add to the price ticker (full name or item number):",
	button1 = ADD,
	button2 = CANCEL,
	hasEditBox = 1,
	maxLetters = 200,
	OnShow = function(dialog)
		dialog:GetEditBox():SetFocus()
	end,
	OnAccept = function(dialog)
		AddByText(dialog:GetEditBox():GetText())
	end,
	OnHide = function(dialog)
		dialog:GetEditBox():SetText("")
	end,
	EditBoxOnEnterPressed = function(editBox)
		AddByText(editBox:GetText())
		editBox:GetParent():Hide()
	end,
	EditBoxOnEscapePressed = function(editBox)
		editBox:GetParent():Hide()
	end,
	timeout = 0,
	hideOnEscape = 1,
}

-- The price you set, or else what the ones you hold cost on average.
function ns.GetPaid(itemID)
	return ns.db.tickerPaid[itemID] or ns.GetAveragePaid(itemID)
end

local function SavePaid(dialog, itemID)
	local paid = MoneyInputFrame_GetCopper(dialog.MoneyInputFrame)
	ns.db.tickerPaid[itemID] = paid > 0 and paid or nil
	ns.db.tickerTrack[itemID] = ns.GetPaid(itemID) and "paid" or nil
	ns.RefreshTicker()
end

StaticPopupDialogs.GRUBWORKS_PAID = {
	text = "Purchase price for one %s. Leave at zero to use what Grubworks saw you pay on the auction house, if anything.",
	button1 = ACCEPT,
	button2 = CANCEL,
	hasMoneyInputFrame = 1,
	OnShow = function(dialog, itemID)
		MoneyInputFrame_SetCopper(dialog.MoneyInputFrame, ns.db.tickerPaid[itemID] or 0)
	end,
	OnAccept = SavePaid,
	OnHide = function(dialog)
		MoneyInputFrame_ResetMoney(dialog.MoneyInputFrame)
	end,
	EditBoxOnEnterPressed = function(editBox)
		local dialog = editBox:GetParent():GetParent()
		SavePaid(dialog, dialog.data)
		dialog:Hide()
	end,
	timeout = 0,
	hideOnEscape = 1,
}

-- Drawing --------------------------------------------------------------------

local function ChangeText(change)
	local percent = change and math.floor(math.abs(change) * 100 + 0.5) or 0
	if percent == 0 then
		return change and GRAY_FONT_COLOR:WrapTextInColorCode("0%") or ""
	end
	return (change > 0 and GREEN_FONT_COLOR or RED_FONT_COLOR):WrapTextInColorCode((change > 0 and "+" or "-") .. percent .. "%")
end

-- What an item can be compared with. change: a fraction, or nil when unknown.
local TRACKS = {
	{ key = "day", label = "Last day's price", change = function(itemID, price)
		return ns.Pricing.Change(price, ns.GetPriceHistory(itemID))
	end },
	{ key = "median", label = "14-day median", note = "14d median", change = function(itemID, price)
		local median = ns.GetRecentPrices(itemID, MEDIAN_DAYS)
		return median and price / median - 1
	end },
	{ key = "average", label = "21-day average", note = "21d avg", change = function(itemID, price)
		local _, average = ns.GetRecentPrices(itemID, AVERAGE_DAYS)
		return average and price / average - 1
	end },
	{ key = "paid", label = "Purchase price", change = function(itemID, price)
		return ns.Pricing.Gain(price, ns.GetPaid(itemID))
	end },
}

local function GetTrack(itemID)
	local key = ns.db.tickerTrack[itemID] or ns.db.tickerPaid[itemID] and "paid"
	for _, track in ipairs(TRACKS) do
		if track.key == key and (key ~= "paid" or ns.GetPaid(itemID)) then
			return track
		end
	end
	return TRACKS[1]
end

local function AskPurchasePrice(itemID)
	local info = ns.GetItem(itemID)
	StaticPopup_Show("GRUBWORKS_PAID", info and info.name or "item", nil, itemID)
end

local function SetTrack(itemID, key)
	if key == "paid" and not ns.GetPaid(itemID) then
		AskPurchasePrice(itemID)
		return
	end
	ns.db.tickerTrack[itemID] = key
	ns.RefreshTicker()
end

local function Describe(itemID)
	local info, price = ns.GetItem(itemID), ns.AuctionPrice(itemID)
	local track = GetTrack(itemID)
	local note = ChangeText(price and track.change(itemID, price))
	if track.key == "paid" then
		note = ("(paid %s%s)"):format(ui.Money(ns.GetPaid(itemID)), note ~= "" and ", " .. note or "")
	elseif track.note and note ~= "" then
		note = note .. GRAY_FONT_COLOR:WrapTextInColorCode(" vs " .. track.note)
	end
	return ("%s%s  %s  %s"):format(info and ("|T%s:16:16:0:0:64:64:5:59:5:59|t "):format(info.icon) or "",
		info and info.name or "...", price and ui.Money(price) or GRAY_FONT_COLOR:WrapTextInColorCode("no price"), note)
end

local function Place()
	strip:ClearAllPoints()
	strip:SetPoint("LEFT", ticker.Clip, "LEFT", -offset, 0)
end

-- The strip gets longer or shorter with the new line. By now only second copies are
-- in sight, and those move by the same amount.
local function ChangeAd()
	local before, at = shown.length, offset
	ad, adSeen = ns.GetPitch(), false
	ns.RefreshTicker()
	offset = at + shown.length - before
	Place()
end

-- Every item is on the strip twice, so the second copy follows the first in.
local function Layout()
	local scroll = ns.db.options.tickerScroll and #shown.items > 0
	local room = ticker.Clip:GetWidth()
	if shown.ad then
		room = room + shown.widths[shown.ad] + GAP -- so that there is a moment without it in sight, to change it
	end
	shown.positions, shown.length = ns.SpreadTicker(shown.widths, room, GAP, scroll)
	offset = scroll and offset % shown.length or 0
	local count = #shown.widths
	for index, text in ipairs(texts) do
		local copy = index > count
		local position = shown.positions[copy and index - count or index]
		text:SetShown(position ~= nil and index <= count * 2 and (scroll or not copy))
		if position then
			text:SetPoint("LEFT", position + (copy and shown.length or 0), 0)
		end
	end
	Place()
end

function ns.RefreshTicker()
	if not ticker or not ticker:IsVisible() then
		return
	end
	local lines = {}
	shown.items = Items()
	for index, itemID in ipairs(shown.items) do
		lines[index] = Describe(itemID)
	end
	if #lines == 0 then
		lines[1] = GRAY_FONT_COLOR:WrapTextInColorCode("Right-click here to add items to the price ticker.")
	end
	shown.ad = nil
	if ns.db.options.tickerAds and ns.db.options.tickerScroll and #shown.items > 0 then
		ad = ad or ns.GetPitch()
		shown.ad = #lines + 1
		lines[shown.ad] = AD_ICON .. NORMAL_FONT_COLOR:WrapTextInColorCode(ad)
	end
	for index = 1, #lines * 2 do
		texts[index] = texts[index] or ui.Label(strip, "GameFontHighlightSmall", "LEFT")
		texts[index]:SetText(lines[(index - 1) % #lines + 1])
	end
	wipe(shown.widths)
	for index = 1, #lines do
		shown.widths[index] = texts[index]:GetStringWidth()
	end
	Layout()
end

-- Mouse ----------------------------------------------------------------------

local function ItemUnderMouse()
	local clip = ticker.Clip
	local x = GetCursorPosition() / clip:GetEffectiveScale() - clip:GetLeft()
	local index = ns.TickerAt(shown.positions, shown.widths, x + offset, ns.db.options.tickerScroll and shown.length)
	return index and shown.items[index]
end

-- How selling now compares with the price you set, for one and for all you have.
local function AddPaidLines(itemID, price)
	local paid = ns.GetPaid(itemID)
	if not paid then
		return
	end
	local function Add(label, copper)
		GameTooltip:AddDoubleLine(label, ns.TooltipMoney(copper), 1, 0.82, 0, 1, 1, 1)
	end
	Add(ns.db.tickerPaid[itemID] and "Purchase price (each)" or "Purchase price (each, average)", paid)
	Add("Sell above (each, after the 5% cut)", math.ceil(paid / ns.Pricing.AUCTION_KEEP))
	if price then
		local each = price * ns.Pricing.AUCTION_KEEP - paid
		local _, total = ns.GetHolders(itemID, true)
		local function AddProfit(label, copper)
			local color = copper >= 0 and GREEN_FONT_COLOR or RED_FONT_COLOR
			GameTooltip:AddDoubleLine(label, color:WrapTextInColorCode(ns.TooltipMoney(copper)), 1, 0.82, 0)
		end
		AddProfit("Profit each at today's price", each)
		if total > 1 then
			AddProfit(("Profit for all %s you have"):format(BreakUpLargeNumbers(total)), each * total)
		end
	end
end

local function ShowTooltip(itemID)
	GameTooltip:SetOwner(ticker.Clip, "ANCHOR_CURSOR_RIGHT")
	if itemID then
		GameTooltip:SetItemByID(itemID) -- Auctionator and Tooltip.lua add their lines
		GameTooltip:AddLine(" ")
		local price = ns.AuctionPrice(itemID)
		local change = price and TRACKS[1].change(itemID, price)
		AddPaidLines(itemID, price)
		if change then
			GameTooltip:AddDoubleLine("Compared with last day's price", ChangeText(change))
		end
		local function AddRecent(label, amount, days)
			if amount then
				GameTooltip:AddDoubleLine(("%s |cff808080(%d %s seen)|r"):format(label, days, days == 1 and "day" or "days"),
					ns.TooltipMoney(amount), 1, 0.82, 0, 1, 1, 1)
			end
		end
		local median, _, medianDays = ns.GetRecentPrices(itemID, MEDIAN_DAYS)
		local _, average, averageDays = ns.GetRecentPrices(itemID, AVERAGE_DAYS)
		AddRecent("14-day median", median, medianDays)
		AddRecent("21-day average", average, averageDays)
		local listed = ns.GetListedCount(itemID)
		if listed then
			GameTooltip:AddDoubleLine("Listed", BreakUpLargeNumbers(listed), 1, 0.82, 0, 1, 1, 1)
		end
		GameTooltip:AddLine("Click to search for it at the auction house.", 0.1, 1, 0.1)
	else
		GameTooltip:SetText("Price ticker")
	end
	GameTooltip:AddLine("Right-click, or drop an item here, to change the list.", 0.1, 1, 0.1)
	GameTooltip:Show()
end

local function OnUpdate(clip, elapsed)
	if clip:IsMouseMotionFocus() then -- hold still to read or click
		local itemID = ItemUnderMouse() or false
		if itemID ~= hovered then
			hovered = itemID
			ShowTooltip(itemID)
		end
	elseif ns.db.options.tickerScroll and shown.length > 0 and #shown.items > 0 then
		offset = (offset + SPEED * elapsed) % shown.length
		Place()
		if shown.ad then
			local hidden = ns.IsTickerEndHidden(shown.positions[shown.ad], shown.widths[shown.ad], shown.length, clip:GetWidth(), offset)
			if hidden and adSeen then
				ChangeAd()
			elseif not hidden then
				adSeen = true
			end
		end
	end
end

local function TakeCursorItem()
	local kind, itemID = GetCursorInfo()
	if kind == "item" then
		ClearCursor()
		ns.SetInTicker(itemID, true)
		return true
	end
end

local function ShowMenu(itemID)
	MenuUtil.CreateContextMenu(ticker.Clip, function(_, root)
		root:CreateTitle("Price ticker")
		root:CreateButton("Add an item...", function()
			StaticPopup_Show("GRUBWORKS_TICKER")
		end)
		local info = itemID and ns.GetItem(itemID)
		if info then
			local compare = root:CreateButton("Compare with")
			for _, track in ipairs(TRACKS) do
				compare:CreateRadio(track.label, function(key)
					return GetTrack(itemID).key == key
				end, function(key)
					SetTrack(itemID, key)
				end, track.key)
			end
			root:CreateButton("Set purchase price", function()
				AskPurchasePrice(itemID)
			end)
			root:CreateButton("Remove " .. info.name, function()
				ns.SetInTicker(itemID, false)
			end)
		end
		root:CreateButton("Reset to defaults", function()
			ns.db.tickerItems = nil
			wipe(ns.db.tickerTrack)
			for id in pairs(ns.db.tickerPaid) do
				if not ns.IsInTicker(id) then
					ns.db.tickerPaid[id] = nil
				end
			end
			ns.RefreshTicker()
		end)
		root:CreateDivider()
		root:CreateCheckbox("Scroll", function()
			return ns.db.options.tickerScroll
		end, function()
			ns.db.options.tickerScroll = not ns.db.options.tickerScroll
			ns.RefreshTicker()
		end)
		root:CreateCheckbox("Ad breaks", function()
			return ns.db.options.tickerAds
		end, function()
			ns.db.options.tickerAds = not ns.db.options.tickerAds
			ns.RefreshTicker()
		end)
		root:CreateButton("Hide the ticker", ns.ToggleTicker)
	end)
end

local function OnMouseUp(clip, button)
	if not clip:IsMouseOver() or TakeCursorItem() then
		return
	end
	local itemID = ItemUnderMouse()
	if button == "RightButton" then
		ShowMenu(itemID)
	elseif itemID then
		local info = ns.GetItem(itemID)
		if not (info and info.link and HandleModifiedItemClick(info.link)) then
			PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
			ns.SearchItem(itemID)
		end
	end
end

-- Window ---------------------------------------------------------------------

-- The lists and panels stand on the floor, which rises to make room.
local function Apply()
	local wanted = ns.db.options.ticker
	ticker:SetShown(wanted)
	floor:SetHeight(wanted and HEIGHT + 2 or 1)
	ns.RefreshTicker()
end

function ns.IsTickerShown()
	return ns.db.options.ticker
end

function ns.ToggleTicker()
	ns.db.options.ticker = not ns.db.options.ticker
	Apply()
end

function ns.CreateTicker(frame)
	floor = frame.Floor
	ticker = CreateFrame("Frame", nil, frame, "InsetFrameTemplate")
	ticker:SetHeight(HEIGHT)
	ticker:SetPoint("BOTTOMLEFT", 6, 6)
	ticker:SetPoint("BOTTOMRIGHT", -20, 6) -- beside the resize grip

	local clip = CreateFrame("Frame", nil, ticker)
	clip:SetPoint("TOPLEFT", 5, -3)
	clip:SetPoint("BOTTOMRIGHT", -5, 3)
	clip:SetClipsChildren(true)
	clip:EnableMouse(true)
	clip:SetScript("OnUpdate", OnUpdate)
	clip:SetScript("OnMouseUp", OnMouseUp)
	clip:SetScript("OnReceiveDrag", TakeCursorItem)
	clip:SetScript("OnSizeChanged", function()
		if #shown.widths > 0 then
			Layout()
		end
	end)
	clip:SetScript("OnLeave", function()
		hovered = nil
		GameTooltip:Hide()
	end)
	ticker.Clip = clip

	strip = CreateFrame("Frame", nil, clip)
	strip:SetSize(1, HEIGHT)
	Apply()
end
