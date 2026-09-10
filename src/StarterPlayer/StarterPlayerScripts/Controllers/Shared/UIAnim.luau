--!nonstrict
--@title: UIAnim
--@description:
--	Lifecycle-free GUI motion on spr springs: no fixed durations, clean interrupts. Buttons, panel
--	enter/exit, tree fades and the gradient rails. Require on demand.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

-- Shared/spr re-exports Tweener's own copy, so button motion and panel motion cannot fight over a property.
local Tweener = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Tweener"))
local spr = require(script.Parent:WaitForChild("spr"))

local UIAnim = {}

-- Settings "Reduced Motion": when on, every helper jumps straight to its end state (still runs
-- onDone / hides), so no springs animate.
local reduced = false
-- A loop already running when Reduced Motion is flipped has to stop too, or the setting reads as inert.
local liveLoops: { [() -> ()]: string } = {}

-- The rung below full Reduced Motion: gradient rails are the only UI motion that runs with nothing changing.
local gradientsOff = false

-- A WRAPPER, not a begin/end pair: an annotation must close on every path, and these bodies return early.
local function profiled<T...>(label: string, fn: (T...) -> ()): (T...) -> ()
	return function(...: T...)
		debug.profilebegin(label)
		fn(...)
		debug.profileend()
	end
end

local function registerLoop(stop: () -> (), kind: string?): () -> ()
	liveLoops[stop] = kind or "motion"
	return function()
		liveLoops[stop] = nil
		stop()
	end
end

local function stopLoops(kind: string?)
	for stop, k in liveLoops do
		if kind == nil or k == kind then
			liveLoops[stop] = nil
			stop()
		end
	end
end

function UIAnim.setReduced(on: boolean)
	reduced = on == true
	if not reduced then
		return
	end
	stopLoops(nil)
end

function UIAnim.setGradients(on: boolean)
	gradientsOff = on ~= true
	if gradientsOff then
		stopLoops("gradient")
	end
end
function UIAnim.isReduced(): boolean
	return reduced
end

-- Reduced Motion jumps to the end state and still fires `onDone`, so the setting reaches raw-tween callers.
function UIAnim.tween(target: Instance, info: TweenInfo, goal: { [string]: any }, onDone: (() -> ())?): Tween?
	if reduced then
		for prop, value in goal do
			(target :: any)[prop] = value
		end
		if onDone then
			onDone()
		end
		return nil
	end
	local t = TweenService:Create(target, info, goal)
	if onDone then
		t.Completed:Once(onDone)
	end
	t:Play()
	return t
end

local HOVER_SCALE = 1.06
local PRESS_SCALE = 0.92
-- Default rest offset for `lights`, overridable per button with opts.lightDim.
local LIGHT_DIM = 0.45
local POP_SCALE = 0.85

type VisChain = { nodes: { GuiObject }, collector: LayerCollector?, conn: RBXScriptConnection? }

-- The chain, not the answer: Visible does not cascade, so the walk is unavoidable, but its shape only
-- changes when the tree is reparented -- and AncestryChanged on the leaf fires for every ancestor too.
local visChains: any = setmetatable({}, { __mode = "k" })

local function visChain(gui: GuiObject): VisChain
	local cached = visChains[gui]
	if cached then
		return cached
	end
	local chain: VisChain = { nodes = {}, collector = nil, conn = nil }
	local node: Instance? = gui
	while node do
		if node:IsA("LayerCollector") then
			chain.collector = node :: LayerCollector
			break
		elseif node:IsA("GuiObject") then
			table.insert(chain.nodes, node :: GuiObject)
		end
		node = node.Parent
	end
	chain.conn = gui.AncestryChanged:Connect(function()
		if chain.conn then
			chain.conn:Disconnect()
			chain.conn = nil
		end
		visChains[gui] = nil
	end)
	visChains[gui] = chain
	return chain
end

-- Roblox does not guarantee MouseLeave when a hovered button is hidden or covered (a panel opening
-- over the lobby hotbar), so any hover-driven loop must also check this or it runs forever off-screen.
local function isHoverable(gui: GuiObject): boolean
	local chain = visChain(gui)
	local collector = chain.collector
	if not collector or not collector.Enabled then
		return false
	end
	for _, node in chain.nodes do
		if not node.Visible then
			return false
		end
	end
	return true
end

-- Modal zoom (riseIn/sinkOut): the panel swells up from ZOOM_IN and shrinks away to ZOOM_OUT. Both
-- are MULTIPLIERS of the frame's resting scale, not absolute Scale values -- see springScale.
local ZOOM_IN = 0.85
local ZOOM_OUT = 0.8

-- Hidden off a clock, not spr.completed: spr completes only within 1/3840 of target AND at near-zero
-- velocity, ~0.4s after a 22px drop that is over to the eye in 0.15s. That read as no close animation.
local EXIT = { 0.9, 5 } -- close motion: nearly critically damped, so it leaves without bouncing back
local EXIT_TIME = 0.15
local ENTER_TIME = 0.18
UIAnim.EXIT_TIME = EXIT_TIME -- so callers can sequence behind a close instead of guessing at it

-- Walks the tree rather than using a CanvasGroup, for two verified reasons: UIStroke renders OUTSIDE a
-- group's contents (Settings alone has 72 stroked frames), and a group rasterises to ONE 1024x1024 texture.

-- Captured BEFORE any fade writes, so the lerp always starts from the authored value. Weak keys: rows
-- get destroyed and rebuilt (the shop grid, settings tabs) and must not leak.
local fadeBase: any = setmetatable({}, { __mode = "k" })
local fadeAlpha: any = setmetatable({}, { __mode = "k" }) -- root -> its current 0..1, for interrupts
local fadeConns: { [Instance]: RBXScriptConnection } = {}

-- UIGradient is absent (its Transparency multiplies into the parent) and CanvasGroup falls through to
-- BackgroundTransparency, or its subtree fades twice as fast as the rest of the panel.
-- Holds full strength while its tree fades: dimming the ban stamp with the card says the opposite.
local NO_FADE_ATTR = "_uiNoFade"

local function fadeProps(inst: Instance): { string }?
	if inst:IsA("UIStroke") or inst.ClassName == "UIShadow" then
		return { "Transparency" }
	elseif inst:IsA("TextLabel") or inst:IsA("TextButton") or inst:IsA("TextBox") then
		return { "BackgroundTransparency", "TextTransparency", "TextStrokeTransparency" }
	elseif inst:IsA("ImageLabel") or inst:IsA("ImageButton") or inst:IsA("ViewportFrame") then
		return { "BackgroundTransparency", "ImageTransparency" }
	elseif inst:IsA("GuiObject") then
		return { "BackgroundTransparency" }
	end
	return nil
end

-- Also stamped on the instance: fadeBase is weak-keyed and an Instance key is collectable while the node is
-- still on screen, so a re-capture would read a FADED value as "authored" and it never comes back.
local function baseAttr(prop: string): string
	return "_uiFadeBase" .. prop
end

local function baseOfProp(inst: Instance, prop: string): number?
	local m = fadeBase[inst]
	if not m then
		m = {}
		fadeBase[inst] = m
	end
	local v = m[prop]
	if v == nil then
		v = inst:GetAttribute(baseAttr(prop))
		if type(v) ~= "number" then
			local ok, cur = pcall(function()
				return (inst :: any)[prop]
			end)
			if not ok or type(cur) ~= "number" then
				return nil
			end
			v = cur
			inst:SetAttribute(baseAttr(prop), v)
		end
		m[prop] = v
	end
	return v
end

-- A text outline is drawn as offset copies of the glyph UNDER its fill, so half way through a fade the dark
-- copies show through and the letters read hollow. The rim must be GONE while the fill still hides it.
local STROKE_LEAD = 2.5

local function isTextOutline(inst: Instance, prop: string): boolean
	if prop == "TextStrokeTransparency" then
		return true
	end
	if prop ~= "Transparency" then
		return false
	end
	if not (inst:IsA("UIStroke") or inst.ClassName == "UIShadow") then
		return false
	end
	local host = inst.Parent
	return host ~= nil and (host:IsA("TextLabel") or host:IsA("TextButton") or host:IsA("TextBox"))
end

type FadeEntry = { inst: Instance, prop: string, base: number, lead: boolean? }

-- Rebuilt per transition rather than cached: panels add and destroy children between opens (shop
-- grid, settings rows, backpack slots), and a stale list would leave the new ones un-faded.
local function fadeList(root: GuiObject): { FadeEntry }
	local list: { FadeEntry } = {}
	local function add(inst: Instance)
		local props = fadeProps(inst)
		if not props or inst:GetAttribute(NO_FADE_ATTR) then
			return
		end
		for _, p in props do
			local b = baseOfProp(inst, p)
			if b then
				table.insert(list, { inst = inst, prop = p, base = b, lead = isTextOutline(inst, p) or nil })
			end
		end
	end
	-- Hidden subtrees are skipped, not just their top node: a panel's off-screen half is often most of it
	-- (Settings carries six hidden tab groups, the row templates and a folder of retired art), and every
	-- entry here is a property write per frame for the whole fade.
	local function walk(node: Instance)
		for _, d in node:GetChildren() do
			if d:IsA("GuiObject") and not d.Visible then
				continue
			end
			add(d)
			walk(d)
		end
	end
	add(root)
	walk(root)
	return list
end

-- alpha 0 = exactly as authored, 1 = fully invisible.
local function applyFade(root: GuiObject, list: { FadeEntry }, alpha: number)
	local outline = math.min(alpha * STROKE_LEAD, 1)
	for _, e in list do
		local a = if e.lead then outline else alpha;
		(e.inst :: any)[e.prop] = e.base + (1 - e.base) * a
	end
	fadeAlpha[root] = alpha
end

local function stopFade(root: GuiObject)
	local c = fadeConns[root]
	if c then
		c:Disconnect()
		fadeConns[root] = nil
	end
end

-- Called once a panel is HIDDEN, so it is never left parked invisible and a collected fadeBase entry
-- re-captures AUTHORED values. fadeAlpha is cleared to nil, not 0: runFade reads nil as "fade in".
local function resetFade(root: GuiObject)
	stopFade(root)
	applyFade(root, fadeList(root), 0)
	fadeAlpha[root] = nil
end

-- Starts wherever the tree is, so an interrupted fade picks up rather than snapping. Generation-stamped.
local function runFade(root: GuiObject, to: number, duration: number, gen: number, onDone: (() -> ())?)
	stopFade(root)
	local list = fadeList(root)
	local from = fadeAlpha[root]
	if type(from) ~= "number" then
		from = 1 - to -- never faded before: come from the opposite end
	end
	if reduced or duration <= 0 then
		applyFade(root, list, to)
		if onDone then
			onDone()
		end
		return
	end
	applyFade(root, list, from)
	local t0 = os.clock()
	fadeConns[root] = RunService.RenderStepped:Connect(profiled("UIAnim fade", function()
		if root:GetAttribute("_uiAnimGen") ~= gen then
			stopFade(root) -- superseded; the newer animation owns the tree now
			return
		end
		local a = math.clamp((os.clock() - t0) / duration, 0, 1)
		applyFade(root, list, from + (to - from) * a)
		if a >= 1 then
			stopFade(root)
			if onDone then
				onDone()
			end
		end
	end))
end

-- {dampingRatio, frequencyHz}: lower damping overshoots more, higher frequency snaps harder.
-- SNAP is what makes a button feel clicky -- tune it here, not per call site. Tweener's {0.375, 4} floats.
local SNAP = { 0.55, 8 }
local POP = { 0.5, 4.4 } -- pop-in: lively overshoot then settle
local SETTLE = { 0.75, 6 } -- pop-out / retract: fast, no fussy bounce
local SOFT = { 1, 5 } -- fades: critically damped, no overshoot
local FILL = { 1, 4.5 } -- progress bars

local FLASH = TweenInfo.new(0.12, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local FLASH_COLOR = Color3.fromRGB(255, 209, 92)

local function ensureScale(gui: GuiObject): UIScale
	local s = gui:FindFirstChildOfClass("UIScale")
	if not s then
		s = Instance.new("UIScale")
		s.Parent = gui
	end
	return s
end

-- Every scale MULTIPLIES the resting size. HudScale owns that size and publishes it as _hudBase on the same
-- UIScale -- Roblox honours only one per GuiObject, so an absolute would ignore the fit on small screens.
local function baseOf(uiScale: UIScale): number
	local b = uiScale:GetAttribute("_hudBase")
	return if type(b) == "number" then b else 1
end

local function springScale(uiScale: UIScale, mult: number, preset: { number })
	uiScale:SetAttribute("_uiAnimMult", mult) -- so a resize mid-zoom recomposes instead of snapping
	local target = baseOf(uiScale) * mult
	if reduced then
		Tweener:Stop(uiScale, "Scale")
		uiScale.Scale = target
		return
	end
	Tweener:TweenBounce(uiScale, { Scale = target }, preset[1], preset[2])
end

-- The authored resting Rotation is not always 0: badges and cards are often drawn off-square.
local function spinOf(node: GuiObject): number
	local r = node:GetAttribute("_uiAnimSpin")
	if type(r) == "number" then
		return r :: number
	end
	node:SetAttribute("_uiAnimSpin", node.Rotation)
	return node.Rotation
end

-- Jump the scale with no spring (the start of a zoom, or a reduced-motion end state).
local function setScaleNow(uiScale: UIScale, mult: number)
	uiScale:SetAttribute("_uiAnimMult", mult)
	Tweener:Stop(uiScale, "Scale")
	uiScale.Scale = baseOf(uiScale) * mult
end

-- popIn/popOut can race (a panel re-opened mid-close). Each call bumps a generation stamp; a
-- pending popOut only hides if its generation is still current, so a newer popIn can cancel it.
local function bumpGen(gui: GuiObject): number
	local g = (gui:GetAttribute("_uiAnimGen") or 0) + 1
	gui:SetAttribute("_uiAnimGen", g)
	return g
end

-- Interrupt-safe, but per-NODE and shared with the motion helpers: slideIn/riseIn/sinkOut stamp the same
-- generation, so calling one on the SAME root after this kills the fade mid-flight. Move first, fade second.
function UIAnim.fadeTree(root: GuiObject, alpha: number, duration: number?, onDone: (() -> ())?)
	runFade(root, math.clamp(alpha, 0, 1), duration or ENTER_TIME, bumpGen(root), onDone)
end

-- Call by hand after any close that ends on fadeTree(root, 1); sinkOut already does it.
-- Keep `inst` at its authored transparency through every fade of the tree it sits in.
function UIAnim.noFade(inst: Instance)
	inst:SetAttribute(NO_FADE_ATTR, true)
end

-- noFade is per-NODE, so authored art built as a frame plus child images still fades around a stamp
-- that was exempted alone.
function UIAnim.noFadeTree(root: Instance)
	UIAnim.noFade(root)
	for _, d in root:GetDescendants() do
		UIAnim.noFade(d)
	end
end

function UIAnim.clearFade(root: GuiObject)
	resetFade(root)
end

-- Imported designs ship <Widget>{ Title, Effects, Main } where Main is only the hit target and its own
-- art: scaling it grows the outline and leaves the label behind, which is what a broken hover looks like.
local function motionTarget(button: GuiButton): GuiObject
	local parent = button.Parent
	if button.Name == "Main" and parent and parent:IsA("GuiObject") then
		return parent
	end
	return button
end

-- A transparent full-bleed button over the card, so hover and click land anywhere on it. It sits above every
-- descendant, so the chip it covers stops receiving input -- bind the action to this instead.
function UIAnim.cardHit(card: GuiObject): TextButton
	local existing = card:FindFirstChild("CardHit")
	if existing and existing:IsA("TextButton") then
		return existing
	end
	local top = card.ZIndex
	for _, node in card:GetDescendants() do
		if node:IsA("GuiObject") then
			top = math.max(top, node.ZIndex)
		end
	end
	local hit = Instance.new("TextButton")
	hit.Name = "CardHit"
	hit.Size = UDim2.fromScale(1, 1)
	hit.BackgroundTransparency = 1
	hit.AutoButtonColor = false
	hit.Text = ""
	hit.ZIndex = top + 1
	hit.Parent = card
	return hit
end

-- opts.target: animate a DIFFERENT node than the one taking input (a transparent overlay over the art).
-- opts.lift: slide up on hover; on a layout child the CONTENT rises, so the layout itself is left alone.
-- opts.wobble: tilt while pressed, springing back through zero on release.
-- opts.lights: authored glow nodes that rest dim and flare to their authored transparency when pointed at.
-- opts.lightDim: how far below authored they rest; raise it when the glow IS the whole reaction.
-- opts.card: a background node that scales and depresses alongside the target.
-- opts.spin: a decorative node that rotates while hovered, then unwinds home.
function UIAnim.bindButton(button: GuiButton, opts: { hover: number?, press: number?, target: GuiObject?, lift: number?, wobble: number?, lights: { GuiObject }?, lightDim: number?, card: GuiObject?, spin: GuiObject? }?): () -> ()
	opts = opts or {}
	-- Authored buttons sometimes ship Active=false, which silently blocks Activated while press feedback fires.
	button.Active = true
	local hover = opts.hover or HOVER_SCALE
	local press = opts.press or PRESS_SCALE
	local motion = opts.target or motionTarget(button)
	local scale = ensureScale(motion)
	local held = false
	local hovered = false -- pointer is over the button (mouse only; touch has no true hover)

	-- A LAYOUT CHILD cannot be moved (a layout rewrites Position every pass), so there a UIPadding shifts the
	-- card CONTENT instead, offset FROM an authored padding rather than over it.
	local lift = opts.lift
	local layoutOwned = lift ~= nil and motion.Parent ~= nil
		and motion.Parent:FindFirstChildWhichIsA("UIGridStyleLayout") ~= nil
	local liftPad: UIPadding? = nil
	if layoutOwned then
		liftPad = motion:FindFirstChildOfClass("UIPadding") or Instance.new("UIPadding")
		;(liftPad :: UIPadding).Parent = motion
	end
	local padHome = if liftPad then { top = liftPad.PaddingTop, bottom = liftPad.PaddingBottom } else nil
	local liftHome = if lift and not liftPad then motion.Position else nil
	-- The INPUT SURFACE must not ride the rise: a hit box sliding out from under a resting pointer un-hovers,
	-- falls and re-hovers forever. Counter-shifted by the same offset on the same spring.
	local hitHome = if liftPad and button ~= motion and button:IsDescendantOf(motion)
		then button.Position
		else nil

	local function springLift(up: boolean)
		if not lift then
			return
		end
		if liftPad and padHome then
			local px = if up then lift else 0
			local rise = UDim.new(0, px)
			local top, bottom = padHome.top - rise, padHome.bottom + rise
			local hit = if hitHome then (hitHome :: UDim2) + UDim2.fromOffset(0, px) else nil
			if reduced then
				Tweener:Stop(liftPad, "PaddingTop")
				Tweener:Stop(liftPad, "PaddingBottom")
				liftPad.PaddingTop, liftPad.PaddingBottom = top, bottom
				if hit then
					Tweener:Stop(button, "Position")
					button.Position = hit
				end
			else
				Tweener:TweenBounce(liftPad, { PaddingTop = top, PaddingBottom = bottom }, SNAP[1], SNAP[2])
				if hit then
					Tweener:TweenBounce(button, { Position = hit }, SNAP[1], SNAP[2])
				end
			end
			return
		end
		if not liftHome then
			return
		end
		local target = if up then (liftHome :: UDim2) - UDim2.fromOffset(0, lift) else liftHome :: UDim2
		if reduced then
			Tweener:Stop(motion, "Position")
			motion.Position = target
		else
			Tweener:TweenBounce(motion, { Position = target }, SNAP[1], SNAP[2])
		end
	end

	-- Tilt captured at bind time so a bounce always resolves back to the authored angle, not 0.
	local wobble = opts.wobble
	local rotHome = if wobble then motion.Rotation else nil
	local function springRot(deg: number)
		if not (wobble and rotHome) then return end
		if reduced then
			Tweener:Stop(motion, "Rotation")
			motion.Rotation = deg
		else
			Tweener:TweenBounce(motion, { Rotation = deg }, POP[1], POP[2])
		end
	end

	-- The authored transparency is the BRIGHT peak, so each rests +LIGHT_DIM dimmer -- a node shipped opaque
	-- cannot get brighter, and the flare would be a silent no-op.
	type Light = { inst: GuiObject, prop: string, bright: number, dim: number }
	local lights: { Light } = {}
	for _, node in opts.lights or {} do
		local prop = if node:IsA("ImageLabel") or node:IsA("ImageButton") then "ImageTransparency" else "BackgroundTransparency"
		local bright = (node :: any)[prop] :: number
		local dim = math.min(1, bright + (opts.lightDim or LIGHT_DIM))
		table.insert(lights, { inst = node, prop = prop, bright = bright, dim = dim })
		;(node :: any)[prop] = dim
	end
	local function springLights(on: boolean)
		for _, l in lights do
			local target = if on then l.bright else l.dim
			if reduced then
				Tweener:Stop(l.inst, l.prop)
				;(l.inst :: any)[l.prop] = target
			else
				Tweener:TweenBounce(l.inst, { [l.prop] = target }, SOFT[1], 8)
			end
		end
	end

	-- Card: the button's background reacts on its own UIScale — swells on hover, depresses on press.
	local card = opts.card
	local cardScale = if card then ensureScale(card) else nil
	local function springCard(mult: number)
		if cardScale then springScale(cardScale, mult, SNAP) end
	end

	-- PC only (touch has no hover). Unwinds home along the shortest path, not back through every turn.
	local spin = opts.spin
	local spinHome = if spin then spin.Rotation else nil
	local spinConn: RBXScriptConnection? = nil
	local stopSpin: () -> ()
	local function startSpin()
		if not spin or spinConn or reduced then return end
		spinConn = RunService.RenderStepped:Connect(profiled("UIAnim spin", function(dt: number)
			-- Self-terminate if the button was hidden/covered while hovered — MouseLeave won't fire
			-- there, so without this the emblem keeps spinning behind whatever panel opened over it.
			if not isHoverable(button) then
				hovered = false
				stopSpin()
				return
			end
			spin.Rotation += 36 * dt
		end))
	end
	function stopSpin()
		if spinConn then
			spinConn:Disconnect()
			spinConn = nil
		end
		if spin and spinHome then
			local wound = (spin.Rotation - spinHome) % 360
			if wound > 180 then wound -= 360 end
			spin.Rotation = spinHome + wound
			Tweener:TweenBounce(spin, { Rotation = spinHome }, SETTLE[1], SETTLE[2])
		end
	end

	local conns: { RBXScriptConnection } = {}
	table.insert(conns, button.MouseEnter:Connect(function()
		hovered = true
		if not held then springScale(scale, hover, SNAP) end
		springLift(true)
		springLights(true)
		springCard(1.05)
		startSpin()
	end))
	table.insert(conns, button.MouseLeave:Connect(function()
		hovered = false
		held = false
		springScale(scale, 1, SNAP)
		springLift(false)
		springRot(rotHome or 0)
		springLights(false)
		springCard(1)
		stopSpin()
	end))
	table.insert(conns, button.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			held = true
			springScale(scale, press, SNAP)
			springRot((rotHome or 0) + (wobble or 0))
			springLights(true) -- touch has no MouseEnter, so light up on the press itself
			springCard(0.95)
		end
	end))
	table.insert(conns, button.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			if held then
				held = false
				springScale(scale, if hovered then hover else 1, POP) -- release with a little pop
				springRot(rotHome or 0) -- untilt through zero → bounce
				springCard(if hovered then 1.05 else 1)
				if not hovered then springLights(false) end -- mouse stays lit; a lifted finger dims
			end
		end
	end))

	return function()
		for _, c in conns do c:Disconnect() end
		table.clear(conns)
		if spinConn then spinConn:Disconnect() end
		Tweener:Stop(scale, "Scale")
		if lift then Tweener:Stop(motion, "Position") end
		if wobble then Tweener:Stop(motion, "Rotation") end
		if cardScale then Tweener:Stop(cardScale, "Scale") end
		if spin then Tweener:Stop(spin, "Rotation") end
		for _, l in lights do Tweener:Stop(l.inst, l.prop) end
	end
end

function UIAnim.popIn(gui: GuiObject)
	bumpGen(gui)
	local scale = ensureScale(gui)
	setScaleNow(scale, POP_SCALE)
	gui.Visible = true
	springScale(scale, 1, POP)
end

function UIAnim.popOut(gui: GuiObject, onDone: (() -> ())?)
	local scale = ensureScale(gui)
	local gen = bumpGen(gui)
	local function finish()
		-- Stale if a popIn (or another popOut) superseded this one; leave the newer state alone.
		if gui:GetAttribute("_uiAnimGen") ~= gen then
			return
		end
		gui.Visible = false
		setScaleNow(scale, 1)
		if onDone then onDone() end
	end
	if reduced then
		finish()
		return
	end
	springScale(scale, POP_SCALE, EXIT)
	task.delay(EXIT_TIME, finish)
end

-- Slide + fade a CanvasGroup in from `dir` ("up"/"down"/"left"/"right", default "up"). offset in px.
local DIR_OFFSET: { [string]: Vector2 } = {
	up = Vector2.new(0, 1),
	down = Vector2.new(0, -1),
	left = Vector2.new(1, 0),
	right = Vector2.new(-1, 0),
}

function UIAnim.enter(group: CanvasGroup, dir: string?, offset: number?)
	local d = DIR_OFFSET[dir or "up"] or DIR_OFFSET.up
	local px = offset or 28
	local rest = group:GetAttribute("_uiAnimHome")
	local home = if typeof(rest) == "UDim2" then rest :: UDim2 else group.Position
	group:SetAttribute("_uiAnimHome", home)
	if reduced then
		spr.stop(group)
		group.Position = home
		group.GroupTransparency = 0
		group.Visible = true
		return
	end
	spr.stop(group)
	group.Position = home + UDim2.fromOffset(math.round(d.X * px), math.round(d.Y * px))
	group.GroupTransparency = 1
	group.Visible = true
	spr.target(group, POP[1], POP[2], { Position = home })
	spr.target(group, SOFT[1], SOFT[2], { GroupTransparency = 0 })
end

function UIAnim.exit(group: CanvasGroup, dir: string?, offset: number?, onDone: (() -> ())?)
	local d = DIR_OFFSET[dir or "up"] or DIR_OFFSET.up
	local px = offset or 28
	local rest = group:GetAttribute("_uiAnimHome")
	local home = if typeof(rest) == "UDim2" then rest :: UDim2 else group.Position
	local away = home + UDim2.fromOffset(math.round(d.X * px), math.round(d.Y * px))
	if reduced then
		group.Visible = false
		group.Position = home
		if onDone then onDone() end
		return
	end
	spr.target(group, SETTLE[1], SETTLE[2], { Position = away })
	spr.target(group, SOFT[1], SOFT[2], { GroupTransparency = 1 })
	spr.completed(group, function()
		group.Visible = false
		group.Position = home
		if onDone then onDone() end
	end)
end

-- onDone fires only if the fade was not re-targeted meanwhile, so an interrupted fade-out cannot run its hide.
function UIAnim.fade(group: CanvasGroup, alpha: number, snappy: boolean?, onDone: (() -> ())?)
	local target = math.clamp(alpha, 0, 1)
	if reduced then
		group.GroupTransparency = target
		if onDone then onDone() end
		return
	end
	spr.target(group, SOFT[1], if snappy then 8 else SOFT[2], { GroupTransparency = target })
	if onDone then
		spr.completed(group, function()
			if math.abs(group.GroupTransparency - target) < 0.02 then
				onDone()
			end
		end)
	end
end

-- Each node starts shrunk the same frame the call runs and springs to rest a beat after the one before.
-- An ARRAY entry scales as ONE beat (sibling layers of one card would come apart) and `spin` tilts the
-- PARENT, since rotation cannot reflow a row.
-- opts.scale: size to come in from. opts.tilt: degrees off-square, alternating. opts.preset: return spring.
type StaggerEntry = { nodes: { GuiObject }, spin: GuiObject? }
function UIAnim.staggerIn(nodes: { any }, gap: number?, opts: { scale: number?, tilt: number?, preset: { number }? }?)
	local g = gap or 0.05
	local o = opts or {}
	local from = o.scale or POP_SCALE
	local tilt = o.tilt or 0
	local preset = o.preset or POP

	local entries: { StaggerEntry } = {}
	for _, entry in nodes do
		if typeof(entry) == "Instance" then
			table.insert(entries, { nodes = { entry :: GuiObject } })
		elseif entry.nodes then
			table.insert(entries, entry)
		else
			table.insert(entries, { nodes = entry })
		end
	end

	for i, e in entries do
		local spin = if tilt ~= 0 then e.spin else nil
		for _, node in e.nodes do
			setScaleNow(ensureScale(node), if reduced then 1 else from)
		end
		if spin then
			spr.stop(spin, "Rotation")
			spin.Rotation = spinOf(spin) + (if reduced then 0 else (if i % 2 == 0 then tilt else -tilt))
		end
		if reduced then
			continue
		end
		task.delay(g * (i - 1), function()
			for _, node in e.nodes do
				if node.Parent then
					springScale(ensureScale(node), 1, preset)
				end
			end
			if spin and spin.Parent then
				spr.target(spin, preset[1], preset[2], { Rotation = spinOf(spin) })
			end
		end)
	end
end

-- `to` below 1 squashes rather than swells; `preset` overrides the return spring ({1, n} snaps back dead).
function UIAnim.punch(gui: GuiObject, to: number?, preset: { number }?)
	local scale = ensureScale(gui)
	setScaleNow(scale, to or 1.08)
	springScale(scale, 1, preset or POP)
end

-- NOTE: `pulse` drives the same UIScale every frame -- stop the pulse first, or the spring is overwritten.
function UIAnim.scaleTo(gui: GuiObject, mult: number, preset: { number }?)
	springScale(ensureScale(gui), mult, preset or SNAP)
end

-- Driven directly, not through spr: a continuous oscillation is not a move toward a target and a spring
-- would fight itself. Pauses off-screen; `floor` is the LOW end, raised to breathe around a bigger rest.
function UIAnim.pulse(gui: GuiObject, mult: number?, period: number?, floor: number?): () -> ()
	if reduced then
		return function() end
	end
	local scale = ensureScale(gui)
	local peak = mult or 1.06
	local period_ = period or 1.1
	local lo = floor or 1
	local t0 = os.clock()
	local conn: RBXScriptConnection?
	conn = RunService.RenderStepped:Connect(profiled("UIAnim pulse", function()
		if not isHoverable(gui) then
			return
		end
		local a = (math.sin((os.clock() - t0) * math.pi * 2 / period_) + 1) / 2
		scale.Scale = baseOf(scale) * (lo + (peak - lo) * a)
	end))
	return registerLoop(function()
		if conn then
			conn:Disconnect()
			conn = nil
		end
		spr.stop(scale, "Scale")
		scale.Scale = baseOf(scale)
	end)
end

local DOT_PERIOD = 1.6
local DOT_DIM = 0.65 -- how far toward invisible a dot sinks at the bottom of the wave
local DOT_PEAK, DOT_FLOOR = 1.16, 0.88

type Dot = { scale: UIScale, fade: { FadeEntry } }

local dotLoops: { [GuiObject]: () -> () } = {}

-- The wave rewrites the same property every frame, so it folds an ancestor's fade in rather than painting over it.
local function ancestorFade(node: GuiObject): number
	local worst = 0
	for _, at in visChain(node).nodes do
		local a = fadeAlpha[at]
		if type(a) == "number" and a > worst then
			worst = a
		end
	end
	return worst
end

-- Brightness carries the wave and scale only seasons it: these sit in a UIListLayout, where a big scale swing
-- shoves the others sideways. Toggled rather than restarted, or every repaint parks the wave at phase 0.
function UIAnim.dots(root: GuiObject, on: boolean)
	local live = dotLoops[root]
	if on == (live ~= nil) or (on and reduced) then
		return
	end
	if not on then
		(live :: () -> ())()
		return
	end

	local nodes: { GuiObject } = {}
	for _, child in root:GetChildren() do
		if child:IsA("GuiObject") then
			table.insert(nodes, child)
		end
	end
	table.sort(nodes, function(a, b)
		return a.Name < b.Name
	end)
	local dots: { Dot } = {}
	for _, node in nodes do
		table.insert(dots, { scale = ensureScale(node), fade = fadeList(node) })
	end
	if #dots == 0 then
		return
	end

	local t0 = os.clock()
	local conn: RBXScriptConnection? = RunService.RenderStepped:Connect(profiled("UIAnim breathe", function()
		if not isHoverable(root) then
			return
		end
		local t = os.clock() - t0
		local outer = ancestorFade(root)
		for i, dot in dots do
			local a = (math.sin((t / DOT_PERIOD - (i - 1) / #dots) * math.pi * 2) + 1) / 2
			dot.scale.Scale = baseOf(dot.scale) * (DOT_FLOOR + (DOT_PEAK - DOT_FLOOR) * a)
			local alpha = 1 - (1 - DOT_DIM * (1 - a)) * (1 - outer)
			for _, e in dot.fade do
				(e.inst :: any)[e.prop] = e.base + (1 - e.base) * alpha
			end
		end
	end))
	local gone: RBXScriptConnection?
	local stop = registerLoop(function()
		if conn then
			conn:Disconnect()
			conn = nil
		end
		if gone then
			gone:Disconnect()
			gone = nil
		end
		for _, dot in dots do
			spr.stop(dot.scale, "Scale")
			dot.scale.Scale = baseOf(dot.scale)
			for _, e in dot.fade do
				(e.inst :: any)[e.prop] = e.base
			end
		end
		dotLoops[root] = nil
	end)
	-- A slot that shrinks out of a resized card is destroyed while still waiting; without this its loop
	-- keeps the tile alive and keeps costing a frame.
	gone = root.Destroying:Connect(stop)
	dotLoops[root] = stop
end

-- Slides a gradient's highlight so the art reads as lit; a rarity ramp wants scroll(). It OSCILLATES because
-- UIGradient does not tile -- a full sweep parks the ramp's end colour across the card. Returns stop().
function UIAnim.shine(
	gradients: { UIGradient },
	opts: { amount: number?, period: number?, phase: number? }?
): () -> ()
	if reduced or gradientsOff or #gradients == 0 then
		return function() end
	end
	local o = opts or {}
	local amount = o.amount or 0.3
	local period = o.period or 2.4
	-- A reversing repeating tween, not a RenderStepped loop: no Lua per frame, and it animates in Edit mode too.
	local info = TweenInfo.new(period / 2, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true)
	local base: { Vector2 } = {}
	local tweens: { Tween } = {}
	for i, g in gradients do
		base[i] = g.Offset
		-- Offset is in the object's space, so the travel is projected onto the gradient's own angle to
		-- slide ALONG its band rather than across it.
		local rad = math.rad(g.Rotation)
		local to = g.Offset + Vector2.new(math.cos(rad), math.sin(rad)) * amount
		tweens[i] = TweenService:Create(g, info, { Offset = to })
	end
	-- Staggered by DELAYING the start, and the travel runs outward from the authored offset, so a card still
	-- waiting its turn sits at exactly the look the designer drew.
	local stopped = false
	local function play()
		if stopped then
			return
		end
		for _, t in tweens do
			t:Play()
		end
	end
	local wait_ = (o.phase or 0) * period
	if wait_ > 0 then
		task.delay(wait_, play)
	else
		play()
	end
	return registerLoop(function()
		stopped = true
		for i, t in tweens do
			t:Cancel()
			local g = gradients[i]
			if g.Parent then
				g.Offset = base[i]
			end
		end
	end, "gradient")
end

-- TURNS the angle where shine slides along it; mismatched periods stop an always-on button reading as a GIF.
-- `arc` under 360 rocks, which an asymmetric ramp needs: a full turn carries the dark end over the top.
function UIAnim.swirl(
	gradients: { UIGradient },
	opts: { arc: number?, period: number?, phase: number? }?
): () -> ()
	if reduced or gradientsOff or #gradients == 0 then
		return function() end
	end
	local o = opts or {}
	local arc = o.arc or 40
	local period = o.period or 4.7
	local full = arc >= 360
	-- A one-way spin must NOT reverse (it would unwind visibly) and must be linear, or the seam where
	-- 360 wraps to 0 shows as a hitch. A rock reverses on a Sine so it eases at each end of the swing.
	local info = if full
		then TweenInfo.new(period, Enum.EasingStyle.Linear, Enum.EasingDirection.Out, -1, false)
		else TweenInfo.new(period / 2, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true)
	local base: { number } = {}
	local tweens: { Tween } = {}
	for i, g in gradients do
		base[i] = g.Rotation
		-- The rock travels from the authored angle outward rather than either side of it, so a gradient
		-- still waiting out its phase sits at exactly the angle the designer drew.
		tweens[i] = TweenService:Create(g, info, { Rotation = g.Rotation + arc })
	end
	local stopped = false
	local function play()
		if stopped then
			return
		end
		for _, t in tweens do
			t:Play()
		end
	end
	local wait_ = (o.phase or 0) * period
	if wait_ > 0 then
		task.delay(wait_, play)
	else
		play()
	end
	return registerLoop(function()
		stopped = true
		for i, t in tweens do
			t:Cancel()
			local g = gradients[i]
			if g.Parent then
				g.Rotation = base[i]
			end
		end
	end, "gradient")
end

-- SCROLLS the palette through a band that never moves. Rewrites Color, not Offset: the stops are respaced
-- around a circle and rotated, so there is no end of the ramp to drag into view and it runs one way forever.
local CYCLE_PERIOD = 3
-- A ramp cannot be seen moving in 1/180th of its travel: the profiler showed this rail writing ~39
-- ColorSequences EVERY frame for a motion that 60 steps describes exactly as well.
local CYCLE_STEPS = 60
local cycleStep = -1
-- Two stops of the same tier can land nearer than a ColorSequence allows keypoints to be, and equal
-- times are a hard error, so a stop this close to the seam yields to it.
local CYCLE_EDGE = 1e-3

-- `key` identifies the PALETTE: twenty Legendary cards would otherwise each rebuild an identical sequence.
local cycling: { [UIGradient]: {
	colors: { Color3 },
	base: ColorSequence,
	key: string,
	shown: boolean?, -- last visibility answer; nil until the first check
	checked: number?, -- the tick it was answered on
	seen: boolean?, -- it has been under a LayerCollector at least once
} } = {}
-- The chain is cached, but the answer still costs a read per ancestor, and a ramp does not need it every tick.
local VIS_EVERY = 4
local cycleTick = 0

-- A card in a closed panel keeps its own Visible true -- it is an ANCESTOR that is off. nil means the chain
-- reached no collector: streamed out or destroyed ABOVE it, which the rail's own Parent check never sees.
local function onScreen(g: UIGradient): boolean?
	local host = g.Parent
	if not (host and host:IsA("GuiObject")) then
		return nil
	end
	local chain = visChain(host :: GuiObject)
	if not chain.collector then
		return nil
	end
	return isHoverable(host :: GuiObject)
end
local cycleConn: RBXScriptConnection? = nil
local cycleStop: (() -> ())? = nil

local function scrolled(colors: { Color3 }, progress: number): ColorSequence
	local n = #colors
	local at = (-progress * n) % n
	local i = math.floor(at) % n
	local seam = colors[i + 1]:Lerp(colors[(i + 1) % n + 1], at % 1)
	local keypoints = { ColorSequenceKeypoint.new(0, seam) }
	for k = 1, n do
		local t = (progress + (k - 1) / n) % 1
		if t > CYCLE_EDGE and t < 1 - CYCLE_EDGE then
			table.insert(keypoints, ColorSequenceKeypoint.new(t, colors[k]))
		end
	end
	table.sort(keypoints, function(a, b)
		return a.Time < b.Time
	end)
	table.insert(keypoints, ColorSequenceKeypoint.new(1, seam))
	return ColorSequence.new(keypoints)
end

local function stopCycling()
	if cycleConn then
		cycleConn:Disconnect()
		cycleConn = nil
	end
	for g, entry in cycling do
		if g.Parent then
			g.Color = entry.base
		end
		cycling[g] = nil
	end
	cycleStop = nil
end

local function startCycling()
	if cycleConn then
		return
	end
	cycleConn = RunService.RenderStepped:Connect(function()
		-- Safe here and nowhere near a remote handler: these bodies never yield, and one past a yield never closes.
		debug.profilebegin("UIAnim gradients")
		local step = math.floor((os.clock() % CYCLE_PERIOD) / CYCLE_PERIOD * CYCLE_STEPS)
		if step == cycleStep then
			debug.profileend()
			return -- the ramp has not moved far enough to look different; writing it again is free cost
		end
		cycleStep = step
		cycleTick += 1
		local progress = step / CYCLE_STEPS
		-- One sequence per PALETTE, not per gradient: six tiers can be on screen at once and every
		-- label of a tier gets the identical ramp, so building it once is the whole per-frame cost.
		local built: { [string]: ColorSequence } = {}
		local live = false
		for g, entry in cycling do
			if not g.Parent then
				cycling[g] = nil
				continue
			end
			live = true
			if entry.shown == nil or cycleTick - (entry.checked or 0) >= VIS_EVERY then
				local shown = onScreen(g)
				if shown == nil and entry.seen then
					cycling[g] = nil -- rendered once and now off the tree: streamed out under this gradient
					continue
				end
				entry.shown = shown == true
				entry.seen = entry.seen or shown ~= nil
				entry.checked = cycleTick
			end
			if not entry.shown then
				continue -- off screen; its colour is nobody's news
			end
			local seq = built[entry.key]
			if not seq then
				seq = scrolled(entry.colors, progress)
				built[entry.key] = seq
			end
			g.Color = seq
		end
		if not live and cycleStop then
			cycleStop()
		end
		debug.profileend()
	end)
	cycleStop = registerLoop(stopCycling, "gradient")
end

local function paletteKey(colors: { Color3 }): string
	local parts = table.create(#colors)
	for i, c in colors do
		parts[i] = string.format("%d.%d.%d", math.floor(c.R * 255), math.floor(c.G * 255), math.floor(c.B * 255))
	end
	return table.concat(parts, "|")
end

-- One shared loop and clock for every scrolling gradient, deliberately with no `phase`: two labels naming
-- the SAME tier that drift out of step read as two tiers. Registering twice replaces the entry, and stop()
-- is only for a gradient that OUTLIVES its animation.
function UIAnim.cycle(gradient: UIGradient, colors: { Color3 }): () -> ()
	if reduced or gradientsOff or #colors < 2 then
		return function() end
	end
	local live = cycling[gradient]
	-- Re-registering keeps the FIRST base: by now gradient.Color is a mid-scroll frame, not a ramp.
	cycling[gradient] =
		{ colors = colors, base = live and live.base or gradient.Color, key = paletteKey(colors) }
	startCycling()
	return function()
		local entry = cycling[gradient]
		if not entry then
			return
		end
		cycling[gradient] = nil
		if gradient.Parent then
			gradient.Color = entry.base
		end
		if next(cycling) == nil and cycleStop then
			cycleStop()
		end
	end
end

-- Take a gradient off the rail WITHOUT holding its stop, for a repaint by someone other than the starter.
function UIAnim.unscroll(gradient: UIGradient)
	local entry = cycling[gradient]
	if not entry then
		return
	end
	cycling[gradient] = nil
	if gradient.Parent then
		gradient.Color = entry.base
	end
	if next(cycling) == nil and cycleStop then
		cycleStop()
	end
end

-- How finely an authored ramp is sampled before it goes on the rail. `scrolled` adds two seam stops,
-- and a ColorSequence takes 20 keypoints.
local SCROLL_SAMPLES = 12

local function colorAt(seq: ColorSequence, t: number): Color3
	local keypoints = seq.Keypoints
	for i = 1, #keypoints - 1 do
		local a, b = keypoints[i], keypoints[i + 1]
		if t <= b.Time then
			local span = b.Time - a.Time
			return if span <= 0
				then b.Value
				else a.Value:Lerp(b.Value, math.clamp((t - a.Time) / span, 0, 1))
		end
	end
	return keypoints[#keypoints].Value
end

-- The RARITY look: runs whatever ramp the gradient already wears, since a painted card's body and rim are
-- not palettes anyone can name. Nothing moves but the COLOUR -- the difference from shine(), which stays
-- the default for anything that is not a tier. No `phase`: one clock, so a card's parts travel together.
function UIAnim.scroll(gradients: { UIGradient }): () -> ()
	if reduced then
		return function() end
	end
	local stops: { () -> () } = {}
	for _, gradient in gradients do
		-- Already scrolling a tier palette (RarityPaint painted it): that scroll owns the colours, and
		-- re-sampling here would capture a mid-scroll frame as the resting ramp.
		if cycling[gradient] then
			continue
		end
		local seq = gradient.Color
		local colors = table.create(SCROLL_SAMPLES)
		local flat = true
		for k = 1, SCROLL_SAMPLES do
			local c = colorAt(seq, (k - 1) / SCROLL_SAMPLES)
			colors[k] = c
			flat = flat and c == colors[1]
		end
		-- A solid plate has nothing to travel, and putting it on the rail costs a frame to redraw the
		-- one colour it already has.
		if not flat then
			table.insert(stops, UIAnim.cycle(gradient, colors))
		end
	end
	return function()
		for _, stop in stops do
			stop()
		end
	end
end

-- A node that FLOATS: rise and bank run on two waves at half rates, so the bank never lands at the same
-- point of the rise twice. `rise` is in SCALE, so a card laid out differently on a phone floats by the same
-- amount of ITSELF, and it swings either side of the authored spot rather than creeping up from it.
-- Position-driven, so the node must be absolutely positioned. opts.tiltNode banks a different node: a
-- CanvasGroup rasterises then rotates, which is softer than turning the image. Returns stop().
function UIAnim.bob(
	gui: GuiObject,
	opts: { rise: number?, period: number?, tilt: number?, phase: number?, tiltNode: GuiObject? }?
): () -> ()
	if reduced then
		return function() end
	end
	local o = opts or {}
	local rise = o.rise or 0.02
	local tilt = o.tilt or 5
	local banked = o.tiltNode or gui
	-- Radians per second, from the period the caller asked for. The bank runs at HALF this, which is
	-- what gives the drift its long, uneven-looking swing out of two plain sine waves.
	local rate = math.pi * 2 / (o.period or 2.1)
	local homePos, homeRot = gui.Position, banked.Rotation
	local t0 = os.clock() - (o.phase or 0) * (o.period or 2.1)
	local conn: RBXScriptConnection?
	conn = RunService.RenderStepped:Connect(profiled("UIAnim drift", function()
		if not isHoverable(gui) then
			return
		end
		local t = os.clock() - t0
		gui.Position = UDim2.new(homePos.X.Scale, homePos.X.Offset, homePos.Y.Scale + math.sin(t * rate) * rise, homePos.Y.Offset)
		-- sin, not cos: cos is at full deflection when t is 0, so the art would snap to one extreme the
		-- instant the panel opened instead of setting off from where it was drawn.
		banked.Rotation = homeRot + math.sin(t * rate * 0.5) * tilt
	end))
	return registerLoop(function()
		if conn then
			conn:Disconnect()
			conn = nil
		end
		if gui.Parent then
			gui.Position = homePos
		end
		if banked.Parent then
			banked.Rotation = homeRot
		end
	end)
end

-- A label already white has nowhere to highlight to, so the pass borrows its ramp's most saturated colour.
local function highlightFor(label: TextLabel): Color3
	local gradient = label:FindFirstChildOfClass("UIGradient")
	if not gradient then
		return Color3.new(1, 1, 1)
	end
	local lightest, accent, saturation = 0, nil, 0
	for _, key in gradient.Color.Keypoints do
		local c = key.Value
		local high, low = math.max(c.R, c.G, c.B), math.min(c.R, c.G, c.B)
		lightest = math.max(lightest, (high + low) / 2)
		local s = if high > 0 then (high - low) / high else 0
		if s > saturation then
			saturation, accent = s, c
		end
	end
	return if lightest > 0.85 and accent then accent else Color3.new(1, 1, 1)
end

-- A light streak crossing a label. The right one whenever the label's OWN gradient carries meaning: sliding
-- a tier ramp turns the highlight into a hue change. The streak rides a WHITE COPY parented under it,
-- because a GuiObject honours only one UIGradient. Returns stop(), now() -- now() sweeps on a text change.
function UIAnim.gleam(
	label: TextLabel?,
	opts: {
		band: number?,
		sweep: number?,
		gap: number?,
		rotation: number?,
		strength: number?,
		delay: number?,
		color: Color3?,
	}?
): (() -> (), () -> ())
	if reduced or not label then
		return function() end, function() end
	end
	local o = opts or {}
	local band = o.band or 0.09
	local rotation = o.rotation or 25

	local streak = label:Clone()
	for _, c in streak:GetChildren() do
		c:Destroy() -- the copy's job is the band; its own stroke would draw a second outline
	end
	streak.Name = "_gleam"
	streak.BackgroundTransparency = 1
	streak.TextColor3 = o.color or highlightFor(label)
	streak.TextTransparency = 0
	streak.TextStrokeTransparency = 1
	streak.Size = UDim2.fromScale(1, 1)
	-- It has to FILL the host, not hug its own text: an AutomaticSize twin sizes itself and parks at the
	-- host's top-left, so the gleam misses a word the host is centring.
	streak.AutomaticSize = Enum.AutomaticSize.None
	streak.Position = UDim2.new()
	streak.AnchorPoint = Vector2.zero
	streak.ZIndex = label.ZIndex + 1
	-- Not inherited from the label: a label that was hidden when the copy was made (an empty pedestal)
	-- would otherwise never gleam again once it came back. Hiding is the PARENT's job.
	streak.Visible = true
	streak.Parent = label

	local gradient = Instance.new("UIGradient")
	gradient.Color = ColorSequence.new(Color3.new(1, 1, 1))
	gradient.Rotation = rotation
	gradient.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(math.max(0.01, 0.5 - band), 1),
		NumberSequenceKeypoint.new(0.5, o.strength or 0.05),
		NumberSequenceKeypoint.new(math.min(0.99, 0.5 + band), 1),
		NumberSequenceKeypoint.new(1, 1),
	})
	local rad = math.rad(rotation)
	local dir = Vector2.new(math.cos(rad), math.sin(rad))
	gradient.Offset = -dir
	gradient.Parent = streak

	local text = label:GetPropertyChangedSignal("Text"):Connect(function()
		streak.Text = label.Text
	end)

	-- One-way and repeating: a highlight sliding back the way it came reads as a wiper. The band starts and ends
	-- clear of the word, so the jump home is invisible; DelayTime is the beat between passes.
	local sweep = o.sweep or 0.85
	local info = TweenInfo.new(sweep, Enum.EasingStyle.Linear, Enum.EasingDirection.Out, -1, false, o.gap or 2.6)
	local tween = TweenService:Create(gradient, info, { Offset = dir })
	-- A second, undelayed tween for now(): DelayTime applies to every play of the looping one, so
	-- replaying it to sweep on demand would sit out the whole beat first.
	local once = TweenService:Create(gradient, TweenInfo.new(sweep, Enum.EasingStyle.Linear), { Offset = dir })
	local stopped = false
	local function play()
		if not stopped then
			tween:Play()
		end
	end
	once.Completed:Connect(function(state)
		if state == Enum.PlaybackState.Completed then
			gradient.Offset = -dir
			play()
		end
	end)
	if (o.delay or 0) > 0 then
		task.delay(o.delay, play)
	else
		play()
	end

	local function now()
		if stopped then
			return
		end
		tween:Cancel() -- two tweens on one property fight; the loop resumes off once.Completed
		gradient.Offset = -dir
		once:Play()
	end

	return registerLoop(function()
		stopped = true
		tween:Cancel()
		once:Cancel()
		text:Disconnect()
		streak:Destroy()
	end),
		now
end

-- The authored resting Position, captured once (before we ever offset it) so drift animations
-- always spring back to the right spot even after an interrupted close.
local function homeOf(frame: GuiObject): UDim2
	local h = frame:GetAttribute("_uiAnimHome")
	if typeof(h) == "UDim2" then
		return h :: UDim2
	end
	frame:SetAttribute("_uiAnimHome", frame.Position)
	return frame.Position
end

-- Slide + fade ONE node in from `offset` px. Built for staggering a content swap element by element, which
-- is what makes it read as designed rather than as a repaint. Position-driven, so the node must be
-- absolutely positioned. `skipFade` moves without touching transparency: use it when the subtree runs its
-- own animation, or two RenderStepped writers fight over one property and the loser parks it.
-- opts.delay: hold off before flying in. opts.preset: the travel spring. opts.scale: arrive with WEIGHT.
-- opts.rotate: start off-square (rotation never affects AbsoluteSize, so it cannot reflow a layout).
-- opts.fadeTime: a 0.18s fade under a 1s glide leaves the node solid for 80% of the flight.
function UIAnim.slideIn(
	node: GuiObject,
	offset: Vector2,
	opts: { delay: number?, skipFade: boolean?, preset: { number }?, scale: number?, rotate: number?, fadeTime: number? }?
)
	opts = opts or {}
	local delay = opts.delay
	local skipFade = opts.skipFade
	local preset = opts.preset or POP
	local tilt = opts.rotate
	local home = homeOf(node)
	local rest = spinOf(node)
	local away = home + UDim2.fromOffset(math.round(offset.X), math.round(offset.Y))
	local uiScale = if opts.scale then ensureScale(node) else nil
	local gen = bumpGen(node)
	if reduced then
		spr.stop(node, "Position")
		spr.stop(node, "Rotation")
		node.Position = home
		node.Rotation = rest
		if uiScale then
			setScaleNow(uiScale, 1)
		end
		if not skipFade then
			runFade(node, 0, 0, gen)
		end
		return
	end
	-- Where the node sits BEFORE it travels — also where it waits out opts.delay, so a node queued for
	-- its turn is already off-screen rather than sitting at home and jumping out to fly back in.
	local function park()
		spr.stop(node, "Position")
		node.Position = away
		if tilt then
			spr.stop(node, "Rotation")
			node.Rotation = rest + tilt
		end
		if uiScale then
			setScaleNow(uiScale, opts.scale :: number)
		end
	end
	local function start()
		if node:GetAttribute("_uiAnimGen") ~= gen or not node.Parent then
			return -- superseded by a newer swap, or the panel was torn down while we waited
		end
		park()
		spr.target(node, preset[1], preset[2], if tilt then { Position = home, Rotation = rest } else { Position = home })
		if uiScale then
			springScale(uiScale, 1, preset)
		end
		if not skipFade then
			runFade(node, 0, opts.fadeTime or ENTER_TIME, gen)
		end
	end
	if delay and delay > 0 then
		if not skipFade then
			runFade(node, 1, 0, gen) -- hide NOW, so it doesn't sit lit while waiting its turn
		end
		park()
		task.delay(delay, start)
	else
		start()
	end
end

-- Rich modal entrance for a CENTER-anchored frame. `preset` drives BOTH travel and zoom, so they stay one
-- motion. opts.skipFade rises WITHOUT fading the subtree, for a panel whose contents stagger themselves --
-- otherwise two loops write one transparency per frame and the rows land wherever the loser stopped.
function UIAnim.riseIn(frame: GuiObject, drop: number?, preset: { number }?, opts: { skipFade: boolean? }?)
	local gen = bumpGen(frame)
	local home = homeOf(frame)
	local scale = ensureScale(frame)
	local p = preset or POP
	local skipFade = opts ~= nil and opts.skipFade == true
	if reduced then
		spr.stop(frame, "Position")
		setScaleNow(scale, 1)
		frame.Position = home
		frame.Visible = true
		if not skipFade then
			resetFade(frame)
		end
		return
	end
	spr.stop(frame, "Position")
	setScaleNow(scale, ZOOM_IN)
	frame.Position = home + UDim2.fromOffset(0, drop or 26)
	frame.Visible = true
	springScale(scale, 1, p)
	spr.target(frame, p[1], p[2], { Position = home })
	if not skipFade then
		runFade(frame, 0, ENTER_TIME, gen)
	end
end

-- The hide is driven by the FADE finishing, not the springs settling, so it lands on an already-invisible
-- frame. (spr reports completed only within 1/3840 of target, ~0.4s here, a quarter second of it still.)
function UIAnim.sinkOut(frame: GuiObject, drop: number?, onDone: (() -> ())?)
	local home = homeOf(frame)
	local gen = bumpGen(frame)
	local scale = ensureScale(frame)
	local function finish()
		if frame:GetAttribute("_uiAnimGen") ~= gen then
			return -- a newer riseIn took over; leave its state alone
		end
		spr.stop(frame, "Position") -- cut mid-flight, so stop the spring before restoring home
		frame.Visible = false
		frame.Position = home
		setScaleNow(scale, 1)
		resetFade(frame) -- safe now that it's hidden; see resetFade for why it isn't left faded
		if onDone then onDone() end
	end
	if reduced then
		finish()
		return
	end
	springScale(scale, ZOOM_OUT, EXIT)
	spr.target(frame, EXIT[1], EXIT[2], { Position = home + UDim2.fromOffset(0, drop or 28) })
	runFade(frame, 1, EXIT_TIME, gen, finish)
end

-- No zoom, unlike sinkOut: shrinking mid-flight looks like falling down a hole rather than off the edge.
function UIAnim.slideOut(node: GuiObject, offset: Vector2, onDone: (() -> ())?)
	local home = homeOf(node)
	local gen = bumpGen(node)
	local function finish()
		if node:GetAttribute("_uiAnimGen") ~= gen then
			return -- a newer slideIn took over; leave its state alone
		end
		spr.stop(node, "Position")
		node.Visible = false
		node.Position = home
		resetFade(node)
		if onDone then
			onDone()
		end
	end
	if reduced then
		finish()
		return
	end
	spr.target(node, EXIT[1], EXIT[2], { Position = home + UDim2.fromOffset(math.round(offset.X), math.round(offset.Y)) })
	runFade(node, 1, EXIT_TIME, gen, finish)
end

-- Only the WIDTH is progress: the quests panel draws its fill at 0.64 of the bar's height, and writing 1
-- there stretched it. The horizontal half follows the ANCHOR -- a position write on a left-anchored fill
-- slides it along the track. `instant` seats it with no travel, or an authored part-fill reads as earned.
function UIAnim.fillBar(fill: GuiObject, alpha: number, instant: boolean?)
	alpha = math.clamp(alpha, 0, 1)
	local size = UDim2.new(alpha, 0, fill.Size.Y.Scale, fill.Size.Y.Offset)
	local pos = if fill.AnchorPoint.X > 0
		then UDim2.new(alpha * fill.AnchorPoint.X, 0, fill.Position.Y.Scale, fill.Position.Y.Offset)
		else nil
	if reduced or instant then
		fill.Size = size
		if pos then
			fill.Position = pos
		end
		spr.stop(fill, "Size")
		spr.stop(fill, "Position")
		return
	end
	if pos then
		spr.target(fill, FILL[1], FILL[2], { Size = size, Position = pos })
	else
		spr.target(fill, FILL[1], FILL[2], { Size = size })
	end
end

function UIAnim.springTo(inst: Instance, props: { [string]: any }, preset: { number }?)
	if reduced then
		for k, v in props do
			(inst :: any)[k] = v
		end
		return
	end
	local p = preset or SETTLE
	spr.target(inst, p[1], p[2], props)
end

-- Forget a spring's stored motion for one property. spr keeps its own position between calls, so anything
-- else that moved it -- a hand-dragged ScrollingFrame, a clamped CanvasPosition -- makes the next call snap.
function UIAnim.reseat(inst: Instance, property: string)
	spr.stop(inst, property)
end

-- Designs author a switch as TWO frames differing only in knob position and pill colour, and swapping their
-- Visible hard-cuts. Capture both endpoints once, keep ONE live frame, and spring the knob across.

export type SwitchStates = {
	knobOn: UDim2?,
	knobOff: UDim2?,
	pillOn: Color3?,
	pillOff: Color3?,
}

local SWITCH = { 0.85, 7 } -- knob travel: quick, barely overshoots (a switch shouldn't wobble)

-- `knob` is the sliding nub, `pill` the track behind it; both default to the names this game's
-- designs use. Either state may be nil -- setSwitch computes a sane endpoint for whatever is missing.
function UIAnim.switchStates(
	onSwitch: Instance?,
	offSwitch: Instance?,
	knobName: string?,
	pillName: string?
): SwitchStates
	local kn = knobName or "Inner"
	local pn = pillName or "Main"
	local states: SwitchStates = {}
	for _, pair in { { onSwitch, true }, { offSwitch, false } } do
		local switch = pair[1] :: Instance?
		if not switch then
			continue
		end
		local knob = switch:FindFirstChild(kn)
		local pill = switch:FindFirstChild(pn)
		if knob and knob:IsA("GuiObject") then
			if pair[2] then
				states.knobOn = knob.Position
			else
				states.knobOff = knob.Position
			end
		end
		if pill and pill:IsA("GuiObject") then
			if pair[2] then
				states.pillOn = pill.BackgroundColor3
			else
				states.pillOff = pill.BackgroundColor3
			end
		end
	end
	return states
end

-- `immediate` snaps instead of springing -- use it for the first paint, when the knob still sits
-- wherever the template authored it and springing would slide every off-switch across on open.
function UIAnim.setSwitch(
	switch: Instance,
	on: boolean,
	states: SwitchStates,
	immediate: boolean?,
	knobName: string?,
	pillName: string?
)
	local knob = switch:FindFirstChild(knobName or "Inner")
	local pill = switch:FindFirstChild(pillName or "Main")
	if not (knob and knob:IsA("GuiObject")) then
		return
	end

	local pos = if on then states.knobOn else states.knobOff
	if not pos then
		-- Only one state was authored: park the knob at its own width from the matching edge.
		local half = knob.Size.X.Scale / 2
		local y = knob.Position.Y
		pos = UDim2.new(if on then 1 - half else half, 0, y.Scale, y.Offset)
	end
	local color = if on then states.pillOn else states.pillOff

	if immediate or reduced then
		knob.Position = pos
		if pill and pill:IsA("GuiObject") and color then
			pill.BackgroundColor3 = color
		end
		return
	end
	spr.target(knob, SWITCH[1], SWITCH[2], { Position = pos })
	if pill and pill:IsA("GuiObject") and color then
		spr.target(pill, SWITCH[1], SWITCH[2], { BackgroundColor3 = color })
	end
end

function UIAnim.flash(gui: GuiObject, color: Color3?)
	local stroke = gui:FindFirstChild("UIAnimFlash") :: UIStroke?
	local owned = false
	if not stroke then
		stroke = Instance.new("UIStroke")
		stroke.Name = "UIAnimFlash"
		stroke.Thickness = 3
		stroke.Parent = gui
		owned = true
	end
	stroke.Color = color or FLASH_COLOR
	stroke.Transparency = 0

	local out = TweenService:Create(stroke, FLASH, { Transparency = 1 })
	out.Completed:Connect(function()
		if owned and stroke then stroke:Destroy() end
	end)
	out:Play()
end

-- Live per-frame drivers this module owns, for _FrameProbe: a count that climbs while the screen
-- count does not is a driver whose stop was never called.
function UIAnim.census(): { [string]: number }
	local out: { [string]: number } = {}
	for _, kind in liveLoops do
		out[kind] = (out[kind] or 0) + 1
	end
	local fades = 0
	for _ in fadeConns do
		fades += 1
	end
	local dots = 0
	for _ in dotLoops do
		dots += 1
	end
	local grads = 0
	for _ in cycling do
		grads += 1
	end
	out.fade, out.dots, out.gradient = fades, dots, grads
	return out
end

return UIAnim
