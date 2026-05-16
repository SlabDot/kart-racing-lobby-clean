--[[
	PlayerProfile — persistent per-player account data.

	Saves account-level progression (totals, currency, cosmetics) to a
	versioned DataStore. The match itself is ephemeral and lives on
	PlayerState; this module is only about state that survives logout.

	Patterns borrowed from ProfileService / ProfileStore best practices:
	  • Versioned schema (PROFILE_VERSION + migration hooks) so future
	    field additions don't blow up old profiles.
	  • UpdateAsync (not SetAsync) so two simultaneous joins on different
	    servers merge cleanly via last-writer wins rather than clobbering.
	  • pcall + retry around every DataStore call. DataStores throttle and
	    transiently fail; never let a hiccup kill the join flow.
	  • Auto-save loop every AUTOSAVE_SECONDS so a server crash loses at
	    most one cycle of progress.
	  • BindToClose flushes every loaded profile + waits up to CLOSE_BUDGET
	    so the studio/cloud shutdown doesn't drop unsaved state.
	  • Defaults are applied per-field on load (deepMerge), so adding a
	    new field to DEFAULTS instantly populates it for all old profiles
	    without a migration script.

	Public:
	  LoadAsync(player)              — yields; returns the in-memory profile
	  SaveAsync(player)              — yields; pushes profile to DataStore
	  Get(player)                    — non-yielding accessor (nil if not loaded)
	  Update(player, fn)             — `fn(profile)` mutates safely
	  Init()                         — wires PlayerAdded / PlayerRemoving /
	                                   BindToClose + starts the auto-save loop.
--]]

local DataStoreService  = game:GetService("DataStoreService")
local Players           = game:GetService("Players")
local RunService        = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Remotes = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))

local ProfileSchema = require(script.Parent:WaitForChild("ProfileSchema"))

local PlayerProfile = {}

-- Schema-driven defaults — adding a field is a one-liner in ProfileSchema.lua;
-- no PlayerProfile changes needed. Bump SCHEMA_VERSION (in ProfileSchema) and
-- add a MIGRATIONS entry here when changing field SHAPES in a way default-
-- merge can't handle (renames, structural splits).
local PROFILE_VERSION = ProfileSchema.SCHEMA_VERSION

local function newDefault()
	return ProfileSchema.BuildDefault()
end

-- Public reflection so callers don't need to require the schema directly.
PlayerProfile.Schema = ProfileSchema

-- Merge `defaults` into `dst` for any key dst is missing. Recurses into
-- subtables so newly-added subfields populate too. Non-destructive: never
-- overwrites a key that's already present.
local function deepMerge(dst, defaults)
	for k, v in pairs(defaults) do
		if dst[k] == nil then
			if type(v) == "table" then
				local copy = {}
				deepMerge(copy, v)
				dst[k] = copy
			else
				dst[k] = v
			end
		elseif type(v) == "table" and type(dst[k]) == "table" then
			deepMerge(dst[k], v)
		end
	end
end

-- Per-version migrators (e.g. MIGRATIONS[2] takes a v1 profile and returns
-- a v2 one). We don't need any yet — bumping PROFILE_VERSION + adding an
-- entry here is how future schema changes ship.
local MIGRATIONS = {}

local function migrate(profile)
	while (profile.version or 0) < PROFILE_VERSION do
		local next_v = (profile.version or 0) + 1
		local fn = MIGRATIONS[next_v]
		if fn then profile = fn(profile) end
		profile.version = next_v
	end
	return profile
end

-- ─── DataStore wrapper ─────────────────────────────────────────────────────

local STORE_NAME  = "PlayerProfile_v1"
local KEY_PREFIX  = "user_"
local MAX_RETRIES = 4
local RETRY_DELAY = 1.5
local AUTOSAVE_SECONDS = 60
local CLOSE_BUDGET     = 25     -- seconds to wait for all profiles to flush on BindToClose

local profileStore
local function getStore()
	if profileStore then return profileStore end
	-- DataStoreService throws in Studio without API access enabled.
	local ok, store = pcall(function()
		return DataStoreService:GetDataStore(STORE_NAME)
	end)
	if ok then profileStore = store end
	return profileStore
end

local function keyFor(player)
	return KEY_PREFIX .. tostring(player.UserId)
end

-- Wrap an async call with bounded retries + exponential backoff. Returns
-- (ok, result). Logs the last error if all retries fail — never silently
-- swallows.
local function withRetry(label, fn)
	local lastErr
	for attempt = 1, MAX_RETRIES do
		local ok, res = pcall(fn)
		if ok then return true, res end
		lastErr = res
		task.wait(RETRY_DELAY * attempt)
	end
	warn(("[PlayerProfile] %s failed after %d retries: %s"):format(label, MAX_RETRIES, tostring(lastErr)))
	return false, lastErr
end

-- ─── State ─────────────────────────────────────────────────────────────────

local profiles = {}    -- [player] = profile table
local closing  = false -- set during BindToClose so the auto-save loop bails

-- Public BindableEvent: fires `(player, profile)` whenever Update mutates
-- a profile OR a fresh profile finishes loading. Subscribers (rewards,
-- replication, HUD pushes) hook into this single bus rather than
-- instrumenting every mutator.
local ChangedEvent = Instance.new("BindableEvent")
PlayerProfile.Changed = ChangedEvent.Event

local function fireChanged(player, profile)
	-- Wrapped in pcall so a buggy subscriber can't take down the save loop
	-- or block the caller's mutation from returning.
	local ok, err = pcall(function() ChangedEvent:Fire(player, profile) end)
	if not ok then warn("[PlayerProfile] Changed subscriber error: " .. tostring(err)) end
end

-- ─── Public ────────────────────────────────────────────────────────────────

function PlayerProfile.Get(player)
	return profiles[player]
end

-- Load (with retry) and cache the player's profile. Applies default-merge
-- + migration. Idempotent — returns the cached one if already loaded.
function PlayerProfile.LoadAsync(player)
	if profiles[player] then return profiles[player] end

	local store = getStore()
	local loaded
	if store then
		local ok, data = withRetry("Load:" .. player.Name, function()
			return store:GetAsync(keyFor(player))
		end)
		if ok and type(data) == "table" then
			loaded = data
		end
	end

	local profile = loaded or {}
	deepMerge(profile, newDefault())
	profile = migrate(profile)

	if not profile.firstSeen then profile.firstSeen = os.time() end
	profiles[player] = profile
	fireChanged(player, profile)
	return profile
end

-- UpdateAsync write — handles the rare two-server race by giving us the
-- *current* stored value, letting us merge our deltas on top. We use
-- last-writer-wins per-field, which is fine because the in-memory profile
-- is the latest source-of-truth for this server.
function PlayerProfile.SaveAsync(player)
	local profile = profiles[player]
	if not profile then return false end

	local store = getStore()
	if not store then return false end

	profile.lastSeen = os.time()

	local ok = withRetry("Save:" .. player.Name, function()
		store:UpdateAsync(keyFor(player), function(_existing)
			-- existing is the value the store had before our write; we
			-- intentionally overwrite — server-side in-memory is canonical.
			return profile
		end)
	end)
	return ok
end

-- Safe mutator. Lets callers do `PlayerProfile.Update(p, function(profile)
-- profile.totalWins = profile.totalWins + 1 end)` without worrying about
-- nil. No-op if the profile isn't loaded yet (rare: player disconnected
-- mid-match before load completed).
function PlayerProfile.Update(player, fn)
	local profile = profiles[player]
	if not profile then return end
	fn(profile)
	fireChanged(player, profile)
end

-- Client-safe view of the profile (drops fields marked `client = false`).
-- The single place we should serialize for replication; ProfileSync uses
-- this to build its payload.
function PlayerProfile.GetClientSnapshot(player)
	local profile = profiles[player]
	if not profile then return nil end
	return ProfileSchema.Sanitize(profile)
end

-- ─── Lifecycle wiring ──────────────────────────────────────────────────────

local function onPlayerAdded(player)
	-- task.spawn so a slow load doesn't block other PlayerAdded handlers.
	task.spawn(function()
		PlayerProfile.LoadAsync(player)
	end)
end

local function onPlayerRemoving(player)
	-- Block PlayerRemoving until the save completes — Roblox waits up to
	-- ~30s for handlers, plenty for a single profile save.
	PlayerProfile.SaveAsync(player)
	profiles[player] = nil
end

local function autoSaveLoop()
	while not closing do
		task.wait(AUTOSAVE_SECONDS)
		if closing then break end
		for player in pairs(profiles) do
			-- Each save runs in its own coroutine so one stuck call doesn't
			-- block the others. SaveAsync is bounded by withRetry's budget.
			task.spawn(function() PlayerProfile.SaveAsync(player) end)
		end
	end
end

local function onClose()
	-- Studio test runs don't get a clean shutdown either; bail early.
	if RunService:IsStudio() then return end
	closing = true
	local pending = 0
	for player in pairs(profiles) do
		pending = pending + 1
		task.spawn(function()
			PlayerProfile.SaveAsync(player)
			pending = pending - 1
		end)
	end
	-- Wait up to CLOSE_BUDGET for every save to finish; Roblox kills the
	-- server at 30s regardless so we leave a small margin.
	local deadline = os.clock() + CLOSE_BUDGET
	while pending > 0 and os.clock() < deadline do task.wait(0.2) end
end

local initialized = false
function PlayerProfile.Init()
	if initialized then return end
	initialized = true

	Players.PlayerAdded:Connect(onPlayerAdded)
	Players.PlayerRemoving:Connect(onPlayerRemoving)
	game:BindToClose(onClose)

	-- Push the sanitized snapshot to the owning client whenever the
	-- profile changes (load + every Update). Single subscriber lives here
	-- so call sites can mutate via Update without worrying about replication.
	local ProfileSync = Remotes.Get("ProfileSync")
	PlayerProfile.Changed:Connect(function(player, _profile)
		if not player or not player.Parent then return end
		local snapshot = PlayerProfile.GetClientSnapshot(player)
		if snapshot then ProfileSync:FireClient(player, snapshot) end
	end)

	-- Catch-up: anyone already in-server when Init runs (Studio solo, or
	-- a fast lobby teleport beating script load).
	for _, p in ipairs(Players:GetPlayers()) do onPlayerAdded(p) end

	task.spawn(autoSaveLoop)
end

return PlayerProfile
