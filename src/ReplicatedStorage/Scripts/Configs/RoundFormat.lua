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
		-- TFT-identical opening: carousel-style pick at 1-1, then three
		-- "Lesser" PvE waves (Krugs / Wolves / Raptors) that drop loot
		-- with no HP damage on loss.
		name = "Stage 1: Tutorial",
		rounds = {
			{ kind = "spacegod", label = "First Pick" },                        -- 1-1: carousel substitute (champion + auto-granted component)
			{ kind = "pve", label = "Lesser Krugs",   enemies = { "lesser_krug", "lesser_krug", "lesser_krug" },
			  rewards = { gold = 0, components = 1 } },                          -- 1-2
			{ kind = "pve", label = "Lesser Wolves",  enemies = { "lesser_wolf", "lesser_wolf", "lesser_wolf" },
			  rewards = { gold = 2, components = 1 } },                          -- 1-3
			{ kind = "pve", label = "Lesser Raptors", enemies = { "lesser_raptor", "lesser_raptor", "lesser_raptor", "lesser_raptor" },
			  rewards = { gold = 2, components = 1 } },                          -- 1-4
		},
	},
	[2] = {
		-- TFT 2-7 is "Krugs" (the first big PvE wave). 2-1 is the first
		-- augment (Silver), 2-4 is the second carousel.
		name = "Stage 2: Early Skirmish",
		rounds = {
			{ kind = "augment",  label = "Augment" },          -- 2-1 Silver pick
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pvp",      label = "PvP" },
			{ kind = "spacegod", label = "Space Gods" },        -- 2-4 carousel
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pve",      label = "Krugs", enemies = { "krug", "krug", "krug" },
			  rewards = { gold = 3 } },                          -- 2-7 Krugs
		},
	},
	[3] = {
		-- TFT 3-2 is the Gold augment; 3-7 is "Wolves" (medium pack).
		name = "Stage 3: Mid Game",
		rounds = {
			{ kind = "pvp",      label = "PvP" },
			{ kind = "augment",  label = "Augment" },          -- 3-2 Gold pick
			{ kind = "pvp",      label = "PvP" },
			{ kind = "spacegod", label = "Space Gods" },        -- 3-4 carousel
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pve",      label = "Wolves", enemies = { "wolf", "wolf", "wolf", "boar" },
			  rewards = { gold = 3, components = 1 } },          -- 3-7 Wolves
		},
	},
	[4] = {
		-- TFT 4-3 is the Prismatic augment; 4-7 is "Raptors" (fast ranged pack).
		name = "Stage 4: Power Spike",
		rounds = {
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pvp",      label = "PvP" },
			{ kind = "augment",  label = "Augment" },          -- 4-3 Prismatic pick
			{ kind = "spacegod", label = "Space Gods" },        -- 4-4 carousel
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pve",      label = "Raptors", enemies = { "raptor", "raptor", "raptor", "raptor" },
			  rewards = { gold = 4, components = 1 } },          -- 4-7 Raptors
		},
	},
	[5] = {
		-- TFT 5-7 is "Birds" (Razorbirds — big ranged pack).
		name = "Stage 5: Late Game",
		rounds = {
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pvp",      label = "PvP" },
			{ kind = "augment",  label = "Augment" },
			{ kind = "spacegod", label = "Space Gods" },
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pve",      label = "Birds", enemies = { "harpy", "harpy", "harpy" },
			  rewards = { gold = 5, components = 1 } },          -- 5-7 Birds
		},
	},
	[6] = {
		-- TFT 6-7 transitions to dragons/heralds — boss-tier PvE.
		name = "Stage 6: Boss Stage",
		rounds = {
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pvp",      label = "PvP" },
			{ kind = "augment",  label = "Augment" },
			{ kind = "spacegod", label = "Space Gods" },
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pvp",      label = "PvP" },
			{ kind = "pve",      label = "Heralds", enemies = { "ogre", "wight", "wight" },
			  rewards = { gold = 6, components = 1 } },
		},
	},
	-- Stages 7+ fall through to a generated PvP-heavy schedule below.
}

-- For stages past the hand-tuned table, generate a stage of 7 rounds with
-- a Dragon-tier PvE in slot 7. Late-game lobbies usually end in stage 6-7
-- anyway, so this is the safety net.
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
			{ kind = "pve", label = "Dragon", enemies = { "boss", "drake", "drake" },
			  rewards = { gold = 7, components = 1 } },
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
