local _, ns = ...

-- The first free place for something height tall, at or below top. Everything is
-- measured upwards, so further down is smaller. others: { { top, bottom }, ... }.
-- Stays at top when there is no room above floor.
function ns.FindFreeSlot(top, height, others, floor)
	local place, moved = top, true
	while moved do
		moved = false
		for _, other in ipairs(others) do
			-- A pixel of overlap is only rounding.
			if other.bottom < place - 1 and other.top > place - height + 1 then
				place, moved = other.bottom - 2, true
			end
		end
	end
	return place - height >= floor and place or top
end

-- Fits a list's columns to the width there is. The first column takes whatever
-- is left over; when that falls below its minimum, optional columns are hidden
-- in the order of their drop number until it fits.
-- A column marked off is left out at any width.
-- Sets shown, x and actual (width) on each column.
function ns.FitColumns(columns, available)
	local first, others, hidden = columns[1], 0, {}
	for index = 2, #columns do
		local column = columns[index]
		if column.off then
			hidden[column] = true
		else
			others = others + column.width
		end
	end
	while available - others < first.min do
		local nextDrop
		for index = 2, #columns do
			local column = columns[index]
			if column.drop and not hidden[column] and (not nextDrop or column.drop < nextDrop.drop) then
				nextDrop = column
			end
		end
		if not nextDrop then
			break
		end
		hidden[nextDrop] = true
		others = others - nextDrop.width
	end
	local x = 0
	for _, column in ipairs(columns) do
		column.shown = not hidden[column]
		column.x = x
		column.actual = column == first and math.max(first.min, available - others) or column.width
		if column.shown then
			x = x + column.actual
		end
	end
end

-- Whether left goes before right, or nil when they are equal. Unknown values
-- always go last.
function ns.Compare(left, right, ascending)
	if left == right then
		return nil
	elseif left == nil or right == nil then
		return right == nil
	elseif ascending then
		return left < right
	end
	return left > right
end

-- Puts numbers of about the same size in one group. The top of a group is one
-- and a half times its bottom: 1g to 1g 50s, say. Keeps the order of groups.
local BAND = math.log(1.5)

function ns.SortBand(value)
	if not value or value == 0 then
		return value
	end
	-- Shifted well above zero, so that fractions like 0.25 (25%) work too.
	local band = math.floor(math.log(math.abs(value)) / BAND) + 1000
	return value > 0 and band or -band
end

-- Where each item of the price ticker goes, and how long the strip is before it
-- repeats. When scrolling, a short list is spread out so nothing shows twice.
function ns.SpreadTicker(widths, room, gap, scroll)
	local total, positions, x = 0, {}, 0
	for _, width in ipairs(widths) do
		total = total + width + gap
	end
	if scroll and #widths > 0 and total < room then
		gap = gap + (room - total) / #widths
	end
	for index, width in ipairs(widths) do
		positions[index] = x
		x = x + width + gap
	end
	return positions, x
end

-- Whether the last thing on the strip, in both its copies, is out of sight. room:
-- how much of the strip shows, starting at offset.
function ns.IsTickerEndHidden(position, width, length, room, offset)
	return offset > position + width and offset + room < position + length
end

-- Which item is at a point of the strip. length: only when the strip repeats.
function ns.TickerAt(positions, widths, x, length)
	if length and length > 0 then
		x = x % length
	end
	for index, position in ipairs(positions) do
		if x >= position and x <= position + widths[index] then
			return index
		end
	end
end
