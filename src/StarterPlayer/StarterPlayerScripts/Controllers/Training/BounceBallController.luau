--@title: BounceBallController
--[[@description:
	Client kick for the training knock-props: the bouncy BallsToBounce (BounceBallService) and
	the Box/Barrel/Cone props (InteractiblePropService). The kart sim runs locally and the server
	hands a nearby prop's network ownership to this player (stamping `KnockOwner` + a kind tag).
	Each frame, for props this player owns that the local kart is touching, we set the prop's
	velocity outward — applied on the owning client, so it's instant and replicates up.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")

local MatchScene = require(game:GetService("ReplicatedStorage"):WaitForChild("Scripts"):WaitForChild("MatchScene"))

local BounceBallController = {}

local player = Players.LocalPlayer

local OWNER_ATTR = "KnockOwner"
local KART_OWNER_ATTR = "OwnerUserId"

type Profile = {
	tag: string,
	contactMargin: number, -- studs of slop on top of (prop radius + kart reach)
	transfer: number, -- prop leaves at this multiple of kart speed
	base: number, -- min outward speed so even a slow nudge moves it
	maxSpeed: number,
	up: number, -- fraction of the kick added upward (hop)
	maxUp: number,
	hitBoost: number, -- min boost before we add tumble spin
	maxSpin: number, -- rad/s cap on the tumble
}

local PROFILES: { Profile } = {
	{ tag = "KnockBall", contactMargin = 4, transfer = 1.25, base = 38, maxSpeed = 200, up = 0.12, maxUp = 55, hitBoost = 25, maxSpin = 30 },
	{ tag = "KnockBox", contactMargin = 3, transfer = 1.1, base = 30, maxSpeed = 170, up = 0.05, maxUp = 28, hitBoost = 15, maxSpin = 14 },
	{ tag = "KnockBarrel", contactMargin = 3, transfer = 1.2, base = 32, maxSpeed = 185, up = 0.05, maxUp = 26, hitBoost = 16, maxSpin = 26 },
	{ tag = "KnockCone", contactMargin = 3, transfer = 1.1, base = 28, maxSpeed = 150, up = 0.03, maxUp = 20, hitBoost = 14, maxSpin = 16 },
}

local lastKartPos: Vector3? = nil

local function localKart(): Model?
	return MatchScene.findByOwner(player.UserId)
end

local function kick(prop: BasePart, p: Profile, kartPos: Vector3, kartReach: number, kartVel: Vector3, kartLook: Vector3)
	local propPos = prop.Position
	local radius = math.max(prop.Size.X, prop.Size.Y, prop.Size.Z) / 2
	local away = Vector3.new(propPos.X - kartPos.X, 0, propPos.Z - kartPos.Z)
	if away.Magnitude > radius + kartReach + p.contactMargin then
		return
	end
	-- Vertical band: don't re-kick a prop flying overhead (avoids mid-air jitter).
	if math.abs(propPos.Y - kartPos.Y) > radius + kartReach then
		return
	end

	local horiz = Vector3.new(kartVel.X, 0, kartVel.Z)
	local speed = horiz.Magnitude
	local dir: Vector3
	if away.Magnitude > 0.1 then
		dir = away.Unit
	elseif speed > 0.1 then
		dir = horiz.Unit
	else
		dir = Vector3.new(kartLook.X, 0, kartLook.Z)
		if dir.Magnitude < 0.1 then
			return
		end
		dir = dir.Unit
	end

	local desired = math.clamp(speed * p.transfer + p.base, 0, p.maxSpeed)
	local current = prop.AssemblyLinearVelocity
	local outward = current:Dot(dir)
	if desired <= outward then
		return
	end
	local boost = desired - outward
	local newVel = current + dir * boost
	local upY = math.clamp(newVel.Y + desired * p.up, -p.maxUp, p.maxUp)
	prop.AssemblyLinearVelocity = Vector3.new(newVel.X, upY, newVel.Z)
	-- Tumble/roll only on a real whack — overwriting spin every frame fought the physics.
	if boost > p.hitBoost then
		local spin = math.min(desired / math.max(radius, 1), p.maxSpin)
		prop.AssemblyAngularVelocity = Vector3.yAxis:Cross(dir) * spin
	end
end

function BounceBallController:Init() end

function BounceBallController:Start()
	RunService.Heartbeat:Connect(function(dt)
		local kart = localKart()
		if not kart then
			lastKartPos = nil
			return
		end
		local pivot = kart:GetPivot()
		local pos = pivot.Position
		local vel = if lastKartPos and dt > 0 then (pos - lastKartPos) / dt else Vector3.zero
		lastKartPos = pos
		local look = pivot.LookVector

		local extents = kart:GetExtentsSize()
		local kartReach = math.max(extents.X, extents.Z) / 2

		for _, profile in PROFILES do
			for _, prop in CollectionService:GetTagged(profile.tag) do
				if prop:IsA("BasePart") and prop:GetAttribute(OWNER_ATTR) == player.UserId then
					kick(prop, profile, pos, kartReach, vel, look)
				end
			end
		end
	end)
end

return BounceBallController
