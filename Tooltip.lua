local _, ns = ...

-- A short note on the game's own item tooltips: how many of a crafting material
-- you have, what a crafted item costs to make, and whether a recipe is worth
-- learning. Holding Shift, Alt or Ctrl shows the details.

local MATERIAL_CLASSES = { [Enum.ItemClass.Tradegoods] = true, [Enum.ItemClass.Reagent] = true }

local note -- what we added to the tooltip that is showing now: { item, short, details }

-- Anything one of your recipes uses, which also covers things like the
-- weapons and cooking ingredients the game does not file under trade goods.
function ns.IsReagent(itemID)
	if not ns.reagentSet then -- cleared by Scan.lua when recipes are read
		ns.reagentSet = {}
		for _, data in pairs(ns.charDB.professions) do
			for _, recipe in pairs(data.recipes) do
				for _, reagent in ipairs(recipe.reagents) do
					ns.reagentSet[reagent[1]] = true
				end
			end
		end
	end
	return ns.reagentSet[itemID] == true
end

local function IsMaterial(itemID)
	return MATERIAL_CLASSES[select(6, C_Item.GetItemInfoInstant(itemID))] or ns.IsReagent(itemID)
end

-- Where things can be, in the order they are listed.
local PLACES = {
	{ "bags", "%d in bags" }, { "bank", "%d in bank" }, { "listed", "%d on the auction house" },
	{ "ended", "%d auction ended, check mail" }, { "mail", "%d in the mail" },
}
ns.PLACES = PLACES -- the window's tooltips use the same words

local function White(text)
	return "|cffffffff" .. text .. "|r"
end

local function Gray(text)
	return "|cff808080" .. text .. "|r"
end

-- The same coins and spacing as Auctionator's own lines, so they line up. That
-- helper is internal to Auctionator, so fall back to the game's if it changes.
function ns.TooltipMoney(copper)
	local amount = math.floor(math.abs(copper) + 0.5)
	local ok, text = pcall(Auctionator.Utilities.CreatePaddedMoneyString, amount)
	if not ok or type(text) ~= "string" then
		text = GetMoneyString(amount, true)
	end
	return copper <= -0.5 and "-" .. text or text
end

local function Money(copper)
	return White(ns.TooltipMoney(copper))
end

-- Every line below is { left, right }, shown like Auctionator's prices with the
-- right part against the right edge.

-- "On hand | 12 (+30 on alts)", and then one line per character.
function ns.StockLines(holders)
	local mine, total, details = 0, 0, {}
	for _, holder in ipairs(holders) do
		local count, where = holder.bags + holder.bank, {}
		total = total + count
		if holder.current then
			mine = count
		end
		for _, place in ipairs(PLACES) do
			if (holder[place[1]] or 0) > 0 then
				where[#where + 1] = place[2]:format(holder[place[1]])
			end
		end
		local color = RAID_CLASS_COLORS[holder.class]
		local name = holder.current and "You" or holder.name
		details[#details + 1] = { "  " .. (color and color:WrapTextInColorCode(name) or name), White(table.concat(where, ", ")) }
	end
	local text = White(mine)
	if total > mine then
		text = text .. Gray((" (+%d on alts)"):format(total - mine))
	end
	return { "On hand", text }, details
end

local function IsExpanded()
	return IsShiftKeyDown() or IsAltKeyDown() or IsControlKeyDown()
end

-- What one crafted item costs and earns. isRecipe: the tooltip is of the
-- pattern or plans, where profit is what you want to know at a glance.
-- Returns the lines to always show, and the ones for when a key is held.
function ns.CraftLines(row, isRecipe)
	local yield = ns.Pricing.Yield(row.recipe)
	local short, details, remark = {}, {}, ""
	if row.recipe.guessedYield and (row.stack or 1) > 1 then
		remark = " " .. Gray("(if one craft makes 1)")
	elseif yield > 1 then
		remark = " " .. Gray("(each)")
	end
	if not isRecipe and not row.recipe.learned then
		remark = remark .. " " .. Gray("(recipe not known)")
	end
	short[1] = { "Crafting cost" .. remark, row.cost and Money(row.cost / yield) or Gray("a material has no price") }

	for _, reagent in ipairs(row.recipe.reagents) do
		local info, found = ns.GetItem(reagent[1]), ns.GetResolver():Item(reagent[1])
		details[#details + 1] = { "  " .. White(("%dx %s"):format(reagent[2], info and info.name or "...")),
			found.cost and Money(found.cost * reagent[2]) or Gray("no price") }
	end
	if yield > 1 then
		details[#details + 1] = { "  " .. Gray(("These make %s."):format(yield)), " " }
	end

	local function Profit(lines, label, amount)
		if amount then
			lines[#lines + 1] = { label, (amount > 0 and "|cff20ff20" or "|cffff4040") .. ns.TooltipMoney(amount / yield) .. "|r" }
		end
	end
	local auctionFirst = row.auctionProfit ~= nil and row.auctionProfit >= (row.vendorProfit or -math.huge)
	Profit(isRecipe and auctionFirst and short or details, "Auction profit", row.auctionProfit)
	Profit(isRecipe and not auctionFirst and short or details, "Vendor profit", row.vendorProfit)
	if row.cost and not row.auctionProfit then
		local lines = isRecipe and short or details
		lines[#lines + 1] = { "Auction profit", Gray(row.bound and "cannot be auctioned" or "no price known") }
	end
	return short, details
end

local function AddAll(target, lines)
	for _, line in ipairs(lines) do
		target[#target + 1] = line
	end
end

local function LinesFor(itemID)
	local options, short, details = ns.db.options, {}, {}
	if options.tooltipNote then
		local holders = ns.GetHolders(itemID, true)
		if #holders > 0 then
			local summary, perCharacter = ns.StockLines(holders)
			local target = IsMaterial(itemID) and short or details
			target[#target + 1] = summary
			AddAll(details, perCharacter)
		end
	end
	if options.craftNote then
		local row, isRecipe = ns.GetRowTaughtBy(itemID), true
		if not row then
			row, isRecipe = ns.GetRowForItem(itemID), false
		end
		if row then
			local always, more = ns.CraftLines(row, isRecipe)
			AddAll(short, always)
			AddAll(details, more)
		end
	end
	return short, details
end

local function AddLines(tooltip, lines)
	local added = {}
	for _, line in ipairs(lines) do
		tooltip:AddDoubleLine(line[1], line[2])
		added[#added + 1] = { index = tooltip:NumLines(), left = line[1], right = line[2] }
	end
	return added
end

TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
	-- This addon's own tooltips already say all of this.
	if tooltip ~= GameTooltip or ns.ownTooltip or not ns.charDB then
		return
	end
	local itemID = data and data.id
	if not itemID or issecretvalue(itemID) then
		return
	end
	local short, details = LinesFor(itemID)
	note = { item = itemID, short = AddLines(tooltip, short) }
	if IsExpanded() then
		note.details = AddLines(tooltip, details)
	end
end)

-- The tooltip is being emptied, so whatever comes next is something else.
GameTooltip:HookScript("OnTooltipCleared", function()
	note = nil
end)

-- Change lines we added earlier. Returns false when they are not ours anymore.
local function Rewrite(added, lines)
	if #added ~= #lines then
		return true -- leave them; the next tooltip will be right
	end
	for index, old in ipairs(added) do
		local left, right = _G["GameTooltipTextLeft" .. old.index], _G["GameTooltipTextRight" .. old.index]
		local current = left and right and left:GetText()
		if not current or issecretvalue(current) or current ~= old.left then
			return false
		end
		left:SetText(lines[index][1])
		right:SetText(lines[index][2])
		old.left, old.right = lines[index][1], lines[index][2]
	end
	return true
end

-- A key was pressed, or a name or price arrived. Only our own lines are touched:
-- rebuilding the tooltip would lose Auctionator's lines. For the same reason
-- the details stay until the tooltip is drawn again; bags do that by themselves.
function ns.RefreshNote()
	if not note or not GameTooltip:IsShown() then
		return
	end
	local short, details = LinesFor(note.item)
	if not Rewrite(note.short, short) or (note.details and not Rewrite(note.details, details)) then
		note = nil
		return
	end
	if #note.short == 0 then
		note.short = AddLines(GameTooltip, short)
	end
	if not note.details and IsExpanded() then
		note.details = AddLines(GameTooltip, details)
	end
	GameTooltip:Show() -- fits the tooltip to its new size
end

ns.On("MODIFIER_STATE_CHANGED", ns.RefreshNote)
