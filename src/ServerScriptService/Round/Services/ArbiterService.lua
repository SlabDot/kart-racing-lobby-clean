--[[
	ArbiterService — handles the "divine law" picker triggered the first
	time the Arbiter trait reaches tier ≥ 1 (>= 2 unique Arbiter champions)
	on a player's board. Reuses the SpaceGodPicker UI by firing an offer
	with `mode = "arbiter"`. Player picks one of three laws; bots auto-pick
	the first option.

	The chosen law is recorded on `state.arbiterLaw` and applied at combat
	start by planting flags on each player-side Arbiter combatant:

	  - "crit_mana"     -> c.arbiterCritMana = 5   (additive to c.manaOnCrit)
	  - "kill_as"       -> c.arbiterKillAS  = 0.20 (+20% AS for 4s on ally death)
	                       c._arbiterPendingASBuff seeded for the consumer.
	  - "low_hp_immune" -> c.arbiterLowHpImmune = true (CC-immune below 40% HP)

	CONSUMERS REQUIRED (not wired here — intentionally left to follow-up):
	  - CombatDamage crit path should read c.arbiterCritMana and grant the
	    extra mana on crit (or fold into existing c.manaOnCrit at apply time).
	  - CombatSim ally-death hook should consume c._arbiterPendingASBuff and
	    apply a 4s +c.arbiterKillAS attack-speed buff.
	  - CombatSim tick should set c.ccImmune = true when
	    c.arbiterLowHpImmune and (c.hp / c.maxHp) < 0.4.

	State fields owned: state.arbiterOffered (bool), state.arbiterLaw (string).
	Remotes used: "ArbiterOffer" (server -> client), "ArbiterPick" (client -> server).
--]]

local Players             = game:GetService("Players")
local ReplicatedStorage   = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Champions = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))
local Remotes   = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))

local PlayerState = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))
local BotManager  = require(ServerScriptService:WaitForChild("Player"):WaitForChild("Bot"):WaitForChild("BotManager"))

local ArbiterOffer = Remotes.Get("ArbiterOffer")

local ArbiterService = {}

-- Injected by Main.server.lua via Init(). Kept for parity with SpaceGodService;
-- currently no context callbacks are required.
local context = {}

function ArbiterService.Init(opts)
	context = opts or {}
end

-- ─── Trait detection ──────────────────────────────────────────────────

local ARBITER_TRAIT     = "Arbiter"
local TIER_1_THRESHOLD  = 2

local function countUniqueArbiters(state)
	local seen = {}
	local count = 0
	if not state or not state.board then return 0 end
	for _, slot in pairs(state.board) do
		local id = slot and (slot.championId or slot.id)
		if id and not seen[id] then
			local def = Champions.Get(id)
			if def and def.traits then
				for _, t in ipairs(def.traits) do
					if t == ARBITER_TRAIT then
						seen[id] = true
						count = count + 1
						break
					end
				end
			end
		end
	end
	return count
end

-- ─── Law definitions ──────────────────────────────────────────────────

local CHOICES = {
	{ id = "crit_mana",     name = "Law of Insight",   desc = "Arbiters gain +5 mana on every critical strike." },
	{ id = "kill_as",       name = "Law of Vengeance", desc = "Arbiters gain +20% Attack Speed for 4s when an ally dies." },
	{ id = "low_hp_immune", name = "Law of Mercy",     desc = "Arbiters below 40% HP become CC-immune for the rest of combat." },
}

local VALID_LAW = {}
for _, c in ipairs(CHOICES) do VALID_LAW[c.id] = true end

local function buildPayload()
	local copy = {}
	for i, c in ipairs(CHOICES) do
		copy[i] = { id = c.id, name = c.name, desc = c.desc }
	end
	return {
		phase   = "open",
		mode    = "arbiter",
		choices = copy,
	}
end

-- ─── Offer / pick ─────────────────────────────────────────────────────

function ArbiterService.CheckAndOffer(player, state)
	if not state then return false end
	if state.arbiterOffered then return false end
	if state.eliminated then return false end

	if countUniqueArbiters(state) < TIER_1_THRESHOLD then
		return false
	end

	state.arbiterOffered = true

	local payload = buildPayload()

	if BotManager.IsBot(player) then
		-- Bots auto-pick the first option, mirroring SpaceGodService behavior.
		ArbiterService.OnPick(player, 1)
		return true
	end

	ArbiterOffer:FireClient(player, payload)
	return true
end

function ArbiterService.OnPick(player, choiceIndex)
	if typeof(choiceIndex) ~= "number" then return end
	local idx = math.floor(choiceIndex)
	if idx < 1 or idx > #CHOICES then return end

	local state = PlayerState.Get(player)
	if not state then return end
	if not state.arbiterOffered then return end
	if state.arbiterLaw then return end -- already picked

	local choice = CHOICES[idx]
	if not choice or not VALID_LAW[choice.id] then return end

	state.arbiterLaw = choice.id
	PlayerState.PushSnapshot(player)
end

-- ─── Combat-start application ─────────────────────────────────────────

local function isPlayerSideArbiter(c, player)
	if not c or not c.def or not c.def.traits then return false end
	if player and c.owner ~= player then return false end
	for _, t in ipairs(c.def.traits) do
		if t == ARBITER_TRAIT then return true end
	end
	return false
end

function ArbiterService.ApplyAtCombatStart(player, state, combatants)
	if not state or not combatants then return end
	local law = state.arbiterLaw
	if not law then return end

	for _, c in ipairs(combatants) do
		if isPlayerSideArbiter(c, player) then
			if law == "crit_mana" then
				c.arbiterCritMana = 5
				c.manaOnCrit = (c.manaOnCrit or 0) + 5
			elseif law == "kill_as" then
				c.arbiterKillAS = 0.20
				c._arbiterPendingASBuff = { amount = 0.20, duration = 4 }
			elseif law == "low_hp_immune" then
				c.arbiterLowHpImmune = true
			end
		end
	end
end

return ArbiterService
