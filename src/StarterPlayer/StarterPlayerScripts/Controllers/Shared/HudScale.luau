--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: HudScale
--[[@description:
	Resolution-independent HUD sizing.

	attach(frame) parents a UIScale driven from the live viewport so a HUD authored at ~1280×800
	shrinks on small screens: clamp(min(vpX/refW, vpY/refH), min, max). Size only -- the frame's
	controller owns where it sits.

		HudScale.attach(myFrame)                 -- defaults: ref 1280×800, clamp [0.65, 1]
		HudScale.attach(myFrame, { min = 0.7 })  -- override

	Plain helper (no Init/Start). See docs/responsive-ui.md.
]]

local Workspace = game:GetService("Workspace")

local InputMode = require(script.Parent:WaitForChild("InputMode"))
local Conns = require(script.Parent:WaitForChild("Conns"))

local HudScale = {}

-- `touch` multiplies the fit on touch HARDWARE, deliberately past `max`: the fit answers "how much of
-- the screen is there", and a phone has plenty of pixels but you are holding it at arm's length, so a
-- widget that is right on a monitor is unreadable at the same fraction of a phone. The overlap cap
-- still applies on top, so a boosted HUD can't grow into its neighbour.
export type Opts = { refW: number?, refH: number?, min: number?, max: number?, group: string?, touch: number? }

-- `group` partitions the overlap cap: a frame only caps against frames on the same one, so the
-- gameplay HUD ("hud") and everything else ("menu") never hold each other back.

-- A frame's geometry with its current multiplier divided back out: the anchor point it grows about
-- (invariant under UIScale) and the size it would have at 1x.
type Rest = { anchor: Vector2, size: Vector2, a: Vector2 }

-- `applied` is the multiplier currently baked into the frame's AbsoluteSize, so any measurement can
-- divide it back out and recover the authored resting rect -- including a NEIGHBOUR's. `geom` is that
-- rect, republished on every update so any OTHER frame in the group can cap itself against this one
-- without re-measuring a layout that has already moved.
type Binding = {
	update: () -> (),
	scale: UIScale,
	applied: number,
	group: string,
	geom: Rest?,
}
local bound: { [GuiObject]: Binding } = {}

-- Every bound frame by scale group. The overlap cap reads THIS rather than a parent's children: the
-- gameplay HUD is spread across containers (the speedometer is MatchUI.KartHUD.Frame, the ability bar
-- is SharedUI.AbilityBar), so a per-parent scan can't see the neighbour a frame actually grows into —
-- which is how those two came to sit on top of each other at max touch boost.
local groupMembers: { [string]: { [GuiObject]: true } } = {}

local function writeBase(scale: UIScale, base: number)
	scale:SetAttribute("_hudBase", base)
	local mult = scale:GetAttribute("_uiAnimMult")
	scale.Scale = base * (if type(mult) == "number" then mult else 1)
end

local function forget(target: GuiObject, binding: Binding)
	local members = groupMembers[binding.group]
	if members then
		members[target] = nil
	end
end

local function claim(target: GuiObject, binding: Binding)
	local prev = bound[target]
	if prev then
		forget(target, prev)
	end
	bound[target] = binding
	local members = groupMembers[binding.group]
	if not members then
		members = {}
		groupMembers[binding.group] = members
	end
	members[target] = true
	binding.update()
	Conns.onRelease(target, function()
		forget(target, binding)
		if bound[target] == binding then
			bound[target] = nil
		end
	end)
end

local function viewport(): Vector2?
	local cam = Workspace.CurrentCamera
	if not cam then
		return nil
	end
	local vp = cam.ViewportSize
	return if vp.X >= 1 and vp.Y >= 1 then vp else nil
end

-- Measured from the LIVE layout, which is honest because we never move the frame -- its controller
-- owns where it sits. nil while it has no layout -- hidden, still streaming in, or inside a container
-- that isn't enabled yet.
local function restOf(target: GuiObject): Rest?
	local size = target.AbsoluteSize
	if size.X < 1 or size.Y < 1 then
		return nil
	end
	local b = bound[target]
	local applied = if b then b.applied else 1
	if applied <= 0 then
		return nil
	end
	local a = target.AnchorPoint
	return {
		anchor = target.AbsolutePosition + Vector2.new(a.X * size.X, a.Y * size.Y),
		size = size / applied,
		a = a,
	}
end

-- A frame that isn't laid out yet can't be measured, so it would take the raw fit and only get capped
-- the next time something poked it. Re-run shortly instead -- the reading settles once it is shown and
-- its zoom has landed.
local RETRY_DELAY = 0.35

local function retry(pending: { boolean }, run: () -> ())
	if pending[1] then
		return
	end
	pending[1] = true
	task.delay(RETRY_DELAY, function()
		pending[1] = false
		run()
	end)
end

-- One axis of one frame: its anchor sits at `p + r*k`. Nothing here moves the frame, so r = 0 and
-- every cap below stays one linear expression.
type Motion = { p: number, r: number }

local function motionOf(anchor: number): Motion
	return { p = anchor, r = 0 }
end

-- Both of the frame's edges travel at `r ± extent`, so each is linear in k and only the one moving
-- TOWARD a screen edge can bind.
local function capAgainstEdges(m: Motion, a: number, w: number, extent: number): number
	local cap = math.huge
	local near = m.r - a * w
	if near < -0.01 then
		cap = math.min(cap, m.p / -near)
	end
	local far = m.r + (1 - a) * w
	if far > 0.01 then
		cap = math.min(cap, (extent - m.p) / far)
	end
	return cap
end

-- The low frame's far edge and the high frame's near edge close at a constant rate:
--   gap(k) = (hiP - loP) + ((hiR - hiA*hiW) - (loR + (1-loA)*loW)) * k
-- Pairs already overlapping at 1x are layered by design (art behind a label) and are skipped rather
-- than frozen.
local function capAgainstPair(lo: Motion, aLo: number, wLo: number, hi: Motion, aHi: number, wHi: number): number
	local rate = (hi.r - aHi * wHi) - (lo.r + (1 - aLo) * wLo)
	if rate >= -0.01 then
		return math.huge -- never closes
	end
	local k = (hi.p - lo.p) / -rate
	return if k >= 1 then k else 0
end

-- Orders the pair on this axis by where they sit at 1x (the lower one's FAR edge is what closes).
local function pairOnAxis(mA: Motion, aA: number, wA: number, mB: Motion, aB: number, wB: number): number
	local cA = mA.p + mA.r + (0.5 - aA) * wA
	local cB = mB.p + mB.r + (0.5 - aB) * wB
	if cA <= cB then
		return capAgainstPair(mA, aA, wA, mB, aB, wB)
	end
	return capAgainstPair(mB, aB, wB, mA, aA, wA)
end

-- `Visible` on the frame itself isn't the question — a HUD sits inside wrappers and a container
-- ScreenGui, any of which can be the thing that's down (KartHUD's wrapper hides while its speedometer
-- child stays Visible). Only what a player can actually SEE is allowed to cap a neighbour.
local function onScreen(o: GuiObject): boolean
	local node: Instance? = o
	while node and not node:IsA("LayerCollector") do
		if node:IsA("GuiObject") and not (node :: GuiObject).Visible then
			return false
		end
		node = node.Parent
	end
	return node ~= nil and (node :: LayerCollector).Enabled
end

-- How far `target` can grow before it leaves the screen or runs into another frame in its group. Only
-- ONE axis has to stay clear, so a pair's cap is its later axis. This binds when `touch` boosts the
-- fit past 1: the frame grows off whichever edge it hugs, and into whatever sits beside it.
local function roomFor(target: GuiObject, r: Rest, group: string, vp: Vector2): number
	local mx = motionOf(r.anchor.X)
	local my = motionOf(r.anchor.Y)
	local cap = math.min(
		capAgainstEdges(mx, r.a.X, r.size.X, vp.X),
		capAgainstEdges(my, r.a.Y, r.size.Y, vp.Y)
	)
	for other in groupMembers[group] or {} do
		local b = if other ~= target and other.Parent and onScreen(other) then bound[other] else nil
		local o = b and b.geom
		if not (b and o) then
			continue -- never measured yet; its own update will fold us in
		end
		local pairCap = math.max(
			pairOnAxis(mx, r.a.X, r.size.X, motionOf(o.anchor.X), o.a.X, o.size.X),
			pairOnAxis(my, r.a.Y, r.size.Y, motionOf(o.anchor.Y), o.a.Y, o.size.Y)
		)
		if pairCap > 0 then
			cap = math.min(cap, pairCap)
		end
	end
	return cap
end

-- Attach (or reuse) a UIScale on `target` and keep it sized to the viewport.
function HudScale.attach(target: GuiObject, opts: Opts?): UIScale
	local o = opts or {}
	local refW = o.refW or 1280
	local refH = o.refH or 800
	local minS = o.min or 0.65
	local maxS = o.max or 1.0
	local group = o.group or "menu"
	local boost = o.touch or 1
	-- The LAYOUT rule, not the hardware one, and re-read on every update rather than captured here:
	-- Studio's emulator reports a mouse, so isTouchDevice() alone is false in the very place a phone
	-- layout gets checked. isTouch() catches it the moment the emulated finger touches anything, and
	-- isTouchDevice() keeps a real phone boosted when the player taps a key. Same pair InGameHud gates
	-- its touch layout on.
	local function touchMult(): number
		if boost == 1 then
			return 1
		end
		return if InputMode.isTouch() or InputMode.isTouchDevice() then boost else 1
	end

	-- Roblox honours only ONE UIScale per GuiObject, so this is the same instance UIAnim animates on
	-- a panel. The two compose instead of fighting: we own the BASE (the viewport fit) and publish it
	-- as _hudBase; UIAnim owns _uiAnimMult and both write Scale = base * mult. Writing Scale straight
	-- from here would snap a panel mid-zoom back to full size.
	local scale = target:FindFirstChildOfClass("UIScale") or Instance.new("UIScale")
	scale.Parent = target

	local binding: Binding
	local cap = math.huge
	local pending = { false }

	local function update()
		local vp = viewport()
		if not vp then
			return
		end
		-- Measured BEFORE the write below: AbsoluteSize still carries the previous multiplier, which is
		-- exactly what restOf divides back out. A frame mid-zoom is not at its resting size, so keep the
		-- last honest cap and look again once it settles.
		local anim = scale:GetAttribute("_uiAnimMult")
		if type(anim) == "number" and math.abs(anim - 1) > 0.001 then
			retry(pending, update)
		else
			local r = restOf(target)
			if r then
				binding.geom = r
				cap = math.max(roomFor(target, r, group, vp), 1)
			else
				retry(pending, update)
			end
		end
		local fit = math.clamp(math.min(vp.X / refW, vp.Y / refH), minS, maxS) * touchMult()
		binding.applied = math.min(fit, cap)
		writeBase(scale, binding.applied)
	end

	local vpConn: RBXScriptConnection? = nil
	local function bindCamera()
		if vpConn then
			vpConn:Disconnect()
		end
		local cam = Workspace.CurrentCamera
		if cam then
			vpConn = cam:GetPropertyChangedSignal("ViewportSize"):Connect(update)
		end
		update()
	end
	if boost ~= 1 then
		-- the emulated finger's first touch is what makes the layout touch
		local unsubscribe = InputMode.changed(update)
		Conns.onRelease(target, unsubscribe)
	end
	binding = { update = update, scale = scale, applied = 1, group = group }
	claim(target, binding)
	bindCamera()
	-- Workspace outlives every HUD, so these two die with the target or not at all: `update` closes
	-- over it and would pin the whole re-copied screen for the session.
	Conns.instance(target, Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(bindCamera))
	Conns.onRelease(target, function()
		if vpConn then
			vpConn:Disconnect()
			vpConn = nil
		end
	end)

	return scale
end

return HudScale
