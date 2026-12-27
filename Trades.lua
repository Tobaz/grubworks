local _, ns = ...

-- What you bought and sold on the auction house, on all your characters, so
-- that a price can be compared with what you paid. Kept small: one line per
-- item per day, and days older than KEEP_DAYS are added together.
--
-- trades[name] = { buys = { [yyyymmdd] = { n, c } }, sells = { [yyyymmdd] = { n, p, c } } }
--   n: how many, c: copper paid or received after the cut, p: what the buyers paid
-- By name, because that is all the letters about sales have.

local KEEP_DAYS = 90
local OLDER = 0 -- key for everything older

local function Record(name, kind, count, change)
	local trades = ns.db.trades
	trades[name] = trades[name] or { buys = {}, sells = {} }
	local days, key = trades[name][kind], ns.DayKey()
	local day = days[key] or { n = 0 }
	days[key] = day
	day.n = day.n + count
	for field, copper in pairs(change) do
		day[field] = (day[field] or 0) + copper
	end
	ns.RefreshOwned()
	ns.RefreshTicker()
end

function ns.RecordPurchase(itemID, count, total)
	local name = C_Item.GetItemNameByID(itemID)
	if name and count > 0 and total > 0 then
		Record(name, "buys", count, { c = total })
	end
end

-- From the letter about a sale.
function ns.RecordTradeSale(name, count, price, cut)
	Record(name, "sells", count, { p = price, c = price - cut })
end

function ns.PruneTrades()
	local cutoff = ns.DayKey(KEEP_DAYS)
	for _, trade in pairs(ns.db.trades) do
		for _, days in pairs(trade) do
			local old = {}
			for key in pairs(days) do
				if key ~= OLDER and key < cutoff then
					old[#old + 1] = key
				end
			end
			for _, key in ipairs(old) do
				local sum = days[OLDER] or {}
				for field, value in pairs(days[key]) do
					sum[field] = (sum[field] or 0) + value
				end
				days[OLDER], days[key] = sum, nil
			end
		end
	end
end

function ns.ClearTrades(name)
	ns.db.trades[name] = nil
	ns.RefreshOwned()
	ns.RefreshTicker()
end

-- Reading --------------------------------------------------------------------

-- What each of the ones you still hold cost, taking them to be the ones bought
-- last. With none left, what the last ones cost.
function ns.AverageOf(buys, held)
	local keys, count, copper = {}, 0, 0
	for key in pairs(buys) do
		keys[#keys + 1] = key
	end
	table.sort(keys, function(a, b)
		return a > b
	end)
	for _, key in ipairs(keys) do
		local day = buys[key]
		local used = held > 0 and math.min(day.n, held - count) or day.n
		count, copper = count + used, copper + day.c / day.n * used
		if count >= held then
			break
		end
	end
	return count > 0 and copper / count or nil
end

function ns.GetAveragePaid(itemID)
	local info = ns.GetItem(itemID)
	local trade = info and ns.db.trades[info.name]
	if trade and next(trade.buys) then
		local _, held = ns.GetHolders(itemID, true)
		return ns.AverageOf(trade.buys, held)
	end
end

-- { bought, spent, sold, price = what buyers paid, income = after the cut,
--   profit = nil when no purchase is known, rough = more sold than bought,
--   days = { { key, kind = "buys" or "sells", n, c, p }, ... } newest first }, or nil.
function ns.GetTrades(name)
	local trade = ns.db.trades[name]
	if not trade then
		return nil
	end
	local result = { bought = 0, spent = 0, sold = 0, price = 0, income = 0, days = {} }
	for kind, days in pairs(trade) do
		for key, day in pairs(days) do
			result.days[#result.days + 1] = { key = key, kind = kind, n = day.n, c = day.c, p = day.p }
			if kind == "buys" then
				result.bought, result.spent = result.bought + day.n, result.spent + day.c
			else
				result.sold, result.price, result.income = result.sold + day.n, result.price + day.p, result.income + day.c
			end
		end
	end
	table.sort(result.days, function(a, b)
		if a.key ~= b.key then
			return a.key > b.key
		end
		return a.kind > b.kind
	end)
	-- Purchases can be missing, for example those made on another computer, so
	-- everything sold is taken to have cost what the known ones did on average.
	if result.bought > 0 and result.sold > 0 then
		result.profit = result.income - result.spent / result.bought * result.sold
		result.rough = result.sold > result.bought
	end
	return result
end

-- Noticing purchases ----------------------------------------------------------

-- Stackable goods: the game quotes a total, you confirm, and it reports back.
local quoted, confirmed

hooksecurefunc(C_AuctionHouse, "StartCommoditiesPurchase", function()
	quoted = nil
end)
ns.On("COMMODITY_PRICE_UPDATED", function(_, total)
	quoted = total
end)
hooksecurefunc(C_AuctionHouse, "ConfirmCommoditiesPurchase", function(itemID, quantity)
	confirmed = quoted and { id = itemID, count = quantity, total = quoted }
end)
ns.On("COMMODITY_PURCHASE_SUCCEEDED", function()
	if confirmed then
		ns.RecordPurchase(confirmed.id, confirmed.count, confirmed.total)
		confirmed = nil
	end
end)
ns.On("COMMODITY_PURCHASE_FAILED", function()
	confirmed = nil
end)

-- Everything else is one auction at a time. Bids below the buyout are left out,
-- as nothing is bought yet.
local buyouts, lastItemID = {}, nil

ns.On("ITEM_SEARCH_RESULTS_UPDATED", function(itemKey)
	lastItemID = itemKey and itemKey.itemID
end)
hooksecurefunc(C_AuctionHouse, "PlaceBid", function(auctionID, amount)
	local info = C_AuctionHouse.GetAuctionInfoByID(auctionID)
	if info and info.buyoutAmount and amount < info.buyoutAmount then
		return
	end
	local itemID = info and info.itemKey.itemID or lastItemID
	buyouts[auctionID] = itemID and { id = itemID, total = amount }
end)
ns.On("AUCTION_HOUSE_PURCHASE_COMPLETED", function(auctionID)
	local bought = buyouts[auctionID]
	if bought then
		buyouts[auctionID] = nil
		ns.RecordPurchase(bought.id, 1, bought.total)
	end
end)
ns.On("AUCTION_HOUSE_SHOW", function()
	confirmed = nil
	wipe(buyouts)
end)
