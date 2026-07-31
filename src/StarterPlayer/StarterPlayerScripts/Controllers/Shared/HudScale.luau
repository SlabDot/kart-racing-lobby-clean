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
	screen. Members sharing a parent form a CLUSTER that scales as ONE: a shared pivot, a shared
	multiplier, and positions moving with sizes. That uniformity is the point -- gaps scale with the
	art, so a cluster can neither drift apart when shrunk nor overlap when grown.
	Plain helper (no Init/Start). See docs/responsive-ui.md.
]]

local Workspace = game:GetService("Workspace")

local HudScale = {}

export type Opts = { refW: number?, refH: number?, min: number?, max: number?, group: string? }

-- Per-group multipliers from Settings: "hud" = gameplay control HUD (abilities/speed/top),
-- "menu" = everything else. Default group is "menu".
local groupScale: { [string]: number } = { menu = 1, hud = 1 }
local updaters: { [() -> ()]: boolean } = {}
-- ONE binding per target. UI.init auto-binds every authored screen to its group (autoGroup); a
-- controller's own attach() then REPLACES that, so the two can never drive the same UIScale.
-- `applied` is the multiplier currently baked into the frame's AbsoluteSize, so any measurement can
-- divide it back out and recover the authored resting rect -- including a NEIGHBOUR's.
type Binding = { update: () -> (), scale: UIScale, rest: number, auto: boolean, applied: number }
local bound: { [GuiObject]: Binding } = {}

local function writeBase(scale: UIScale, base: number)
	scale:SetAttribute("_hudBase", base)
	local mult = scale:GetAttribute("_uiAnimMult")
	scale.Scale = base * (if type(mult) == "number" then mult else 1)
end

local function claim(target: GuiObject, binding: Binding)
	local prev = bound[target]
	if prev then
		updaters[prev.update] = nil
	end
	bound[target] = binding
	updaters[binding.update] = true
	binding.update()
	target.Destroying:Connect(function()
		updaters[binding.update] = nil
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

-- A frame's geometry with its current multiplier divided back out: the anchor point it grows about
-- (invariant under UIScale) and the size it would have at 1x. nil while it has no layout -- hidden,
-- still streaming in, or inside a container that isn't enabled yet.
type Rest = { anchor: Vector2, size: Vector2, a: Vector2 }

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

-- ── static frames (attach) ──────────────────────────────────────────────────
-- These don't move, so scaling up runs them off whichever edge they hug, and into whatever sits
-- beside them. Both are capped per frame.

local function roomOnScreen(r: Rest, vp: Vector2): number
	local cap = math.huge
	local function limit(room: number, extent: number)
		if extent > 0.01 then
			cap = math.min(cap, room / extent)
		end
	end
	limit(r.anchor.X, r.a.X * r.size.X)
	limit(vp.X - r.anchor.X, (1 - r.a.X) * r.size.X)
	limit(r.anchor.Y, r.a.Y * r.size.Y)
	limit(vp.Y - r.anchor.Y, (1 - r.a.Y) * r.size.Y)
	return cap
end

-- The low frame's far edge and the high frame's near edge close at a constant rate, so
--   loAnchor + (1-loA)*loW*k <= hiAnchor - hiA*hiW*k   ->   k <= (hiAnchor - loAnchor) / closing.
-- Only ONE axis has to stay clear, so a pair's cap is its best axis; pairs already overlapping at 1x
-- are layered by design (art behind a label) and are skipped rather than frozen.
local function axisGap(anchorA: number, aA: number, wA: number, anchorB: number, aB: number, wB: number): number
	local loAnchor, loA, loW, hiAnchor, hiA, hiW = anchorA, aA, wA, anchorB, aB, wB
	if anchorB + (0.5 - aB) * wB < anchorA + (0.5 - aA) * wA then
		loAnchor, loA, loW, hiAnchor, hiA, hiW = anchorB, aB, wB, anchorA, aA, wA
	end
	local closing = (1 - loA) * loW + hiA * hiW
	if closing <= 0.01 then
		return math.huge
	end
	local k = (hiAnchor - loAnchor) / closing
	return if k >= 1 then k else 0 -- < 1 means they already overlap on this axis
end

local function roomAmongSiblings(target: GuiObject, r: Rest): number
	local parent = target.Parent
	if not parent then
		return math.huge
	end
	local cap = math.huge
	for _, sib in parent:GetChildren() do
		if sib == target or not sib:IsA("GuiObject") or not sib.Visible then
			continue
		end
		local o = restOf(sib)
		if not o then
			continue
		end
		local pairCap = math.max(
			axisGap(r.anchor.X, r.a.X, r.size.X, o.anchor.X, o.a.X, o.size.X),
			axisGap(r.anchor.Y, r.a.Y, r.size.Y, o.anchor.Y, o.a.Y, o.size.Y)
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
				cap = math.max(math.min(roomOnScreen(r, vp), roomAmongSiblings(target, r)), 1)
			else
				retry(pending, update)
			end
		end
		local fit = math.clamp(math.min(vp.X / refW, vp.Y / refH), minS, maxS)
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
	HudScale.releaseAutoAncestors(target.Parent)
	binding = { update = update, scale = scale, rest = 1, auto = false, applied = 1 }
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
	pivot: Vector2, -- normalised, from the last good measurement
}

type Cluster = { members: { Member }, group: string, pending: { boolean }, queued: boolean }

-- parent -> scale group -> cluster. Split by group as well as parent: "hud" and "menu" move
-- independently, so they can't be one rigid block.
local clusters: { [Instance]: { [string]: Cluster } } = {}

local PIVOT_EDGE = 0.08

-- Where a cluster scales FROM, per axis, decided by its bounding box. Hugging one edge pins the whole
-- cluster to it (a bottom HUD stays at the bottom as it shrinks instead of wandering to the middle);
-- hugging neither scales about the centre. Hugging BOTH means the members line the screen rather than
-- forming a block — there each frame keeps its own edge instead (nil), which is what stops the touch
-- controls migrating inward. Normalised, and the parent is a screen-sized canvas (UI.autoScale only
-- descends full-bleed wrappers), so this is also the frame's own Position space.
local function clusterPivot(lo: number, hi: number, extent: number): number?
	local l, h = lo / extent, hi / extent
	local hugLo, hugHi = l <= PIVOT_EDGE, h >= 1 - PIVOT_EDGE
	if hugLo and hugHi then
		return nil
	end
	return if hugLo then 0 elseif hugHi then 1 else 0.5
end

local function ownPivot(anchor: number, a: number, w: number, extent: number): number
	local l = (anchor - a * w) / extent
	local h = l + w / extent
	if l <= PIVOT_EDGE and h < 1 - PIVOT_EDGE then
		return 0
	end
	if h >= 1 - PIVOT_EDGE and l > PIVOT_EDGE then
		return 1
	end
	return 0.5
end

-- With positions scaling too, an edge travels as P + (A - P)k ± extent*k — linear in k, so only the
-- terms moving TOWARD a screen edge can bind.
local function capAgainstEdges(p: number, anchor: number, a: number, w: number, extent: number): number
	local cap = math.huge
	local near = (anchor - p) - a * w
	if near < -0.01 then
		cap = math.min(cap, p / -near)
	end
	local far = (anchor - p) + (1 - a) * w
	if far > 0.01 then
		cap = math.min(cap, (extent - p) / far)
	end
	return cap
end

-- Two members travelling from DIFFERENT pivots (the both-edges case) can still converge:
--   gap(k) = (pHi - pLo) + (rateHi - rateLo) * k
-- Sharing a pivot makes the rate difference the 1x gap itself, so the gap simply scales with k and
-- this never binds — which is exactly why a cluster with one pivot cannot overlap itself.
local function capAgainstPair(
	pLo: number, anchorLo: number, aLo: number, wLo: number,
	pHi: number, anchorHi: number, aHi: number, wHi: number
): number
	local rateLo = (anchorLo - pLo) + (1 - aLo) * wLo
	local rateHi = (anchorHi - pHi) - aHi * wHi
	local rate = rateHi - rateLo
	local base = pHi - pLo
	if rate >= -0.01 then
		return math.huge
	end
	return if base > 0 then base / -rate else math.huge
end

-- A member's rect AT 1x. The anchor comes from `home` — the authored position — NOT from
-- AbsolutePosition: the cluster has already moved the frame toward its pivot, so measuring live
-- geometry would read a layout that has crept away from the edge it belongs to, flip the bbox
-- classification, and walk the cluster to mid-screen one refresh at a time. Only the SIZE has to be
-- divided back out, since nothing else scales it.
local function memberRest(m: Member, vp: Vector2): Rest?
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

-- Orders the pair on this axis (the one sitting lower is the one whose FAR edge closes the gap) and
-- asks how far they can travel before they meet.
local function pairOnAxis(
	pA: number, anchorA: number, aA: number, wA: number,
	pB: number, anchorB: number, aB: number, wB: number
): number
	if anchorA + (0.5 - aA) * wA <= anchorB + (0.5 - aB) * wB then
		return capAgainstPair(pA, anchorA, aA, wA, pB, anchorB, aB, wB)
	end
	return capAgainstPair(pB, anchorB, aB, wB, pA, anchorA, aA, wA)
end

local function refresh(cluster: Cluster)
	local vp = viewport()
	if not vp then
		return
	end
	local live: { Member } = {}
	local rests: { Rest } = {}
	local waiting = false
	local loX, hiX, loY, hiY = math.huge, -math.huge, math.huge, -math.huge

	for _, m in cluster.members do
		if not m.target.Parent then
			continue
		end
		local anim = m.scale:GetAttribute("_uiAnimMult")
		local settled = not (type(anim) == "number" and math.abs(anim - 1) > 0.001)
		local r = if settled and m.target.Visible then memberRest(m, vp) else nil
		if not r then
			waiting = waiting or m.target.Visible -- a hidden member simply isn't part of the layout
			continue
		end
		table.insert(live, m)
		table.insert(rests, r)
		loX = math.min(loX, r.anchor.X - r.a.X * r.size.X)
		hiX = math.max(hiX, r.anchor.X + (1 - r.a.X) * r.size.X)
		loY = math.min(loY, r.anchor.Y - r.a.Y * r.size.Y)
		hiY = math.max(hiY, r.anchor.Y + (1 - r.a.Y) * r.size.Y)
	end
	if waiting then
		retry(cluster.pending, function()
			refresh(cluster)
		end)
	end

	local cap = math.huge
	if #live > 0 then
		local sharedX = clusterPivot(loX, hiX, vp.X)
		local sharedY = clusterPivot(loY, hiY, vp.Y)
		for i, m in live do
			local r = rests[i]
			m.pivot = Vector2.new(
				sharedX or ownPivot(r.anchor.X, r.a.X, r.size.X, vp.X),
				sharedY or ownPivot(r.anchor.Y, r.a.Y, r.size.Y, vp.Y)
			)
		end
		for i, m in live do
			local r = rests[i]
			cap = math.min(
				cap,
				capAgainstEdges(m.pivot.X * vp.X, r.anchor.X, r.a.X, r.size.X, vp.X),
				capAgainstEdges(m.pivot.Y * vp.Y, r.anchor.Y, r.a.Y, r.size.Y, vp.Y)
			)
			for j = i + 1, #live do
				local o, ro = live[j], rests[j]
				-- A pair only touches once BOTH axes overlap, so the binding cap is the later of the two.
				cap = math.min(cap, math.max(
					pairOnAxis(
						m.pivot.X * vp.X, r.anchor.X, r.a.X, r.size.X,
						o.pivot.X * vp.X, ro.anchor.X, ro.a.X, ro.size.X
					),
					pairOnAxis(
						m.pivot.Y * vp.Y, r.anchor.Y, r.a.Y, r.size.Y,
						o.pivot.Y * vp.Y, ro.anchor.Y, ro.a.Y, ro.size.Y
					)
				))
			end
		end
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
		local p = UDim2.new(
			m.pivot.X + (m.home.X.Scale - m.pivot.X) * k, math.round(m.home.X.Offset * k),
			m.pivot.Y + (m.home.Y.Scale - m.pivot.Y) * k, math.round(m.home.Y.Offset * k)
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
	local member: Member = {
		target = target,
		scale = scale,
		-- An authored UIScale is part of the design (a panel sized to 0.9 of its frame): keep its value
		-- as the resting size and multiply, rather than snapping it to 1.0 the first time we bind.
		rest = if existing then existing.Scale else 1,
		home = target.Position,
		wrote = nil,
		pivot = Vector2.new(0.5, 0.5),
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
			member.pivot.X + (p.X.Scale - member.pivot.X) / k, p.X.Offset / k,
			member.pivot.Y + (p.Y.Scale - member.pivot.Y) / k, p.Y.Offset / k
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
	claim(target, { update = update, scale = scale, rest = member.rest, auto = true, applied = 1 })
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
				updaters[b.update] = nil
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

-- Set a group's user multiplier ("hud" / "menu") and re-fit everything bound to it.
function HudScale.setGroupScale(group: string, mult: number)
	groupScale[group] = math.clamp(mult, 0.5, 2)
	for update in updaters do
		update()
	end
end

return HudScale
