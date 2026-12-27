local _, ns = ...

local API = Auctionator.API.v1

function ns.IsAuctionHouseOpen()
	return AuctionHouseFrame ~= nil and AuctionHouseFrame:IsShown()
end

-- Look one item up in Auctionator's Shopping tab.
function ns.SearchItem(itemID)
	local info = ns.GetItem(itemID)
	if not ns.IsAuctionHouseOpen() then
		ns.Print("Open the auction house first, then click again to search for it.")
	elseif info then
		local ok, problem = pcall(API.MultiSearchAdvanced, ns.CALLER, { { searchString = info.name, isExact = true, categoryKey = "" } })
		if not ok then
			ns.Print("Auctionator could not start the search: " .. tostring(problem))
		end
	end
end

function ns.GetPlan(recipe, crafts)
	local count, pooled = ns.GetCounterFor(recipe)
	local plan = ns.GetResolverFor(recipe):Plan(recipe, crafts, ns.db.options.subtractOwned and count or nil)
	for _, line in ipairs(plan.buy) do
		line.pooled = pooled and ns.db.options.subtractOwned or nil
	end
	return plan
end

-- Only things worth looking for on the auction house: vendor goods and
-- anything already in your bags are left out.
local function BuildTerms(plan)
	local terms, vendorItems, bound = {}, 0, 0
	for _, line in ipairs(plan.buy) do
		if line.count > 0 then
			if line.how == "vendor" then
				vendorItems = vendorItems + 1
			else
				local info = ns.GetItem(line.id)
				if not info then
					return nil
				end
				if info.bind ~= Enum.ItemBind.OnAcquire then
					terms[#terms + 1] = { searchString = info.name, isExact = true, categoryKey = "", quantity = line.count }
				else
					bound = bound + 1
				end
			end
		end
	end
	return terms, vendorItems, bound
end

-- At the auction house: search now in Auctionator's Shopping tab.
-- Anywhere else: save a shopping list to search later.
function ns.ShopForPlan(plan, listName)
	local terms, vendorItems, bound = BuildTerms(plan)
	if not terms then
		ns.Print("Still loading item names. Try again in a moment.")
		return
	end
	if #terms == 0 then
		if bound > 0 then
			ns.Print("What you still need binds when picked up, so it cannot be bought on the auction house.")
		elseif vendorItems > 0 then
			ns.Print("Everything you still need is sold by vendors.")
		else
			ns.Print("You already have all the materials.")
		end
		return
	end

	local ok, problem
	if ns.IsAuctionHouseOpen() then
		ok, problem = pcall(API.MultiSearchAdvanced, ns.CALLER, terms)
	else
		ok, problem = pcall(function()
			local searches = {}
			for _, term in ipairs(terms) do
				searches[#searches + 1] = API.ConvertToSearchString(ns.CALLER, term)
			end
			API.CreateShoppingList(ns.CALLER, listName, searches)
		end)
		if ok then
			ns.Print(("Saved the Auctionator shopping list \"%s\"."):format(listName))
		end
	end
	if not ok then
		ns.Print("Auctionator could not start the search: " .. tostring(problem))
	end
end
