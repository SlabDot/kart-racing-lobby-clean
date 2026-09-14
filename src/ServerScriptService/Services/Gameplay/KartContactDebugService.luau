--!strict
--@title: KartContactDebugService
--[[@description:
	Streams the hitboxes KartHealthService judges hits on to admins running the client ContactDebug overlay.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")

local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local Network = require(ReplicatedStorage.Scripts.Network)
local AdminAuth = require(ServerScriptService.Services.Admin.AdminAuth)
local KartRegistry = require(ServerScriptService.Services.KartService.Registry)
local KartHealthService = require(ServerScriptService.Services.Gameplay.KartHealthService)

local KartContactDebugService = {}

local REMOTE = "KartContactDebug"
local SEND_SECONDS = 1 / 15

local subscribers: { [Player]: boolean } = {}
local heartbeat: RBXScriptConnection? = nil
local accum = 0

local function perceivedLayer(player: Player): string
	local own = MatchLayer.kartLayer(player)
	return if own ~= "" then own else MatchLayer.viewLayer(player)
end

local function send(dt: number)
	accum += dt
	if accum < SEND_SECONDS then
		return
	end
	accum = 0
	local now = workspace:GetServerTimeNow()
	local byLayer: { [string]: { any } } = {}
	KartHealthService.eachContactPose(function(model: Model, layer: string, pos: Vector3, inst: any)
		local state, stats = inst.state, inst.stats
		local scale = (if typeof(state.hitboxScale) == "number" then state.hitboxScale else 1) * (stats.KartHitboxScale or 1)
		local heading = state.velDirAngle or state.yaw or 0
		local speed = state.velocity or 0
		local poseAt = KartRegistry.lastPoseAt(inst)
		local rows = byLayer[layer] or {}
		byLayer[layer] = rows
		table.insert(rows, {
			model :: any,
			pos + Vector3.new(0, stats.KartCenter.Y, 0),
			state.yaw or 0,
			stats.KartHalfLength * scale,
			stats.KartHalfWidth * scale,
			stats.KartHalfHeight * scale,
			-math.cos(heading) * speed,
			math.sin(heading) * speed,
			if poseAt then now - poseAt else 0,
			inst.ownerUserId or 0,
			stats.KartCenter.Y,
		})
	end)
	local running = KartHealthService.running()
	for player in subscribers do
		local view = perceivedLayer(player)
		local rows = {}
		for layer, list in byLayer do
			if MatchLayer.perceives(layer, view) then
				table.move(list, 1, #list, #rows + 1, rows)
			end
		end
		-- Arrays with holes do not survive a remote, so a kart with no rewind slot sends false.
		local rewound: { any } = {}
		local delay = KartHealthService.viewDelayOf(player.UserId)
		for i, row in rows do
			local pos, yaw = nil, nil
			if delay and row[10] ~= player.UserId then
				pos, yaw = KartRegistry.poseAt(row[1], now - delay)
			end
			rewound[i] = if pos then { pos + Vector3.new(0, row[11], 0) :: any, yaw or 0 } else false
		end
		Network:FireClient(REMOTE, player, now, running, KartHealthService.CONTACT_SLOP, rows, rewound, delay or 0)
	end
end

local function setSubscribed(player: Player, on: boolean)
	if on then
		subscribers[player] = true
	else
		subscribers[player] = nil
	end
	if next(subscribers) and not heartbeat then
		accum = 0
		heartbeat = RunService.Heartbeat:Connect(send)
	elseif not next(subscribers) and heartbeat then
		heartbeat:Disconnect()
		heartbeat = nil
	end
end

function KartContactDebugService:Init()
	Network.getRemoteEvent(REMOTE)
end

function KartContactDebugService:Start()
	Network.OnServerEvent(REMOTE):Connect(function(player: Player, on: unknown)
		setSubscribed(player, on == true and AdminAuth.isAdmin(player))
	end)
	Players.PlayerRemoving:Connect(function(player)
		setSubscribed(player, false)
	end)
end

return KartContactDebugService
