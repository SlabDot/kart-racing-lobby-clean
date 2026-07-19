--@title: InGameHud.Joystick
--[[@description:
	The analog steering joystick (SharedUI.MobileJoystick) — the default touch steering control, in place
	of the ‹ › arrows. Drag the knob left/right; steer = clamp(dxFromCentre / radius, -1, 1) fed into
	InputGather.touch.steer, which the sim eases toward (state.steerSmoothed), so a half-tilt is a half
	turn. Steering only: the knob tracks the finger horizontally and the vertical axis is ignored (gas /
	brake / drift stay as their own buttons). TouchControls owns which steer mode is active; this just
	drives the widget while setActive(true).
]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local InputGather = Import("InputGather")

local Joystick = {}

local frame: GuiObject?
local base: GuiObject?
local knob: GuiObject?

local active = false -- this is the chosen steer mode right now
local dragging: InputObject? = nil
local mouseDrag = false -- PC testing: mouse has no persistent per-drag InputObject to match

local DEADZONE = 0.06 -- ignore a sliver around centre so a resting thumb doesn't creep

local function recenter()
	if knob then
		knob.Position = UDim2.fromScale(0.5, 0.5)
	end
	InputGather.touch.steer = 0
	dragging = nil
	mouseDrag = false
end

local function updateFrom(x: number)
	if not base then return end
	-- SharedUI is IgnoreGuiInset, so AbsolutePosition and a touch's screen X share an origin.
	local centreX = base.AbsolutePosition.X + base.AbsoluteSize.X * 0.5
	local radius = math.max(1, base.AbsoluteSize.X * 0.5)
	local frac = math.clamp((x - centreX) / radius, -1, 1)
	if math.abs(frac) < DEADZONE then
		frac = 0
	end
	if knob then
		knob.Position = UDim2.new(0.5 + frac * 0.5, 0, 0.5, 0) -- horizontal only
	end
	InputGather.touch.steer = frac
end

function Joystick.mount(ctx: any)
	frame = ctx.find("MobileJoystick") :: GuiObject?
	if not frame then
		return
	end
	base = frame:FindFirstChild("Base") :: GuiObject?
	knob = base and base:FindFirstChild("Knob") :: GuiObject?
	local hit = base and base:FindFirstChild("Hit")
	if not (base and knob and hit and hit:IsA("GuiButton")) then
		warn("[InGameHud.Joystick] MobileJoystick Base/Knob/Hit missing; joystick disabled")
		return
	end

	hit.InputBegan:Connect(function(io)
		if not active then return end
		if io.UserInputType == Enum.UserInputType.Touch then
			dragging = io
			updateFrom(io.Position.X)
		elseif io.UserInputType == Enum.UserInputType.MouseButton1 then
			mouseDrag = true
			updateFrom(io.Position.X)
		end
	end)
	UserInputService.InputChanged:Connect(function(io)
		if not active then return end
		if io.UserInputType == Enum.UserInputType.Touch and dragging and io == dragging then
			updateFrom(io.Position.X)
		elseif mouseDrag and io.UserInputType == Enum.UserInputType.MouseMovement then
			updateFrom(io.Position.X)
		end
	end)
	UserInputService.InputEnded:Connect(function(io)
		if dragging and io == dragging then
			recenter()
		elseif mouseDrag and io.UserInputType == Enum.UserInputType.MouseButton1 then
			recenter()
		end
	end)
	recenter()
end

-- TouchControls flips this when the steer mode / kart presence / device changes.
function Joystick.setActive(on: boolean)
	active = on
	if frame then
		frame.Visible = on
	end
	if not on then
		recenter()
	end
end

return Joystick
