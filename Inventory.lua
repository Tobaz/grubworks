local _, ns = ...

-- What each of your characters is carrying. The game only lets an addon look
-- at the character you are playing, so every character saves its own snapshot
-- and the others are read back from there. Bank contents can only be read while
-- the bank is open, so they are as fresh as the last visit.

local FIRST_BAG, LAST_BAG = Enum.BagIndex.Backpack, Enum.BagIndex.ReagentBag
local FIRST_BANK, LAST_BANK = Enum.BagIndex.CharacterBankTab_1, Enum.BagIndex.CharacterBankTab_9

local playerGUID
local bankOpen = false

local function CountItems(first, last)
	local items, slots = {}, 0
	for container = first, last do
		local size = C_Container.GetContainerNumSlots(container)
		slots = slots + size
		for slot = 1, size do
			local info = C_Container.GetContainerItemInfo(container, slot)
			if info and info.itemID then
				items[info.itemID] = (items[info.itemID] or 0) + info.stackCount
			end
		end
	end
	return items, slots
end

-- While a merchant is open, crafted items leaving the bags were sold to them,
-- and any that come back were bought back.
local merchantOpen, merchantClosed = false, 0
local soldHere = {} -- itemID -> sold during this visit

local function NoteVendorSales(before, after)
	if not merchantOpen and GetTime() - merchantClosed > 0.5 or ns.IsCrafting() then
		return
	end
	local function Compare(itemID)
		local change = (before[itemID] or 0) - (after[itemID] or 0)
		if change < 0 then
			change = -math.min(-change, soldHere[itemID] or 0)
		end
		local info = change ~= 0 and ns.GetItem(itemID)
		if info and info.sell and info.sell > 0 then
			soldHere[itemID] = (soldHere[itemID] or 0) + change
			ns.RecordVendorSale(info.name, change, info.sell)
		end
	end
	for itemID in pairs(before) do
		Compare(itemID)
	end
	for itemID in pairs(after) do
		if not before[itemID] then
			Compare(itemID)
		end
	end
end

local function Snapshot()
	if not playerGUID then
		return
	end
	local mine = ns.db.inventory[playerGUID]
	local bags, bagSlots = CountItems(FIRST_BAG, LAST_BAG)
	if bagSlots > 0 then -- zero means the bags are not readable right now
		if mine.bags then
			NoteVendorSales(mine.bags, bags)
		end
		mine.bags = bags
	end
	if bankOpen then
		local bank, bankSlots = CountItems(FIRST_BANK, LAST_BANK)
		if bankSlots > 0 then
			mine.bank = bank
		end
	end
	if ns.RefreshOwned then
		ns.RefreshOwned()
	end
end

local SnapshotSoon = ns.Debounce(0.2, Snapshot)

function ns.GetMyInventory()
	return playerGUID and ns.db.inventory[playerGUID]
end

-- Characters in WoW Forever have a surname, which mail needs. It is nil for one
-- that has not logged in since surnames were saved.
function ns.GetFullName(character)
	return character.surname and character.name .. " " .. character.surname or character.name
end

-- The first name, with the surname when you want it or two of yours share the first.
function ns.GetDisplayName(character)
	local full = ns.db.options.fullNames
	if not full and character.surname then
		for _, other in pairs(ns.db.inventory) do
			full = full or other ~= character and other.name == character.name
		end
	end
	return full and ns.GetFullName(character) or character.name
end

-- Name and surname of this character.
local function ReadName()
	local name, surname = UnitName("player")
	if name and (not surname or surname == "") then
		local first, last = name:match("^(%S+)%s+(.+)$")
		name, surname = first or name, last
	end
	return name, surname
end

-- For characters that were deleted or renamed, whose stock would count forever.
function ns.ForgetCharacter(name)
	local found, count = nil, 0
	for guid, character in pairs(ns.db.inventory) do
		if guid ~= playerGUID and character.name then
			if ns.GetFullName(character):lower() == name then
				found, count = guid, 1
				break
			elseif character.name:lower() == name then
				found, count = guid, count + 1
			end
		end
	end
	if count > 1 then
		ns.Print("More than one of your characters has that first name. Add the surname.")
	elseif found then
		local full = ns.GetFullName(ns.db.inventory[found])
		ns.db.inventory[found] = nil
		ns.ForgetKnown(found)
		ns.Print(("Forgot everything %s was holding."):format(full))
		ns.Invalidate()
	else
		ns.Print("No other character with that name is saved.")
	end
end

-- What all your characters have together, leaving out what is up for auction.
-- The character you are playing is counted live.
function ns.CountEverywhere(itemID)
	local total = ns.CountOwned(itemID)
	for guid, character in pairs(ns.db.inventory) do
		total = total + (character.mail and character.mail[itemID] or 0)
		if guid ~= playerGUID then
			total = total + (character.bags and character.bags[itemID] or 0) + (character.bank and character.bank[itemID] or 0)
		end
	end
	return total
end

-- Returns the holders of an item (this character first, then the largest
-- stash) and the total across all characters. With includeAway, items on the
-- auction house or in the mail count too: right for finished goods, wrong for
-- materials, which you cannot craft with until they are back in your bags.
function ns.GetHolders(itemID, includeAway)
	local holders, total = {}, 0
	for guid, character in pairs(ns.db.inventory) do
		local bags = character.bags and character.bags[itemID] or 0
		local bank = character.bank and character.bank[itemID] or 0
		local listed, ended, mail = 0, 0, 0
		if includeAway then
			listed, ended, mail = ns.CountAway(character, itemID)
		end
		local count = bags + bank + listed + ended + mail
		if count > 0 then
			holders[#holders + 1] = {
				name = character.name and ns.GetDisplayName(character), class = character.class, current = guid == playerGUID,
				bags = bags, bank = bank, listed = listed, ended = ended, mail = mail, count = count,
			}
			total = total + count
		end
	end
	table.sort(holders, function(a, b)
		if a.current ~= b.current then
			return a.current
		end
		if a.count ~= b.count then
			return a.count > b.count
		end
		return a.name < b.name
	end)
	return holders, total
end

-- How far the materials you already have would go towards a recipe.
-- crafts: with this character's materials; craftsAll: with everyone's pooled;
-- any: at least one material is in stock somewhere.
function ns.GetMaterialsOnHand(recipe)
	local result = { crafts = math.huge, craftsAll = math.huge, any = false, reagents = {} }
	for _, reagent in ipairs(recipe.reagents) do
		local itemID, need = reagent[1], reagent[2]
		local mine, others, holders = ns.CountOwned(itemID), 0, {}
		for _, holder in ipairs(ns.GetHolders(itemID)) do
			if not holder.current then
				others = others + holder.count
				holders[#holders + 1] = holder
			end
		end
		result.crafts = math.min(result.crafts, math.floor(mine / need))
		result.craftsAll = math.min(result.craftsAll, math.floor((mine + others) / need))
		result.any = result.any or mine + others > 0
		result.reagents[#result.reagents + 1] = { id = itemID, need = need, mine = mine, others = others, holders = holders }
	end
	return result
end

ns.On("PLAYER_LOGIN", function()
	playerGUID = UnitGUID("player")
	local mine = ns.db.inventory[playerGUID] or {}
	ns.db.inventory[playerGUID] = mine
	mine.name, mine.surname = ReadName()
	mine.class = select(2, UnitClass("player"))
	SnapshotSoon()
end)

local function BankOpened()
	bankOpen = true
	SnapshotSoon()
end

local function BankClosed()
	bankOpen = false
end

local function IsBank(interaction)
	return interaction == Enum.PlayerInteractionType.Banker or interaction == Enum.PlayerInteractionType.CharacterBanker
end

ns.On("BAG_UPDATE_DELAYED", SnapshotSoon)
ns.On("MERCHANT_SHOW", function()
	merchantOpen = true
	wipe(soldHere)
end)
ns.On("MERCHANT_CLOSED", function()
	merchantOpen, merchantClosed = false, GetTime()
end)
ns.On("PLAYERBANKSLOTS_CHANGED", SnapshotSoon)
ns.On("BANKFRAME_OPENED", BankOpened)
ns.On("BANKFRAME_CLOSED", BankClosed)
ns.On("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", function(interaction)
	if IsBank(interaction) then
		BankOpened()
	end
end)
ns.On("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", function(interaction)
	if IsBank(interaction) then
		BankClosed()
	end
end)
