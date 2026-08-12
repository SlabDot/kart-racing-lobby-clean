--@title: InGameHud.Joystick
--[[@description:
	The analog steering joystick (SharedUI.MobileJoystick). Drag the knob left/right; steer =
	clamp(dxFromCentre / radius, -1, 1) fed into InputGather.touch.steer, which the sim eases toward
	(state.steerSmoothed), so a half-tilt is a half turn.
	Two-axis mode (setActive(on, true)) also drives the pedals off Y: pushed up is throttle, centred
	coasts, pulled down brakes/reverses — so the whole kart is one thumb and only Drift stays a button.
	The sim's throttle is a FLAG, not a pedal, so Y is three zones rather than a continuous power curve.
	TouchControls owns which mode is active; this just drives the widget.
]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local InputGather = Import("InputGather")
local UIAnim = Import("UIAnim")
local spr = Import("spr")

local Joystick = {}

local frame: GuiObject?
local base: GuiObject?
local knob: GuiObject?
-- Authored ‹ / › chevrons flanking the base, and the base's own rim. Both were inert: the stick gave
-- no feedback at all beyond the knob sliding, so a half-tilt and a full lock looked identical.
local hintLeft: TextLabel?
local hintRight: TextLabel?
local baseStroke: UIStroke?
local hintRest = 0 -- authored chevron transparency; the lit end of their travel
local strokeRest = 0.72

local active = false -- this is the chosen steer mode right now
local twoAxis = false
local dragging: InputObject? = nil
local mouseDrag = false -- PC testing: mouse has no persistent per-drag InputObject to match

local DEADZONE = 0.06 -- ignore a sliver around centre so a resting thumb doesn't creep
-- Y zones. Wider than the steering deadzone because a thumb sweeping left/right across a stick also
-- rides up and down, and a stray 10% of vertical travel must not cut the gas mid-corner.
local THROTTLE_ON = 0.22
local BRAKE_ON = -0.45 -- past coasting: you have to mean it to go backwards
local CENTRE = UDim2.fromScale(0.5, 0.5)
local RETURN_SPRING = { 0.55, 9 } -- lively enough to read as sprung, damped enough not to wobble
local GRAB_SCALE = 1.12

-- Paint how hard the stick is over. Direct writes, not springs: this tracks a finger that is already
-- moving, and a spring would lag behind the knob it is supposed to be describing. Release springs it
-- back instead (see recenter).
local function paintSteer(frac: number)
	local mag = math.abs(frac)
	if baseStroke then
		-- Rim tightens up as you commit to a turn: full lock reads as a lit ring.
		baseStroke.Transparency = strokeRest - (strokeRest - 0.15) * mag
	end
	if hintLeft then
		hintLeft.TextTransparency = hintRest + (1 - hintRest) * math.clamp(0.35 + frac, 0, 1)
	end
	if hintRight then
		hintRight.TextTransparency = hintRest + (1 - hintRest) * math.clamp(0.35 - frac, 0, 1)
	end
	if base then
		base.Rotation = frac * 5 -- the whole stick leans the way you are steering
	end
end

-- `instant` skips the spring — for a joystick being hidden or first mounted, where there is nothing
-- to watch and a spring would just be running against a blank screen.
local function recenter(instant: boolean?)
	if knob then
		if instant then
			spr.stop(knob, "Position")
			knob.Position = CENTRE
		else
			-- Releasing used to TELEPORT the knob back, which is the one moment a stick should feel
			-- physical. The steer value is zeroed immediately below regardless, so this is pure feel —
			-- the spring never feeds input.
			UIAnim.springTo(knob, { Position = CENTRE }, RETURN_SPRING)
		end
		UIAnim.scaleTo(knob, 1)
	end
	if instant then
		paintSteer(0)
	elseif base then
		-- The lean springs home with the knob; the rim and chevrons just fade out under it.
		UIAnim.springTo(base, { Rotation = 0 }, RETURN_SPRING)
		if baseStroke then UIAnim.springTo(baseStroke, { Transparency = strokeRest }) end
		if hintLeft then UIAnim.springTo(hintLeft, { TextTransparency = hintRest }) end
		if hintRight then UIAnim.springTo(hintRight, { TextTransparency = hintRest }) end
	end
	InputGather.touch.steer = 0
	if twoAxis then
		InputGather.touch.throttle = false
		InputGather.touch.brake = false
	end
	dragging = nil
	mouseDrag = false
end

-- Taking hold: kill any in-flight return spring first, or it keeps writing Position underneath the
-- finger and the knob drifts back while you are still dragging it.
local function grab()
	if knob then
		spr.stop(knob, "Position")
		UIAnim.scaleTo(knob, GRAB_SCALE)
	end
end

local function vec2(p: Vector3): Vector2
	return Vector2.new(p.X, p.Y)
end

local function updateFrom(pos: Vector2)
	if not base then return end
	-- SharedUI is IgnoreGuiInset, so AbsolutePosition and a touch's screen position share an origin.
	local centre = base.AbsolutePosition + base.AbsoluteSize * 0.5
	local radiusX = math.max(1, base.AbsoluteSize.X * 0.5)
	local frac = math.clamp((pos.X - centre.X) / radiusX, -1, 1)
	if math.abs(frac) < DEADZONE then
		frac = 0
	end

	local fracY = 0
	if twoAxis then
		local radiusY = math.max(1, base.AbsoluteSize.Y * 0.5)
		fracY = math.clamp((centre.Y - pos.Y) / radiusY, -1, 1) -- screen Y grows downward
		local t = InputGather.touch
		t.throttle = fracY >= THROTTLE_ON
		t.brake = fracY <= BRAKE_ON
	end

	if knob then
		knob.Position = UDim2.new(0.5 + frac * 0.5, 0, 0.5 - fracY * 0.5, 0)
	end
	paintSteer(frac)
	InputGather.touch.steer = frac
end

function Joystick.mount(ctx: any)
	frame = ctx.find("MobileJoystick") :: GuiObject?
	if not frame then
		return
	end
	base = frame:FindFirstChild("Base") :: GuiObject?
	knob = base and base:FindFirstChild("Knob") :: GuiObject?
	-- The art ships BOTH chevrons named "Hint", so they can't be told apart by name — sort them by
	-- X instead. Authored transparency is the lit end of their travel, captured before we touch it.
	if base then
		baseStroke = base:FindFirstChildOfClass("UIStroke")
		if baseStroke then strokeRest = baseStroke.Transparency end
		for _, c in base:GetChildren() do
			if c:IsA("TextLabel") and c.Name == "Hint" then
				if not hintLeft or c.Position.X.Scale < (hintLeft :: TextLabel).Position.X.Scale then
					hintRight = hintLeft
					hintLeft = c
				else
					hintRight = c
				end
			end
		end
		if hintLeft then hintRest = hintLeft.TextTransparency end
	end
	local hit = base and base:FindFirstChild("Hit")
	if not (base and knob and hit and hit:IsA("GuiButton")) then
		warn("[InGameHud.Joystick] MobileJoystick Base/Knob/Hit missing; joystick disabled")
		return
	end

	hit.InputBegan:Connect(function(io)
		if not active then return end
		if io.UserInputType == Enum.UserInputType.Touch then
			dragging = io
			grab()
			updateFrom(vec2(io.Position))
		elseif io.UserInputType == Enum.UserInputType.MouseButton1 then
			mouseDrag = true
			grab()
			updateFrom(vec2(io.Position))
		end
	end)
	UserInputService.InputChanged:Connect(function(io)
		if not active then return end
		if io.UserInputType == Enum.UserInputType.Touch and dragging and io == dragging then
			updateFrom(vec2(io.Position))
		elseif mouseDrag and io.UserInputType == Enum.UserInputType.MouseMovement then
			updateFrom(vec2(io.Position))
		end
	end)
	UserInputService.InputEnded:Connect(function(io)
		if dragging and io == dragging then
			recenter()
		elseif mouseDrag and io.UserInputType == Enum.UserInputType.MouseButton1 then
			recenter()
		end
	end)
	recenter(true)
end

-- TouchControls flips this when the steer mode / kart presence / device changes.
local lastActive: boolean? = nil
function Joystick.setActive(on: boolean, pedals: boolean?)
	active = on
	local wasTwoAxis = twoAxis
	twoAxis = on and pedals == true
	-- The grace that carries the touch throttle across a thumb-lift belongs to the button pad; here the
	-- thumb never leaves the stick, so it would just delay every lift-off slow-down by a second.
	InputGather.touch.stickPedals = twoAxis
	if wasTwoAxis and not twoAxis then
		InputGather.touch.throttle = false
		InputGather.touch.brake = false
	end
	if frame then
		local changed = lastActive ~= nil and lastActive ~= on
		frame.Visible = on
		-- Slides up with the rest of the pad. Only on a real change: TouchControls re-asserts this on
		-- every kart / device / zone poke, and replaying the entrance each time would twitch the stick.
		if on and changed then
			UIAnim.slideIn(frame, Vector2.new(0, math.max(frame.AbsoluteSize.Y, 80) + 40), { skipFade = true })
		end
	end
	lastActive = on
	if not on then
		recenter(true)
	end
end

return Joystick
