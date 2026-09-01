--!strict
--@title: AfkService
--[[@description:
	Keeps idle players connected past Roblox's 20-minute idle disconnect by teleporting them back
	into the place before it fires. Nothing else can: the timer lives in the client CoreScript and
	only real input resets it, but a teleport rebuilds the client session, so the count starts over.
	Players in a match are left alone -- the round system owns them.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local MatchLayer = require(Shared.MatchLayer)
local MatchmakingConfig = require(ReplicatedStorage.Config.MatchmakingConfig)
local Import = require(script:FindFirstAncestor("Services").Import)
local TeleportGuard = require(script:FindFirstAncestor("Services").Core.TeleportGuard)
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)

local AfkService = {}

-- Idled reports seconds idle and re-fires every ~30s, so recycling at 15 minutes leaves five clear
-- minutes of slack for the retries before Roblox's own 20-minute disconnect lands.
local RECYCLE_AT = 15 * 60

local RETRIES = 3
local RETRY_GAP = 5

local recycling: { [Player]: boolean } = {}

-- Player -> os.clock() when this idle stretch began, and when Idled last fired for them. Roblox
-- gives no "active again" event, so the gap between fires IS the signal: while idle they arrive
-- every ~30s, and a longer silence means the player came back and the stretch restarts.
local idleStart: { [Player]: number } = {}
local lastFire: { [Player]: number } = {}

local FIRE_GAP = 90

-- A player the round system is holding: yanking them mid-race would end their match for them, and a
-- match server sends its own stragglers home (MatchHost).
local function heldByMatch(player: Player): boolean
	return MatchLayer.isMatch(player:GetAttribute(MatchLayer.KART_ATTR) :: string?)
		or MatchLayer.isMatch(MatchLayer.viewLayer(player))
end

local function recycle(player: Player)
	recycling[player] = true
	task.spawn(function()
		for attempt = 1, RETRIES do
			if player.Parent ~= Players then
				return
			end
			Import("Analytics").markTeleport(player) -- a recycle is not a quit
			local ok, err = TeleportGuard.send(MatchmakingConfig.HomePlaceId(), { player }, nil, "AfkService.recycle (idle player)")
			if ok then
				return
			end
			warn(string.format("[AfkService] recycle attempt %d/%d failed for %s: %s",
				attempt, RETRIES, player.Name, tostring(err)))
			if TeleportGuard.blocked() then
				break
			end
			task.wait(RETRY_GAP)
		end
		Import("Analytics").clearTeleport(player)
		recycling[player] = nil -- they stayed put; the next Idled tick tries again
	end)
end

-- `seconds` is the client's own idle count; the tracked stretch is a second opinion in case that
-- parameter ever stops meaning what it means, since either one reaching the mark is enough.
local function onIdled(player: Player, seconds: number)
	local now = os.clock()
	if not idleStart[player] or now - (lastFire[player] or 0) > FIRE_GAP then
		idleStart[player] = now
	end
	lastFire[player] = now

	local idle = math.max(if typeof(seconds) == "number" then seconds else 0, now - idleStart[player])
	if recycling[player] or idle < RECYCLE_AT or heldByMatch(player) then
		return
	end
	recycle(player)
end

function AfkService:Init() end

function AfkService:Start()
	-- Studio has no teleports, and match servers hand their own players back to the lobby. Asked of the
	-- SERVER, not the place: with MatchPlaceId set to this place's own id (the recommended setting)
	-- IsMatchPlace is true in the hub as well, which would take AFK recycling off the only server that
	-- has anyone standing around long enough to need it.
	if MatchmakingConfig.IsStudioSession() or MatchmakingConfig.IsMatchServer() then
		return
	end

	local function bind(player: Player)
		PlayerConns.track(player, player.Idled:Connect(function(seconds: number)
			onIdled(player, seconds)
		end))
	end
	for _, player in Players:GetPlayers() do
		bind(player)
	end
	Players.PlayerAdded:Connect(bind)
	Players.PlayerRemoving:Connect(function(player)
		recycling[player] = nil
		idleStart[player] = nil
		lastFire[player] = nil
	end)
end

return AfkService
