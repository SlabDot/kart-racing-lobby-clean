--!nonstrict
-- UI/Tooltip: hover/touch tooltip with auto-mounted ScreenGui on LocalPlayer.
-- Desktop: follows mouse with small offset. Touch: appears above the element.
--
-- Tooltip.attach(guiObject, "Click to buy")
-- Tooltip.attach(guiObject, { title = "Sword", body = "+10 damage" })
-- Tooltip.attach(guiObject, function() return "Dynamic " .. os.time() end)
-- Tooltip.detach(guiObject)       -- removes hover hooks
-- Tooltip.hide()                  -- force-hide (e.g. modal opened)

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Motion = require(Packages.Motion)

local Tooltip = {}

local screen        -- ScreenGui
local card          -- Frame
local titleLabel    -- TextLabel
local bodyLabel     -- TextLabel
local visible = false
local followConn    -- RunService connection
local attachments = {}  -- guiObject -> { spec, conns = {...} }

local function ensureMount()
	if screen and screen.Parent then return end
	local player = Players.LocalPlayer
	if not player then return end
	local pg = player:FindFirstChildOfClass("PlayerGui") or player:WaitForChild("PlayerGui")

	screen = UI.ScreenGui{
		Name = "_Tooltip",
		IgnoreGuiInset = true,
		DisplayOrder = 7000,
	}
	screen.Parent = pg

	card = UI.Frame{
		Name = "Card",
		Size = UDim2.fromOffset(220, 60),
		BackgroundColor3 = Theme.color("panel"),
		Visible = false,
		ZIndex = 7000,
		AutomaticSize = Enum.AutomaticSize.XY,
		UI.Corner(6),
		UI.Stroke(1, Theme.color("stroke")),
		UI.Padding({ x = 8, y = 6 }),
	}
	local list = Instance.new("UIListLayout", card)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Padding = UDim.new(0, 2)

	titleLabel = UI.Text{
		Name = "Title",
		Text = "",
		TextColor3 = Theme.color("accent"),
		Font = Theme.font("body"),
		TextSize = Theme.size("body"),
		Size = UDim2.fromOffset(0, 0),
		AutomaticSize = Enum.AutomaticSize.XY,
		LayoutOrder = 1,
		Visible = false,
	}
	titleLabel.Parent = card

	bodyLabel = UI.Text{
		Name = "Body",
		Text = "",
		TextColor3 = Theme.color("text"),
		Font = Theme.font("body"),
		TextSize = Theme.size("caption"),
		TextWrapped = true,
		Size = UDim2.fromOffset(0, 0),
		AutomaticSize = Enum.AutomaticSize.XY,
		LayoutOrder = 2,
	}
	bodyLabel.Parent = card

	local sizeConstraint = Instance.new("UISizeConstraint", card)
	sizeConstraint.MaxSize = Vector2.new(280, 200)

	card.Parent = screen
end

local function resolveSpec(spec)
	if type(spec) == "function" then spec = spec() end
	if type(spec) == "string" then return { body = spec } end
	if type(spec) == "table" then return spec end
	return { body = "" }
end

local function showFor(guiObject, rawSpec)
	ensureMount()
	if not card then return end
	local spec = resolveSpec(rawSpec)

	titleLabel.Text = spec.title or ""
	titleLabel.Visible = (spec.title ~= nil and spec.title ~= "")
	bodyLabel.Text = spec.body or ""
	card.Visible = true
	visible = true

	-- Position: desktop follows mouse; touch shows above element.
	if followConn then followConn:Disconnect(); followConn = nil end
	if UserInputService.TouchEnabled and not UserInputService.MouseEnabled then
		local abs = guiObject.AbsolutePosition
		local size = guiObject.AbsoluteSize
		card.Position = UDim2.fromOffset(
			abs.X + size.X / 2 - card.AbsoluteSize.X / 2,
			abs.Y - card.AbsoluteSize.Y - 8
		)
	else
		followConn = RunService.RenderStepped:Connect(function()
			if not card or not card.Parent then return end
			local m = UserInputService:GetMouseLocation()
			card.Position = UDim2.fromOffset(m.X + 14, m.Y + 18)
		end)
	end
end

local function hide()
	if not card then return end
	card.Visible = false
	visible = false
	if followConn then followConn:Disconnect(); followConn = nil end
end

function Tooltip.attach(guiObject: GuiObject, spec)
	assert(typeof(guiObject) == "Instance", "Tooltip.attach: GuiObject required")
	if attachments[guiObject] then Tooltip.detach(guiObject) end

	local conns = {}
	table.insert(conns, guiObject.MouseEnter:Connect(function() showFor(guiObject, spec) end))
	table.insert(conns, guiObject.MouseLeave:Connect(function() hide() end))
	table.insert(conns, guiObject.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch then showFor(guiObject, spec) end
	end))
	table.insert(conns, guiObject.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch then hide() end
	end))
	table.insert(conns, guiObject.AncestryChanged:Connect(function(_, parent)
		if parent == nil then Tooltip.detach(guiObject) end
	end))
	attachments[guiObject] = { spec = spec, conns = conns }
end

function Tooltip.detach(guiObject: GuiObject)
	local entry = attachments[guiObject]
	if not entry then return end
	for _, c in ipairs(entry.conns) do c:Disconnect() end
	attachments[guiObject] = nil
	if visible then hide() end
end

function Tooltip.hide() hide() end

function Tooltip.isVisible() return visible end

return Tooltip
