local _, ns = ...

-- Your own sell speed, learned from the auction letters in your mailbox:
-- "Auction successful" letters are sales, "Auction expired" letters are misses.
-- Nothing is opened, taken or deleted; the letters are only read.

local KEEP_SECONDS = 30 * 86400
local MAX_PER_ITEM = 100
local SAME_LETTER_SECONDS = 180

local function SubjectPattern(subject)
	return "^" .. subject:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1"):gsub("%%%%s", "(.+)") .. "$"
end
local expiredPattern = SubjectPattern(AUCTION_EXPIRED_MAIL_SUBJECT)
local cancelledPattern = SubjectPattern(AUCTION_REMOVED_MAIL_SUBJECT)

function ns.PruneSales()
	local now = GetServerTime()
	for name, events in pairs(ns.db.sales) do
		for index = #events, 1, -1 do
			if now - events[index].t > KEEP_SECONDS then
				table.remove(events, index)
			end
		end
		if #events == 0 then
			ns.db.sales[name] = nil
		end
	end
	for key, batches in pairs(ns.db.mailSeen) do
		for index = #batches, 1, -1 do
			if batches[index].expires < now then
				table.remove(batches, index)
			end
		end
		if #batches == 0 then
			ns.db.mailSeen[key] = nil
		end
	end
end

local function Record(name, sold, count, money)
	local events = ns.db.sales[name] or {}
	ns.db.sales[name] = events
	events[#events + 1] = { t = GetServerTime(), sold = sold, count = count, money = money }
	if #events > MAX_PER_ITEM then
		table.remove(events, 1)
	end
end

local function ReadLetter(index)
	local _, _, _, subject, _, _, daysLeft, _, wasRead = GetInboxHeaderInfo(index)
	if not subject or not daysLeft or wasRead then
		return
	end
	local invoiceType, itemName, _, bid, _, _, cut, _, _, _, count = GetInboxInvoiceInfo(index)
	if invoiceType == "seller" and itemName then
		return { sold = true, name = itemName, count = math.max(1, count or 1), money = bid or 0, daysLeft = daysLeft, cut = cut or 0 }
	end
	local cancelled = subject:match(cancelledPattern) ~= nil
	if not invoiceType and (cancelled or subject:match(expiredPattern)) then
		local name, _, _, returned = GetInboxItem(index, 1)
		if name then
			return { sold = false, cancelled = cancelled, name = name, count = math.max(1, returned or 1), money = 0, daysLeft = daysLeft }
		end
	end
end

-- Letters have no ID, so identical ones are told apart by when they expire and
-- how many of them are in the mailbox at the same time.
local function ReadMailbox()
	local now, batches = GetServerTime(), {}
	for index = 1, GetInboxNumItems() do
		local letter = ReadLetter(index)
		if letter then
			local key = strjoin("|", letter.sold and "sold" or letter.cancelled and "cancelled" or "expired", letter.name, letter.count, letter.money)
			local expires = now + letter.daysLeft * 86400
			local match
			for _, batch in ipairs(batches) do
				if batch.key == key and math.abs(batch.expires - expires) < SAME_LETTER_SECONDS then
					match = batch
				end
			end
			if not match then
				match = { key = key, expires = expires, letters = 0, sample = letter }
				batches[#batches + 1] = match
			end
			match.letters = match.letters + 1
		end
	end

	local changed = false
	for _, batch in ipairs(batches) do
		-- Kept per character, so matching letters on two alts both count.
		local key = UnitGUID("player") .. "|" .. batch.key
		local seen = ns.db.mailSeen[key] or {}
		ns.db.mailSeen[key] = seen
		local known
		for _, entry in ipairs(seen) do
			if math.abs(entry.expires - batch.expires) < SAME_LETTER_SECONDS then
				known = entry
			end
		end
		if not known then
			known = { expires = batch.expires, letters = 0 }
			seen[#seen + 1] = known
		end
		for _ = known.letters + 1, batch.letters do
			if batch.sample.sold then
				local letter = batch.sample
				ns.OnSoldLetter(letter.name, letter.count)
				ns.RecordAuctionSale(letter.name, letter.count, letter.money, letter.cut)
				ns.RecordTradeSale(letter.name, letter.count, letter.money, letter.cut)
			else
				ns.RecordUnsold(batch.sample.name, batch.sample.count)
			end
			if not batch.sample.cancelled then -- taking an auction down says nothing about demand
				Record(batch.sample.name, batch.sample.sold, batch.sample.count, batch.sample.money)
			end
			changed = true
		end
		known.letters = math.max(known.letters, batch.letters)
	end
	if changed then
		ns.Invalidate()
	end
end

ns.On("MAIL_INBOX_UPDATE", ReadMailbox)
