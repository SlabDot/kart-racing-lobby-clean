--!strict
--@title: Haptics
--[[@description:
	Gamepad rumble, in the same shape as CameraShake: two channels that DECAY rather than fire and
	forget. `heavy` is the Large motor (the low thump of an impact), `sharp` is the Small one (the
	high tick of a cue). Nothing here is held down — if the pad is buzzing, something just happened.

	The decay is the whole point. SetMotor sets a LEVEL that persists until it is set again, so a
	naive "pulse" leaves the controller running forever; every write here is paired with a ramp to
	zero and a hard stop on every way out (device swap, unplug, focus loss, leaving the kart).

	Roblox exposes only Large and Small. The trigger motors (Xbox impulse triggers) report
	unsupported, and DualSense ADAPTIVE TRIGGER RESISTANCE has no API at all — see docs/haptics.md.
]]

local HapticService = game:GetService("HapticService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local InputMode = require(script.Parent:WaitForChild("InputMode"))
local Log = require(game:GetService("ReplicatedStorage"):WaitForChild("Scripts"):WaitForChild("Log"))

local Haptics = {}

local player = Players.LocalPlayer

-- One dial over every rumble, mirroring CameraShake.MASTER, for when the whole thing needs to come
-- down without re-balancing each feeder against the others.
local MASTER = 1.0

-- Heavy outlasts sharp: a thump has weight, a tick is punctuation. Both are shorter than the camera
-- shake they ride with — rumble reads as "still happening" far longer than a lens wobble does, so
-- matching CameraShake's decay would feel like the pad is lagging the picture.
local HEAVY_DECAY = 4.0 -- ~0.25s from full
local SHARP_DECAY = 7.0 -- ~0.14s from full

-- An impact is mostly low-end with a little bite on top, which is what separates a crash from a buzz.
local IMPACT_SHARP = 0.35

-- Below this the motor is off. Real motors have a stall floor anyway, so tiny values are current
-- draw and coil whine rather than sensation.
local FLOOR = 0.03
-- Motor writes are quantised: SetMotor crosses into the engine, and a hardware motor cannot resolve
-- 1/1000 of its range, so a write per frame per channel is spent on nothing.
local STEP = 0.05

local heavy = 0
local sharp = 0
-- Held levels by source id (wall scrape, off-road, revving). Separate from the decaying channels
-- because these are STATES, not events: they last exactly as long as the thing causing them, so they
-- must not decay out from under a player who is still grinding the wall.
--
-- Combined with MAX, never a sum: two quiet sources adding up to a loud one is how a pad ends up
-- buzzing flat-out on a bumpy off-road corner, and at that point it stops telling you anything.
local sustains: { [string]: { heavy: number, sharp: number } } = {}
local conn: RBXScriptConnection? = nil
local lastHeavy = -1
local lastSharp = -1

-- Which pad to buzz. Gamepad1 is the usual answer but NOT a safe assumption: a pad can enumerate into
-- a higher slot (a second controller connected first, a reconnect after sleep), and SetMotor aimed at
-- an empty slot fails silently — the single most likely way for all of this to do nothing at all.
-- So: the last gamepad to actually send input, falling back to whatever is genuinely connected.
local activePad = Enum.UserInputType.Gamepad1
-- Per-pad verdict from the write-and-read-back probe: true = motor really moves, false = accepts the
-- write and swallows it. nil = not probed yet. Cleared on reconnect, since the pad may come back over
-- a different protocol (rewired, or a remapper started in between).
local warnedPads: { [Enum.UserInputType]: boolean } = {}

local function resolvePad(): Enum.UserInputType?
	local connected = UserInputService:GetConnectedGamepads()
	for _, pad in connected do
		if pad == activePad then
			return activePad -- still plugged in; keep the one the player is actually holding
		end
	end
	local first = connected[1]
	if first then
		activePad = first
	end
	return first
end

local function enabled(): boolean
	-- The setting is opt-OUT: absent means on, so rumble works before any settings row exists for it.
	if player:GetAttribute("Setting_Vibration") == false then
		return false
	end
	-- Deliberately NOT gated on InputMode.isGamepad(). That asks "was the last input from a pad", which
	-- goes false the moment a player nudges the mouse — and then a crash two seconds later is silent for
	-- someone holding a controller the whole time. A CONNECTED pad is the real question; rumbling one
	-- that is sitting idle costs nothing, and with no pad the write cannot land anyway.
	local pad = resolvePad()
	if not pad then
		return false
	end
	local ok, supported = pcall(function()
		return HapticService:IsVibrationSupported(pad)
	end)
	-- Checked ONCE per pad, not per impact: the answer cannot change until the hardware does, and this
	-- runs from every collision. The write-and-read-back is the only test that catches the case that
	-- actually bites — a pad that reports full support and silently swallows every write.
	if warnedPads[pad] == nil then
		local live = false
		pcall(function()
			HapticService:SetMotor(pad, Enum.VibrationMotor.Large, 1)
			live = HapticService:GetMotor(pad, Enum.VibrationMotor.Large) > 0
			HapticService:SetMotor(pad, Enum.VibrationMotor.Large, 0)
		end)
		warnedPads[pad] = live
		if not live then
			warn(string.format(
				"[Haptics] %s accepts SetMotor but reads back 0 — rumble is DEAD for this pad "
					.. "(reportsSupported=%s). On PC this is normally a PlayStation controller: Roblox "
					.. "drives rumble over XInput and a DualSense is DirectInput unless DS4Windows or "
					.. "Steam Input remaps it. An Xbox pad, or a real console, will buzz.",
				pad.Name, tostring(ok and supported)))
		else
			Log.printf("[Haptics] %s motor live — rumble enabled", pad.Name)
		end
	end
	return warnedPads[pad] == true
end

-- Fire a short pulse on demand, so "is the rumble working" is answerable without crashing a kart into
-- a wall to find out. Returns what it found, for the same reason.
function Haptics.selfTest(): string
	local connected = UserInputService:GetConnectedGamepads()
	local slots = {}
	for _, p in connected do
		table.insert(slots, p.Name)
	end
	local pad = resolvePad()
	if not pad then
		return `no gamepad connected (GamepadEnabled={UserInputService.GamepadEnabled})`
	end
	local ok, supported = pcall(function()
		return HapticService:IsVibrationSupported(pad)
	end)
	local setting = player:GetAttribute("Setting_Vibration")

	-- IsVibrationSupported IS NOT PROOF. A DualSense on PC reports true for the pad and both motors,
	-- accepts SetMotor without erroring, and still does not move: Roblox drives rumble over XInput and
	-- a PlayStation pad is DirectInput unless DS4Windows/Steam Input remaps it. The only honest test is
	-- to write a value and read it back — a real motor holds it, a phantom one reads 0.
	local readback = 0
	pcall(function()
		HapticService:SetMotor(pad, Enum.VibrationMotor.Large, 1)
		readback = HapticService:GetMotor(pad, Enum.VibrationMotor.Large)
		HapticService:SetMotor(pad, Enum.VibrationMotor.Large, 0)
	end)

	return string.format(
		"pad=%s connected=[%s] reportsSupported=%s writeReadback=%s mode=%s Setting_Vibration=%s -> %s",
		pad.Name, table.concat(slots, ","), tostring(ok and supported), tostring(readback),
		InputMode.get(), tostring(if setting == nil then "unset/on" else setting),
		if readback > 0
			then "MOTOR LIVE"
			else "MOTOR DEAD (pad is not XInput — try DS4Windows/Steam Input, an Xbox pad, or a console)")
end

local function write(motor: Enum.VibrationMotor, value: number)
	pcall(function()
		HapticService:SetMotor(activePad, motor, value)
	end)
end

-- Declared after `write` so stop() can use it: zeroing only the CURRENT pad leaves a motor running on
-- one the player just unplugged or switched away from.
local function writeAll(motor: Enum.VibrationMotor)
	for _, pad in UserInputService:GetConnectedGamepads() do
		pcall(function()
			HapticService:SetMotor(pad, motor, 0)
		end)
	end
end

-- Always safe to call, and called from every teardown path. Writes zero even when `enabled()` is
-- false: the reason it went false is usually the reason we must stop (device swapped away, setting
-- switched off mid-buzz), and a motor left running has no other way back down.
function Haptics.stop()
	heavy, sharp = 0, 0
	table.clear(sustains)
	if lastHeavy ~= 0 or lastSharp ~= 0 then
		lastHeavy, lastSharp = 0, 0
		-- Every connected pad, not just the active one: stop() is called precisely when the active pad
		-- is changing or going away, and the one left buzzing would be the one we no longer point at.
		writeAll(Enum.VibrationMotor.Large)
		writeAll(Enum.VibrationMotor.Small)
	end
	if conn then
		conn:Disconnect()
		conn = nil
	end
end

local function step(dt: number)
	dt = math.clamp(dt, 0, 1 / 15)
	heavy = math.max(0, heavy - HEAVY_DECAY * dt)
	sharp = math.max(0, sharp - SHARP_DECAY * dt)

	-- Events sit ON TOP of states: a crash while grinding a wall has to punch through the grind, and
	-- taking the max means it does without the two summing into a flat buzz.
	local outHeavy, outSharp = heavy, sharp
	local held = false
	for _, s in sustains do
		held = true
		outHeavy = math.max(outHeavy, s.heavy)
		outSharp = math.max(outSharp, s.sharp)
	end

	local h = if outHeavy < FLOOR then 0 else math.round(outHeavy / STEP) * STEP
	local s = if outSharp < FLOOR then 0 else math.round(outSharp / STEP) * STEP
	if h ~= lastHeavy then
		lastHeavy = h
		write(Enum.VibrationMotor.Large, h)
	end
	if s ~= lastSharp then
		lastSharp = s
		write(Enum.VibrationMotor.Small, s)
	end

	-- Only idle out when nothing is DECAYING and nothing is HELD, or a sustain would stop being
	-- written the moment the last event faded.
	if heavy <= 0 and sharp <= 0 and not held then
		Haptics.stop() -- drop the per-frame cost entirely rather than ticking two zeroes forever
	end
end

-- Only runs while something is actually decaying.
local function ensureStepping()
	if conn then
		return
	end
	conn = RunService.Heartbeat:Connect(step)
end

-- PUBLIC -------------------------------------------------------------------

-- `amount` is 0..1, the same scale CameraShake.impulse takes — feeders can pass the value they
-- already computed for the shake instead of inventing a second curve.
function Haptics.impulse(amount: number)
	if amount ~= amount or amount <= 0 or not enabled() then
		return
	end
	amount = math.clamp(amount * MASTER, 0, 1)
	heavy = math.max(heavy, amount)
	sharp = math.max(sharp, amount * IMPACT_SHARP)
	ensureStepping()
end

-- Small motor only: a UI-ish cue with no weight behind it (a countdown beat, a pickup).
function Haptics.tick(amount: number)
	if amount ~= amount or amount <= 0 or not enabled() then
		return
	end
	sharp = math.max(sharp, math.clamp(amount * MASTER, 0, 1))
	ensureStepping()
end

-- A HELD level from one named source, for a state rather than an event: grinding a wall, sitting on
-- grass, winding up the start-line rev. Call with 0,0 (or clear) the moment the state ends — nothing
-- decays a sustain out for you, which is exactly the point.
function Haptics.sustain(id: string, heavyLevel: number, sharpLevel: number?)
	local h = math.clamp((heavyLevel or 0) * MASTER, 0, 1)
	local s = math.clamp((sharpLevel or 0) * MASTER, 0, 1)
	if (h <= 0 and s <= 0) or not enabled() then
		sustains[id] = nil
		return
	end
	local entry = sustains[id]
	if entry then
		entry.heavy, entry.sharp = h, s
	else
		sustains[id] = { heavy = h, sharp = s }
	end
	ensureStepping()
end

function Haptics.clearSustain(id: string)
	sustains[id] = nil
end

UserInputService.LastInputTypeChanged:Connect(function(last)
	if string.sub(last.Name, 1, 7) == "Gamepad" then
		activePad = last
	end
end)

-- RECONNECT. A pad that comes back can land in a DIFFERENT slot than it left, so the old activePad is
-- stale and every SetMotor after it would go to an empty slot and fail silently. Re-resolve on the
-- spot rather than waiting for the player to press something.
UserInputService.GamepadConnected:Connect(function(pad)
	activePad = pad
	warnedPads[pad] = nil -- re-probe: it may be back over a protocol that actually rumbles
	local resolved = resolvePad()
	Log.printf("[Haptics] gamepad connected: %s (resolved=%s) — motor re-probed on next event",
		pad.Name, tostring(resolved and resolved.Name))
end)

-- Every way the pad can stop being ours. A motor is hardware state: it does not reset itself when the
-- script stops caring, so an unplugged-mid-crash controller would sit buzzing on the desk.
UserInputService.GamepadDisconnected:Connect(function(pad)
	Log.printf("[Haptics] gamepad disconnected: %s", pad.Name)
	Haptics.stop()
end)
UserInputService.WindowFocusReleased:Connect(Haptics.stop)
InputMode.changed(function()
	if not InputMode.isGamepad() then
		Haptics.stop()
	end
end)
player:GetAttributeChangedSignal("Setting_Vibration"):Connect(function()
	if not enabled() then
		Haptics.stop()
	end
end)

return Haptics
