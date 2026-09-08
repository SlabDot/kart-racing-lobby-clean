--!strict
--@title: RiftStormController
--[[@description:
	The look of a rift well. RiftStormService owns where one is and the two instants that bound it --
	when it opened, when it closes -- and everything here is built from those: the mouth on the road,
	the funnel over it, and the pull of light down the middle.

	The MOUTH IS THE CLOCK. It widens over `OpenSeconds` while it has no grip on anything, holds while
	it does, and closes at the end. A driver reads a well the way they read a bomb's ring: how open it
	is says how long they have.

	Everything is posed off the synced clock, so a client that arrives mid-storm draws the wells in the
	state the server has them. Nothing here decides who is pulled; the server does that per tick.
]]

local RunService = game:GetService("RunService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Config = Import("Config/RiftConfig")
local Network = Import("Scripts/Network")
local MatchScene = Import("Scripts/MatchScene")
local Notice = Import("Notice")
local PerfMode = Import("PerfMode")

local RiftStormController = {}

local RING_HEIGHT = 0.4
local SPIN = Config.SpinRad

type Well = {
	id: number,
	pos: Vector3,
	opens: number,
	closes: number,
	ring: BasePart,
	cone: BasePart,
	light: PointLight?,
}

local live = false
local wells: { [number]: Well } = {}
local wellCount = 0
local conn: RBXScriptConnection? = nil

local function vfxParent(): Instance
	return MatchScene.localVfxParent()
end

local function build(pos: Vector3): (BasePart, BasePart)
	local ring = Instance.new("Part")
	ring.Shape = Enum.PartType.Cylinder
	ring.Color = Config.Color
	ring.Material = Enum.Material.Neon
	ring.Transparency = 0.3
	ring.Anchored, ring.CanCollide, ring.CanQuery, ring.CanTouch = true, false, false, false
	ring.Size = Vector3.new(RING_HEIGHT, 1, 1)
	ring.CFrame = CFrame.new(pos + Vector3.yAxis * Config.RingLift) * CFrame.Angles(0, 0, math.rad(90))
	ring.Parent = vfxParent()

	-- The funnel: a well flat on the road is invisible from a kart's eyeline, and this event is only
	-- fair if it can be seen from far enough away to change line.
	local cone = Instance.new("Part")
	cone.Shape = Enum.PartType.Cylinder
	cone.Color = Config.CoreColor
	cone.Material = Enum.Material.Neon
	cone.Transparency = 0.75
	cone.Anchored, cone.CanCollide, cone.CanQuery, cone.CanTouch = true, false, false, false
	cone.Size = Vector3.new(Config.ConeHeight, 1, 1)
	cone.Parent = vfxParent()
	return ring, cone
end

local function release(well: Well)
	wells[well.id] = nil
	wellCount -= 1
	well.ring:Destroy()
	well.cone:Destroy()
end

local function addWell(row: any)
	if typeof(row) ~= "table" or typeof(row.p) ~= "Vector3" then
		return
	end
	local id = row.i
	if typeof(id) ~= "number" or wells[id] or typeof(row.o) ~= "number" or typeof(row.c) ~= "number" then
		return
	end
	local ring, cone = build(row.p)
	wells[id] = { id = id, pos = row.p, opens = row.o, closes = row.c, ring = ring, cone = cone, light = nil }
	wellCount += 1
end

-- 0 while it is still tearing open, 1 while it is live, back to 0 as it closes: one number that drives
-- the mouth, the funnel and the light, so all three always agree about what the well is doing.
local function strength(well: Well, now: number): number
	local open = now - well.opens
	if open < Config.OpenSeconds then
		return math.clamp(open / Config.OpenSeconds, 0, 1)
	end
	local left = well.closes - now
	if left < Config.CloseSeconds then
		return math.clamp(left / Config.CloseSeconds, 0, 1)
	end
	return 1
end

local function step()
	local now = workspace:GetServerTimeNow()
	local cam = workspace.CurrentCamera
	local eye = if cam then cam.CFrame.Position else Vector3.zero
	local lights = 0

	for _, well in wells do
		if now >= well.closes then
			release(well)
			continue
		end
		local away = (well.pos - eye).Magnitude
		local shown = away <= Config.DrawRange
		well.ring.LocalTransparencyModifier = if shown then 0 else 1
		well.cone.LocalTransparencyModifier = if shown then 0 else 1
		if not shown then
			continue
		end
		local a = strength(well, now)
		local width = Config.Radius * 2 * a
		well.ring.Size = Vector3.new(RING_HEIGHT, width, width)
		well.ring.Transparency = 0.3 + 0.5 * (1 - a)
		well.ring.CFrame = CFrame.new(well.pos + Vector3.yAxis * Config.RingLift)
			* CFrame.Angles(0, now * SPIN, 0)
			* CFrame.Angles(0, 0, math.rad(90))

		local mouth = width * 0.55
		well.cone.Size = Vector3.new(Config.ConeHeight * a, mouth, mouth)
		well.cone.Transparency = 0.75 + 0.2 * (1 - a)
		well.cone.CFrame = CFrame.new(well.pos + Vector3.yAxis * (Config.ConeHeight * a * 0.5))
			* CFrame.Angles(0, now * SPIN * 0.5, 0)
			* CFrame.Angles(0, 0, math.rad(90))

		-- Roblox draws few PointLights at once, so the nearest wells get them and the rest do without.
		local wantLight = not PerfMode.on() and lights < Config.MaxLights
		if wantLight then
			lights += 1
			if not well.light then
				local light = Instance.new("PointLight")
				light.Color = Config.Color
				light.Range = Config.LightRange
				light.Parent = well.ring
				well.light = light
			end
			(well.light :: PointLight).Brightness = 3 * a
		elseif well.light then
			well.light:Destroy()
			well.light = nil
		end
	end

	if conn and not live and wellCount == 0 then
		conn:Disconnect()
		conn = nil
	end
end

local function wake()
	if not conn then
		conn = RunService.RenderStepped:Connect(step)
	end
end

local function stop()
	live = false
	for _, well in wells do
		release(well)
	end
	wellCount = 0
	if conn then
		conn:Disconnect()
		conn = nil
	end
end

local function start()
	if live then
		return
	end
	live = true
	Notice.banner(Config.Title, Config.Blurb, Config.BannerSeconds)
	wake()
end

function RiftStormController:Init() end

function RiftStormController:Start()
	Network.onClient(Config.Remote, function(payload: any)
		if typeof(payload) ~= "table" then
			return
		end
		if payload.live == false then
			stop()
			return
		end
		if payload.live == true then
			stop() -- a snapshot replaces whatever we were drawing; the storm may be another match's
			start()
			for _, row in payload.wells or {} do
				addWell(row)
			end
			return
		end
		if payload.well and live then
			addWell(payload.well)
			wake()
		end
	end)
	Network:FireServer(Config.Remote) -- hello: whatever the match we are watching is already under
end

return RiftStormController
