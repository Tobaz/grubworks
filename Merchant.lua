local _, ns = ...

-- Highlights items in the merchant window that the crafting queue (or a
-- material you marked) still needs, with how many to buy.

local overlays, pageGlows = {}, {}
local buyButton
local buying = false -- just bought; the bags have not caught up yet
local MAX_PURCHASES = 40 -- purchases sent to the game in one go

-- itemID -> { count = still needed, unit = best known price each, or nil }
local function CollectNeeds()
	local needs = {}
	if #ns.GetQueue() > 0 then
		for _, line in ipairs(ns.GetQueuePlan().buy) do
			if line.count > 0 then
				needs[line.id] = { count = line.count, unit = line.unit }
			end
		end
	end
	for itemID, count in pairs(ns.GetMarkedNeeds()) do
		needs[itemID] = needs[itemID] or { count = count }
	end
	return needs
end

-- How many of a merchant's item to buy, or nil. Skips anything that costs more
-- here than the price the plan is counting on, such as on the auction house.
local function NeededFrom(index, needs)
	local itemID = GetMerchantItemID(index)
	local need = itemID and needs[itemID]
	local info = need and C_MerchantFrame.GetItemInfo(index)
	if info and info.price > 0 and not info.hasExtendedCost and info.numAvailable ~= 0 then
		local each = info.price / math.max(1, info.stackCount)
		if not need.unit or each <= need.unit + 0.01 then
			return need.count, info
		end
	end
end

-- Buying ---------------------------------------------------------------------

-- What Buy Needed would buy here, from every page:
-- { { index, id, units, step, cost }, ... }, total cost, whether some must wait for another click
local function PlanPurchase()
	local needs, list, total, purchases, partial = CollectNeeds(), {}, 0, 0, false
	for index = 1, GetMerchantNumItems() do
		local count, info = NeededFrom(index, needs)
		if count and count > 0 then
			local itemID, bundle = GetMerchantItemID(index), math.max(1, info.stackCount)
			local bundles, step, used, cut = ns.Pricing.Purchase(count, bundle, info.numAvailable,
				GetMerchantItemMaxStack(index) or 1, MAX_PURCHASES - purchases)
			partial = partial or cut
			if bundles > 0 then
				purchases = purchases + used
				list[#list + 1] = { index = index, id = itemID, units = bundles * bundle, step = step * bundle, cost = bundles * info.price }
				total = total + bundles * info.price
				needs[itemID].count = count - bundles * bundle -- in case it is listed twice
			end
		end
	end
	return list, total, partial
end

local function Describe(list)
	local lines = {}
	for _, line in ipairs(list) do
		local info = ns.GetItem(line.id)
		lines[#lines + 1] = ("%dx %s"):format(line.units, info and info.name or "...")
	end
	return lines
end

local function Buy(expected)
	local list, total = PlanPurchase() -- again, in case something changed meanwhile
	if buying or #list == 0 or not MerchantFrame:IsShown() then
		return
	end
	if total > expected then
		ns.Print("The price went up since you were asked, so nothing was bought. Click again to see the new total.")
		return
	end
	if total > GetMoney() then
		ns.Print(("You need %s for this. Nothing was bought."):format(GetMoneyString(total, true)))
		return
	end
	buying = true
	for _, line in ipairs(list) do
		local left = line.units
		while left > 0 do
			local units = math.min(left, line.step)
			if units > (GetMerchantItemMaxStack(line.index) or 1) then
				BuyMerchantItem(line.index) -- a bundle that cannot be split
			else
				BuyMerchantItem(line.index, units)
			end
			left = left - units
		end
	end
	ns.RefreshMerchant()
	C_Timer.After(1.5, function()
		buying = false
		ns.RefreshMerchant()
	end)
end

StaticPopupDialogs.GRUBWORKS_BUY = {
	text = "Buy these for %s?\n\n%s",
	button1 = YES,
	button2 = NO,
	OnAccept = function(_, expected)
		Buy(expected)
	end,
	timeout = 0,
	hideOnEscape = 1,
}

local function CreateBuyButton()
	buyButton = CreateFrame("Button", nil, MerchantFrame, "UIPanelButtonTemplate")
	buyButton:SetSize(106, 22)
	buyButton:SetPoint("TOPLEFT", 62, -31)
	buyButton:SetNormalFontObject(GameFontNormalSmall)
	buyButton:SetHighlightFontObject(GameFontHighlightSmall)
	buyButton:SetDisabledFontObject(GameFontDisableSmall)
	buyButton:SetText("Buy Needed")
	buyButton:SetScript("OnClick", function()
		PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		local list, total, partial = PlanPurchase()
		if #list == 0 then
			return
		end
		local lines = Describe(list)
		if #lines > 8 then
			lines[8] = ("and %d more"):format(#lines - 7)
			lines = { unpack(lines, 1, 8) }
		end
		if partial then
			lines[#lines + 1] = "\nThis is a big order. Click again afterwards for the rest."
		end
		StaticPopup_Show("GRUBWORKS_BUY", GetMoneyString(total, true), table.concat(lines, "\n"), total)
	end)
	buyButton:SetScript("OnEnter", function(self)
		local list, total = PlanPurchase()
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText("Needed for your crafts")
		local lines = Describe(list)
		for index, line in ipairs(list) do
			GameTooltip:AddDoubleLine(lines[index], GetMoneyString(line.cost, true), 1, 1, 1, 1, 1, 1)
		end
		GameTooltip:AddDoubleLine("Total", GetMoneyString(total, true), 1, 0.82, 0, 1, 1, 1)
		GameTooltip:Show()
	end)
	buyButton:SetScript("OnLeave", GameTooltip_Hide)
end

local function UpdateBuyButton(shown)
	if shown and not buyButton then
		CreateBuyButton()
	end
	if buyButton then
		buyButton:SetShown(shown)
		buyButton:SetEnabled(not buying)
	end
end

-- Highlights -----------------------------------------------------------------

local function CreateOverlay(entry, itemButton)
	local overlay = CreateFrame("Frame", nil, entry)
	overlay:SetAllPoints()
	overlay:SetFrameLevel(itemButton:GetFrameLevel() + 5)
	local row = overlay:CreateTexture(nil, "BACKGROUND")
	row:SetAtlas("auctionhouse-ui-row-highlight")
	row:SetBlendMode("ADD")
	row:SetPoint("TOPLEFT", itemButton, "TOPRIGHT", 2, 0)
	row:SetPoint("BOTTOMRIGHT", 0, 4)
	local glow = overlay:CreateTexture(nil, "OVERLAY")
	glow:SetAtlas("bags-glow-white")
	glow:SetBlendMode("ADD")
	glow:SetVertexColor(1, 0.82, 0)
	glow:SetPoint("TOPLEFT", itemButton, "TOPLEFT", -3, 3)
	glow:SetPoint("BOTTOMRIGHT", itemButton, "BOTTOMRIGHT", 3, -3)
	overlay.Label = overlay:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	overlay.Label:SetPoint("BOTTOMRIGHT", -2, 5)
	return overlay
end

local function SetPageGlow(button, shown)
	if not button then
		return
	end
	local glow = pageGlows[button]
	if not glow then
		if not shown then
			return
		end
		glow = button:CreateTexture(nil, "OVERLAY")
		glow:SetAllPoints()
		glow:SetTexture("Interface\\Buttons\\UI-Common-MouseHilight")
		glow:SetBlendMode("ADD")
		glow:SetVertexColor(1, 0.82, 0)
		pageGlows[button] = glow
	end
	glow:SetShown(shown)
end

local function HideAll()
	for _, overlay in pairs(overlays) do
		overlay:Hide()
	end
	UpdateBuyButton(false)
	SetPageGlow(MerchantPrevPageButton, false)
	SetPageGlow(MerchantNextPageButton, false)
end

function ns.RefreshMerchant()
	if not MerchantFrame or not MerchantFrame:IsShown() then
		return
	end
	HideAll()
	if MerchantFrame.selectedTab ~= 1 then
		return -- the buyback tab reuses the same buttons
	end
	local needs = CollectNeeds()
	if not next(needs) then
		return
	end
	local perPage = MERCHANT_ITEMS_PER_PAGE
	local first = (MerchantFrame.page - 1) * perPage
	local before, after, any = false, false, false
	for index = 1, GetMerchantNumItems() do
		local count = NeededFrom(index, needs)
		if count then
			any = true
			local slot = index - first
			if slot < 1 then
				before = true
			elseif slot > perPage then
				after = true
			else
				local entry, itemButton = _G["MerchantItem" .. slot], _G["MerchantItem" .. slot .. "ItemButton"]
				if entry and itemButton then
					local overlay = overlays[slot] or CreateOverlay(entry, itemButton)
					overlays[slot] = overlay
					overlay.Label:SetText("Need " .. count)
					overlay:Show()
				end
			end
		end
	end
	UpdateBuyButton(any)
	SetPageGlow(MerchantPrevPageButton, before)
	SetPageGlow(MerchantNextPageButton, after)
end

hooksecurefunc("MerchantFrame_UpdateMerchantInfo", ns.RefreshMerchant)
hooksecurefunc("MerchantFrame_UpdateBuybackInfo", HideAll)
