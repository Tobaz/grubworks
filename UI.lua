local _, ns = ...

-- The window is assembled from the game's own templates and art: the auction
-- house list on the left, its sell panel on the right, and the profession side
-- tabs used by the Professions window.

local ADDON_ICON = "Interface\\AddOns\\Grubworks\\Icon.png"
local COIN_ICON = "Interface\\Icons\\INV_Misc_Coin_02"
local ALL_ICON = "Interface\\Icons\\INV_SideTab_Professions_c60"

local TAB_CRAFTS, TAB_LEARN, TAB_MATERIALS, TAB_QUEUE, TAB_COOLDOWNS, TAB_LEDGER = 1, 2, 3, 4, 5, 6
local TAB_NAMES = { "Crafts", "New Recipes", "Materials", "Crafting Queue", "Cooldowns", "Ledger" }

local FRAME_WIDTH, FRAME_HEIGHT = 1290, 708
local SOLD_DAYS = 30
local MIN_WIDTH, MIN_HEIGHT = 830, 656
local DETAIL_WIDTH = 340
local LIST_MARGIN = 382 -- window width that is not list rows
local layoutVersion = 0 -- goes up whenever the columns move, so rows know to follow
local ApplyLayout
local MAX_CRAFTS = 999

local frame
local state = { tab = TAB_CRAFTS, profession = nil, search = "", crafts = 1, sortKey = "profit", ascending = false,
	period = 7, history = { key = "profit", ascending = false } }

local SPEED_TEXT = {
	[3] = { "Fast", GREEN_FONT_COLOR },
	[2] = { "Moderate", YELLOW_FONT_COLOR },
	[1] = { "Slow", ORANGE_FONT_COLOR },
}

-- Fonts ----------------------------------------------------------------------

-- The game's own fonts, enlarged for this window only.
local FONT_SCALE = 1.5
local FONTS = {}
for name, base in pairs({
	GameFontNormal = GameFontNormal,
	GameFontNormalSmall = GameFontNormalSmall,
	GameFontHighlight = GameFontHighlight,
	GameFontHighlightSmall = GameFontHighlightSmall,
	GameFontDisableSmall = GameFontDisableSmall,
}) do
	local font = CreateFont("Grubworks" .. name)
	font:CopyFontObject(base)
	local file, size, flags = base:GetFont()
	font:SetFont(file, size * FONT_SCALE, flags)
	FONTS[name] = font
end

local function StyleButton(button)
	button:SetNormalFontObject(FONTS.GameFontNormalSmall)
	button:SetHighlightFontObject(FONTS.GameFontHighlightSmall)
	button:SetDisabledFontObject(FONTS.GameFontDisableSmall)
end

-- Formatting -----------------------------------------------------------------

local function Money(copper)
	if not copper then
		return GRAY_FONT_COLOR:WrapTextInColorCode("--")
	end
	local negative = copper < 0
	copper = math.floor(math.abs(copper) + 0.5)
	if copper >= 1000000 then
		copper = math.floor(copper / 10000 + 0.5) * 10000 -- 100g and up: gold only
	elseif copper >= 10000 then
		copper = math.floor(copper / 100 + 0.5) * 100 -- 1g and up: no copper
	end
	local text = GetMoneyString(copper, true)
	if negative and copper > 0 then
		return RED_FONT_COLOR:WrapTextInColorCode("-" .. text)
	end
	return text
end

local function Speed(speed)
	if not speed then
		return GRAY_FONT_COLOR:WrapTextInColorCode("--")
	end
	local text, color = unpack(SPEED_TEXT[speed.rank])
	return color:WrapTextInColorCode(speed.source == "market" and "~" .. text or text)
end

local function QualityColor(quality)
	local r, g, b = C_Item.GetItemQualityColor(quality or 1)
	return r or 1, g or 1, b or 1
end

local function HolderName(holder)
	local color = RAID_CLASS_COLORS[holder.class]
	local name = holder.current and "You" or holder.name
	return color and color:WrapTextInColorCode(name) or name
end

-- "3 You", "5 Altname", or "3 You +5" when others hold some as well.
-- "(AH)" means that every one of them is listed on the auction house.
local function OnHand(itemID)
	local holders, total = ns.GetHolders(itemID, true)
	if total == 0 then
		return GRAY_FONT_COLOR:WrapTextInColorCode("--")
	end
	local first = holders[1]
	local text = first.count .. " " .. HolderName(first)
	if first.listed == first.count then
		text = text .. " (AH)"
	end
	if total > first.count then
		text = text .. GRAY_FONT_COLOR:WrapTextInColorCode(" +" .. total - first.count)
	end
	return text
end

-- Counted once per refresh, because sorting asks for it many times.
local stockCache = {}

local function MaterialsOnHand(recipe)
	local stock = stockCache[recipe]
	if not stock then
		stock = ns.GetMaterialsOnHand(recipe)
		stockCache[recipe] = stock
	end
	return stock
end

-- "4", "4 +2" when alts' materials would allow two more, "Some" for a partial set.
local function CanMake(recipe)
	local stock = MaterialsOnHand(recipe)
	if stock.craftsAll > 0 then
		local color = stock.crafts > 0 and GREEN_FONT_COLOR or HIGHLIGHT_FONT_COLOR
		local text = color:WrapTextInColorCode(tostring(stock.crafts))
		if stock.craftsAll > stock.crafts then
			text = text .. GRAY_FONT_COLOR:WrapTextInColorCode(" +" .. (stock.craftsAll - stock.crafts))
		end
		return text
	end
	return stock.any and YELLOW_FONT_COLOR:WrapTextInColorCode("Some") or GRAY_FONT_COLOR:WrapTextInColorCode("--")
end

-- Where would you sell it? Wherever it brings the most.
local function Route(row)
	if row.vendorNet and row.vendorNet > (row.auctionNet or 0) then
		return "vendor"
	end
	return "auction"
end

local function Income(row)
	if Route(row) == "vendor" then
		return row.vendorNet, row.vendorProfit
	end
	return row.auctionNet, row.auctionProfit
end

-- A vendor is the only one who makes this worth crafting.
local function NeedsVendor(row)
	return (row.vendorProfit or 0) > 0 and (row.auctionProfit or 0) <= 0
end

local function Margin(row)
	local _, profit = Income(row)
	if profit and row.cost and row.cost > 0 then
		return profit / row.cost
	end
end

-- How many to craft now. Kept per refresh, like the stock above.
local suggestCache = {}

local function Suggestion(row)
	local known = suggestCache[row]
	if known then
		return known.count, known.reason, known.rough
	end
	local net, profit = Income(row)
	local count, reason, rough = ns.Pricing.Suggest({
		profit = profit, net = net, budget = ns.GetBudget(),
		plan = function(crafts)
			return ns.GetResolverFor(row.recipe):Plan(row.recipe, crafts, (ns.GetCounterFor(row.recipe)))
		end,
		vendor = Route(row) == "vendor", speed = row.speed, days = ns.db.options.stockDays,
		stock = select(2, ns.GetHolders(row.itemID, true)), yield = ns.Pricing.Yield(row.recipe), cooldown = row.recipe.cd,
	})
	suggestCache[row] = { count = count, reason = reason, rough = rough }
	return count, reason, rough
end

-- "~" marks a number that rests on a guess about how prices climb.
local function SuggestionText(row)
	local count, _, rough = Suggestion(row)
	return rough and "~" .. count or tostring(count)
end

-- What the ledger says about an item lately, or nil.
local soldCache

local function Sold(row)
	soldCache = soldCache or ns.GetSoldByName(SOLD_DAYS)
	return soldCache[row.name]
end

local function SoldCount(row)
	local item = Sold(row)
	return item and item.sold or 0
end

local function Percent(fraction)
	if not fraction then
		return GRAY_FONT_COLOR:WrapTextInColorCode("--")
	end
	return ("%.0f%%"):format(fraction * 100)
end

-- Columns --------------------------------------------------------------------

-- drop: the order in which columns go when the window is narrow. Without one a
-- column always stays.
local COLUMNS = {
	{ key = "name", learn = true, width = 230, min = 165, label = function() return NAME end, value = function(row) return row.name:lower() end,
		ascending = true },
	{ key = "cost", width = 94, close = true, field = "Cost", label = function() return "Materials" end,
		value = function(row) return row.cost end, ascending = true },
	{ key = "sells", learn = true, width = 100, drop = 6, close = true, field = "Sells", label = function() return "Sells For" end,
		value = function(row) return (Income(row)) end },
	{ key = "profit", learn = true, width = 92, close = true, field = "Profit", label = function() return "Profit" end,
		value = function(row) return select(2, Income(row)) end },
	{ key = "margin", learn = true, width = 84, drop = 5, close = true, field = "Margin", label = function() return "Profit %" end,
		value = function(row) return Margin(row) end },
	{ key = "sold", width = 58, drop = 1, field = "Sold", label = function() return "Sold" end, value = SoldCount },
	{ key = "last", learn = true, width = 96, field = "Last", label = function() return "Sell Speed" end,
		value = function(row) return row.speed and row.speed.rank end },
	{ key = "make", width = 66, drop = 3, field = "Make", label = function() return "Make" end,
		value = function(row) return (Suggestion(row)) end },
	{ key = "onhand", width = 124, drop = 4, field = "OnHand", label = function() return "On Hand" end,
		value = function(row) return (select(2, ns.GetHolders(row.itemID, true))) end },
	{ key = "canmake", width = 86, drop = 2, field = "CanMake", label = function() return "Can Make" end,
		value = function(row)
			-- Yours first, then what alts would add, then having some materials.
			local stock = MaterialsOnHand(row.recipe)
			return stock.crafts + (stock.craftsAll - stock.crafts) / 1e5 + (stock.any and 1e-6 or 0)
		end },
	-- Only while other characters' recipes are listed.
	{ key = "crafter", alts = true, width = 100, drop = 8, field = "Crafter", label = function() return "Crafter" end,
		value = function(row) return (ns.GetCrafterNames(row.recipe.id)) end, ascending = true },
	-- Only on the New Recipes tab.
	{ key = "skill", learn = "only", width = 58, drop = 7, field = "Skill", label = function() return "Skill" end,
		value = function(row) return ns.GetRecipeSources(row.recipe.id).skill end, ascending = true },
	{ key = "price", learn = "only", width = 104, drop = 8, close = true, field = "Price", label = function() return "Recipe Cost" end,
		value = function(row) return ns.GetRecipeSources(row.recipe.id).cost end, ascending = true },
	{ key = "from", learn = "only", width = 190, drop = 9, field = "From", label = function() return "Where to Get It" end,
		value = function(row)
			local best = ns.GetRecipeSources(row.recipe.id).best
			return best and best.short
		end, ascending = true },
}

local function FindColumn(key)
	for _, column in ipairs(COLUMNS) do
		if column.key == key then
			return column
		end
	end
end

-- The main sort. Profit when the column you chose is not on this tab.
local function FirstColumn()
	local column = FindColumn(state.sortKey)
	if column and not column.off then
		return column, state.ascending
	end
	return FindColumn("profit"), false
end

-- The column picked with a right-click, unless it is not on this tab.
local function SecondColumn()
	local second = ns.db.sortSecond
	local column = second and second.key ~= FirstColumn().key and FindColumn(second.key)
	return column and not column.off and column or nil
end

local function CompareRows(a, b)
	local favoriteA, favoriteB = ns.db.favorites[a.itemID] or false, ns.db.favorites[b.itemID] or false
	if favoriteA ~= favoriteB then
		return favoriteA
	end
	local first, firstAscending = FirstColumn()
	local second = SecondColumn()
	local firstA, firstB = first.value(a), first.value(b)
	local order
	if second then
		-- No two profits are exactly the same, so close ones count as equal here.
		-- Otherwise the second column would never get a say.
		if first.close then
			order = ns.Compare(ns.SortBand(firstA), ns.SortBand(firstB), firstAscending)
		else
			order = ns.Compare(firstA, firstB, firstAscending)
		end
		if order == nil then
			order = ns.Compare(second.value(a), second.value(b), ns.db.sortSecond.ascending)
		end
	end
	if order == nil then
		order = ns.Compare(firstA, firstB, firstAscending)
	end
	if order == nil then
		order = ns.Compare(select(2, Income(a)), select(2, Income(b)), false)
	end
	if order == nil then
		return a.recipe.id < b.recipe.id
	end
	return order
end

local function PassesFilters(row)
	local options = ns.db.options
	if state.profession and row.profession.skillLine ~= state.profession then
		return false
	end
	if (row.recipe.learned or false) == (state.tab == TAB_LEARN) then
		return false
	end
	if ns.db.hidden[row.itemID] and not options.showHidden then
		return false
	end
	if state.search ~= "" and not row.name:lower():find(state.search, 1, true) then
		return false
	end
	if options.minProfit > 0 and (select(2, Income(row)) or 0) < options.minProfit then
		return false
	end
	if options.hideRisky and row.risky and Route(row) == "auction" then
		return false
	end
	if options.onlyHaveMaterials and state.tab ~= TAB_LEARN then
		local stock = MaterialsOnHand(row.recipe)
		if (ns.CanCraft(row.recipe.id) and stock.crafts or stock.craftsAll) == 0 then
			return false
		end
	end
	return true
end

-- Tooltips -------------------------------------------------------------------

local function AddMoneyLine(label, copper)
	local text = copper and ns.TooltipMoney(copper) or GRAY_FONT_COLOR:WrapTextInColorCode("--")
	if copper and copper <= -0.5 then
		text = RED_FONT_COLOR:WrapTextInColorCode(text)
	end
	GameTooltip:AddDoubleLine(label, text, 1, 0.82, 0, 1, 1, 1)
end

local DEPOSIT_HOURS = { 2, 8, 24 }

local PLACES = ns.PLACES

local function AddHolderLines(itemID, includeAway)
	for _, holder in ipairs(ns.GetHolders(itemID, includeAway)) do
		local where = {}
		for _, place in ipairs(PLACES) do
			if holder[place[1]] > 0 then
				where[#where + 1] = place[2]:format(holder[place[1]])
			end
		end
		GameTooltip:AddDoubleLine(HolderName(holder), table.concat(where, ", "), 1, 1, 1, 1, 1, 1)
	end
end

local function AddMaterialLines(recipe)
	GameTooltip:AddLine("Materials on hand, for one craft", 1, 0.82, 0)
	for _, reagent in ipairs(MaterialsOnHand(recipe).reagents) do
		local info = ns.GetItem(reagent.id)
		local color = reagent.mine >= reagent.need and GREEN_FONT_COLOR
			or reagent.mine > 0 and YELLOW_FONT_COLOR or GRAY_FONT_COLOR
		local text = color:WrapTextInColorCode(("%d/%d"):format(reagent.mine, reagent.need))
		for _, holder in ipairs(reagent.holders) do
			text = text .. ", " .. holder.count .. " " .. HolderName(holder)
		end
		GameTooltip:AddDoubleLine(info and info.name or "...", text, 1, 1, 1, 1, 1, 1)
	end
end

local function AddSpeedLines(row)
	local speed = row.speed
	if row.bound then
		GameTooltip:AddLine("Binds when picked up, so it cannot be auctioned.", 1, 1, 1, true)
	elseif not speed then
		GameTooltip:AddLine("Sell speed is unknown until you have scanned on three different days, or sold a few yourself.",
			0.6, 0.6, 0.6, true)
	elseif speed.source == "own" then
		GameTooltip:AddLine(("Your last 30 days: %d of %d auctions sold (%d%%), about %.1f a day."):format(
			speed.sold, speed.sold + speed.expired, speed.rate * 100 + 0.5, speed.perDay), 1, 1, 1, true)
	else
		GameTooltip:AddLine(("Estimate: %d listed, and listings drop by about %.1f a day across %d scanned days. "
			.. "Scans cannot tell a sale from a cancelled or expired auction."):format(
			speed.listed, speed.perDay, speed.scans), 1, 1, 1, true)
	end
end

local function AddSourceLines(row)
	local source = ns.GetRecipeSources(row.recipe.id)
	GameTooltip:AddLine("Recipe not known. Where to get it:", 1, 0.82, 0)
	for _, way in ipairs(source.ways) do
		local color = way.usable and HIGHLIGHT_FONT_COLOR or GRAY_FONT_COLOR
		GameTooltip:AddDoubleLine("  " .. color:WrapTextInColorCode(way.title .. (way.kind ~= "own" and " (" .. way.detail .. ")" or "")),
			way.cost and way.cost > 0 and ns.TooltipMoney(way.cost) or " ", 1, 1, 1, 1, 1, 1)
	end
	if #source.ways == 0 then
		GameTooltip:AddLine("  Nobody has recorded it yet.", 0.6, 0.6, 0.6)
	end
end

local function ShowRowTooltip(owner, row)
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	ns.ownTooltip = true
	if row.link then
		GameTooltip:SetHyperlink(row.link)
	else
		GameTooltip:SetItemByID(row.itemID)
	end
	ns.ownTooltip = false
	GameTooltip:AddLine(" ")
	AddMoneyLine("Materials per craft", row.cost)
	if row.missing then
		for _, itemID in ipairs(row.missing) do
			local info = ns.GetItem(itemID)
			GameTooltip:AddLine("No price known for " .. (info and info.name or "a material"), 1, 0.3, 0.3)
		end
	end
	if row.auctionNet then
		local yield, used = ns.Pricing.Yield(row.recipe), ns.db.options.profitDeposit
		local gross = row.auction * yield
		AddMoneyLine("Auction price", gross)
		AddMoneyLine("Auction house cut (5%)", (ns.Pricing.AUCTION_KEEP - 1) * gross)
		for duration, hours in ipairs(DEPOSIT_HOURS) do
			AddMoneyLine(("Deposit, %d hours%s"):format(hours, duration == used and " (in profit)" or ""),
				-ns.GetDeposit(row.itemID, duration) * yield)
		end
		AddMoneyLine(used > 0 and "After cut and deposit" or "After the cut", row.auctionNet)
		if row.typical then
			AddMoneyLine("Usual price each", row.typical)
		end
	end
	AddMoneyLine("Vendor pays", row.vendorNet)
	if NeedsVendor(row) then
		GameTooltip:AddLine("Only profitable because of what a vendor pays.", 1, 0.82, 0, true)
	end
	local margin = Margin(row)
	if margin then
		GameTooltip:AddDoubleLine("Profit as % of materials", Percent(margin), 1, 0.82, 0, 1, 1, 1)
	end
	local rough
	if row.recipe.learned then
		local crafters, count = ns.GetCrafterNames(row.recipe.id)
		if count > 1 or not ns.CanCraft(row.recipe.id) then
			GameTooltip:AddDoubleLine("Crafted by", crafters, 1, 0.82, 0, 1, 1, 1)
		end
		local queued = ns.QueuedCount(row.recipe.id)
		if queued > 0 then
			GameTooltip:AddDoubleLine("In your crafting queue", queued, 1, 0.82, 0, 1, 1, 1)
		end
		local _, reason, guess = Suggestion(row)
		rough = guess
		GameTooltip:AddDoubleLine("Suggested crafts", SuggestionText(row), 1, 0.82, 0, 1, 1, 1)
		GameTooltip:AddLine(reason, 0.6, 0.6, 0.6, true)
	else
		AddSourceLines(row)
	end
	if rough then
		GameTooltip:AddLine("Material prices for this many are a guess. Click Check Prices at the auction house for real ones.", 1, 0.5, 0.25, true)
	end
	AddSpeedLines(row)
	local sold = Sold(row)
	if sold and (sold.sold or 0) > 0 then
		GameTooltip:AddDoubleLine(("Sold in the last %d days"):format(SOLD_DAYS), sold.sold, 1, 0.82, 0, 1, 1, 1)
		AddMoneyLine("Earned from those", sold.profit)
	end
	AddHolderLines(row.itemID, true)
	AddMaterialLines(row.recipe)
	for _, warning in ipairs(row.warnings) do
		GameTooltip:AddLine(warning, 1, 0.5, 0.25, true)
	end
	GameTooltip:Show()
end

local HOW_TEXT = { vendor = "Buy from a vendor", auction = "Buy on the auction house", craft = "Craft it yourself" }

-- How many of a queued material you have between all characters. An asterisk
-- means that some of them are not in your bags: still in the bank, the mail or
-- with someone else.
local function CountText(line)
	local away = line.have > (C_Item.GetItemCount(line.id) or 0)
	local color = away and ORANGE_FONT_COLOR or line.have >= line.need and GREEN_FONT_COLOR or HIGHLIGHT_FONT_COLOR
	return color:WrapTextInColorCode(("%d%s/%d"):format(line.have, away and "*" or "", line.need)), away
end

local function ShowMaterialTooltip(owner, line)
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	ns.ownTooltip = true
	GameTooltip:SetItemByID(line.id)
	ns.ownTooltip = false
	GameTooltip:AddLine(" ")
	if line.step then
		GameTooltip:AddLine(("Craft %d time(s) before the final item. It is cheaper than buying, or you already have what it needs."):format(line.step),
			1, 1, 1, true)
	else
		GameTooltip:AddLine(HOW_TEXT[line.how] or "No price known. Run an Auctionator scan.", 1, 1, 1)
		if line.unit then
			AddMoneyLine(line.how == "auction" and line.count > 1 and "Each, on average" or "Each", line.unit)
		end
		if line.how == "auction" then
			AddMoneyLine("Cheapest listed", ns.AuctionPrice(line.id))
			if line.last and line.count > 0 then
				AddMoneyLine("Most you would pay for one", line.last)
			end
			if line.listed then
				GameTooltip:AddDoubleLine("Listed", line.listed, 1, 0.82, 0, 1, 1, 1)
			end
			if line.short then
				GameTooltip:AddLine("Not enough are listed for this many.", 1, 0.3, 0.3, true)
			end
			local age = ns.GetDepthAge(line.id)
			if age then
				GameTooltip:AddLine(("Prices checked %s ago."):format(SecondsToTime(math.max(60, age), true)), 0.6, 0.6, 0.6, true)
			elseif line.rough then
				GameTooltip:AddLine("A guess: only the cheapest price is known. Click Check Prices at the auction house.", 1, 0.5, 0.25, true)
			end
		end
		if line.estimate then
			GameTooltip:AddLine("Vendor price is a default. Visit a merchant who sells this to confirm it.", 1, 0.5, 0.25, true)
		end
		if line.how == "vendor" then
			local vendor = ns.FindNearestVendor(line.id)
			local where = "No known vendor location yet."
			if vendor then
				-- No distance from inside a dungeon or on another continent.
				where = (vendor.distance < math.huge and "Nearest known: " or "Sold by: ") .. ns.DescribeVendor(vendor)
			end
			GameTooltip:AddLine(where, 1, 1, 1, true)
			if vendor and line.count > 0 then
				GameTooltip:AddLine("Click to mark this vendor.", 0.1, 1, 0.1)
			end
		end
	end
	if line.pooled and select(2, CountText(line)) then
		GameTooltip:AddLine(("%d of the %d you have are in your bags."):format(math.min(line.have, C_Item.GetItemCount(line.id) or 0), line.have),
			1, 0.5, 0.25, true)
	end
	AddHolderLines(line.id, line.pooled)
	GameTooltip:Show()
end

-- Shared pieces --------------------------------------------------------------

local function CreateInset(parent, atlas)
	local inset = CreateFrame("Frame", nil, parent, "InsetFrameTemplate")
	inset.Art = inset:CreateTexture(nil, "BACKGROUND", nil, -4)
	inset.Art:SetAtlas(atlas)
	inset.Art:SetPoint("TOPLEFT", 3, -3)
	inset.Art:SetPoint("BOTTOMRIGHT", -3, 3)
	return inset
end

-- autoHide: no scroll bar while everything fits.
local function CreateList(parent, template, initializer, autoHide)
	local scrollBox = CreateFrame("Frame", nil, parent, "WowScrollBoxList")
	local scrollBar = CreateFrame("EventFrame", nil, parent, "MinimalScrollBar")
	scrollBar:SetPoint("TOPLEFT", scrollBox, "TOPRIGHT", 7, 0)
	scrollBar:SetPoint("BOTTOMLEFT", scrollBox, "BOTTOMRIGHT", 7, 4)
	local view = CreateScrollBoxListLinearView()
	view:SetElementInitializer(template, initializer)
	ScrollUtil.InitScrollBoxListWithScrollBar(scrollBox, scrollBar, view)
	if autoHide then
		scrollBar:SetHideIfUnscrollable(true)
	end
	ScrollUtil.RegisterAlternateRowBehavior(scrollBox, function(row, alternate)
		row.NormalTexture:SetAtlas(alternate and "auctionhouse-rowstripe-1" or "auctionhouse-rowstripe-2")
	end)
	return scrollBox
end

local function Label(parent, font, ...)
	local text = parent:CreateFontString(nil, "ARTWORK")
	text:SetFontObject(FONTS[font])
	text:SetPoint(...)
	return text
end

-- Detail panel ---------------------------------------------------------------

local function LayoutMaterialRow(button)
	for _, key in ipairs({ "Name", "Cost", "Count" }) do
		button[key]:SetFontObject(FONTS.GameFontHighlightSmall)
		button[key]:ClearAllPoints()
	end
	button.Cost:SetWidth(100)
	button.Cost:SetPoint("TOPRIGHT", -4, -4)
	button.Name:SetPoint("TOPLEFT", 30, -4)
	button.Name:SetPoint("RIGHT", button.Cost, "LEFT", -4, 0)
	button.Each = button.Each or button:CreateFontString(nil, "ARTWORK")
	button.Each:SetFontObject(FONTS.GameFontDisableSmall)
	button.Each:SetPoint("BOTTOMRIGHT", -4, 4)
	button.Count:SetPoint("BOTTOMLEFT", 30, 4)
	button.Count:SetPoint("BOTTOMRIGHT", button.Each, "BOTTOMLEFT", -4, 0)
	button.Count:SetWordWrap(false)
	button.laidOut = true
end

local function InitMaterialRow(button, line)
	if not button.laidOut then
		LayoutMaterialRow(button)
	end
	local info = ns.GetItem(line.id)
	button.Icon:SetTexture(info and info.icon or QUESTION_MARK_ICON)
	button.IconBorder:SetVertexColor(QualityColor(info and info.quality))
	button.Each:SetText("")
	if line.step then
		button.Name:SetText("Craft " .. (info and info.name or "..."))
		button.Name:SetTextColor(GRAY_FONT_COLOR:GetRGB())
		button.Count:SetText("x" .. line.step)
		button.Count:SetTextColor(GRAY_FONT_COLOR:GetRGB())
		button.Cost:SetText("")
	else
		button.Name:SetText(info and info.name or "...")
		button.Name:SetTextColor(QualityColor(info and info.quality))
		-- Stock is shown even when it is not being subtracted from the shopping.
		local have = ns.db.options.subtractOwned and line.have or math.min(ns.CountOwned(line.id), line.need)
		local others = 0
		for _, holder in ipairs(ns.GetHolders(line.id)) do
			if not holder.current then
				others = others + holder.count
			end
		end
		local text = line.pooled and CountText(line) or ("%d/%d"):format(have, line.need)
		if others > 0 and not line.pooled then
			text = text .. GRAY_FONT_COLOR:WrapTextInColorCode(" +" .. others)
		end
		if line.count > 0 and line.how == "vendor" then
			text = text .. GRAY_FONT_COLOR:WrapTextInColorCode(" (vendor)")
		end
		button.Count:SetText(text)
		button.Count:SetTextColor((have >= line.need and GREEN_FONT_COLOR or HIGHLIGHT_FONT_COLOR):GetRGB())
		if line.breakdown then
			-- What it is worth, bought or not, and the price of one.
			button.Cost:SetText(Money(line.full))
			if line.full and line.need > 1 then
				button.Each:SetText(Money(line.full / line.need) .. " each")
			end
		else
			button.Cost:SetText(line.count == 0 and "" or Money(line.cost))
		end
	end
	button:SetScript("OnEnter", function(self)
		ShowMaterialTooltip(self, line)
	end)
	button:SetScript("OnLeave", GameTooltip_Hide)
	button:SetScript("OnClick", function()
		if info and info.link and HandleModifiedItemClick(info.link) then
			return
		end
		if line.how == "vendor" and line.count > 0 then
			PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
			ns.MarkVendors({ line })
		end
	end)
end

-- Things to gather first, then things to craft along the way. breakdown: show
-- what each costs in all, rather than what is left to pay.
local function ShowPlan(list, total, plan, breakdown)
	local lines = {}
	for _, line in ipairs(plan.buy) do
		line.breakdown = breakdown
		lines[#lines + 1] = line
	end
	for _, step in ipairs(plan.steps) do
		lines[#lines + 1] = { id = step.recipe.out, step = step.crafts }
	end
	list:SetDataProvider(CreateDataProvider(lines), ScrollBoxConstants.RetainScrollPosition)
	total:SetText((plan.rough and "~" or "") .. Money(plan.total) .. ((plan.missing or plan.short) and "+" or ""))
end

-- What a whole batch earns: income minus everything it uses up.
local function BatchProfit(income, plan)
	return (plan.rough and "~" or "") .. Money(income - plan.total - plan.worth)
end

local function UpdateCheckButton(button)
	local done, total = ns.GetCheckProgress()
	button:SetText(done and ("Checking %d/%d"):format(math.min(done + 1, total), total) or "Check Prices")
	button:SetEnabled(not done and ns.IsAuctionHouseOpen())
end

local function AddCheckTooltip(button, text)
	button:SetMotionScriptsWhileDisabled(true)
	button:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText("Check Prices")
		GameTooltip:AddLine("Looks up how many of each material are listed at each price, so big batches are not underestimated.", 1, 1, 1, true)
		GameTooltip:AddLine(ns.IsAuctionHouseOpen() and text or "Only works at the auction house.", 0.6, 0.6, 0.6, true)
		GameTooltip:Show()
	end)
	button:SetScript("OnLeave", GameTooltip_Hide)
end

-- Asked for each time, because it goes up while you craft.
local function Rank(row)
	for _, profession in ipairs(ns.GetProfessionList()) do
		if profession.skillLine == row.profession.skillLine then
			return profession.rank
		end
	end
end

local function SkillText(row)
	local skill, rank = ns.GetRecipeSources(row.recipe.id).skill, Rank(row)
	if not skill then
		return GRAY_FONT_COLOR:WrapTextInColorCode("--")
	end
	return (rank and rank < skill and RED_FONT_COLOR or HIGHLIGHT_FONT_COLOR):WrapTextInColorCode(tostring(skill))
end

-- New Recipes tab: where to get the selected recipe ---------------------------

local WAY_ICONS = {
	own = "INV_Misc_Bag_08", trainer = "INV_Misc_Book_09", vendor = "INV_Misc_Coin_02", auction = "INV_Hammer_15", quest = "INV_Misc_Note_01",
	drop = "INV_Misc_Bone_HumanSkull_01", world = "INV_Misc_Bag_10", object = "INV_Box_01", game = "INV_Misc_QuestionMark",
}

local function InitWayRow(button, way)
	if not button.laidOut then
		LayoutMaterialRow(button)
	end
	button.Icon:SetTexture("Interface\\Icons\\" .. WAY_ICONS[way.kind])
	button.IconBorder:SetVertexColor(1, 1, 1)
	button.Name:SetText(way.title)
	button.Name:SetTextColor((way.usable and HIGHLIGHT_FONT_COLOR or GRAY_FONT_COLOR):GetRGB())
	button.Count:SetText(way.detail)
	button.Count:SetTextColor(GRAY_FONT_COLOR:GetRGB())
	button.Cost:SetText(way.cost and way.cost > 0 and Money(way.cost) or "")
	button:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		if way.item then
			GameTooltip:SetItemByID(way.item)
			GameTooltip:AddLine(" ")
		else
			GameTooltip:SetText(way.title)
		end
		GameTooltip:AddLine(way.detail, 1, 1, 1, true)
		if way.kind == "auction" then
			GameTooltip:AddLine("Click to search for it at the auction house.", 0.1, 1, 0.1, true)
		elseif way.place then
			GameTooltip:AddLine(ns.DescribeVendor(way.place), 1, 1, 1, true)
			GameTooltip:AddLine("Click to mark on your map.", 0.1, 1, 0.1)
		end
		GameTooltip:Show()
	end)
	button:SetScript("OnLeave", GameTooltip_Hide)
	button:SetScript("OnClick", function()
		local info = way.item and ns.GetItem(way.item)
		if info and info.link and HandleModifiedItemClick(info.link) then
			return
		end
		PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		if way.kind == "auction" then
			ns.SearchItem(way.item)
		elseif way.place then
			ns.MarkPlace(way.place)
		end
	end)
end

local function CreateLearnPart(detail, content)
	local part = CreateFrame("Frame", nil, content)
	part:SetAllPoints()
	detail.LearnPart = part
	Label(part, "GameFontNormal", "TOPLEFT", 14, -215):SetText("Where to get it")
	part.Ways = CreateList(part, "GrubworksMaterialRowTemplate", InitWayRow)
	part.Ways:SetPoint("TOPLEFT", 8, -246)
	part.Ways:SetPoint("BOTTOMRIGHT", -22, 68)
	part.Empty = Label(part, "GameFontHighlightSmall", "TOP", 0, -262)
	part.Empty:SetWidth(DETAIL_WIDTH - 40)
	part.Empty:SetText("Nobody has recorded where this comes from yet.")
	Label(part, "GameFontNormal", "BOTTOMLEFT", 14, 40):SetText("Cheapest price")
	part.Price = Label(part, "GameFontHighlight", "BOTTOMRIGHT", -14, 40)
	Label(part, "GameFontNormal", "BOTTOMLEFT", 14, 16):SetText("Pays for itself after")
	part.Payback = Label(part, "GameFontHighlight", "BOTTOMRIGHT", -14, 16)
end

local function UpdateLearnPart(row)
	local part, source = frame.Detail.LearnPart, ns.GetRecipeSources(row.recipe.id)
	part.Ways:SetDataProvider(CreateDataProvider(source.ways), ScrollBoxConstants.RetainScrollPosition)
	part.Empty:SetShown(#source.ways == 0)
	part.Price:SetText(source.cost == 0 and "Owned" or Money(source.cost))
	local _, profit = Income(row)
	local text = Money(nil)
	if source.cost and profit then
		local crafts = math.ceil(source.cost / math.max(profit, 0.01))
		text = profit <= 0 and "Never" or crafts > 9999 and "10000+ crafts" or crafts <= 1 and "1 craft" or crafts .. " crafts"
	end
	part.Payback:SetText(text)
end

local function ShopLabel()
	return ns.IsAuctionHouseOpen() and "Search Materials" or "Save Shopping List"
end

local function UpdateDetail()
	local detail, row = frame.Detail, state.selected
	detail.Content:SetShown(row ~= nil)
	detail.Hint:SetShown(row == nil)
	if not row then
		return
	end

	detail.Icon:SetTexture(row.icon)
	detail.IconBorder:SetVertexColor(QualityColor(row.quality))
	detail.Name:SetText(row.name)
	detail.Name:SetTextColor(QualityColor(row.quality))
	detail.Star:SetNormalAtlas(ns.db.favorites[row.itemID] and "auctionhouse-icon-favorite" or "auctionhouse-icon-favorite-off")
	local recipe, made = row.recipe, ""
	if (recipe.max or 1) > 1 then
		made = recipe.min == recipe.max and (", makes %d"):format(recipe.max)
			or (", makes %d-%d"):format(recipe.min, recipe.max)
	end
	local mine = ns.CanCraft(recipe.id)
	detail.Source:SetText(row.profession.name .. made .. (not recipe.learned and RED_FONT_COLOR:WrapTextInColorCode(" (not learned)")
		or not mine and " (" .. ns.GetCrafterNames(recipe.id) .. ")" or ""))

	local learning = state.tab == TAB_LEARN and not recipe.learned
	detail.CraftPart:SetShown(not learning)
	detail.LearnPart:SetShown(learning)
	detail.AuctionValue:SetText(row.bound and "Soulbound" or Money(row.auctionProfit))
	detail.VendorValue:SetText(Money(row.vendorProfit))
	detail.SpeedValue:SetText(Speed(row.speed))
	detail.OnHandValue:SetText(OnHand(row.itemID))
	detail.SuggestedLabel:SetText(learning and "Skill needed" or "Suggested crafts")
	if learning then
		local rank = Rank(row)
		detail.SuggestedValue:SetText(SkillText(row) .. (rank and GRAY_FONT_COLOR:WrapTextInColorCode((" (you: %d)"):format(rank)) or ""))
		UpdateLearnPart(row)
		return
	end
	detail.SuggestedValue:SetText(SuggestionText(row))
	if state.resuggest then -- prices were just checked
		state.resuggest = nil
		state.crafts = math.max(1, (Suggestion(row)))
		detail.Crafts:SetValue(state.crafts)
	end

	local plan, income = ns.GetPlan(recipe, state.crafts), Income(row)
	ShowPlan(detail.Materials, detail.TotalValue, plan, true)
	detail.CostValue:SetText((plan.rough and "~" or "") .. Money(plan.total + plan.worth) .. ((plan.partial or plan.short) and "+" or ""))
	detail.BatchValue:SetText(income and not plan.missing and BatchProfit(income * state.crafts, plan) or Money(nil))
	UpdateCheckButton(detail.Check)
	detail.Shop:SetText(ShopLabel())
	detail.Open:SetEnabled(mine)
	local queued = ns.QueuedCount(recipe.id)
	detail.Queue:SetText(queued > 0 and ("Add to Queue (%d)"):format(queued) or "Add to Queue")
	detail.Queue:SetEnabled(recipe.learned)
end

-- Item counts changed, or the auction house opened or closed.
ns.RefreshOwned = ns.Debounce(0.1, function()
	ns.RefreshWindow()
	ns.RefreshMerchant()
	ns.RefreshMini()
end)

local function CreateCheck(parent, label, option, ...)
	local check = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
	check:SetSize(26, 26)
	check.Text:SetFontObject(FONTS.GameFontNormalSmall)
	check:SetPoint(...)
	check.Text:SetText(label)
	check:SetScript("OnShow", function(self)
		self:SetChecked(ns.db.options[option])
	end)
	check:SetScript("OnClick", function(self)
		ns.db.options[option] = self:GetChecked()
		PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		ns.Invalidate()
	end)
	check:SetChecked(ns.db.options[option])
	return check
end

local function ToggleFavorite(row)
	ns.db.favorites[row.itemID] = not ns.db.favorites[row.itemID] or nil
	ns.RefreshWindow()
end

local function CreateDetail()
	local detail = CreateInset(frame, "auctionhouse-background-sell-left")
	detail:SetPoint("TOPRIGHT", -6, -60)
	detail:SetPoint("BOTTOMLEFT", frame.Floor, "TOPRIGHT", -6 - DETAIL_WIDTH, 0)
	frame.Detail = detail

	detail.Hint = Label(detail, "GameFontNormal", "CENTER")
	detail.Hint:SetWidth(DETAIL_WIDTH - 60)
	detail.Hint:SetText("Select a recipe to see its materials.")

	local content = CreateFrame("Frame", nil, detail)
	content:SetAllPoints()
	detail.Content = content

	local iconButton = CreateFrame("Button", nil, content)
	iconButton:SetSize(48, 48)
	iconButton:SetPoint("TOPLEFT", 12, -12)
	iconButton:SetScript("OnEnter", function(self)
		ShowRowTooltip(self, state.selected)
	end)
	iconButton:SetScript("OnLeave", GameTooltip_Hide)
	iconButton:SetScript("OnClick", function()
		if state.selected.link then
			HandleModifiedItemClick(state.selected.link)
		end
	end)
	detail.Icon = iconButton:CreateTexture(nil, "ARTWORK")
	detail.Icon:SetAllPoints()
	detail.IconBorder = iconButton:CreateTexture(nil, "OVERLAY")
	detail.IconBorder:SetAtlas("auctionhouse-itemicon-border-white")
	detail.IconBorder:SetAllPoints()

	detail.Name = Label(content, "GameFontNormal", "TOPLEFT", iconButton, "TOPRIGHT", 8, -2)
	detail.Name:SetPoint("RIGHT", -36, 0)
	detail.Name:SetJustifyH("LEFT")
	detail.Name:SetMaxLines(2)
	detail.Star = CreateFrame("Button", nil, content)
	detail.Star:SetSize(20, 20)
	detail.Star:SetPoint("TOPRIGHT", -12, -12)
	detail.Star:SetHighlightAtlas("auctionhouse-icon-favorite-off", "ADD")
	detail.Star:SetScript("OnClick", function()
		PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		ToggleFavorite(state.selected)
	end)
	detail.Star:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText("Favorite")
		GameTooltip:AddLine("Favorites stay at the top of the list, however it is sorted.", 1, 1, 1, true)
		GameTooltip:Show()
	end)
	detail.Star:SetScript("OnLeave", GameTooltip_Hide)
	detail.Source = Label(content, "GameFontHighlightSmall", "TOPLEFT", detail.Name, "BOTTOMLEFT", 0, -3)

	local function ValueLine(text, y)
		Label(content, "GameFontNormalSmall", "TOPLEFT", 14, y):SetText(text)
		return Label(content, "GameFontHighlightSmall", "TOPRIGHT", -14, y)
	end
	detail.AuctionValue = ValueLine("Auction profit per craft", -84)
	detail.VendorValue = ValueLine("Vendor profit per craft", -106)
	detail.SpeedValue = ValueLine("Sell speed", -128)
	detail.OnHandValue = ValueLine("On hand", -150)
	detail.SuggestedLabel = Label(content, "GameFontNormalSmall", "TOPLEFT", 14, -172)
	detail.SuggestedValue = Label(content, "GameFontHighlightSmall", "TOPRIGHT", -14, -172)

	local divider = content:CreateTexture(nil, "ARTWORK")
	divider:SetAtlas("Options_HorizontalDivider")
	divider:SetPoint("TOPLEFT", 12, -200)
	divider:SetPoint("TOPRIGHT", -12, -200)
	divider:SetHeight(1)

	CreateLearnPart(detail, content)
	local craftPart = CreateFrame("Frame", nil, content)
	craftPart:SetAllPoints()
	detail.CraftPart = craftPart

	Label(craftPart, "GameFontNormal", "TOPLEFT", 14, -215):SetText("Number of crafts")
	local crafts = CreateFrame("EditBox", nil, craftPart, "NumericInputSpinnerTemplate")
	crafts:SetPoint("TOPRIGHT", -38, -213)
	crafts:SetMinMaxValues(1, MAX_CRAFTS)
	crafts:SetValue(1)
	crafts:SetOnValueChangedCallback(function(_, value)
		state.crafts = Clamp(value or 1, 1, MAX_CRAFTS)
		if state.selected then
			UpdateDetail()
		end
	end)
	detail.Crafts = crafts

	detail.Materials = CreateList(craftPart, "GrubworksMaterialRowTemplate", InitMaterialRow)
	detail.Materials:SetPoint("TOPLEFT", 8, -246)
	detail.Materials:SetPoint("BOTTOMRIGHT", -22, 209)

	Label(craftPart, "GameFontNormal", "BOTTOMLEFT", 14, 183):SetText("Crafting cost")
	detail.CostValue = Label(craftPart, "GameFontHighlight", "BOTTOMRIGHT", -14, 183)
	Label(craftPart, "GameFontNormal", "BOTTOMLEFT", 14, 159):SetText("Still to buy")
	detail.TotalValue = Label(craftPart, "GameFontHighlight", "BOTTOMRIGHT", -14, 159)
	Label(craftPart, "GameFontNormal", "BOTTOMLEFT", 14, 135):SetText("Profit for all")
	detail.BatchValue = Label(craftPart, "GameFontHighlight", "BOTTOMRIGHT", -14, 135)

	CreateCheck(craftPart, "Subtract items I already have", "subtractOwned", "BOTTOMLEFT", 10, 103)
	CreateCheck(craftPart, "Craft materials when cheaper", "useCrafting", "BOTTOMLEFT", 10, 77)

	detail.Shop = CreateFrame("Button", nil, craftPart, "UIPanelButtonTemplate")
	StyleButton(detail.Shop)
	detail.Shop:SetSize(186, 28)
	detail.Shop:SetPoint("BOTTOMLEFT", 10, 11)
	detail.Shop:SetScript("OnClick", function()
		PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		ns.ShopForPlan(ns.GetPlan(state.selected.recipe, state.crafts), ("%dx %s"):format(state.crafts, state.selected.name))
	end)

	detail.Queue = CreateFrame("Button", nil, craftPart, "UIPanelButtonTemplate")
	StyleButton(detail.Queue)
	detail.Queue:SetSize(186, 28)
	detail.Queue:SetPoint("BOTTOMLEFT", 10, 44)
	detail.Queue:SetScript("OnClick", function()
		PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		ns.QueueAdd(state.selected.recipe.id, state.crafts)
	end)

	detail.Check = CreateFrame("Button", nil, craftPart, "UIPanelButtonTemplate")
	StyleButton(detail.Check)
	detail.Check:SetSize(126, 28)
	detail.Check:SetPoint("BOTTOMRIGHT", -10, 44)
	detail.Check:SetScript("OnClick", function()
		PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		local recipes, recipe = { state.selected.recipe }, state.selected.recipe
		if IsShiftKeyDown() then
			frame.Rows:GetDataProvider():ForEach(function(row)
				recipes[#recipes + 1] = row.recipe
			end)
		end
		ns.CheckPrices(recipes, function()
			state.resuggest = state.selected ~= nil and state.selected.recipe.id == recipe.id or nil
		end)
	end)
	AddCheckTooltip(detail.Check, "Checks this recipe. Shift-click to check every recipe in the list, which takes about a second per material.")

	detail.Open = CreateFrame("Button", nil, craftPart, "UIPanelButtonTemplate")
	StyleButton(detail.Open)
	detail.Open:SetSize(126, 28)
	detail.Open:SetPoint("BOTTOMRIGHT", -10, 11)
	detail.Open:SetText("Open Recipe")
	detail.Open:SetScript("OnClick", function()
		C_TradeSkillUI.OpenRecipe(state.selected.recipe.id)
	end)
end

-- Recipe list ----------------------------------------------------------------

local function UpdateHighlights()
	frame.Rows:ForEachFrame(function(button, row)
		button.SelectedHighlight:SetShown(state.selected ~= nil and row.recipe.id == state.selected.recipe.id)
	end)
end

local function SelectRow(row)
	if not state.selected or state.selected.recipe.id ~= row.recipe.id then
		state.crafts = math.max(1, (Suggestion(row)))
		frame.Detail.Crafts:SetValue(state.crafts)
	end
	state.selected = row
	UpdateHighlights()
	UpdateDetail()
end

local function SetHidden(row, hidden)
	ns.db.hidden[row.itemID] = hidden or nil
	if hidden and not ns.db.options.showHidden and state.selected and state.selected.itemID == row.itemID then
		state.selected = nil
	end
	ns.RefreshWindow()
end

local function ShowRowMenu(button, row)
	MenuUtil.CreateContextMenu(button, function(_, root)
		root:CreateTitle(row.name)
		if row.recipe.learned then
			root:CreateButton("Add 1 to crafting queue", function()
				ns.QueueAdd(row.recipe.id, 1)
			end)
			local suggested = Suggestion(row)
			if suggested > 1 then
				root:CreateButton(("Add %d to crafting queue (suggested)"):format(suggested), function()
					ns.QueueAdd(row.recipe.id, suggested)
				end)
			end
		end
		root:CreateButton(ns.db.favorites[row.itemID] and "Remove from favorites" or "Add to favorites", function()
			ToggleFavorite(row)
		end)
		local ticking = ns.IsInTicker(row.itemID)
		root:CreateButton(ticking and "Remove from price ticker" or "Add to price ticker", function()
			ns.SetInTicker(row.itemID, not ticking)
		end)
		if ns.db.hidden[row.itemID] then
			root:CreateButton("Stop hiding", function()
				SetHidden(row, false)
			end)
		else
			root:CreateButton("Hide from list", function()
				SetHidden(row, true)
			end)
		end
	end)
end

local function LayoutRow(button)
	button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	for _, column in ipairs(COLUMNS) do
		if column.field then
			local text = button[column.field]
			-- Template regions with no anchors fill the whole row by default.
			text:SetFontObject(FONTS.GameFontHighlightSmall)
			text:ClearAllPoints()
			text:SetWidth(column.actual - 10)
			text:SetPoint("LEFT", button, "LEFT", column.x, 0)
			text:SetShown(column.shown)
		end
	end
	button.Name:SetFontObject(FONTS.GameFontHighlightSmall)
	button.Name:SetWidth(COLUMNS[1].actual - 52)
	if not button.Star then
		button.Star = button:CreateTexture(nil, "OVERLAY", nil, 2)
		button.Star:SetAtlas("auctionhouse-icon-favorite")
		button.Star:SetSize(14, 14)
		button.Star:SetPoint("CENTER", button.Icon, "TOPLEFT", 2, -2)
	end
	if not button.Queued then
		button.Queued = button:CreateFontString(nil, "ARTWORK")
		button.QueuedTint = button:CreateTexture(nil, "OVERLAY", nil, -1)
		button.QueuedTint:SetAtlas("auctionhouse-ui-row-select")
		button.QueuedTint:SetAllPoints()
		button.QueuedTint:SetBlendMode("ADD")
		button.QueuedTint:SetDesaturated(true)
		button.QueuedTint:SetVertexColor(1, 0.82, 0, 0.12)
		button.QueuedBar = button:CreateTexture(nil, "OVERLAY")
		button.QueuedBar:SetPoint("TOPLEFT")
		button.QueuedBar:SetPoint("BOTTOMLEFT")
		button.QueuedBar:SetWidth(3)
		button.QueuedBar:SetColorTexture(1, 0.82, 0, 0.9)
	end
	button.Queued:SetFontObject(FONTS.GameFontHighlightSmall)
	button.Queued:SetTextColor(NORMAL_FONT_COLOR:GetRGB()) -- the font brings its own color
	button.Queued:ClearAllPoints()
	button.Queued:SetPoint("RIGHT", button, "LEFT", COLUMNS[1].actual - 24, 0)
	button.Warning:ClearAllPoints()
	button.Warning:SetSize(18, 18)
	button.Warning:SetPoint("LEFT", button, "LEFT", COLUMNS[1].actual - 20, 0)
	button.layout = layoutVersion
end

local function InitLearnFields(button, row)
	local source = ns.GetRecipeSources(row.recipe.id)
	button.Skill:SetText(SkillText(row))
	button.Price:SetText(source.cost == 0 and GREEN_FONT_COLOR:WrapTextInColorCode("Owned") or Money(source.cost))
	local text = source.best and source.best.short or GRAY_FONT_COLOR:WrapTextInColorCode(#source.ways > 0 and "Other faction" or "Unknown")
	local more = 0
	for _, way in ipairs(source.ways) do
		more = more + (way.usable and way ~= source.best and 1 or 0)
	end
	button.From:SetText(more > 0 and text .. GRAY_FONT_COLOR:WrapTextInColorCode(" +" .. more) or text)
end

-- Why a row has an exclamation mark or a coin, on its own instead of at the end
-- of the full tooltip.
local function ShowMarkTooltip(mark)
	local row = mark.row
	GameTooltip:SetOwner(mark, "ANCHOR_RIGHT")
	if NeedsVendor(row) then
		GameTooltip:SetText("Only a vendor makes this profitable")
		AddMoneyLine("Profit from a vendor", row.vendorProfit)
		AddMoneyLine("Profit on the auction house", row.auctionProfit)
	else
		GameTooltip:SetText(row.risky and "Be careful with this price" or "Good to know")
	end
	for _, warning in ipairs(row.warnings) do
		GameTooltip:AddLine(warning, 1, 0.5, 0.25, true)
	end
	if row.risky then
		GameTooltip:AddLine(" ")
		AddMoneyLine("Price now", row.auction)
		AddMoneyLine("Usual price", row.typical)
		if row.listed then
			GameTooltip:AddDoubleLine("Listed", row.listed, 1, 0.82, 0, 1, 1, 1)
		end
	end
	GameTooltip:Show()
end

-- Only takes hovering: clicks still go to the row underneath.
local function CreateMark(button)
	local mark = CreateFrame("Frame", nil, button)
	mark:SetPoint("TOPLEFT", button.Warning, -3, 3)
	mark:SetPoint("BOTTOMRIGHT", button.Warning, 3, -3)
	mark:EnableMouse(true)
	mark:SetMouseClickEnabled(false)
	mark:SetScript("OnEnter", ShowMarkTooltip)
	mark:SetScript("OnLeave", GameTooltip_Hide)
	return mark
end

local function InitRecipeRow(button, row)
	if button.layout ~= layoutVersion then
		LayoutRow(button)
	end
	local income, profit = Income(row)
	button.Icon:SetTexture(row.icon)
	button.IconBorder:SetVertexColor(QualityColor(row.quality))
	button.Name:SetText(row.name)
	button.Name:SetTextColor(QualityColor(row.quality))
	-- Already in the crafting queue: a gold edge, and how many.
	local queued = state.tab == TAB_CRAFTS and ns.QueuedCount(row.recipe.id) or 0
	button.Queued:SetText(queued > 0 and "x" .. queued or "")
	button.QueuedTint:SetShown(queued > 0)
	button.QueuedBar:SetShown(queued > 0)
	button.Name:SetWidth(COLUMNS[1].actual - 52 - (queued > 0 and button.Queued:GetStringWidth() + 4 or 0))
	button.Cost:SetText(Money(row.cost))
	button.Sells:SetText(Money(income))
	button.Profit:SetText(Money(profit))
	button.Profit:SetTextColor((profit and profit > 0 and GREEN_FONT_COLOR or HIGHLIGHT_FONT_COLOR):GetRGB())
	button.Margin:SetText(Percent(Margin(row)))
	button.Margin:SetTextColor((profit and profit > 0 and GREEN_FONT_COLOR or HIGHLIGHT_FONT_COLOR):GetRGB())
	if Route(row) == "vendor" then
		button.Last:SetText("Vendor")
	else
		button.Last:SetText(Speed(row.speed))
	end
	button.Star:SetShown(ns.db.favorites[row.itemID] == true)
	if state.tab == TAB_LEARN then
		InitLearnFields(button, row)
	else
		local suggested = Suggestion(row)
		button.Make:SetText(SuggestionText(row))
		button.Make:SetTextColor((suggested > 0 and HIGHLIGHT_FONT_COLOR or GRAY_FONT_COLOR):GetRGB())
		local sold = Sold(row)
		if sold and (sold.sold or 0) > 0 then
			button.Sold:SetText(sold.sold)
			button.Sold:SetTextColor((sold.profit > 0 and GREEN_FONT_COLOR or RED_FONT_COLOR):GetRGB())
		else
			button.Sold:SetText("--")
			button.Sold:SetTextColor(GRAY_FONT_COLOR:GetRGB())
		end
		button.Crafter:SetText((ns.GetCrafterNames(row.recipe.id)))
		button.OnHand:SetText(OnHand(row.itemID))
		button.CanMake:SetText(CanMake(row.recipe))
	end
	-- A coin when only the vendor makes it profitable, a warning when the price is doubtful.
	local coin = NeedsVendor(row)
	button.Warning:SetTexture(coin and COIN_ICON or "Interface\\DialogFrame\\UI-Dialog-Icon-AlertNew")
	button.Warning:SetShown(coin or #row.warnings > 0 and Route(row) == "auction")
	button.Mark = button.Mark or CreateMark(button)
	button.Mark.row = row
	button.Mark:SetShown(button.Warning:IsShown())
	button.SelectedHighlight:SetShown(state.selected ~= nil and row.recipe.id == state.selected.recipe.id)
	button:SetScript("OnEnter", function(self)
		ShowRowTooltip(self, row)
	end)
	button:SetScript("OnLeave", GameTooltip_Hide)
	button:SetAlpha(ns.db.hidden[row.itemID] and 0.5 or 1)
	button:SetScript("OnClick", function(self, mouseButton)
		if mouseButton == "RightButton" then
			GameTooltip:Hide()
			ShowRowMenu(self, row)
			return
		end
		if row.link and HandleModifiedItemClick(row.link) then
			return
		end
		PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		SelectRow(row)
	end)
end

local function UpdateHeaders()
	local first, firstAscending = FirstColumn()
	local second = SecondColumn()
	for index, header in ipairs(frame.Headers) do
		local column = COLUMNS[index]
		local isFirst, isSecond = column == first, column == second
		local ascending = firstAscending
		if isSecond then
			ascending = ns.db.sortSecond.ascending
		end
		header:SetText(column.label())
		header.Arrow:SetShown(isFirst or isSecond)
		header.Arrow:SetAlpha(isFirst and 1 or 0.45)
		header.Arrow:SetTexCoord(0, 1, ascending and 1 or 0, ascending and 0 or 1)
	end
end

local function SortBy(column)
	if FirstColumn() == column then
		state.sortKey, state.ascending = column.key, not select(2, FirstColumn())
	else
		state.sortKey, state.ascending = column.key, column.ascending or false
		if ns.db.sortSecond and ns.db.sortSecond.key == column.key then
			ns.db.sortSecond = nil
		end
	end
	ns.db.sortFirst = { key = state.sortKey, ascending = state.ascending }
end

-- Right-click: on, then the other way around, then off.
local function SortSecondBy(column)
	local second, usual = ns.db.sortSecond, column.ascending or false
	if column == FirstColumn() then
		return
	elseif not second or second.key ~= column.key then
		ns.db.sortSecond = { key = column.key, ascending = usual }
	elseif second.ascending == usual then
		second.ascending = not usual
	else
		ns.db.sortSecond = nil
	end
end

local function ShowHeaderTooltip(header, column)
	GameTooltip:SetOwner(header, "ANCHOR_TOP")
	GameTooltip:SetText(column.label())
	GameTooltip:AddLine("Click to sort by this.", 1, 1, 1)
	if column ~= FirstColumn() then
		GameTooltip:AddLine("Right-click to sort by this second. Again to reverse it, and once more to turn it off.", 1, 1, 1, true)
	end
	GameTooltip:Show()
end

local function CreateRecipeList()
	local list = CreateInset(frame, "auctionhouse-background-index")
	list:SetPoint("TOPLEFT", 4, -79)
	list:SetPoint("BOTTOMRIGHT", frame.Floor, "TOPRIGHT", -DETAIL_WIDTH - 30, 0)
	frame.List = list

	frame.Headers = {}
	for index, column in ipairs(COLUMNS) do
		local header = CreateFrame("Button", nil, frame, "ColumnDisplayButtonShortTemplate")
		header:SetSize(column.width, 19)
		header:SetNormalFontObject(FONTS.GameFontHighlightSmall)
		header.Arrow = header:CreateTexture(nil, "OVERLAY")
		header.Arrow:SetAtlas("auctionhouse-ui-sortarrow", true)
		header.Arrow:SetPoint("LEFT", header.Text, "RIGHT", 3, 0)
		header:RegisterForClicks("LeftButtonUp", "RightButtonUp")
		header:SetScript("OnClick", function(self, mouseButton)
			if mouseButton == "RightButton" then
				SortSecondBy(column)
			else
				SortBy(column)
			end
			PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
			ns.RefreshWindow()
			ShowHeaderTooltip(self, column)
		end)
		header:SetScript("OnEnter", function(self)
			ShowHeaderTooltip(self, column)
		end)
		header:SetScript("OnLeave", GameTooltip_Hide)
		frame.Headers[index] = header
	end

	frame.Rows = CreateList(list, "GrubworksRecipeRowTemplate", InitRecipeRow)
	frame.Rows:SetPoint("TOPLEFT", 4, -5)
	frame.Rows:SetPoint("BOTTOMRIGHT", -4, 4)

	frame.Empty = Label(list, "GameFontNormal", "TOP", 0, -60)
	frame.OpenProfession = CreateFrame("Button", nil, list, "UIPanelButtonTemplate")
	StyleButton(frame.OpenProfession)
	frame.OpenProfession:SetSize(240, 28)
	frame.OpenProfession:SetPoint("TOP", frame.Empty, "BOTTOM", 0, -12)
	frame.OpenProfession:SetScript("OnClick", function(self)
		if self.skillLine then
			C_TradeSkillUI.OpenTradeSkill(self.skillLine)
		else
			ns.ToggleAlts()
		end
	end)
end

-- Crafting queue -------------------------------------------------------------

local QUEUE_COLUMNS = {
	{ label = NAME, width = 280, min = 165 }, { label = "Crafts", width = 110 },
	{ label = "Status", width = 190, drop = 1 }, { label = "Cost", width = 112 }, { label = "Profit", width = 112, drop = 2 },
	{ label = "", width = 40 },
}

StaticPopupDialogs.GRUBWORKS_CLEAR_QUEUE = {
	text = "Remove everything from the crafting queue?",
	button1 = YES,
	button2 = NO,
	OnAccept = function()
		ns.QueueClear()
	end,
	timeout = 0,
	whileDead = 1,
	hideOnEscape = 1,
}

local function CreateQueueRowButtons(button)
	local function Small(texture)
		local small = CreateFrame("Button", nil, button)
		small:SetSize(18, 18)
		if texture then
			small:SetNormalTexture("Interface\\Buttons\\UI-" .. texture .. "Button-Up")
			small:SetHighlightTexture("Interface\\Buttons\\UI-PlusButton-Hilight", "ADD")
		end
		return small
	end
	button.Less = Small("Minus")
	button.More = Small("Plus")
	button.Expand = Small()
	button.Expand:SetPoint("LEFT", 3, 0)
	button.Remove = Small()
	button.Remove:SetNormalAtlas("common-icon-redx")
end

local STEP_INDENT = 22

local function LayoutQueueRow(button)
	if not button.Less then
		CreateQueueRowButtons(button)
	end
	button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	button:RegisterForDrag("LeftButton")
	local _, crafts, status, cost, profit, remove = unpack(QUEUE_COLUMNS)
	for _, key in ipairs({ "Crafts", "Status", "Cost", "Profit" }) do
		button[key]:SetFontObject(FONTS.GameFontHighlightSmall)
		button[key]:ClearAllPoints()
	end
	button.Name:SetFontObject(FONTS.GameFontHighlightSmall)

	local middle = crafts.x + crafts.actual / 2
	button.Crafts:SetWidth(50)
	button.Crafts:SetPoint("CENTER", button, "LEFT", middle, 0)
	button.Less:ClearAllPoints()
	button.Less:SetPoint("CENTER", button, "LEFT", middle - 40, 0)
	button.More:ClearAllPoints()
	button.More:SetPoint("CENTER", button, "LEFT", middle + 40, 0)
	button.Status:SetWidth(status.actual - 10)
	button.Status:SetPoint("LEFT", status.x + 8, 0)
	button.Status:SetShown(status.shown)
	button.Cost:SetWidth(cost.actual - 10)
	button.Cost:SetPoint("LEFT", cost.x, 0)
	button.Profit:SetWidth(profit.actual - 10)
	button.Profit:SetPoint("LEFT", profit.x, 0)
	button.Profit:SetShown(profit.shown)
	button.Remove:ClearAllPoints()
	button.Remove:SetPoint("CENTER", button, "LEFT", remove.x + remove.actual / 2, 0)
	button.layout = layoutVersion
end

-- Also for recipes that only another character knows.
local function FindRow(recipeID)
	if ns.CanCraft(recipeID) then
		for _, row in ipairs(ns.GetRows()) do
			if row.recipe.id == recipeID then
				return row
			end
		end
	end
	local recipe = ns.GetRecipe(recipeID)
	return recipe and ns.GetKnownRow(recipe)
end

local function BestIncome(row)
	if (row.vendorNet or 0) > (row.auctionNet or 0) then
		return row.vendorNet
	end
	return row.auctionNet or 0
end

local function BestProfit(row)
	if row.auctionProfit and row.vendorProfit then
		return math.max(row.auctionProfit, row.vendorProfit)
	end
	return row.auctionProfit or row.vendorProfit
end

local ProfessionName

-- What a click on this row would do right now.
local function AddCraftHint(recipeID, craft, isStepRow)
	if not ns.CanCraft(recipeID) then
		GameTooltip:AddLine("Log in to " .. ns.GetCrafterNames(recipeID) .. " to craft this.", 1, 0.5, 0.25, true)
	elseif ns.IsCrafting() then
		GameTooltip:AddLine("Already crafting.", 0.6, 0.6, 0.6)
	elseif not craft then
		GameTooltip:AddLine("Cannot be crafted yet: materials are missing or not in your bags.", 1, 0.3, 0.3, true)
	elseif not craft.open then
		GameTooltip:AddLine(("Click to open %s, then click again to craft."):format(ProfessionName(craft.skillLine)), 0.1, 1, 0.1, true)
	elseif craft.step and not isStepRow then
		local info = ns.GetItem(craft.recipe.out)
		GameTooltip:AddLine(("Click to craft a component first: %dx %s."):format(craft.crafts, info and info.name or craft.recipe.name),
			0.1, 1, 0.1, true)
	else
		GameTooltip:AddLine(("Click to craft %d now."):format(craft.crafts), 0.1, 1, 0.1)
	end
end

-- Dragging queued items ------------------------------------------------------

-- Works with recipe IDs, not rows, because the list is rebuilt whenever your
-- bags change, also in the middle of a drag.
local drag = CreateFrame("Frame")
drag:Hide()

local function DropTarget()
	local _, cursorY = GetCursorPosition()
	local target
	frame.QueueRows:ForEachFrame(function(button, data)
		if data.group == drag.group and data.row and button:IsMouseOver() then
			local _, centerY = button:GetCenter()
			local below = cursorY / button:GetEffectiveScale() < centerY
			-- Components belong to their item, so dropping among them means after it.
			target = { id = data.row.recipe.id, after = data.step ~= nil or below, button = button, below = below }
		end
	end)
	return target and target.id ~= drag.recipeID and target or nil
end

drag:SetScript("OnUpdate", function(self)
	local target = frame.QueueRows:IsVisible() and DropTarget() or nil
	if IsMouseButtonDown("LeftButton") and frame.QueueRows:IsVisible() then
		frame.DropLine:SetShown(target ~= nil)
		if target then
			local edge = target.below and "BOTTOM" or "TOP"
			frame.DropLine:ClearAllPoints()
			frame.DropLine:SetPoint("LEFT", target.button, edge .. "LEFT")
			frame.DropLine:SetPoint("RIGHT", target.button, edge .. "RIGHT")
		end
		return
	end
	local recipeID = self.recipeID
	self.recipeID = nil
	self:Hide()
	frame.DropLine:Hide()
	if target then
		PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		ns.QueueMoveNextTo(recipeID, target.id, target.after)
	end
	ns.RefreshOwned()
end)

-- group: whose items these are. Things stay with the character that crafts them.
local function StartDrag(button, recipeID, group)
	GameTooltip:Hide()
	drag.recipeID, drag.group = recipeID, group
	drag:Show()
	button:SetAlpha(0.5)
end

local function StatusText(ready, count, nothingToBuy)
	if ready >= count then
		return GREEN_FONT_COLOR:WrapTextInColorCode("Ready")
	elseif ready > 0 then
		return YELLOW_FONT_COLOR:WrapTextInColorCode(("%d of %d ready"):format(ready, count))
	elseif nothingToBuy then
		return YELLOW_FONT_COLOR:WrapTextInColorCode("Craft components")
	end
	return GRAY_FONT_COLOR:WrapTextInColorCode("Missing materials")
end

-- recipeID: queued, or a component of something queued. brief: for the small
-- window. guid: the character it is listed under, if that is another one.
local function QueueStatus(recipeID, count, nothingToBuy, brief, guid)
	local recipe, skillLine = ns.GetRecipe(recipeID)
	local ready
	local wait = recipe.cd and (guid or ns.CanCraft(recipeID)) and ns.GetCooldownWait(recipeID, not ns.CanCraft(recipeID) and guid or nil) or 0
	if wait > 0 then
		return YELLOW_FONT_COLOR:WrapTextInColorCode((brief and "" or "Cooldown: ") .. ns.FormatWait(wait))
	elseif ns.CanCraft(recipeID) then
		ready = math.min(count, ns.CountReady(recipe, skillLine))
	else
		local known = ns.db.known[recipeID]
		if not guid or not known or not known.by[guid] then
			return (brief and "" or "Crafted by ") .. ns.GetCrafterNames(recipeID)
		end
		ready = math.min(count, ns.CountReadyFor(recipe, guid))
		if ready < count and ns.CountReadyFor(recipe, guid, true) >= count then
			return GREEN_FONT_COLOR:WrapTextInColorCode(brief and "In mail" or "In their mailbox")
		elseif ready == 0 and nothingToBuy and not brief then
			return YELLOW_FONT_COLOR:WrapTextInColorCode("Not in their bags")
		end
	end
	if brief then
		return ready >= count and GREEN_FONT_COLOR:WrapTextInColorCode("Ready")
			or ready > 0 and YELLOW_FONT_COLOR:WrapTextInColorCode(("%d ready"):format(ready))
			or GRAY_FONT_COLOR:WrapTextInColorCode("Not ready")
	end
	return StatusText(ready, count, nothingToBuy)
end

-- A component that has to be crafted for the item above it.
local function InitStepRow(button, step, parent)
	local recipe, info = step.recipe, ns.GetItem(step.recipe.out)
	button.Icon:SetTexture(info and info.icon or recipe.icon)
	button.IconBorder:SetVertexColor(QualityColor(info and info.quality))
	button.Name:SetText(info and info.name or recipe.name)
	button.Name:SetTextColor(GRAY_FONT_COLOR:GetRGB())
	button.Crafts:SetText(step.crafts)
	button.Status:SetText(QueueStatus(recipe.id, step.crafts, step.nothingToBuy, false, step.guid))
	button.Cost:SetText("") -- part of the cost of the item above
	button.Profit:SetText("")
	button:SetAlpha(1)
	button:SetScript("OnDragStart", nil)
	button:SetScript("OnEnter", function(self)
		local row = FindRow(recipe.id)
		if row then
			ShowRowTooltip(self, row)
			GameTooltip:AddLine(" ")
			GameTooltip:AddLine("Needed for " .. parent.name .. ".", 1, 1, 1)
			AddCraftHint(recipe.id, ns.GetStepCraft(recipe.id, step.crafts), true)
			GameTooltip:Show()
		end
	end)
	button:SetScript("OnClick", function(_, mouseButton)
		GameTooltip:Hide()
		if mouseButton == "LeftButton" and not (info and info.link and HandleModifiedItemClick(info.link)) then
			PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
			ns.CraftStep(recipe.id, step.crafts)
		end
	end)
end

local function ShowQueueMenu(owner, row)
	local recipeID = row.recipe.id
	MenuUtil.CreateContextMenu(owner, function(_, root)
		root:CreateTitle(row.name)
		root:CreateButton("Move to top", function()
			ns.QueueMoveBy(recipeID, -math.huge)
		end)
		root:CreateButton("Move up", function()
			ns.QueueMoveBy(recipeID, -1)
		end)
		root:CreateButton("Move down", function()
			ns.QueueMoveBy(recipeID, 1)
		end)
		root:CreateButton("Move to bottom", function()
			ns.QueueMoveBy(recipeID, math.huge)
		end)
		root:CreateDivider()
		root:CreateButton("Remove from queue", function()
			ns.QueueRemove(recipeID)
		end)
	end)
end

-- The heading above what one character crafts.
local function InitCrafterRow(button, group)
	for _, key in ipairs({ "Less", "More", "Remove", "Expand" }) do
		button[key]:Hide()
	end
	button.Icon:ClearAllPoints()
	button.Icon:SetPoint("LEFT", -17, 0) -- hidden, but the name hangs on it
	button.Name:SetWidth(QUEUE_COLUMNS[1].actual - 16)
	button.Name:SetText(group.name)
	button.Name:SetTextColor(NORMAL_FONT_COLOR:GetRGB())
	button.Crafts:SetText("")
	button.Status:SetText(group.mine and "" or GRAY_FONT_COLOR:WrapTextInColorCode("Log in to craft"))
	button.Cost:SetText("")
	button.Profit:SetText("")
	button:SetAlpha(1)
	for _, script in ipairs({ "OnEnter", "OnLeave", "OnClick", "OnDragStart" }) do
		button:SetScript(script, nil)
	end
end

local function InitQueueRow(button, data)
	if button.layout ~= layoutVersion then
		LayoutQueueRow(button)
	end
	button.Icon:SetShown(not data.heading)
	button.IconBorder:SetShown(not data.heading)
	if data.heading then
		InitCrafterRow(button, data.heading)
		return
	end
	local isStep, hasSteps = data.step ~= nil, data.steps ~= nil and #data.steps > 0
	button.Less:SetShown(not isStep)
	button.More:SetShown(not isStep)
	button.Remove:SetShown(not isStep)
	button.Expand:SetShown(hasSteps)
	local indent = isStep and STEP_INDENT + 20 or STEP_INDENT
	button.Icon:ClearAllPoints()
	button.Icon:SetPoint("LEFT", indent + 2, 0)
	button.Name:SetWidth(QUEUE_COLUMNS[1].actual - indent - 38)
	button:SetScript("OnLeave", GameTooltip_Hide)
	if isStep then
		InitStepRow(button, data.step, data.row)
		return
	end

	local row, recipeID, count = data.row, data.row.recipe.id, data.count
	button.Icon:SetTexture(row.icon)
	button.IconBorder:SetVertexColor(QualityColor(row.quality))
	button.Name:SetText(row.name)
	button.Name:SetTextColor(QualityColor(row.quality))
	button.Crafts:SetText(count)
	button.Status:SetText(QueueStatus(recipeID, count, data.nothingToBuy and not hasSteps, false, data.group))
	local profit = BestProfit(row)
	button.Cost:SetText(Money(row.cost and row.cost * count))
	button.Profit:SetText(Money(profit and profit * count))
	button:SetAlpha(drag.recipeID == recipeID and 0.5 or 1)

	if hasSteps then
		button.Expand:SetNormalAtlas(ns.IsEntryOpen(data.entry) and "Professions-recipe-header-collapse" or "Professions-recipe-header-expand")
		button.Expand:SetScript("OnClick", function()
			PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
			ns.ToggleEntryOpen(data.entry)
		end)
	end
	button.Less:SetScript("OnClick", function()
		ns.QueueAdd(recipeID, IsShiftKeyDown() and -5 or -1)
	end)
	button.More:SetScript("OnClick", function()
		ns.QueueAdd(recipeID, IsShiftKeyDown() and 5 or 1)
	end)
	button.Remove:SetScript("OnClick", function()
		ns.QueueRemove(recipeID)
	end)
	button:SetScript("OnDragStart", function(self)
		StartDrag(self, recipeID, data.group)
	end)
	button:SetScript("OnEnter", function(self)
		if drag:IsShown() then
			return
		end
		ShowRowTooltip(self, row)
		GameTooltip:AddLine(" ")
		AddCraftHint(recipeID, ns.GetEntryCraft(recipeID))
		GameTooltip:AddLine("Drag to change the order.", 0.6, 0.6, 0.6)
		GameTooltip:Show()
	end)
	button:SetScript("OnClick", function(self, mouseButton)
		GameTooltip:Hide()
		if mouseButton == "RightButton" then
			ShowQueueMenu(self, row)
		elseif not (row.link and HandleModifiedItemClick(row.link)) then
			PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
			ns.CraftEntry(recipeID)
		end
	end)
end

function ProfessionName(skillLine)
	for _, profession in ipairs(ns.GetProfessionList()) do
		if profession.skillLine == skillLine then
			return profession.name
		end
	end
	return "Profession"
end

-- What Craft Next would do: button text, a line of explanation, whether it can.
local function DescribeNext(plan)
	local nextCraft = ns.GetNextCraft(plan)
	if ns.IsCrafting() then
		return "Crafting...", "", false
	elseif nextCraft then
		local info, note = ns.GetItem(nextCraft.recipe.out), nil
		local name = info and info.name or nextCraft.recipe.name
		if nextCraft.crafts < nextCraft.wanted then
			note = ("%s: %d of %d, missing materials"):format(name, nextCraft.crafts, nextCraft.wanted)
		else
			note = ("%s: %dx %s"):format(nextCraft.step and "Component" or "Next", nextCraft.crafts, name)
		end
		return nextCraft.open and "Craft Next" or "Open " .. ProfessionName(nextCraft.skillLine), note, true
	elseif #ns.GetQueue() == 0 then
		return "Craft Next", "", false
	end
	for _, line in ipairs(plan.buy) do
		if line.count > 0 then
			return "Craft Next", "Get the missing materials first.", false
		end
	end
	for _, entry in ipairs(ns.GetQueue()) do
		if ns.CanCraft(entry.id) then
			return "Craft Next", "Collect the materials marked with *.", false
		end
	end
	return "Craft Next", "Log in to " .. ns.GetCrafterNames(ns.GetQueue()[1].id) .. " to craft.", false
end

local function UpdateQueue()
	local panel, plan = frame.QueuePanel, ns.GetQueuePlan()
	local nothingToBuy, vendorItems = true, 0
	for _, line in ipairs(plan.buy) do
		if line.how == "vendor" and line.count > 0 then
			vendorItems = vendorItems + 1
		end
		nothingToBuy = nothingToBuy and line.count == 0
	end

	local lines, entries, crafts, income = {}, {}, 0, 0
	local groups = ns.GetQueueGroups()
	local function AddEntry(entry, group)
		local row = FindRow(entry.id)
		if row then
			local steps = {}
			for _, step in ipairs(plan.steps) do
				local needed = step.byJob[row.recipe]
				if needed and needed > 0 then
					steps[#steps + 1] = { recipe = step.recipe, crafts = needed, nothingToBuy = nothingToBuy, guid = group }
				end
			end
			entries[#entries + 1] = { row = row, entry = entry, count = entry.count, nothingToBuy = nothingToBuy, steps = steps, group = group }
			lines[#lines + 1] = entries[#entries]
			if ns.IsEntryOpen(entry) then
				for _, step in ipairs(steps) do
					lines[#lines + 1] = { row = row, step = step, group = group }
				end
			end
			crafts = crafts + entry.count
			income = income + BestIncome(row) * entry.count
		end
	end
	for _, group in ipairs(groups) do
		if #groups > 1 or not group.mine then
			lines[#lines + 1] = { heading = group }
		end
		for _, entry in ipairs(group.entries) do
			AddEntry(entry, group.guid)
		end
	end
	frame.QueueRows:SetDataProvider(CreateDataProvider(lines), ScrollBoxConstants.RetainScrollPosition)
	frame.QueueEmpty:SetShown(#entries == 0)
	if #entries == 0 then
		frame.QueueEmpty:SetText(ns.WithPitch("Your queue is empty. Select a recipe on the Crafts tab and click Add to Queue."))
	end

	panel.CraftsValue:SetText(crafts)
	panel.ProfitValue:SetText(#entries == 0 and Money(0) or plan.missing and Money(nil) or BatchProfit(income, plan))
	UpdateCheckButton(panel.Check)
	ShowPlan(panel.Materials, panel.TotalValue, plan)
	panel.Shop:SetText(ShopLabel())
	panel.Shop:SetEnabled(not nothingToBuy)
	panel.Clear:SetEnabled(#entries > 0)
	if ns.HasVendorMarks() then
		panel.Vendors:SetText("Clear Vendor Marks")
	else
		panel.Vendors:SetText(vendorItems > 0 and ("Mark Vendors (%d)"):format(vendorItems) or "Mark Vendors")
	end
	panel.Vendors:SetEnabled(ns.HasVendorMarks() or vendorItems > 0)

	local label, note, enabled = DescribeNext(plan)
	panel.Note:SetText(note)
	panel.Craft:SetText(label)
	panel.Craft:SetEnabled(enabled)
end

local function CreateQueue()
	local list = CreateInset(frame, "auctionhouse-background-index")
	list:SetPoint("TOPLEFT", 4, -79)
	list:SetPoint("BOTTOMRIGHT", frame.Floor, "TOPRIGHT", -DETAIL_WIDTH - 30, 0)
	frame.QueueList = list
	frame.QueueHeaders = {}
	for index, column in ipairs(QUEUE_COLUMNS) do
		local header = CreateFrame("Button", nil, list, "ColumnDisplayButtonShortTemplate")
		header:SetSize(column.width, 19)
		header:SetNormalFontObject(FONTS.GameFontHighlightSmall)
		header:SetText(column.label)
		header:EnableMouse(false)
		frame.QueueHeaders[index] = header
	end
	frame.QueueRows = CreateList(list, "GrubworksQueueRowTemplate", InitQueueRow)
	frame.QueueRows:SetPoint("TOPLEFT", 4, -5)
	frame.QueueRows:SetPoint("BOTTOMRIGHT", -4, 4)
	local above = CreateFrame("Frame", nil, frame.QueueRows)
	above:SetAllPoints()
	above:SetFrameLevel(frame.QueueRows:GetFrameLevel() + 50) -- in front of the rows
	frame.DropLine = above:CreateTexture(nil, "OVERLAY")
	frame.DropLine:SetColorTexture(1, 0.82, 0)
	frame.DropLine:SetHeight(2)
	frame.DropLine:Hide()
	frame.QueueEmpty = Label(list, "GameFontNormal", "TOP", 0, -60)

	local panel = CreateInset(frame, "auctionhouse-background-sell-left")
	panel:SetPoint("TOPRIGHT", -6, -60)
	panel:SetPoint("BOTTOMLEFT", frame.Floor, "TOPRIGHT", -6 - DETAIL_WIDTH, 0)
	frame.QueuePanel = panel

	local function ValueLine(text, y)
		Label(panel, "GameFontNormalSmall", "TOPLEFT", 14, y):SetText(text)
		return Label(panel, "GameFontHighlightSmall", "TOPRIGHT", -14, y)
	end
	Label(panel, "GameFontNormal", "TOPLEFT", 14, -14):SetText("Crafting Queue")
	panel.CraftsValue = ValueLine("Crafts left", -44)
	panel.ProfitValue = ValueLine("Expected profit", -66)
	local divider = panel:CreateTexture(nil, "ARTWORK")
	divider:SetAtlas("Options_HorizontalDivider")
	divider:SetPoint("TOPLEFT", 12, -92)
	divider:SetPoint("TOPRIGHT", -12, -92)
	divider:SetHeight(1)

	Label(panel, "GameFontNormal", "TOPLEFT", 14, -104):SetText("Materials for everything")
	panel.Materials = CreateList(panel, "GrubworksMaterialRowTemplate", InitMaterialRow)
	panel.Materials:SetPoint("TOPLEFT", 8, -132)
	panel.Materials:SetPoint("BOTTOMRIGHT", -22, 233)
	Label(panel, "GameFontNormal", "BOTTOMLEFT", 14, 205):SetText("Still to buy")
	panel.TotalValue = Label(panel, "GameFontHighlight", "BOTTOMRIGHT", -14, 205)
	CreateCheck(panel, "Show components under each item", "showComponents", "BOTTOMLEFT", 10, 171):HookScript("OnClick", ns.ResetOpenEntries)
	CreateCheck(panel, "Craft materials when cheaper", "useCrafting", "BOTTOMLEFT", 10, 145)

	local function PanelButton(width, height, onClick, ...)
		local button = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
		StyleButton(button)
		button:SetSize(width, height)
		button:SetPoint(...)
		button:SetScript("OnClick", function()
			PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
			onClick()
		end)
		return button
	end
	panel.Vendors = PanelButton(186, 28, function()
		if ns.HasVendorMarks() then
			ns.ClearVendorMarks()
		else
			ns.MarkVendors(ns.GetQueuePlan().buy)
		end
	end, "BOTTOMLEFT", 10, 111)
	panel.Check = PanelButton(126, 28, function()
		local recipes = {}
		for _, entry in ipairs(ns.GetQueue()) do
			recipes[#recipes + 1] = ns.GetRecipe(entry.id)
		end
		ns.CheckPrices(recipes)
	end, "BOTTOMRIGHT", -10, 111)
	AddCheckTooltip(panel.Check, "Checks every material the queue uses.")
	panel.Shop = PanelButton(186, 28, function()
		ns.ShopForPlan(ns.GetQueuePlan(), "Crafting Queue")
	end, "BOTTOMLEFT", 10, 78)
	panel.Clear = PanelButton(126, 28, function()
		StaticPopup_Show("GRUBWORKS_CLEAR_QUEUE")
	end, "BOTTOMRIGHT", -10, 78)
	panel.Clear:SetText("Clear Queue")
	panel.Note = Label(panel, "GameFontHighlightSmall", "BOTTOM", 0, 52)
	panel.Note:SetWidth(DETAIL_WIDTH - 24)
	panel.Note:SetWordWrap(false)
	panel.Craft = PanelButton(DETAIL_WIDTH - 20, 34, ns.CraftNext, "BOTTOM", 0, 11)
end

-- Ledger ---------------------------------------------------------------------

local PERIODS = { { 1, "Today" }, { 7, "Last 7 days" }, { 30, "Last 30 days" }, { 90, "Last 90 days" }, { 0, "All time" } }

-- These rows reuse the recipe row, so each column borrows one of its fields.
local HISTORY_COLUMNS = {
	{ key = "name", label = NAME, width = 230, min = 165, ascending = true },
	{ key = "sold", label = "Sold", width = 74, field = "Last" },
	{ key = "income", label = "Income", width = 110, field = "Sells", drop = 2 },
	{ key = "cost", label = "Materials", width = 110, field = "Cost", drop = 1 },
	{ key = "deposit", label = "Deposits", width = 104, field = "OnHand", drop = 3 },
	{ key = "profit", label = "Profit", width = 110, field = "Profit" },
	{ key = "margin", label = "Profit %", width = 94, field = "Margin", drop = 4 },
}

StaticPopupDialogs.GRUBWORKS_CLEAR_HISTORY = {
	text = "Delete everything in the ledger? This cannot be undone.",
	button1 = YES,
	button2 = NO,
	OnAccept = function()
		ns.ClearProfit()
	end,
	timeout = 0,
	whileDead = 1,
	hideOnEscape = 1,
}

local ROW_FIELDS = { "Crafter", "Cost", "Sells", "Profit", "Margin", "Skill", "Price", "From", "Sold", "Make", "Last", "OnHand", "CanMake" }

-- Lays a recipe row out for another list, if the columns moved since last time.
local function LayoutBorrowedRow(button, columns)
	if button.layout == layoutVersion then
		return
	end
	for _, field in ipairs(ROW_FIELDS) do
		button[field]:Hide()
	end
	for _, column in ipairs(columns) do
		if column.field then
			local text = button[column.field]
			text:SetFontObject(FONTS.GameFontHighlightSmall)
			text:ClearAllPoints()
			text:SetWidth(column.actual - 10)
			text:SetPoint("LEFT", button, "LEFT", column.x, 0)
			text:SetShown(column.shown)
		end
	end
	button.Name:SetFontObject(FONTS.GameFontHighlightSmall)
	button.Name:SetWidth(columns[1].actual - 40)
	button.layout = layoutVersion
end

-- Headers that sort a list. sorted: { key, ascending }, changed when one is clicked.
local function CreateSortHeaders(list, columns, sorted)
	local headers = {}
	for index, column in ipairs(columns) do
		local header = CreateFrame("Button", nil, list, "ColumnDisplayButtonShortTemplate")
		header:SetSize(column.width, 19)
		header:SetNormalFontObject(FONTS.GameFontHighlightSmall)
		header:SetText(column.label)
		header.Arrow = header:CreateTexture(nil, "OVERLAY")
		header.Arrow:SetAtlas("auctionhouse-ui-sortarrow", true)
		header.Arrow:SetPoint("LEFT", header.Text, "RIGHT", 3, 0)
		header:SetScript("OnClick", function()
			if sorted.key == column.key then
				sorted.ascending = not sorted.ascending
			else
				sorted.key, sorted.ascending = column.key, column.ascending or false
			end
			PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
			ns.RefreshWindow()
		end)
		if column.help then
			header:SetScript("OnEnter", function(self)
				GameTooltip:SetOwner(self, "ANCHOR_TOP")
				GameTooltip:SetText(column.label)
				GameTooltip:AddLine(column.help, 1, 1, 1, true)
				GameTooltip:Show()
			end)
			header:SetScript("OnLeave", GameTooltip_Hide)
		end
		headers[index] = header
	end
	return headers
end

local function UpdateSortHeaders(headers, columns, sorted)
	for index, header in ipairs(headers) do
		header.Arrow:SetShown(columns[index].key == sorted.key)
		header.Arrow:SetTexCoord(0, 1, sorted.ascending and 1 or 0, sorted.ascending and 0 or 1)
	end
end

local function PlaceSortHeaders(headers, columns, list)
	for index, header in ipairs(headers) do
		local column = columns[index]
		header:SetWidth(column.actual)
		header:SetPoint("BOTTOMLEFT", list, "TOPLEFT", column.x + 4, 0)
		header:SetShown(column.shown)
	end
end

local function ProfitColor(profit)
	return (profit > 0 and GREEN_FONT_COLOR or HIGHLIGHT_FONT_COLOR):GetRGB()
end

local function ShowHistoryTooltip(owner, item)
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	GameTooltip:SetText(item.name)
	local sold, vendor = item.sold or 0, item.vendor or 0
	GameTooltip:AddDoubleLine("Sold on the auction house", sold - vendor, 1, 0.82, 0, 1, 1, 1)
	GameTooltip:AddDoubleLine("Sold to vendors", vendor, 1, 0.82, 0, 1, 1, 1)
	AddMoneyLine("Income, after the auction house cut", item.income or 0)
	AddMoneyLine("Materials", -(item.cost or 0))
	AddMoneyLine("Deposits", -(item.deposit or 0))
	AddMoneyLine("Profit", item.profit)
	if sold > 0 then
		AddMoneyLine("Profit each", item.profit / sold)
	end
	if (item.deposit or 0) > 0 then
		GameTooltip:AddLine("Deposits of auctions that ended without a sale.", 0.6, 0.6, 0.6, true)
	end
	if item.est then
		GameTooltip:AddLine("Some of these were crafted before the addon was keeping track, so part of the material cost is an estimate.",
			1, 0.5, 0.25, true)
	end
	GameTooltip:Show()
end

local function InitHistoryRow(button, item)
	LayoutBorrowedRow(button, HISTORY_COLUMNS)
	local info = item.id and ns.GetItem(item.id)
	button.Icon:SetTexture(info and info.icon or QUESTION_MARK_ICON)
	button.IconBorder:SetVertexColor(QualityColor(info and info.quality))
	button.Name:SetText(item.name)
	button.Name:SetTextColor(QualityColor(info and info.quality))
	button.Last:SetText(item.sold or 0)
	button.Sells:SetText(Money(item.income or 0))
	button.Cost:SetText((item.est and "~" or "") .. Money(item.cost or 0))
	button.OnHand:SetText(Money(item.deposit or 0))
	button.Profit:SetText(Money(item.profit))
	button.Profit:SetTextColor(ProfitColor(item.profit))
	button.Margin:SetText(Percent(item.margin))
	button.Margin:SetTextColor(ProfitColor(item.profit))
	button:SetScript("OnEnter", function(self)
		ShowHistoryTooltip(self, item)
	end)
	button:SetScript("OnLeave", GameTooltip_Hide)
	button:SetScript("OnClick", function()
		if info and info.link then
			HandleModifiedItemClick(info.link)
		end
	end)
end

local function DayName(key)
	if key == 0 then
		return "Older"
	end
	local year, month, day = math.floor(key / 10000), math.floor(key / 100) % 100, key % 100
	return date("%a, %b %d", time({ year = year, month = month, day = day, hour = 12 }))
end

local function InitDayRow(button, day)
	button.Icon:Hide()
	button.IconBorder:Hide()
	button.Name:SetFontObject(FONTS.GameFontHighlightSmall)
	button.Name:ClearAllPoints()
	button.Name:SetPoint("LEFT", 8, 0)
	button.Name:SetText(DayName(day.key))
	button.Value:SetFontObject(FONTS.GameFontHighlightSmall)
	button.Value:ClearAllPoints()
	button.Value:SetPoint("RIGHT", -8, 0)
	button.Value:SetText(Money(day.profit))
	button.Value:SetTextColor(ProfitColor(day.profit))
end

local function UpdateHistory()
	local panel = frame.HistoryPanel
	local items, total, byDay = ns.GetProfitReport(state.period > 0 and state.period or nil)
	local key, ascending = state.history.key, state.history.ascending
	table.sort(items, function(a, b)
		local left, right = a[key], b[key]
		if key ~= "name" and key ~= "margin" then
			left, right = left or 0, right or 0
		end
		if left ~= right then
			if left == nil or right == nil then
				return right == nil
			end
			if ascending then
				return left < right
			end
			return left > right
		end
		return a.name < b.name
	end)
	UpdateSortHeaders(frame.HistoryHeaders, HISTORY_COLUMNS, state.history)
	frame.HistoryRows:SetDataProvider(CreateDataProvider(items), ScrollBoxConstants.RetainScrollPosition)
	frame.HistoryEmpty:SetShown(#items == 0)
	if #items == 0 then
		frame.HistoryEmpty:SetText(ns.WithPitch("No sales in this period. Sales of things you craft appear here when you open the mailbox or sell to a vendor."))
	end
	panel.SoldValue:SetText(total.sold or 0)
	panel.IncomeValue:SetText(Money(total.income or 0))
	panel.CostValue:SetText(Money(-(total.cost or 0)))
	panel.DepositValue:SetText(Money(-(total.deposit or 0)))
	panel.ProfitValue:SetText(Money(total.profit))
	panel.ProfitValue:SetTextColor(ProfitColor(total.profit))
	panel.Days:SetDataProvider(CreateDataProvider(byDay), ScrollBoxConstants.RetainScrollPosition)
	panel.Clear:SetEnabled(next(ns.db.profit.days) ~= nil)
end

local function CreateHistory()
	local list = CreateInset(frame, "auctionhouse-background-index")
	list:SetPoint("TOPLEFT", 4, -79)
	list:SetPoint("BOTTOMRIGHT", frame.Floor, "TOPRIGHT", -DETAIL_WIDTH - 30, 0)
	frame.HistoryList = list
	frame.HistoryHeaders = CreateSortHeaders(list, HISTORY_COLUMNS, state.history)
	frame.HistoryRows = CreateList(list, "GrubworksRecipeRowTemplate", InitHistoryRow)
	frame.HistoryRows:SetPoint("TOPLEFT", 4, -5)
	frame.HistoryRows:SetPoint("BOTTOMRIGHT", -4, 4)
	frame.HistoryEmpty = Label(list, "GameFontNormal", "TOP", 0, -60)

	local panel = CreateInset(frame, "auctionhouse-background-sell-left")
	panel:SetPoint("TOPRIGHT", -6, -60)
	panel:SetPoint("BOTTOMLEFT", frame.Floor, "TOPRIGHT", -6 - DETAIL_WIDTH, 0)
	frame.HistoryPanel = panel

	local period = CreateFrame("DropdownButton", nil, panel, "WowStyle1DropdownTemplate")
	period:SetPoint("TOPLEFT", 12, -12)
	period:SetWidth(DETAIL_WIDTH - 24)
	period:SetupMenu(function(_, root)
		for _, choice in ipairs(PERIODS) do
			root:CreateRadio(choice[2], function(value)
				return state.period == value
			end, function(value)
				state.period = value
				ns.RefreshWindow()
			end, choice[1])
		end
	end)

	local function ValueLine(text, y)
		Label(panel, "GameFontNormalSmall", "TOPLEFT", 14, y):SetText(text)
		return Label(panel, "GameFontHighlightSmall", "TOPRIGHT", -14, y)
	end
	panel.SoldValue = ValueLine("Items sold", -52)
	panel.IncomeValue = ValueLine("Income, after the cut", -74)
	panel.CostValue = ValueLine("Materials", -96)
	panel.DepositValue = ValueLine("Deposits", -118)
	Label(panel, "GameFontNormal", "TOPLEFT", 14, -144):SetText("Profit")
	panel.ProfitValue = Label(panel, "GameFontHighlight", "TOPRIGHT", -14, -144)
	local divider = panel:CreateTexture(nil, "ARTWORK")
	divider:SetAtlas("Options_HorizontalDivider")
	divider:SetPoint("TOPLEFT", 12, -174)
	divider:SetPoint("TOPRIGHT", -12, -174)
	divider:SetHeight(1)
	Label(panel, "GameFontNormal", "TOPLEFT", 14, -186):SetText("Profit by day")
	panel.Days = CreateList(panel, "GrubworksDayRowTemplate", InitDayRow)
	panel.Days:SetPoint("TOPLEFT", 8, -214)
	panel.Days:SetPoint("BOTTOMRIGHT", -22, 48)

	panel.Clear = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
	StyleButton(panel.Clear)
	panel.Clear:SetSize(160, 28)
	panel.Clear:SetPoint("BOTTOM", 0, 11)
	panel.Clear:SetText("Clear Ledger")
	panel.Clear:SetScript("OnClick", function()
		StaticPopup_Show("GRUBWORKS_CLEAR_HISTORY")
	end)
end

-- Tabs, search and filters ---------------------------------------------------

local function CreateSideTab(parent, icon, tooltip, onClick)
	local tab = CreateFrame("Frame", nil, parent, "LargeSideTabButtonTemplate")
	tab.Icon:SetTexture(icon)
	tab:SetFillToInterior(true)
	tab:SetChecked(false)
	tab.tooltipText = tooltip
	tab:SetCustomOnMouseUpHandler(function(self, button, upInside)
		if button == "LeftButton" and upInside then
			onClick(self)
		end
	end)
	return tab
end

local function UpdateSideTabs(professions)
	local wanted = { { name = "All Professions", icon = ALL_ICON } }
	for _, profession in ipairs(professions) do
		wanted[#wanted + 1] = profession
	end
	for index, profession in ipairs(wanted) do
		local tab = frame.SideTabs[index]
		if not tab then
			tab = CreateSideTab(frame, profession.icon, profession.name, function(self)
				if state.tab == TAB_MATERIALS then
					ns.PickMaterialProfession(self.skillLine, IsShiftKeyDown())
					return
				end
				state.profession = self.skillLine
				state.selected = nil
				ns.RefreshWindow()
			end)
			if index == 1 then
				tab:SetPoint("TOPLEFT", frame, "TOPRIGHT", 0, -60)
			else
				tab:SetPoint("TOPLEFT", frame.SideTabs[index - 1], "BOTTOMLEFT", 0, -2)
			end
			frame.SideTabs[index] = tab
		end
		tab.Icon:SetTexture(profession.icon)
		tab.tooltipText = profession.name
		if state.tab == TAB_MATERIALS and profession.skillLine then
			tab.tooltipText = profession.name .. "|n" .. GRAY_FONT_COLOR:WrapTextInColorCode("Shift-click to pick several.")
		end
		tab.skillLine = profession.skillLine
		if state.tab == TAB_MATERIALS then
			tab:SetChecked(ns.IsMaterialProfession(tab.skillLine))
		else
			tab:SetChecked(tab.skillLine == state.profession)
		end
		tab:Show()
	end
	for index = #wanted + 1, #frame.SideTabs do
		frame.SideTabs[index]:Hide()
	end
end

local MIN_PROFIT_CHOICES = { 0, 1, 1000, 5000, 10000, 50000 }
local DEPOSIT_CHOICES = { { 0, "Leave out" }, { 1, "2 hours" }, { 2, "8 hours" }, { 3, "24 hours" } }
local BUDGET_CHOICES = { { 10, "10% of my gold" }, { 25, "25% of my gold" }, { 50, "50% of my gold" }, { 75, "75% of my gold" },
	{ 100, "All my gold" } }
local STOCK_CHOICES = { { 1, "1 day" }, { 3, "3 days" }, { 7, "7 days" }, { 14, "14 days" } }

local function SaveMaximum(dialog)
	ns.db.options.budgetMax = MoneyInputFrame_GetCopper(dialog.MoneyInputFrame)
	ns.RefreshWindow()
end

StaticPopupDialogs.GRUBWORKS_MAXIMUM = {
	text = "Most to spend on materials for one recipe. Leave at zero for no maximum.",
	button1 = ACCEPT,
	button2 = CANCEL,
	hasMoneyInputFrame = 1,
	OnShow = function(dialog)
		MoneyInputFrame_SetCopper(dialog.MoneyInputFrame, ns.db.options.budgetMax)
	end,
	OnAccept = SaveMaximum,
	OnHide = function(dialog)
		MoneyInputFrame_ResetMoney(dialog.MoneyInputFrame)
	end,
	EditBoxOnEnterPressed = function(editBox)
		local dialog = editBox:GetParent():GetParent()
		SaveMaximum(dialog)
		dialog:Hide()
	end,
	timeout = 0,
	hideOnEscape = 1,
}

local function CreateFilter()
	local filter = CreateFrame("DropdownButton", nil, frame, "WowStyle1FilterDropdownTemplate")
	filter:SetPoint("TOPRIGHT", -14, -33)
	frame.Filter = filter
	filter:SetupMenu(function(_, root)
		if state.tab == TAB_MATERIALS then
			ns.FillMaterialsMenu(root)
			return
		end
		local options = ns.db.options
		local function Toggle(label, key)
			root:CreateCheckbox(label, function()
				return options[key]
			end, function()
				options[key] = not options[key]
				ns.RefreshWindow()
			end)
		end
		if state.tab == TAB_CRAFTS then
			root:CreateCheckbox("Show other characters' recipes", ns.ShowsAlts, ns.ToggleAlts)
		end
		Toggle("Hide unreliable prices", "hideRisky")
		Toggle("Only recipes I have materials for", "onlyHaveMaterials")
		local hiddenMenu = root:CreateButton("Hidden items")
		hiddenMenu:CreateCheckbox("Show hidden items", function()
			return options.showHidden
		end, function()
			options.showHidden = not options.showHidden
			ns.RefreshWindow()
		end)
		hiddenMenu:CreateButton("Stop hiding all items", function()
			wipe(ns.db.hidden)
			ns.RefreshWindow()
		end)
		local columnMenu = root:CreateButton("Columns")
		for _, column in ipairs(COLUMNS) do
			if (column.drop or column.key == "last" or column.key == "cost") and not column.elsewhere then
				columnMenu:CreateCheckbox(column.label(), function()
					return not ns.db.columns[column.key]
				end, function()
					ns.db.columns[column.key] = not ns.db.columns[column.key] or nil
					ApplyLayout()
					ns.RefreshWindow()
				end)
			end
		end
		root:CreateButton("Getting started guide", ns.ShowGuide)
		Toggle("Show full character names", "fullNames")
		Toggle("Show stock on item tooltips", "tooltipNote")
		Toggle("Show crafting cost on item tooltips", "craftNote")
		root:CreateCheckbox("Show price ticker", ns.IsTickerShown, ns.ToggleTicker)
		root:CreateCheckbox("Goblin voice lines", ns.IsVoiceOn, ns.ToggleVoice)
		root:CreateCheckbox("Show minimap button", ns.IsMinimapButtonShown, function()
			ns.SetMinimapButtonShown(not ns.IsMinimapButtonShown())
		end)
		local function Choices(label, key, choices, changed)
			local menu = root:CreateButton(label)
			for _, choice in ipairs(choices) do
				menu:CreateRadio(choice[2], function(value)
					return options[key] == value
				end, function(value)
					options[key] = value
					changed()
				end, choice[1])
			end
			return menu
		end
		Choices("Auction deposit in profit", "profitDeposit", DEPOSIT_CHOICES, ns.Invalidate)
		Choices("Suggest enough to sell for", "stockDays", STOCK_CHOICES, ns.RefreshWindow)
		local spending = Choices("Spending limit per recipe", "budgetPercent", BUDGET_CHOICES, ns.RefreshWindow)
		spending:CreateDivider()
		spending:CreateButton(options.budgetMax > 0 and "Maximum: " .. GetMoneyString(options.budgetMax) or "Set a maximum...", function()
			StaticPopup_Show("GRUBWORKS_MAXIMUM")
		end)
		local submenu = root:CreateButton("Minimum profit")
		for _, amount in ipairs(MIN_PROFIT_CHOICES) do
			submenu:CreateRadio(amount == 0 and "Show everything" or amount == 1 and "Only profitable" or GetMoneyString(amount), function(value)
				return options.minProfit == value
			end, function(value)
				options.minProfit = value
				ns.RefreshWindow()
			end, amount)
		end
	end)

	local search = CreateFrame("EditBox", nil, frame, "SearchBoxTemplate")
	search:SetSize(170, 20)
	frame.Search = search
	search:SetPoint("RIGHT", filter, "LEFT", -12, 0)
	search:HookScript("OnTextChanged", function(self)
		local text = strtrim(self:GetText()):lower()
		if text ~= state.search then
			state.search = text
			ns.RefreshWindow()
		end
	end)
end

local function SelectTab(index)
	state.tab = index
	PanelTemplates_SetTab(frame, index)
	ApplyLayout()
	ns.RefreshWindow()
end

local function CreateBottomTabs()
	for index, name in ipairs(TAB_NAMES) do
		local tab = CreateFrame("Button", nil, frame, "PanelTabButtonTemplate", index)
		tab:SetText(name)
		tab:SetScript("OnClick", function()
			PlaySound(SOUNDKIT.IG_CHARACTER_INFO_TAB)
			SelectTab(index)
		end)
		if index == 1 then
			tab:SetPoint("TOPLEFT", frame, "BOTTOMLEFT", 20, 2)
		end
	end
	PanelTemplates_SetNumTabs(frame, #TAB_NAMES)
	PanelTemplates_SetTab(frame, state.tab)
end

-- Window ---------------------------------------------------------------------

local function UpdateEmptyState(shown, professions)
	local message, unread
	for _, profession in ipairs(professions) do
		if not ns.charDB.professions[profession.skillLine]
			and (state.profession == profession.skillLine or (not state.profession and shown == 0 and not unread)) then
			unread = profession
		end
	end
	local offerAlts = false
	if state.tab == TAB_CRAFTS and #professions == 0 and shown == 0 and not ns.ShowsAlts() and #ns.GetAltRecipes() > 0 then
		message, offerAlts = "This character has no crafting professions, but your others do.", true
	elseif #professions == 0 and (state.tab == TAB_LEARN or not ns.ShowsAlts()) then
		message = "Learn a crafting profession to get started."
	elseif unread and shown == 0 then
		message = ("Open %s once so your recipes can be read."):format(unread.name)
	elseif shown == 0 then
		message = state.tab == TAB_LEARN and "No unknown recipes match." or "No recipes match. Check your filters."
	end
	frame.Empty:SetShown(message ~= nil)
	frame.Empty:SetText(message and ns.WithPitch(message) or "")
	frame.OpenProfession:SetShown(offerAlts or unread ~= nil and shown == 0)
	frame.OpenProfession.skillLine = nil
	if offerAlts then
		frame.OpenProfession:SetText("Show Their Recipes")
	elseif unread then
		frame.OpenProfession.skillLine = unread.skillLine
		frame.OpenProfession:SetText("Open " .. unread.name)
	end
end

function ns.RefreshWindow()
	if not frame or not frame:IsShown() then
		return
	end
	wipe(stockCache)
	wipe(suggestCache)
	soldCache = nil
	ns.ClearSources()
	ns.RefreshTicker()
	local showQueue, showHistory = state.tab == TAB_QUEUE, state.tab == TAB_LEDGER
	local showMaterials = state.tab == TAB_MATERIALS
	local showCooldowns = state.tab == TAB_COOLDOWNS
	local showGuide = state.tab == TAB_CRAFTS and ns.IsGuideShown()
	local showRecipes = state.tab <= TAB_LEARN and not showGuide
	frame.List:SetShown(showRecipes)
	frame.Detail:SetShown(showRecipes)
	frame.Filter:SetShown(showRecipes or showMaterials)
	frame.Search:SetShown(showRecipes or showMaterials)
	ns.SetMaterialsShown(showMaterials)
	ns.SetCooldownsShown(showCooldowns)
	ns.SetGuideShown(showGuide)
	for index, header in ipairs(frame.Headers) do
		header:SetShown(showRecipes and COLUMNS[index].shown)
	end
	frame.QueueList:SetShown(showQueue)
	frame.QueuePanel:SetShown(showQueue)
	frame.HistoryList:SetShown(showHistory)
	frame.HistoryPanel:SetShown(showHistory)
	local queued = 0
	for _, entry in ipairs(ns.GetQueue()) do
		queued = queued + (ns.GetRecipe(entry.id) and 1 or 0)
	end
	for index, count in pairs({ [TAB_QUEUE] = queued, [TAB_COOLDOWNS] = ns.CountReadyCooldowns() }) do
		frame.Tabs[index]:SetText(count > 0 and ("%s (%d)"):format(TAB_NAMES[index], count) or TAB_NAMES[index])
		PanelTemplates_TabResize(frame.Tabs[index], 0)
	end
	if showQueue or showHistory or showCooldowns or showGuide then
		for _, tab in ipairs(frame.SideTabs) do
			tab:Hide()
		end
		if showQueue then
			UpdateQueue()
		elseif showCooldowns then
			ns.UpdateCooldowns()
		elseif showHistory then
			UpdateHistory()
		end
		return
	end

	local own = ns.GetProfessionList()
	local professions = state.tab == TAB_LEARN and own or ns.GetShownProfessions()
	local stillKnown = state.profession == nil
	for _, profession in ipairs(professions) do
		stillKnown = stillKnown or profession.skillLine == state.profession
	end
	if not stillKnown then
		state.profession, state.selected = nil, nil
	end
	if showMaterials then
		UpdateSideTabs(professions)
		ns.UpdateMaterials()
		return
	end

	local visible, selectedID, selected = {}, state.selected and state.selected.recipe.id, nil
	for _, row in ipairs(ns.GetCraftRows()) do
		-- A recipe only an alt knows can also be one this character has yet to learn.
		if row.recipe.id == selectedID and (not selected or (row.recipe.learned or false) == (state.tab ~= TAB_LEARN)) then
			selected = row
		end
		if PassesFilters(row) then
			visible[#visible + 1] = row
		end
	end
	table.sort(visible, CompareRows)
	state.selected = selected

	UpdateSideTabs(professions)
	UpdateHeaders()
	frame.Rows:SetDataProvider(CreateDataProvider(visible), ScrollBoxConstants.RetainScrollPosition)
	UpdateEmptyState(#visible, own)
	UpdateDetail()
end

-- Re-fit the columns to the window's current size.
function ApplyLayout()
	local width = frame:GetWidth() - LIST_MARGIN
	for _, column in ipairs(COLUMNS) do
		column.elsewhere = (state.tab == TAB_LEARN) ~= (column.learn ~= nil) and column.learn ~= true
		if column.alts then
			column.elsewhere = state.tab ~= TAB_CRAFTS or not ns.ShowsAlts()
		end
		column.off = ns.db.columns[column.key] or column.elsewhere
	end
	ns.FitColumns(COLUMNS, width)
	ns.FitColumns(QUEUE_COLUMNS, width)
	ns.FitColumns(HISTORY_COLUMNS, width)
	layoutVersion = layoutVersion + 1
	for index, header in ipairs(frame.Headers) do
		local column = COLUMNS[index]
		header:SetWidth(column.actual)
		header:SetPoint("BOTTOMLEFT", frame.List, "TOPLEFT", column.x + 4, 0)
		header:SetShown(column.shown and state.tab <= TAB_LEARN and not (state.tab == TAB_CRAFTS and ns.IsGuideShown()))
	end
	for index, header in ipairs(frame.QueueHeaders) do
		local column = QUEUE_COLUMNS[index]
		header:SetWidth(column.actual)
		header:SetPoint("BOTTOMLEFT", frame.QueueList, "TOPLEFT", column.x + 4, 0)
		header:SetShown(column.shown)
	end
	PlaceSortHeaders(frame.HistoryHeaders, HISTORY_COLUMNS, frame.HistoryList)
	ns.LayoutMaterials(width)
	ns.LayoutCooldowns(width)
	frame.HistoryEmpty:SetWidth(width - 60)
	frame.Empty:SetWidth(width - 60)
	frame.QueueEmpty:SetWidth(width - 60)
	if frame:IsShown() then
		frame.Rows:ForEachFrame(LayoutRow)
		frame.QueueRows:ForEachFrame(LayoutQueueRow)
		frame.HistoryRows:ForEachFrame(function(button)
			LayoutBorrowedRow(button, HISTORY_COLUMNS)
		end)
		ns.RelayoutMaterials()
		ns.RelayoutCooldowns()
	end
end

local function SavePosition()
	local point, _, _, x, y = frame:GetPoint()
	ns.db.position = { point, x, y }
end

local function PlaceWindow()
	-- Leave room for the side tabs and bottom tabs. Text only shrinks if even
	-- the smallest window would not fit on the screen.
	local maxWidth, maxHeight = UIParent:GetWidth() - 70, UIParent:GetHeight() - 50
	local scale = math.min(1, maxWidth / MIN_WIDTH, maxHeight / MIN_HEIGHT)
	maxWidth, maxHeight = math.max(MIN_WIDTH, maxWidth / scale), math.max(MIN_HEIGHT, maxHeight / scale)
	frame:SetScale(scale)
	frame:SetResizeBounds(MIN_WIDTH, MIN_HEIGHT, maxWidth, maxHeight)
	frame.Grip:SetMaxWidth(maxWidth)
	frame.Grip:SetMaxHeight(maxHeight)
	local size = ns.db.size or { FRAME_WIDTH, FRAME_HEIGHT }
	frame:SetSize(Clamp(size[1], MIN_WIDTH, maxWidth), Clamp(size[2], MIN_HEIGHT, maxHeight))
	ApplyLayout()

	frame:ClearAllPoints()
	local saved = ns.db.position
	if saved then
		frame:SetPoint(saved[1], UIParent, saved[1], saved[2], saved[3])
	elseif ns.IsAuctionHouseOpen() then
		frame:SetPoint("TOPLEFT", AuctionHouseFrame, "TOPRIGHT", 60, 0)
	else
		frame:SetPoint("CENTER")
	end
end

function ns.ToggleAlts()
	ns.charDB.altRecipes = not ns.ShowsAlts() or nil
	ns.ClearMaterials()
	if frame then
		ApplyLayout()
	end
	ns.RefreshWindow()
end

function ns.ResetPosition()
	ns.db.position, ns.db.size = nil, nil
	wipe(ns.db.shortcuts)
	if frame then
		PlaceWindow()
	end
end

local function CreateWindow()
	local first = ns.db.sortFirst
	if first and FindColumn(first.key) then
		state.sortKey, state.ascending = first.key, first.ascending
	end
	frame = CreateFrame("Frame", "GrubworksFrame", UIParent, "PortraitFrameTemplate")
	frame:Hide()
	frame:SetSize(FRAME_WIDTH, FRAME_HEIGHT)
	frame:SetToplevel(true)
	frame:SetClampedToScreen(true)
	frame:SetTitle("Grubworks")
	frame:SetPortraitToAsset(ADDON_ICON)
	tinsert(UISpecialFrames, "GrubworksFrame") -- close with Escape

	local shrink = CreateFrame("Button", nil, frame)
	shrink:SetSize(24, 24)
	shrink:SetFrameLevel(510)
	shrink:SetPoint("RIGHT", frame.CloseButton, "LEFT", 0, 0)
	shrink:SetNormalAtlas("RedButton-Condense")
	shrink:SetPushedAtlas("RedButton-Condense-Pressed")
	shrink:SetHighlightAtlas("RedButton-Highlight", "ADD")
	shrink:SetScript("OnClick", function()
		PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		ns.ShowMini(true)
	end)
	shrink:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText("Shrink to a small window")
		GameTooltip:AddLine("Your crafting queue, or the materials it still needs and where to get them. It stays open while you move around.", 1, 1, 1, true)
		GameTooltip:Show()
	end)
	shrink:SetScript("OnLeave", GameTooltip_Hide)

	frame:EnableMouse(true)
	frame:SetMovable(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", frame.StartMoving)
	frame:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		SavePosition()
	end)

	-- What the lists and panels stand on. Ticker.lua raises it to fit underneath.
	frame.Floor = CreateFrame("Frame", nil, frame)
	frame.Floor:SetPoint("BOTTOMLEFT", 0, 7)
	frame.Floor:SetPoint("BOTTOMRIGHT", 0, 7)
	frame.Floor:SetHeight(1)

	frame.SideTabs = {}
	CreateRecipeList()
	CreateDetail()
	CreateQueue()
	CreateHistory()
	ns.CreateMaterials(frame)
	ns.CreateCooldowns(frame)
	ns.CreateGuide(frame)
	CreateFilter()
	CreateBottomTabs()
	ns.CreateTicker(frame)

	frame:SetResizable(true)
	frame:SetScript("OnSizeChanged", ApplyLayout)
	local grip = CreateFrame("Button", nil, frame, "PanelResizeButtonTemplate")
	grip:SetPoint("BOTTOMRIGHT", -3, 3)
	grip:SetFrameLevel(frame:GetFrameLevel() + 20)
	grip:Init(frame, MIN_WIDTH, MIN_HEIGHT)
	grip.resizeStoppedCallback = function()
		ns.db.size = { frame:GetWidth(), frame:GetHeight() }
		SavePosition()
	end
	frame.Grip = grip

	-- These also run when the whole interface is hidden and shown again, as with
	-- Alt-Z, which is no reason to say hello or goodbye.
	local greeted = false
	frame:SetScript("OnShow", function()
		PlaySound(SOUNDKIT.IG_CHARACTER_INFO_OPEN)
		if not greeted then
			greeted = true
			if not ns.switching then
				ns.Speak("open")
			end
		end
		ns.RefreshWindow()
	end)
	frame:SetScript("OnHide", function(self)
		PlaySound(SOUNDKIT.IG_CHARACTER_INFO_CLOSE)
		if not self:IsShown() then
			greeted = false
			if not ns.switching then
				ns.Speak("close")
			end
		end
	end)
end

function ns.ToggleWindow(skillLine)
	if not frame then
		CreateWindow()
	end
	if frame:IsShown() then
		frame:Hide()
		return
	end
	if skillLine and skillLine ~= state.profession then
		state.profession, state.selected = skillLine, nil
	end
	PlaceWindow()
	ns.HideMini()
	frame:Show()
end

function ns.HideWindow()
	if frame then
		frame:Hide()
	end
end

function ns.OpenQueue()
	if not frame or not frame:IsShown() then
		ns.ToggleWindow()
	end
	SelectTab(TAB_QUEUE)
end

function ns.ShowGuide()
	ns.db.guideDone = nil
	if not frame or not frame:IsShown() then
		ns.ToggleWindow()
	end
	SelectTab(TAB_CRAFTS)
end

-- For the small window in Mini.lua.
ns.ui = {
	FONTS = FONTS, Money = Money, QualityColor = QualityColor, StyleButton = StyleButton, CreateList = CreateList,
	Label = Label, ShowMaterialTooltip = ShowMaterialTooltip, DescribeNext = DescribeNext,
	-- For the tab in Materials.lua.
	state = state, DETAIL_WIDTH = DETAIL_WIDTH, CreateInset = CreateInset, Percent = Percent, BestProfit = BestProfit,
	Speed = Speed, AddSpeedLines = AddSpeedLines, CountText = CountText, QueueStatus = QueueStatus, ShopLabel = ShopLabel,
	AddCraftHint = AddCraftHint, FindRow = FindRow, HolderName = HolderName, AddMoneyLine = AddMoneyLine, AddHolderLines = AddHolderLines, ShowRowTooltip = ShowRowTooltip,
	DayName = DayName, LayoutBorrowedRow = LayoutBorrowedRow, CreateSortHeaders = CreateSortHeaders, UpdateSortHeaders = UpdateSortHeaders,
	PlaceSortHeaders = PlaceSortHeaders,
	ShowRecipe = function(row)
		state.selected, state.profession, state.search = row, nil, ""
		frame.Search:SetText("")
		SelectTab(TAB_CRAFTS)
	end,
}

-- Shortcuts on Blizzard's windows --------------------------------------------

-- Other addons put tabs on the same edge, so look for a free place each time the
-- window opens. Boxes are in the window's own units, down from its top.
local SHORTCUT_TOP = -60 -- where the game's own tabs start

local function GetBoxes(parent, tab)
	local scale, boxes = parent:GetEffectiveScale(), {}
	local edge, top = parent:GetRight(), parent:GetTop()
	local width, height = tab:GetSize()
	local function Add(other)
		if other == tab or other:IsForbidden() or not other:IsVisible() or other:GetFrameStrata() == "TOOLTIP" then
			return
		end
		local left, bottom, otherWidth, otherHeight = other:GetRect()
		if not left or issecretvalue(left) then
			return
		end
		local ratio = other:GetEffectiveScale() / scale
		left, bottom, otherWidth, otherHeight = left * ratio, bottom * ratio, otherWidth * ratio, otherHeight * ratio
		-- Only things about the size of a tab: whole panels are there on purpose.
		if otherWidth > 10 and otherHeight > 10 and otherWidth < width * 2 and otherHeight < height * 2
			and left < edge + width - 4 and left + otherWidth > edge + 4 then
			boxes[#boxes + 1] = { top = bottom + otherHeight - top, bottom = bottom - top }
		end
	end
	for _, child in ipairs({ parent:GetChildren() }) do
		pcall(Add, child)
		if child ~= tab and not child:IsForbidden() then
			for _, grandchild in ipairs({ child:GetChildren() }) do
				pcall(Add, grandchild)
			end
		end
	end
	for _, other in ipairs({ UIParent:GetChildren() }) do
		pcall(Add, other)
	end
	return boxes, -top
end

-- key: what the place is saved under when you drag it. After: optional, returns
-- the game's last tab, to go below.
local function AddShortcut(parent, key, After)
	local tab = CreateSideTab(parent, ADDON_ICON, "Grubworks|n"
		.. GRAY_FONT_COLOR:WrapTextInColorCode("Drag to move. Right-click to put it back."))

	local function Place()
		if not parent:IsVisible() or tab:GetScript("OnUpdate") then
			return
		end
		local y = ns.db.shortcuts[key]
		if not y then
			y = SHORTCUT_TOP
			local last = After and After()
			if last and last:GetBottom() and parent:GetTop() then
				y = last:GetBottom() - parent:GetTop() - 2
			end
			if parent:GetTop() then
				y = ns.FindFreeSlot(y, tab:GetHeight(), GetBoxes(parent, tab))
			end
		end
		tab:ClearAllPoints()
		tab:SetPoint("TOPLEFT", parent, "TOPRIGHT", 0, y)
	end
	local function PlaceSoon()
		C_Timer.After(0, Place)
		C_Timer.After(0.5, Place) -- some addons add theirs a little later
	end
	tab:SetPoint("TOPLEFT", parent, "TOPRIGHT", 0, SHORTCUT_TOP)

	local dragged = false
	tab:HookScript("OnMouseDown", function()
		dragged = false
	end)
	tab:SetCustomOnMouseUpHandler(function(_, button, upInside)
		if dragged or not upInside then
			return
		elseif button == "LeftButton" then
			ns.ToggleWindow()
		elseif button == "RightButton" then
			ns.db.shortcuts[key] = nil
			Place()
		end
	end)
	tab:RegisterForDrag("LeftButton")
	tab:SetScript("OnDragStart", function(self)
		dragged = true
		GameTooltip:Hide()
		local function Cursor()
			return select(2, GetCursorPosition()) / parent:GetEffectiveScale() - parent:GetTop()
		end
		local grab = self:GetTop() - parent:GetTop() - Cursor()
		self:SetScript("OnUpdate", function()
			local y = Clamp(Cursor() + grab, self:GetHeight() - parent:GetHeight(), 0)
			ns.db.shortcuts[key] = y
			self:ClearAllPoints()
			self:SetPoint("TOPLEFT", parent, "TOPRIGHT", 0, y)
		end)
	end)
	local function Stop(self)
		self:SetScript("OnUpdate", nil)
	end
	tab:SetScript("OnDragStop", Stop)
	tab:HookScript("OnHide", Stop)

	parent:HookScript("OnShow", PlaceSoon)
	PlaceSoon()
	return PlaceSoon
end

EventUtil.ContinueOnAddOnLoaded("Blizzard_Professions", function()
	local PlaceSoon = AddShortcut(ProfessionsFrame, "professions", function()
		local last = ProfessionsFrame.ProfessionsOverviewTab
		for _, tab in ipairs(ProfessionsFrame.rightProfessionTabs or {}) do
			if tab:IsShown() then
				last = tab
			end
		end
		return last
	end)
	if ProfessionsFrame.RefreshRightTabs then
		hooksecurefunc(ProfessionsFrame, "RefreshRightTabs", PlaceSoon)
	end
end)

EventUtil.ContinueOnAddOnLoaded("Blizzard_AuctionHouseUI", function()
	AddShortcut(AuctionHouseFrame, "auctions")
end)

local function UpdateShopButton()
	ns.RefreshOwned()
end
ns.On("AUCTION_HOUSE_SHOW", UpdateShopButton)
ns.On("AUCTION_HOUSE_CLOSED", UpdateShopButton)
