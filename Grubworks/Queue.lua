local _, ns = ...

-- The crafting queue: { id = recipeID, count = crafts left }, shared by all your
-- characters. Components that have to be crafted first are not stored; they are
-- worked out again each time from what your characters have.

local casting     -- recipe being cast right now
local stepRecipe  -- set when Craft Next started a material, not a queued item

local function Changed()
	if ns.RefreshOwned then
		ns.RefreshOwned()
	end
end

local function GetQueue()
	return ns.db.queue
end
ns.GetQueue = GetQueue

-- Queues used to be saved per character.
ns.On("PLAYER_LOGIN", function()
	for _, entry in ipairs(ns.charDB.queue or {}) do
		ns.QueueAdd(entry.id, entry.count)
	end
	ns.charDB.queue = nil
end)

-- A recipe of this character. Only professions you still have: queued items from
-- a dropped one stay saved, but must not be offered for crafting.
function ns.FindRecipe(recipeID)
	for _, profession in ipairs(ns.GetProfessionList()) do
		local data = ns.charDB.professions[profession.skillLine]
		if data and data.recipes[recipeID] then
			return data.recipes[recipeID], profession.skillLine
		end
	end
end

-- The recipe and its profession, if this character can craft it.
local function FindOwn(recipeID)
	local recipe, skillLine = ns.FindRecipe(recipeID)
	if recipe and recipe.learned then
		return recipe, skillLine
	end
end

function ns.CanCraft(recipeID)
	return FindOwn(recipeID) ~= nil
end

-- A recipe that any of your characters knows, and its profession.
function ns.GetRecipe(recipeID)
	local recipe, skillLine = FindOwn(recipeID)
	if recipe then
		return recipe, skillLine
	end
	local known = ns.db.known[recipeID]
	if known then
		return known, known.skill
	end
end

-- The name in class colors, "You" for this character, or nil if nothing is saved.
local function CrafterName(guid)
	local character = ns.db.inventory[guid]
	if character and character.name then
		local color = RAID_CLASS_COLORS[character.class]
		local name = guid == UnitGUID("player") and "You" or ns.GetDisplayName(character)
		return color and color:WrapTextInColorCode(name) or name
	end
end

-- A plain name, and one in class colors with "You" for this character.
function ns.GetCharacterName(guid)
	local character = ns.db.inventory[guid]
	return character and character.name and ns.GetDisplayName(character) or "?", CrafterName(guid) or "Another character"
end

-- "Grubcoin", or "You, Lackjaw", in class colors, and how many there are.
function ns.GetCrafterNames(recipeID)
	local names, mine, known = {}, nil, ns.db.known[recipeID]
	for guid in pairs(known and known.by or {}) do
		local name = CrafterName(guid)
		if name and guid == UnitGUID("player") then
			mine = name
		elseif name then
			names[#names + 1] = name
		end
	end
	table.sort(names)
	if mine then
		table.insert(names, 1, mine)
	end
	return #names > 0 and table.concat(names, ", ") or "another character", #names
end

-- Other characters' recipes. Each character remembers whether to list them.
function ns.ShowsAlts()
	return ns.charDB.altRecipes == true
end

-- What only your other characters can craft.
function ns.GetAltRecipes()
	local list = {}
	for id, known in pairs(ns.db.known) do
		if not ns.CanCraft(id) then
			list[#list + 1] = known
		end
	end
	return list
end

-- Your own professions, and those of your other characters if they are listed.
function ns.GetShownProfessions()
	if not ns.ShowsAlts() then
		return ns.GetProfessionList()
	end
	local list, seen = {}, {}
	for _, profession in ipairs(ns.GetProfessionList()) do
		list[#list + 1] = profession
		seen[profession.skillLine] = true
	end
	for _, known in ipairs(ns.GetAltRecipes()) do
		if not seen[known.skill] then
			seen[known.skill] = true
			list[#list + 1] = { skillLine = known.skill, name = C_TradeSkillUI.GetTradeSkillDisplayName(known.skill),
				icon = C_TradeSkillUI.GetTradeSkillTexture(known.skill) }
		end
	end
	table.sort(list, function(a, b)
		return a.skillLine < b.skillLine
	end)
	return list
end

local function IndexOf(recipeID)
	for index, entry in ipairs(GetQueue()) do
		if entry.id == recipeID then
			return index, entry
		end
	end
end

function ns.QueuedCount(recipeID)
	local _, entry = IndexOf(recipeID)
	return entry and entry.count or 0
end

function ns.QueueAdd(recipeID, count)
	local index, entry = IndexOf(recipeID)
	if entry then
		entry.count = math.min(999, entry.count + count)
		if entry.count <= 0 then
			table.remove(GetQueue(), index)
		end
	elseif count > 0 then
		table.insert(GetQueue(), { id = recipeID, count = math.min(999, count) })
	end
	Changed()
end

function ns.QueueRemove(recipeID)
	local index = IndexOf(recipeID)
	if index then
		table.remove(GetQueue(), index)
		Changed()
	end
end

-- Put an entry at a place in the queue. Out of range means the nearest end.
function ns.QueueMoveTo(recipeID, place)
	local index, entry = IndexOf(recipeID)
	if index then
		local queue = GetQueue()
		table.remove(queue, index)
		table.insert(queue, math.max(1, math.min(#queue + 1, place)), entry)
		Changed()
	end
end

-- Put an entry right before or after another one.
function ns.QueueMoveNextTo(recipeID, otherID, after)
	local index, other = IndexOf(recipeID), IndexOf(otherID)
	if index and other and index ~= other then
		if index < other then
			other = other - 1 -- taking it out moves the rest up
		end
		ns.QueueMoveTo(recipeID, after and other + 1 or other)
	end
end

-- The queue split by who crafts what, so that each character is one visit:
-- { guid, name, mine, entries, steps }. This character comes first and gets all
-- it can craft. Something several others know goes to the one with the most work.
-- steps: the components of a plan, to be split the same way; may be left out.
function ns.GetQueueGroups(steps)
	local me, groups, byGUID, work = UnitGUID("player"), {}, {}, {}
	for _, entry in ipairs(GetQueue()) do
		for guid in pairs(ns.db.known[entry.id] and ns.db.known[entry.id].by or {}) do
			work[guid] = (work[guid] or 0) + 1
		end
	end
	local function GroupFor(recipeID)
		local best = ns.CanCraft(recipeID) and me or nil
		if not best then
			for guid in pairs(ns.db.known[recipeID] and ns.db.known[recipeID].by or {}) do
				local more = best and (work[guid] or 0) - (work[best] or 0)
				if not best or more > 0 or more == 0 and guid < best then
					best = guid
				end
			end
		end
		best = best or "?"
		if not byGUID[best] then
			local group = { guid = best, name = CrafterName(best) or "Another character", mine = best == me, entries = {}, steps = {} }
			byGUID[best] = group
			table.insert(groups, group.mine and 1 or #groups + 1, group)
		end
		return byGUID[best]
	end
	for _, entry in ipairs(GetQueue()) do
		if ns.GetRecipe(entry.id) then
			table.insert(GroupFor(entry.id).entries, entry)
		end
	end
	for _, step in ipairs(steps or {}) do
		table.insert(GroupFor(step.recipe.id).steps, step)
	end
	return groups
end

-- Up or down among the items of the same character, since those are listed together.
function ns.QueueMoveBy(recipeID, offset)
	for _, group in ipairs(ns.GetQueueGroups()) do
		for index, entry in ipairs(group.entries) do
			if entry.id == recipeID then
				local place = math.max(1, math.min(#group.entries, index + offset))
				ns.QueueMoveNextTo(recipeID, group.entries[place].id, offset > 0)
				return
			end
		end
	end
end

-- Whether a queued item shows the components it needs.
function ns.IsEntryOpen(entry)
	if entry.open == nil then
		return ns.db.options.showComponents
	end
	return entry.open
end

function ns.ToggleEntryOpen(entry)
	entry.open = not ns.IsEntryOpen(entry)
	Changed()
end

function ns.ResetOpenEntries()
	for _, entry in ipairs(GetQueue()) do
		entry.open = nil
	end
end

function ns.QueueClear()
	wipe(GetQueue())
	Changed()
end

-- Components may be crafted by whoever crafts the queued items: this character
-- where it can, otherwise the ones who know the recipe. That way the plan is the
-- same on every character.
local queueResolver, queueKey, queueBase

-- crafters: a set of GUIDs. usesOwn: this character helps as well.
local function NewCrafterResolver(crafters, usesOwn)
	local makers = {}
	for id, known in pairs(ns.db.known) do
		local wanted = usesOwn and ns.CanCraft(id)
		for guid in pairs(known.by) do
			wanted = wanted or crafters[guid]
		end
		if wanted then
			makers[known.out] = makers[known.out] or {}
			table.insert(makers[known.out], (ns.GetRecipe(id)))
		end
	end
	return ns.NewResolver(makers)
end

-- The resolver for one recipe: another character's costs what it costs them,
-- with the components they can craft.
local altResolvers, altBase = {}, nil

function ns.GetResolverFor(recipe)
	local base, known = ns.GetResolver(), ns.db.known[recipe.id]
	if not known or not recipe.learned or ns.CanCraft(recipe.id) then
		return base
	end
	if altBase ~= base then
		altResolvers, altBase = {}, base
	end
	local keys = {}
	for guid in pairs(known.by) do
		keys[#keys + 1] = guid
	end
	table.sort(keys)
	local key = table.concat(keys, ",")
	altResolvers[key] = altResolvers[key] or NewCrafterResolver(known.by, false)
	return altResolvers[key]
end

-- What counts as owned for a recipe. For another character's that is what all
-- of you have, as in the queue.
function ns.GetCounterFor(recipe)
	if recipe.learned and not ns.CanCraft(recipe.id) then
		return ns.CountEverywhere, true
	end
	return ns.CountOwned, false
end

local function GetQueueResolver()
	local crafters, keys = {}, {}
	for _, entry in ipairs(GetQueue()) do
		if not FindOwn(entry.id) then
			for guid in pairs(ns.db.known[entry.id] and ns.db.known[entry.id].by or {}) do
				if not crafters[guid] then
					crafters[guid] = true
					keys[#keys + 1] = guid
				end
			end
		end
	end
	local base = ns.GetResolver() -- replaced whenever prices or recipes change
	if #keys == 0 then
		return base
	end
	table.sort(keys)
	local usesOwn = false
	for _, entry in ipairs(GetQueue()) do
		usesOwn = usesOwn or ns.CanCraft(entry.id)
	end
	local key = table.concat(keys, ",") .. tostring(usesOwn)
	if queueBase ~= base or queueKey ~= key then
		queueResolver, queueKey, queueBase = NewCrafterResolver(crafters, usesOwn), key, base
	end
	return queueResolver
end

-- One plan for the whole queue, so shared materials are only counted once. It
-- counts what all your characters have; lines are marked pooled for that reason.
function ns.GetQueuePlan()
	local jobs = {}
	for _, entry in ipairs(GetQueue()) do
		local recipe = ns.GetRecipe(entry.id)
		if recipe then
			jobs[#jobs + 1] = { recipe = recipe, crafts = entry.count }
		end
	end
	local plan = GetQueueResolver():PlanAll(jobs, ns.CountEverywhere)
	for _, line in ipairs(plan.buy) do
		line.pooled = true
	end
	return plan
end

-- How many times a recipe can be crafted right now. The game knows best, but
-- only answers for the open profession; otherwise count what is in the bags.
function ns.CountReady(recipe, skillLine)
	if recipe.cd and ns.GetCooldownWait(recipe.id) > 0 then
		return 0
	end
	if skillLine == ns.GetOpenSkillLine() then
		return C_TradeSkillUI.GetCraftableCount(recipe.id) or 0
	end
	local ready = math.huge
	for _, reagent in ipairs(recipe.reagents) do
		ready = math.min(ready, math.floor((C_Item.GetItemCount(reagent[1]) or 0) / reagent[2]))
	end
	return ready
end

-- The same for another character, from what was in its bags when last played.
-- withMail: and what you have sent it, or what was in its mailbox.
function ns.CountReadyFor(recipe, guid, withMail)
	local character, ready = ns.db.inventory[guid] or {}, math.huge
	for _, reagent in ipairs(recipe.reagents) do
		local count = character.bags and character.bags[reagent[1]] or 0
		if withMail and character.mail then
			count = count + (character.mail[reagent[1]] or 0)
		end
		ready = math.min(ready, math.floor(count / reagent[2]))
	end
	return ready
end

local function Pick(steps, entries)
	local open = ns.GetOpenSkillLine()
	local function SkillLine(recipe)
		return (select(2, ns.FindRecipe(recipe.id)))
	end
	local pick = ns.Pricing.PickNext(steps, entries, function(recipe)
		return ns.CountReady(recipe, SkillLine(recipe))
	end, function(recipe)
		return open ~= nil and SkillLine(recipe) == open
	end)
	if pick then
		pick.skillLine = SkillLine(pick.recipe)
		pick.open = pick.skillLine == open
	end
	return pick
end

-- Returns { recipe, crafts, wanted, step, skillLine, open }, or nil when nothing
-- is ready. See Pricing.PickNext for the order.
function ns.GetNextCraft(plan)
	local entries, steps = {}, {}
	for _, entry in ipairs(GetQueue()) do
		local recipe = FindOwn(entry.id)
		if recipe then
			entries[#entries + 1] = { recipe = recipe, crafts = entry.count }
		end
	end
	for _, step in ipairs(plan.steps) do
		if ns.CanCraft(step.recipe.id) then
			steps[#steps + 1] = step
		end
	end
	return Pick(steps, entries)
end

-- The same for one queued recipe, out of turn: the item itself if any can be
-- made right now, otherwise the materials that have to be crafted for it.
function ns.GetEntryCraft(recipeID)
	local recipe, count = FindOwn(recipeID), ns.QueuedCount(recipeID)
	if not recipe or count == 0 then
		return nil
	end
	return Pick({}, { { recipe = recipe, crafts = count } })
		or Pick(ns.GetResolver():Plan(recipe, count, ns.CountOwned).steps, {})
end

function ns.IsCrafting()
	return casting ~= nil
end

-- Must be called from a click: the game only allows crafting on player input.
local function Craft(nextCraft)
	if casting or not nextCraft then
		return
	end
	if not nextCraft.open then
		C_TradeSkillUI.OpenTradeSkill(nextCraft.skillLine)
		return
	end
	stepRecipe = nextCraft.step and nextCraft.recipe.id or nil
	C_TradeSkillUI.CraftRecipe(nextCraft.recipe.id, nextCraft.crafts, {}, nil, nil, false)
end

function ns.CraftNext()
	Craft(ns.GetNextCraft(ns.GetQueuePlan()))
end

-- One material of a queued item, as many as can be made of the number given.
function ns.GetStepCraft(recipeID, count)
	local recipe = FindOwn(recipeID)
	return recipe and Pick({ { recipe = recipe, crafts = count } }, {})
end

function ns.CraftStep(recipeID, count)
	Craft(ns.GetStepCraft(recipeID, count))
end

function ns.CraftEntry(recipeID)
	Craft(ns.GetEntryCraft(recipeID))
end

-- Progress -------------------------------------------------------------------

local function Stopped()
	if casting then
		casting, stepRecipe = nil, nil
		Changed()
	end
end

ns.On("TRADE_SKILL_CRAFT_BEGIN", function(recipeID)
	casting = recipeID
	Changed()
end)

ns.On("UPDATE_TRADESKILL_CAST_STOPPED", function(isScrapping)
	if not isScrapping then
		Stopped()
	end
end)

local castFrame = CreateFrame("Frame")
castFrame:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
castFrame:RegisterUnitEvent("UNIT_SPELLCAST_INTERRUPTED", "player")
castFrame:RegisterUnitEvent("UNIT_SPELLCAST_FAILED", "player")
castFrame:SetScript("OnEvent", function(_, event, _, _, spellID)
	-- Spell IDs are unreadable while the game restricts them, as in combat.
	local readable = not issecretvalue(spellID)
	-- Pressing another ability mid-craft also reports a failure; ignore those.
	local isCraft = not readable or spellID == casting
	if event ~= "UNIT_SPELLCAST_SUCCEEDED" then
		if isCraft then
			Stopped()
		end
		return
	end
	local recipe = readable and ns.charDB and ns.FindRecipe(spellID)
	if recipe then
		ns.TrackCraft(recipe)
		if recipe.cd then
			ns.OnCooldownCraft(spellID)
		end
	end
	if recipe and spellID ~= stepRecipe and ns.QueuedCount(spellID) > 0 then
		ns.QueueAdd(spellID, -1)
		if #GetQueue() == 0 then
			ns.Print("Crafting queue finished.")
			ns.Speak("done")
		end
	end
	if casting and isCraft and C_TradeSkillUI.GetRemainingRecasts() == 0 then
		Stopped()
	end
end)

ns.On("TRADE_SKILL_SHOW", Changed)
ns.On("TRADE_SKILL_LIST_UPDATE", Changed)
ns.On("TRADE_SKILL_CLOSE", function()
	casting, stepRecipe = nil, nil
	Changed()
end)
