--[[
	ProfileSchema — single source of truth for the persistent profile.

	One table drives THREE things:
	  • `BuildDefault()` returns a fresh profile filled from .default values.
	  • `Sanitize(profile)` strips fields marked `client = false`, returning
	    the snapshot we replicate to the client.
	  • The deepMerge pass in PlayerProfile uses .default to back-fill any
	    field a stored profile is missing, so adding a new entry here is the
	    ONLY change needed to roll out a new field.

	Adding a new field — pick a name + default + visibility, write one line:

	    totalKills = { default = 0, type = "number", client = true,
	      notes = "Lifetime unit-kill count" },

	No migration needed. No PlayerProfile changes. No client changes. The
	new field reads + writes through the same Update / Award path.

	If you need to MUTATE existing data on load (e.g. rename a field,
	change a structure), bump SCHEMA_VERSION here and add a migrator in
	`PlayerProfile.MIGRATIONS[next_v]`. Default-merge alone handles all
	additive changes.
--]]

local ProfileSchema = {}

ProfileSchema.SCHEMA_VERSION = 1

-- Each entry:
--   default   — initial value for new / partial profiles
--   type      — basic type name (informational, used by validators if added)
--   client    — true if replicated to the player's client via ProfileSync
--   notes     — optional human-readable description
ProfileSchema.Fields = {
	-- ── core counters ──────────────────────────────────────────────────
	totalGames    = { default = 0, type = "number", client = true,
		notes = "Lifetime match count." },
	totalWins     = { default = 0, type = "number", client = true,
		notes = "Lifetime first-place finishes." },
	placements    = { default = {}, type = "table", client = true,
		notes = "[1..8] = count of finishes at each placement." },
	bestPlacement = { default = nil, type = "number?", client = true,
		notes = "Lowest (best) placement ever achieved." },

	-- ── progression ────────────────────────────────────────────────────
	level         = { default = 1, type = "number", client = true,
		notes = "Account level (separate from in-match unit level)." },
	xp            = { default = 0, type = "number", client = true,
		notes = "XP toward next account level." },
	totalXp       = { default = 0, type = "number", client = true,
		notes = "Lifetime XP accumulated (never decreases on level-up)." },

	-- ── currencies ─────────────────────────────────────────────────────
	coins         = { default = 0, type = "number", client = true,
		notes = "Soft currency earned from matches." },
	gems          = { default = 0, type = "number", client = true,
		notes = "Hard currency (future: Robux purchases)." },

	-- ── combat aggregates ──────────────────────────────────────────────
	totalDamage   = { default = 0, type = "number", client = true,
		notes = "Lifetime damage dealt across all matches." },
	totalHealing  = { default = 0, type = "number", client = true,
		notes = "Lifetime healing done across all matches." },

	-- ── patron / cosmetics ─────────────────────────────────────────────
	patronHistory = { default = {}, type = "table", client = true,
		notes = "[godId] = times pledged that god as match patron." },
	cosmetics     = { default = { unlocked = {} }, type = "table", client = true,
		notes = "Owned skins / arena themes / patron-skin unlocks." },

	-- ── client prefs (forwarded but server-owned) ──────────────────────
	settings      = { default = {}, type = "table", client = true,
		notes = "Persisted UI settings (mute, autosort, etc.)." },

	-- ── bookkeeping ────────────────────────────────────────────────────
	firstSeen     = { default = nil, type = "number?", client = false,
		notes = "os.time() of the very first load." },
	lastSeen      = { default = nil, type = "number?", client = false,
		notes = "os.time() of the most recent save." },
}

-- Build a fresh profile from the schema's defaults. Returns a new table —
-- safe to mutate without affecting subsequent calls (defaults are shallow-
-- cloned for table types).
function ProfileSchema.BuildDefault()
	local profile = { version = ProfileSchema.SCHEMA_VERSION }
	for name, field in pairs(ProfileSchema.Fields) do
		local d = field.default
		if type(d) == "table" then
			local copy = {}
			for k, v in pairs(d) do copy[k] = v end
			profile[name] = copy
		else
			profile[name] = d
		end
	end
	return profile
end

-- Strip server-only fields. Returns a NEW table containing only the
-- entries marked `client = true`, plus the schema version (so the client
-- can guard against stale snapshots after a deploy).
function ProfileSchema.Sanitize(profile)
	local out = { version = profile.version }
	for name, field in pairs(ProfileSchema.Fields) do
		if field.client then out[name] = profile[name] end
	end
	return out
end

return ProfileSchema
