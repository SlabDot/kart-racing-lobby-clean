--!strict
--@title: DebugViz
--[[
	3D visual debug primitives for the kart system. Each draw call creates
	a Part (and optional BillboardGui label) parented under
	workspace._KartDebugViz, with a Debris lifetime for auto-cleanup.

	Designed for immediate-mode use: call drawArrow/drawRay/etc. each frame
	you want the shape visible. The previous frame's parts fade out via
	Debris over `lifetime` seconds (default ~0.1s = ~6 render frames at
	60Hz), producing a short motion trail.

	All parts are anchored, non-collidable, non-query, non-touch, Massless.
	They won't affect physics or raycasts. Material = Neon so they glow
	in the dark and pop against the environment.

	Performance: each draw creates 1-2 parts. For a kart with all viz on,
	that's ~10 parts/frame. At 60Hz with 0.1s lifetime, peak ~60 parts
	alive. Negligible cost.
]]

local Debris = game:GetService("Debris")
local Workspace = game:GetService("Workspace")

local DebugViz = {}

local CONTAINER_NAME = "_KartDebugViz"
local DEFAULT_LIFETIME = 0.12

local container: Folder? = nil

local function ensureContainer(): Folder
	if container and container.Parent then return container end
	local c = Workspace:FindFirstChild(CONTAINER_NAME) :: Folder?
	if not c then
		c = Instance.new("Folder")
		c.Name = CONTAINER_NAME
		c.Parent = Workspace
	end
	container = c
	return c
end

local function newBasePart(): Part
	local p = Instance.new("Part")
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.Massless = true
	-- SmoothPlastic = matte, no glow. Was Neon (over-bright in dark areas
	-- and harder to read at a glance).
	p.Material = Enum.Material.SmoothPlastic
	p.CastShadow = false
	return p
end

local function attachLabel(part: BasePart, text: string, color: Color3)
	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.new(0, 120, 0, 24)
	bb.StudsOffset = Vector3.new(0, 1.2, 0)
	bb.AlwaysOnTop = true
	bb.LightInfluence = 0
	bb.Parent = part

	local txt = Instance.new("TextLabel")
	txt.Size = UDim2.new(1, 0, 1, 0)
	txt.BackgroundTransparency = 1
	txt.Text = text
	txt.TextColor3 = color
	txt.TextSize = 14
	txt.TextStrokeTransparency = 0
	txt.TextStrokeColor3 = Color3.new(0, 0, 0)
	txt.Font = Enum.Font.SourceSansBold
	txt.Parent = bb
end

-- Draw a line segment from p1 to p2 with given color and thickness.
function DebugViz.drawLine(p1: Vector3, p2: Vector3, color: Color3, thickness: number?, lifetime: number?, label: string?)
	local v = p2 - p1
	local len = v.Magnitude
	if len < 1e-3 then return end
	local part = newBasePart()
	part.Color = color
	part.Size = Vector3.new(thickness or 0.12, thickness or 0.12, len)
	part.CFrame = CFrame.lookAt(p1, p2) * CFrame.new(0, 0, -len / 2)
	part.Parent = ensureContainer()
	if label then attachLabel(part, label, color) end
	Debris:AddItem(part, lifetime or DEFAULT_LIFETIME)
end

-- Draw an arrow from origin in direction (vector with magnitude) of given color.
-- Adds a sphere at the tip so direction is visually unambiguous.
function DebugViz.drawArrow(origin: Vector3, direction: Vector3, color: Color3, label: string?, lifetime: number?)
	local len = direction.Magnitude
	if len < 1e-3 then return end
	local tip = origin + direction
	DebugViz.drawLine(origin, tip, color, 0.18, lifetime)

	local head = newBasePart()
	head.Color = color
	head.Shape = Enum.PartType.Ball
	head.Size = Vector3.new(0.55, 0.55, 0.55)
	head.CFrame = CFrame.new(tip)
	head.Parent = ensureContainer()
	if label then attachLabel(head, label, color) end
	Debris:AddItem(head, lifetime or DEFAULT_LIFETIME)
end

-- Draw a ray from origin in unit direction of given length. Optionally show
-- a marker at the hit point if hitPos is provided.
function DebugViz.drawRay(origin: Vector3, direction: Vector3, length: number, color: Color3, hitPos: Vector3?, lifetime: number?)
	local end_ = origin + direction.Unit * length
	DebugViz.drawLine(origin, end_, color, 0.08, lifetime)
	if hitPos then
		local hit = newBasePart()
		hit.Color = color
		hit.Shape = Enum.PartType.Ball
		hit.Size = Vector3.new(0.4, 0.4, 0.4)
		hit.CFrame = CFrame.new(hitPos)
		hit.Parent = ensureContainer()
		Debris:AddItem(hit, lifetime or DEFAULT_LIFETIME)
	end
end

-- Draw a sphere at pos with given radius, color, and transparency.
function DebugViz.drawSphere(pos: Vector3, radius: number, color: Color3, transparency: number?, label: string?, lifetime: number?)
	local s = newBasePart()
	s.Color = color
	s.Shape = Enum.PartType.Ball
	s.Size = Vector3.new(radius * 2, radius * 2, radius * 2)
	s.CFrame = CFrame.new(pos)
	s.Transparency = transparency or 0.5
	s.Parent = ensureContainer()
	if label then attachLabel(s, label, color) end
	Debris:AddItem(s, lifetime or DEFAULT_LIFETIME)
end

-- Draw a box (kart-shape ghost) at given CFrame and size, transparent.
function DebugViz.drawGhostBox(cf: CFrame, size: Vector3, color: Color3, transparency: number?, label: string?, lifetime: number?)
	local b = newBasePart()
	b.Color = color
	b.Size = size
	b.CFrame = cf
	b.Transparency = transparency or 0.7
	b.Parent = ensureContainer()
	if label then attachLabel(b, label, color) end
	Debris:AddItem(b, lifetime or DEFAULT_LIFETIME)
end

-- Clear every active debug part. Useful when toggling viz off.
function DebugViz.clearAll()
	local c = container
	if c and c.Parent then c:ClearAllChildren() end
end

return DebugViz
