--!strict
--@title: OtherPlayersController
--[[@description:
	The rear-threat markers: one authored StarterGui.OtherPlayers.PlayerSign per thing closing on you
	from BEHIND, inside RANGE_STUDS — every other kart on your layer, plus every ability hazard an enemy
	has left in your path. Each carries a face and a live distance, so "someone is on my tail" and "the
	rocket is 20m out, shield NOW" are the same readout.

	BEHIND, never "near". A sign is up only while the target is on the wrong side of YOUR kart's nose;
	the moment they overtake you it goes. Ahead-of-you is what the windscreen already shows.

	The sign is a pin that points DOWN at what it marks, so placement is a bearing: it slides along the
	bottom band by the camera-relative angle to the target (dead behind = centre, level with you = the
	screen edge) and tilts its tip toward them. Camera-relative for the DRAWING, kart-relative for the
	behind/ahead GATE — the gate is a fact about the race, the placement is a fact about the view, and
	tying both to the camera made the marker vanish whenever the player looked around.

	Hazards arrive through the shared `Threat` tag, so this file knows no ability by name: traps, thrown
	projectiles, rockets, the BlackHole and the Disco zone each mark themselves with their CASTER at the
	point they enter the world. Whose it is, is the whole question — colour says friend or foe, and a
	hazard of your own or a team-mate's is dropped rather than drawn, because friendly fire is off
	everywhere and a marker for something that cannot touch you is a warning about nothing.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local MatchScene = Import("Scripts/MatchScene")
local MatchLayer = Import("Scripts/MatchLayer")
local Network = Import("Scripts/Network")
local Enums = Import("Scripts/Enums")
local Karts = Import("Scripts/Abilities/Util/Karts")
local Threat = Import("Scripts/Abilities/Util/Threat")
local DisplayName = Import("Scripts/DisplayName")
local RarityText = Import("RarityText")
local InputMode = Import("InputMode")
local UI = Import("UI")

local OtherPlayersController = {}

local SCREEN_NAME = "OtherPlayers"
local TEMPLATE_NAME = "PlayerSign"

local RANGE_STUDS = 100
local MAX_SIGNS = 3
local RESCAN = 0.1

-- Studs are shown as metres: the art reads "3m" and the range the feature was specced at (100) is the
-- stud figure. One knob if that ever has to become a real conversion.
local STUDS_PER_METRE = 1

-- Hysteresis on the overtake, as the dot of the flat direction-to-target against the kart's nose. A
-- target sitting exactly abeam otherwise blinks the sign on and off every frame.
local BEHIND_ENTER = -0.02
local BEHIND_EXIT = 0.14

-- THE BAND. x is driven by bearing: dead behind sits at centre, abeam pins to +/- EDGE_X. y sits above
-- the 0.97-anchored bottom clusters (AbilityBar tops out at 0.85 — see docs/responsive-ui).
local EDGE_X = 0.42
local FAR_Y, NEAR_Y = 0.74, 0.78
local MIN_GAP = 0.13 -- two targets on the same bearing are pushed apart rather than stacked
local MAX_TILT = 22 -- degrees the pin leans toward its target at the edge

-- SIZE = proximity x fit x device, all through the UIScale, which docs/responsive-ui names as the one
-- sanctioned runtime sizing channel (the authored Size is never touched).
--
--   proximity — the readable one: a sign swells as its target closes. Eased, so the growth is spent on
--     the last stretch (where "he is right behind me" has to land) rather than over the full 100 studs.
--   fit       — the sign is Width-dominant, so its HEIGHT is a function of ASPECT: the same authored
--     footprint is 0.21 of a 4:3 tablet's height and 0.34 of a 21:9 phone's. MAX_HEIGHT caps what one
--     marker may occupy, which is what stops a wide phone wearing it across a third of the screen.
--   device    — touch hardware gets a further trim. The cap above is aspect-driven and a phone is not
--     merely a wide screen, it is a small one held close with the driving controls already on it, so
--     the same fraction of height reads as far bigger there. isTouchDevice(), not isTouch(): this is a
--     question about the HARDWARE, not about which input the player last used.
--
-- Together: ~10% of screen height at closest on a desktop, ~8% on a phone or tablet, roughly half that
-- out at 100 studs.
local FAR_SCALE, NEAR_SCALE = 0.45, 0.8
local SCALE_EASE = 1.5
local MAX_HEIGHT = 0.13 -- of viewport height, at NEAR_SCALE
local MIN_FIT = 0.3
local TOUCH_SHRINK = 0.8

local SMOOTH_RATE = 12 -- exponential follow on x/y; a kart weaving behind you swings the bearing hard

-- WHOSE IT IS, not how close: blue for your own team, red for an enemy and for anything an enemy threw.
-- Colour answers friend-or-foe and nothing else — the SIZE already carries urgency (it swells as the
-- target closes) and the number itself is the distance, so spending colour on range too would say the
-- same thing twice and leave the one question a glance has to answer unanswered.
--
-- Both are tier ramps off the one authored sheet (RarityConfig, via RarityText), scrolling on UIAnim's
-- shared rail — borrowed for their PALETTE, not their meaning. Inventing a blue and a red here would be
-- a second sheet to keep in step with that one.
local TIER_ALLY = "Rare" -- cyan → blue
local TIER_ENEMY = "Mythic" -- red → black

local player = Players.LocalPlayer

local template: ImageLabel? = nil
local layer: Frame? = nil

-- The authored footprint, read off the template once: Size.X.Scale and the aspect its constraint locks.
local spanX = 0
local aspect = 1
-- ...and the authored Position's pixel offsets, which are the designer's and are carried through every
-- placement rather than flattened away.
local homeOffset = Vector2.zero

type Sign = {
	root: ImageLabel,
	avatar: ImageLabel,
	distance: TextLabel,
	scale: UIScale,
	tier: string?,
	x: number?,
	y: number?,
}

local pool: { Sign } = {}
local signOf: { [Instance]: Sign } = {}
local behind: { [Instance]: boolean } = {}

local racing = false

local function flat(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

-- How much of the viewport's HEIGHT one sign would take at NEAR_SCALE, and the shrink that keeps it
-- inside MAX_HEIGHT. 1 on anything squarer than the cap.
local function viewportFit(viewport: Vector2): number
	if spanX <= 0 or aspect <= 0 or viewport.Y <= 0 then
		return 1
	end
	local heightFrac = spanX / aspect * (viewport.X / viewport.Y)
	local fit = if heightFrac <= MAX_HEIGHT then 1 else math.max(MAX_HEIGHT / heightFrac, MIN_FIT)
	return if InputMode.isTouchDevice() then fit * TOUCH_SHRINK else fit
end

-- NOT BEFORE GO. On the grid the field is packed and stationary, so every kart is "behind" someone and
-- the screen fills with markers about a race that has not started. In a match that means the Racing
-- phase; training and lobby free-roam have no phases at all, so there is nothing to wait for there.
local function armed(): boolean
	if MatchLayer.isMatch(MatchLayer.viewLayer(player)) then
		return racing
	end
	return true
end

local function newSign(): Sign?
	local tpl, parent = template, layer
	if not (tpl and parent) then
		return nil
	end
	local root = tpl:Clone()
	root.Name = "Sign"
	root.Visible = false
	root.Parent = parent

	local avatar = root:FindFirstChild("Avatar")
	local distance = root:FindFirstChild("Distance")
	if not (avatar and avatar:IsA("ImageLabel") and distance and distance:IsA("TextLabel")) then
		root:Destroy()
		return nil
	end
	local scale = root:FindFirstChildOfClass("UIScale") or Instance.new("UIScale")
	scale.Parent = root

	-- The gradient itself is RarityText's to create and own; it also whitens the text, which a ramp has
	-- to sit over to read true.
	local sign: Sign = { root = root, avatar = avatar, distance = distance, scale = scale }
	table.insert(pool, sign)
	return sign
end

local function hideAll()
	for _, sign in pool do
		sign.root.Visible = false
	end
	table.clear(signOf)
end

type Target = {
	key: Instance,
	pos: Vector3,
	dist: number,
	avatarId: number,
	hazard: boolean,
	ally: boolean,
}

local function collect(myKart: Model, myPos: Vector3, nose: Vector3): { Target }
	local out: { Target } = {}

	local function consider(key: Instance, pos: Vector3, avatarId: number, hazard: boolean, ally: boolean)
		local delta = flat(pos - myPos)
		local dist = (pos - myPos).Magnitude
		if dist > RANGE_STUDS or delta.Magnitude < 1e-3 then
			behind[key] = nil
			return
		end
		local dot = delta.Unit:Dot(nose)
		local was = behind[key] == true
		local now = if was then dot < BEHIND_EXIT else dot < BEHIND_ENTER
		behind[key] = now or nil
		if now then
			table.insert(out, {
				key = key, pos = pos, dist = dist, avatarId = avatarId, hazard = hazard, ally = ally,
			})
		end
	end

	-- Allies and shielded karts included (this is a readout, not a target list); cloaked ones are not,
	-- or the marker would announce the one ability whose whole point is that you cannot see them.
	for _, opp in Karts.opponents(player.UserId, false, true, true) do
		consider(opp.kart, opp.pos, DisplayName.avatarIdFor(opp.kart),
			false, Karts.areAllies(myKart, opp.kart))
	end

	-- Ability hazards, off the shared Threat tag: traps, thrown projectiles, rockets, the BlackHole and
	-- the Disco zone all mark themselves, so nothing here knows an ability by name. Each is stamped with
	-- its CASTER, which is the only thing that decides whose it is.
	for _, inst in Threat.each() do
		local pos = if inst.Parent then Threat.positionOf(inst) else nil
		if not pos then
			behind[inst] = nil
			continue
		end
		local ownerId = Threat.ownerOf(inst)
		local ownerKart = if ownerId then MatchScene.findByOwner(ownerId) else nil
		-- Your own and a team-mate's are skipped outright rather than drawn in the ally colour: friendly
		-- fire is off everywhere (Karts.isFriendly), so neither can touch you and a marker for one is a
		-- warning about nothing.
		if ownerId == player.UserId or Karts.areAllies(myKart, ownerKart) then
			behind[inst] = nil
			continue
		end
		consider(inst, pos, if ownerKart then DisplayName.avatarIdFor(ownerKart) else 0, true, false)
	end

	table.sort(out, function(a, b)
		return a.dist < b.dist
	end)
	while #out > MAX_SIGNS do
		behind[out[#out].key] = nil
		table.remove(out)
	end
	return out
end

local targets: { Target } = {}
local placed: { number } = {}

local function refresh(dt: number)
	local myKart = MatchScene.findByOwner(player.UserId)
	local cf = Karts.getCFrame(myKart)
	local camera = Workspace.CurrentCamera
	if not (myKart and cf and camera and template) then
		hideAll()
		return
	end

	-- Kart forward is -Body.RightVector here, not LookVector.
	local nose = flat(-cf.RightVector)
	if nose.Magnitude < 1e-3 then
		hideAll()
		return
	end
	nose = nose.Unit

	local look = flat(camera.CFrame.LookVector)
	local right = flat(camera.CFrame.RightVector)
	if look.Magnitude < 1e-3 or right.Magnitude < 1e-3 then
		hideAll()
		return
	end
	look, right = look.Unit, right.Unit

	local myPos = cf.Position
	local alpha = 1 - math.exp(-dt * SMOOTH_RATE)
	local fit = viewportFit(camera.ViewportSize)
	table.clear(placed)

	local live: { [Instance]: boolean } = {}
	local taken: { [Sign]: boolean } = {}
	for _, sign in signOf do
		taken[sign] = true
	end

	local function claim(key: Instance): Sign?
		local sign = signOf[key]
		if sign then
			return sign
		end
		for _, candidate in pool do
			if not taken[candidate] then
				sign = candidate
				break
			end
		end
		sign = sign or newSign()
		if not sign then
			return nil
		end
		taken[sign] = true
		signOf[key] = sign
		sign.x, sign.y = nil, nil
		return sign
	end

	for _, target in targets do
		local dir = flat(target.pos - myPos)
		if dir.Magnitude < 1e-3 then
			continue
		end
		dir = dir.Unit

		local sign = claim(target.key)
		if not sign then
			break
		end
		live[target.key] = true

		-- 0 = dead ahead, +/-180 = dead behind. Everything from abeam forward pins to the edge.
		local bearing = math.deg(math.atan2(dir:Dot(right), dir:Dot(look)))
		local swing = 1 - math.clamp((math.abs(bearing) - 90) / 90, 0, 1)
		local x = 0.5 + (if bearing >= 0 then 1 else -1) * swing * EDGE_X

		for _, other in placed do
			local gap = x - other
			if math.abs(gap) < MIN_GAP then
				x += (MIN_GAP - math.abs(gap)) * (if gap >= 0 then 1 else -1)
			end
		end
		x = math.clamp(x, 0.5 - EDGE_X, 0.5 + EDGE_X)
		table.insert(placed, x)

		local closeness = (1 - math.clamp(target.dist / RANGE_STUDS, 0, 1)) ^ SCALE_EASE
		local y = FAR_Y + (NEAR_Y - FAR_Y) * closeness

		sign.x = if sign.x then sign.x + (x - sign.x) * alpha else x
		sign.y = if sign.y then sign.y + (y - sign.y) * alpha else y

		local root = sign.root
		-- SCALE components only: the authored Position's OFFSET is the designer's pixel nudge and this
		-- has no business rewriting it (UDim2.fromScale would zero it every frame).
		root.Position = UDim2.new(sign.x :: number, homeOffset.X, sign.y :: number, homeOffset.Y)

		local tilt = -((sign.x :: number) - 0.5) / EDGE_X * MAX_TILT
		root.Rotation = tilt
		-- The PIN leans; its contents do not. Rotation is inherited, so the face and the number have to
		-- be counter-rotated or a marker out at the edge is read at 22 degrees.
		sign.distance.Rotation = -tilt
		sign.avatar.Rotation = -tilt

		sign.scale.Scale = (FAR_SCALE + (NEAR_SCALE - FAR_SCALE) * closeness) * fit
		sign.distance.Text = `{math.max(0, math.round(target.dist / STUDS_PER_METRE))}m`
		sign.avatar.Image = if target.avatarId > 0
			then `rbxthumb://type=AvatarHeadShot&id={target.avatarId}&w=150&h=150`
			else ""

		local tier = if target.ally then TIER_ALLY else TIER_ENEMY
		if sign.tier ~= tier then
			sign.tier = tier
			RarityText.paint(sign.distance, tier)
		end
		root.Visible = true
	end

	for key, sign in signOf do
		if not live[key] then
			sign.root.Visible = false
			signOf[key] = nil
		end
	end
end

function OtherPlayersController:Init()
	local screen = UI.wait(SCREEN_NAME, 20)
	if not (screen and screen:IsA("ScreenGui")) then
		warn(`[OtherPlayers] StarterGui.{SCREEN_NAME} missing; rear markers are disabled`)
		return
	end
	local tpl = screen:FindFirstChild(TEMPLATE_NAME)
	if not (tpl and tpl:IsA("ImageLabel")) then
		warn(`[OtherPlayers] {SCREEN_NAME}.{TEMPLATE_NAME} missing; rear markers are disabled`)
		return
	end
	tpl.Visible = false
	template = tpl :: ImageLabel
	spanX = tpl.Size.X.Scale
	homeOffset = Vector2.new(tpl.Position.X.Offset, tpl.Position.Y.Offset)
	local ratio = tpl:FindFirstChildOfClass("UIAspectRatioConstraint")
	aspect = if ratio then ratio.AspectRatio else 1

	-- Full-bleed holder: HudScale auto-binds a screen's own children, and a per-frame Position write on
	-- a bound frame fights its re-basing. Descendants of a full-bleed frame are left alone.
	local holder = Instance.new("Frame")
	holder.Name = "Signs"
	holder.BackgroundTransparency = 1
	holder.Size = UDim2.fromScale(1, 1)
	holder.Parent = screen
	layer = holder

	UI.register(SCREEN_NAME, { show = { match = true, training = true } })
end

function OtherPlayersController:Start()
	if not template then
		return
	end

	Network.OnClientEvent("RoundPhase"):Connect(function(payload)
		racing = type(payload) == "table" and payload.phase == Enums.Phase.Racing
	end)

	task.spawn(function()
		while true do
			task.wait(RESCAN)
			local myKart = MatchScene.findByOwner(player.UserId)
			local cf = Karts.getCFrame(myKart)
			if myKart and cf and armed() then
				local nose = flat(-cf.RightVector)
				targets = if nose.Magnitude > 1e-3 then collect(myKart, cf.Position, nose.Unit) else {}
			elseif #targets > 0 then
				targets = {}
				table.clear(behind)
			end
		end
	end)

	RunService.RenderStepped:Connect(refresh)
end

return OtherPlayersController
