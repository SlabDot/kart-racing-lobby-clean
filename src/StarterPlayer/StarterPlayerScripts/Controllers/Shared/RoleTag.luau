--!strict
--@title: RoleTag
--[[@description:
	The staff-role chip — one pill (gradient fill, dark ink, glowing rim) painted from a RoleConfig
	row. Shared so the overhead plate and the admin panel's Roles tab show the exact same badge.
	Roles flagged `shine` sweep their gradient on a single shared heartbeat.
]]

local RunService = game:GetService("RunService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local RoleConfig = Import("Config/RoleConfig")

local RoleTag = {}

local SHINE_SPEED = 0.35 -- gradient sweeps per second
local SHINE_ARC = 14 -- degrees of rotation wobble

local shining: { [TextLabel]: UIGradient } = {}
local shineConn: RBXScriptConnection? = nil
local clock = 0

local function pumpShine(dt: number)
	clock += dt
	local any = false
	for chip, gradient in shining do
		if not chip.Parent then
			shining[chip] = nil
			continue
		end
		any = true
		local phase = (clock * SHINE_SPEED) % 1
		gradient.Offset = Vector2.new(phase * 2 - 1, 0)
		gradient.Rotation = math.sin(clock * SHINE_SPEED * math.pi * 2) * SHINE_ARC
	end
	if not any and shineConn then
		shineConn:Disconnect()
		shineConn = nil
	end
end

local function setShine(chip: TextLabel, gradient: UIGradient, on: boolean)
	if not on then
		shining[chip] = nil
		gradient.Offset = Vector2.zero
		gradient.Rotation = 0
		return
	end
	shining[chip] = gradient
	if not shineConn then
		shineConn = RunService.Heartbeat:Connect(pumpShine)
	end
end

function RoleTag.chip(parent: Instance): TextLabel
	local chip = Instance.new("TextLabel")
	chip.Name = "RoleChip"
	chip.Size = UDim2.fromScale(1, 1)
	chip.BackgroundColor3 = Color3.new(1, 1, 1) -- the gradient multiplies this; white keeps stops true
	chip.BorderSizePixel = 0
	chip.Font = Enum.Font.GothamBlack
	chip.Text = ""
	chip.TextScaled = true
	chip.TextStrokeTransparency = 0.7
	chip.Visible = false
	chip.Parent = parent

	local gradient = Instance.new("UIGradient")
	gradient.Parent = chip

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(1, 0)
	corner.Parent = chip

	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 2
	stroke.Transparency = 0.15
	stroke.Parent = chip

	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 10)
	pad.PaddingRight = UDim.new(0, 10)
	pad.PaddingTop = UDim.new(0, 2)
	pad.PaddingBottom = UDim.new(0, 2)
	pad.Parent = chip

	return chip
end

-- Paints `chip` for a role; an unknown/nil role hides it. Returns whether anything is shown.
function RoleTag.paint(chip: TextLabel, roleId: string?): boolean
	local role = RoleConfig.get(roleId)
	local gradient = chip:FindFirstChildOfClass("UIGradient")
	local stroke = chip:FindFirstChildOfClass("UIStroke")
	if not role or not gradient then
		chip.Visible = false
		if gradient then setShine(chip, gradient, false) end
		return false
	end

	chip.Visible = true
	chip.Text = string.format("%s %s", role.icon, role.short)
	chip.TextColor3 = role.ink
	gradient.Color = RoleConfig.gradient(role)
	if stroke then
		stroke.Color = role.color2:Lerp(Color3.new(1, 1, 1), 0.35)
	end
	setShine(chip, gradient, role.shine == true)
	return true
end

function RoleTag.release(chip: TextLabel)
	shining[chip] = nil
end

return RoleTag
