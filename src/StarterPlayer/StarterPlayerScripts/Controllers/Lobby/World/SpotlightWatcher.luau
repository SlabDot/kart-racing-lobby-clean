--@title: SpotlightWatcher
--[[@description:
	Swivels the lobby "Spotlight Watch" lamps to follow the local player while they are lobby-side
	and in range, easing back to their authored aim otherwise. Cosmetic and client-local: the parts
	are anchored props, so nothing is replicated and no other client sees this one's lamps move.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local PlayerState = Import("PlayerState")

local FOLDER_NAME = "Spotlight Monitor"
local HANDLE_NAME = "Handle"

local TRACK_RANGE = 90
local MAX_SWING = math.rad(55)
local MAX_PITCH_SIN = 0.85
local TURN_RATE = 5

local SpotlightWatcher = {}

type Lamp = {
	hinge: Vector3,
	rest: Vector3,
	dir: Vector3,
	offsets: { [BasePart]: CFrame },
}

local lamps: { Lamp } = {}
local stepConn: RBXScriptConnection? = nil

local function volume(part: BasePart): number
	return part.Size.X * part.Size.Y * part.Size.Z
end

-- The Handle is the bracket buried in the wall; it must never move. Everything else turns about the
-- point where the lamp barrel crosses the bracket's plane, which is the joint the real fixture hangs on.
local function build(model: Model): Lamp?
	local handle = model:FindFirstChild(HANDLE_NAME, true)
	if not (handle and handle:IsA("BasePart")) then
		warn("[SpotlightWatcher] " .. model:GetFullName() .. " has no " .. HANDLE_NAME .. " part; not animating it")
		return nil
	end

	local moving: { BasePart } = {}
	local barrel: BasePart? = nil
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") and d ~= handle then
			table.insert(moving, d)
			if not barrel or volume(d) > volume(barrel) then
				barrel = d
			end
		end
	end
	if not barrel or #moving < 2 then
		return nil
	end

	local head = Vector3.zero
	for _, part in moving do
		if part ~= barrel then
			head += part.Position
		end
	end
	local axis = barrel.CFrame.LookVector
	local toLens = head / (#moving - 1) - barrel.Position
	local aim = if toLens:Dot(axis) < 0 then -axis else axis

	local normal = handle.CFrame.LookVector
	local denom = aim:Dot(normal)
	local hinge = if math.abs(denom) > 1e-3
		then barrel.Position + aim * ((handle.Position - barrel.Position):Dot(normal) / denom)
		else barrel.Position - aim * barrel.Size.Z * 0.5

	local base = CFrame.lookAt(hinge, hinge + aim)
	local offsets = {}
	for _, part in moving do
		offsets[part] = base:ToObjectSpace(part.CFrame)
	end

	return { hinge = hinge, rest = aim, dir = aim, offsets = offsets }
end

-- Keeps the beam inside a cone around the authored aim, so a lamp can never swing back into the wall
-- it is bolted to, and never so steep that lookAt's world-up roll flips.
local function constrain(dir: Vector3, rest: Vector3): Vector3
	local angle = math.acos(math.clamp(dir:Dot(rest), -1, 1))
	if angle > MAX_SWING then
		local axis = rest:Cross(dir)
		dir = if axis.Magnitude < 1e-4
			then rest
			else CFrame.fromAxisAngle(axis.Unit, MAX_SWING):VectorToWorldSpace(rest)
	end
	if math.abs(dir.Y) > MAX_PITCH_SIN then
		local flat = Vector3.new(dir.X, 0, dir.Z)
		flat = if flat.Magnitude > 1e-4 then flat.Unit else Vector3.new(rest.X, 0, rest.Z).Unit
		dir = (flat * math.sqrt(1 - MAX_PITCH_SIN ^ 2) + Vector3.yAxis * math.sign(dir.Y) * MAX_PITCH_SIN).Unit
	end
	return dir
end

local function step(dt: number)
	local character = Players.LocalPlayer.Character
	local root = character and character:FindFirstChild("HumanoidRootPart") :: BasePart?
	local target = root and root.Position
	local alpha = 1 - math.exp(-TURN_RATE * dt)

	for _, lamp in lamps do
		local want = lamp.rest
		if target then
			local toPlayer = target - lamp.hinge
			if toPlayer.Magnitude < TRACK_RANGE and toPlayer.Magnitude > 1 then
				want = constrain(toPlayer.Unit, lamp.rest)
			end
		end

		local dir = lamp.dir:Lerp(want, alpha)
		if dir.Magnitude < 1e-4 then
			dir = want
		end
		lamp.dir = dir.Unit

		local base = CFrame.lookAt(lamp.hinge, lamp.hinge + lamp.dir)
		for part, offset in lamp.offsets do
			part.CFrame = base * offset
		end
	end
end

local function setRunning(on: boolean)
	if on == (stepConn ~= nil) or #lamps == 0 then
		return
	end
	if on then
		stepConn = RunService.RenderStepped:Connect(step)
	else
		(stepConn :: RBXScriptConnection):Disconnect()
		stepConn = nil
		for _, lamp in lamps do
			lamp.dir = lamp.rest
			local base = CFrame.lookAt(lamp.hinge, lamp.hinge + lamp.rest)
			for part, offset in lamp.offsets do
				part.CFrame = base * offset
			end
		end
	end
end

function SpotlightWatcher:Start()
	local lobby = Workspace:FindFirstChild("Lobby")
	local folder = lobby and lobby:FindFirstChild(FOLDER_NAME, true)
	if not folder then
		return
	end

	for _, model in folder:GetChildren() do
		if model:IsA("Model") then
			local lamp = build(model)
			if lamp then
				table.insert(lamps, lamp)
			end
		end
	end

	PlayerState.observe(function()
		setRunning(PlayerState.isLobby())
	end)
end

return SpotlightWatcher
