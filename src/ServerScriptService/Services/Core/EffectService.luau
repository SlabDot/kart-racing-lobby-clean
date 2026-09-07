--!strict
--@title: EffectService
--[[@description:
	What a player is UNDER right now -- an admin event running server-wide, a boost that is theirs
	alone -- published to the Effects strip (Config/EffectConfig, client EffectsController).

	    EffectService.grantServer("disco", 300)              -- everyone, five minutes
	    EffectService.grant(player, "friendBoost", nil, 1.2) -- theirs, no clock, x1.2
	    EffectService.clearServer("disco")

	One channel, two scopes: a server effect is on everybody's strip, a player effect only on theirs.
	The client is sent WHEN each ends, never a countdown -- a per-second remote for a clock the client
	can run itself is the kind of traffic this game measures.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local DiscoPartyConfig = require(ReplicatedStorage.Config.DiscoPartyConfig)
local EffectConfig = require(ReplicatedStorage.Config.EffectConfig)
local Log = require(ReplicatedStorage.Scripts.Log)
local Network = require(ReplicatedStorage.Scripts.Network)

local EffectService = {}

type Live = { endsAt: number?, amount: number? }

local server: { [string]: Live } = {}
local mine: { [Player]: { [string]: Live } } = {}

local function expired(live: Live, now: number): boolean
	return live.endsAt ~= nil and (live.endsAt :: number) <= now
end

-- Everything running for one player, server-wide first. Drops what has run out on the way past, so
-- an effect nobody re-publishes still leaves the strip.
local function payloadFor(player: Player): { any }
	local now = os.time()
	local out: { any } = {}
	local function add(book: { [string]: Live }, id: string, live: Live)
		if expired(live, now) then
			book[id] = nil
			return
		end
		table.insert(out, { id = id, endsAt = live.endsAt, amount = live.amount })
	end
	for id, live in server do
		add(server, id, live)
	end
	for id, live in mine[player] or {} do
		add(mine[player], id, live)
	end
	return out
end

local function push(player: Player)
	if player.Parent == Players then
		Network:FireClient(EffectConfig.Remote, player, payloadFor(player))
	end
end

local function pushAll()
	for _, player in Players:GetPlayers() do
		push(player)
	end
end

-- An end time from a duration, capped. `seconds` nil means "until something clears it", which is
-- still capped: a chip that outlives the thing that turned it on is worse than one that expires.
local function endsAt(seconds: number?): number
	local span = math.clamp(tonumber(seconds) or EffectConfig.MaxSeconds, 1, EffectConfig.MaxSeconds)
	return os.time() + math.floor(span)
end

-- Re-published rather than trusted to expire on the client: the strip drops a chip on its own clock,
-- but anything the SERVER pays out for that effect reads this table, and the two must agree.
local function sweep()
	local now = os.time()
	local changed = false
	for id, live in server do
		if expired(live, now) then
			server[id] = nil
			changed = true
		end
	end
	for player, book in mine do
		for id, live in book do
			if expired(live, now) then
				book[id] = nil
				changed = true
			end
		end
	end
	if changed then
		pushAll()
	end
end

function EffectService.grantServer(id: string, seconds: number?, amount: number?)
	if not EffectConfig.get(id) then
		warn(`[Effects] {id} is not in EffectConfig.Kinds; nothing was granted`)
		return
	end
	server[id] = { endsAt = endsAt(seconds), amount = amount }
	Log.printf("[Effects] server %s for %ds (x%s)", id, (server[id].endsAt :: number) - os.time(),
		tostring(amount))
	pushAll()
end

function EffectService.grant(player: Player, id: string, seconds: number?, amount: number?)
	if not EffectConfig.get(id) then
		warn(`[Effects] {id} is not in EffectConfig.Kinds; nothing was granted`)
		return
	end
	local book = mine[player]
	if not book then
		book = {}
		mine[player] = book
	end
	book[id] = { endsAt = endsAt(seconds), amount = amount }
	Log.printf("[Effects] %s: %s (x%s)", player.Name, id, tostring(amount))
	push(player)
end

function EffectService.clearServer(id: string)
	if server[id] then
		server[id] = nil
		pushAll()
	end
end

function EffectService.clear(player: Player, id: string)
	local book = mine[player]
	if book and book[id] then
		book[id] = nil
		push(player)
	end
end

-- What a payout path asks. Returns the multiplier this effect is worth to `player` right now, 1 when
-- it is not running -- so a caller multiplies by it unconditionally rather than branching.
function EffectService.multiplier(player: Player, id: string): number
	local now = os.time()
	local live = (mine[player] or {})[id] or server[id]
	if not live or expired(live, now) then
		return 1
	end
	return tonumber(live.amount) or 1
end

function EffectService.active(player: Player, id: string): boolean
	local live = (mine[player] or {})[id] or server[id]
	return live ~= nil and not expired(live, os.time())
end

-- The disco already publishes its own deadline on Workspace and owns the party outright, so the chip
-- MIRRORS that rather than being granted alongside it: two writers for one event is how a strip ends
-- up advertising a party that stopped.
local function watchDisco()
	local function sync()
		local ends = workspace:GetAttribute(DiscoPartyConfig.EndsAttr)
		if type(ends) == "number" and ends > os.time() then
			server.disco = { endsAt = ends }
		else
			server.disco = nil
		end
		pushAll()
	end
	workspace:GetAttributeChangedSignal(DiscoPartyConfig.EndsAttr):Connect(sync)
	sync()
end

function EffectService:Init()
	Network.getRemoteEvent(EffectConfig.Remote)
end

function EffectService:Start()
	watchDisco()
	Players.PlayerAdded:Connect(push)
	Players.PlayerRemoving:Connect(function(player)
		mine[player] = nil
	end)
	for _, player in Players:GetPlayers() do
		push(player)
	end
	-- Coarse on purpose: the chip's own countdown is the thing a player watches, and this only has to
	-- keep the server's table honest for the paths that read it.
	task.spawn(function()
		while true do
			task.wait(5)
			sweep()
		end
	end)
end

return EffectService
