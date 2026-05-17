--[[
	Schema — the canonical description of per-player state.

	Every field on `PlayerState`'s state table is listed here with:
	  • type
	  • who writes (which server module)
	  • who reads (server + whether it ships to the client)

	When you add or rename a field on PlayerState, update this table AND
	`PlayerState.CLIENT_FIELDS` if the client needs it. Drift between the
	two is what this module exists to prevent.

	Pure data. No runtime behaviour. Required by readers as a reference;
	exporting it here keeps the docs and the code adjacent.
--]]

local Schema = {}

-- Per-player state table — full server-side shape.
--
-- Each entry: `name = { type = "...", writers = { ... }, client = bool, notes = "..." }`
-- `client = true` means the field is included in the sanitized snapshot
-- pushed via StateChanged. `client = false` means server-only.
Schema.PlayerState = {
	-- ── identity / podium ──────────────────────────────────────────────
	slot          = { type = "number", writers = {"PlayerState.Create"}, client = true,
		notes = "Podium index (1..MaxPlayers)" },

	-- ── economy ────────────────────────────────────────────────────────
	gold          = { type = "number", writers = {"ShopService", "RoundManager.awardIncome", "RoundRewards"}, client = true },
	level         = { type = "number", writers = {"ShopService.BuyXP", "RoundManager.levelUpFromXP"}, client = true,
		notes = "Caps team size on board." },
	xp            = { type = "number", writers = {"ShopService.BuyXP", "RoundManager.levelUpFromXP", "RoundRewards"}, client = true },
	health        = { type = "number", writers = {"RoundManager.applyCombatResults"}, client = true,
		notes = "0 → eliminated. Max from Config.Economy.StartingHealth." },
	streak        = { type = "number", writers = {"RoundManager.applyCombatResults"}, client = true,
		notes = "Signed; abs value used for streakBonus payout. Shipped to client for the shop streak bar + income tooltip." },

	-- ── shop / bench / board ───────────────────────────────────────────
	shop          = { type = "{ [1..ShopSize] = championId | false }", writers = {"ShopService.Roll"}, client = true,
		notes = "false means bought / empty." },
	shopLocked    = { type = "boolean", writers = {"ShopService.ToggleLock"}, client = true,
		notes = "When true, awardIncome skips auto-roll." },
	bench         = { type = "{ [1..BenchSize] = slot | nil }", writers = {"ShopService", "BoardService"}, client = true,
		notes = "Slot shape: { uid, championId, star, items }. Client receives sanitized form." },
	board         = { type = "{ [hexKey] = slot | nil }", writers = {"ShopService", "BoardService"}, client = true,
		notes = "hexKey = string.format('%d,%d', col, row). Same slot shape as bench." },

	-- ── items ──────────────────────────────────────────────────────────
	itemBench     = { type = "{ [1..ItemBenchSize] = itemId | nil }", writers = {"ItemService"}, client = true,
		notes = "Unequipped items waiting to go on a unit." },

	-- ── patron god (start-of-match pick) ───────────────────────────────
	patron        = { type = "string?", writers = {"PatronService"}, client = true,
		notes = "godId chosen at the start-of-match patron ceremony. nil = not yet picked." },

	-- ── god alignment / boon (set 17 mechanic) ─────────────────────────
	godAffinity   = { type = "{ [godId] = number }", writers = {"SpaceGodService.applyOffer"}, client = true,
		notes = "Counts of offers picked from each god across the match." },
	activeBoon    = { type = "string?", writers = {"SpaceGodService.TryAwakenBoon"}, client = true,
		notes = "godId of the awakened boon (set once at stage 5 if any god was picked >=2)." },
	interestCapPerm = { type = "number", writers = {"SpaceGodService.applyBoonOnAwaken"}, client = false,
		notes = "Permanent interest cap bonus (e.g. Ekko boon adds +2)." },

	-- ── round / lifecycle (writes from RoundManager.broadcastPhase) ────
	phase         = { type = "string", writers = {"RoundManager"}, client = true,
		notes = "planning | combat | carousel | augment | spacegod" },
	stage         = { type = "number", writers = {"RoundManager"}, client = true },
	round         = { type = "number", writers = {"RoundManager"}, client = true },
	phaseEndsAt   = { type = "number", writers = {"RoundManager"}, client = true,
		notes = "workspace:GetServerTimeNow() at phase end." },
	roundLabel    = { type = "string?", writers = {"RoundManager"}, client = true,
		notes = "From RoundFormat — e.g. 'Wolves I' / 'PvP' / 'Augment'." },
	roundKind     = { type = "string?", writers = {"RoundManager"}, client = true,
		notes = "From RoundFormat — pve | pvp | carousel." },
	stageName     = { type = "string?", writers = {"RoundManager"}, client = true,
		notes = "Display name for the current stage, e.g. 'Stage 2: Early Skirmish'." },

	-- ── elimination bookkeeping (server-only) ──────────────────────────
	eliminated    = { type = "boolean", writers = {"RoundManager.markEliminated", "ShopService.OnPlayerLeaving"}, client = false },
	placement     = { type = "number?", writers = {"RoundManager.markEliminated"}, client = false,
		notes = "Final rank — 1 = winner, N = first out." },
	lastResult    = { type = "string?", writers = {"RoundManager.applyCombatResults"}, client = true,
		notes = "'win' | 'loss' — used for income bonus. Shipped to client so the income tooltip can show the +1g win bonus." },
}

-- Slot shape (referenced from `bench` and `board` above).
Schema.Slot = {
	uid        = { type = "number", client = false, notes = "Index into UnitRegistry." },
	championId = { type = "string", client = true },
	star       = { type = "number (1..3)", client = true },
	items      = { type = "{ itemId } | nil", client = true },
	location   = { type = "table", client = false, notes = "Implicit in hexKey / bench index; server-only." },
}

-- Quick sanity test — call this from a test once we have TestEZ wired up.
-- Verifies that PlayerState.CLIENT_FIELDS matches the Schema's client=true
-- entries.
function Schema.AssertClientFieldsMatch(clientFieldsList)
	local expected = {}
	for name, spec in pairs(Schema.PlayerState) do
		if spec.client then expected[name] = true end
	end
	local seen = {}
	for _, name in ipairs(clientFieldsList) do seen[name] = true end
	for name in pairs(expected) do
		if not seen[name] then
			return false, ("Schema field '%s' is marked client=true but missing from CLIENT_FIELDS"):format(name)
		end
	end
	for name in pairs(seen) do
		if not expected[name] then
			return false, ("CLIENT_FIELDS lists '%s' but Schema doesn't mark it client=true"):format(name)
		end
	end
	return true
end

return Schema
