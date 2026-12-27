local _, ns = ...

-- A standard round minimap button. It only runs code when it is clicked,
-- hovered or being dragged.

local ICON = "Interface\\AddOns\\Grubworks\\Minimap.png"
local EDGE_OFFSET = 5

local button

local function Place()
	local angle = math.rad(ns.db.minimap.angle)
	local x, y = math.cos(angle), math.sin(angle)
	local halfWidth, halfHeight = Minimap:GetWidth() / 2 + EDGE_OFFSET, Minimap:GetHeight() / 2 + EDGE_OFFSET
	if GetMinimapShape and GetMinimapShape() == "SQUARE" then -- set by addons that reshape the minimap
		local reach = math.max(math.abs(x), math.abs(y))
		x, y = x / reach, y / reach
	end
	button:ClearAllPoints()
	button:SetPoint("CENTER", Minimap, "CENTER", x * halfWidth, y * halfHeight)
end

local function FollowCursor()
	local centerX, centerY = Minimap:GetCenter()
	local cursorX, cursorY = GetCursorPosition()
	local scale = Minimap:GetEffectiveScale()
	ns.db.minimap.angle = math.deg(math.atan2(cursorY / scale - centerY, cursorX / scale - centerX)) % 360
	Place()
end

local function ShowMenu(owner)
	MenuUtil.CreateContextMenu(owner, function(_, root)
		root:CreateTitle("Grubworks")
		root:CreateButton("Open crafting queue", ns.OpenQueue)
		root:CreateButton("Show or hide the shopping list", ns.ToggleMini)
		root:CreateCheckbox("Goblin voice lines", ns.IsVoiceOn, ns.ToggleVoice)
		root:CreateButton("Hide minimap button", function()
			ns.SetMinimapButtonShown(false)
			ns.Print("Minimap button hidden. Type /grub minimap to bring it back.")
		end)
	end)
end

local function Create()
	button = CreateFrame("Button", "GrubworksMinimapButton", Minimap)
	button:SetSize(31, 31)
	button:SetFrameStrata("MEDIUM")
	button:SetFrameLevel(8)
	button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	button:RegisterForDrag("LeftButton")
	button:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight", "ADD")

	local icon = button:CreateTexture(nil, "ARTWORK")
	icon:SetSize(19, 19)
	icon:SetPoint("CENTER")
	icon:SetTexture(ICON)
	local ring = button:CreateTexture(nil, "OVERLAY")
	ring:SetSize(50, 50)
	ring:SetPoint("TOPLEFT")
	ring:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")

	button:SetScript("OnClick", function(self, mouseButton)
		GameTooltip:Hide()
		if mouseButton == "RightButton" then
			ShowMenu(self)
		else
			ns.ToggleWindow()
		end
	end)
	button:SetScript("OnDragStart", function(self)
		GameTooltip:Hide()
		self:SetScript("OnUpdate", FollowCursor)
	end)
	button:SetScript("OnDragStop", function(self)
		self:SetScript("OnUpdate", nil)
	end)
	button:SetScript("OnHide", function(self)
		self:SetScript("OnUpdate", nil)
	end)
	button:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_LEFT")
		GameTooltip:SetText("Grubworks")
		GameTooltip:AddLine(ns.GetPitch(), 0.6, 0.6, 0.6)
		local ready = ns.CountReadyCooldowns()
		if ready > 0 then
			GameTooltip:AddLine("Cooldowns ready: " .. ready, 0.1, 1, 0.1)
		end
		GameTooltip:AddLine("Click to open or close the window.", 1, 1, 1)
		GameTooltip:AddLine("Right-click for more options.", 1, 1, 1)
		GameTooltip:AddLine("Drag to move this button.", 1, 1, 1)
		GameTooltip:Show()
	end)
	button:SetScript("OnLeave", GameTooltip_Hide)
end

function ns.SetMinimapButtonShown(shown)
	ns.db.minimap.hide = not shown
	if shown then
		if not button then
			Create()
		end
		Place()
	end
	if button then
		button:SetShown(shown)
	end
end

function ns.IsMinimapButtonShown()
	return not ns.db.minimap.hide
end

ns.On("PLAYER_LOGIN", function()
	ns.SetMinimapButtonShown(ns.IsMinimapButtonShown())
end)
