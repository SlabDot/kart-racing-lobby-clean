--!strict
-- Slow + wobble are deliberately MILD (never a freeze — game-feel rule).

local Debris = game:GetService("Debris")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local TweenService = game:GetService("TweenService")

local MatchScene = require(script.Parent.Parent:WaitForChild("MatchScene"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local ActionFeed = require(script.Parent.Parent:WaitForChild("ActionFeed"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))
local Threat = require(script.Parent.Util:WaitForChild("Threat"))

local ABILITY_ID = "DiscoFever"

local CONFIG = {
	Radius = 40,
	Duration = 8, -- party length: ball, music, dance-notes, and the sway all run this long
	-- Nobody in the party gets slowed to a crawl — they get a speed CEILING, as a fraction of their own
	-- kart's top speed. The caster is immune: they drive through their own party untouched.
	SpeedCapFactor = 0.6,
	-- The kart WEAVES; it does not spin. A constant yaw rate (what Effects.tumble does, and what this
	-- used to stamp at 160°/s) is a donut held for the whole party — undriveable. Oscillating the yaw
	-- fights your steering instead: integrating the sine bounds the heading to ~SwayRate/SwayFreq off
	-- where you pointed it (~19° here) instead of letting it run away. Raise SwayRate for a wider
	-- weave; raise SwayFreq for a twitchier, NARROWER one (the two divide).
	SwayRate = math.rad(85),
	SwayFreq = 4.5,

	-- DRIFT-CAST: hold Shift as you cast and the ball is launched off the kart to hang where you threw
	-- it — the party detaches into a fixed zone instead of following you around. Same "drift = special
	-- variant" idiom as NitroBoost's drift-nitro (see zoneOrigin for how the branch is synced).
	ZoneBallHeight = 26,
	ZoneRiseTime = 0.7,
	BallHeight = 15,
	-- The garage showpiece hangs far lower than the race ball. The podium lens frames a single kart
	-- from ~28 studs at a 44° FOV — barely 11 studs of half-frame — so a 15-stud hang puts the ball
	-- off the top of the screen with nothing to tell you it's there.
	ShowpieceBallHeight = 8,
	BallScale = 0.5,
	VfxScale = 0.5,
	SpinRate = math.rad(140),
}

local BALL_PATH = "Models/Sphere"
local NOTES_PATH = "VFX/ToPlayers"
local DANCER_SOUND = "Sounds/ToPlayers"

-- Re-scan cadence for who's in the party. Per-frame is pointless for a 34-stud radius — a kart at top
-- speed crosses ~2 studs in this window, so the notes still land the moment you pull alongside.
local SCAN_INTERVAL = 0.15

-- Was this a drift-cast, and if so where does the party pin? Read from `act` — the cast-time snapshot
-- the server sanitizes and hands to every client verbatim, which is exactly what it's for ("context-
-- variant/combo abilities pick the same branch everywhere"). The replicated `Drifting` attribute would
-- race: it can flip false between the cast and a remote client reading it, leaving that client showing
-- a following ball while the server pinned a zone. Nil = a normal party, which follows the caster.
local function zoneOrigin(ctx: Karts.ForceCtx?, epicentreId: number): Vector3?
	if not (ctx and (ctx :: any).act and (ctx :: any).act.drift == true) then return nil end
	return Karts.getPos(Karts.findByOwner(epicentreId))
end

local function scaleParticleSizes(root: Instance, factor: number)
	for _, d in root:GetDescendants() do
		if d:IsA("ParticleEmitter") then
			local pts = {}
			for _, k in d.Size.Keypoints do
				table.insert(pts, NumberSequenceKeypoint.new(k.Time, k.Value * factor, k.Envelope * factor))
			end
			d.Size = NumberSequence.new(pts)
		end
	end
end

-- The ball is a single part for most skins, but a skin can ship a multi-part Model instead (the Sun's
-- flare + core). These three keep the hang/spin loops from caring which it is.
local function ballParts(ball: Instance): { BasePart }
	if ball:IsA("BasePart") then return { ball } end
	local out: { BasePart } = {}
	for _, d in ball:GetDescendants() do
		if d:IsA("BasePart") then table.insert(out, d) end
	end
	return out
end

local function poseBall(ball: Instance, cf: CFrame)
	if ball:IsA("Model") then
		ball:PivotTo(cf)
	else
		(ball :: BasePart).CFrame = cf
	end
end

-- A flat sprite ball (the Sun) can't yaw like the disco ball -- it would turn edge-on twice a turn.
-- `FaceCamera` on the model keeps its face to the viewer and spends the spin as roll in its own plane,
-- so the rays sweep instead. The model's PrimaryPart must front the sprite: local X is its face normal.
local function spunCFrame(ball: Instance, base: CFrame, spin: number): CFrame
	if not (ball:IsA("Model") and ball:GetAttribute("FaceCamera")) then
		return base * CFrame.Angles(0, spin, 0)
	end
	local cam = workspace.CurrentCamera
	local pos = base.Position
	local toCam = if cam then cam.CFrame.Position - pos else Vector3.zAxis
	toCam = if toCam.Magnitude < 1e-3 then Vector3.zAxis else toCam.Unit
	local up = if math.abs(toCam.Y) > 0.99 then Vector3.xAxis else Vector3.yAxis
	local side = toCam:Cross(up).Unit
	return CFrame.fromMatrix(pos, toCam, side:Cross(toCam).Unit) * CFrame.Angles(spin, 0, 0)
end

-- A Sound needs a part to be spatial; parented to a Model it plays flat everywhere.
local function ballHost(ball: Instance): BasePart?
	if ball:IsA("Model") and ball.PrimaryPart then return ball.PrimaryPart end
	return ballParts(ball)[1]
end

-- Everything on the ball that GLOWS or throws light, switched as one. The lobby event's ball arrives
-- bare and only becomes a party once it is down (DiscoPartyController), and a ball whose emitters were
-- destroyed instead of disabled could never be turned back on.
local function setBallVfx(ball: Instance, on: boolean)
	for _, d in ball:GetDescendants() do
		if d:IsA("ParticleEmitter") or d:IsA("Beam") or d:IsA("Trail") or d:IsA("Light") then
			d.Enabled = on
		end
	end
end

local function newBall(skinId: string?, parent: Instance?): Instance?
	local sphere = Assets.get(ABILITY_ID, BALL_PATH, skinId)
	if not sphere then return nil end
	-- ScaleTo already carries the emitters (Size and Speed) with the mesh, so VfxScale is the
	-- single-part path only -- applying both shrinks a Model skin's particles off its own art.
	if sphere:IsA("Model") then
		sphere:ScaleTo(sphere:GetScale() * CONFIG.BallScale)
	elseif sphere:IsA("BasePart") then
		sphere.Size *= CONFIG.BallScale
		scaleParticleSizes(sphere, CONFIG.VfxScale)
	else
		sphere:Destroy()
		return nil
	end
	for _, p in ballParts(sphere) do
		p.CanCollide = false
		p.CanQuery = false
		p.CanTouch = false
		p.Massless = true
		p.Anchored = true
	end
	sphere.Parent = parent or MatchScene.localVfxParent()
	return sphere
end

-- Drift-cast: the ball is thrown clear of the kart and left hanging over `origin`, marking a zone that
-- no longer follows anyone. Rises out of the kart, then just spins in place.
--
-- `life` nil = the CALLER owns it, the same contract dropBallAbove states -- which is what lets the
-- lobby's Disco Party hang one over the hole for as long as the event runs. `parent` likewise: the
-- viewer's VFX folder is swept when a match scene is torn down, and a lobby fixture must outlive that.
-- `arc` overrides the cast's own rise with any travel between two heights above `origin` -- the lobby
-- event hands it a DESCENT (high above the hole down to the hang), which is the same interpolation
-- read backwards. Nil keeps the drift-cast rise every race path expects.
export type Arc = { from: number, to: number, time: number }

local function launchBallAt(origin: Vector3, skinId: string?, life: number?, parent: Instance?, arc: Arc?): Instance?
	local sphere = newBall(skinId, parent)
	if not sphere then return nil end
	local fromY = origin.Y + (if arc then arc.from else CONFIG.BallHeight)
	local toY = origin.Y + (if arc then arc.to else CONFIG.ZoneBallHeight)
	local span = if arc then math.max(arc.time, 0.01) else CONFIG.ZoneRiseTime
	task.spawn(function()
		local spin = 0
		local t0 = os.clock()
		while sphere.Parent do
			local dt = RunService.Heartbeat:Wait()
			spin += CONFIG.SpinRate * dt
			local a = math.clamp((os.clock() - t0) / span, 0, 1)
			a = a * a * (3 - 2 * a)
			poseBall(sphere, spunCFrame(sphere, CFrame.new(origin.X, fromY + (toY - fromY) * a, origin.Z), spin))
		end
	end)
	if life then
		Debris:AddItem(sphere, life)
	end
	return sphere
end

-- `lockY` holds the ball at its starting altitude and tracks only the kart's horizontal position — used
-- in the garage preview, where the showroom kart bounces/sways in place (kit.bounce/kit.wobble) and a
-- body-relative ball would bob with it. In a match the kart travels, so the ball rides body.CFrame.
-- `life` nil = the ball is NOT auto-cleaned and the caller owns it (the garage showpiece, which
-- lives until the selection changes). `height` overrides the race hang so the showpiece can sit low
-- enough for the podium lens, which frames far tighter than a race camera.
local function dropBallAbove(
	body: BasePart,
	skinId: string?,
	life: number?,
	lockY: boolean?,
	height: number?
): Instance?
	local sphere = newBall(skinId)
	if not sphere then return nil end
	local hang = height or CONFIG.BallHeight

	-- Anchored + posed each frame (not welded) so the ball can spin in place while following the kart.
	-- The loop ends on its own once the sphere is destroyed, which is how the showpiece stops.
	task.spawn(function()
		local spin = 0
		local baseY = body.Position.Y + hang
		while sphere.Parent and body.Parent do
			local dt = RunService.Heartbeat:Wait()
			spin += CONFIG.SpinRate * dt
			if lockY then
				poseBall(sphere, spunCFrame(sphere, CFrame.new(body.Position.X, baseY, body.Position.Z), spin))
			else
				poseBall(sphere, spunCFrame(sphere, body.CFrame * CFrame.new(0, hang, 0), spin))
			end
		end
	end)
	if life then
		Debris:AddItem(sphere, life)
	end
	return sphere
end

-- What an affected racer WEARS while they're in the party: the notes VFX, plus a bed on their own
-- body if the skin authors one (the Sun's fire crackle — the base disco has no per-dancer sound and
-- stays silent). Not playSound: that helper's own timer would cut a loop short, and this one has to
-- last exactly as long as they keep dancing.
local function danceOn(victimBody: BasePart, skinId: string?, life: number?): { Instance }
	local worn: { Instance } = {}
	local span = life or CONFIG.Duration
	local notes = Assets.get(ABILITY_ID, NOTES_PATH, skinId)
	if notes and notes:IsA("Attachment") then
		notes.CFrame = CFrame.new(0, 2.5, 0)
		notes.Parent = victimBody
		Debris:AddItem(notes, span)
		table.insert(worn, notes)
	end
	local bed = Assets.get(ABILITY_ID, DANCER_SOUND, skinId)
	if bed and bed:IsA("Sound") then
		bed.Looped = true
		bed.Parent = victimBody
		bed:Play()
		Debris:AddItem(bed, span)
		table.insert(worn, bed)
	end
	return worn
end

local function stopDancing(worn: { Instance })
	for _, inst in worn do
		if inst.Parent then inst:Destroy() end
	end
end

local MUSIC_NAME = "DiscoMusic"
local SUN_GLARE = Color3.fromRGB(255, 238, 46)

-- What the stand-in victim DOES in the garage preview, per skin: the base party is a dance (bounce on
-- the bar, hips after), the Sun scorches instead — it sags under the glare, then shimmers in the heat.
-- Look only; the slow + weave the ability actually stamps are the same under every skin.
type Choreo = { beat: number, steps: { { at: number, run: (any) -> () } } }

local BASE_CHOREO: Choreo = {
	beat = 1.6,
	steps = {
		{ at = 0, run = function(kit) kit.bounce(2.5, 2, 0.85) end },
		{ at = 0.9, run = function(kit) kit.wobble(15, 0.85) end },
	},
}

local SKIN_CHOREO: { [string]: Choreo } = {
	DiscoFever_Sun = {
		beat = 2.2,
		steps = {
			{ at = 0, run = function(kit)
				kit.flash(SUN_GLARE, 0.5)
				kit.lean(7, 0, 0.45, 0.5)
			end },
			{ at = 1.4, run = function(kit) kit.shake(0.6, 0.8) end },
		},
	},
}

-- Play the disco track (spatial, from the party epicentre) for the whole party, then fade it out as the
-- effect ends. We manage the Sound directly instead of Assets.playSound: that helper auto-cleans at
-- max(TimeLength + 0.25, 5), and TimeLength reads 0 until the asset finishes loading, so the FIRST cast
-- of a session would cut the music off at the 5s floor. Looped so it fills any Duration regardless of
-- the clip's own length.
local function playMusic(body: BasePart, skinId: string?, life: number?): Sound?
	local sound = Assets.get(ABILITY_ID, "Sounds/" .. MUSIC_NAME, skinId)
	if not (sound and sound:IsA("Sound")) then return nil end
	sound.Looped = true
	sound.Parent = body
	sound:Play()
	task.delay(life or CONFIG.Duration, function()
		if not sound.Parent then return end
		TweenService:Create(sound, TweenInfo.new(0.5), { Volume = 0 }):Play()
		Debris:AddItem(sound, 0.6)
	end)
	return sound
end

return {
	Id = "DiscoFever",
	Name = "Dance Party",
	Icon = "🪩",
	Image = "rbxassetid://103028396841056",
	Description = "A disco ball appears above your kart, making nearby racers lose control.",
	-- 21 + the 4s charged for an 8s party = the 25s wait this ability is tuned for. Raising Duration
	-- lengthens the wait unless this comes down with it.
	Cooldown = 21.0,
	-- The recharge runs from the end of the party, not from the press.
	ActiveSeconds = CONFIG.Duration,
	Shape = "aoe",
	Config = CONFIG,

	-- Selecting the ability in the garage hangs the real disco ball overhead, already spinning, before
	-- anything is played. It hovers and turns, which a static mount can't express, so this one builds
	-- itself: lockY keeps it centred above the kart instead of orbiting with the turntable, and no
	-- life is passed — AbilityPreviews.clearShowpiece owns it, and the spin loop ends by itself once
	-- the ball is destroyed. Skin-aware through the same getSkin the race path uses.
	-- The lobby's Disco Party event (DiscoPartyService) hangs this same ball over a fixed point in the
	-- world -- the hole it rises out of -- for as long as the event runs. Same contract as ShowPiece,
	-- at a PLACE instead of a kart: no life and its own parent, so the event owns it and the spin loop
	-- ends by itself once it is destroyed. Exported rather than reimplemented so the event's ball is
	-- the ability's ball, skins and all.
	Beacon = {
		hang = function(origin: Vector3, parent: Instance?, skinId: string?, arc: Arc?): Instance?
			return launchBallAt(origin, skinId, nil, parent, arc)
		end,
		vfx = setBallVfx,
		-- The disco track, spatial from `host`, fading out `life` seconds in. nil host means the caller
		-- found no part to hang it on, which is silence rather than a flat sound playing everywhere.
		music = function(host: BasePart?, life: number?, skinId: string?): Sound?
			return if host then playMusic(host, skinId, life) else nil
		end,
		host = ballHost,
	},

	ShowPiece = {
		build = function(kart: Model): Instance?
			local body = Karts.getBody(kart)
			if not body then
				return nil
			end
			return dropBallAbove(body, Karts.getSkin(kart, ABILITY_ID), nil, true, CONFIG.ShowpieceBallHeight)
		end,
	},

	-- Garage preview: drop the real ball spinning overhead + put the aura VFX ON the showroom kart
	-- itself (in a match those land on nearby ENEMIES — here the kart is the stand-in victim), then
	-- run the skin's choreography. Ball/aura are tagged so the next preview wipes them instantly.
	Preview = function(kart: Model, kit: any, _ctx: any)
		local body = Karts.getBody(kart)
		if not body then return end
		local skinId = Karts.getSkin(kart, ABILITY_ID)
		local PREVIEW_LIFE = 6 -- keep in step with AbilityPreviews.PREVIEW_DUR.DiscoFever

		-- Tagged AbilityPreviewFX (PreviewKit.TAG) so the next preview's tag-wipe clears them instantly.
		local ball = dropBallAbove(body, skinId, PREVIEW_LIFE, true)
		if ball then
			CollectionService:AddTag(ball, "AbilityPreviewFX")
		end
		local worn = danceOn(body, skinId, PREVIEW_LIFE)
		for _, inst in worn do
			CollectionService:AddTag(inst, "AbilityPreviewFX")
		end

		kit.sound(MUSIC_NAME, 0.8) -- resolves through the skin: the disco track, or the Sun's sunrise

		-- Each motion cancels the last (one offset channel), so a bar is a sequence, never a chord. The
		-- tagged ball/aura double as the liveness signal: once the next preview's tag-wipe destroys them,
		-- a queued step must NOT fire or it would fight that ability's choreography.
		local live: Instance? = ball or worn[1]
		local function dead(): boolean
			return live ~= nil and live.Parent == nil
		end
		local choreo = (skinId and SKIN_CHOREO[skinId]) or BASE_CHOREO
		local function bar()
			for _, step in choreo.steps do
				task.delay(step.at, function()
					if dead() then return end
					step.run(kit)
				end)
			end
		end
		bar()
		for t = choreo.beat, PREVIEW_LIFE - 1, choreo.beat do
			task.delay(t, bar)
		end
	end,

	OnServerActivated = function(ownerId: number, ctx: Karts.ForceCtx?)
		-- Everyone, not just who's in range right now: the aura is radius-gated per tick on each
		-- victim's own client, so this stamp is "eligible to dance", not "dancing".
		local epicentreId = if ctx and ctx.forcedVictimId then ctx.forcedVictimId else ownerId
		local opts = {
			radius = CONFIG.Radius,
			rate = CONFIG.SwayRate,
			freq = CONFIG.SwayFreq,
			capFactor = CONFIG.SpeedCapFactor,
			duration = CONFIG.Duration,
			pos = zoneOrigin(ctx, epicentreId),
		}
		for _, opp in Karts.opponents(ownerId) do
			Effects.disco(opp.kart, epicentreId, opts)
		end

		-- The stamp hits everyone and the aura's own radius gate decides who actually dances, so the
		-- feed can't be written at stamp time — that named the whole lobby. Poll the same radius the
		-- gate uses (following the epicentre unless the party was pinned), which also catches a racer
		-- who drives in late. ActionFeed collapses repeats within a cast, so re-reporting is free.
		task.spawn(function()
			local deadline = os.clock() + CONFIG.Duration
			repeat
				local origin = opts.pos or Karts.getPos(Karts.findByOwner(epicentreId))
				if origin then
					for _, opp in Karts.opponents(ownerId) do
						if not opp.body.Parent then continue end
						local pos = Karts.getPos(opp.kart) or opp.body.Position
						-- Flat, not 3D: the Disco kind's own gate ignores height, so a kart on a bridge
						-- over the party is dancing and the feed has to agree.
						local flat = Vector3.new(pos.X - origin.X, 0, pos.Z - origin.Z)
						if flat.Magnitude <= CONFIG.Radius then
							ActionFeed.report(ownerId, opp.ownerId, ABILITY_ID)
						end
					end
				end
				task.wait(SCAN_INTERVAL)
			until os.clock() >= deadline
		end)
	end,

	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?, ctx: Karts.ForceCtx?)
		local epicentreId = if ctx and ctx.forcedVictimId then ctx.forcedVictimId else ownerId
		local kart = Karts.findByOwner(epicentreId)
		local body = Karts.getBody(kart)
		if not (kart and body) then return end
		local skinId = Karts.getSkin(kart, ABILITY_ID)

		-- Drift-cast: throw the ball clear and leave the party pinned where it was cast. Music rides the
		-- BALL so a detached zone keeps thumping from the zone, not from the caster driving off.
		local zone = zoneOrigin(ctx, epicentreId)
		-- Life passed explicitly: a nil life now means "caller owns it", which is the garage showpiece.
		local ball = if zone then launchBallAt(zone, skinId, CONFIG.Duration) else dropBallAbove(body, skinId, CONFIG.Duration)
		-- The ball IS the zone (a drift-cast one is left hanging where it was thrown), so it is the thing
		-- worth marking rather than the caster who has driven off.
		Threat.mark(ball, ownerId)
		playMusic(if zone and ball then ballHost(ball) or body else body, skinId)

		-- The notes track the AURA, not the cast: karts driving into the party pick them up, karts
		-- driving out drop them — mirroring the radius gate the Disco effect kind runs for the wobble.
		-- Every client runs this over every dancer, so the notes are visible to all, not just the victim.
		local scope = Scope.new()
		local dancing: { [Model]: { Instance } } = {}
		local endsAt = os.clock() + CONFIG.Duration
		local nextScan = 0

		scope:Add(function()
			for kart_, worn in dancing do
				stopDancing(worn)
				dancing[kart_] = nil
			end
		end)

		scope:Connect(RunService.Heartbeat, function()
			if os.clock() < nextScan then return end
			nextScan = os.clock() + SCAN_INTERVAL

			local origin = zone or Karts.getPos(Karts.findByOwner(epicentreId))
			if not origin then return end

			local inRange: { [Model]: boolean } = {}
			for _, opp in Karts.opponentsInRadius(origin, ownerId, CONFIG.Radius) do
				inRange[opp.kart] = true
				if not dancing[opp.kart] then
					-- Life is the party's REMAINING time, not Duration: a late joiner's notes must still
					-- perish with the party, not outlive it by however long it took them to arrive.
					local worn = danceOn(opp.body, skinId, math.max(0.1, endsAt - os.clock()))
					if #worn > 0 then dancing[opp.kart] = worn end
				end
			end

			for kart_, worn in dancing do
				if not inRange[kart_] or not worn[1].Parent then
					stopDancing(worn)
					dancing[kart_] = nil
				end
			end
		end)
		scope:CleanAfter(CONFIG.Duration)
	end,
}
