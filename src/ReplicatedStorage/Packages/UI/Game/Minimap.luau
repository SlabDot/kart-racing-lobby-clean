--!nonstrict
-- UI/Minimap: top-down minimap with player + POI markers. Each marker tracks
-- either a static Vector3 or a `follow` function evaluated per Heartbeat.
-- World->map mapping: marker pixel = (worldPos - worldOrigin) / worldSize * mapSize.
-- Markers whose mapped position falls outside the map are hidden.
--
-- local map = Minimap.mount(playerGui, {
--   worldOrigin = Vector3.new(0, 0, 0),
--   worldSize   = Vector2.new(2000, 2000),
--   mapSize     = UDim2.fromOffset(200, 200),
--   position    = UDim2.new(1, -16, 0, 16),
--   bg          = "rbxassetid://...",     -- optional background image
-- })
-- map:addMarker("player1", { color = Color3.new(1,0,0),
--                            follow = function() return char.HumanoidRootPart.Position end })
-- map:addMarker("shop",    { color = Color3.fromRGB(0,200,255),
--                            pos = Vector3.new(400, 0, 200), size = 8 })
-- map:setMarker("shop", { color = Color3.new(1,1,0) })
-- map:removeMarker("player1")
-- map:setOrigin(Vector3.new(...))
-- map:Destroy()

local RunService = game:GetService("RunService")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)

local Minimap = {}
local Map = {}
Map.__index = Map

function Minimap.mount(parent: Instance, opts)
	assert(typeof(parent) == "Instance", "Minimap.mount: parent required")
	opts = opts or {}
	local mapSize = opts.mapSize or UDim2.fromOffset(200, 200)
	local position = opts.position or UDim2.new(1, -16, 0, 16)
	local anchor = opts.anchor or Vector2.new(1, 0)

	local screen
	if parent:IsA("ScreenGui") then
		screen = parent
	else
		screen = UI.ScreenGui{
			Name = "_Minimap",
			IgnoreGuiInset = true,
			DisplayOrder = 1000,
		}
		screen.Parent = parent
	end

	local root = UI.Frame{
		Name = "_Minimap",
		AnchorPoint = anchor,
		Position = position,
		Size = mapSize,
		BackgroundColor3 = Theme.color("panel"),
		ZIndex = 1500,
		UI.Corner(8),
		UI.Stroke(1, Theme.color("stroke")),
		ClipsDescendants = true,
	}

	if opts.bg then
		UI.Image{
			Name = "Bg",
			Image = opts.bg,
			Size = UDim2.fromScale(1, 1),
			ZIndex = 1500,
		}.Parent = root
	end

	local markersHolder = UI.Frame{
		Name = "Markers",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		ZIndex = 1600,
	}
	markersHolder.Parent = root

	root.Parent = parent:IsA("ScreenGui") and parent or screen

	local self = setmetatable({
		_screen       = (screen ~= parent) and screen or nil,
		_root         = root,
		_holder       = markersHolder,
		_markers      = {},  -- id -> { frame, color, follow, pos, size }
		_worldOrigin  = opts.worldOrigin or Vector3.zero,
		_worldSize    = opts.worldSize or Vector2.new(1000, 1000),
		_conn         = nil,
	}, Map)

	self._conn = RunService.Heartbeat:Connect(function() self:_tick() end)
	root.AncestryChanged:Connect(function(_, p)
		if p == nil and self._conn then self._conn:Disconnect(); self._conn = nil end
	end)

	return self
end

function Map:_project(world: Vector3): (number, number, boolean)
	local rel = world - self._worldOrigin
	local ws = self._worldSize
	local mapAbs = self._root.AbsoluteSize
	local nx = rel.X / ws.X
	local nz = rel.Z / ws.Y
	local px = nx * mapAbs.X
	local py = nz * mapAbs.Y
	local inside = nx >= 0 and nx <= 1 and nz >= 0 and nz <= 1
	return px, py, inside
end

function Map:_tick()
	for _, m in pairs(self._markers) do
		local world = m.pos
		if m.follow then
			local ok, v = pcall(m.follow)
			if ok and typeof(v) == "Vector3" then world = v end
		end
		if world then
			local px, py, inside = self:_project(world)
			m.frame.Visible = inside
			if inside then
				m.frame.Position = UDim2.fromOffset(px - m.size / 2, py - m.size / 2)
			end
		else
			m.frame.Visible = false
		end
	end
end

function Map:addMarker(id: string, cfg)
	if self._markers[id] then self:removeMarker(id) end
	cfg = cfg or {}
	local size = cfg.size or 8
	local frame = UI.Frame{
		Name = "Marker_" .. tostring(id),
		Size = UDim2.fromOffset(size, size),
		BackgroundColor3 = cfg.color or Theme.color("accent"),
		BorderSizePixel = 0,
		ZIndex = 1700,
		UI.Corner(math.floor(size / 2)),
	}
	if cfg.stroke ~= false then
		local s = Instance.new("UIStroke", frame)
		s.Thickness = 1
		s.Color = Color3.new(0, 0, 0)
		s.Transparency = 0.3
	end
	frame.Parent = self._holder

	self._markers[id] = {
		frame  = frame,
		color  = cfg.color,
		follow = cfg.follow,
		pos    = cfg.pos,
		size   = size,
	}
end

function Map:setMarker(id: string, patch)
	local m = self._markers[id]
	if not m then return end
	if patch.color then m.color = patch.color; m.frame.BackgroundColor3 = patch.color end
	if patch.follow ~= nil then m.follow = patch.follow end
	if patch.pos ~= nil then m.pos = patch.pos end
	if patch.size then
		m.size = patch.size
		m.frame.Size = UDim2.fromOffset(patch.size, patch.size)
	end
end

function Map:removeMarker(id: string)
	local m = self._markers[id]
	if not m then return end
	if m.frame then m.frame:Destroy() end
	self._markers[id] = nil
end

function Map:setOrigin(origin: Vector3) self._worldOrigin = origin end
function Map:setWorldSize(size: Vector2) self._worldSize = size end
function Map:instance() return self._root end

function Map:Destroy()
	if self._conn then self._conn:Disconnect(); self._conn = nil end
	if self._root then self._root:Destroy() end
	if self._screen then self._screen:Destroy() end
	self._markers = {}
end

return Minimap
