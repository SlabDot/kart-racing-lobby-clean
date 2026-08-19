--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: HudScale
--[[@description:
	Resolution-independent HUD sizing, and the Settings HUD/menu scale sliders.

	attach(frame) parents a UIScale driven from the live viewport so a HUD authored at ~1280×800
	shrinks on small screens: clamp(min(vpX/refW, vpY/refH), min, max). Size only -- the frame's
	controller owns where it sits.

		HudScale.attach(myFrame)                 -- defaults: ref 1280×800, clamp [0.65, 1]
		HudScale.attach(myFrame, { min = 0.7 })  -- override

	autoGroup(frame, "hud"|"menu") is what the sliders drive, bound by UI.init to every authored
	screen. THE ANCHOR POINT DECIDES WHERE A FRAME GOES: an AnchorPoint of 0 or 1 on an axis means it
	belongs to that screen edge, so its distance from the edge scales with it and a bottom HUD stays a
	block instead of drifting apart when shrunk; any other anchor means it grows in place. Members
	sharing a parent form a CLUSTER to share a multiplier and a CAP -- whichever member runs out of room
	(screen edge, or any frame on the same slider it would grow into) holds the whole group back, so the
	HUD scales as one piece and can never overlap itself.
	Plain helper (no Init/Start). See docs/responsive-ui.md.
]]

local Workspace = game:GetService("Workspace")

local InputMode = require(script.Parent:WaitForChild("InputMode"))

local HudScale = {}

-- `touch` multiplies the fit on touch HARDWARE, deliberately past `max`: the fit answers "how much of
-- the screen is there", and a phone has plenty of pixels but you are holding it at arm's length, so a
-- widget that is right on a monitor is unreadable at the same fraction of a phone. The overlap cap
-- still applies on top, so a boosted HUD can't grow into its neighbour.
export type Opts = { refW: number?, refH: number?, min: number?, max: number?, group: string?, touch: number? }

-- Per-group multipliers from Settings: "hud" = gameplay control HUD (abilities/speed/top),
-- "menu" = everything else. Default group is "menu".
local groupScale: { [string]: number } = { menu = 1, hud = 1 }
local updaters: { [() -> ()]: boolean } = {}
-- ONE binding per target. UI.init auto-binds every authored screen to its group (autoGroup); a
-- controller's own attach() then REPLACES that, so the two can never drive the same UIScale.
-- `applied` is the multiplier currently baked into the frame's AbsoluteSize, so any measurement can
-- divide it back out and recover the authored resting rect -- including a NEIGHBOUR's.
-- Which screen edge each axis belongs to, normalised; nil = that axis doesn't move. See pivotFor.
export type Pivot = { x: number?, y: number? }

-- A frame's geometry with its current multiplier divided back out: the anchor point it grows about
-- (invariant under UIScale) and the size it would have at 1x.
type Rest = { anchor: Vector2, size: Vector2, a: Vector2 }

-- `geom` is the frame's rect AT 1x, republished on every update so any OTHER frame in the group can
-- cap itself against this one without re-measuring a layout that has already moved.
type Binding = {
	update: () -> (),
	scale: UIScale,
	rest: number,
	auto: boolean,
	applied: number,
	group: string,
	pivot: Pivot,
	geom: Rest?,
}
local bound: { [GuiObject]: Binding } = {}

-- Every bound frame by scale group. The overlap cap reads THIS rather than a parent's children: the
-- gameplay HUD is spread across containers (the speedometer is MatchUI.KartHUD.Frame, the ability bar
-- is SharedUI.AbilityBar), so a per-parent scan can't see the neighbour a frame actually grows into —
-- which is how those two came to sit on top of each other at max HUD scale.
local groupMembers: { [string]: { [GuiObject]: true } } = {}

local function writeBase(scale: UIScale, base: number)
	scale:SetAttribute("_hudBase", base)
	local mult = scale:GetAttribute("_uiAnimMult")
	scale.Scale = base * (if type(mult) == "number" then mult else 1)
end

local function forget(target: GuiObject, binding: Binding)
	updaters[binding.update] = nil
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
	updaters[binding.update] = true
	local members = groupMembers[binding.group]
	if not members then
		members = {}
		groupMembers[binding.group] = members
	end
	members[target] = true
	binding.update()
	target.Destroying:Connect(function()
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

-- Measured from the LIVE layout, so this is only honest for a frame we never move (the attach path).
-- nil while it has no layout -- hidden, still streaming in, or inside a container that isn't enabled
-- yet. The cluster path measures from its stored `home` instead; see homeRest.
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

-- A frame that isn't laid out yet (a menu is hidden while the player drags the slider) can't be
-- measured, so it would take the raw multiplier and only get capped the next time something poked it.
-- Re-run shortly instead -- the reading settles once it is shown and its zoom has landed.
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

-- ── where a frame travels as it scales ──────────────────────────────────────
-- THE ANCHOR POINT IS THE PIVOT. An AnchorPoint of 0 or 1 on an axis is the designer saying "I belong
-- to that screen edge", so the frame's DISTANCE from that edge scales with it: the speedometer
-- (anchor y=1) keeps its gap to the bottom instead of stranding itself mid-screen when the HUD is
-- shrunk, and the ability bar below it moves with it. Any other anchor means the frame is placed on
-- its own terms and simply grows in place — which is what keeps the ability bar's x=0.5 at 0.5.
--
-- The pivot must NEVER come from anywhere else. It used to be derived from the cluster's bounding box,
-- which put the race HUD on the floor: on PC the visible `hud` cluster is KeybindHints (bottom LEFT)
-- plus AbilityBar (bottom CENTRE), a box hugging the left edge and nothing else, so the shared pivot
-- was x=0 and the ability bar travelled to 0.5*k — off the right of the screen at max scale.

local function pivotFor(a: number): number?
	if a <= 0.001 then
		return 0
	end
	if a >= 0.999 then
		return 1
	end
	return nil -- placed on its own terms: this axis doesn't move
end

-- One axis of one frame: its anchor sits at `p + r*k`. A fixed axis is just r = 0, so every cap below
-- stays one linear expression whether the frame travels or not.
type Motion = { p: number, r: number }

local function motionOf(anchor: number, pivot: number?, extent: number): Motion
	if not pivot then
		return { p = anchor, r = 0 }
	end
	local p = pivot * extent
	return { p = p, r = anchor - p }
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

-- How far `target` can grow before it leaves the screen or runs into another frame on the same
-- slider. Group-wide, not per-parent: see groupMembers. Only ONE axis has to stay clear, so a pair's
-- cap is its later axis.
local function roomFor(target: GuiObject, r: Rest, pivot: Pivot, group: string, vp: Vector2): number
	local mx = motionOf(r.anchor.X, pivot.x, vp.X)
	local my = motionOf(r.anchor.Y, pivot.y, vp.Y)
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
			pairOnAxis(mx, r.a.X, r.size.X, motionOf(o.anchor.X, b.pivot.x, vp.X), o.a.X, o.size.X),
			pairOnAxis(my, r.a.Y, r.size.Y, motionOf(o.anchor.Y, b.pivot.y, vp.Y), o.a.Y, o.size.Y)
		)
		if pairCap > 0 then
			cap = math.min(cap, pairCap)
		end
	end
	return cap
end

-- ── static frames (attach) ──────────────────────────────────────────────────
-- These never move — their controllers own where they sit — so scaling up runs them off whichever
-- edge they hug, and into whatever sits beside them. Both are capped per frame.

local FIXED: Pivot = { x = nil, y = nil }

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
	-- a panel. The two compose instead of fighting: we own the BASE (viewport fit x user multiplier)
	-- and publish it as _hudBase; UIAnim owns _uiAnimMult and both write Scale = base * mult. Writing
	-- Scale straight from here would snap a panel mid-zoom back to full size.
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
				cap = math.max(roomFor(target, r, FIXED, group, vp), 1)
			else
				retry(pending, update)
			end
		end
		local fit = math.clamp(math.min(vp.X / refW, vp.Y / refH), minS, maxS) * touchMult()
		binding.applied = math.min(fit * (groupScale[group] or 1), cap)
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
		InputMode.changed(update) -- the emulated finger's first touch is what makes the layout touch
	end
	HudScale.releaseAutoAncestors(target.Parent)
	binding = { update = update, scale = scale, rest = 1, auto = false, applied = 1, group = group, pivot = FIXED }
	claim(target, binding)
	bindCamera()
	Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(bindCamera)

	return scale
end

-- ── clusters (the Settings sliders) ─────────────────────────────────────────

type Member = {
	target: GuiObject,
	scale: UIScale,
	rest: number, -- authored UIScale value; part of the design, so it multiplies rather than resets
	home: UDim2, -- where the frame sits at 1x
	wrote: UDim2?, -- the last position WE wrote, so our own change signal is ignored
	pivot: Pivot,
}

type Cluster = { members: { Member }, group: string, pending: { boolean }, queued: boolean }

-- parent -> scale group -> cluster. Split by group as well as parent: "hud" and "menu" move
-- independently, so they can't be one rigid block.
local clusters: { [Instance]: { [string]: Cluster } } = {}

-- A member's rect AT 1x. The anchor comes from `home` — the authored position — NOT from
-- AbsolutePosition: we have already moved the frame toward its pivot, so measuring the live layout
-- would read a position that has crept away from where it belongs and walk it further every refresh.
-- Only the SIZE has to be divided back out, since nothing else scales it.
local function homeRest(m: Member, vp: Vector2): Rest?
	local size = m.target.AbsoluteSize
	if size.X < 1 or size.Y < 1 then
		return nil
	end
	local b = bound[m.target]
	local applied = if b and b.applied > 0 then b.applied else 1
	local parent = m.target.Parent
	local pPos, pSize = Vector2.zero, vp
	if parent and parent:IsA("GuiObject") then
		-- Never one of ours: UI.autoScale only descends full-bleed wrappers, which it leaves unscaled.
		pPos, pSize = parent.AbsolutePosition, parent.AbsoluteSize
	end
	return {
		anchor = pPos + Vector2.new(
			m.home.X.Scale * pSize.X + m.home.X.Offset,
			m.home.Y.Scale * pSize.Y + m.home.Y.Offset
		),
		size = size / applied,
		a = m.target.AnchorPoint,
	}
end

-- The cluster shares a multiplier and a CAP — whichever member runs out of room first holds the whole
-- group back, so the HUD scales as one piece. Where each member GOES is its own business, decided by
-- its anchor (pivotFor): edge-anchored frames keep their distance to that edge proportional, so the
-- bottom HUD stays a block as it grows and shrinks, and everything else stays put.
local function refresh(cluster: Cluster)
	local vp = viewport()
	if not vp then
		return
	end
	local cap = math.huge
	local waiting = false

	for _, m in cluster.members do
		if not m.target.Parent then
			continue
		end
		local anim = m.scale:GetAttribute("_uiAnimMult")
		local settled = not (type(anim) == "number" and math.abs(anim - 1) > 0.001)
		local visible = onScreen(m.target)
		local r = if settled and visible then homeRest(m, vp) else nil
		local b = bound[m.target]
		if r then
			local a = m.target.AnchorPoint
			m.pivot = { x = pivotFor(a.X), y = pivotFor(a.Y) }
			if b then
				b.pivot = m.pivot
				b.geom = r
			end
			cap = math.min(cap, roomFor(m.target, r, m.pivot, cluster.group, vp))
		else
			waiting = waiting or visible -- a hidden member simply isn't part of the layout
		end
	end
	if waiting then
		retry(cluster.pending, function()
			refresh(cluster)
		end)
	end

	local k = math.min(groupScale[cluster.group] or 1, math.max(cap, 1))
	for _, m in cluster.members do
		if not m.target.Parent then
			continue
		end
		local b = bound[m.target]
		if b then
			b.applied = k
		end
		writeBase(m.scale, m.rest * k)
		-- An axis with no pivot is left exactly as authored, offset included: it isn't measured from a
		-- screen edge, so there is no distance to scale.
		local p = UDim2.new(
			if m.pivot.x then m.pivot.x + (m.home.X.Scale - m.pivot.x) * k else m.home.X.Scale,
			if m.pivot.x then math.round(m.home.X.Offset * k) else m.home.X.Offset,
			if m.pivot.y then m.pivot.y + (m.home.Y.Scale - m.pivot.y) * k else m.home.Y.Scale,
			if m.pivot.y then math.round(m.home.Y.Offset * k) else m.home.Y.Offset
		)
		m.wrote = p
		m.target.Position = p
	end
end

-- Every member's own update asks the whole cluster to re-fit, and a slider move pokes all of them at
-- once — coalesce to one pass per frame.
local function scheduleRefresh(cluster: Cluster)
	if cluster.queued then
		return
	end
	cluster.queued = true
	task.defer(function()
		cluster.queued = false
		refresh(cluster)
	end)
end

local function clusterFor(parent: Instance, group: string): Cluster
	local byGroup = clusters[parent]
	if not byGroup then
		byGroup = {}
		clusters[parent] = byGroup
	end
	local cluster = byGroup[group]
	if not cluster then
		cluster = { members = {}, group = group, pending = { false }, queued = false }
		byGroup[group] = cluster
	end
	return cluster
end

-- The player's group multiplier ONLY -- no viewport fit, so a screen the designer already sized is
-- left exactly as authored at 1.0 and merely follows the slider. This is what makes the HUD/menu
-- scale settings reach the authored screens that never called attach(); a screen that DOES attach
-- keeps ownership, since it alone knows its reference size and clamp.
function HudScale.autoGroup(target: GuiObject, group: string): UIScale?
	local parent = target.Parent
	if bound[target] or not parent then
		return nil
	end
	local existing = target:FindFirstChildOfClass("UIScale")
	local scale = existing or Instance.new("UIScale")
	scale.Parent = target

	local cluster = clusterFor(parent, group)
	local a = target.AnchorPoint
	local member: Member = {
		target = target,
		scale = scale,
		-- An authored UIScale is part of the design (a panel sized to 0.9 of its frame): keep its value
		-- as the resting size and multiply, rather than snapping it to 1.0 the first time we bind.
		rest = if existing then existing.Scale else 1,
		home = target.Position,
		wrote = nil,
		pivot = { x = pivotFor(a.X), y = pivotFor(a.Y) },
	}
	table.insert(cluster.members, member)

	local function update()
		scheduleRefresh(cluster)
	end

	-- Anyone else moving the frame (a controller placing it, an animation landing) re-bases `home` to
	-- their intent at the current scale, so this never fights them: it only re-applies when the scale
	-- itself changes. Compared by VALUE rather than a guard flag — property signals are deferred, so a
	-- flag would already be cleared by the time the handler runs.
	target:GetPropertyChangedSignal("Position"):Connect(function()
		local p = target.Position
		if member.wrote and p == member.wrote then
			return
		end
		local b = bound[target]
		local k = if b and b.applied > 0 then b.applied else 1
		member.home = UDim2.new(
			if member.pivot.x then member.pivot.x + (p.X.Scale - member.pivot.x) / k else p.X.Scale,
			if member.pivot.x then math.round(p.X.Offset / k) else p.X.Offset,
			if member.pivot.y then member.pivot.y + (p.Y.Scale - member.pivot.y) / k else p.Y.Scale,
			if member.pivot.y then math.round(p.Y.Offset / k) else p.Y.Offset
		)
	end)
	-- A frame that was hidden (or a screen still streaming in) measures as zero, so the first honest
	-- reading is the one taken when it comes up. Deferred: AbsoluteSize is still the stale one on the
	-- frame Visible flips.
	target:GetPropertyChangedSignal("Visible"):Connect(function()
		task.defer(update)
	end)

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
	claim(target, {
		update = update, scale = scale, rest = member.rest, auto = true, applied = 1,
		group = group, pivot = member.pivot,
	})
	bindCamera()
	Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(bindCamera)
	return scale
end

-- A controller attaching a frame INSIDE an auto-bound screen (TasksFrame.Main, AbilityHUD.AbilityRow,
-- …) would otherwise take the group multiplier twice on the same pixels — once from the ancestor,
-- again from itself. The explicit binding wins; the ancestor drops back to its resting size and
-- leaves its cluster. Safe as a one-way rule because UI.init auto-binds before any controller's Init.
function HudScale.releaseAutoAncestors(node: Instance?)
	while node do
		if node:IsA("GuiObject") then
			local b = bound[node]
			if b and b.auto then
				forget(node :: GuiObject, b)
				bound[node] = nil
				writeBase(b.scale, b.rest)
				local byGroup = if node.Parent then clusters[node.Parent] else nil
				for _, cluster in (if byGroup then byGroup else {}) do
					for i, m in cluster.members do
						if m.target == node then
							table.remove(cluster.members, i)
							break
						end
					end
				end
			end
		end
		node = node.Parent
	end
end

-- For a frame that owns its own SIZE rather than a UIScale (the queue card resolves every authored
-- width off its own height, so it can only fold the multiplier into that one number). Such a frame
-- must releaseAutoAncestors(itself) first, or it takes the multiplier twice.
function HudScale.groupScale(group: string): number
	return groupScale[group] or 1
end

-- Re-run `fn` whenever a slider moves. Returns an unsubscribe.
function HudScale.onGroupChanged(fn: () -> ()): () -> ()
	updaters[fn] = true
	return function()
		updaters[fn] = nil
	end
end

-- Set a group's user multiplier ("hud" / "menu") and re-fit everything bound to it.
function HudScale.setGroupScale(group: string, mult: number)
	groupScale[group] = math.clamp(mult, 0.5, 2)
	for update in updaters do
		update()
	end
end

return HudScale
