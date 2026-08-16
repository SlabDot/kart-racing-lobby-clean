--!strict
--@title: Abilities.BlackHole
-- Suction pulls targets to an offset throat; a deferred pass flings survivors in LaunchRadius.

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local RunService = game:GetService("RunService")
local Players = game:GetService("Players")
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local Threat = require(script.Parent.Util:WaitForChild("Threat"))
local MatchScene = require(script.Parent.Parent:WaitForChild("MatchScene"))
local ActionFeed = require(script.Parent.Parent:WaitForChild("ActionFeed"))

local ABILITY_ID = "BlackHole"
local CONFIG = {
	SuctionDuration = 4.0,
	CollapseDuration = 0.5,
	LaunchRadius = 28,
	LaunchOutSpeed = 65,
	LaunchUpSpeed = 58,
	HoleBehindStuds = 12,
	HoleLiftStuds = 2,
	-- Distortion ramps by the AFFECTED kart's distance to the throat, not the camera —
	-- so it hits whenever you're caught, even looking away.
	DistortRadius = 45,
	DistortMaxBlur = 24,
	DistortMaxFov = 35, -- extra degrees of FOV at the centre
	GrowStartScale = 0.05, -- particle sizes start at this fraction of full
	GrowTime = 1.5,
	-- Garage resting idle only: multiplies the art's PreviewScale. If the browsing garage ever feels
	-- heavy, this is the first dial to turn down — or drop the ShowPiece entirely.
	IdleScale = 0.85,
}

local CATCH_POLL = 0.25

-- Throat offset behind + above the body. Karts drive along body-local -X, so the REAR
-- is +RightVector (LookVector is the SIDE).
-- SKIN GAMEPLAY VARIANTS. Unlike the art flags further down (Lensing / Grounded / PreviewScale /
-- Sustain / PlayAt), these change how the ability PLAYS, so they live here in the module the server
-- runs rather than as attributes on art an artist can edit. A skin listed here is a genuine
-- behavioural variant, not a reskin; anything it omits falls back to CONFIG.
local SKIN_PLAY: { [string]: { [string]: any } } = {
	-- A tornado spirals you UP its funnel; a singularity drags you flat into a point and spits you
	-- sideways. Same duration and cooldown — the difference is direction, and reach.
	BlackHole_Tornado = {
		Updraft = true,
		-- The funnel bites over a much tighter footprint than the singularity's 42-stud rim: you have
		-- to be near the twister, not merely on the same track. Nothing outside this is touched.
		CatchRadius = 21,
		WallRadius = 14, -- the funnel wall the victim orbits on; it is NOT dragged inside this
		Lift = 46, -- studs carried up the funnel while it holds you
		LaunchOutSpeed = 26, -- released mostly UP, barely outward
		LaunchUpSpeed = 104,
	},
}

local function playVariant(skinId: string?): { [string]: any }
	local v = skinId and SKIN_PLAY[skinId]
	if not v then
		return CONFIG
	end
	local merged = table.clone(CONFIG) :: any
	for k, val in v do
		merged[k] = val
	end
	return merged
end

-- Inside the throat: flat XZ reach AND under the lip. The height gate is the whole point — every
-- one of these tests used to be XZ-only, so the hole gripped, fed and flung a kart that had jumped
-- clean over it. Mirrors the same gate in the Vortex sim step (Effects), which is the authority.
local function caught(kart: Model, holePos: Vector3, radius: number, riseLimit: number?): boolean
	local pos = Karts.getPos(kart)
	if not pos then return false end
	if (pos.Y - holePos.Y) > (riseLimit or Karts.AIR_DODGE_STUDS) then return false end
	return Vector3.new(pos.X - holePos.X, 0, pos.Z - holePos.Z).Magnitude <= radius
end

local function holePosition(kart: Model?): Vector3?
	local cf = Karts.getCFrame(kart)
	if not cf then return nil end
	return cf.Position + cf.RightVector * CONFIG.HoleBehindStuds + Vector3.new(0, CONFIG.HoleLiftStuds, 0)
end

-- Toggle every emitter/light in a rig (they ship disabled). Highlights left untouched.
-- Switching ON honours a `PlayAt` (seconds) attribute on any group above the renderable, so art can
-- stage itself — the Tornado skin brings its ground wind up first, then the aura, then each funnel in
-- turn. Like `Lensing` below, the choreography travels with the art instead of living in this file.
local function playAtOf(d: Instance, root: Instance): number
	local cur: Instance? = d
	while cur and cur ~= root.Parent do
		local v = cur:GetAttribute("PlayAt")
		if typeof(v) == "number" then
			return math.max(0, v)
		end
		cur = cur.Parent
	end
	return 0
end

local function setRenderables(root: Instance, on: boolean)
	for _, d in root:GetDescendants() do
		if d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Beam") or d:IsA("Light") then
			local at = if on then playAtOf(d, root) else 0
			if at > 0 then
				task.delay(at, function()
					if d.Parent then
						(d :: any).Enabled = true
					end
				end)
			else
				(d :: any).Enabled = on
			end
		end
	end
end

local function scaleSeq(seq: NumberSequence, k: number): NumberSequence
	local kps = {}
	for _, kp in seq.Keypoints do
		table.insert(kps, NumberSequenceKeypoint.new(kp.Time, kp.Value * k, kp.Envelope * k))
	end
	return NumberSequence.new(kps)
end

-- Place an authored cosmetic at the throat: anchored, non-colliding, renderables on.
local function placeAuthored(clone: Instance?, holePos: Vector3, parent: Instance): Instance?
	if not clone then
		return nil
	end
	for _, d in clone:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
		end
	end
	if clone:IsA("Model") then
		if not clone.PrimaryPart then
			clone.PrimaryPart = clone:FindFirstChildWhichIsA("BasePart")
		end
		if clone.PrimaryPart then
			clone:PivotTo(CFrame.new(holePos))
		else
			clone:MoveTo(holePos)
		end
	elseif clone:IsA("BasePart") then
		clone.Anchored = true
		clone.CanCollide = false
		clone.CanQuery = false
		clone.CanTouch = false
		-- Move the WHOLE rig. An anchored child part does not follow its parent's CFrame, so a rig
		-- wrapped in a correcting parent (the Tornado skin, to fix its orientation) would leave the
		-- funnel sitting at its authored world position while this root teleported to the hole —
		-- reading in-game as "the VFX never played". Shift every descendant by the same delta.
		local before = clone.CFrame
		local target = CFrame.new(holePos)
		clone.CFrame = target
		local delta = target * before:Inverse()
		for _, d in clone:GetDescendants() do
			if d:IsA("BasePart") then
				d.CFrame = delta * d.CFrame
			end
		end
	end
	clone.Parent = parent
	setRenderables(clone, true)
	return clone
end

return Runtime.compile({
	Id = "BlackHole",
	Name = "Black Hole",
	Icon = "🕳️",
	Image = "rbxassetid://121319091771472",
	Description = "Creates a black hole that pulls in nearby racers before launching them away",
	Cooldown = 34.0,
	Shape = "self",

	-- Resting piece: a small singularity idling where the real one opens. Reads the SAME art flags the
	-- Preview does (`Grounded` plants a tornado on the floor, `PreviewScale` is the art's own showroom
	-- size), so a skin that already tunes itself for the garage needs nothing extra here — and the
	-- Tornado skin, whose VFX child is named "Tornado" rather than "BlackHole", resolves through
	-- anchorPiece's first-child fallback.
	--
	-- IdleScale on top of PreviewScale because a resting piece has to be quieter than a played one:
	-- this art is 79 emitters and it sits on screen the whole time you browse, not for one 4s clip.
	ShowPiece = {
		-- The rig is already black, so the standard locked blackout erases it entirely. Lift the lock
		-- tone far enough that the swirl still reads as a hole against the garage.
		lockShade = Color3.fromRGB(126, 120, 146),
		build = function(kart: Model, kit: any): Instance?
			local vfxFolder = Assets.getFolder(ABILITY_ID, "VFX", Karts.getSkin(kart, ABILITY_ID))
			local grounded = vfxFolder ~= nil and vfxFolder:GetAttribute("Grounded") == true
			local authored = vfxFolder and vfxFolder:GetAttribute("PreviewScale")
			local base = if typeof(authored) == "number" then authored else 0.5
			return kit.anchorPiece("BlackHole", if grounded then "ground" else "above", base * CONFIG.IdleScale)
		end,
	},

	Steps = {},

	OnServerActivated = function(ownerId: number)
		local activator = Karts.findByOwner(ownerId)
		local holePos = holePosition(activator)
		if not holePos then return end

		-- Which VARIANT this cast plays. Read on the SERVER off the attribute the server itself
		-- stamped at spawn, so it can't be spoofed from a client.
		local play = playVariant(Karts.getSkin(activator, ABILITY_ID))

		local stamped: { any } = {}
		for _, opp in Karts.opponents(ownerId) do
			if play.Updraft then
				-- Twister, not Vortex: a vortex exists to collapse you to its throat (130 studs/sec of
				-- radial pull), so composing it with a lift still reads as being swallowed. Twister
				-- HOLDS the funnel wall and climbs it instead. It gates on nothing itself, hence the
				-- catch check here — without it the funnel hoisted every kart on the map.
				if caught(opp.kart, holePos, play.CatchRadius) then
					Effects.twister(opp.kart, holePos, play.WallRadius, play.Lift, CONFIG.SuctionDuration)
					ActionFeed.report(ownerId, opp.ownerId, ABILITY_ID)
				end
			elseif not Effects.isImmune(opp.kart) then
				Effects.singularity(opp.kart, holePos, CONFIG.SuctionDuration)
				table.insert(stamped, opp)
			end
		end

		-- The singularity is stamped on EVERY opponent and the sim's rim decides who it actually
		-- grips, so the feed can't be written at stamp time — that named the whole lobby as absorbed.
		-- Poll the same rim for the life of the field instead, which also catches a racer who drives
		-- into it late. ActionFeed collapses repeats within a cast, so re-reporting is free.
		if #stamped > 0 then
			task.spawn(function()
				local deadline = os.clock() + CONFIG.SuctionDuration
				repeat
					for _, opp in stamped do
						if not opp.body.Parent then continue end
						if caught(opp.kart, holePos, Effects.VORTEX_RADIUS) then
							ActionFeed.report(ownerId, opp.ownerId, ABILITY_ID)
						end
					end
					task.wait(CATCH_POLL)
				until os.clock() >= deadline
			end)
		end

		task.delay(CONFIG.SuctionDuration, function()
			for _, opp in Karts.opponents(ownerId) do
				if not opp.body.Parent then continue end
				-- Twister and Vortex both ease the victim down on expiry; clearing early would drop it
				-- from the top of the funnel, so only the non-lifting Vortex is cut here.
				if not play.Updraft then
					Effects.clear(opp.kart, "Vortex")
				end
				-- The twister carried its own victims up the funnel, so the height gate can't apply to
				-- the release — that IS the payoff. The singularity keeps it: whoever jumped out isn't flung.
				local rise = if play.Updraft then math.huge else nil
				if not caught(opp.kart, holePos, CONFIG.LaunchRadius, rise) then continue end
				local away = (Karts.getPos(opp.kart) or opp.body.Position) - holePos
				local flat = Vector3.new(away.X, 0, away.Z)
				local dir = if flat.Magnitude > 1e-3 then flat.Unit else Vector3.new(1, 0, 0)
				Effects.fling(opp.kart, dir, play.LaunchOutSpeed, play.LaunchUpSpeed)
			end
		end)
	end,

	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local activator = kartModel or Karts.findByOwner(ownerId)
		local holePos = holePosition(activator)
		if not holePos then return end

		local skinId = Karts.getSkin(activator, ABILITY_ID)
		local scope = Scope.new()

		-- Grounded art (the Tornado funnel) plants on the FLOOR and rises, rather than hanging at the
		-- singularity's hover height. Visual only — the server's pull/fling still anchors on the
		-- untouched holePos, so the skin stays cosmetic and can't diverge from what everyone else sees.
		local vfxFolder = Assets.getFolder(ABILITY_ID, "VFX", skinId)
		if vfxFolder and vfxFolder:GetAttribute("Grounded") == true then
			local groundDrop = CONFIG.HoleLiftStuds
			local body = Karts.getBody(activator)
			if body then
				groundDrop += body.Size.Y * 0.5
			end
			holePos -= Vector3.new(0, groundDrop, 0)
		end

		local spawned: { Instance } = {}

		-- One holder so a single ScaleTo grows the whole hole as it forms.
		local holder = Instance.new("Model")
		holder.Name = "BlackHoleFX"
		local anchor = Instance.new("Part")
		anchor.Size = Vector3.new(0.2, 0.2, 0.2)
		anchor.Transparency = 1
		anchor.Anchored = true
		anchor.CanCollide = false
		anchor.CanQuery = false
		anchor.CanTouch = false
		anchor.CFrame = CFrame.new(holePos)
		anchor.Parent = holder
		holder.PrimaryPart = anchor

		local function add(clone: Instance?)
			local placed = placeAuthored(clone, holePos, holder)
			if placed then
				table.insert(spawned, placed)
			end
		end

		add(Assets.get(ABILITY_ID, "Models/BlackholeAura", skinId))
		if vfxFolder then
			for _, child in vfxFolder:GetChildren() do
				add(child:Clone())
			end
		end
		-- The screen warp below reads as a SINGULARITY. A skin whose look isn't one (Tornado)
		-- opts out with a `Lensing = false` attribute on its VFX folder, so the flag travels
		-- with the art instead of this file knowing skin ids.
		local lensing = not (vfxFolder and vfxFolder:GetAttribute("Lensing") == false)

		holder.Parent = MatchScene.localVfxParent()
		Threat.mark(holder, ownerId)
		scope:Add(holder)

		-- Ramp every emitter's particle SIZE up over GrowTime; ScaleTo doesn't reliably
		-- shrink particle sizes (the dominant visual), so we size-ramp the emitters.
		local growEmitters: { { e: ParticleEmitter, base: NumberSequence } } = {}
		for _, d in holder:GetDescendants() do
			if d:IsA("ParticleEmitter") then
				table.insert(growEmitters, { e = d, base = d.Size })
				d.Size = scaleSeq(d.Size, CONFIG.GrowStartScale)
			end
		end
		local growElapsed = 0
		local growSampleAccum = 0
		local GROW_UPDATE = 1 / 15 -- scaleSeq rebuilds a NumberSequence per emitter; 15 Hz is a smooth ramp
		local growConn: RBXScriptConnection
		growConn = RunService.Heartbeat:Connect(function(dt)
			growElapsed += dt
			local a = math.clamp(growElapsed / CONFIG.GrowTime, 0, 1)
			growSampleAccum += dt
			if growSampleAccum >= GROW_UPDATE or a >= 1 then
				growSampleAccum = 0
				local f = CONFIG.GrowStartScale + (1 - CONFIG.GrowStartScale) * a
				for _, rec in growEmitters do
					if rec.e.Parent then
						rec.e.Size = scaleSeq(rec.base, f)
					end
				end
			end
			if a >= 1 then
				growConn:Disconnect()
			end
		end)
		scope:Add(growConn)

		-- Parent the hum to a spawned part so it's positional; not Assets.playSound, whose
		-- Debris timer would cut a looped sound short.
		local humAnchor: BasePart? = nil
		for _, inst in spawned do
			if inst:IsA("BasePart") then
				humAnchor = inst
				break
			elseif inst:IsA("Model") and inst.PrimaryPart then
				humAnchor = inst.PrimaryPart
				break
			end
		end
		if humAnchor then
			local hum = Assets.get(ABILITY_ID, "Sounds/Hum", skinId)
			if hum and hum:IsA("Sound") then
				hum.Looped = true
				hum.Parent = humAnchor
				hum:Play()
				scope:Add(hum)
			end
		end

		-- Local "gravitational lensing": ramp blur + grade + FOV warp by how close THIS
		-- client's kart is to the throat. Only whoever the hole can actually pull sees it —
		-- not the caster, not their team.
		local lp = Players.LocalPlayer
		if lensing and RunService:IsClient() and lp and lp.UserId ~= ownerId
			and not Karts.isFriendly(ownerId, Karts.findByOwner(lp.UserId))
		then
			local localKart = Karts.findByOwner(lp.UserId)
			local Lighting = game:GetService("Lighting")
			local blur = Instance.new("BlurEffect")
			blur.Size = 0
			blur.Parent = Lighting
			local cc = Instance.new("ColorCorrectionEffect")
			cc.Parent = Lighting
			scope:Add(blur)
			scope:Add(cc)
			-- The FOV warp is fed to KartCamera via an attribute; clear it on cleanup.
			scope:Add(function()
				if localKart then localKart:SetAttribute("BlackHoleWarpFov", 0) end
			end)
			local lastT = -1
			scope:Connect(RunService.RenderStepped, function()
				local myBody = Karts.getBody(localKart)
				if not myBody then return end
				local myPos = Karts.getPos(localKart) or myBody.Position
				local d = (myPos - holePos).Magnitude
				local t = 1 - math.clamp(d / CONFIG.DistortRadius, 0, 1)
				-- Cleared the lip: the pull no longer has you, so neither should the warp.
				if (myPos.Y - holePos.Y) > Karts.AIR_DODGE_STUDS then t = 0 end
				-- Skip the property + attribute writes when the distortion hasn't meaningfully moved (far
				-- from the hole, or stationary), so we're not re-stamping identical values every frame.
				if math.abs(t - lastT) < 0.002 then return end
				lastT = t
				blur.Size = t * CONFIG.DistortMaxBlur
				cc.Brightness = -0.25 * t
				cc.Contrast = 0.35 * t
				cc.Saturation = -0.7 * t
				if localKart then
					localKart:SetAttribute("BlackHoleWarpFov", t * CONFIG.DistortMaxFov)
				end
			end)
		end

		-- Collapse: stop the emitters so the particles fade, then free everything.
		task.delay(CONFIG.SuctionDuration, function()
			for _, inst in spawned do
				if inst.Parent then
					setRenderables(inst, false)
				end
			end
			scope:CleanAfter(CONFIG.CollapseDuration)
		end)
	end,

	Preview = function(kart, kit, ctx)
		local pull = CONFIG.SuctionDuration
		kit.sound("Hum", 1.0)

		local cf, size = kart:GetBoundingBox()
		-- A singularity FLOATS, a tornado STANDS: art that reads as a ground funnel sets `Grounded` on
		-- its VFX folder and gets planted on the podium floor instead, and takes the rising showcase
		-- below rather than the imploding one. Flag travels with the art, same as `Lensing`.
		local vfxFolder = Assets.getFolder(ABILITY_ID, "VFX", Karts.getSkin(kart, ABILITY_ID))
		local grounded = vfxFolder ~= nil and vfxFolder:GetAttribute("Grounded") == true
		local LIFT = if grounded then -size.Y * 0.5 else size.Y * 0.9

		-- Hide the showroom kart for the whole pull so the singularity + the orbiting mini karts own
		-- the shot. The tornado KEEPS it: watching the kart get hauled up the funnel is the showcase.
		-- (Fade BEFORE the VFX mounts so the singularity's host part isn't caught by it.)
		if not grounded then
			kit.fade(1, 0.2, pull)
		end

		-- 0.5 keeps the DEFAULT singularity's 42-stud RocksEffect from swallowing the camera; art whose
		-- authored size already suits the showroom overrides it on its VFX folder.
		local previewScale = vfxFolder and vfxFolder:GetAttribute("PreviewScale")
		kit.vfxAt(
			"BlackHole",
			CFrame.new(cf.Position + Vector3.new(0, LIFT, 0)),
			-- The funnel outlasts the pull so it's still dissipating while the kart comes back down;
			-- cutting it at `pull` left the kart falling through empty air.
			if grounded then pull + 0.9 else pull,
			if typeof(previewScale) == "number" then previewScale else 0.5
		)

		if grounded then
			-- TORNADO — the whole beat reads BOTTOM-UP, the opposite of the singularity's implosion.
			-- The funnel builds from the floor (its own PlayAt staging brings ground wind, then aura,
			-- then each up-funnel in turn) while the kart — alone in the middle of it, no orbiting
			-- pack — is dragged off the podium, spun, and hauled skyward, then dropped as it lets go.
			-- The collapse shudder lives INSIDE this anim: kit.shake would cancel it (both drive
			-- setOffset through the same anim token), exactly as cam.shake would cancel a camera shot.
			local RISE = size.Y * 3.2
			local settle = 1.4 -- the descent needs room; a short linear drop reads as a hard cut
			kit.anim(pull + settle, function(_, el)
				local climb = math.clamp(el / pull, 0, 1) ^ 2 -- slow drag at first, then whipped up
				local lift, sway = RISE * climb, 0
				local spinRate, tilt = 0.3 + climb, math.rad(16) * climb
				if el > pull then
					-- Released: hangs for a beat, drops under gravity (c^2), then rocks to a stop
					-- instead of snapping to rest. Spin and tilt bleed off across the same window so
					-- nothing stops dead at the moment it lands.
					local c = math.clamp((el - pull) / settle, 0, 1)
					local ease = 1 - (1 - c) * (1 - c) * (1 - c) -- cubic ease-out on the release
					lift = RISE * climb * (1 - c * c)
					sway = math.sin(el * 26) * 0.7 * (1 - ease)
					spinRate = (0.3 + climb) * (1 - ease)
					tilt = math.rad(16) * climb * (1 - ease) + math.rad(3) * math.sin(el * 14) * (1 - ease)
				end
				return CFrame.new(sway, lift, 0)
					* CFrame.Angles(math.rad(9) * climb * (if el > pull then 1 - (el - pull) / settle else 1),
						math.rad(200) * el * spinRate, tilt)
			end)
		else
			-- Three mini karts caught in the singularity's orbit, spiralling in as it winds up, then
			-- flung out when the horizon collapses — the showcase read of what the ability does to a
			-- pack. They orbit at the SAME lift so the singularity sits in the middle of the pack.
			kit.orbiters({ count = 3, scale = 0.3, dur = pull, up = LIFT })
			-- Collapse: just the jolt. The authored VFX carries the visuals — no procedural purple
			-- flash/ring on top of it.
			task.delay(pull, function()
				kit.shake(2.6, CONFIG.CollapseDuration + 0.2)
			end)
		end
	end,
})
