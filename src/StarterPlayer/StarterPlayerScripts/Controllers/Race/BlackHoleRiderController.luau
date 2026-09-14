--!strict
--@title: BlackHoleRiderController
--[[@description:
	A black hole swallows the rider separately from the kart: once a kart is inside the rim its rider
	ragdolls out and is dragged into the throat on its own path, then pulled back into the seat when the
	field ends. Reads the Vortex stamps Effects writes; local and cosmetic.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local Effects = require(ReplicatedStorage.Scripts.Abilities.Util.Effects)
local Config = require(ReplicatedStorage.Config.KartHealthConfig)
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Conns = Import("Conns")
local BotRiderController = Import("BotRiderController")
local RiderRagdoll = require(script.Parent._RiderRagdoll)

local BlackHoleRiderController = {}

local CHECK_INTERVAL = 0.1
local EJECT_UP = 30
local EJECT_SPIN = 6
local PULL_SPEED = 55
local ORBIT_SPEED = 30
local THROAT_LIFT = 6
local THROAT_STUDS = 4

type Session = {
	kart: Model,
	holePos: Vector3,
	untilAt: number,
	nextCheck: number,
	body: Model?,
	focus: BasePart?,
	parts: { BasePart },
}

local localPlayer = Players.LocalPlayer
local sessions: { [Model]: Session } = {}
local stepConn: RBXScriptConnection? = nil

local function finish(s: Session, returnRider: boolean)
	sessions[s.kart] = nil
	local body = s.body
	if body then
		local seated = BotRiderController.rigFor(s.kart)
		if returnRider and seated and body.Parent then
			RiderRagdoll.pullBack(body, seated, Config.DropInSeconds, function()
				body:Destroy()
				RiderRagdoll.paint(seated, false)
			end)
		else
			body:Destroy()
			if returnRider and seated then
				RiderRagdoll.paint(seated, false)
			end
		end
	end
	if next(sessions) == nil and stepConn then
		stepConn:Disconnect()
		stepConn = nil
	end
end

local function eject(s: Session)
	local rig = BotRiderController.rigFor(s.kart)
	if not rig or not RiderRagdoll.jointed(rig) then
		s.nextCheck = math.huge
		return
	end
	local body, parts = RiderRagdoll.spawn(rig, Vector3.new(0, EJECT_UP, 0), EJECT_SPIN)
	local focus = RiderRagdoll.focus(body)
	if not focus then
		body:Destroy()
		s.nextCheck = math.huge
		return
	end
	RiderRagdoll.paint(rig, true)
	s.body, s.focus, s.parts = body, focus, parts
end

local function step(dt: number)
	local now = workspace:GetServerTimeNow()
	local clock = os.clock()
	for kart, s in sessions do
		if not kart.Parent or now > s.untilAt then
			finish(s, true)
			continue
		end
		local focus = s.focus
		if s.body and focus then
			local toThroat = s.holePos + Vector3.new(0, THROAT_LIFT, 0) - focus.Position
			local d = toThroat.Magnitude
			local inward = if d > 1e-3 then toThroat / d else Vector3.zero
			local tangent = Vector3.new(-inward.Z, 0, inward.X)
			local speed = if d > THROAT_STUDS then PULL_SPEED else d / math.max(dt, 1e-3)
			local vel = inward * math.min(speed, d / math.max(dt, 1e-3)) + tangent * ORBIT_SPEED
			for _, p in s.parts do
				p.AssemblyLinearVelocity = vel
			end
		elseif clock >= s.nextCheck then
			s.nextCheck = clock + CHECK_INTERVAL
			local chassis = MatchScene.bodyOf(kart)
			if chassis then
				local offset = chassis.Position - s.holePos
				if offset.X * offset.X + offset.Z * offset.Z <= Effects.VORTEX_RADIUS * Effects.VORTEX_RADIUS then
					eject(s)
				end
			end
		end
	end
end

local function onVortex(kart: Model)
	local untilAt = kart:GetAttribute("Effect_Vortex_Until")
	local holePos = kart:GetAttribute("Effect_Vortex_Pos")
	local existing = sessions[kart]
	if typeof(untilAt) ~= "number" or typeof(holePos) ~= "Vector3" or untilAt <= workspace:GetServerTimeNow() then
		if existing then
			finish(existing, true)
		end
		return
	end
	if existing then
		existing.untilAt = untilAt
		existing.holePos = holePos
		return
	end
	if not MatchLayer.perceives(MatchLayer.kartLayer(kart), MatchLayer.perceivedLayer(localPlayer)) then
		return
	end
	sessions[kart] = { kart = kart, holePos = holePos, untilAt = untilAt, nextCheck = 0, parts = {} }
	if not stepConn then
		stepConn = RunService.Heartbeat:Connect(step)
	end
end

local function watch(kart: Model)
	Conns.instance(kart, kart:GetAttributeChangedSignal("Effect_Vortex_Until"):Connect(function()
		onVortex(kart)
	end))
	-- The wreck throws its own rider out; ours goes, and the wreck puts the seated one back.
	Conns.instance(kart, kart:GetAttributeChangedSignal(Config.WreckedAttr):Connect(function()
		local s = sessions[kart]
		if s then
			finish(s, false)
		end
	end))
end

function BlackHoleRiderController:Init() end

function BlackHoleRiderController:Start()
	MatchScene.observeKarts(watch, function() end)
end

return BlackHoleRiderController
