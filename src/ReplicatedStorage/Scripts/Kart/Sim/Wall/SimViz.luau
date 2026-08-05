--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: SimViz
--[[@description:
	Immediate-mode viz for the collide-and-slide solver, gated on the Kart_WallViz
	attribute (StatsMenu toggle). Shared (ReplicatedStorage) so both the driver
	client and the server bot sim can draw. Parts live under
	workspace._KartDebugViz with short Debris lifetimes.
	Color code: light blue = swept wall volume, white = motion (x10), green =
	walkable hit, red = wall hit, cyan = ceiling hit, orange = depenetration
	contact.
]]

local Debris = game:GetService("Debris")

local DebugFlags = require(script.Parent.Parent.Parent.Util.DebugFlags)

local SimViz = {}

local CONTAINER_NAME = "_KartDebugViz"
local LIFETIME = 0.1

SimViz.WALKABLE = Color3.fromRGB(80, 220, 100)
SimViz.WALL = Color3.fromRGB(235, 70, 70)
SimViz.CEILING = Color3.fromRGB(80, 200, 235)
SimViz.MOTION = Color3.new(1, 1, 1)
SimViz.VOLUME = Color3.fromRGB(120, 170, 255)
SimViz.DEPEN = Color3.fromRGB(255, 160, 40)

local container: Folder? = nil

-- Only the local player's own kart draws viz. The sim also runs server-side for
-- bots (and their parts would replicate to everyone), so the WallViz flag alone
-- isn't enough -- gate on whose kart is currently stepping. Set each tick by
-- Tick.run from state.debugOwn; the sim steps one kart at a time, so this is safe.
local activeIsOwn = false

function SimViz.setActive(isOwn: boolean)
	activeIsOwn = isOwn
end

function SimViz.enabled(): boolean
	return activeIsOwn and DebugFlags.read("WallViz")
end

local function ensureContainer(): Folder
	if container and container.Parent then return container end
	local c = workspace:FindFirstChild(CONTAINER_NAME) :: Folder?
	if not c then
		c = Instance.new("Folder")
		c.Name = CONTAINER_NAME
		c.Parent = workspace
	end
	container = c
	return c :: Folder
end

local function newPart(color: Color3): Part
	local p = Instance.new("Part")
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.Massless = true
	p.CastShadow = false
	p.Material = Enum.Material.Neon
	p.Color = color
	return p
end

function SimViz.box(cf: CFrame, size: Vector3, color: Color3)
	local p = newPart(color)
	p.Transparency = 0.85
	p.Size = size
	p.CFrame = cf
	p.Parent = ensureContainer()
	Debris:AddItem(p, LIFETIME)
end

function SimViz.arrow(origin: Vector3, direction: Vector3, color: Color3, label: string?)
	local len = direction.Magnitude
	if len < 1e-3 then return end
	local tip = origin + direction
	local shaft = newPart(color)
	shaft.Size = Vector3.new(0.15, 0.15, len)
	shaft.CFrame = CFrame.lookAt(origin, tip) * CFrame.new(0, 0, -len / 2)
	shaft.Parent = ensureContainer()
	Debris:AddItem(shaft, LIFETIME)

	local head = newPart(color)
	head.Shape = Enum.PartType.Ball
	head.Size = Vector3.new(0.5, 0.5, 0.5)
	head.CFrame = CFrame.new(tip)
	head.Parent = ensureContainer()
	Debris:AddItem(head, LIFETIME)

	if label then
		local bb = Instance.new("BillboardGui")
		bb.Size = UDim2.new(0, 160, 0, 22)
		bb.StudsOffset = Vector3.new(0, 1, 0)
		bb.AlwaysOnTop = true
		bb.Parent = head
		local txt = Instance.new("TextLabel")
		txt.Size = UDim2.new(1, 0, 1, 0)
		txt.BackgroundTransparency = 1
		txt.Text = label
		txt.TextColor3 = color
		txt.TextSize = 13
		txt.TextStrokeTransparency = 0
		txt.Font = Enum.Font.SourceSansBold
		txt.Parent = bb
	end
end

-- Last-hit marker, not a per-tick draw: one reusable Highlight + nameplate that re-adorns to whatever
-- last blocked us, so it survives long enough to stop and read it. Own kart only (see setActive).
local markHighlight: Highlight? = nil
local markLabel: TextLabel? = nil
local markGui: BillboardGui? = nil

function SimViz.markPart(part: BasePart, color: Color3)
	if not activeIsOwn then
		return
	end
	local c = ensureContainer()
	if not (markHighlight and markHighlight.Parent) then
		local h = Instance.new("Highlight")
		h.Name = "_KartLastHit"
		h.FillTransparency = 0.6
		h.OutlineTransparency = 0
		h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
		h.Parent = c
		markHighlight = h

		local bb = Instance.new("BillboardGui")
		bb.Name = "_KartLastHitLabel"
		bb.Size = UDim2.fromOffset(420, 26)
		bb.StudsOffset = Vector3.new(0, 3, 0)
		bb.AlwaysOnTop = true
		bb.Parent = c
		markGui = bb

		local txt = Instance.new("TextLabel")
		txt.Size = UDim2.fromScale(1, 1)
		txt.BackgroundTransparency = 1
		txt.TextScaled = true
		txt.TextStrokeTransparency = 0
		txt.Font = Enum.Font.SourceSansBold
		txt.Parent = bb
		markLabel = txt
	end
	local h = markHighlight :: Highlight
	h.FillColor = color
	h.OutlineColor = color
	h.Adornee = part
	local bb = markGui :: BillboardGui
	bb.Adornee = part
	local txt = markLabel :: TextLabel
	txt.TextColor3 = color
	txt.Text = part:GetFullName()
end

return SimViz
