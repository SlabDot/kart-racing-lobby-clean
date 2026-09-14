--!strict
--@title: InputGather
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Reads UserInputService into the kart Input struct. Which input drives which action is
	Keybinds/KeybindConfig's job (rebindable in Settings > Controls); this polls actions and merges
	the touch source. startListening() wires UIS once; snapshot() returns current input. steer stays
	raw -1/0/+1 (sim locks driftDir on rising edge).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local StarterGui = game:GetService("StarterGui")
local UserInputService = game:GetService("UserInputService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Types = Import("Scripts/Kart/Types")
local RuntimeToggles = require(script.Parent:WaitForChild("RuntimeToggles"))
local Keybinds = Import("Keybinds")
local InputMode = Import("InputMode")
local DebugFlags = Import("Scripts/Kart/Util/DebugFlags")
local Zones = Import("Scripts/Zones")
local Log = Import("Scripts/Log")

-- The viz/freeze/coin hotkeys below exist for building the kart, and a live player pressing one gets a
-- broken-looking game (or a notification about an internal flag). They are bound in Studio only.
local STUDIO = RunService:IsStudio()

local InputGather = {}

-- Touch source merged into snapshot() on top of the keyboard; MobileHud writes
-- these. Ignored unless `active`. Plain public state (no require back) to avoid a cycle.
InputGather.touch = {
	active = false,
	steer = 0, -- -1 / 0 / +1
	throttle = false,
	throttleAmount = 0, -- the stick's analog share of `throttle`
	-- The Gas BUTTON, kept apart from `throttle` (which the stick writes every frame it moves). One
	-- field for both meant whichever wrote last won, so a pad carrying a gas pedal AND a two-axis stick
	-- had the stick wipe the button between presses.
	throttleBtn = false,
	brake = false,
	drift = false,
	slow = false,
	stickPedals = false, -- throttle/brake come off the joystick's Y axis, not the Gas/Brake buttons
}

-- TOUCH ONLY, and only with the button pad. Gas and Drift are separate on-screen buttons, so starting
-- a drift means lifting the thumb off the gas — and the sim coasts down the tick throttle drops, which
-- made drifting on a phone cost speed no matter how you did it. Hold the released touch throttle for
-- this long instead. A deliberate slow-down (brake or handbrake, from either source) cuts it
-- immediately, and touch.stickPedals (two-axis joystick) opts out: there the thumb stays on the gas.
-- Long enough for the thumb to cross the pad, not long enough to be a lift-off the player can feel: a
-- full second of phantom throttle is the thing that reads as the brake being ignored.
local TOUCH_THROTTLE_GRACE = 0.25
local touchThrottleUntil = 0

-- A client-side driver (the post-wreck auto-drive): returns the input to sim, or nil to hand back to the keys.
InputGather.autopilot = nil :: (() -> Types.Input?)?

-- The left stick STEERS AND NOTHING ELSE, which is how every console racer does it -- the triggers are
-- the pedals. It cannot be a Keybind (a thumbstick is an axis; Keybinds.isDown answers about buttons),
-- so it is merged in snapshot() the same way the touch source is. Analog, because the sim reads steer
-- as a CONTINUOUS number: a rate multiplier with 0.1 thresholds, not a flag.
InputGather.padSteer = 0

-- Below this the stick reads as centred (sticks rest off-zero and wear looser with age); above it the
-- remaining travel is rescaled to the full 0..1 so the deadzone doesn't cost the player any range.
local STICK_DEADZONE = 0.18

local function applyDeadzone(x: number): number
	local mag = math.abs(x)
	if mag <= STICK_DEADZONE then
		return 0
	end
	return math.sign(x) * math.min((mag - STICK_DEADZONE) / (1 - STICK_DEADZONE), 1)
end

InputGather.coinDeltaCallback = nil :: ((number) -> ())?
InputGather.unstuckCallback = nil :: (() -> ())?

-- Race start-line gate (RoundService via KartDriveEnable). While false the kart is
-- pinned: forced handbrake at 0, steer zeroed, but THROTTLE passes through so holding
-- W is a burnout winding up state.revCharge. At GO the forced brake releases and the
-- falling edge launches a held-W player (kick + boost in Tick.luau) sized by rev time.
InputGather.driveEnabled = true

-- A full-screen picker owns the player: the post-vote Selection screen and the training ability
-- switcher both leave you sitting in a kart you can still drive and cast from while you choose, which
-- means the race can effectively start before anybody has a loadout. Distinct from `driveEnabled` (the
-- start-line gate) because the two nest -- and because THIS one takes the throttle too, where the
-- start-line freeze deliberately passes it through to wind up the rocket start.
--
-- Client-side only. The server does not yet refuse a cast from a player who has not locked in, so this
-- is the honest UI, not an enforcement boundary.
InputGather.uiLocked = false

local function fireCoin(delta: number)
	local cb = InputGather.coinDeltaCallback
	if cb then cb(delta) end
end

local function fireUnstuck()
	local cb = InputGather.unstuckCallback
	if cb then cb() end
end

-- Lets MobileHud buttons fire the same unstuck path as the unstuck key.
function InputGather.requestUnstuck()
	fireUnstuck()
end

-- Look-behind is a visual driver-side peek read by KartCamera, NOT part of the
-- simmed Input struct, so it polls here rather than living on snapshot().
InputGather.touch.lookBehind = false
function InputGather.isLookBehindHeld(): boolean
	-- Not while a panel is up. This is POLLED off the raw input state, so a mouse button bound to it
	-- fires on every click — including clicks meant for the menu you have open, which turned the camera
	-- round every time you pressed a button in Settings. Lazy require (cached) to avoid a hard
	-- dependency from kart input onto the menu layer.
	local ok, menus = pcall(Import, "MenuManager")
	if ok and menus and menus.groupOpen("panel") then
		return false
	end
	return Keybinds.isDown("lookBehind")
		or (InputGather.touch.active and InputGather.touch.lookBehind == true)
end

function InputGather.startListening()
	UserInputService.InputBegan:Connect(function(input, gpe)
		local kc = input.KeyCode
		-- Debug-toggle keys are traced BEFORE the gpe early-return, so `workspace.Kart_INPUT_LOG`
		-- shows when Roblox silently drops one (chat focused, another UI swallowed it).
		if DebugFlags.read("INPUT_LOG")
			and (kc == Enum.KeyCode.P
				or kc == Enum.KeyCode.F7
				or kc == Enum.KeyCode.J
				or kc == Enum.KeyCode.F2)
		then
			Log.printf("[KartDebug] InputBegan kc=%s gpe=%s",
				tostring(kc), tostring(gpe))
		end
		if gpe then return end
		-- The held drive actions are polled in snapshot(), so only the edge-triggered ones bind here.
		if Keybinds.matches("unstuck", input) then fireUnstuck() return end
		if Keybinds.matches("cameraView", input) then
			-- Not while a panel is up: MMB is a real bind here, and a saved preference flipping under a
			-- middle-click aimed at a menu is not something the player can see happen. Lazy requires
			-- (both cached) -- KartCamera requires this module, so neither can sit at the top.
			local okMenus, menus = pcall(Import, "MenuManager")
			if okMenus and menus and menus.groupOpen("panel") then return end
			local okCam, cam = pcall(Import, "KartCamera")
			if okCam and cam then cam.toggleView() end
			return
		end
		if not STUDIO then return end
		if kc == Enum.KeyCode.One then fireCoin(-1)
		elseif kc == Enum.KeyCode.Two then fireCoin(1)
		elseif kc == Enum.KeyCode.H then
			-- Toggle the welded _hitboxViz part on your own kart (OwnKartView reads the
			-- flag; remotes/bots ignore it). Green ForceField box = the contact OBB.
			local now = workspace:GetAttribute("Kart_HitboxViz") == true
			local nextVal = not now
			workspace:SetAttribute("Kart_HitboxViz", nextVal)
			Log.printf("[KartDebug] H pressed -- Hitbox viz %s",
				if nextVal then "ON" else "OFF")
			pcall(function()
				StarterGui:SetCore("SendNotification", {
					Title = "Kart hitbox viz",
					Text = if nextVal then "ON (H to toggle)" else "OFF",
					Duration = 2,
				})
			end)
		elseif kc == Enum.KeyCode.P then
			-- Toggle the Ground-Y debug panel. Bound to P, not F-keys, which Studio/
			-- laptops often swallow behind Play or an Fn-lock.
			local now = workspace:GetAttribute("Kart_GroundY") == true
			local nextVal = not now
			workspace:SetAttribute("Kart_GroundY", nextVal)
			Log.printf("[KartDebug] P pressed -- Ground-Y debug %s (workspace.Kart_GroundY=%s)",
				if nextVal then "ON" else "OFF",
				tostring(nextVal))
			pcall(function()
				StarterGui:SetCore("SendNotification", {
					Title = "Ground-Y debug",
					Text = if nextVal then "ON (P to toggle)" else "OFF",
					Duration = 2,
				})
			end)
		elseif kc == Enum.KeyCode.J then
			-- Toggle the kart debug viz (3D arrows + contact spheres) via Kart_Viz. On J, not X:
			-- X closes the top open menu now, so it would shut the Stats panel this just opened.
			local now = workspace:GetAttribute("Kart_Viz") == true
			local nextOn = not now
			workspace:SetAttribute("Kart_Viz", nextOn)
			-- Also open/close the Stats panel so J is a single debug-on key. Lazy
			-- require (cached) so InputGather doesn't hard-depend on MenuManager.
			pcall(function()
				local MenuManager = Import("MenuManager")
				if nextOn then
					MenuManager.open("Stats")
				else
					MenuManager.close("Stats")
				end
			end)
			pcall(function()
				StarterGui:SetCore("SendNotification", {
					Title = "Kart debug viz",
					Text = if nextOn then "ON (J to toggle)" else "OFF",
					Duration = 2,
				})
			end)
		elseif kc == Enum.KeyCode.F2 then
			-- Start a timed freeze; OwnKartView's next tick populates positions via tickFreeze.
			if not RuntimeToggles.FreezeClient then
				RuntimeToggles.beginFreeze(nil, nil, nil)
				pcall(function()
					StarterGui:SetCore("SendNotification", {
						Title = "Client FROZEN",
						Text = string.format("Frozen for %d frames (~%dms). Check output console.",
							RuntimeToggles.FreezeDurationFrames,
							math.floor(RuntimeToggles.FreezeDurationFrames * 1000 / 60)),
						Duration = 2,
					})
				end)
			end
		end
	end)

	UserInputService.InputChanged:Connect(function(input)
		if input.KeyCode == Enum.KeyCode.Thumbstick1 then
			-- X only. Y is deliberately ignored: the triggers are the pedals, and a stick pushed into a
			-- corner is well past any sane deadzone on BOTH axes — so reading Y here made a hard turn
			-- also read as throttle.
			InputGather.padSteer = applyDeadzone(input.Position.X)
		end
	end)
	-- A pad unplugged (or the window losing focus) mid-corner never sends a centring frame, which would
	-- leave the kart steering into a wall for the rest of the race.
	local function centreStick()
		InputGather.padSteer = 0
	end
	UserInputService.GamepadDisconnected:Connect(centreStick)
	UserInputService.WindowFocusReleased:Connect(centreStick)
end

-- The showroom is reachable from the training area (M) and the player keeps their kart under it, so
-- without this you drive around behind the podium — and out of the training pad, which is how a garage
-- ends up in a zone it was never opened in. MenuManager's freeze only stands the CHARACTER down; a
-- seated driver isn't using those controls.
-- Read off the replicated attribute rather than the garage controller: kart input must not take a
-- dependency on the lobby UI layer.
local function showroomOpen(): boolean
	local lp = Players.LocalPlayer
	return lp ~= nil and lp:GetAttribute(Zones.GARAGE_ATTR) == true
end

function InputGather.snapshot(): Types.Input
	-- Parked: handbrake on, everything else dead. Same shape for both, but they are different states —
	-- one is "you are in the garage", the other "you have not chosen a loadout yet".
	if showroomOpen() or InputGather.uiLocked then
		return { tick = 0, steer = 0, throttle = false, brake = false, drift = false, slow = true }
	end
	-- Start-line freeze (see driveEnabled): handbrake forced on, steer zeroed, but
	-- throttle read live so W winds the rocket-start rev; drift/brake suppressed.
	if not InputGather.driveEnabled then
		local throttleHeld = Keybinds.isDown("throttle")
			or (InputGather.touch.active and (InputGather.touch.throttle or InputGather.touch.throttleBtn))
		return {
			tick = 0,
			steer = 0,
			throttle = throttleHeld,
			brake = false,
			drift = false,
			slow = true,
		}
	end
	local autopilot = InputGather.autopilot
	if autopilot then
		local driven = autopilot()
		if driven then
			return driven
		end
	end
	-- Every action is POLLED, never event-latched: cheap keyboards / focus-loss can drop an
	-- InputEnded and strand a key true forever, and with shift-lock the Shift press arrives
	-- gameProcessed=true, so an event-driven drift would never fire for those players.
	local steerLeft = Keybinds.isDown("steerLeft")
	local steerRight = Keybinds.isDown("steerRight")
	local throttle = Keybinds.isDown("throttle")
	-- Reverse. On a pad this is the SAME left trigger as `slow` below (see KeybindConfig), so holding L2
	-- brakes and reverses in one motion, the way a console racer does — no separate reverse button.
	local brake = Keybinds.isDown("brake")
	local drift = Keybinds.isDown("drift")
	-- `slow` is the brake pedal, priority over throttle (see Integrator); held with throttle at a
	-- standstill is a burnout. Field name kept for back-compat with the Input struct.
	local slow = Keybinds.isDown("slow")

	local steer = 0
	if steerLeft then steer = steer - 1 end
	if steerRight then steer = steer + 1 end
	-- Stick only when the D-pad/keys are idle: a held key is a deliberate full-lock and must not be
	-- watered down by a stick resting a little off centre.
	if steer == 0 then
		steer = InputGather.padSteer
	end

	-- Merge the touch source on top of the keyboard; no-op unless touch.active.
	local t = InputGather.touch
	local throttleAmount: number? = nil
	if t.active then
		-- A held drift is full gas on the stick: sideways no longer throttles, and a coasting slide gets no boost.
		local stickDrift = t.stickPedals and t.drift and not t.brake
		local touchThrottle = t.throttle or t.throttleBtn or stickDrift
		if t.stickPedals and t.throttle and not (throttle or t.throttleBtn or t.drift) then
			throttleAmount = t.throttleAmount
		end
		steer = math.clamp(steer + t.steer, -1, 1)
		throttle = throttle or touchThrottle
		brake = brake or t.brake
		drift = drift or t.drift
		slow = slow or t.slow

		local now = os.clock()
		if t.stickPedals then
			touchThrottleUntil = 0
		elseif touchThrottle then
			touchThrottleUntil = now + TOUCH_THROTTLE_GRACE
		elseif brake or slow then
			touchThrottleUntil = 0
		end
		throttle = throttle or now < touchThrottleUntil
	else
		touchThrottleUntil = 0
	end

	return {
		tick = 0,
		steer = steer,
		throttle = throttle,
		throttleAmount = throttleAmount,
		keyboardSteer = InputMode.isKeyboard(),
		brake = brake,
		drift = drift,
		slow = slow,
	}
end

return InputGather
