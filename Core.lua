local ADDON, ns = ...

ns.CALLER = "Grubworks" -- how we identify ourselves to Auctionator

-- Shared by every character on the account: settings, and facts about the game.
local DB_DEFAULTS = {
	version = 1,
	vendor = {},      -- itemID -> copper each, seen at merchants
	merchants = {},   -- npcID -> name, map, x, y, faction, items
	-- guideDone: true once the getting started guide was finished or skipped; see Guide.lua
	-- tickerItems: list of itemIDs, or nil for the standard ones; see Ticker.lua
	tickerTrack = {}, -- itemID -> what its ticker price is compared with; see Ticker.lua
	hidden = {},      -- itemID -> true, hidden from the list by right-click
	favorites = {},   -- itemID -> true; always at the top of the recipe lists
	favoriteMaterials = {}, -- the same for the Materials tab
	-- sortFirst, sortSecond: { key, ascending }, the columns that were clicked and right-clicked, or nil
	columns = {},     -- column key -> true when you turned it off
	deposits = {},    -- itemID -> duration -> copper, only where the game charged something unexpected
	shortcuts = {},   -- window -> where you dragged its Grubworks tab, from the top
	minimap = { angle = 205, hide = false },
	options = {
		hideRisky = false,
		showHidden = false,
		onlyHaveMaterials = false,
		minProfit = 0,
		useCrafting = true,
		subtractOwned = true,
		ticker = true,      -- price ticker along the bottom of the window
		tickerScroll = true,
		tickerAds = true,   -- a line from Grubcoin on every round of the ticker
		dealPercent = 15,   -- how far below its median a material has to be to stand out
		dealsOnly = false,
		dealsFavorites = false,
		dealsKnown = false, -- only materials of recipes you know
		dealsNoVendor = false, -- leave out what vendors sell
		cooldownNotice = true, -- say in chat when a cooldown is ready
		voice = true,       -- goblin voice lines
		craftNote = true,   -- crafting cost and profit on item tooltips everywhere
		showComponents = false, -- open every queued item to show the components it needs
		fullNames = false,  -- show surnames everywhere, not only where two characters share a first name
		tooltipNote = true, -- stock on item tooltips everywhere
		profitDeposit = 0,  -- deposit to take off profit: 1, 2, 3 for 2, 8, 24 hours; 0 for none
		budgetPercent = 50, -- share of your gold to spend on one recipe
		budgetMax = 0,      -- and never more than this; 0 for no maximum
		stockDays = 3,      -- days of sales to have ready
	},
}

-- Kept apart for each realm, like Auctionator's prices.
local REALM_DEFAULTS = {
	sales = {},       -- item name -> list of auction results
	mailSeen = {},    -- letters already counted
	inventory = {},   -- character GUID -> name, class, bags, bank
	tickerPaid = {},  -- itemID -> copper each you paid, to compare the ticker price with
	depth = {},       -- see Depth.lua
	queue = {},       -- see Queue.lua
	known = {},       -- recipeID -> recipe and who knows it; see Scan.lua
	profit = { items = {}, days = {} }, -- see Profit.lua
	cooldowns = {},   -- character GUID -> recipeID -> when it is ready; see Cooldowns.lua
	cooldownPick = {}, -- which recipe to use a shared cooldown for
	trades = {},      -- see Trades.lua
}

local function ApplyDefaults(target, defaults)
	for key, value in pairs(defaults) do
		if type(value) == "table" then
			if type(target[key]) ~= "table" then
				target[key] = {}
			end
			ApplyDefaults(target[key], value)
		elseif type(target[key]) ~= type(value) then
			target[key] = value
		end
	end
end

-- One table to use for both: each key is looked up where it is kept. Also returns
-- whether data from before realms were kept apart was moved to this one.
local function OpenDatabase(saved, realmName)
	saved.realms = type(saved.realms) == "table" and saved.realms or {}
	local isNew, moved = saved.realms[realmName] == nil, false
	local realm = saved.realms[realmName] or {}
	saved.realms[realmName] = realm
	for key in pairs(REALM_DEFAULTS) do
		if saved[key] ~= nil then
			if isNew then
				realm[key], moved = saved[key], true
			end
			saved[key] = nil
		end
	end
	ApplyDefaults(saved, DB_DEFAULTS)
	ApplyDefaults(realm, REALM_DEFAULTS)
	return setmetatable({}, {
		__index = function(_, key)
			return (REALM_DEFAULTS[key] and realm or saved)[key]
		end,
		__newindex = function(_, key, value)
			(REALM_DEFAULTS[key] and realm or saved)[key] = value
		end,
	}), moved
end

function ns.Print(message)
	print("|cffffd100Grubworks:|r " .. message)
end

-- Events ---------------------------------------------------------------------

local eventFrame = CreateFrame("Frame")
local handlers = {}

function ns.On(event, handler)
	if not handlers[event] then
		handlers[event] = {}
		eventFrame:RegisterEvent(event)
	end
	table.insert(handlers[event], handler)
end

eventFrame:SetScript("OnEvent", function(_, event, ...)
	for _, handler in ipairs(handlers[event]) do
		handler(...)
	end
end)

-- Turn a burst of calls into one, made shortly after the first.
function ns.Debounce(delay, func)
	local pending = false
	return function()
		if pending then
			return
		end
		pending = true
		C_Timer.After(delay, function()
			pending = false
			func()
		end)
	end
end

-- Item data ------------------------------------------------------------------

local itemInfo, itemRequested = {}, {}

-- Returns nil until the client has the item; the window refreshes when it does.
function ns.GetItem(itemID)
	local info = itemInfo[itemID]
	if info then
		return info
	end
	local name, link, quality, _, _, _, _, stack, _, icon, sell, _, _, bind = C_Item.GetItemInfo(itemID)
	if name then
		info = { id = itemID, name = name, link = link, quality = quality, icon = icon, sell = sell, bind = bind, stack = stack }
		itemInfo[itemID] = info
		return info
	end
	if not itemRequested[itemID] then
		itemRequested[itemID] = true
		local item = Item:CreateFromItemID(itemID)
		if not item:IsItemEmpty() then
			item:ContinueOnItemLoad(ns.ItemArrived)
		end
	end
end

local function CanBeAuctioned(info)
	return info.bind ~= Enum.ItemBind.OnAcquire and info.bind ~= Enum.ItemBind.Quest
end

function ns.CountOwned(itemID)
	return C_Item.GetItemCount(itemID, true, false, true) or 0
end

-- Prices ---------------------------------------------------------------------

local API = Auctionator.API.v1

local function VendorPrice(itemID)
	local seen = ns.db.vendor[itemID]
	if seen then
		return seen
	end
	local known = API.GetVendorPriceByItemID and API.GetVendorPriceByItemID(ns.CALLER, itemID)
	if known and known > 0 then
		return known
	end
	local default = ns.DEFAULT_VENDOR_PRICES[itemID]
	if default then
		return default, true
	end
end

local function ScanPrice(itemID)
	local info = ns.GetItem(itemID)
	local price
	if info and info.link then
		price = API.GetAuctionPriceByItemLink(ns.CALLER, info.link)
	end
	price = price or API.GetAuctionPriceByItemID(ns.CALLER, itemID)
	if price and price > 0 then
		return price
	end
end

-- A list of listings that is newer than the last scan knows the price better.
local function AuctionPrice(itemID)
	local price = ScanPrice(itemID)
	if ns.db.depth[itemID] then
		local _, cheapest = ns.GetLadder(itemID, API.GetAuctionPriceByItemID(ns.CALLER, itemID))
		return cheapest or price
	end
	return price
end

ns.VendorPrice, ns.AuctionPrice = VendorPrice, AuctionPrice

-- Auctionator's public API gives today's price only. The day-by-day history
-- lives in its internal database object, so treat it as optional: if a future
-- version changes it, prices keep working and the speed estimate goes blank.
-- Kept until prices may have changed, as working it out is slow.
local historyCache = {}
local function PriceHistory(itemID)
	if historyCache[itemID] then
		return historyCache[itemID]
	end
	local ok, result = pcall(function()
		local history = {}
		for _, entry in ipairs(Auctionator.Database:GetPriceHistory(tostring(itemID))) do
			local day, price = tonumber(entry.rawDay), entry.minSeen
			if day and price then
				history[#history + 1] = { day = day, price = price, available = entry.available }
			end
		end
		return history
	end)
	historyCache[itemID] = ok and result or {}
	return historyCache[itemID]
end
ns.GetPriceHistory = PriceHistory

-- How many were listed when the item was last scanned, or nil.
function ns.GetListedCount(itemID)
	local latest = PriceHistory(itemID)[1]
	return latest and latest.available
end

-- Median, average and the number of days they are based on.
function ns.GetRecentPrices(itemID, days)
	local history = PriceHistory(itemID)
	local age = history[1] and API.GetAuctionAgeByItemID(ns.CALLER, itemID)
	if age then
		return ns.Pricing.RecentPrices(history, history[1].day + age, days)
	end
end

function ns.GetRecentMedian(itemID, days)
	local median, _, count = ns.GetRecentPrices(itemID, days)
	return median, count
end

-- Deposit for one of an item. duration: 1, 2, 3 for 2, 8, 24 hours.
function ns.GetDeposit(itemID, duration)
	local charged = ns.db.deposits[itemID]
	if charged and charged[duration] then
		return charged[duration]
	end
	local info = ns.GetItem(itemID)
	return ns.Pricing.Deposit(info and info.sell, duration)
end

-- What the game really charged. Only remembered when the usual rate is wrong.
function ns.LearnDeposit(itemID, duration, each)
	local info = ns.GetItem(itemID)
	if not info or not info.sell or not ns.Pricing.DEPOSIT_RATES[duration] then
		return
	end
	local usual, charged = ns.Pricing.Deposit(info.sell, duration), ns.db.deposits[itemID]
	if math.abs(each - usual) > math.max(1, usual * 0.05) then
		charged = charged or {}
		charged[duration] = each
		ns.db.deposits[itemID] = charged
		ns.Invalidate()
	elseif charged and charged[duration] then
		charged[duration] = nil
		if not next(charged) then
			ns.db.deposits[itemID] = nil
		end
		ns.Invalidate()
	end
end

-- The most to spend on one recipe, from the gold you are carrying.
function ns.GetBudget()
	local options = ns.db.options
	local budget = GetMoney() * options.budgetPercent / 100
	if options.budgetMax > 0 then
		budget = math.min(budget, options.budgetMax)
	end
	return budget
end

-- Rows -----------------------------------------------------------------------

local SPEED_WINDOW_DAYS = 30
local STALE_DAYS = 3

local cachedRows, resolver

-- makers: itemID -> the recipes that may be used to craft it on the way.
function ns.NewResolver(makers)
	return ns.Pricing.NewResolver({
		vendor = VendorPrice,
		auction = AuctionPrice,
		bulk = ns.GetBulkPrice,
		makers = makers,
		useCrafting = ns.db.options.useCrafting,
	})
end

function ns.GetResolver()
	if not resolver then
		local makers = {}
		for _, profession in ipairs(ns.GetProfessionList()) do
			local data = ns.charDB.professions[profession.skillLine]
			for _, recipe in pairs(data and data.recipes or {}) do
				if recipe.learned then
					makers[recipe.out] = makers[recipe.out] or {}
					table.insert(makers[recipe.out], recipe)
				end
			end
		end
		resolver = ns.NewResolver(makers)
	end
	return resolver
end

-- from: the resolver to work out the cost with, if not this character's own.
local function BuildRow(recipe, profession, from)
	local Pricing = ns.Pricing
	local info = ns.GetItem(recipe.out)
	local cost, missing = (from or ns.GetResolver()):Recipe(recipe)
	local auctionable = info and CanBeAuctioned(info)
	local auction = auctionable and AuctionPrice(recipe.out) or nil
	local duration = ns.db.options.profitDeposit
	local deposit = auction and duration > 0 and ns.GetDeposit(recipe.out, duration) or nil
	local sale = Pricing.Sale(recipe, cost, auction, info and info.sell, deposit)

	local row = {
		recipe = recipe,
		profession = profession,
		itemID = recipe.out,
		name = info and info.name or recipe.name,
		link = info and info.link,
		quality = info and info.quality or 1,
		icon = info and info.icon or recipe.icon,
		cost = cost,
		missing = missing,
		bound = info and not auctionable,
		stack = info and info.stack,
		auction = auction,
		auctionNet = sale.auctionNet,
		auctionProfit = sale.auctionProfit,
		vendorNet = sale.vendorNet,
		vendorProfit = sale.vendorProfit,
		warnings = {},
	}

	if auction then
		local history = PriceHistory(recipe.out)
		local typical = Pricing.TypicalPrice(history)
		row.typical = typical
		row.listed = history[1] and history[1].available
		row.age = API.GetAuctionAgeByItemID(ns.CALLER, recipe.out)
		row.speed = Pricing.OwnSpeed(ns.db.sales[row.name], GetServerTime(), SPEED_WINDOW_DAYS)
			or Pricing.MarketSpeed(history)

		if typical and auction > typical * 2 then
			table.insert(row.warnings, "The current price is more than double its usual price. One seller may be fishing.")
		end
		if row.age and row.age > STALE_DAYS then
			table.insert(row.warnings, ("Last seen on the auction house %d days ago."):format(row.age))
		end
		if row.listed and row.listed <= 2 then
			table.insert(row.warnings, "Very few are listed, so this price is a weak guide.")
		end
	end
	row.risky = #row.warnings > 0
	if recipe.cd then
		table.insert(row.warnings, "This recipe has a cooldown.")
	end
	return row
end
ns.BuildRow = BuildRow

function ns.GetRows()
	if not cachedRows then
		cachedRows = {}
		for _, profession in ipairs(ns.GetProfessionList()) do
			local data = ns.charDB.professions[profession.skillLine]
			for _, recipe in pairs(data and data.recipes or {}) do
				cachedRows[#cachedRows + 1] = BuildRow(recipe, profession)
			end
		end
	end
	return cachedRows
end

-- Those, and what only your other characters can craft if that is turned on.
function ns.GetCraftRows()
	if not ns.ShowsAlts() then
		return ns.GetRows()
	end
	local rows = {}
	for _, row in ipairs(ns.GetRows()) do
		rows[#rows + 1] = row
	end
	for _, recipe in ipairs(ns.GetAltRecipes()) do
		rows[#rows + 1] = ns.GetKnownRow(recipe)
	end
	return rows
end

local RefreshSoon = ns.Debounce(0.2, function()
	ns.RefreshNote()
	if ns.RefreshWindow then
		ns.RefreshWindow()
	end
	if ns.RefreshMerchant then
		ns.RefreshMerchant()
	end
	if ns.RefreshMail then
		ns.RefreshMail()
	end
	if ns.RefreshMini then
		ns.RefreshMini()
	end
end)

local function ClearRows()
	cachedRows, resolver = nil, nil
	ns.ClearRecipeCache()
	ns.ClearMaterials()
	RefreshSoon()
end

-- Prices, recipes or settings changed: recalculate once things settle.
function ns.Invalidate()
	wipe(historyCache)
	ClearRows()
end

-- Item names arrive in long bursts and change no prices, so take them together.
ns.ItemArrived = ns.Debounce(0.3, ClearRows)

-- Gold changes what you can afford.
ns.On("PLAYER_MONEY", function()
	ns.RefreshOwned()
end)

-- Startup --------------------------------------------------------------------

local movedOldData = false

ns.On("ADDON_LOADED", function(name)
	if name ~= ADDON then
		return
	end
	local isNew = type(GrubworksDB) ~= "table" or next(GrubworksDB) == nil
	GrubworksDB = type(GrubworksDB) == "table" and GrubworksDB or {}
	if not isNew and GrubworksDB.guideDone == nil then
		GrubworksDB.guideDone = true -- used before there was a guide
	end
	GrubworksCharDB = type(GrubworksCharDB) == "table" and GrubworksCharDB or {}
	ApplyDefaults(GrubworksCharDB, { professions = {} })
	ns.db, movedOldData = OpenDatabase(GrubworksDB, GetRealmName())
	ns.charDB = GrubworksCharDB
	ns.PruneSales()
	ns.PruneProfit()
	ns.PruneTrades()
	ns.PruneDepth()
end)

-- Characters of other realms were saved among the old data. They save themselves
-- again, under their own realm, when you next play them.
ns.On("PLAYER_LOGIN", function()
	local server = movedOldData and (UnitGUID("player") or ""):match("^Player%-(%d+)%-")
	if server then
		for guid in pairs(ns.db.inventory) do
			if guid:match("^Player%-(%d+)%-") ~= server then
				ns.db.inventory[guid] = nil
				ns.ForgetKnown(guid)
			end
		end
	end
end)

ns.On("PLAYER_LOGIN", function()
	if API.RegisterForDBUpdate then
		API.RegisterForDBUpdate(ns.CALLER, ns.Invalidate)
	end
end)

SLASH_GRUBWORKS1 = "/grub"
SLASH_GRUBWORKS2 = "/grubworks"
SlashCmdList.GRUBWORKS = function(message)
	local command = strtrim(message or ""):lower()
	if command == "reset" then
		ns.ResetPosition()
	elseif command == "minimap" then
		ns.SetMinimapButtonShown(not ns.IsMinimapButtonShown())
	elseif command == "guide" then
		ns.ShowGuide()
	elseif command == "mini" then
		ns.ToggleMini()
	elseif command:match("^forget%s+%S") then
		ns.ForgetCharacter(command:match("^forget%s+(.+)$"))
	else
		ns.ToggleWindow()
	end
end

function Grubworks_OnCompartmentClick()
	ns.ToggleWindow()
end
