--!nonstrict
-- UI/Banner: big top-of-screen announcement that slides in, holds, and slides out.
-- A FIFO queue prevents stacking — concurrent calls wait their turn.
--
-- Banner.mount(playerGui)
-- Banner.show({
--   text = "SECRET SPAWNED!",
--   icon = "rbxassetid://...",  -- optional
--   kind = "epic",              -- "info" | "epic" | "danger"
--   duration = 4,               -- visible time in seconds (default 3)
-- })
-- Banner.clear()                -- abort current + queued banners

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Motion = require(Packages.Motion)

local Banner = {}

local mount       -- { holder = Frame } or nil
local queue = {}  -- pending banner specs
local running = false

local KIND_ACCENT = {
	info   = "accent",
	epic   = "warning",
	danger = "danger",
}

local function buildBanner(b)
	local accentName = KIND_ACCENT[b.kind or "info"] or "accent"
	local accent = Theme.color(accentName)

	local frame = UI.Frame{
		Name = "Banner",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, -100),  -- start off-screen
		Size = UDim2.fromOffset(560, 72),
		BackgroundColor3 = Theme.color("panel"),
		ZIndex = 6000,
		UI.Corner(12),
		UI.Stroke(2, accent, 0),
		UI.Padding(12),
	}

	local row = Instance.new("UIListLayout", frame)
	row.FillDirection = Enum.FillDirection.Horizontal
	row.Padding = UDim.new(0, 10)
	row.VerticalAlignment = Enum.VerticalAlignment.Center
	row.HorizontalAlignment = Enum.HorizontalAlignment.Center

	if b.icon then
		UI.Image{
			Image = b.icon,
			Size = UDim2.fromOffset(40, 40),
			LayoutOrder = 1,
		}.Parent = frame
	end

	UI.Text{
		Text = b.text or "",
		TextColor3 = accent,
		Font = Theme.font("display"),
		TextSize = Theme.size("title"),
		TextXAlignment = Enum.TextXAlignment.Center,
		Size = UDim2.new(1, b.icon and -50 or 0, 1, 0),
		LayoutOrder = 2,
	}.Parent = frame

	return frame
end

local function runOne(b)
	local frame = buildBanner(b)
	frame.Parent = mount.holder

	Motion.tween(frame, { Position = UDim2.new(0.5, 0, 0, 16) }, Theme.ease("slide"))
	task.wait(b.duration or 3)
	if frame.Parent then
		Motion.tween(frame, {
			Position = UDim2.new(0.5, 0, 0, -100),
		}, Theme.ease("slide")):andThen(function()
			if frame.Parent then frame:Destroy() end
		end)
		-- Give the slide-out time before next banner begins.
		task.wait(Theme.ease("slide")[1])
	end
end

local function pump()
	if running then return end
	running = true
	task.spawn(function()
		while #queue > 0 and mount do
			local b = table.remove(queue, 1)
			runOne(b)
		end
		running = false
	end)
end

function Banner.mount(parent: Instance)
	if mount and mount.holder and mount.holder.Parent then return end
	local holder = UI.Frame{
		Name = "_BannerHolder",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 0),
		Size = UDim2.new(1, 0, 0, 120),
		ZIndex = 6000,
	}
	holder.Parent = parent
	mount = { holder = holder }
end

function Banner.show(b)
	assert(mount, "Banner.show: call Banner.mount(parent) first")
	table.insert(queue, b)
	pump()
end

function Banner.clear()
	queue = {}
	if mount and mount.holder then
		for _, child in ipairs(mount.holder:GetChildren()) do
			if child:IsA("Frame") then child:Destroy() end
		end
	end
end

return Banner
