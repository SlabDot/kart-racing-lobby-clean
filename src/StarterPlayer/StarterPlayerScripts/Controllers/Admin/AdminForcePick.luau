--!strict
--@title: AdminForcePick
--[[@description:
	WHAT the timed "everyone drives X" event hands out, and for how long. Three cycled selections --
	a kart, an ability, a duration -- shared by whichever surface shows them, the way AdminVoltPlaces
	carries the Volt drop's place.

	It exists because the panel used to offer this as one card PER kart and one PER ability, at a fixed
	five minutes: ~30 cards to read, no way to pick both halves, and no way to ask for ten minutes.
	Cards that cycle say the same thing and can say more of it.

	Cycling alone is still slow at this size -- the ability list is twenty long, so the thing you want
	is on average ten clicks away. `setByWord` is the fast path: type "tank" or "skateboard" and it
	lands on it, matching ids AND display names, exactly as `/forcekart` reads its arguments. The cards
	stay for browsing, because typing only helps when you already know the name.

	Both halves may be NONE, but not at once -- the server refuses an event that hands out nothing, so
	`valid()` is what the FORCE button gates on rather than letting it fail at the far end.

	Client-side and per-session: the server re-validates every id it is sent.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)

local AdminForcePick = {}

export type Option = { id: string?, label: string }

-- The head of both lists: "leave this half alone". A kart-only event and an ability-only event are
-- both ordinary things to want, and without this the only way to ask for one is a second surface.
local NONE: Option = { id = nil, label = "none" }

-- Minutes, shortest first: the common case is a couple of minutes of chaos, and the long tail is
-- there for a scheduled event. Mirrors AdminVoltPlaces.MINUTES in shape, not in values -- forcing
-- someone's kart for twelve hours is not the same kind of ask as scattering Volts for twelve hours.
local MINUTES = { 2, 5, 10, 15, 30, 60 }

local karts: { Option }? = nil
local abilities: { Option }? = nil
local kartIndex, abilityIndex, minuteIndex = 1, 1, 2

local listeners: { [string]: () -> () } = {}

-- Only karts with a model in KartTemplates.Base: the same gate AdminVehicleSwap applies, so a card
-- is never offered for a swap the server will refuse.
local function kartOptions(): { Option }
	if karts then
		return karts
	end
	local out: { Option } = { NONE }
	local base = ReplicatedStorage:FindFirstChild("KartTemplates")
	base = base and base:FindFirstChild("Base")
	for _, id in KartConfigs.allKartIds() do
		if base and base:FindFirstChild(id) then
			local cfg = KartConfigs.descriptorOf(id)
			table.insert(out, { id = id, label = (cfg and cfg.Name) or id })
		end
	end
	karts = out
	return out
end

local function abilityOptions(): { Option }
	if abilities then
		return abilities
	end
	local out: { Option } = { NONE }
	for _, id in AbilityConfigs.playerIds() do
		local cfg = AbilityConfigs.get(id)
		table.insert(out, { id = id, label = (cfg and cfg.Name) or id })
	end
	abilities = out
	return out
end

local function announce()
	for _, listener in listeners do
		listener()
	end
end

function AdminForcePick.kart(): Option
	return kartOptions()[kartIndex] or NONE
end

function AdminForcePick.ability(): Option
	return abilityOptions()[abilityIndex] or NONE
end

function AdminForcePick.minutes(): number
	return MINUTES[minuteIndex] or MINUTES[1]
end

function AdminForcePick.stepKart(by: number?)
	local list = kartOptions()
	kartIndex = (kartIndex - 1 + (by or 1)) % #list + 1
	announce()
end

function AdminForcePick.stepAbility(by: number?)
	local list = abilityOptions()
	abilityIndex = (abilityIndex - 1 + (by or 1)) % #list + 1
	announce()
end

function AdminForcePick.stepMinutes(by: number?)
	minuteIndex = (minuteIndex - 1 + (by or 1)) % #MINUTES + 1
	announce()
end

-- Type a name instead of clicking round to it. Ids and display names both, case-insensitive, exact
-- only -- no prefix rule, because "Rocket" and "RocketRain" would otherwise be a coin flip. Returns
-- what it landed on so the caller can say, or nil when the word matches nothing.
-- BOTH sides, not just the typed word: stripping only the input compared "supercar" against the
-- label "super car" and missed every name of more than one word.
local function nameKey(text: string): string
	return string.lower((string.gsub(text, "%s", "")))
end

function AdminForcePick.setByWord(word: string): Option?
	local needle = nameKey(word)
	if #needle == 0 then
		return nil
	end
	for i, option in kartOptions() do
		if option.id and (nameKey(option.id) == needle or nameKey(option.label) == needle) then
			kartIndex = i
			announce()
			return option
		end
	end
	for i, option in abilityOptions() do
		if option.id and (nameKey(option.id) == needle or nameKey(option.label) == needle) then
			abilityIndex = i
			announce()
			return option
		end
	end
	return nil
end

-- Both halves back to none. Cycling to "none" means going all the way round the list you are in, and
-- changing your mind is not a twenty-click operation.
function AdminForcePick.clear()
	kartIndex, abilityIndex = 1, 1
	announce()
end

-- Nothing picked is not an event. Checked here so the FORCE button can say so instead of arming a
-- two-click confirm that ends in the server refusing it.
function AdminForcePick.valid(): boolean
	return AdminForcePick.kart().id ~= nil or AdminForcePick.ability().id ~= nil
end

-- "Tank + Rocket", or whichever half is set. Matches AdminForceLoadout.describe, so the confirm line
-- and the server's own announcement name the event the same way.
function AdminForcePick.describe(): string
	local parts: { string } = {}
	local kart, ability = AdminForcePick.kart(), AdminForcePick.ability()
	if kart.id then
		table.insert(parts, kart.label)
	end
	if ability.id then
		table.insert(parts, ability.label)
	end
	return if #parts > 0 then table.concat(parts, " + ") else "nothing"
end

-- Keyed by surface, not appended: the panel is rebuilt per character, and a rebuilt page must replace
-- its listener rather than stack another copy onto a module that outlives it.
function AdminForcePick.onChange(key: string, listener: () -> ())
	listeners[key] = listener
end

return AdminForcePick
