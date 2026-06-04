--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: AbilitySlotState
--[[@description:
	Client-side reactive view of the LOCAL player's ability-loadout slot count.

	The admin-abuse ">3 abilities" command widens a target's EquippedAbilities
	array server-side (DataService:Set). That array already replicates through the
	profile replica, so the slot count is simply how many entries it currently
	holds — there's no separate persistent channel to keep in sync. This module
	derives N = clamp(#EquippedAbilities, DEFAULT_SLOTS, MAX_SLOTS) and fires
	subscribers whenever it changes, so AbilityHUD can add/remove slot cards and
	AbilityClient can bind/unbind the extra keys (F/C/V/...) live, mid-race.

	Usage:
		local SlotState = require(... AbilitySlotState)
		SlotState.start()                     -- idempotent; begins watching the replica
		local n = SlotState.get()             -- current count (>= DEFAULT_SLOTS)
		local unsub = SlotState.subscribe(fn) -- fn(n) on every change; call unsub() to stop
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SlotConfig = require(ReplicatedStorage.Shared.Abilities.Util.AbilitySlotConfig)
local DataController = require(script.Parent.Parent.DataController)

local AbilitySlotState = {}

local started = false
local current = SlotConfig.DEFAULT_SLOTS
local subscribers: { (number) -> () } = {}

-- Slot count = number of equipped entries, clamped into the supported range.
-- A short/legacy 3-entry array reads as 3; an admin-widened array reads as its
-- new length (capped at MAX_SLOTS so a spoofed giant array can't overflow KEYS).
local function computeCount(): number
	local loadout: any = nil
	pcall(function()
		loadout = DataController:Get("EquippedAbilities")
	end)
	local n = if type(loadout) == "table" then #loadout else SlotConfig.DEFAULT_SLOTS
	return SlotConfig.clampCount(n)
end

local function recompute()
	local n = computeCount()
	if n == current then return end
	current = n
	for _, fn in subscribers do
		local ok, err = pcall(fn, n)
		if not ok then
			warn(string.format("[AbilitySlotState] subscriber errored: %s", tostring(err)))
		end
	end
end

function AbilitySlotState.get(): number
	return current
end

-- fn(n) is invoked on every change (NOT immediately on subscribe — callers
-- render their initial state from .get()). Returns an unsubscribe function.
function AbilitySlotState.subscribe(fn: (number) -> ()): () -> ()
	table.insert(subscribers, fn)
	return function()
		local idx = table.find(subscribers, fn)
		if idx then table.remove(subscribers, idx) end
	end
end

function AbilitySlotState.start()
	if started then return end
	started = true

	DataController:OnReady(function()
		recompute()
		-- Prefer the raw replica's general change listener so a whole-array
		-- replace (server Set of EquippedAbilities) is caught; fall back to the
		-- keyed change hook if the replica isn't exposed.
		local replica: any = nil
		pcall(function()
			replica = DataController:GetReplica()
		end)
		if replica and type(replica.OnChange) == "function" then
			pcall(function()
				replica:OnChange(function(_action: any, path: any)
					local key = if type(path) == "table" then path[1] else nil
					if key == "EquippedAbilities" then
						recompute()
					end
				end)
			end)
		else
			pcall(function()
				DataController:OnChange("EquippedAbilities", recompute)
			end)
		end
	end)
end

return AbilitySlotState
