--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: WheelTrails
--[[@description:
	Per-kart rear-wheel trails, cloned at spawn from Assets.WheelTrails (edit them there in
	Studio) so the kart templates ship without them. A model skin may author its own entry and
	falls back to its kart's. On whenever the kart is grounded and moving. Cosmetic, no replication.
]]

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Types = require(Shared:WaitForChild("Kart"):WaitForChild("Types"))
local VfxGate = require(script.Parent:WaitForChild("VfxGate"))

local WheelTrails = {}

export type Handle = { detach: () -> () }

local VELOCITY_THRESHOLD = 5
local ANCHORS = { "EndTrail1", "EndTrail2" }
-- Drift anchors, not TireTrails: the tyre-contact ones sit low enough that suspension travel
-- sinks the trail into the road. Heavy has no Drifting/Back, so fall back down the chain.
local ANCHOR_SETS = { { "Drifting", "Back" }, { "Drifting" }, { "TireTrails" } }

local function anchorFolder(container: Instance): Instance?
	for _, path in ANCHOR_SETS do
		local node: Instance? = container
		for _, segment in path do
			node = node and node:FindFirstChild(segment)
		end
		if node and node:FindFirstChild(ANCHORS[1]) and node:FindFirstChild(ANCHORS[2]) then
			return node
		end
	end
	return nil
end

-- The spawned model keeps its template's name, so `modelName` is the equipped skin's id
-- ("Kart1_HoverKart") or just the kartId when none is on.
--
-- A skin RESTYLES its kart's trail rather than replacing it: its entry holds a `TrailColor`
-- ColorSequence and no Trail children, so the ribbons themselves — textures, widths, lifetimes, how
-- many layers — still come from the kart. Retexture Kart1's trail in Studio and HoverKart follows
-- it. Returns (trail source, colour override).
--
-- A skin that needs genuinely different ribbons can author Trail children instead; those win
-- outright and it stops tracking the kart. Neither = the kart's own trail, unchanged.
local function assetFor(kartId: string, modelName: string?): (Attachment?, ColorSequence?)
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local folder = assets and assets:FindFirstChild("WheelTrails")
	if not folder then
		warn("[WheelTrails] Assets.WheelTrails missing; wheel trails off")
		return nil, nil
	end
	local function entry(name: string?): Attachment?
		local e = name and folder:FindFirstChild(name)
		return if e and e:IsA("Attachment") then e :: Attachment else nil
	end
	local base = entry(kartId) or entry("Default")
	local skin = if modelName ~= kartId then entry(modelName) else nil
	if not skin then
		return base, nil
	end
	if skin:FindFirstChildWhichIsA("Trail") then
		return skin, nil
	end
	local tint = skin:GetAttribute("TrailColor")
	return base, if typeof(tint) == "ColorSequence" then tint :: ColorSequence else nil
end

function WheelTrails.attach(kartModel: Model, state: Types.KartState, kartId: string): Handle
	local noop: Handle = { detach = function() end }

	local container = kartModel:FindFirstChild("VFXContainer") :: BasePart?
	local anchors = container and anchorFolder(container)
	if not (container and anchors) then
		return noop
	end

	local asset, tint = assetFor(kartId, kartModel.Name)
	if not asset then
		return noop
	end
	local authoredSpan = asset:FindFirstChildWhichIsA("Attachment")
	local span = if authoredSpan then authoredSpan.CFrame.Position.Magnitude else 0

	local created: { Attachment } = {}
	local trails: { Trail } = {}

	for _, name in ANCHORS do
		local anchor = anchors:FindFirstChild(name) :: Attachment?
		local anchorSpan = anchor and anchor:FindFirstChildWhichIsA("Attachment")
		if not (anchor and anchor:IsA("Attachment") and anchorSpan) then
			continue
		end

		-- Parented straight to VFXContainer, NOT into the anchor's folder: KartFX gathers every
		-- emitter under those and would drive these against this module's gating. Wheel-parented
		-- attachments are unusable -- Motor6D spins the wheels, whirling a two-point trail.
		local a0 = Instance.new("Attachment")
		a0.Name = "WheelTrail"
		a0.CFrame = anchor.CFrame
		a0.Parent = container

		-- Anchor's span direction (already correct for this kart) at the authored length, so each
		-- kart keeps the trail thickness it was built with.
		local dir = anchorSpan.CFrame.Position
		local offset = if dir.Magnitude > 1e-3 and span > 0 then dir.Unit * span else dir
		local a1 = Instance.new("Attachment")
		a1.Name = "WheelTrailEnd"
		a1.CFrame = anchor.CFrame * CFrame.new(offset)
		a1.Parent = container

		for _, c in asset:GetChildren() do
			if c:IsA("Trail") then
				local t = c:Clone()
				if tint then
					t.Color = tint
				end
				t.Attachment0 = a0
				t.Attachment1 = a1
				t.Enabled = false
				t.Parent = a0
				table.insert(trails, t)
			end
		end
		table.insert(created, a0)
		table.insert(created, a1)
	end

	if #trails == 0 then
		for _, a in created do
			a:Destroy()
		end
		return noop
	end

	local on = false
	local bound = true

	local function setOn(v: boolean)
		if on == v then
			return
		end
		on = v
		for _, t in trails do
			t.Enabled = v
		end
	end

	local conn = RunService.Heartbeat:Connect(function()
		if not bound or not kartModel.Parent then
			return
		end
		-- Cross-layer kart (another match): don't trail for it.
		if VfxGate.suppressed(kartModel) then
			setOn(false)
			return
		end
		setOn(state.onGround and math.abs(state.velocity) > VELOCITY_THRESHOLD)
	end)

	local function detach()
		if not bound then
			return
		end
		bound = false
		conn:Disconnect()
		for _, a in created do
			if a.Parent then
				a:Destroy()
			end
		end
	end
	return { detach = detach }
end

return WheelTrails
