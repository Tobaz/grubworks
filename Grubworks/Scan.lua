local _, ns = ...

-- Recipes can only be read while a profession window is open, so each one is
-- saved the first time you open it and kept for later sessions.

local scannedThisSession = {}
local SyncKnown

local function ReadProfessionList()
	local list, complete = {}, true
	for _, index in pairs({ GetProfessions() }) do
		local name, icon, rank, _, _, spellOffset, skillLine = GetProfessionInfo(index)
		local spell = spellOffset and C_SpellBook.GetSpellBookItemInfo(spellOffset + 1, Enum.SpellBookSpellBank.Player)
		complete = complete and name ~= nil and spell ~= nil and spell.spellID ~= nil
		if name and spell and spell.spellID and C_TradeSkillUI.CanTradeSkillShowCraftingUI(spell.spellID) then
			list[#list + 1] = { skillLine = skillLine, name = name, icon = icon, rank = rank }
		end
	end
	table.sort(list, function(a, b)
		return a.skillLine < b.skillLine
	end)
	return list, complete
end

local professionList, professionKey

function ns.GetProfessionList()
	if not professionList then
		local list, complete = ReadProfessionList()
		if #list == 0 or not complete then
			return list -- the game may still be loading, so ask again next time
		end
		professionList = list
	end
	return professionList
end

-- This fires on every skill point, but prices and recipes only need working out
-- again when a profession was learned or dropped.
ns.On("SKILL_LINES_CHANGED", function()
	professionList = nil
	local lines = {}
	for index, profession in ipairs(ns.GetProfessionList()) do
		lines[index] = profession.skillLine
	end
	local key = table.concat(lines, ",")
	if key ~= professionKey then
		professionKey = key
		wipe(scannedThisSession)
		SyncKnown()
		ns.Invalidate()
	else
		ns.RefreshOwned()
	end
end)

-- What each character can craft, shared by all of them, so that the crafting
-- queue also makes sense on a character that does not know the recipe.
-- known[recipeID] = a recipe as saved below, plus skill and by = { [character GUID] = true }
function SyncKnown()
	local guid, known, have = UnitGUID("player"), ns.db.known, {}
	ns.GetProfessionList()
	for _, profession in ipairs(professionList or {}) do
		have[profession.skillLine] = true
	end
	for id, entry in pairs(known) do
		local data = ns.charDB.professions[entry.skill]
		local mine = data and data.recipes[id]
		-- Without a complete list of professions nothing can be called forgotten.
		if entry.by[guid] and professionList and not (have[entry.skill] and mine and mine.learned) then
			entry.by[guid] = nil
			if not next(entry.by) then
				known[id] = nil
			end
		end
	end
	for skillLine, data in pairs(ns.charDB.professions) do
		if have[skillLine] then
			for id, recipe in pairs(data.recipes) do
				if recipe.learned then
					local by = known[id] and known[id].by or {}
					by[guid] = true
					known[id] = { id = id, name = recipe.name, icon = recipe.icon, learned = true, out = recipe.out, min = recipe.min,
						max = recipe.max, reagents = recipe.reagents, cd = recipe.cd, skill = skillLine, by = by }
				end
			end
		end
	end
end
ns.On("PLAYER_LOGIN", function()
	SyncKnown()
end)

function ns.ForgetKnown(guid)
	ns.db.cooldowns[guid] = nil
	for id, entry in pairs(ns.db.known) do
		entry.by[guid] = nil
		if not next(entry.by) then
			ns.db.known[id] = nil
		end
	end
end

local function OpenSkillLine()
	local info = C_TradeSkillUI.GetChildProfessionInfo()
	if not info or info.professionID == 0 then
		info = C_TradeSkillUI.GetBaseProfessionInfo()
	end
	if info and info.professionID ~= 0 then
		return info.parentProfessionID or info.professionID
	end
end

-- The profession window that is open and usable for your own crafts, if any.
function ns.GetOpenSkillLine()
	if C_TradeSkillUI.IsTradeSkillReady() and not C_TradeSkillUI.IsTradeSkillLinked()
		and not C_TradeSkillUI.IsTradeSkillGuild() and not C_TradeSkillUI.IsNPCCrafting() then
		return OpenSkillLine()
	end
end

local function ReadRecipe(recipeID)
	local info = C_TradeSkillUI.GetRecipeInfo(recipeID)
	if not info or info.isDummyRecipe or info.isRecraft or info.isSalvageRecipe or info.isGatheringRecipe then
		return
	end
	local schematic = C_TradeSkillUI.GetRecipeSchematic(recipeID, false)
	if not schematic then
		return
	end

	local output = schematic.outputItemID
	if not output then
		local data = C_TradeSkillUI.GetRecipeOutputItemData(recipeID)
		output = data and data.itemID
	end
	if not output then
		return -- enchants cast straight onto gear have nothing to sell
	end

	local reagents = {}
	for _, slot in ipairs(schematic.reagentSlotSchematics) do
		if slot.reagentType == Enum.CraftingReagentType.Basic and slot.required ~= false then
			local reagent = slot.reagents[1]
			if not reagent or not reagent.itemID then
				return -- paid for with a currency, which has no gold price
			end
			reagents[#reagents + 1] = { reagent.itemID, slot.quantityRequired }
		end
	end
	if #reagents == 0 then
		return
	end

	local cooldown, isDayCooldown = C_TradeSkillUI.GetRecipeCooldown(recipeID)
	return {
		id = recipeID,
		name = info.name,
		icon = info.icon,
		learned = info.learned,
		out = output,
		min = schematic.quantityMin,
		max = schematic.quantityMax,
		reagents = reagents,
		cd = (ns.COOLDOWN_RECIPES[recipeID] or isDayCooldown or (cooldown and cooldown > 60)
			or GetSpellBaseCooldown and (GetSpellBaseCooldown(recipeID) or 0) > 60000) and true or nil,
	}
end

ns.ReadRecipe = ReadRecipe

local function Scan()
	if not C_TradeSkillUI.IsTradeSkillReady() or C_TradeSkillUI.IsDataSourceChanging()
		or C_TradeSkillUI.IsTradeSkillLinked() or C_TradeSkillUI.IsTradeSkillGuild() or C_TradeSkillUI.IsNPCCrafting() then
		return -- someone else's recipes, or not loaded yet
	end
	local skillLine = OpenSkillLine()
	if not skillLine or scannedThisSession[skillLine] then
		return
	end

	local recipes, count = {}, 0
	for _, recipeID in ipairs(C_TradeSkillUI.GetAllRecipeIDs() or {}) do
		local recipe = ReadRecipe(recipeID)
		if recipe then
			recipes[recipeID] = recipe
			count = count + 1
		end
	end
	if count == 0 then
		return
	end

	scannedThisSession[skillLine] = true
	ns.reagentSet = nil
	ns.charDB.professions[skillLine] = { recipes = recipes, scanned = GetServerTime() }
	SyncKnown()
	ns.Invalidate()
end

local ScanSoon = ns.Debounce(0.3, Scan)

ns.On("TRADE_SKILL_SHOW", ScanSoon)
ns.On("TRADE_SKILL_LIST_UPDATE", ScanSoon)
ns.On("NEW_RECIPE_LEARNED", function(recipeID)
	-- Unlearned recipes are saved too, so a new one can be switched on right
	-- away. The next time the profession opens, the full list is read again.
	for _, data in pairs(ns.charDB.professions) do
		local recipe = data.recipes[recipeID]
		if recipe then
			recipe.learned = true
			SyncKnown()
			ns.Invalidate()
		end
	end
	wipe(scannedThisSession)
	ScanSoon()
end)

-- Merchant prices: only unlimited stock bought with plain money is a price you
-- can count on for a batch.
local function ReadMerchant()
	local changed = false
	for index = 1, GetMerchantNumItems() do
		local itemID = GetMerchantItemID(index)
		local info = itemID and C_MerchantFrame.GetItemInfo(index)
		if info and info.price > 0 and info.numAvailable == -1 and not info.hasExtendedCost then
			local each = info.price / math.max(1, info.stackCount)
			if ns.db.vendor[itemID] ~= each then
				ns.db.vendor[itemID] = each
				changed = true
			end
		end
	end
	if changed then
		ns.Invalidate()
	end
end

local ReadMerchantSoon = ns.Debounce(0.2, ReadMerchant)
ns.On("MERCHANT_SHOW", ReadMerchantSoon)
ns.On("MERCHANT_UPDATE", ReadMerchantSoon)
