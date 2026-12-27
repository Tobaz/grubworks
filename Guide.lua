local _, ns = ...

-- Getting started: shown in place of the recipe list on the Crafts tab the first
-- time the addon is used, until it is finished or skipped.

local ui = ns.ui
local STEP_HEIGHT = 104

local guide
local hasPrices = false

function ns.IsGuideShown()
	return not ns.db.guideDone
end

local function HasPrices()
	if not hasPrices then
		for itemID in pairs(ns.GetBundledReagents()) do
			if ns.AuctionPrice(itemID) then
				hasPrices = true
				break
			end
		end
	end
	return hasPrices
end

-- { { title, text, done, button, click, optional }, ... }
function ns.GetGuideSteps()
	local unread, professions = nil, ns.GetProfessionList()
	for _, profession in ipairs(professions) do
		if not ns.charDB.professions[profession.skillLine] then
			unread = unread or profession
		end
	end
	local recipes = { title = "Open your professions", done = #professions > 0 and not unread or #professions == 0 and next(ns.db.known) ~= nil }
	if #professions == 0 then
		recipes.text = "Grubworks learns your recipes when a profession window opens. This character has no crafting professions, "
			.. "so do this on the ones that do. Their recipes can then be planned from here."
	else
		recipes.text = "Grubworks learns your recipes when a profession window opens. Open each of yours once, on every character that crafts."
	end
	if unread then
		recipes.button = "Open " .. unread.name
		recipes.click = function()
			C_TradeSkillUI.OpenTradeSkill(unread.skillLine)
		end
	end
	local mine = ns.GetMyInventory()
	return {
		{ title = "Scan the auction house", done = HasPrices(),
			text = "Prices come from Auctionator. Open the auction house, go to Auctionator's tab and run a full scan. Scan again every "
				.. "day or so: sell speed and usual prices get better with each one." },
		recipes,
		{ title = "Open your bank", done = mine ~= nil and mine.bank ~= nil, optional = true,
			text = "Optional. Your bank can only be read while it is open, so open it once on each character to have everything in it counted." },
	}
end

local function Finish()
	PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
	ns.db.guideDone = true
	ns.RefreshWindow()
end

local function CreateStep(index)
	local step = CreateFrame("Frame", nil, guide)
	step:SetHeight(STEP_HEIGHT)
	step:SetPoint("TOPLEFT", 40, -92 - (index - 1) * STEP_HEIGHT)
	step:SetPoint("RIGHT", guide, "RIGHT", -40, 0)
	step.Number = ui.Label(step, "GameFontNormal", "TOPLEFT", 6, -2)
	step.Number:SetText(index .. ".")
	step.Check = step:CreateTexture(nil, "ARTWORK")
	step.Check:SetTexture("Interface\\RaidFrame\\ReadyCheck-Ready")
	step.Check:SetSize(22, 22)
	step.Check:SetPoint("TOPLEFT", 0, 0)
	step.Title = ui.Label(step, "GameFontNormal", "TOPLEFT", 34, -2)
	step.Text = ui.Label(step, "GameFontHighlightSmall", "TOPLEFT", 34, -28)
	step.Text:SetPoint("RIGHT", step, "RIGHT", -200, 0)
	step.Text:SetJustifyH("LEFT")
	step.Button = CreateFrame("Button", nil, step, "UIPanelButtonTemplate")
	ui.StyleButton(step.Button)
	step.Button:SetSize(180, 28)
	step.Button:SetPoint("TOPRIGHT", 0, -24)
	return step
end

function ns.CreateGuide(window)
	guide = ui.CreateInset(window, "auctionhouse-background-index")
	guide:SetPoint("TOPLEFT", 4, -60)
	guide:SetPoint("BOTTOMRIGHT", window.Floor, "TOPRIGHT", -6, 0)
	ui.Label(guide, "GameFontNormal", "TOP", 0, -20):SetText("Welcome to Grubworks")
	ui.Label(guide, "GameFontHighlightSmall", "TOP", 0, -46):SetText("Three things to do before the profits roll in.")
	guide.Steps = {}
	for index = 1, 3 do
		guide.Steps[index] = CreateStep(index)
	end
	guide.After = ui.Label(guide, "GameFontHighlightSmall", "TOPLEFT", 40, -100 - 3 * STEP_HEIGHT)
	guide.After:SetPoint("RIGHT", guide, "RIGHT", -40, 0)
	guide.After:SetText("Then pick a recipe on the Crafts tab and click Add to Queue. The Crafting Queue tab works out what to buy and what to craft first.")
	guide.Done = CreateFrame("Button", nil, guide, "UIPanelButtonTemplate")
	ui.StyleButton(guide.Done)
	guide.Done:SetSize(200, 30)
	guide.Done:SetPoint("BOTTOM", 0, 34)
	guide.Done:SetScript("OnClick", Finish)
	ui.Label(guide, "GameFontDisableSmall", "BOTTOM", 0, 12):SetText("Type /grub guide to see this again.")
end

function ns.SetGuideShown(shown)
	guide:SetShown(shown)
	if not shown then
		return
	end
	local ready = true
	for index, data in ipairs(ns.GetGuideSteps()) do
		local step = guide.Steps[index]
		ready = ready and (data.done or data.optional)
		step.Number:SetShown(not data.done)
		step.Check:SetShown(data.done)
		step.Title:SetText(data.title)
		step.Text:SetText(data.text)
		step.Button:SetShown(data.button ~= nil)
		step.Button:SetText(data.button or "")
		step.Button:SetScript("OnClick", data.click)
	end
	guide.Done:SetText(ready and "Start Making Gold" or "Skip")
end
