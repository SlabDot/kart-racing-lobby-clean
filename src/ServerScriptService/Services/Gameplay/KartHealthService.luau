--!strict
--@title: KartHealthService
--[[@description:
	Server-owned kart HP. Hits are found here from KartRegistry state, never taken from a client: a
	driver resolves its own bumps, so a modded client could refuse every one. Switch + tuning live in
	KartHealthConfig.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")

local Config = require(ReplicatedStorage.Config.KartHealthConfig)
local TutorialConfig = require(ReplicatedStorage.Config.TutorialConfig)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local Karts = require(ReplicatedStorage.Scripts.Abilities.Util.Karts)
local Effects = require(ReplicatedStorage.Scripts.Abilities.Util.Effects)
local KartRegistry = require(ServerScriptService.Services.KartService.Registry)
-- By path: KartService is a folder, and Import indexes by module name.
local KartService = require(ServerScriptService.Services.KartService.Main)
local Import = require(script:FindFirstAncestor("Services").Import)
local MatchManager = Import("MatchManager")
local BotDriver = Import("BotDriver")

local KartHealthService = {}

local BROAD_STUDS = 40
local CONTACT_SLOP = 1.5
-- A human's pose is one network trip old; carry it forward, capped so a lagging client can't ram from nowhere.
local MAX_LEAD_SECONDS = 0.2
local MAX_POSE_AGE = 0.5
local LAYER_RECHECK_SECONDS = 5
local RESPAWN_FLOOR_SECONDS = 0.6

local tracked: { [Model]: true } = {}
local hp: { [Model]: number } = {}
local lastHitAt: { [Model]: number } = {}
local wrecked: { [Model]: true } = {}
local pairUntil: { [Model]: { [Model]: number } } = {}
local positions: { [Model]: Vector3 } = {}
local buckets: { [string]: { Model } } = {}
local layerAllowed: { [string]: boolean } = {}
local layerCheckedAt: { [string]: number } = {}
local heartbeat: RBXScriptConnection? = nil

local function raceLayer(layer: string, clock: number): boolean
	if not MatchLayer.isMatch(layer) then
		return false
	end
	local checked = layerCheckedAt[layer]
	if checked and clock - checked < LAYER_RECHECK_SECONDS then
		return layerAllowed[layer]
	end
	layerCheckedAt[layer] = clock
	local allowed = false
	if MatchManager:IsLive(layer) then
		for _, match in MatchManager:All() do
			if match.id == layer then
				allowed = match.modeId ~= TutorialConfig.ModeId
				break
			end
		end
	end
	layerAllowed[layer] = allowed
	return allowed
end

local function setHP(model: Model, value: number)
	hp[model] = value
	local shown = math.ceil(value)
	if model:GetAttribute(Config.HPAttr) ~= shown then
		model:SetAttribute(Config.HPAttr, shown)
	end
end

local function flatVelocity(state: any): (number, number)
	local a = state.velDirAngle or state.yaw or 0
	local v = state.velocity or 0
	return -math.cos(a) * v, math.sin(a) * v
end

local function extent(state: any, stats: any, nx: number, nz: number): number
	local yaw = state.yaw or 0
	local fx, fz = -math.cos(yaw), math.sin(yaw)
	local scale = if typeof(state.hitboxScale) == "number" then state.hitboxScale else 1
	local along = math.abs(nx * fx + nz * fz)
	local across = math.abs(nx * fz - nz * fx)
	return (along * stats.KartHalfLength + across * stats.KartHalfWidth) * scale
end

local function respawn(model: Model)
	local inst = KartRegistry.instByModel(model)
	local uid = inst and inst.ownerUserId
	if typeof(uid) ~= "number" then
		return
	end
	if uid < 0 then
		BotDriver.respawn(uid, Config.RespawnSpeed)
	else
		local player = Players:GetPlayerByUserId(uid)
		if player then
			KartService:RespawnAfterWreck(player, Config.RespawnSpeed)
		end
	end
end

local function wreck(model: Model, away: Vector3)
	wrecked[model] = true
	model:SetAttribute(Config.WreckedAttr, workspace:GetServerTimeNow())
	Effects.fling(model, away, Config.WreckFlingOut, Config.WreckFlingUp)
	Effects.tumble(model, Config.WreckTumbleRate, Config.RespawnDelay)
	-- Ends before the respawn, or its per-tick velocity halving eats the launch speed.
	Effects.stun(model, Config.RespawnDelay * 0.9)
	task.delay(Config.RespawnDelay, function()
		if not tracked[model] then
			return
		end
		if model:GetAttribute("Parked") ~= true then
			respawn(model)
		end
		setHP(model, Config.MaxHP)
		lastHitAt[model] = nil
		wrecked[model] = nil
		Effects.grantImmunity(model, Config.ImmunitySeconds)
		Effects.speedFloor(model, Config.RespawnSpeed, RESPAWN_FLOOR_SECONDS)
	end)
end

local function damage(model: Model, amount: number, away: Vector3, clock: number)
	if amount <= 0 or wrecked[model] then
		return
	end
	lastHitAt[model] = clock
	local left = (hp[model] or Config.MaxHP) - amount
	if left <= 0 then
		setHP(model, 0)
		wreck(model, away)
	else
		setHP(model, left)
	end
end

local function regen(model: Model, clock: number, dt: number)
	local cur = hp[model]
	if not cur or cur >= Config.MaxHP or wrecked[model] then
		return
	end
	local hit = lastHitAt[model]
	if hit and clock - hit < Config.RegenDelay then
		return
	end
	setHP(model, math.min(Config.MaxHP, cur + Config.RegenPerSecond * dt))
end

local function contactable(model: Model, inst: any, now: number): boolean
	if wrecked[model] or model:GetAttribute("Parked") == true or Karts.isImmune(model) then
		return false
	end
	local ghost = model:GetAttribute("Effect_NoCollide_Until")
	return not (typeof(ghost) == "number" and now <= ghost)
end

local function resolvePair(a: Model, b: Model, clock: number)
	local instA, instB = KartRegistry.instByModel(a), KartRegistry.instByModel(b)
	if not instA or not instB then
		return
	end
	local pa, pb = positions[a], positions[b]
	local dx, dz = pb.X - pa.X, pb.Z - pa.Z
	local distSq = dx * dx + dz * dz
	if distSq > BROAD_STUDS * BROAD_STUDS or distSq < 1e-6 then
		return
	end
	local sa, sb = instA.state, instB.state
	local statsA, statsB = instA.stats, instB.stats
	local dist = math.sqrt(distSq)
	local nx, nz = dx / dist, dz / dist
	if dist > extent(sa, statsA, nx, nz) + extent(sb, statsB, nx, nz) + CONTACT_SLOP then
		return
	end
	local vGap = math.abs((pb.Y + statsB.KartCenter.Y) - (pa.Y + statsA.KartCenter.Y))
	if vGap > statsA.KartHalfHeight + statsB.KartHalfHeight then
		return
	end
	local fromA = pairUntil[a]
	if fromA and (fromA[b] or 0) > clock then
		return
	end

	local avx, avz = flatVelocity(sa)
	local bvx, bvz = flatVelocity(sb)
	local pushA = avx * nx + avz * nz
	local pushB = -(bvx * nx + bvz * nz)
	local total = Config.damageFor(pushA + pushB)
	if total <= 0 then
		return
	end

	local untilAt = clock + Config.PairCooldown
	pairUntil[a] = pairUntil[a] or {}
	pairUntil[b] = pairUntil[b] or {}
	pairUntil[a][b] = untilAt
	pairUntil[b][a] = untilAt

	local aIsHitter = pushA >= pushB
	local hitterDamage = total * Config.HitterShare
	damage(a, if aIsHitter then hitterDamage else total, Vector3.new(-nx, 0, -nz), clock)
	damage(b, if aIsHitter then total else hitterDamage, Vector3.new(nx, 0, nz), clock)
end

local function step(dt: number)
	local now = workspace:GetServerTimeNow()
	local clock = os.clock()
	for _, bucket in buckets do
		table.clear(bucket)
	end
	for model in tracked do
		local layer = MatchLayer.kartLayer(model)
		if not raceLayer(layer, clock) then
			continue
		end
		local inst = KartRegistry.instByModel(model)
		if not inst or not inst.state or not inst.stats then
			continue
		end
		regen(model, clock, dt)
		if not contactable(model, inst, now) then
			continue
		end
		local pos = inst.state.position
		if (inst.ownerUserId or 0) >= 0 then
			local at = KartRegistry.lastPoseAt(inst)
			if not at or now - at > MAX_POSE_AGE then
				continue
			end
			local vx, vz = flatVelocity(inst.state)
			local lead = math.clamp(now - at, 0, MAX_LEAD_SECONDS)
			pos += Vector3.new(vx * lead, 0, vz * lead)
		end
		positions[model] = pos
		local bucket = buckets[layer]
		if not bucket then
			bucket = {}
			buckets[layer] = bucket
		end
		table.insert(bucket, model)
	end
	for layer, bucket in buckets do
		if #bucket == 0 then
			buckets[layer] = nil
			continue
		end
		for i = 1, #bucket - 1 do
			for j = i + 1, #bucket do
				resolvePair(bucket[i], bucket[j], clock)
			end
		end
	end
end

local function track(model: Model)
	tracked[model] = true
	setHP(model, Config.MaxHP)
end

local function untrack(model: Model)
	tracked[model] = nil
	hp[model] = nil
	lastHitAt[model] = nil
	wrecked[model] = nil
	positions[model] = nil
	pairUntil[model] = nil
	for _, others in pairUntil do
		others[model] = nil
	end
end

local function refresh()
	local on = Config.enabled()
	if on and not heartbeat then
		heartbeat = RunService.Heartbeat:Connect(step)
	elseif not on and heartbeat then
		heartbeat:Disconnect()
		heartbeat = nil
	end
end

function KartHealthService:Init() end

function KartHealthService:Start()
	MatchScene.observeKarts(track, untrack)
	workspace:GetAttributeChangedSignal(Config.Attr):Connect(refresh)
	refresh()
end

return KartHealthService
