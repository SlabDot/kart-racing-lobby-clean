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
local StarterGui = game:GetService("StarterGui")
local UserInputService = game:GetService("UserInputService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Types = Import("Scripts/Kart/Types")
local RuntimeToggles = require(script.Parent:WaitForChild("RuntimeToggles"))
local Keybinds = Import("Keybinds")
local DebugFlags = Import("Scripts/Kart/Util/DebugFlags")
local Zones = Import("Scripts/Zones")

local InputGather = {}

-- Touch source merged into snapshot() on top of the keyboard; MobileHud writes
-- these. Ignored unless `active`. Plain public state (no require back) to avoid a cycle.
InputGather.touch = {
	active = false,
	steer = 0, -- -1 / 0 / +1
	throttle = false,
	brake = false,
	drift = false,
	slow = false,
}

InputGather.coinDeltaCallback = nil :: ((number) -> ())?
InputGather.unstuckCallback = nil :: (() -> ())?

-- Race start-line gate (RoundService via KartDriveEnable). While false the kart is
-- pinned: forced handbrake at 0, steer zeroed, but THROTTLE passes through so holding
-- W is a burnout winding up state.revCharge. At GO the forced brake releases and the
-- falling edge launches a held-W player (kick + boost in Tick.luau) sized by rev time.
InputGather.driveEnabled = true

-- The kart that has claimed the brake key as a hop (SkateHop), or nil. Truthy = suppress `slow`, or
-- every ollie yanks the handbrake too. Holding the KART rather than a boolean is what lets a kart
-- swap release the claim safely; see SkateHop.detach.
InputGather.slowIsHop = nil :: Model?

local function fireCoin(delta: number)
	local cb = InputGather.coinDeltaCallback
	if cb then cb(delta) end
end

local function fireUnstuck()
	local cb = InputGather.unstuckCallback
	if cb then cb() end
end

-- Lets MobileHud buttons fire the same unstuck path as the V key.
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
			print(string.format("[KartDebug] InputBegan kc=%s gpe=%s",
				tostring(kc), tostring(gpe)))
		end
		if gpe then return end
		-- The held drive actions are polled in snapshot(), so only the edge-triggered ones bind here.
		if Keybinds.matches("unstuck", input) then fireUnstuck()
		elseif kc == Enum.KeyCode.One then fireCoin(-1)
		elseif kc == Enum.KeyCode.Two then fireCoin(1)
		elseif kc == Enum.KeyCode.H then
			-- Toggle the welded _hitboxViz part on your own kart (OwnKartView reads the
			-- flag; remotes/bots ignore it). Green ForceField box = the contact OBB.
			local now = workspace:GetAttribute("Kart_HitboxViz") == true
			local nextVal = not now
			workspace:SetAttribute("Kart_HitboxViz", nextVal)
			print(string.format("[KartDebug] H pressed -- Hitbox viz %s",
				if nextVal then "ON" else "OFF"))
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
			print(string.format("[KartDebug] P pressed -- Ground-Y debug %s (workspace.Kart_GroundY=%s)",
				if nextVal then "ON" else "OFF",
				tostring(nextVal)))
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
	if showroomOpen() then
		return { tick = 0, steer = 0, throttle = false, brake = false, drift = false, slow = true }
	end
	-- Start-line freeze (see driveEnabled): handbrake forced on, steer zeroed, but
	-- throttle read live so W winds the rocket-start rev; drift/brake suppressed.
	if not InputGather.driveEnabled then
		local throttleHeld = Keybinds.isDown("throttle")
			or (InputGather.touch.active and InputGather.touch.throttle)
		return {
			tick = 0,
			steer = 0,
			throttle = throttleHeld,
			brake = false,
			drift = false,
			slow = true,
		}
	end
	-- Every action is POLLED, never event-latched: cheap keyboards / focus-loss can drop an
	-- InputEnded and strand a key true forever, and with shift-lock the Shift press arrives
	-- gameProcessed=true, so an event-driven drift would never fire for those players.
	local steerLeft = Keybinds.isDown("steerLeft")
	local steerRight = Keybinds.isDown("steerRight")
	local throttle = Keybinds.isDown("throttle")
	local brake = Keybinds.isDown("brake")
	local drift = Keybinds.isDown("drift")
	-- `slow` is the brake pedal, priority over throttle (see Integrator); held with throttle at a
	-- standstill is a burnout. Field name kept for back-compat with the Input struct.
	-- SkateHop takes the key over on the skateboard, which has no handbrake to give up. S still brakes.
	local slow = (not InputGather.slowIsHop) and Keybinds.isDown("slow")

	local steer = 0
	if steerLeft then steer = steer - 1 end
	if steerRight then steer = steer + 1 end

	-- Merge the touch source on top of the keyboard; no-op unless touch.active.
	local t = InputGather.touch
	if t.active then
		steer = math.clamp(steer + t.steer, -1, 1)
		throttle = throttle or t.throttle
		brake = brake or t.brake
		drift = drift or t.drift
		slow = slow or t.slow
	end

	return {
		tick = 0,
		steer = steer,
		throttle = throttle,
		brake = brake,
		drift = drift,
		slow = slow,
	}
end

return InputGather
