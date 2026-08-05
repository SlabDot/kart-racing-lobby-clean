--!strict
--@title: VoltPickupController
--[[@description:
	The look of a Volt lying on the track (VoltDropService drops them, server-side, and owns what
	they pay). A pickup pops in from nothing with a small overshoot, then spins and bobs; the
	instant the server stamps it collected it shrinks up and away, with the coin cue for whoever
	took it.

	Everything here is local: the models are anchored and the server reads its own stored spawn
	position, so a client moving one moves only what it sees. Animation is range-gated and the
	glow Highlights are capped to the nearest few — Roblox renders about 31 of them at once, and a
	scattered lap has more pickups than that.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Config = Import("Config/VoltDropConfig")
local SoundKit = Import("Scripts/SoundKit")

local VoltPickupController = {}

local player = Players.LocalPlayer

type Live = {
	model: Model,
	origin: CFrame,
	scale: number, -- the size the server dropped it at; every animation is a fraction OF this
	phase: number, -- bob/spin offset, so a field of pickups doesn't pulse in lockstep
	age: number,
	collecting: number?, -- seconds since the server stamped it collected
	conn: RBXScriptConnection,
}

local live: { [Model]: Live } = {}

local function cameraPosition(): Vector3
	local camera = Workspace.CurrentCamera
	return if camera then camera.CFrame.Position else Vector3.zero
end

local function collected(entry: Live)
	if entry.collecting then
		return
	end
	entry.collecting = 0
	local by = entry.model:GetAttribute(Config.ClaimedAttr)
	local camera = Workspace.CurrentCamera
	-- On the camera, not the pickup: the model is swept up moments later, and a Sound inside it dies
	-- with it. Your own pickup cue is a 2D one anyway.
	if by == player.UserId and camera then
		SoundKit.play(Config.CollectSound, camera)
	end
end

local function track(model: Instance)
	if not model:IsA("Model") or live[model] then
		return
	end
	local entry: Live = {
		model = model,
		origin = model:GetPivot(),
		scale = model:GetScale(),
		phase = math.random() * math.pi * 2,
		age = 0,
		collecting = nil,
		conn = nil :: any,
	}
	entry.conn = model:GetAttributeChangedSignal(Config.ClaimedAttr):Connect(function()
		collected(entry)
	end)
	model:ScaleTo(entry.scale * 0.01) -- the pop starts from nothing; never show it full size first frame
	live[model] = entry
	if model:GetAttribute(Config.ClaimedAttr) ~= nil then
		collected(entry)
	end
end

local function untrack(model: Instance)
	local entry = live[model :: Model]
	if entry then
		entry.conn:Disconnect()
		live[model :: Model] = nil
	end
end

-- Grow past full size, then settle back — the overshoot is what makes a drop land rather than
-- appear. `t` is 0..1 through PopTime.
local function popScale(t: number): number
	if t >= 1 then
		return 1
	end
	local eased = 1 - (1 - t) * (1 - t)
	return eased * Config.PopOvershoot - (Config.PopOvershoot - 1) * eased * eased
end

local function step(dt: number)
	local camera = cameraPosition()
	-- Nearest-first Highlight budget: sorted per frame over the pickups in range, which is a short
	-- list by construction (anything further than RenderRange never enters it).
	local ranked: { { entry: Live, dist: number } } = {}

	for model, entry in live do
		if not model.Parent then
			untrack(model)
			continue
		end
		local dist = (entry.origin.Position - camera).Magnitude

		if entry.collecting then
			local t = entry.collecting + dt
			entry.collecting = t
			local k = math.clamp(t / Config.CollectTime, 0, 1)
			model:ScaleTo(entry.scale * math.max(0.01, 1 - k))
			model:PivotTo(entry.origin + Vector3.new(0, Config.CollectRise * k, 0))
			continue
		end

		entry.age += dt
		if dist > Config.RenderRange then
			continue
		end
		table.insert(ranked, { entry = entry, dist = dist })

		model:ScaleTo(entry.scale * popScale(entry.age / Config.PopTime))
		local bob = math.sin(entry.age * Config.BobSpeed + entry.phase) * Config.BobHeight
		model:PivotTo(entry.origin
			* CFrame.new(0, bob, 0)
			* CFrame.Angles(0, (entry.age * Config.SpinSpeed + entry.phase) % (math.pi * 2), 0))
	end

	table.sort(ranked, function(a, b)
		return a.dist < b.dist
	end)
	for i, row in ranked do
		local highlight = row.entry.model:FindFirstChildOfClass("Highlight")
		if highlight then
			highlight.Enabled = i <= Config.MaxHighlights
		end
	end
end

function VoltPickupController:Init() end

function VoltPickupController:Start()
	for _, model in CollectionService:GetTagged(Config.Tag) do
		track(model)
	end
	CollectionService:GetInstanceAddedSignal(Config.Tag):Connect(track)
	-- Not untrack: the tag comes OFF at the moment of collection, which is exactly when the model
	-- still has an animation to play. Removal is driven by the model leaving the world instead.
	RunService.RenderStepped:Connect(step)
end

return VoltPickupController
