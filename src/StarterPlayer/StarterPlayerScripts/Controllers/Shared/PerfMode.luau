--!strict
--@title: PerfMode
--[[@description:
	The client's performance bundle, in one place. Two rows in Settings > Video drive it:
	Setting_PerfMode (the bundle) and Setting_RivalFx (all / near / off).

	Both DEFAULT PER DEVICE: absent means ON for a touch device and OFF everywhere else, so a phone
	gets the cheap look on its first join without anyone opening a menu, and a PC never does. The
	resolved default is stamped onto the attribute so the settings panel shows the same answer these
	getters give (and so it then persists like any other pref).

	Consumers decide what the bundle means for them — there is deliberately no knob per effect. The
	getters are cached upvalues refreshed on the attribute signal, because they are read per kart per
	frame (VfxGate) and a GetAttribute there is itself part of the cost being saved.
]]

local Players = game:GetService("Players")

local InputMode = require(script.Parent.InputMode)

local PerfMode = {}

local player = Players.LocalPlayer

local MODE_ATTR = "Setting_PerfMode"
local RIVAL_ATTR = "Setting_RivalFx"

export type RivalFx = "all" | "near" | "off"

local perfOn = false
local rivalFx: RivalFx = "all"
local listeners: { () -> () } = {}

local function resolve()
	local m = player:GetAttribute(MODE_ATTR)
	perfOn = if typeof(m) == "boolean" then m else InputMode.isTouchDevice()

	local r = player:GetAttribute(RIVAL_ATTR)
	if r == "all" or r == "near" or r == "off" then
		rivalFx = r :: RivalFx
	else
		rivalFx = if perfOn then "off" else "all"
	end
end

local function refresh()
	local wasOn, wasRival = perfOn, rivalFx
	resolve()
	if wasOn == perfOn and wasRival == rivalFx then
		return
	end
	for _, fn in listeners do
		task.spawn(fn)
	end
end

-- Is the cheap look on? Each consumer reads this and decides what to drop — rival cosmetics and LOD
-- distances (RemoteKartView), post-processing (LightingController), ambient world motion, own-kart
-- dust. NOT shadows or bloom: dropping either washes the scene out instead of cheapening it, so they
-- answer to the Quality row and the touch-device rule instead.
function PerfMode.on(): boolean
	return perfOn
end

-- Cosmetics on OTHER people's karts: every one, only the close ones, or none. Separate from the
-- bundle because it is the one knob whose middle setting is worth having.
function PerfMode.rivalFx(): RivalFx
	return rivalFx
end

function PerfMode.onChanged(fn: () -> ())
	table.insert(listeners, fn)
end

resolve()
-- Stamp the device default so the panel row agrees with what everything else already believes. Only
-- when absent: a returning player's saved value lands later via the profile hydration and wins.
if player:GetAttribute(MODE_ATTR) == nil then
	player:SetAttribute(MODE_ATTR, perfOn)
end
if player:GetAttribute(RIVAL_ATTR) == nil then
	player:SetAttribute(RIVAL_ATTR, rivalFx)
end
player:GetAttributeChangedSignal(MODE_ATTR):Connect(refresh)
player:GetAttributeChangedSignal(RIVAL_ATTR):Connect(refresh)

return PerfMode
