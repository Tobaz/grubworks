local _, ns = ...

-- What your crafts really earned. Kept small: one line per item per day, and
-- days older than KEEP_DAYS are added together.
--
-- profit.items[name] = { id, avg, units, dep }
--   avg: material cost of one, at the prices on the day it was crafted
--   units: how many of those are still unsold; dep: deposits of auctions that have
--   not ended yet, listed: how many items those are for
-- profit.days[yyyymmdd][name] = { sold, vendor, income, cost, deposit, est }
--   est: some of the cost is today's price, because the craft was not seen

local KEEP_DAYS = 90
local OLDER = 0 -- key for everything older

local function DayKey(daysAgo)
	return tonumber(date("%Y%m%d", time() - (daysAgo or 0) * 86400))
end
ns.DayKey = DayKey

local function AddTo(target, source)
	for key, value in pairs(source) do
		if type(value) == "number" then
			target[key] = (target[key] or 0) + value
		else
			target[key] = target[key] or value
		end
	end
end

local function Record(name, change)
	local days, key = ns.db.profit.days, DayKey()
	days[key] = days[key] or {}
	days[key][name] = days[key][name] or {}
	AddTo(days[key][name], change)
	ns.RefreshOwned()
end

function ns.PruneProfit()
	local days, cutoff = ns.db.profit.days, DayKey(KEEP_DAYS)
	local old = {}
	for key in pairs(days) do
		if key ~= OLDER and key < cutoff then
			old[#old + 1] = key
		end
	end
	for _, key in ipairs(old) do
		days[OLDER] = days[OLDER] or {}
		for name, record in pairs(days[key]) do
			days[OLDER][name] = days[OLDER][name] or {}
			AddTo(days[OLDER][name], record)
		end
		days[key] = nil
	end
	-- Before 0.30 a deposit counted as a cost right away. Take back those still open.
	for name, item in pairs(ns.db.profit.items) do
		if item.dep and not item.listed then
			if item.dep > 0 then
				Record(name, { deposit = -item.dep })
			end
			item.dep = nil
		end
	end
end

function ns.ClearProfit()
	wipe(ns.db.profit.days)
	for _, item in pairs(ns.db.profit.items) do
		item.dep, item.listed = nil, nil
	end
	ns.RefreshOwned()
end

local function OutputName(recipe)
	local info = ns.GetItem(recipe.out)
	return info and info.name or recipe.name
end

-- Only things you craft belong in the history, not everything you auction.
-- Returns the item's record, plus its recipe if this character knows one.
local function Tracked(name)
	local items = ns.db.profit.items
	local item = items[name]
	if item and item.avg then
		return item
	end
	for _, profession in ipairs(ns.GetProfessionList()) do
		local data = ns.charDB.professions[profession.skillLine]
		for _, recipe in pairs(data and data.recipes or {}) do
			if recipe.learned and OutputName(recipe) == name then
				items[name] = item or { id = recipe.out }
				return items[name], recipe
			end
		end
	end
	return item
end

-- Material cost of a number of units, and whether it is only an estimate.
local function CostOf(item, recipe, count)
	if item.avg then
		item.units = math.max(0, (item.units or 0) - count)
		return item.avg * count
	end
	local cost = recipe and ns.GetResolver():Recipe(recipe)
	return cost and cost / ns.Pricing.Yield(recipe) * count or 0, true
end

-- One craft was completed.
function ns.TrackCraft(recipe)
	local items, name = ns.db.profit.items, OutputName(recipe)
	local item = items[name] or { id = recipe.out }
	items[name] = item
	local cost, made = ns.GetResolver():Recipe(recipe), ns.Pricing.Yield(recipe)
	if cost then
		local units = item.avg and item.units or 0
		item.avg = ((item.avg or 0) * units + cost) / (units + made)
		item.units = units + made
	end
	for _, reagent in ipairs(recipe.reagents) do
		local info = ns.GetItem(reagent[1])
		local used = info and items[info.name]
		if used and used.units then
			used.units = math.max(0, used.units - reagent[2])
		end
	end
end

-- A deposit comes back with the sale, so it only costs something once an auction
-- ends without one. Sales that this computer never saw then do no harm.
function ns.RecordDeposit(name, amount, count)
	local item = amount > 0 and Tracked(name)
	if item then
		item.dep, item.listed = (item.dep or 0) + amount, (item.listed or 0) + count
	end
end

local function TakeDeposit(item, count)
	local listed = item.listed or 0
	if listed <= 0 then
		return 0
	end
	local used = math.min(count, listed)
	local share = item.dep * used / listed
	item.dep, item.listed = item.dep - share, listed - used
	return share
end

-- An auction expired or was cancelled.
function ns.RecordUnsold(name, count)
	local item = ns.db.profit.items[name]
	local lost = item and TakeDeposit(item, count) or 0
	if lost > 0 then
		Record(name, { deposit = lost })
	end
end

-- The letter's own numbers: price paid and the auction house's cut.
function ns.RecordAuctionSale(name, count, price, cut)
	local item, recipe = Tracked(name)
	if not item then
		return
	end
	TakeDeposit(item, count)
	local cost, estimated = CostOf(item, recipe, count)
	Record(name, { sold = count, income = price - cut, cost = cost, est = estimated })
end

-- count is negative when something is bought back.
function ns.RecordVendorSale(name, count, each)
	local item, recipe = Tracked(name)
	if not item then
		return
	end
	local cost, estimated = CostOf(item, recipe, count)
	Record(name, { sold = count, vendor = count, income = each * count, cost = cost, est = estimated })
end

local function Profit(record)
	return (record.income or 0) - (record.cost or 0) - (record.deposit or 0)
end

-- Name -> the report's line for it, over the last number of days.
function ns.GetSoldByName(days)
	local byName = {}
	for _, item in ipairs((ns.GetProfitReport(days))) do
		byName[item.name] = item
	end
	return byName
end

-- days: how many days to include, counting today; nil for everything.
-- Returns the items, their total, and the days (newest first).
function ns.GetProfitReport(days)
	local from = days and DayKey(days - 1) or OLDER
	local byName, items, total, byDay = {}, {}, {}, {}
	for key, records in pairs(ns.db.profit.days) do
		if key >= from then
			local day = { key = key, profit = 0 }
			for name, record in pairs(records) do
				local item = byName[name]
				if not item then
					local known = ns.db.profit.items[name]
					item = { name = name, id = known and known.id }
					byName[name] = item
					items[#items + 1] = item
				end
				local id = item.id
				AddTo(item, record)
				item.id = id
				AddTo(total, record)
				day.profit = day.profit + Profit(record)
			end
			byDay[#byDay + 1] = day
		end
	end
	for _, item in ipairs(items) do
		item.profit = Profit(item)
		item.margin = (item.cost or 0) > 0 and item.profit / item.cost or nil
	end
	total.profit = Profit(total)
	table.sort(byDay, function(a, b)
		return a.key > b.key
	end)
	return items, total, byDay
end
