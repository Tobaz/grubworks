local _, ns = ...

-- Finished items that have left the bags but have not sold: listed on the
-- auction house, or waiting in the mailbox. Saved per character, so the crafter
-- can see what the bank alt still has up for sale.
--
-- auctions[auctionID] = { item, name, count, expires }  listed
-- ended[auctionID]    = { item, name, count }  gone from the list, reason unknown until the mail is read
-- credit[name]        = { count, t }      seen as sold; its letter must not be subtracted a second time
-- soldSeen[auctionID] = time              sold auctions stay in the game's list for an hour
-- mail[itemID]        = count             attached to letters

local DURATION_HOURS = { 2, 8, 24 }
local CREDIT_SECONDS = 2 * 86400
local POST_TIMEOUT = 30

local mailOpen = false
local posts = {}

local function Mine()
	local mine = ns.GetMyInventory()
	if mine then
		for _, key in ipairs({ "auctions", "ended", "credit", "soldSeen", "mail" }) do
			mine[key] = mine[key] or {}
		end
	end
	return mine
end

local function NameFromLink(link)
	return link and link:match("%[(.-)%]")
end

local function AddCredit(mine, name, count)
	local credit = mine.credit[name] or { count = 0 }
	mine.credit[name] = credit
	credit.count, credit.t = credit.count + count, GetServerTime()
end

local function Changed()
	if ns.RefreshOwned then
		ns.RefreshOwned()
	end
end

-- The game's list of your auctions is the truth whenever it is available.
local function ReadOwnedAuctions()
	local mine = Mine()
	if not mine or not ns.IsAuctionHouseOpen() or not C_AuctionHouse.HasFullOwnedAuctionResults() then
		return
	end
	local now, before, current = GetServerTime(), mine.auctions, {}
	local soldNow = {}
	for index = 1, C_AuctionHouse.GetNumOwnedAuctions() do
		local info = C_AuctionHouse.GetOwnedAuctionInfo(index)
		if info then
			local id, itemID = info.auctionID, info.itemKey.itemID
			-- A list requested just before posting can miss the new auction, so
			-- one that seemed to have ended may turn up again.
			local old = before[id] or mine.ended[id]
			mine.ended[id] = nil
			local name = NameFromLink(info.itemLink) or (old and old.name) or C_Item.GetItemInfo(itemID) or tostring(itemID)
			if info.status == Enum.AuctionStatus.Sold then
				soldNow[id] = true
				if not mine.soldSeen[id] then
					mine.soldSeen[id] = now
					AddCredit(mine, name, old and old.count or info.quantity)
				end
			else
				current[id] = {
					item = itemID, name = name, count = info.quantity,
					expires = info.timeLeftSeconds and now + info.timeLeftSeconds or (old and old.expires) or now + 86400,
				}
				if old and old.count > info.quantity then
					AddCredit(mine, name, old.count - info.quantity) -- part of a stack sold
				end
			end
		end
	end
	for id, auction in pairs(before) do
		if not current[id] and not soldNow[id] and not mine.soldSeen[id] then
			mine.ended[id] = auction -- cancelled, expired or sold a while ago
		end
	end
	for id, seen in pairs(mine.soldSeen) do
		if now - seen > CREDIT_SECONDS then
			mine.soldSeen[id] = nil
		end
	end
	mine.auctions = current
	Changed()
end

-- Ask for the list once things go quiet, so posting is never held up.
local request = 0
local function RequestOwnedAuctions(attempt)
	request = request + 1
	local mine = request
	C_Timer.After(2, function()
		if mine ~= request or not ns.IsAuctionHouseOpen() then
			return
		end
		if C_AuctionHouse.IsThrottledMessageSystemReady() then
			C_AuctionHouse.QueryOwnedAuctions({})
		elseif (attempt or 1) < 10 then
			RequestOwnedAuctions((attempt or 1) + 1)
		end
	end)
end

-- Remember what is being posted, in case the auction house is closed before
-- the list can be read again.
local function RememberPost(location, duration, quantity, separate)
	local ok, itemID, link, deposit = pcall(function()
		local id = C_Item.GetItemID(location)
		local cost
		if separate then
			cost = C_AuctionHouse.CalculateItemDeposit(location, duration, quantity)
		else
			cost = C_AuctionHouse.CalculateCommodityDeposit(id, duration, quantity)
		end
		return id, C_Item.GetItemLink(location), cost
	end)
	local name = ok and NameFromLink(link)
	if not name or not itemID then
		return
	end
	local auctions = separate and quantity or 1
	if deposit then
		ns.LearnDeposit(itemID, duration, deposit / quantity)
	end
	for _ = 1, auctions do
		posts[#posts + 1] = {
			item = itemID, name = name, count = separate and 1 or quantity,
			expires = GetServerTime() + (DURATION_HOURS[duration] or 24) * 3600, posted = GetTime(),
			deposit = deposit and deposit / auctions,
		}
	end
end

hooksecurefunc(C_AuctionHouse, "PostItem", function(location, duration, quantity)
	RememberPost(location, duration, quantity or 1, true)
end)

hooksecurefunc(C_AuctionHouse, "PostCommodity", function(location, duration, quantity)
	RememberPost(location, duration, quantity or 1, false)
end)

ns.On("AUCTION_HOUSE_AUCTION_CREATED", function(auctionID)
	while posts[1] and GetTime() - posts[1].posted > POST_TIMEOUT do
		table.remove(posts, 1)
	end
	local post = table.remove(posts, 1)
	local mine = Mine()
	if post and post.deposit then
		ns.RecordDeposit(post.name, post.deposit, post.count)
		post.deposit = nil
	end
	if post and mine and auctionID and auctionID ~= 0 then
		post.posted = nil
		mine.auctions[auctionID] = post
		Changed()
	end
	RequestOwnedAuctions()
end)

ns.On("AUCTION_HOUSE_SHOW_ERROR", function()
	table.remove(posts, 1)
end)

ns.On("AUCTION_HOUSE_SHOW", function()
	wipe(posts)
	RequestOwnedAuctions()
end)

ns.On("OWNED_AUCTIONS_UPDATED", ReadOwnedAuctions)

ns.On("AUCTION_CANCELED", function()
	RequestOwnedAuctions()
end)

-- The "your auction sold" message, which arrives wherever you are.
ns.On("AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION", function(notification, _, auctionID)
	local mine = Mine()
	if notification ~= Enum.AuctionHouseNotification.AuctionSold or not mine or not auctionID then
		return
	end
	local auction = mine.auctions[auctionID]
	-- For a stack this can mean only part of it, so wait for the letter.
	if auction and auction.count == 1 then
		mine.auctions[auctionID] = nil
		mine.soldSeen[auctionID] = GetServerTime()
		AddCredit(mine, auction.name, 1)
		Changed()
	end
end)

-- A new "Auction successful" letter: take the sold items off the count, unless
-- the sale was already noticed at the auction house.
function ns.OnSoldLetter(name, count)
	local mine = Mine()
	if not mine then
		return
	end
	local credit = mine.credit[name]
	if credit then
		if GetServerTime() - credit.t < CREDIT_SECONDS then
			local used = math.min(credit.count, count)
			credit.count, count = credit.count - used, count - used
		else
			credit.count = 0
		end
		if credit.count == 0 then
			mine.credit[name] = nil
		end
	end

	for id, ended in pairs(mine.ended) do
		if ended.name == name and count > 0 then
			local used = math.min(ended.count, count)
			ended.count, count = ended.count - used, count - used
			if ended.count == 0 then
				mine.ended[id] = nil
			end
		end
	end

	while count > 0 do
		local soonest
		for id, auction in pairs(mine.auctions) do
			if auction.name == name and (not soonest or auction.expires < mine.auctions[soonest].expires) then
				soonest = id
			end
		end
		if not soonest then
			break
		end
		local auction = mine.auctions[soonest]
		local used = math.min(auction.count, count)
		auction.count, count = auction.count - used, count - used
		if auction.count == 0 then
			mine.auctions[soonest] = nil
		end
	end
	Changed()
end

-- Runs after Sales.lua has handled the sale letters. Unsold items are attached
-- to letters by now, so anything ended is counted from the mailbox instead.
local function ReadMailItems()
	local mine = Mine()
	if not mine or not mailOpen then
		return
	end
	local shown, total = GetInboxNumItems()
	local items = {}
	for index = 1, shown do
		local _, _, _, _, _, cod = GetInboxHeaderInfo(index)
		if (cod or 0) == 0 then
			for attachment = 1, ATTACHMENTS_MAX_RECEIVE do
				local _, itemID, _, count = GetInboxItem(index, attachment)
				if itemID then
					items[itemID] = (items[itemID] or 0) + math.max(1, count or 1)
				end
			end
		end
	end
	mine.mail = items
	if (total or shown) <= shown then -- otherwise more letters are waiting to load
		wipe(mine.ended)
		for id, auction in pairs(mine.auctions) do
			if auction.expires < GetServerTime() then
				mine.auctions[id] = nil
			end
		end
	end
	Changed()
end

ns.On("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", function(interaction)
	if interaction == Enum.PlayerInteractionType.MailInfo then
		mailOpen = true
	end
end)
ns.On("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", function(interaction)
	if interaction == Enum.PlayerInteractionType.MailInfo then
		mailOpen = false
	end
end)
ns.On("MAIL_INBOX_UPDATE", ReadMailItems)

-- How many of an item a character has listed, ended-but-unchecked and in the mail.
function ns.CountAway(character, itemID)
	local listed, ended = 0, 0
	for _, auction in pairs(character.auctions or {}) do
		if auction.item == itemID then
			if auction.expires > GetServerTime() then
				listed = listed + auction.count
			else
				ended = ended + auction.count
			end
		end
	end
	for _, entry in pairs(character.ended or {}) do
		if entry.item == itemID then
			ended = ended + entry.count
		end
	end
	return listed, ended, character.mail and character.mail[itemID] or 0
end
