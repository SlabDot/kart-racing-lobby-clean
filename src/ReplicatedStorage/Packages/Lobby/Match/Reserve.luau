--!nonstrict
-- Lobby/Match/Reserve: TeleportService wrapper for launching a private match.
-- Bundles ReserveServer + TeleportAsync + retry + TeleportData passthrough so
-- callers don't repeat the same boilerplate in every queue/party/pad flow.
--
-- Server-only. Returns a Promise so callers can chain UI updates / retries.
--
-- Reserve.send({
--   placeId      = 12345,
--   players      = { ... },          -- list of Player instances
--   teleportData = { mode = "ranked", seed = 42 },   -- optional
--   retries      = 3,                                -- optional, default 2
--   accessCode   = "abc...",         -- optional: pre-existing code (private match)
-- }):andThen(function() ... end)
--  :catch(function(err) ... end)
--
-- Reserve.mint(placeId)  -> (accessCode, privateServerId)   -- mint a fresh code
-- Reserve.toPrivate(placeId, code, players)                 -- TeleportToPrivateServer
-- Reserve.start()                                           -- wires TeleportInitFailed
--
-- ⚠ Access codes are one-shot per match. Never share or cache a code across
-- unrelated batches — two batches that re-use the same code land in the same
-- private server instance, which is almost never what you want. Use
-- PrivateMatch.luau if you want a long-lived shareable code for friends.

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService        = game:GetService("RunService")
local TeleportService   = game:GetService("TeleportService")

local Packages = ReplicatedStorage:WaitForChild("Packages")
local Promise  = require(Packages.Promise)
local Signal   = require(Packages.Signal)

assert(RunService:IsServer(), "Lobby.Match.Reserve is server-only")

local Reserve = {}
Reserve.Failed = Signal.new()  -- (err, players)

local DEFAULT_RETRIES = 2
local RETRY_DELAY     = 1.5

local _started      = false
local _failedConn: RBXScriptConnection? = nil

function Reserve.mint(placeId: number)
	local ok, code, privateServerId = pcall(function()
		return TeleportService:ReserveServer(placeId)
	end)
	if not ok or not code then
		error("Reserve.mint: ReserveServer failed for " .. tostring(placeId) .. ": " .. tostring(code), 0)
	end
	return code, privateServerId
end

local function aliveOnly(list: { Player }): { Player }
	local out = {}
	for _, p in ipairs(list) do
		if p.Parent == Players then table.insert(out, p) end
	end
	return out
end

function Reserve.toPrivate(placeId: number, code: string, players: { Player })
	local alive = aliveOnly(players)
	if #alive == 0 then return false, "no players still in server" end
	local ok, err = pcall(function()
		TeleportService:TeleportToPrivateServer(placeId, code, alive)
	end)
	if not ok then
		Reserve.Failed:Fire(err, alive)
		return false, err
	end
	return true
end

function Reserve.send(opts)
	assert(opts and opts.placeId, "Reserve.send: placeId required")
	assert(opts.players and #opts.players > 0, "Reserve.send: players required")
	local retries = opts.retries or DEFAULT_RETRIES

	return Promise.new(function(resolve, reject)
		local players = aliveOnly(opts.players)
		if #players == 0 then reject("no players still in server"); return end

		local lastErr
		for attempt = 1, retries + 1 do
			local ok, err = pcall(function()
				-- Mint a fresh code per attempt. Reusing a code across attempts
				-- is safe (same private server), but minting per attempt also
				-- recovers from a stale/expired code without extra logic.
				local code = opts.accessCode or Reserve.mint(opts.placeId)
				local tpOpts = Instance.new("TeleportOptions")
				tpOpts.ReservedServerAccessCode = code
				if opts.teleportData then
					tpOpts:SetTeleportData(opts.teleportData)
				end
				TeleportService:TeleportAsync(opts.placeId, players, tpOpts)
			end)
			if ok then resolve(true); return end
			lastErr = err
			if attempt <= retries then task.wait(RETRY_DELAY) end
		end
		Reserve.Failed:Fire(lastErr, players)
		reject(lastErr or "teleport failed")
	end)
end

function Reserve.start()
	if _started then return end
	_started = true
	-- TeleportInitFailed fires for every teleport in the game, not just ours;
	-- callers who care can filter by the player argument. Wired here so it
	-- isn't a require-time side effect.
	_failedConn = TeleportService.TeleportInitFailed:Connect(function(player, result, errMsg)
		Reserve.Failed:Fire(errMsg or tostring(result), { player })
	end)
end

function Reserve.stop()
	if _failedConn then _failedConn:Disconnect(); _failedConn = nil end
	_started = false
end

return Reserve
