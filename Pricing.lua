local _, ns = ...

-- Pure calculation: no WoW API calls in this file. Everything it needs comes
-- in through the source table, which keeps the maths testable outside the game.
--
-- source.vendor(itemID)  -> copper each at a merchant, isEstimate
-- source.auction(itemID) -> copper each on the auction house
-- source.bulk(itemID, count) -> total cost of many, details (optional; see GuessCost)
-- source.makers[itemID]  -> list of recipes that produce the item
-- source.useCrafting     -> consider crafting intermediates

local Pricing = {}
ns.Pricing = Pricing

Pricing.AUCTION_KEEP = 0.95 -- the auction house takes 5%
local MAX_DEPTH = 6

function Pricing.Yield(recipe)
	return ((recipe.min or 1) + (recipe.max or recipe.min or 1)) / 2
end

local Resolver = {}
Resolver.__index = Resolver

function Pricing.NewResolver(source)
	return setmetatable({ source = source, memo = {}, active = {}, depth = 0 }, Resolver)
end

-- Cheapest way to get one of an item:
-- { cost = copper or nil, how = "vendor" | "auction" | "craft" | nil, recipe =, estimate = }
function Resolver:Item(itemID)
	local known = self.memo[itemID]
	if known then
		return known
	end

	local best = {}
	local vendor, estimate = self.source.vendor(itemID)
	if vendor then
		best = { cost = vendor, how = "vendor", estimate = estimate }
	end
	local auction = self.source.auction(itemID)
	if auction and (not best.cost or auction < best.cost) then
		best = { cost = auction, how = "auction" }
	end

	local makers = self.source.useCrafting and self.source.makers[itemID]
	if makers then
		if self.depth >= MAX_DEPTH then
			self.truncated = true
		else
			self.active[itemID] = true
			self.depth = self.depth + 1
			for _, recipe in ipairs(makers) do
				if not recipe.cd then
					local cost = self:Recipe(recipe)
					cost = cost and cost / Pricing.Yield(recipe)
					if cost and (not best.cost or cost < best.cost) then
						best = { cost = cost, how = "craft", recipe = recipe }
					end
				end
			end
			self.depth = self.depth - 1
			self.active[itemID] = nil
		end
	end

	-- An answer found while a loop (A from B, B from A) was cut short may be
	-- too high for other callers, so only keep answers that saw everything.
	if self.depth == 0 then
		self.truncated = nil
	end
	if not self.truncated then
		self.memo[itemID] = best
	end
	return best
end

-- Cost of one craft, or nil plus the list of reagents with no known price.
function Resolver:Recipe(recipe)
	local total, missing = 0, nil
	for _, reagent in ipairs(recipe.reagents) do
		local itemID, count = reagent[1], reagent[2]
		if self.active[itemID] then
			self.truncated = true
			return nil
		end
		local found = self:Item(itemID)
		if found.cost then
			total = total + found.cost * count
		else
			missing = missing or {}
			missing[#missing + 1] = itemID
		end
	end
	if missing then
		return nil, missing
	end
	return total
end

function Resolver:Makers(itemID)
	return self.source.useCrafting and self.source.makers[itemID] or {}
end

-- Cost of buying a number of an item at the auction house, dearer listings included.
function Resolver:Buy(itemID, count)
	if self.source.bulk then
		return self.source.bulk(itemID, count)
	end
	local price = self.source.auction(itemID)
	return price and price * count, {}
end

-- Vendor or auction house, whichever is cheaper for this many.
function Resolver:Shop(itemID, count)
	local vendor, estimate = self.source.vendor(itemID)
	local total, details = self:Buy(itemID, count)
	if vendor and (not total or vendor * count <= total) then
		return { cost = vendor * count, how = "vendor", estimate = estimate }
	elseif total then
		return { cost = total, how = "auction", short = details.short, rough = details.rough, last = details.last, listed = details.listed }
	end
	return {}
end

-- Cheapest way to get this many: like Item, but for the whole amount, because
-- the cheapest listings run out. active: items already being worked out.
function Resolver:Bulk(itemID, count, active, depth)
	local best = self:Shop(itemID, count)
	depth = depth or 1
	if active[itemID] or depth > MAX_DEPTH then
		return best
	end
	active[itemID] = true
	for _, recipe in ipairs(self:Makers(itemID)) do
		if not recipe.cd then
			local times = math.ceil(count / math.max(1, recipe.min or 1))
			local cost, short = 0, nil
			for _, reagent in ipairs(recipe.reagents) do
				local part = not active[reagent[1]] and self:Bulk(reagent[1], reagent[2] * times, active, depth + 1)
				if not part or not part.cost then
					cost = nil
					break
				end
				cost, short = cost + part.cost, short or part.short
			end
			-- Something there is enough of beats something there is not.
			if cost and (not best.cost or (best.short and not short) or (cost < best.cost and (best.short or not short))) then
				best = { cost = cost, how = "craft", recipe = recipe, short = short }
			end
		end
	end
	active[itemID] = nil
	return best
end

function Resolver:Plan(recipe, crafts, owned)
	return self:PlanAll({ { recipe = recipe, crafts = crafts } }, owned)
end

-- Everything needed for a list of jobs: { {recipe, crafts}, ... }.
-- owned(itemID) returns how many you already have (pass nil to ignore bags).
-- Returns { buy = { {id, count, need, have, how, cost, full, unit, estimate, last, listed, short, rough} },
--   steps = { {recipe, crafts, byJob = {[recipe of the job] = crafts}} }, total = still to spend, worth = value of what you already have,
--   missing = a price of something to buy is unknown, partial = any price is, short = not enough listed, rough = partly a guess }
function Resolver:PlanAll(jobs, owned)
	local pool, lines, order, steps, stepOrder = {}, {}, {}, {}, {}
	local stack = {}
	local job -- the one being worked out

	local function Available(itemID)
		if pool[itemID] == nil then
			pool[itemID] = owned and owned(itemID) or 0
		end
		return pool[itemID]
	end

	local function Line(itemID)
		local line = lines[itemID]
		if not line then
			line = { id = itemID, count = 0, need = 0, have = 0 }
			lines[itemID] = line
			order[#order + 1] = line
		end
		return line
	end

	-- A material you are short of may still be craftable from stock, like bars
	-- from ore you just bought. Using that beats buying more, and keeps the plan
	-- steady when searching the auction house moves the prices around.
	local function FromStock(itemID, short)
		local bestRecipe, bestTimes = nil, 0
		local makers = owned and self.source.useCrafting and self.source.makers[itemID] or {}
		for _, recipe in ipairs(makers) do
			if not recipe.cd then
				local times = math.ceil(short / math.max(1, recipe.min or 1))
				for _, reagent in ipairs(recipe.reagents) do
					times = math.min(times, stack[reagent[1]] and 0 or math.floor(Available(reagent[1]) / reagent[2]))
				end
				if times > bestTimes then
					bestRecipe, bestTimes = recipe, times
				end
			end
		end
		return bestRecipe, bestTimes
	end

	local function Need(itemID, count)
		local fromPool = math.min(Available(itemID), count)
		pool[itemID] = pool[itemID] - fromPool
		local short = count - fromPool

		local maker, times
		if short > 0 and not stack[itemID] then
			local found = self:Bulk(itemID, short, stack)
			if found.how == "craft" then
				maker = found.recipe
				-- Plan on the guaranteed yield so a batch never comes up short.
				times = math.ceil(short / math.max(1, maker.min or 1))
			else
				maker, times = FromStock(itemID, short)
			end
		end
		if maker then
			local made = times * math.max(1, maker.min or 1)
			local step = steps[maker]
			if not step then
				step = { recipe = maker, crafts = 0, byJob = {} }
				steps[maker] = step
			end
			step.crafts = step.crafts + times
			step.byJob[job.recipe] = (step.byJob[job.recipe] or 0) + times
			stack[itemID] = true
			for _, reagent in ipairs(maker.reagents) do
				Need(reagent[1], reagent[2] * times)
			end
			stack[itemID] = nil
			if not step.listed then
				step.listed = true
				stepOrder[#stepOrder + 1] = step
			end
			pool[itemID] = pool[itemID] + math.max(0, made - short)
			short = math.max(0, short - made)
			if fromPool + short == 0 then
				return
			end
		end

		local line = Line(itemID)
		line.need = line.need + fromPool + short
		line.have = line.have + fromPool
		line.count = line.count + short
	end

	for _, current in ipairs(jobs) do
		job = current
		for _, reagent in ipairs(job.recipe.reagents) do
			Need(reagent[1], reagent[2] * job.crafts)
		end
	end

	local plan = { buy = order, steps = stepOrder, total = 0, worth = 0, missing = false }
	for _, line in ipairs(order) do
		-- Crafting was ruled out above, so what is left gets bought.
		local found = self:Shop(line.id, math.max(1, line.count))
		line.how, line.estimate, line.last, line.listed = found.how, found.estimate, found.last, found.listed
		line.unit = found.cost and found.cost / math.max(1, line.count)
		local each = line.have > 0 and self:Item(line.id).cost or nil
		plan.worth = plan.worth + line.have * (each or 0)
		if line.count == 0 then
			line.cost = 0
		elseif found.cost then
			line.cost, line.short, line.rough = found.cost, found.short, found.rough
			plan.total = plan.total + line.cost
			plan.short, plan.rough = plan.short or line.short, plan.rough or line.rough
		else
			plan.missing = true
		end
		if line.cost and (each or line.have == 0) then
			line.full = line.cost + line.have * (each or 0)
		else
			plan.partial = true
		end
	end
	return plan
end

-- Listings -------------------------------------------------------------------

-- listings: { {price, count}, ... } in any order. Returns { price, count, ... }
-- cheapest first with equal prices joined; more is set when the end was cut off.
function Pricing.BuildLadder(listings, maxTiers)
	table.sort(listings, function(a, b)
		return a[1] < b[1]
	end)
	local ladder = {}
	for _, listing in ipairs(listings) do
		local price, count = listing[1], listing[2]
		if count > 0 then
			if ladder[#ladder - 1] == price then
				ladder[#ladder] = ladder[#ladder] + count
			elseif #ladder / 2 >= maxTiers then
				ladder.more = true
				break
			else
				ladder[#ladder + 1] = price
				ladder[#ladder + 1] = count
			end
		end
	end
	return ladder
end

-- Without everything cheaper than price.
function Pricing.TrimLadder(ladder, price)
	local trimmed = { t = ladder.t, more = ladder.more }
	for index = 1, #ladder, 2 do
		if ladder[index] >= price then
			trimmed[#trimmed + 1] = ladder[index]
			trimmed[#trimmed + 1] = ladder[index + 1]
		end
	end
	return trimmed
end

-- Total for buying count from the cheapest up, and details. nil if nothing is listed.
function Pricing.LadderCost(ladder, count)
	local total, left, last, listed = 0, count, nil, 0
	for index = 1, #ladder, 2 do
		local price, available = ladder[index], ladder[index + 1]
		listed = listed + available
		if left > 0 then
			local take = math.min(left, available)
			total, left, last = total + take * price, left - take, price
		end
	end
	if not last then
		return nil
	end
	-- Past the end of the list: no more to buy, or listings that were not loaded.
	return total + left * last, { last = last, listed = listed, short = left > 0 and not ladder.more, rough = left > 0 and ladder.more }
end

-- When only the cheapest price and the number listed are known: assume prices
-- climb steadily, so that buying everything costs twice the cheapest price each.
function Pricing.GuessCost(price, listed, count)
	if not listed or listed <= 0 then
		return price * count, { rough = true }
	end
	local share = math.min(1, count / listed)
	return price * count * (1 + share), { listed = listed, short = count > listed, rough = share > 0.05 }
end

-- Deposit for one item listed for 2, 8 or 24 hours: a share of its vendor price.
Pricing.DEPOSIT_RATES = { 0.05, 0.20, 0.60 }

function Pricing.Deposit(vendorPrice, duration)
	return math.max(1, (vendorPrice or 0) * Pricing.DEPOSIT_RATES[duration])
end

-- Value of one craft's output. deposit is per item, or nil to leave it out.
function Pricing.Sale(recipe, cost, auctionPrice, vendorPrice, deposit)
	local yield = Pricing.Yield(recipe)
	local result = {}
	if auctionPrice then
		result.auctionNet = auctionPrice * yield * Pricing.AUCTION_KEEP - (deposit or 0) * yield
		result.auctionProfit = cost and result.auctionNet - cost
	end
	if vendorPrice and vendorPrice > 0 then
		result.vendorNet = vendorPrice * yield
		result.vendorProfit = cost and result.vendorNet - cost
	end
	return result
end

local function Median(values)
	table.sort(values)
	local n = #values
	if n % 2 == 1 then
		return values[(n + 1) / 2]
	end
	return (values[n / 2] + values[n / 2 + 1]) / 2
end

-- history: newest first, { day =, price =, available = }
-- Compares today's price with the median of earlier days.
function Pricing.TypicalPrice(history)
	if #history < 4 then
		return nil
	end
	local earlier = {}
	for i = 2, #history do
		earlier[#earlier + 1] = history[i].price
	end
	return Median(earlier)
end

-- How far a price is from the scan day before the latest, as a fraction, or nil.
function Pricing.Change(price, history)
	local before = history[2] and history[2].price
	return before and before > 0 and price / before - 1 or nil
end

-- What selling at a price earns on what you paid, after the auction cut, as a fraction.
function Pricing.Gain(price, paid)
	return price * Pricing.AUCTION_KEEP / paid - 1
end

-- Median and average of the daily lowest prices of the last number of days, counting
-- today, and how many days they are based on. today: Auctionator's day number.
function Pricing.RecentPrices(history, today, days)
	local prices = {}
	for _, entry in ipairs(history) do
		if entry.day > today - days then
			prices[#prices + 1] = entry.price
		end
	end
	if #prices > 0 then
		local total = 0
		for _, price in ipairs(prices) do
			total = total + price
		end
		return Median(prices), total / #prices, #prices
	end
end

Pricing.FAST, Pricing.MODERATE, Pricing.SLOW = 3, 2, 1

-- Estimate from Auctionator's daily listing counts: how quickly does listed
-- stock shrink? It cannot tell a sale from a cancelled or expired auction, and
-- restocking hides sales, so it is a hint and is labelled as one.
function Pricing.MarketSpeed(history)
	local days = {}
	for _, entry in ipairs(history) do
		if entry.available then
			days[#days + 1] = entry
		end
	end
	if #days < 3 then
		return nil
	end
	local span = days[1].day - days[#days].day
	if span <= 0 then
		return nil
	end
	local gone = 0
	for i = 1, #days - 1 do
		gone = gone + math.max(0, days[i + 1].available - days[i].available)
	end
	local perDay, listed = gone / span, days[1].available
	local rank = Pricing.SLOW
	if perDay > 0 then
		local daysOfStock = listed / perDay
		if daysOfStock <= 2 then
			rank = Pricing.FAST
		elseif daysOfStock <= 7 then
			rank = Pricing.MODERATE
		end
	end
	return { rank = rank, source = "market", perDay = perDay, listed = listed, scans = #days }
end

-- Your own results: events are { t = time, sold = bool, count = n, money = copper }
function Pricing.OwnSpeed(events, now, windowDays)
	local cutoff = now - windowDays * 86400
	local sold, expired, units, first = 0, 0, 0, now
	for _, event in ipairs(events or {}) do
		if event.t >= cutoff then
			first = math.min(first, event.t)
			if event.sold then
				sold = sold + 1
				units = units + event.count
			else
				expired = expired + 1
			end
		end
	end
	local auctions = sold + expired
	if auctions < 3 then
		return nil
	end
	local rate = sold / auctions
	local rank = rate >= 0.8 and Pricing.FAST or rate >= 0.5 and Pricing.MODERATE or Pricing.SLOW
	return {
		rank = rank, source = "own", rate = rate, sold = sold, expired = expired, units = units,
		perDay = units / math.max(1, (now - first) / 86400),
	}
end

-- Scans show what everyone sells together. Counting on a quarter of it leaves
-- room for the other sellers, and for auctions that were cancelled, not sold.
Pricing.MARKET_SHARE = 0.25

-- An extra craft must still earn at least this share of what the first one does.
Pricing.WORTHWHILE = 0.5

-- The number of crafts, up to most, that earns the most when every craft has to
-- clear the share above. Material prices climb, so later crafts earn less.
-- Looks at evenly spaced numbers first and then closer around the best.
local function BestCount(most, value)
	local best, bestValue = 0, 0
	local from, to = 1, most
	while true do
		local step = math.max(1, math.floor((to - from) / 16))
		for count = from, to, step do
			local worth = value(count)
			if worth and worth > bestValue then
				best, bestValue = count, worth
			end
		end
		if step == 1 then
			return best
		end
		if best == 0 then
			from, to = 1, math.max(1, from + step - 1) -- even the first try was too many
		else
			from, to = math.max(1, best - step), math.min(most, best + step)
		end
	end
end

-- How many crafts make sense right now, what holds the number down, and
-- whether that rests on a guess about prices.
-- profit, net: for one craft, with and without the materials taken off;
-- plan(crafts): a plan from PlanAll; budget: copper to spend;
-- speed, days, stock, yield: for auctions, how fast it sells, how many days of
-- sales to have ready, and how many are already in stock or listed;
-- vendor: sold to a vendor, who buys any number; cooldown: once at a time.
function Pricing.Suggest(input)
	if not input.profit then
		return 0, "No price known."
	elseif input.profit <= 0 then
		return 0, "Not profitable right now."
	end
	local most, reason = 999, "The most one queue entry can hold."
	local function Limit(value, why)
		if value < most then
			most, reason = math.max(0, value), why
		end
	end
	if not input.vendor then
		if input.speed then
			local perDay = input.speed.perDay * (input.speed.source == "market" and Pricing.MARKET_SHARE or 1)
			local wanted = math.max(1, perDay * input.days) - input.stock
			Limit(math.ceil(wanted / input.yield - 0.01), wanted > 0 and "Limited by how fast it sells." or "You already have enough to sell.")
		else
			Limit(input.stock > 0 and 0 or 1, input.stock > 0 and "Sell what you have first: sell speed is unknown."
				or "Sell speed is unknown, so try one first.")
		end
	end
	if input.cooldown then
		Limit(1, "This recipe has a cooldown.")
	end
	if most == 0 then
		return 0, reason
	end

	local least = input.profit * Pricing.WORTHWHILE
	local plans = {}
	local function PlanFor(count)
		plans[count] = plans[count] or input.plan(count)
		return plans[count]
	end
	local function Fits(plan)
		return not plan.missing and not plan.short and plan.total <= input.budget
	end
	local count = BestCount(most, function(crafts)
		local plan = PlanFor(crafts)
		return Fits(plan) and crafts * (input.net - least) - plan.total - plan.worth or nil
	end)
	if count < most then
		local nextPlan = PlanFor(count + 1)
		if nextPlan.missing then
			reason = "The price of a material is unknown."
		elseif nextPlan.short then
			reason = "Limited by the materials listed on the auction house."
		elseif nextPlan.total > input.budget then
			reason = "Limited by your spending limit."
		else
			reason = "Making more would push material prices up too far."
		end
	end
	return count, reason, PlanFor(math.max(1, count)).rough or PlanFor(math.min(most, count + 1)).rough or false
end

-- How to buy at least count of something sold in bundles.
-- available: bundles in stock, negative for unlimited; maxUnits: most units in
-- one purchase; purchases: how many purchases are still allowed.
-- Returns bundles, bundles per purchase, purchases used, whether it was cut short.
function Pricing.Purchase(count, bundle, available, maxUnits, purchases)
	local bundles, partial = math.ceil(count / bundle), false
	if available >= 0 then
		bundles = math.min(bundles, available)
	end
	local step = math.max(1, math.floor(maxUnits / bundle))
	if bundles > purchases * step then
		bundles, partial = purchases * step, true
	end
	return bundles, step, math.ceil(bundles / step), partial
end

-- Fewest sensible stops: the nearest vendor for each item, minus any vendor
-- whose items are all sold at the others. candidates: { items = {[id]=true}, distance }
-- Returns the vendors nearest first, and the items nobody is known to sell.
function Pricing.PickVendors(itemIDs, candidates)
	local picked, order, missing = {}, {}, {}
	for _, itemID in ipairs(itemIDs) do
		local nearest
		for _, vendor in ipairs(candidates) do
			if vendor.items[itemID] and (not nearest or vendor.distance < nearest.distance) then
				nearest = vendor
			end
		end
		if not nearest then
			missing[#missing + 1] = itemID
		elseif not picked[nearest] then
			picked[nearest] = true
			order[#order + 1] = nearest
		end
	end
	table.sort(order, function(a, b)
		return a.distance < b.distance
	end)
	for index = #order, 1, -1 do -- try to drop the farthest first
		local needed = false
		for itemID in pairs(order[index].items) do
			local elsewhere = false
			for other, vendor in ipairs(order) do
				elsewhere = elsewhere or (other ~= index and vendor.items[itemID] == true)
			end
			needed = needed or not elsewhere
		end
		if not needed then
			table.remove(order, index)
		end
	end
	return order, missing
end

-- What to craft next. steps and entries are lists of { recipe, crafts }.
-- ready(recipe) returns how many can be made right now; isOpen(recipe) whether
-- its profession is the open one, which is preferred for materials to avoid
-- switching. Final items are made in the order you put them in.
--
-- Materials (steps) are finished for the whole queue before any final item, each
-- in a single batch. A step that is only partly ready is usually waiting for
-- another step, so it is held back while any other step can be done in full.
-- Returns { recipe, crafts, wanted, step }, or nil.
function Pricing.PickNext(steps, entries, ready, isOpen)
	local function Pick(jobs, isStep, needAll)
		local fallback
		for _, job in ipairs(jobs) do
			local count = math.min(job.crafts, ready(job.recipe))
			if count > 0 and (count == job.crafts or not needAll) then
				local pick = { recipe = job.recipe, crafts = count, wanted = job.crafts, step = isStep }
				if not isStep or isOpen(job.recipe) then
					return pick
				end
				fallback = fallback or pick
			end
		end
		return fallback
	end
	return Pick(steps, true, true) or Pick(steps, true, false) or Pick(entries, false, false)
end
