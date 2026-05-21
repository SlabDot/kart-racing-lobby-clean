--!nonstrict
-- Lobby/Match/Reserve: TeleportService wrapper for launching a private match.
-- Bundles ReserveServer + TeleportAsync + retry + TeleportData passthrough so
-- callers don't repeat the same boilerplate in every queue/party/pad flow.
--
-- Server-only. Returns a Promise so the caller can chain UI updates / retries.
--
-- Reserve.send({
--   placeId      = 12345,
--   players      = { ... },          -- list of Player instances
--   teleportData = { mode = "ranked", seed = 42 },   -- optional
--   retries      = 3,                                -- optional, default 2
-- }):andThen(function(jobId) ... end)
--  :catch(function(err) ... end)
--
-- Reserve.code(placeId)  -> (accessCode, privateServerId)   -- cached per place
-- Reserve.invalidate(placeId)                                -- drop cached code

local Players         = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService      = game:GetService("RunService")
local TeleportService = game:GetService("TeleportService")

local Packages = ReplicatedStorage:WaitForChild("Packages")
local Lobby    = Packages.Lobby
local Promise  = require(Packages.Promise)
local Signal   = require(Packages.Signal)

local Reserve = {}
Reserve.Failed = Signal.new()  -- (err, batch)

local DEFAULT_RETRIES = 2
local RETRY_DELAY     = 1.5

assert(RunService:IsServer(), "Lobby.Match.Reserve is server-only")

local _codeCache = {}  -- [placeId] = { code, privateServerId }

local function reserveCode(placeId: number)
	local hit = _codeCache[placeId]
	if hit then return hit.code, hit.privateServerId end
	local ok, code, privateServerId = pcall(function()
		return TeleportService:ReserveServer(placeId)
	end)
	if not ok or not code then
		error("Reserve.code: ReserveServer failed for " .. tostring(placeId) .. ": " .. tostring(code), 0)
	end
	_codeCache[placeId] = { code = code, privateServerId = privateServerId }
	return code, privateServerId
end

function Reserve.code(placeId: number)
	return reserveCode(placeId)
end

function Reserve.invalidate(placeId: number)
	_codeCache[placeId] = nil
end

local function aliveOnly(list: { Player }): { Player }
	local out = {}
	for _, p in ipairs(list) do
		if p.Parent == Players then table.insert(out, p) end
	end
	return out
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
				local code = reserveCode(opts.placeId)
				local tpOpts = Instance.new("TeleportOptions")
				tpOpts.ReservedServerAccessCode = code
				if opts.teleportData then
					tpOpts:SetTeleportData(opts.teleportData)
				end
				return TeleportService:TeleportAsync(opts.placeId, players, tpOpts)
			end)
			if ok then resolve(true); return end
			lastErr = err
			-- A failed reservation may have been the cached code going stale.
			Reserve.invalidate(opts.placeId)
			if attempt <= retries then task.wait(RETRY_DELAY) end
		end
		Reserve.Failed:Fire(lastErr, players)
		reject(lastErr or "teleport failed")
	end)
end

-- Wire Roblox's per-player teleport-failed signal so callers can react.
TeleportService.TeleportInitFailed:Connect(function(player, result, errMsg)
	Reserve.Failed:Fire(errMsg or tostring(result), { player })
end)

return Reserve
