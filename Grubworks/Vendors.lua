local _, ns = ...

-- Finds and marks merchants who sell the vendor materials you still need.
-- Locations come from the bundled list in VendorData.lua. A merchant you have
-- opened yourself replaces its entry there, since that is first-hand.

local PIN_ICON = "Interface\\Icons\\INV_Misc_Coin_02"
local PIN_SIZE = 26

-- Repair bots sell materials too, but vanish again minutes later.
local TEMPORARY_VENDORS = { [14337] = true, [254695] = true }

local marks -- { goals = { [itemID] = count to own }, vendors = {...}, waypoint = {map, x, y} }

local function Safe(value)
	return value ~= nil and not issecretvalue(value)
end

-- Learning -------------------------------------------------------------------

local function LearnMerchant()
	local guid, name = UnitGUID("npc"), UnitName("npc")
	local map = C_Map.GetBestMapForUnit("player")
	local position = map and C_Map.GetPlayerMapPosition(map, "player")
	if not Safe(guid) or not Safe(name) or not position then
		return -- no position inside dungeons
	end
	local npcID = tonumber((select(6, strsplit("-", guid))))
	if not npcID or TEMPORARY_VENDORS[npcID] then
		return
	end
	local items = {}
	for index = 1, GetMerchantNumItems() do
		local itemID, info = GetMerchantItemID(index), C_MerchantFrame.GetItemInfo(index)
		if itemID and info and info.price > 0 and info.numAvailable == -1 and not info.hasExtendedCost then
			items[itemID] = true
		end
	end
	if next(items) then
		local x, y = position:GetXY()
		ns.db.merchants[npcID] = { name = name, map = map, x = x, y = y, faction = UnitFactionGroup("player"), items = items }
	end
end

local LearnSoon = ns.Debounce(0.3, function()
	if MerchantFrame and MerchantFrame:IsShown() then
		LearnMerchant()
	end
end)
ns.On("MERCHANT_SHOW", LearnSoon)

-- Lookup ---------------------------------------------------------------------

-- The bundled vendors with an item: { { npcID, name, side, spots }, ... }. Kept,
-- because the shopping list asks for the same items every few seconds.
local sellers = {}
local function GetSellers(itemID)
	if not sellers[itemID] then
		local list, wanted = {}, "," .. itemID .. ","
		for npcID, name, side, spots, items in ns.GetData("vendors"):gmatch("(%d+)|([^|]*)|(%u+)|([^|]*)|([^\n]*)") do
			if items:find(wanted, 1, true) then
				list[#list + 1] = { tonumber(npcID), name, side, spots }
			end
		end
		sellers[itemID] = list
	end
	return sellers[itemID]
end

-- Horde characters can use "H" and "AH" vendors, Alliance "A" and "AH".
local function IsFriendly(side, faction)
	return side == "AH" or (faction ~= "Horde" and faction ~= "Alliance") or side == faction:sub(1, 1)
end

-- Asked for once per place, but you stay put within a frame.
local continentNow, spotNow, askedAt
local function PlayerWorldPosition()
	if askedAt ~= GetTime() then
		askedAt, continentNow, spotNow = GetTime(), nil, nil
		local map = C_Map.GetBestMapForUnit("player")
		local position = map and C_Map.GetPlayerMapPosition(map, "player")
		if position then
			continentNow, spotNow = C_Map.GetWorldPosFromMapPos(map, position)
		end
	end
	return continentNow, spotNow
end

local function CollectVendors(itemIDs)
	local list, byKey = {}, {}
	local continent, here = PlayerWorldPosition()
	local faction = UnitFactionGroup("player")
	for _, itemID in ipairs(itemIDs) do
		local function Add(key, name, map, x, y)
			local vendor = byKey[key]
			if not vendor then
				local world, spot = C_Map.GetWorldPosFromMapPos(map, CreateVector2D(x, y))
				vendor = { name = name, map = map, x = x, y = y, continent = world, spot = spot, items = {}, distance = math.huge }
				if world and world == continent then
					vendor.distance = math.sqrt((spot.x - here.x) ^ 2 + (spot.y - here.y) ^ 2)
				end
				byKey[key] = vendor
				list[#list + 1] = vendor
			end
			vendor.items[itemID] = true
		end
		for npcID, merchant in pairs(ns.db.merchants) do
			if merchant.items[itemID] and not TEMPORARY_VENDORS[npcID] and (merchant.faction == faction or not merchant.faction) then
				Add("seen:" .. npcID, merchant.name, merchant.map, merchant.x, merchant.y)
			end
		end
		for _, seller in ipairs(GetSellers(itemID)) do
			local npcID, name, side, spots = unpack(seller)
			local seen = ns.db.merchants[npcID]
			if IsFriendly(side, faction) and not (seen and seen.faction == faction) then
				local index = 0
				for map, x, y in spots:gmatch("(%d+),(%d+),(%d+)") do
					index = index + 1
					Add(npcID .. ":" .. index, name, tonumber(map), x / 1000, y / 1000)
				end
			end
		end
	end
	return list
end

-- A spot that can be marked, like the vendors above.
function ns.MakePlace(name, map, x, y)
	local place = { name = name, map = map, x = x, y = y, items = {}, distance = math.huge }
	place.continent, place.spot = C_Map.GetWorldPosFromMapPos(map, CreateVector2D(x, y))
	local continent, here = PlayerWorldPosition()
	if place.continent and place.continent == continent then
		place.distance = math.sqrt((place.spot.x - here.x) ^ 2 + (place.spot.y - here.y) ^ 2)
	end
	return place
end

function ns.DescribeVendor(vendor)
	local info = C_Map.GetMapInfo(vendor.map)
	return ("%s, %s (%.0f, %.0f)"):format(vendor.name, info and info.name or "?", vendor.x * 100, vendor.y * 100)
end

function ns.FindNearestVendor(itemID)
	return ns.Pricing.PickVendors({ itemID }, CollectVendors({ itemID }))[1]
end

-- The stops for a list of plan lines, nearest first: { vendor, lines }, ...
-- and the lines nobody is known to sell.
function ns.GetVendorStops(lines)
	local wanted, byItem = {}, {}
	for _, line in ipairs(lines) do
		wanted[#wanted + 1] = line.id
		byItem[line.id] = line
	end
	if #wanted == 0 then
		return {}, {}
	end
	local vendors, missing = ns.Pricing.PickVendors(wanted, CollectVendors(wanted))
	local stops, unknown = {}, {}
	for _, vendor in ipairs(vendors) do
		local stop = { vendor = vendor, lines = {} }
		for _, itemID in ipairs(wanted) do
			if vendor.items[itemID] and byItem[itemID] then
				stop.lines[#stop.lines + 1] = byItem[itemID]
				byItem[itemID] = nil -- only list it at the nearest one
			end
		end
		stops[#stops + 1] = stop
	end
	for _, itemID in ipairs(missing) do
		unknown[#unknown + 1] = byItem[itemID]
	end
	return stops, unknown
end

-- World map pins -------------------------------------------------------------

-- Plain frames laid over the map rather than entries in the map's own pin
-- system, which misbehaves in combat when addons add to it.
local pins = {}

local function PinTooltip(pin)
	GameTooltip:SetOwner(pin, "ANCHOR_RIGHT")
	GameTooltip:SetText(pin.vendor.name)
	for itemID in pairs(pin.vendor.items) do
		local info = ns.GetItem(itemID)
		local need = marks and marks.goals[itemID] and math.max(0, marks.goals[itemID] - ns.CountOwned(itemID))
		if need and need > 0 then
			GameTooltip:AddDoubleLine(info and info.name or "...", "buy " .. need, 1, 1, 1, 1, 0.82, 0)
		end
	end
	GameTooltip:Show()
end

local function CreatePin(canvas)
	local pin = CreateFrame("Frame", nil, canvas)
	pin:SetSize(PIN_SIZE, PIN_SIZE)
	pin:SetFrameLevel(3000)
	pin:EnableMouse(true)
	pin:SetMouseClickEnabled(false)
	local icon = pin:CreateTexture(nil, "ARTWORK")
	icon:SetPoint("TOPLEFT", 3, -3)
	icon:SetPoint("BOTTOMRIGHT", -3, 3)
	icon:SetTexture(PIN_ICON)
	icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	local border = pin:CreateTexture(nil, "OVERLAY")
	border:SetAllPoints()
	border:SetAtlas("auctionhouse-itemicon-border-white")
	border:SetVertexColor(1, 0.82, 0)
	pin:SetScript("OnEnter", PinTooltip)
	pin:SetScript("OnLeave", GameTooltip_Hide)
	return pin
end

local function PositionOnMap(vendor, mapID)
	if vendor.map == mapID then
		return vendor.x, vendor.y
	end
	if vendor.continent then
		local shown, position = C_Map.GetMapPosFromWorldPos(vendor.continent, vendor.spot, mapID)
		if shown == mapID and position then
			local x, y = position:GetXY()
			if x > 0 and x < 1 and y > 0 and y < 1 then
				return x, y
			end
		end
	end
end

local function UpdatePins()
	if not WorldMapFrame or not WorldMapFrame:IsShown() then
		return
	end
	local canvas, used = WorldMapFrame:GetCanvas(), 0
	local mapID, scale = WorldMapFrame:GetMapID(), WorldMapFrame:GetCanvasScale()
	if mapID and scale and scale > 0 then
		for _, vendor in ipairs(marks and marks.vendors or {}) do
			local x, y = PositionOnMap(vendor, mapID)
			if x then
				used = used + 1
				local pin = pins[used] or CreatePin(canvas)
				pins[used] = pin
				pin.vendor = vendor
				pin:SetScale(1 / scale) -- same size at every zoom level
				pin:ClearAllPoints()
				pin:SetPoint("CENTER", canvas, "TOPLEFT", canvas:GetWidth() * x * scale, -canvas:GetHeight() * y * scale)
				pin:Show()
			end
		end
	end
	for index = used + 1, #pins do
		pins[index]:Hide()
	end
end

EventUtil.ContinueOnAddOnLoaded("Blizzard_WorldMap", function()
	hooksecurefunc(WorldMapFrame, "OnMapChanged", UpdatePins)
	hooksecurefunc(WorldMapFrame, "OnCanvasScaleChanged", UpdatePins)
	WorldMapFrame:HookScript("OnShow", UpdatePins)
end)

-- Marking --------------------------------------------------------------------

local function ClearOwnWaypoint()
	local mine, current = marks and marks.waypoint, C_Map.GetUserWaypoint()
	if mine and current and current.uiMapID == mine.map
		and math.abs(current.position.x - mine.x) < 0.001 and math.abs(current.position.y - mine.y) < 0.001 then
		C_Map.ClearUserWaypoint()
	end
	if marks then
		marks.waypoint = nil
	end
end

local function PointAt(vendor)
	ClearOwnWaypoint()
	if vendor and C_Map.CanSetUserWaypointOnMap(vendor.map) then
		C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(vendor.map, vendor.x, vendor.y))
		C_SuperTrack.SetSuperTrackedUserWaypoint(true)
		marks.waypoint = { map = vendor.map, x = vendor.x, y = vendor.y }
	end
end

-- itemID -> how many of each marked material are still to buy.
function ns.GetMarkedNeeds()
	local needs = {}
	for itemID, goal in pairs(marks and marks.goals or {}) do
		local short = goal - ns.CountOwned(itemID)
		if short > 0 then
			needs[itemID] = short
		end
	end
	return needs
end

function ns.HasVendorMarks()
	return marks ~= nil
end

function ns.ClearVendorMarks()
	ClearOwnWaypoint()
	marks = nil
	UpdatePins()
	ns.RefreshOwned()
end

-- Work out which vendors are still worth visiting from where you are now.
local function UpdateMarks(announce)
	local wanted = {}
	for itemID, goal in pairs(marks.goals) do
		if ns.CountOwned(itemID) < goal then
			wanted[#wanted + 1] = itemID
		else
			marks.goals[itemID] = nil
		end
	end
	if #wanted == 0 then
		ns.ClearVendorMarks()
		ns.Print("You have all the vendor materials.")
		return
	end
	local vendors, missing = ns.Pricing.PickVendors(wanted, CollectVendors(wanted))
	marks.vendors = vendors
	if announce then
		for _, vendor in ipairs(vendors) do
			ns.Print("Marked " .. ns.DescribeVendor(vendor))
		end
		for _, itemID in ipairs(missing) do
			local info = ns.GetItem(itemID)
			ns.Print(("No known vendor for %s. Open a merchant who sells it once and it will be remembered."):format(
				info and info.name or "an item"))
		end
	end
	if #vendors == 0 then
		marks = nil
	else
		PointAt(vendors[1])
	end
	UpdatePins()
end

-- Mark one place, such as a trainer. Marking it again takes the mark away.
function ns.MarkPlace(place)
	local current = marks and marks.vendors[1]
	if current and not next(marks.goals) and current.map == place.map and current.x == place.x and current.y == place.y then
		ns.ClearVendorMarks()
		return
	end
	ClearOwnWaypoint()
	marks = { goals = {}, vendors = { place } }
	PointAt(place)
	UpdatePins()
	ns.Print("Marked " .. ns.DescribeVendor(place))
	ns.RefreshOwned()
end

-- lines: plan lines whose shortfall should be bought from vendors.
function ns.MarkVendors(lines)
	local goals = {}
	for _, line in ipairs(lines) do
		if line.how == "vendor" and line.count > 0 then
			goals[line.id] = ns.CountOwned(line.id) + line.count
		end
	end
	if not next(goals) then
		return
	end
	ClearOwnWaypoint()
	marks = { goals = goals, vendors = {} }
	UpdateMarks(true)
	ns.RefreshOwned()
end

-- When something on the list has been bought, drop it and move the waypoint on.
ns.On("BAG_UPDATE_DELAYED", function()
	if not marks then
		return
	end
	for itemID, goal in pairs(marks.goals) do
		if ns.CountOwned(itemID) >= goal then
			UpdateMarks(false)
			return
		end
	end
end)
