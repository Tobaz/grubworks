local _, ns = ...

-- Where to get a recipe you do not know yet, from the bundled data plus what
-- the addon knows itself: auction prices, and recipes already in your bags.

local MEDIAN_DAYS = 14
local STANDINGS = { [4] = "Friendly", [5] = "Honored", [6] = "Revered", [7] = "Exalted" }

-- Reading the data -----------------------------------------------------------

local function SearchLine(start)
	local data = ns.GetData("sources")
	local first = start .. "|"
	local at = data:sub(1, #first) == first and 0 or data:find("\n" .. first, 1, true)
	return at and data:sub(at + 1, (data:find("\n", at + 1, true) or #data + 1) - 1)
end

-- Quests, factions and lists of trainers are asked for again and again.
local found = {}
local function FindLine(start)
	if found[start] == nil then
		found[start] = SearchLine(start) or false
	end
	return found[start] or nil
end

local function Numbers(text)
	local list = {}
	for number in (text or ""):gmatch("%d+") do
		list[#list + 1] = tonumber(number)
	end
	return list
end

-- "12:500:1,13:600" -> { {12, 500, 1}, {13, 600} }
local function Records(text)
	local list = {}
	for record in (text or ""):gmatch("[^,]+") do
		list[#list + 1] = Numbers(record)
	end
	return list
end

-- { skill, cost, trainers = number of a list, or nil, items = { { id, V = {}, Q = {}, D = {}, W = bool, O = name, R = {} } } }
function ns.ParseSource(line)
	local skill, cost, trainers, groups = line:match("^r%d+|(%d*)|(%d*)|(%d*)|(.*)$")
	local source = { skill = tonumber(skill), cost = tonumber(cost), trainers = tonumber(trainers), items = {} }
	for group in groups:gmatch("[^^]+") do
		local item = { id = tonumber(group:match("^%d+")) }
		for kind, value in group:gmatch(";(%u)([^;]*)") do
			if kind == "V" or kind == "D" then
				item[kind] = Records(value)
			elseif kind == "Q" or kind == "R" then
				item[kind] = Numbers(value)
			else
				item[kind] = value
			end
		end
		source.items[#source.items + 1] = item
	end
	return source
end

local function Creature(id)
	local line = SearchLine("c" .. id)
	if not line then
		return nil
	end
	local name, side, spot, dungeon = line:match("^c%d+|([^|]*)|([^|]*)|([^|]*)|(.*)$")
	local map, x, y = spot:match("(%d+),(%d+),(%d+)")
	return { name = name, side = side, dungeon = dungeon ~= "" and dungeon or nil,
		map = tonumber(map), x = map and tonumber(x) / 1000, y = map and tonumber(y) / 1000 }
end

local parsed = {} -- the data never changes, so this can stay

local function Source(recipeID)
	if parsed[recipeID] == nil then
		local line = SearchLine("r" .. recipeID)
		parsed[recipeID] = line and ns.ParseSource(line) or false
	end
	return parsed[recipeID] or nil
end

local creatures = {}
local round = 0 -- places are worked out once per refresh

-- With the distance from where you are now.
local function Place(id)
	if creatures[id] == nil then
		creatures[id] = Creature(id) or false
	end
	local creature = creatures[id]
	if creature and creature.map and creature.round ~= round then
		creature.round = round
		creature.place = ns.MakePlace(creature.name, creature.map, creature.x, creature.y)
	end
	return creature or nil
end

local function Where(creature)
	if creature.dungeon then
		return creature.dungeon
	end
	local info = creature.map and C_Map.GetMapInfo(creature.map)
	return info and info.name
end

-- Nearest creature on your side, and whether only the other side has any.
local function Nearest(ids)
	local letter = (UnitFactionGroup("player") or ""):sub(1, 1)
	local best, count, others = nil, 0, false
	for _, id in ipairs(ids) do
		local creature = Place(id)
		if creature and creature.side:find(letter, 1, true) then
			count = count + 1
			local distance = creature.place and creature.place.distance or math.huge
			if not best or distance < (best.place and best.place.distance or math.huge) then
				best = creature
				best.id = id
			end
		elseif creature then
			others = true
		end
	end
	return best, count, others and not best
end

-- Putting it together --------------------------------------------------------

-- A list of ways to get a recipe, easiest first. Each has:
--   kind, title, detail, short (for the list), cost, place (can be marked), item, usable
local function Build(recipeID)
	local source, ways = Source(recipeID), {}
	local function Add(way)
		if way.usable == nil then
			way.usable = true
		end
		ways[#ways + 1] = way
	end
	if not source then
		return ways
	end

	for _, item in ipairs(source.items) do
		local holders, total = ns.GetHolders(item.id, true)
		if total > 0 then
			local names = {}
			for _, holder in ipairs(holders) do
				names[#names + 1] = holder.current and "You" or holder.name
			end
			Add({ kind = "own", title = "You already have it", detail = "On: " .. table.concat(names, ", "), short = "You have it", cost = 0, item = item.id })
		end
	end

	if source.trainers then
		local trainer, _, wrongSide = Nearest(Numbers(FindLine("t" .. source.trainers):match("|(.*)$")))
		local where = trainer and Where(trainer)
		Add({ kind = "trainer", title = wrongSide and "Trainer (other faction)" or "Trainer",
			detail = trainer and trainer.name .. (where and ", " .. where or "") or "Location unknown",
			short = "Trainer", cost = source.cost, place = trainer and trainer.place, usable = not wrongSide })
	end

	for _, item in ipairs(source.items) do
		if item.V then
			local ids, byID = {}, {}
			for _, record in ipairs(item.V) do
				ids[#ids + 1] = record[1]
				byID[record[1]] = record
			end
			local vendor, count, wrongSide = Nearest(ids)
			local record = vendor and byID[vendor.id] or item.V[1]
			local seller = vendor or Place(record[1])
			local where = seller and Where(seller)
			local notes = {}
			if item.R then
				local faction = FindLine("f" .. item.R[2])
				notes[#notes + 1] = (STANDINGS[item.R[1]] or "Reputation") .. " with " .. (faction and faction:match("|(.*)$") or "a faction")
			end
			if record[3] then
				notes[#notes + 1] = "limited stock"
			end
			if count > 1 then
				notes[#notes + 1] = ("%d sellers"):format(count)
			end
			Add({ kind = "vendor", title = (seller and seller.name or "Vendor") .. (wrongSide and " (other faction)" or ""),
				detail = (where or "Location unknown") .. (#notes > 0 and ", " .. table.concat(notes, ", ") or ""),
				short = "Vendor" .. (where and ": " .. where or ""), cost = record[2] and record[2] > 0 and record[2] or nil,
				place = seller and seller.place, item = item.id, usable = not wrongSide })
		end
	end

	for _, item in ipairs(source.items) do
		local info = ns.GetItem(item.id)
		if info and info.bind ~= Enum.ItemBind.OnAcquire and info.bind ~= Enum.ItemBind.Quest then
			local median, days = ns.GetRecentMedian(item.id, MEDIAN_DAYS)
			if median then
				Add({ kind = "auction", title = "Auction house",
					detail = ("%d-day median, seen on %d %s"):format(MEDIAN_DAYS, days, days == 1 and "day" or "days"),
					short = "Auction house", cost = median, item = item.id })
			else
				Add({ kind = "auction", title = "Auction house", detail = ("None seen in %d days"):format(MEDIAN_DAYS),
					short = "Auction house", item = item.id, usable = false })
			end
		end
	end

	for _, item in ipairs(source.items) do
		for _, id in ipairs(item.Q or {}) do
			local line = FindLine("q" .. id)
			if line then
				local title, level, giver = line:match("^q%d+|([^|]*)|(%d*)|(%d*)$")
				local creature = tonumber(giver) and Place(tonumber(giver))
				local letter = (UnitFactionGroup("player") or ""):sub(1, 1)
				-- A quest giver on neither side's list is most likely open to all.
				local wrongSide = creature and creature.side ~= "" and not creature.side:find(letter, 1, true)
				local where = creature and Where(creature)
				Add({ kind = "quest", title = "Quest: " .. title, short = "Quest" .. (where and ": " .. where or ""),
					detail = (level ~= "" and "Level " .. level or "") .. (creature and (level ~= "" and ", from " or "From ") .. creature.name or "")
						.. (where and ", " .. where or "") .. (wrongSide and " (other faction)" or ""),
					place = creature and creature.place, item = item.id, usable = not wrongSide })
			end
		end
	end

	for _, item in ipairs(source.items) do
		for _, record in ipairs(item.D or {}) do
			local creature = Place(record[1])
			if creature then
				local where = Where(creature)
				local chance = record[2] and record[2] > 0 and ("%.3g%% chance"):format(record[2] / 100) or "Chance unknown"
				Add({ kind = "drop", title = "Drops from " .. creature.name, short = "Drop: " .. (where or creature.name),
					detail = chance .. (where and ", " .. where or ""), place = creature.place, item = item.id })
			end
		end
		if item.W then
			Add({ kind = "world", title = "World drop", detail = "Many different creatures, rarely", short = "World drop", item = item.id })
		end
		if item.O then
			Add({ kind = "object", title = "Found in " .. item.O, detail = "Opened in the world", short = "Found in objects", item = item.id })
		end
	end
	return ways
end

-- Kept until prices, bags or your place may have changed; see ClearSources.
local cache = {}

function ns.ClearSources()
	wipe(cache)
	round = round + 1
end

-- { ways, best = the first way you can use, cost = cheapest known price, skill }
function ns.GetRecipeSources(recipeID)
	local known = cache[recipeID]
	if known then
		return known
	end
	local source = Source(recipeID)
	known = { ways = Build(recipeID), skill = source and source.skill }
	for _, way in ipairs(known.ways) do
		if way.usable then
			known.best = known.best or way
			if way.cost and (not known.cost or way.cost < known.cost) then
				known.cost = way.cost
			end
		end
	end
	if not known.best then
		-- The game describes some sources itself, but not for every recipe.
		local ok, text = pcall(C_TradeSkillUI.GetRecipeSourceText, recipeID)
		text = ok and type(text) == "string" and text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|T.-|t", ""):gsub("|n", " "):gsub("%s+", " ")
		if text and text ~= "" and text ~= " " then
			known.best = { kind = "game", title = "Source", detail = text, short = text, usable = true }
			table.insert(known.ways, 1, known.best)
		end
	end
	cache[recipeID] = known
	return known
end
