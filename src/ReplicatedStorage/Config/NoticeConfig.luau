--!strict
--@title: NoticeConfig
--[[@description:
	EVERY WORD A TOAST CAN SAY, so rewording the game does not mean hunting 76 call sites across 30
	controllers. Nothing here decides WHEN something is said -- that stays with the system that knows;
	this only owns the words.

	THE WORDS THEMSELVES NOW LIVE IN TWO FILES, and this one is the join:
	  NoticeCore   -- the lines a normal session actually hits. Read and reword these.
	  NoticeExtra  -- corner cases, admin paths and refusal codes most players never see.
	Callers require THIS module and nothing else, so a line moves between the two by cut and paste.

	Three shapes, in both files:
	  Reason[code]        -- a server refusal code -> the line for it (Ability, Gift, Shop, ...)
	  Text.Name           -- a fixed line
	  Say.Name + fill()   -- a line with something in it: "{item} went to {who}"

	ONE MESSAGE, ~40 CHARACTERS. The toast is a single label with no title and no subtitle, so every
	line has to stand on its own -- see docs/notifications.md. Past ~40 the label halves its type size
	to fit a second line, and Notice warns in Studio naming the line that did it.

	A Reason map is the WHOLE message, so a code that is missing from both files prints nothing: every
	caller pairs the lookup with a fallback (`Reason.Gift[why] or Text.GiftFailed`), and the fallbacks
	live in Text for exactly that reason.

	NOT EVERYTHING CAN LIVE HERE, and the gaps are deliberate: an admin command's reply, the duo/gunner
	cue and a redeem code's refusal are composed on the SERVER, and the lobby guide's step labels are
	LobbyGuideConfig's because the arrow and the words are one authored beat.
]]

local RunService = game:GetService("RunService")

local NoticeCore = require(script.Parent.NoticeCore)
local NoticeExtra = require(script.Parent.NoticeExtra)

local NoticeConfig = {}

-- Core wins a collision and Studio names it: a line sitting in both files is the one edit that would
-- look applied and not be.
local function merge(where: string, core: { [string]: any }, extra: { [string]: any }): { [string]: any }
	local out = table.clone(core)
	for key, line in extra do
		if out[key] ~= nil and RunService:IsStudio() then
			warn(`[NoticeConfig] "{key}" is in both NoticeCore and NoticeExtra ({where}); Core's is used`)
		else
			out[key] = line
		end
	end
	return out
end

local Reason = {}
for group, coreLines in NoticeCore.Reason do
	Reason[group] = merge("Reason." .. group, coreLines, NoticeExtra.Reason[group] or {})
end
for group, extraLines in NoticeExtra.Reason do
	if Reason[group] == nil then -- a group Extra has and Core doesn't, rather than silently dropped
		Reason[group] = table.clone(extraLines)
	end
end

NoticeConfig.Reason = Reason
NoticeConfig.Text = merge("Text", NoticeCore.Text, NoticeExtra.Text)
NoticeConfig.Say = merge("Say", NoticeCore.Say, NoticeExtra.Say)
NoticeConfig.Reward = merge("Reward", NoticeCore.Reward, NoticeExtra.Reward)

-- ── {placeholder} filling ───────────────────────────────────────────────────
--
-- Studio-only warn on a key the caller forgot: the template still renders, but with a literal "{who}"
-- in it, and that is the sort of thing that ships because nobody happened to trigger the toast.
function NoticeConfig.fill(template: string, vars: { [string]: any }): string
	local missing: string? = nil
	local out = string.gsub(template, "{(%w+)}", function(key: string): string
		local value = vars[key]
		if value == nil then
			missing = key
			return "{" .. key .. "}"
		end
		return tostring(value)
	end)
	if missing ~= nil and RunService:IsStudio() then
		warn(`[NoticeConfig] "{template}" has no value for \{{missing}}`)
	end
	return out
end

return NoticeConfig
