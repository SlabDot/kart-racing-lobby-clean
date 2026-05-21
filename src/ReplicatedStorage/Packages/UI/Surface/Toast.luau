--!nonstrict
-- UI/Toast: notification stack with priority + dedupe.
--
-- Toast.mount(parentScreenGui, { anchor = "BottomRight", max = 5 })
-- Toast.show({ text = "+100 Cash", icon = "rbxassetid://...", kind = "success", duration = 2.5, id = "cash" })
--   id-based dedupe: a second toast with the same id replaces the first.
-- kind ∈ { "info", "success", "warning", "danger" }

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Motion = require(Packages.Motion)

local Toast = {}

local mount  -- { holder, anchor, max }
local active = {}  -- list of { frame, id, killAt }

local KIND_COLOR = {
	info    = "panel",
	success = "success",
	warning = "warning",
	danger  = "danger",
}

local ANCHORS = {
	BottomRight = { ap = Vector2.new(1, 1), pos = UDim2.new(1, -16, 1, -16), align = Enum.VerticalAlignment.Bottom, dir = "Vertical" },
	TopRight    = { ap = Vector2.new(1, 0), pos = UDim2.new(1, -16, 0, 16), align = Enum.VerticalAlignment.Top,    dir = "Vertical" },
	TopCenter   = { ap = Vector2.new(0.5, 0), pos = UDim2.new(0.5, 0, 0, 16), align = Enum.VerticalAlignment.Top,  dir = "Vertical" },
	BottomLeft  = { ap = Vector2.new(0, 1), pos = UDim2.new(0, 16, 1, -16), align = Enum.VerticalAlignment.Bottom, dir = "Vertical" },
}

function Toast.mount(parent: Instance, opts)
	opts = opts or {}
	local anchor = ANCHORS[opts.anchor or "BottomRight"]
	local holder = UI.Frame{
		Name = "_ToastHolder",
		BackgroundTransparency = 1,
		AnchorPoint = anchor.ap,
		Position = anchor.pos,
		Size = UDim2.fromOffset(320, 600),
		ZIndex = 5000,
	}
	local list = Instance.new("UIListLayout", holder)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Padding = UDim.new(0, 6)
	list.VerticalAlignment = anchor.align
	list.HorizontalAlignment = Enum.HorizontalAlignment.Right
	holder.Parent = parent
	mount = { holder = holder, anchor = anchor, max = opts.max or 5 }
end

local _layoutOrder = 0
local function nextOrder() _layoutOrder -= 1; return _layoutOrder end

-- Returns { wrapper, inner } — wrapper is the layout child (fixed in
-- UIListLayout slot), inner does the slide (changes Position freely).
local function buildToast(t)
	local bgColor = Theme.color(KIND_COLOR[t.kind or "info"])
	local wrapper = UI.Frame{
		Name = "Toast",
		Size = UDim2.fromOffset(300, 56),
		BackgroundTransparency = 1,
		LayoutOrder = nextOrder(),
		ZIndex = 5001,
		ClipsDescendants = false,
	}
	local inner = UI.Frame{
		Name = "Inner",
		Size = UDim2.fromScale(1, 1),
		Position = UDim2.fromOffset(360, 0),   -- off-screen-right; we tween this
		BackgroundColor3 = bgColor,
		UI.Corner(8),
		UI.Stroke(1, Theme.color("stroke")),
		UI.Padding(10),
	}
	inner.Parent = wrapper
	local hpad = Instance.new("UIListLayout", inner)
	hpad.FillDirection = Enum.FillDirection.Horizontal
	hpad.Padding = UDim.new(0, 8)
	hpad.VerticalAlignment = Enum.VerticalAlignment.Center
	if t.icon then
		UI.Image{ Image = t.icon, Size = UDim2.fromOffset(28, 28), LayoutOrder = 1 }.Parent = inner
	end
	UI.Text{
		Text = t.text or "",
		Size = UDim2.new(1, -36, 1, 0),
		TextColor3 = Theme.color("text"),
		Font = Theme.font("body"),
		TextSize = Theme.size("body"),
		TextWrapped = true,
		LayoutOrder = 2,
	}.Parent = inner
	return wrapper, inner
end

local function removeExisting(id)
	for i, t in ipairs(active) do
		if t.id == id then
			t.frame:Destroy()
			table.remove(active, i)
			return
		end
	end
end

function Toast.show(t)
	assert(mount, "Toast.show: call Toast.mount(parent) first")
	if t.id then removeExisting(t.id) end

	local wrapper, inner = buildToast(t)
	wrapper.Parent = mount.holder
	table.insert(active, { frame = wrapper, inner = inner, id = t.id, killAt = os.clock() + (t.duration or 3) })

	while #active > mount.max do
		local oldest = table.remove(active, 1)
		oldest.frame:Destroy()
	end

	Motion.tween(inner, { Position = UDim2.fromOffset(0, 0) }, Theme.ease("toast"))
	task.delay(t.duration or 3, function()
		if not wrapper.Parent then return end
		Motion.tween(inner, {
			Position = UDim2.fromOffset(360, 0),
			BackgroundTransparency = 1,
		}, Theme.ease("toastOut")):andThen(function()
			wrapper:Destroy()
			for i, a in ipairs(active) do
				if a.frame == wrapper then table.remove(active, i); break end
			end
		end)
	end)
end

function Toast.clear()
	for _, t in ipairs(active) do t.frame:Destroy() end
	active = {}
end

return Toast
