--@title: InGameHud.Joystick
--[[@description:
	The analog steering joystick (SharedUI.MobileJoystick). Drag the knob left/right; steer =
	clamp(dxFromCentre / radius, -1, 1) fed into InputGather.touch.steer, which the sim eases toward
	(state.steerSmoothed), so a half-tilt is a half turn.
	Two-axis mode (setActive(on, true)) also drives the pedals off Y: pushed up is throttle, centred
	coasts, pulled down brakes/reverses — so the whole kart is one thumb and only Drift stays a button.
	The sim's throttle is a FLAG, not a pedal, so Y is three zones rather than a continuous power curve.
	TouchControls owns which mode is active; this just drives the widget.
	Joystick.demo(direction) rides a ghost knob out of the centre on a loop — the tutorial's cue for an
	action the stick swallowed, where there is no button to point at and no key to draw.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local InputGather = Import("InputGather")
local UIAnim = Import("UIAnim")
local spr = Import("spr")
local DebugFlags = Import("Scripts/Kart/Util/DebugFlags")
local Log = Import("Scripts/Log")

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
-- Floating mode (MobileAssist scheme "custom"): the stick is grabbed anywhere in the lower-left of the
-- screen and jumps under the thumb, instead of the thumb having to find the authored base. `home` is
-- the authored spot it returns to on release, captured before we ever move it.
local floating = false
local grabZone: TextButton? = nil
local home: { pos: UDim2, anchor: Vector2 }? = nil
-- Where this drag's centre IS, captured at touch-down. A floating grab moves the frame, and
-- AbsolutePosition only catches up at the next layout pass -- so reading the base mid-drag measured the
-- first move against the stick's OLD spot and threw a full-lock spike before it settled.
local dragCentre: Vector2? = nil

local DEADZONE = 0.06 -- ignore a sliver around centre so a resting thumb doesn't creep
-- Gas is the stick's UP component only (Roblox's VehicleSeat mapping): full sideways steers and coasts.
-- A held Drift supplies the gas instead (InputGather), or a sideways slide drops under the drift speed gate.
local PEDAL_ENGAGE = 0.22 -- deflection needed to leave the coasting centre
local GAS_ON = 0.2
local GAS_OFF = 0.1 -- lower than GAS_ON so a thumb riding the edge doesn't stutter the engine
local BRAKE_ON = -0.45 -- past coasting: you have to mean it to go backwards
-- >1 softens the centre so a thumb's wobble is a correction, not a swerve; full lock is still full.
-- 1.2, down from 1.35: the softening was doing more than its job -- a half-deflected thumb only asked
-- for 45% of the lock, which reads as a phone that will not turn. Still above 1, so the centre is eased
-- rather than linear and a resting thumb does not steer.
local STEER_EXPO = 1.2
-- 0.8, down from 0.9: full lock inside the pad rather than out at the rim, where a thumb has to stretch
-- to reach it. The two together are what "turns harder for the same thumb" means.
local STEER_FULL = 0.8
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
	dragCentre = nil
	if home and frame then
		frame.Position = home.pos
		frame.AnchorPoint = home.anchor
	end
end

-- Put the BASE's centre under `pos`. The base sits somewhere inside its wrapper, so the wrapper moves
-- by the base's own inset rather than to the touch point itself; without that the stick lands off to
-- one side by however far the art offsets it.
local function floatTo(pos: Vector2)
	local f = frame
	local b = base
	if not (f and b and home) then
		return
	end
	local parent = f.Parent
	-- A ScreenGui has no AbsolutePosition; only a GuiObject wrapper shifts the origin.
	local origin = if parent and parent:IsA("GuiObject") then parent.AbsolutePosition else Vector2.zero
	local inset = (b.AbsolutePosition + b.AbsoluteSize * 0.5) - f.AbsolutePosition
	f.AnchorPoint = Vector2.zero
	f.Position = UDim2.fromOffset(pos.X - origin.X - inset.X, pos.Y - origin.Y - inset.Y)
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

-- (throttle, brake, throttleAmount). Shared with RobloxStick so both sticks drive identically.
function Joystick.pedals(x: number, y: number, wasThrottle: boolean): (boolean, boolean, number)
	local mag = math.min(math.sqrt(x * x + y * y), 1)
	if mag < PEDAL_ENGAGE then
		return false, false, 0
	end
	if y <= BRAKE_ON then
		return false, true, 0
	end
	if y < (if wasThrottle then GAS_OFF else GAS_ON) then
		return false, false, 0
	end
	return true, false, math.min(y, 1)
end

function Joystick.steerCurve(x: number): number
	return math.sign(x) * math.min(math.abs(x) / STEER_FULL, 1) ^ STEER_EXPO
end

local lastStickLog = 0

local function updateFrom(pos: Vector2)
	if not base then return end
	-- SharedUI is IgnoreGuiInset, so AbsolutePosition and a touch's screen position share an origin.
	local centre = dragCentre or (base.AbsolutePosition + base.AbsoluteSize * 0.5)
	local radius = math.max(1, base.AbsoluteSize.X * 0.5)
	local offset = pos - centre
	if not twoAxis then
		offset = Vector2.new(offset.X, 0)
	end
	local len = offset.Magnitude
	if len > radius then
		-- A thumb past the rim drags a floating base along, else pulling back reads full until it is inside again.
		if floating and dragCentre then
			dragCentre = centre + offset * (1 - radius / len)
			floatTo(dragCentre :: Vector2)
		end
		offset *= radius / len
	end
	local frac = offset.X / radius
	local fracY = -offset.Y / radius -- screen Y grows downward

	if twoAxis then
		local t = InputGather.touch
		t.throttle, t.brake, t.throttleAmount = Joystick.pedals(frac, fracY, t.throttle)
	end

	if DebugFlags.read("STICK_LOG") and os.clock() - lastStickLog >= 0.25 then
		lastStickLog = os.clock()
		local t = InputGather.touch
		Log.printf("[Stick] thumb=%.0fpx radius=%.0fpx x=%.2f y=%.2f floating=%s followed=%s twoAxis=%s | gas=%s amount=%.2f brake=%s",
			len, radius, frac, fracY, tostring(floating), tostring(floating and dragCentre ~= nil and len > radius),
			tostring(twoAxis), tostring(t.throttle), t.throttleAmount, tostring(t.brake))
	end

	if knob then
		knob.Position = UDim2.new(0.5 + frac * 0.5, 0, 0.5 - fracY * 0.5, 0)
	end
	local steer = if math.abs(frac) < DEADZONE then 0 else frac
	paintSteer(steer)
	InputGather.touch.steer = Joystick.steerCurve(steer)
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
	home = { pos = frame.Position, anchor = frame.AnchorPoint }

	-- The catcher for floating mode. Lower-left quadrant only, and BELOW every authored control so the
	-- ability bar, the gas pedal and the rest still win the touch that lands on them -- this only ever
	-- picks up the road-facing empty space beside the stick.
	--
	-- ZIndex 0, not 1. Under Sibling behaviour a subtree sorts by its TOP-LEVEL ZIndex, so at 1 this tied
	-- with the authored bottom-centre AbilityBar (also 1) and the tie broke on child order -- which this
	-- zone wins by construction, being added at runtime. The zone reaches x=0.5 and the bar's first card
	-- starts at x~0.37, so on a phone the leftmost ability was unpressable: every tap on it grabbed the
	-- stick instead.
	local zone = Instance.new("TextButton")
	zone.Name = "StickGrabZone"
	zone.AnchorPoint = Vector2.new(0, 1)
	zone.Position = UDim2.fromScale(0, 1)
	zone.Size = UDim2.fromScale(0.5, 0.62)
	zone.BackgroundTransparency = 1
	zone.Text = ""
	zone.Active = false
	zone.Visible = false
	zone.ZIndex = 0
	-- The SCREEN, not the joystick's wrapper: the size below is a fraction of the parent, and a wrapper
	-- only as big as the stick would make the catch area the stick itself. Same ScreenGui, so its
	-- coordinates and a touch position share an origin.
	zone.Parent = frame:FindFirstAncestorWhichIsA("ScreenGui") or frame.Parent
	grabZone = zone
	zone.InputBegan:Connect(function(io)
		if not (active and floating) or dragging or mouseDrag then
			return
		end
		if io.UserInputType == Enum.UserInputType.Touch then
			dragging = io
		elseif io.UserInputType == Enum.UserInputType.MouseButton1 then
			mouseDrag = true
		else
			return
		end
		local at = vec2(io.Position)
		floatTo(at)
		-- The touch point IS the centre for this drag (floatTo just put the base under it), so the very
		-- next move reads correctly without waiting for the layout to settle.
		dragCentre = at
		grab()
	end)

	recenter(true)
end

-- Floating grab, from TouchControls (MobileAssist scheme). Off restores the authored spot immediately
-- rather than at the next release, so a mode change never strands the stick mid-screen.
function Joystick.setFloating(on: boolean)
	floating = on
	if grabZone then
		grabZone.Visible = on
		grabZone.Active = on
	end
	if not on and home and frame then
		frame.Position = home.pos
		frame.AnchorPoint = home.anchor
	end
end

-- The widget itself, for anything that has to POINT at it rather than name a key (the tutorial on a
-- phone). nil unless the stick is actually up.
function Joystick.control(): GuiObject?
	return if active and frame and frame.Visible then frame else nil
end

-- THE STICK MIMING ITSELF. A click cursor sat on a joystick is the wrong instruction twice over: it
-- says tap where the answer is a drag, and it says nothing about WHICH WAY. So a ghost knob rides out
-- of the centre the way the player's thumb should go, over and over, and the shape of that travel is
-- the whole lesson. Same reasoning as KeyHint's caps: a first-timer copies the animation.
local DEMO_OFFSET = { up = Vector2.new(0, -1), down = Vector2.new(0, 1), left = Vector2.new(-1, 0),
	right = Vector2.new(1, 0) }
local DEMO_REACH = 0.42 -- of the base, in scale: past the throttle zone, short of the rim
local DEMO_OUT, DEMO_HOLD, DEMO_BACK, DEMO_REST = 0.45, 0.55, 0.25, 0.4
local DEMO_CYCLE = DEMO_OUT + DEMO_HOLD + DEMO_BACK + DEMO_REST
local DEMO_GHOST = 0.45 -- transparency at full reach; it fades out of the real knob and back into it
-- IT DOES NOT GIVE UP ON THE FIRST TOUCH. A first-timer grabs the stick, wiggles it, lets go — and a
-- demo that ended on that touch leaves them with nothing to copy at the moment they look back down.
-- So the ghost only STANDS ASIDE while a thumb is on the stick (two knobs on one base is noise) and
-- picks the loop back up from centre on release. The window is what ends it.
local DEMO_MIN, DEMO_MAX = 3, 5

-- Direction is a compass word, not an action: this module knows nothing about throttle or steering.
-- Returns a stop function, or nil when there is no stick on screen to demonstrate on.
function Joystick.demo(direction: string, seconds: number?): (() -> ())?
	local dir = DEMO_OFFSET[direction]
	if not (dir and base and knob and Joystick.control()) then
		return nil
	end
	local realKnob = knob :: GuiObject
	-- A CanvasGroup so ONE transparency fades the whole clone, whatever the art inside it is. Fading a
	-- cloned tree property by property means remembering every authored value and putting them all back.
	local ghost = Instance.new("CanvasGroup")
	ghost.Name = "DemoKnob"
	ghost.AnchorPoint = Vector2.new(0.5, 0.5) -- positioned by its centre, like the knob it stands in for
	ghost.Size = realKnob.Size
	ghost.BackgroundTransparency = 1
	ghost.Active = false
	ghost.ZIndex = realKnob.ZIndex + 1
	ghost.Parent = realKnob.Parent

	local art = realKnob:Clone()
	art.Name = "Art"
	art.AnchorPoint = Vector2.new(0.5, 0.5)
	art.Position = UDim2.fromScale(0.5, 0.5)
	art.Size = UDim2.fromScale(1, 1)
	art.Active = false
	for _, d in art:GetDescendants() do
		if d:IsA("GuiButton") then
			d:Destroy()
		end
	end
	art.Parent = ghost

	local started = os.clock()
	local endsAt = started + math.clamp(seconds or DEMO_MIN, DEMO_MIN, DEMO_MAX)
	local cycleFrom = started -- reset on every release, so the loop always restarts from centre
	local conn: RBXScriptConnection? = nil
	local stopped = false
	local function stop()
		if stopped then
			return
		end
		stopped = true
		if conn then
			conn:Disconnect()
			conn = nil
		end
		ghost:Destroy()
	end
	conn = RunService.RenderStepped:Connect(function()
		local now = os.clock()
		if stopped or not Joystick.control() then
			stop()
			return
		end
		if now >= endsAt then
			stop()
			return
		end
		-- A thumb is on the stick: stand aside rather than swing a second knob under it, and be ready to
		-- start the loop over the moment they let go.
		if dragging or mouseDrag then
			ghost.Visible = false
			cycleFrom = now
			return
		end
		ghost.Visible = true
		local c = (now - cycleFrom) % DEMO_CYCLE
		local reach
		if c < DEMO_OUT then
			local p = c / DEMO_OUT
			reach = p * p * (3 - 2 * p)
		elseif c < DEMO_OUT + DEMO_HOLD then
			reach = 1
		elseif c < DEMO_OUT + DEMO_HOLD + DEMO_BACK then
			local p = 1 - (c - DEMO_OUT - DEMO_HOLD) / DEMO_BACK
			reach = p * p * (3 - 2 * p)
		else
			reach = 0
		end
		ghost.Position = UDim2.fromScale(0.5 + dir.X * DEMO_REACH * reach, 0.5 + dir.Y * DEMO_REACH * reach)
		-- Solid where it leaves, faint where it lands: the ghost reads as the knob's own travel rather
		-- than a second knob sitting on the pad.
		ghost.GroupTransparency = DEMO_GHOST * reach
	end)
	return stop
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
