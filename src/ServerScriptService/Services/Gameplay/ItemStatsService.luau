--@title: ItemStatsService
--[[@description:
	The only writer of the per-kart / per-ability stat sheet the garage shows (profile KartStats /
	AbilityStats, rows in Config.ItemStatsConfig). Two kinds of source feed it:

	  * per race — recordRace, called from BOTH payout paths (RoundService.scoreAndAward + Match.payout)
	  * live while driving — drive(), called off the pose stream, plus ability casts and landed hits

	Nothing is written to the profile as it arrives: a pose packet lands 30x a second per driver, so
	totals accumulate in memory and flush as one whole-table Set per map (which is also what makes the
	client's OnChange fire). Flushes happen on a timer, at the end of a race, and on profile.OnSave —
	the last one is why a player who leaves mid-race still keeps the distance they drove.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")

local ItemStatsService = {}

local FLUSH_INTERVAL = 20

-- Rising-edge collision debounce. `Collided` is a client-declared field on the pose packet, so this
-- counter is cosmetic by nature; the gap is what stops a held-true flag from counting 30 bumps a
-- second, not an anti-cheat claim. See docs/anticheat.md for what IS verified.
local BUMP_DEBOUNCE = 0.4
-- A pose gap longer than this is a stall (streaming hitch, alt-tab), not driving — crediting it would
-- hand out minutes of "time driven" and kilometres of distance for standing still.
local MAX_POSE_DT = 0.5

-- player -> { KartStats = { id -> { key -> delta } }, AbilityStats = ... }. Deltas, not totals: the
-- profile is the truth and a flush adds onto whatever is there.
local pending: { [Player]: { [string]: { [string]: { [string]: number } } } } = {}
-- Same shape, but these keys take a MAX rather than a sum (top speed).
local pendingMax: { [Player]: { [string]: { [string]: { [string]: number } } } } = {}
-- player -> per-kart live driving state (last pose time, last bump time)
local driving: { [Player]: { at: number, bumpAt: number, collided: boolean } } = {}

local FIELD = { kart = "KartStats", ability = "AbilityStats" }

local function bucket(store, player: Player, field: string, id: string): { [string]: number }
	local perPlayer = store[player]
	if not perPlayer then
		perPlayer = {}
		store[player] = perPlayer
	end
	local perField = perPlayer[field]
	if not perField then
		perField = {}
		perPlayer[field] = perField
	end
	local perId = perField[id]
	if not perId then
		perId = {}
		perField[id] = perId
	end
	return perId
end

local function valid(id: any): boolean
	return type(id) == "string" and id ~= ""
end

-- Add `amount` to one stat. `scope` is "kart" or "ability".
function ItemStatsService.bump(player: Player?, scope: string, id: any, key: string, amount: number?)
	local field = FIELD[scope]
	if not (player and field and valid(id)) then
		return
	end
	local n = amount or 1
	if n == 0 or n ~= n then
		return
	end
	local b = bucket(pending, player, field, id)
	b[key] = (b[key] or 0) + n
end

-- Record a personal best (top speed). Kept apart from bump so a flush can't turn a record into a sum.
function ItemStatsService.best(player: Player?, scope: string, id: any, key: string, value: number)
	local field = FIELD[scope]
	if not (player and field and valid(id)) or value ~= value then
		return
	end
	local b = bucket(pendingMax, player, field, id)
	-- `nil`, not 0, is what "no record yet" has to compare against: bestPos is stored NEGATED (see
	-- recordRace) and every real value of it loses to a 0 default.
	if b[key] == nil or value > b[key] then
		b[key] = value
	end
end

local function applyTo(map: any, deltas: { [string]: { [string]: number } }, isMax: boolean): any
	local out = if type(map) == "table" then table.clone(map) else {}
	for id, keys in deltas do
		local row = if type(out[id]) == "table" then table.clone(out[id]) else {}
		for key, delta in keys do
			local current = tonumber(row[key])
			if isMax then
				row[key] = if current == nil then delta else math.max(current, delta)
			else
				row[key] = (current or 0) + delta
			end
		end
		out[id] = row
	end
	return out
end

-- Fold every pending delta for `player` into the profile, one Set per map. Whole-table on purpose:
-- the client's OnChange("KartStats") is what repaints an open Stats panel.
function ItemStatsService.flush(player: Player)
	local sums, maxes = pending[player], pendingMax[player]
	if not (sums or maxes) then
		return
	end
	pending[player] = nil
	pendingMax[player] = nil
	if not DataService:GetProfile(player) then
		return -- profile gone (leaving); the deltas die with it rather than resurrecting a dead session
	end
	for _, field in FIELD do
		local add, best = sums and sums[field], maxes and maxes[field]
		if add or best then
			local map = DataService:Get(player, field)
			if add then
				map = applyTo(map, add, false)
			end
			if best then
				map = applyTo(map, best, true)
			end
			DataService:Set(player, field, map)
		end
	end
end

-- Live telemetry off the kart pose stream (KartService/Net/Inbound). Called per packet per driver, so
-- it stays arithmetic on an in-memory table — nothing here touches the profile.
function ItemStatsService.drive(player: Player, kartId: any, speed: number, collided: boolean, drift: boolean, onGround: boolean)
	if not valid(kartId) then
		return
	end
	local now = os.clock()
	local state = driving[player]
	if not state then
		driving[player] = { at = now, bumpAt = 0, collided = false }
		return -- no interval to credit yet
	end
	local dt = now - state.at
	state.at = now
	if dt <= 0 or dt > MAX_POSE_DT then
		return
	end

	local b = bucket(pending, player, "KartStats", kartId)
	b.driveTime = (b.driveTime or 0) + dt
	if speed > 1 then
		b.distance = (b.distance or 0) + speed * dt
		ItemStatsService.best(player, "kart", kartId, "topSpeed", speed)
	end
	if drift then
		b.driftTime = (b.driftTime or 0) + dt
	end
	if not onGround then
		b.airTime = (b.airTime or 0) + dt
	end
	-- Rising edge only: the flag stays true for as long as the client is resolving the contact.
	if collided and not state.collided and now - state.bumpAt > BUMP_DEBOUNCE then
		state.bumpAt = now
		b.bumps = (b.bumps or 0) + 1
	end
	state.collided = collided
end

-- One race's worth of per-kart and per-ability totals. `entry` is the result row both payout paths
-- build (position / lap / won / coins), so this is the same story on a match server and in an arena.
function ItemStatsService.recordRace(player: Player, kartId: any, abilities: any, entry: any)
	local won = entry.won == true
	local position = tonumber(entry.position) or 0
	local laps = tonumber(entry.lap) or 0
	local volts = (tonumber(entry.coins) or 0) + (tonumber(entry.levelVolts) or 0) + (tonumber(entry.kartVolts) or 0)

	if valid(kartId) then
		ItemStatsService.bump(player, "kart", kartId, "races", 1)
		ItemStatsService.bump(player, "kart", kartId, "laps", laps)
		ItemStatsService.bump(player, "kart", kartId, "volts", volts)
		if won then
			ItemStatsService.bump(player, "kart", kartId, "wins", 1)
		end
		if position >= 1 and position <= 3 then
			ItemStatsService.bump(player, "kart", kartId, "podiums", 1)
		end
		if position >= 1 then
			-- A BEST finish, so it counts DOWN. Stored negated because the flush only knows how to keep
			-- the larger of two numbers; the client negates it back.
			ItemStatsService.best(player, "kart", kartId, "bestPos", -position)
		end
	end

	if type(abilities) == "table" then
		local seen = {}
		for _, abilityId in abilities do
			if valid(abilityId) and not seen[abilityId] then
				seen[abilityId] = true
				ItemStatsService.bump(player, "ability", abilityId, "races", 1)
				if won then
					ItemStatsService.bump(player, "ability", abilityId, "wins", 1)
				end
			end
		end
	end
	ItemStatsService.flush(player)
end

function ItemStatsService:Init() end

function ItemStatsService:Start()
	local AbilityService = Import("AbilityService")
	local ActionFeed = require(ReplicatedStorage.Scripts.ActionFeed)

	-- A cast is credited to the ability AND to the kart it was cast from — "what do I actually use this
	-- kart for" is half of what the sheet is for.
	AbilityService.onCast(function(player: Player, abilityId: string)
		ItemStatsService.bump(player, "ability", abilityId, "casts", 1)
		ItemStatsService.bump(player, "kart", DataService:Get(player, "EquippedKart"), "casts", 1)
	end)

	-- One landing, already deduped per victim per cast by the feed.
	ActionFeed.onHit(function(casterId: number, victimId: number, abilityId: string)
		local caster = Players:GetPlayerByUserId(casterId)
		if caster then
			ItemStatsService.bump(caster, "ability", abilityId, "hits", 1)
			ItemStatsService.bump(caster, "kart", DataService:Get(caster, "EquippedKart"), "hits", 1)
		end
		local victim = Players:GetPlayerByUserId(victimId)
		if victim then
			ItemStatsService.bump(victim, "ability", abilityId, "hitsTaken", 1)
			ItemStatsService.bump(victim, "kart", DataService:Get(victim, "EquippedKart"), "hitsTaken", 1)
		end
	end)

	-- Same reasoning as PlaytimeService: DataService ends the session on PlayerRemoving before a
	-- listener here could run, so the last flush hangs off the save itself.
	DataService.ProfileLoaded:Connect(function(player: Player, profile)
		profile.OnSave:Connect(function()
			ItemStatsService.flush(player)
		end)
		profile.OnSessionEnd:Connect(function()
			pending[player] = nil
			pendingMax[player] = nil
			driving[player] = nil
		end)
	end)

	task.spawn(function()
		while true do
			task.wait(FLUSH_INTERVAL)
			for _, player in Players:GetPlayers() do
				ItemStatsService.flush(player)
			end
		end
	end)
end

return ItemStatsService
