--[[
	RoundFormat — declarative campaign schedule.

	The whole stage / round layout lives here as a flat data table. RoundManager
	reads from it; nobody else interprets stage/round numbers directly. To add
	a round, add an entry — no engine changes required.

	Round shape:
	  {
	    kind    = "pve" | "pvp",
	    label   = "Wolves"       -- shown on the HUD during planning + combat
	    enemies = { "wolf", "wolf", "wolf" }   -- PvE only; resolved as Creeps ids
	    rewards = {              -- applied by RoundRewards.Award post-combat
	      gold       = 2,        -- flat gold, regardless of win/loss
	      components = 1,        -- item components, granted on WIN only
	      xp         = 0,        -- bonus XP on top of the standard +2
	    },
	  }

	TFT pattern this targets:
	  • Stage 1 = 4 PvE rounds (economy/tempo ramp).
	  • Stage 2+ = 7 rounds: three PvP, one PvE in slot 4 (loot break), three PvP.

	Rewards declared here are *in addition to* the standard end-of-round
	economy (base income + interest + streak + win bonus) which lives in
	RoundManager.awardIncome. Use rewards for *round-specific* bonuses
	(component drops, PvE loot, etc.).
--]]

local RoundFormat = {}

-- A bye-style mini PvE used when matchmaking can't pair a player up.
RoundFormat.FallbackBye = {
	kind = "pve", label = "Wolves (Bye)",
	enemies = { "wolf", "wolf", "wolf" },
	rewards = {},
}

RoundFormat.Stages = {
	[1] = {
		name = "Stage 1: Tutorial",
		rounds = {
			{ kind = "pve", label = "Minions I",   enemies = { "wolf", "wolf", "wolf" },
			  rewards = { gold = 0, components = 1 } },
			{ kind = "pve", label = "Minions II",  enemies = { "wolf", "wolf", "wolf", "wolf" },
			  rewards = { gold = 2 } },
			{ kind = "pve", label = "Minions III", enemies = { "boar", "boar", "wolf" },
			  rewards = { gold = 2, components = 1 } },
			{ kind = "spacegod", label = "Space Gods" },
		},
	},
	[2] = {
		name = "Stage 2: Early Skirmish",
		rounds = {
			{ kind = "augment",  label = "Augment" },          -- Silver pick (2-1)
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pvp",      label = "PvP" },
			{ kind = "spacegod", label = "Space Gods" },
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pve",      label = "Wolves", enemies = { "wolf", "wolf", "wolf", "wolf" },
			  rewards = { gold = 3 } },
		},
	},
	[3] = {
		name = "Stage 3: Mid Game",
		rounds = {
			{ kind = "pvp",      label = "PvP" },
			{ kind = "augment",  label = "Augment" },          -- Gold pick (3-2)
			{ kind = "pvp",      label = "PvP" },
			{ kind = "spacegod", label = "Space Gods" },
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pve",      label = "Krugs", enemies = { "boar", "boar", "boar", "wolf" },
			  rewards = { gold = 3, components = 1 } },
		},
	},
	[4] = {
		name = "Stage 4: Power Spike",
		rounds = {
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pvp",      label = "PvP" },
			{ kind = "augment",  label = "Augment" },          -- Prismatic pick (4-3)
			{ kind = "spacegod", label = "Space Gods" },
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pve",      label = "Raptors", enemies = { "wolf", "wolf", "boar", "boar", "wolf" },
			  rewards = { gold = 4, components = 1 } },
		},
	},
	-- Stages 5+ fall through to a generated PvP-heavy schedule below.
}

-- For stages past the hand-tuned table, generate a stage of 7 PvP rounds
-- with an Ogre PvE in slot 4. Keeps the loop running into late game without
-- forcing a manual entry every set of 7 rounds.
local function generatedStage()
	return {
		name = "Late Game",
		rounds = {
			{ kind = "pvp", label = "PvP" },
			{ kind = "pvp", label = "PvP" },
			{ kind = "pvp", label = "PvP" },
			{ kind = "augment",  label = "Augment" },
			{ kind = "pvp", label = "PvP" },
			{ kind = "pvp", label = "PvP" },
			{ kind = "pve", label = "Birds",   enemies = { "wolf", "boar", "wolf", "boar", "wolf", "boar" },
			  rewards = { gold = 5, components = 1 } },
		},
	}
end

local function stageEntry(stage)
	return RoundFormat.Stages[stage] or generatedStage()
end

function RoundFormat.GetRound(stage, round)
	local s = stageEntry(stage)
	return s.rounds[round]
end

function RoundFormat.RoundsInStage(stage)
	local s = stageEntry(stage)
	return #s.rounds
end

function RoundFormat.GetStageName(stage)
	local s = stageEntry(stage)
	return s.name or ("Stage " .. tostring(stage))
end

function RoundFormat.IsPvP(def)
	return def and def.kind == "pvp"
end

function RoundFormat.IsCarousel(def)
	return def and def.kind == "carousel"
end

function RoundFormat.IsAugment(def)
	return def and def.kind == "augment"
end

function RoundFormat.IsSpaceGod(def)
	return def and def.kind == "spacegod"
end

return RoundFormat
