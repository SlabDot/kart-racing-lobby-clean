--!nonstrict
-- Lobby/Match/Matchmaking: pad-based queue trigger. Players standing on a pad
-- are routed into a Queue, which handles the countdown and launch. This file
-- is a thin adapter between a `Zone` (physical pad) and the Queue module so we
-- don't duplicate countdown / launch logic.
--
-- Matchmaking.attach(pad, {
--   placeId        = 12345,
--   minPlayers     = 1,
--   maxPlayers     = 8,
--   countdownSecs  = 5,
--   fastFillSecs   = 2,
--   teleportData   = function(batch) return { ... } end,
--   onLaunch       = function(batch) ... end,        -- optional override
-- })
-- Returns { queueName, Destroy = function() ... end }.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService        = game:GetService("RunService")

local Packages = ReplicatedStorage:WaitForChild("Packages")
local Lobby    = Packages.Lobby
local Zone     = require(Packages.Mech.Zone)
local Queue    = require(Lobby.Match.Queue)

assert(RunService:IsServer(), "Lobby.Match.Matchmaking is server-only")

local Matchmaking = {}

local _padCounter = 0

function Matchmaking.attach(pad: BasePart, cfg)
	assert(cfg.placeId or cfg.onLaunch, "Matchmaking.attach: placeId or onLaunch required")
	_padCounter += 1
	local queueName = "Pad_" .. pad.Name .. "_" .. _padCounter

	Queue.create(queueName, {
		placeId       = cfg.placeId,
		minPlayers    = cfg.minPlayers or 1,
		maxPlayers    = cfg.maxPlayers or 8,
		countdownSecs = cfg.countdownSecs or 5,
		fastFillSecs  = cfg.fastFillSecs or 2,
		teleportData  = cfg.teleportData,
		onLaunch      = cfg.onLaunch,
	})

	local zone = Zone.new({ pad }, { pollHz = 4 })
	local inside = {}  -- [player] = true; tracked locally so we can de-dupe enters

	local enteredConn = zone.entered:Connect(function(player)
		if inside[player] then return end
		inside[player] = true
		Queue.join(queueName, player)
	end)
	local exitedConn = zone.exited:Connect(function(player)
		if not inside[player] then return end
		inside[player] = nil
		Queue.leave(queueName, player)
	end)

	return {
		queueName = queueName,
		zone      = zone,
		Destroy   = function()
			enteredConn:Disconnect()
			exitedConn:Disconnect()
			zone:Destroy()
			Queue.destroy(queueName)
		end,
	}
end

return Matchmaking
