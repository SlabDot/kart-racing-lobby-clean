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
		rounds = {
			{ kind = "pve", label = "Wolves I",  enemies = { "wolf", "wolf", "wolf" },
			  rewards = { gold = 0 } },
			{ kind = "pve", label = "Wolves II", enemies = { "wolf", "wolf", "wolf", "wolf" },
			  rewards = { gold = 2 } },
			{ kind = "carousel", label = "Augment" },
			{ kind = "pve", label = "Krugs",     enemies = { "boar", "boar", "boar", "wolf" },
			  rewards = { components = 1, gold = 2 } },
		},
	},
	[2] = {
		rounds = {
			{ kind = "pvp", label = "PvP" },
			{ kind = "pvp", label = "PvP" },
			{ kind = "pvp", label = "PvP" },
			{ kind = "carousel", label = "Augment" },
			{ kind = "pvp", label = "PvP" },
			{ kind = "pvp", label = "PvP" },
			{ kind = "pvp", label = "PvP" },
		},
	},
	[3] = {
		rounds = {
			{ kind = "pvp", label = "PvP" },
			{ kind = "pvp", label = "PvP" },
			{ kind = "pvp", label = "PvP" },
			{ kind = "carousel", label = "Augment" },
			{ kind = "pvp", label = "PvP" },
			{ kind = "pvp", label = "PvP" },
			{ kind = "pvp", label = "PvP" },
		},
	},
	[4] = {
		rounds = {
			{ kind = "pvp", label = "PvP" },
			{ kind = "pvp", label = "PvP" },
			{ kind = "pvp", label = "PvP" },
			{ kind = "carousel", label = "Augment" },
			{ kind = "pvp", label = "PvP" },
			{ kind = "pvp", label = "PvP" },
			{ kind = "pvp", label = "PvP" },
		},
	},
	-- Stages 5+ fall through to a generated PvP-heavy schedule below.
}

-- For stages past the hand-tuned table, generate a stage of 7 PvP rounds
-- with an Ogre PvE in slot 4. Keeps the loop running into late game without
-- forcing a manual entry every set of 7 rounds.
local function generatedStage()
	return {
		rounds = {
			{ kind = "pvp", label = "PvP" },
			{ kind = "pvp", label = "PvP" },
			{ kind = "pvp", label = "PvP" },
			{ kind = "carousel", label = "Augment" },
			{ kind = "pvp", label = "PvP" },
			{ kind = "pvp", label = "PvP" },
			{ kind = "pvp", label = "PvP" },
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

function RoundFormat.IsPvP(def)
	return def and def.kind == "pvp"
end

function RoundFormat.IsCarousel(def)
	return def and def.kind == "carousel"
end

return RoundFormat
