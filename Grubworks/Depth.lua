local _, ns = ...

-- How many of a material are listed at each price. Auctionator's normal scan
-- only keeps the cheapest price and the number listed, which makes a big order
-- look cheaper than it is. The full list comes from looking an item up at the
-- auction house: with Check Prices here, or by opening it in any window.
--
-- depth[itemID] = { t = when, api = Auctionator's price then, more = not all of it was loaded,
--   price, count, price, count, ... } cheapest first

local KEEP_SECONDS = 86400
local FRESH_SECONDS = 2 * 3600 -- older lists still help, but count as rough
local RECHECK_SECONDS = 60
local MAX_TIERS = 60
local MAX_PAGES = 5
local TIMEOUT = 5

local API = Auctionator.API.v1

function ns.PruneDepth()
	local now = GetServerTime()
	for itemID, ladder in pairs(ns.db.depth) do
		if now - ladder.t > KEEP_SECONDS then
			ns.db.depth[itemID] = nil
		end
	end
end

local function Save(itemID, listings, more)
	local ladder = ns.Pricing.BuildLadder(listings, MAX_TIERS)
	ladder.t, ladder.more = GetServerTime(), more or ladder.more
	ladder.api = API.GetAuctionPriceByItemID(ns.CALLER, itemID)
	ns.db.depth[itemID] = ladder
end

function ns.GetDepthAge(itemID)
	local ladder = ns.db.depth[itemID]
	return ladder and GetServerTime() - ladder.t
end

-- The list, without prices that a newer scan shows are gone, and the cheapest price now.
function ns.GetLadder(itemID, scanPrice)
	local ladder = ns.db.depth[itemID]
	if not ladder or GetServerTime() - ladder.t > KEEP_SECONDS then
		return nil, scanPrice
	end
	if ladder.api == scanPrice then
		return ladder, ladder[1] or scanPrice
	end
	return ns.Pricing.TrimLadder(ladder, scanPrice or 0), scanPrice
end

-- What a number of an item costs at the auction house, for Pricing.lua:
-- total, { last = dearest price needed, listed =, short = not enough listed, rough = partly a guess }
function ns.GetBulkPrice(itemID, count)
	local price = ns.AuctionPrice(itemID)
	if not price then
		return nil
	end
	local ladder = ns.GetLadder(itemID, API.GetAuctionPriceByItemID(ns.CALLER, itemID))
	if ladder and not ladder[1] and not ladder.more and ladder == ns.db.depth[itemID] then
		return price * count, { listed = 0, short = true } -- looked, and there were none
	elseif ladder then
		local total, details = ns.Pricing.LadderCost(ladder, count)
		if total then
			details.rough = details.rough or GetServerTime() - ladder.t > FRESH_SECONDS
			return total, details
		end
	end
	return ns.Pricing.GuessCost(price, ns.GetListedCount(itemID), count)
end

-- Reading --------------------------------------------------------------------

local function ReadCommodity(itemID)
	local listings = {}
	for index = 1, C_AuctionHouse.GetNumCommoditySearchResults(itemID) do
		local info = C_AuctionHouse.GetCommoditySearchResultInfo(itemID, index)
		if info then
			-- Your own listings cannot be bought.
			listings[#listings + 1] = { info.unitPrice, info.quantity - (info.numOwnerItems or 0) }
		end
	end
	Save(itemID, listings, not C_AuctionHouse.HasFullCommoditySearchResults(itemID))
end

local function ReadItem(itemKey)
	local listings = {}
	for index = 1, C_AuctionHouse.GetNumItemSearchResults(itemKey) do
		local info = C_AuctionHouse.GetItemSearchResultInfo(itemKey, index)
		if info and info.buyoutAmount and info.buyoutAmount > 0 and not info.containsOwnerItem and not info.containsAccountItem then
			listings[#listings + 1] = { info.buyoutAmount, info.quantity }
		end
	end
	Save(itemKey.itemID, listings, not C_AuctionHouse.HasFullItemSearchResults(itemKey))
end

-- Checking -------------------------------------------------------------------

local waiting, checking, checkTotal, checkDone = {}, nil, 0, 0
local onFinished

function ns.GetCheckProgress()
	if checking or #waiting > 0 then
		return checkDone, checkTotal
	end
end

local function Finish()
	wipe(waiting)
	checking, checkTotal, checkDone = nil, 0, 0
	ns.Invalidate()
	if onFinished then
		onFinished()
		onFinished = nil
	end
end

-- An Auctionator scan would be confused by searches in between.
local function IsScanning()
	local state = Auctionator.State
	local browse, full = state and state.IncrementalScanFrameRef, state and state.FullScanFrameRef
	return browse and browse.doingFullScan or full and full.inProgress or false
end

local CheckNext

local function Done()
	checking = nil
	checkDone = checkDone + 1
	ns.RefreshOwned()
	CheckNext()
end

local function Attempt(check)
	if checking ~= check then
		return
	end
	if not ns.IsAuctionHouseOpen() or IsScanning() then
		Finish()
		return
	end
	if GetTime() > check.deadline then
		Done() -- nothing came back; keep what was known before
		return
	end
	if not check.sent and C_AuctionHouse.IsThrottledMessageSystemReady() then
		local key = C_AuctionHouse.MakeItemKey(check.id)
		local info = C_AuctionHouse.GetItemKeyInfo(key) -- asks the server for it when not known yet
		if info then
			check.sent, check.deadline = true, GetTime() + TIMEOUT
			local order = info.isCommodity and Enum.AuctionHouseSortOrder.Price or Enum.AuctionHouseSortOrder.Buyout
			C_AuctionHouse.SendSearchQuery(key, { { sortOrder = order, reverseSort = false } }, false)
		end
	end
	C_Timer.After(0.25, function()
		Attempt(check)
	end)
end

function CheckNext()
	local itemID = table.remove(waiting, 1)
	if not itemID then
		Finish()
		return
	end
	checking = { id = itemID, deadline = GetTime() + 2 * TIMEOUT, pages = 1 }
	Attempt(checking)
end

-- Every material of these recipes that might be bought at the auction house.
local function CollectMaterials(recipes)
	local list, seen = {}, {}
	local function Add(recipe, depth)
		for _, reagent in ipairs(recipe.reagents) do
			local itemID = reagent[1]
			if not seen[itemID] then
				seen[itemID] = true
				local info, age = ns.GetItem(itemID), ns.GetDepthAge(itemID)
				local bound = info and info.bind == Enum.ItemBind.OnAcquire
				if not bound and not ns.VendorPrice(itemID) and (not age or age > RECHECK_SECONDS) then
					list[#list + 1] = itemID
				end
				if depth < 4 then
					for _, maker in ipairs(ns.GetResolver():Makers(itemID)) do
						Add(maker, depth + 1)
					end
				end
			end
		end
	end
	for _, recipe in ipairs(recipes) do
		Add(recipe, 1)
	end
	return list
end

-- Look up the materials of some recipes, one search at a time.
function ns.CheckPrices(recipes, finished)
	if ns.GetCheckProgress() or not ns.IsAuctionHouseOpen() then
		return
	end
	if IsScanning() then
		ns.Print("Wait for the Auctionator scan to finish first.")
		return
	end
	waiting = CollectMaterials(recipes)
	if #waiting == 0 then
		ns.Print("These prices were checked less than a minute ago.")
		return
	end
	checkTotal, checkDone, onFinished = #waiting, 0, finished
	CheckNext()
	ns.RefreshOwned()
end

local function Received(itemID, commodity, itemKey)
	local mine = checking and checking.sent and checking.id == itemID
	if not mine and not ns.IsReagent(itemID) then
		return
	end
	if commodity then
		ReadCommodity(itemID)
		if mine and ns.db.depth[itemID].more and checking.pages < MAX_PAGES then
			checking.pages, checking.deadline = checking.pages + 1, GetTime() + TIMEOUT
			C_AuctionHouse.RequestMoreCommoditySearchResults(itemID)
			return
		end
	else
		ReadItem(itemKey)
	end
	if mine then
		Done()
	else
		ns.Invalidate()
	end
end

local function CommodityReceived(itemID)
	Received(itemID, true)
end
ns.On("COMMODITY_SEARCH_RESULTS_UPDATED", CommodityReceived)
ns.On("COMMODITY_SEARCH_RESULTS_ADDED", CommodityReceived)
ns.On("ITEM_SEARCH_RESULTS_UPDATED", function(itemKey)
	if itemKey and (itemKey.itemSuffix or 0) == 0 then
		Received(itemKey.itemID, false, itemKey)
	end
end)

-- Auctionator's optional "replicate" scan does see every listing. This uses its
-- internal event, so treat it as a bonus that may stop working.
ns.On("PLAYER_LOGIN", function()
	pcall(function()
		Auctionator.EventBus:Register({
			ReceiveEvent = function(_, _, scan)
				local byItem = {}
				for _, entry in ipairs(scan or {}) do
					local info = entry.replicateInfo
					local count, buyout, itemID = info[3], info[10], info[17]
					if itemID and count and count > 0 and buyout and buyout > 0 and ns.IsReagent(itemID) then
						byItem[itemID] = byItem[itemID] or {}
						table.insert(byItem[itemID], { buyout / count, count })
					end
				end
				for itemID, listings in pairs(byItem) do
					Save(itemID, listings)
				end
			end,
		}, { Auctionator.FullScan.Events.ScanComplete })
	end)
end)
