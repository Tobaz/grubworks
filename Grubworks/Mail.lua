local _, ns = ...

-- Mails crafting materials to the characters that need them for the queue. The
-- button only fills in the letter; sending it is left to you.

local SUBJECT = "Crafting materials"
local mailButton
local prepared -- the GUID the button last filled in a letter for
local sending -- { guid, items = { [itemID] = count } } between Send and the game's answer

-- What to send ---------------------------------------------------------------

-- Characters on this realm only: elsewhere the name could belong to a stranger.
local function Realm(guid)
	return guid and guid:match("^Player%-(%d+)%-")
end

-- Bag slots by item: { { bag, slot, count, locked }, ... }. Bound items cannot be mailed.
local function ReadBags()
	local slots = {}
	for bag = Enum.BagIndex.Backpack, Enum.BagIndex.ReagentBag do
		for slot = 1, C_Container.GetContainerNumSlots(bag) do
			local info = C_Container.GetContainerItemInfo(bag, slot)
			if info and info.itemID and not info.isBound then
				slots[info.itemID] = slots[info.itemID] or {}
				table.insert(slots[info.itemID], { bag = bag, slot = slot, count = info.stackCount, locked = info.isLocked })
			end
		end
	end
	return slots
end

-- itemID -> how many one character uses for its part of the queue, without what
-- it crafts along the way.
local function GetUse(group)
	local use = {}
	local function Add(recipe, crafts)
		for _, reagent in ipairs(recipe.reagents) do
			use[reagent[1]] = (use[reagent[1]] or 0) + reagent[2] * crafts
		end
	end
	for _, entry in ipairs(group.entries) do
		Add(ns.GetRecipe(entry.id), entry.count)
	end
	for _, step in ipairs(group.steps) do
		Add(step.recipe, step.crafts)
	end
	for _, step in ipairs(group.steps) do
		local out = step.recipe.out
		if use[out] then
			use[out] = use[out] - math.floor(step.crafts * ns.Pricing.Yield(step.recipe))
		end
	end
	return use
end

local function CountHeldBy(character, itemID)
	return (character.bags and character.bags[itemID] or 0) + (character.bank and character.bank[itemID] or 0)
		+ (character.mail and character.mail[itemID] or 0)
end

-- { { guid, name, label, items = { { id, count, banked }, ... } }, ... }: what each
-- of your other characters still needs and you have in your bags. What you need
-- yourself stays here.
function ns.GetMailings(slots)
	local me, mailings, spare = UnitGUID("player"), {}, {}
	if #ns.GetQueue() == 0 then
		return mailings
	end
	for itemID, stacks in pairs(slots or ReadBags()) do
		spare[itemID] = 0
		for _, stack in ipairs(stacks) do
			spare[itemID] = spare[itemID] + stack.count
		end
	end
	local banked = {}
	for itemID, count in pairs(spare) do
		banked[itemID] = math.max(0, ns.CountOwned(itemID) - count)
	end
	local groups = ns.GetQueueGroups(ns.GetQueuePlan().steps)
	for _, group in ipairs(groups) do
		if group.mine then
			for itemID, count in pairs(GetUse(group)) do
				-- The bank covers your own part first.
				local fromBank = math.min(banked[itemID] or 0, math.max(0, count))
				banked[itemID] = (banked[itemID] or 0) - fromBank
				spare[itemID] = math.max(0, (spare[itemID] or 0) - math.max(0, count - fromBank))
			end
		end
	end
	for _, group in ipairs(groups) do
		local character = ns.db.inventory[group.guid]
		if not group.mine and character and character.name and Realm(me) and Realm(group.guid) == Realm(me) then
			local items = {}
			for itemID, count in pairs(GetUse(group)) do
				local short = count - CountHeldBy(character, itemID)
				local send = math.min(short, spare[itemID] or 0)
				if send > 0 then
					spare[itemID] = spare[itemID] - send
					items[#items + 1] = { id = itemID, count = send, banked = math.min(short - send, banked[itemID] or 0) }
				end
			end
			if #items > 0 then
				table.sort(items, function(a, b)
					return a.id < b.id
				end)
				mailings[#mailings + 1] = { guid = group.guid, name = ns.GetDisplayName(character), label = group.name, items = items }
			end
		end
	end
	return mailings
end

-- The stacks that make up a number, splitting at most one of them:
-- { { bag, slot, count, split }, ... }
function ns.PickStacks(stacks, count)
	local free, picked = {}, {}
	for _, stack in ipairs(stacks) do
		if not stack.locked then
			free[#free + 1] = stack
		end
	end
	table.sort(free, function(a, b)
		if a.count ~= b.count then
			return a.count > b.count
		end
		return a.bag * 1000 + a.slot < b.bag * 1000 + b.slot
	end)
	local smallest
	for _, stack in ipairs(free) do
		if count > 0 and stack.count <= count then
			picked[#picked + 1] = { bag = stack.bag, slot = stack.slot, count = stack.count }
			count = count - stack.count
		else
			smallest = stack
		end
	end
	if count > 0 and smallest then
		picked[#picked + 1] = { bag = smallest.bag, slot = smallest.slot, count = count, split = true }
	end
	return picked
end

-- Filling in the letter ------------------------------------------------------

local function ClearAttachments()
	local cleared = false
	for index = 1, ATTACHMENTS_MAX_SEND do
		if HasSendMailItem(index) then
			ClickSendMailItemButton(index, true)
			cleared = true
		end
	end
	return cleared
end

local function Attach(guid)
	if not MailFrame:IsShown() then
		return
	end
	local slots, mailing = ReadBags(), nil
	for _, candidate in ipairs(ns.GetMailings(slots)) do
		if candidate.guid == guid then
			mailing = candidate
		end
	end
	if not mailing then
		return
	end
	prepared = guid
	local character = ns.db.inventory[guid]
	SendMailNameEditBox:SetText(ns.GetFullName(character))
	-- The game wants the surname as well, if this character has one so does that one.
	if not character.surname and (ns.db.inventory[UnitGUID("player")] or {}).surname then
		ns.Print(("I don't know %s's surname yet, so add it to the name before sending. Logging in to %s once fixes this for good."):format(
			character.name, character.name))
	end
	SendMailSubjectEditBox:SetText(SUBJECT)
	local used, wanted, full = 0, 0, false
	for _, item in ipairs(mailing.items) do
		wanted = wanted + item.count
		for _, stack in ipairs(ns.PickStacks(slots[item.id], item.count)) do
			if used == ATTACHMENTS_MAX_SEND then
				full = true
				break
			end
			used = used + 1
			ClearCursor()
			if stack.split then
				C_Container.SplitContainerItem(stack.bag, stack.slot, stack.count)
			else
				C_Container.PickupContainerItem(stack.bag, stack.slot)
			end
			ClickSendMailItemButton(used)
		end
	end
	ClearCursor()
	C_Timer.After(0.5, function()
		if not MailFrame:IsShown() or sending then
			return
		end
		local attached = 0
		for index = 1, ATTACHMENTS_MAX_SEND do
			if HasSendMailItem(index) then
				attached = attached + (select(4, GetSendMailItem(index)) or 0)
			end
		end
		if full then
			ns.Print(("One letter is not enough for everything %s needs. Send this one, then click again."):format(mailing.name))
		elseif attached > 0 and attached < wanted then
			ns.Print("Not everything could be attached. Click the button again to retry.")
		end
	end)
end

local function Prepare(guid)
	PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
	MailFrameTab_OnClick(nil, 2)
	-- Whatever was attached goes back to your bags, which takes a moment.
	if ClearAttachments() then
		C_Timer.After(0.4, function()
			Attach(guid)
		end)
	else
		Attach(guid)
	end
end

-- Remembering what is on its way ---------------------------------------------

local function FindCharacter(name)
	local me = UnitGUID("player")
	name = name:gsub("%s+", " "):lower()
	for guid, character in pairs(ns.db.inventory) do
		if guid ~= me and Realm(guid) == Realm(me) and character.name and ns.GetFullName(character):lower() == name then
			return guid
		end
	end
	-- The button's letter, with a surname typed in by hand.
	local character = prepared and ns.db.inventory[prepared]
	if character and not character.surname and name:match("^%S+") == character.name:lower() then
		return prepared
	end
end

-- Counts for any letter to your own characters, not just the ones made here.
hooksecurefunc("SendMail", function(name)
	sending = nil
	local guid = ns.db and type(name) == "string" and FindCharacter(strtrim(name))
	if not guid or (GetSendMailCOD() or 0) > 0 then
		return
	end
	local items = {}
	for index = 1, ATTACHMENTS_MAX_SEND do
		if HasSendMailItem(index) then
			local _, itemID, _, count = GetSendMailItem(index)
			if itemID then
				items[itemID] = (items[itemID] or 0) + math.max(1, count or 1)
			end
		end
	end
	sending = { guid = guid, items = items }
end)

ns.On("MAIL_SEND_SUCCESS", function()
	local character = sending and ns.db.inventory[sending.guid]
	if character then
		character.mail = character.mail or {}
		for itemID, count in pairs(sending.items) do
			character.mail[itemID] = (character.mail[itemID] or 0) + count
		end
	end
	sending = nil
	ns.RefreshOwned()
end)

ns.On("MAIL_FAILED", function()
	sending = nil
end)

-- The button -----------------------------------------------------------------

local function ShowTooltip(self)
	GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
	GameTooltip:SetText("Materials for your crafters")
	for _, mailing in ipairs(ns.GetMailings()) do
		GameTooltip:AddLine(" ")
		GameTooltip:AddLine(mailing.label, 1, 0.82, 0)
		for _, item in ipairs(mailing.items) do
			local info = ns.GetItem(item.id)
			local more = item.banked > 0 and GRAY_FONT_COLOR:WrapTextInColorCode((" +%d in your bank"):format(item.banked)) or ""
			GameTooltip:AddDoubleLine(info and info.name or "...", item.count .. more, 1, 1, 1, 1, 1, 1)
		end
	end
	GameTooltip:AddLine(" ")
	GameTooltip:AddLine("Click to attach them to a letter. You still click Send.", 0.1, 1, 0.1, true)
	GameTooltip:Show()
end

local function CreateButton()
	mailButton = CreateFrame("Button", nil, MailFrame, "UIPanelButtonTemplate")
	mailButton:SetSize(160, 24)
	mailButton:SetPoint("TOPRIGHT", MailFrame, "BOTTOMRIGHT", -2, -3) -- level with the tabs
	mailButton:SetScript("OnClick", function(self)
		GameTooltip:Hide()
		local mailings = ns.GetMailings()
		if #mailings == 1 then
			Prepare(mailings[1].guid)
		elseif #mailings > 1 then
			MenuUtil.CreateContextMenu(self, function(_, root)
				root:CreateTitle("Mail materials to")
				for _, mailing in ipairs(mailings) do
					root:CreateButton(mailing.label, function()
						Prepare(mailing.guid)
					end)
				end
			end)
		end
	end)
	mailButton:SetScript("OnEnter", ShowTooltip)
	mailButton:SetScript("OnLeave", GameTooltip_Hide)
end

function ns.RefreshMail()
	if not MailFrame or not MailFrame:IsShown() then
		return
	end
	local mailings = ns.GetMailings()
	if not mailButton then
		if #mailings == 0 then
			return
		end
		CreateButton()
	end
	mailButton:SetShown(#mailings > 0)
	mailButton:SetText(#mailings == 1 and "Mail to " .. mailings[1].name or "Mail Materials...")
end

ns.On("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", function(interaction)
	if interaction == Enum.PlayerInteractionType.MailInfo then
		C_Timer.After(0, ns.RefreshMail)
	end
end)
