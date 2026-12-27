local _, ns = ...

-- Finding the recipe behind an item, also when you do not know it.

-- One line of RecipeData.lua as a recipe, like the ones Scan.lua saves.
function ns.ParseRecipe(line)
	local id, out, reagentText = line:match("^(%d+)|O(%d+)|([^|]*)|")
	local reagents, incomplete = {}, nil
	for itemID, count in reagentText:gmatch("(%d+):(%d+)") do
		reagents[#reagents + 1] = { tonumber(itemID), tonumber(count) }
		incomplete = incomplete or count == "0" or nil
	end
	-- The data does not say how many a craft makes.
	return { id = tonumber(id), out = tonumber(out), min = 1, max = 1, guessedYield = true,
		incomplete = incomplete, reagents = reagents }
end

-- The lines holding a piece of text, found without splitting the whole file.
function ns.FindRecipeLines(text)
	local data, lines, from = ns.GetData("recipes"), {}, 1
	while true do
		local at = data:find(text, from, true)
		if not at then
			return lines
		end
		local first = at
		while first > 1 and data:byte(first - 1) ~= 10 do
			first = first - 1
		end
		local last = (data:find("\n", at, true) or #data + 1) - 1
		lines[#lines + 1] = data:sub(first, last)
		from = last + 1
	end
end

-- Every item that the recipes of a profession use, as a set. No profession: of all of them.
local reagentSets = {}

function ns.GetBundledReagents(skillLine)
	local key = skillLine or 0
	if not reagentSets[key] then
		local set = {}
		for profession, recipes in ns.GetData("recipes"):gmatch("#(%d+)\n([^#]*)") do
			if not skillLine or tonumber(profession) == skillLine then
				for itemID in recipes:gmatch("(%d+):%d") do
					set[tonumber(itemID)] = true
				end
			end
		end
		reagentSets[key] = set
	end
	return reagentSets[key]
end

-- Best source first: what the profession window showed this character, then
-- what the game says when asked, then the bundled data. nil if none is complete.
local function Improve(recipe)
	local saved = ns.FindRecipe(recipe.id)
	if saved then
		return saved
	end
	local ok, live = pcall(ns.ReadRecipe, recipe.id)
	if ok and live and live.min and live.min > 0 then
		return live
	end
	return not recipe.incomplete and recipe or nil
end

local rows, items, taught = {}, {}, {}
local knownRows = {} -- by recipe, for those only another character knows

function ns.ClearRecipeCache()
	wipe(rows)
	wipe(knownRows)
	wipe(items)
	wipe(taught)
end

local function Row(recipe)
	if not rows[recipe.id] then
		rows[recipe.id] = ns.BuildRow(recipe)
	end
	return rows[recipe.id]
end

-- The row for a recipe in db.known.
function ns.GetKnownRow(recipe)
	if not knownRows[recipe] then
		knownRows[recipe] = ns.BuildRow(recipe, { skillLine = recipe.skill, name = C_TradeSkillUI.GetTradeSkillDisplayName(recipe.skill) },
			ns.GetResolverFor(recipe))
	end
	return knownRows[recipe]
end

-- The recipe that makes an item: one you know if there is one, then the cheapest.
function ns.GetRowForItem(itemID)
	if items[itemID] == nil then
		local best
		local function Consider(recipe)
			local row = Row(recipe)
			local known, bestKnown = recipe.learned or false, best and best.recipe.learned or false
			if not best or (known and not bestKnown)
				or (known == bestKnown and (row.cost or math.huge) < (best.cost or math.huge)) then
				best = row
			end
		end
		for _, profession in ipairs(ns.GetProfessionList()) do
			local data = ns.charDB.professions[profession.skillLine]
			for _, recipe in pairs(data and data.recipes or {}) do
				if recipe.out == itemID then
					Consider(recipe)
				end
			end
		end
		for _, line in ipairs(ns.FindRecipeLines("|O" .. itemID .. "|")) do
			local recipe = Improve(ns.ParseRecipe(line))
			if recipe then
				Consider(recipe)
			end
		end
		items[itemID] = best or false
	end
	return items[itemID] or nil
end

-- The recipe that a pattern, plans, formula and so on teaches.
function ns.GetRowTaughtBy(itemID)
	if taught[itemID] == nil then
		local line = ns.FindRecipeLines("I" .. itemID .. ",")[1]
		local recipe = line and Improve(ns.ParseRecipe(line))
		taught[itemID] = recipe and Row(recipe) or false
	end
	return taught[itemID] or nil
end
