--[[
	GunGoddessService — handles Miss Fortune's "Gun Goddess" trait picker.

	When a player first fields Miss Fortune (championId == "missfortune"),
	they're offered one of three modes — Conduit / Challenger / Replicator —
	which grants Miss Fortune that trait in addition to her own innate ones.
	The picker UI is the existing `SpaceGodPicker` screen reused via a
	dedicated `GunGoddessOffer` remote with `mode = "gunGoddess"`.

	State fields owned by this service (added in PlayerState.Create):
	  - state.gunGoddessOffered (bool) — guard so the offer fires only once.
	  - state.gunGoddessMode    (string|nil) — "conduit"|"challenger"|"replicator".

	Remotes registered in Remotes.lua:
	  - GunGoddessOffer (server → client) — opens the picker.
	  - GunGoddessPick  (client → server) — the player's choice (1|2|3).

	Bots auto-pick choice 1 the moment the offer would fire so they don't
	stall the round.
--]]

local Players             = game:GetService("Players")
local ReplicatedStorage   = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Remotes     = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))

local PlayerState = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))
local BotManager  = require(ServerScriptService:WaitForChild("Player"):WaitForChild("Bot"):WaitForChild("BotManager"))

local GunGoddessOffer = Remotes.Get("GunGoddessOffer")
local GunGoddessPick  = Remotes.Get("GunGoddessPick")

local GunGoddessService = {}

-- Mode id (lowercase, used in state) → trait name (PascalCase, matches
-- the keys used in c.activeTraits / trait hook dispatch).
local MODE_TO_TRAIT = {
	conduit    = "Conduit",
	challenger = "Challenger",
	replicator = "Replicator",
}

local CHOICES = {
	{ id = "conduit",    name = "Conduit Mode",    desc = "Miss Fortune fires faster — gains the Conduit trait." },
	{ id = "challenger", name = "Challenger Mode", desc = "Miss Fortune dashes on kill — gains the Challenger trait." },
	{ id = "replicator", name = "Replicator Mode", desc = "Miss Fortune's ability fires twice — gains the Replicator trait." },
}

-- ─── Helpers ───────────────────────────────────────────────────────────

local function boardHasMissFortune(state)
	if not state or not state.board then return false end
	for _, slot in pairs(state.board) do
		if slot and slot.championId == "missfortune" then
			return true
		end
	end
	return false
end

-- ─── Public API ────────────────────────────────────────────────────────

function GunGoddessService.CheckAndOffer(player, state)
	if not state then return false end
	if state.eliminated then return false end
	if state.gunGoddessOffered then return false end
	if state.gunGoddessMode then return false end
	if not boardHasMissFortune(state) then return false end

	state.gunGoddessOffered = true

	local payload = {
		phase   = "open",
		mode    = "gunGoddess",
		choices = {
			{ id = CHOICES[1].id, name = CHOICES[1].name, desc = CHOICES[1].desc },
			{ id = CHOICES[2].id, name = CHOICES[2].name, desc = CHOICES[2].desc },
			{ id = CHOICES[3].id, name = CHOICES[3].name, desc = CHOICES[3].desc },
		},
	}

	GunGoddessOffer:FireClient(player, payload)
	PlayerState.PushSnapshot(player)

	-- Bots auto-pick immediately so the picker never blocks the round.
	if BotManager.IsBot(player) then
		GunGoddessService.OnPick(player, 1)
	end

	return true
end

function GunGoddessService.OnPick(player, choiceIndex)
	local idx = tonumber(choiceIndex)
	if not idx or idx < 1 or idx > 3 then return end

	local state = PlayerState.Get(player)
	if not state then return end
	if state.gunGoddessMode then return end -- already locked in

	local choice = CHOICES[idx]
	if not choice then return end

	state.gunGoddessMode = choice.id
	PlayerState.PushSnapshot(player)
end

function GunGoddessService.ApplyAtCombatStart(player, state, combatants)
	if not state or not combatants then return end
	local mode = state.gunGoddessMode
	if not mode then return end

	local traitName = MODE_TO_TRAIT[mode]
	if not traitName then return end

	for _, c in ipairs(combatants) do
		if c and c.championId == "missfortune" then
			c.activeTraits = c.activeTraits or {}
			c.activeTraits[traitName] = 1
		end
	end
end

-- ─── Wiring ────────────────────────────────────────────────────────────

GunGoddessPick.OnServerEvent:Connect(function(player, choiceIndex)
	GunGoddessService.OnPick(player, choiceIndex)
end)

return GunGoddessService
