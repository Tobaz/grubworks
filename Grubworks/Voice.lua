local _, ns = ...

-- Lines from the game's own goblin merchants. Each ID is a set of recordings,
-- and the game picks one of them.
local LINES = {
	open = 5964,   -- GoblinMaleZanyNPCGreeting
	close = 5965,  -- GoblinMaleZanyNPCFarewell
	done = 6632,   -- GoblinMaleZanyNPCVendor
}

local speaking

function ns.Speak(line)
	if not ns.db.options.voice then
		return
	end
	if speaking then
		StopSound(speaking) -- one line at a time
	end
	-- The Dialog channel follows the game's own dialog volume.
	local played, handle = PlaySound(LINES[line], "Dialog")
	speaking = played and handle or nil
end

function ns.IsVoiceOn()
	return ns.db.options.voice
end

function ns.ToggleVoice()
	ns.db.options.voice = not ns.db.options.voice
	if ns.db.options.voice then
		ns.Speak("open")
	elseif speaking then
		StopSound(speaking)
		speaking = nil
	end
end

-- Grubcoin's sales pitch ------------------------------------------------------

local PITCHES = {
	"Trust me, I'm a professional.",
	"Honest prices. Mostly.",
	"No refunds. No questions.",
	"You craft it. I'll take the credit.",
	"Your time is my money.",
	"Buy low. Sell to suckers.",
	"Every copper counts. Especially yours.",
	"Quality goods. Questionable methods.",
	"Some assembly required. All profits final.",
	"I put the \"con\" in economy.",
	"It's not a scam if they click Buy.",
	"Slightly used. Heavily marked up.",
	"Satisfaction guaranteed. Mine, mostly.",
	"Fell off a zeppelin. Barely a scratch.",
	"My word is my bond. Bonds sold separately.",
	"Supply, demand and a little arson.",
	"Five percent to the house. The rest to me.",
	"Everything's for sale. Even the sign.",
	"If it's broken, it's vintage.",
}
local PITCH_SECONDS = 30 -- how long an empty list keeps the same line

local left, last = {}, nil

-- A random line. All of them come by before any is repeated.
function ns.GetPitch()
	if #left == 0 then
		for index = 1, #PITCHES do
			left[index] = index
		end
	end
	local pick = math.random(#left)
	if left[pick] == last then -- the last of the previous round
		pick = pick % #left + 1
	end
	last = table.remove(left, pick)
	return PITCHES[last]
end

local emptyPitch, emptySince

-- The line under the message of an empty list. Lists are redrawn all the time,
-- so it stays a while instead of flickering.
function ns.GetEmptyPitch()
	if not emptyPitch or GetTime() - emptySince > PITCH_SECONDS then
		emptyPitch, emptySince = ns.GetPitch(), GetTime()
	end
	return emptyPitch
end

function ns.WithPitch(message)
	return message .. "|n|n" .. GRAY_FONT_COLOR:WrapTextInColorCode(ns.GetEmptyPitch())
end
