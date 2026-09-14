--!strict
--@title: KartRollController
--[[@description:
	A hard hit tumbles the kart where it is: every viewer turns the drawn kart over with decaying hops and sets
	it back upright on its own heading, timed off KartHealthService's RollAt. The sim keeps moving the kart the
	whole time (dazed), so nothing teleports and the hand-back to driving is continuous.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local SoundKit = require(ReplicatedStorage.Scripts.SoundKit)
local VFX = require(ReplicatedStorage.Scripts.Abilities.Util.VFX)
local Karts = require(ReplicatedStorage.Scripts.Abilities.Util.Karts)
local Config = require(ReplicatedStorage.Config.KartHealthConfig)
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Conns = Import("Conns")
local CameraShake = Import("CameraShake")
local ChassisTilt = Import("ChassisTilt")
local KartImpactFXController = require(script.Parent.KartImpactFXController)

local KartRollController = {}

local STALE_SECONDS = 1
-- A roll this client predicted for a kart it hit waits this long for the server's stamp, then unwinds.
local CONFIRM_SECONDS = 0.6
local CANCEL_SECONDS = 0.3
-- The server's stamp for a kart we already rolled locally is the same hit arriving late: never play it twice.
local PREDICT_REPLAY_SECONDS = 3
-- A prediction takes the server's variant only this early, while it has barely turned.
local ADOPT_BEFORE_SHARE = 0.15
-- The hops land between these shares of `seconds`, leaving the start to tip over and the end to settle.
local HOP_FROM_SHARE = 0.08
local HOP_TO_SHARE = 0.78

local HIT_SHAKE = 0.4
local LAND_SHAKE = 0.6
local LAND_PITCH_STEP = 0.07
local DUST_COLOR = Color3.fromRGB(190, 170, 140)
local DUST_STUDS = 16
-- On its side or roof and on the road: sliding metal.
local SCRAPE_UPRIGHT = 0.35
local SCRAPE_MAX_HOP = 0.3
local SCRAPE_MIN_SPEED = 10
local SCRAPE_FULL_SPEED = 60
local SCRAPE_VOLUME = 0.7
local INFERNO_BURN_SCALE = 1.4

local SLAM_SOUND, SLAM_ID = "Car Slam", "rbxassetid://86557030712478"
local SCRAPE_SOUND, SCRAPE_ID = "Car Scrape", "rbxassetid://111539387147437"
local SCREECH_SOUND, SCREECH_ID = "Tire Screech", "rbxassetid://115262469683867"
local SPARK_TEXTURE = "rbxasset://textures/particles/sparkles_main.dds"
local SPARK_COLOR = Color3.fromRGB(255, 200, 90)

type Roll = {
	kart: Model,
	body: BasePart,
	own: boolean,
	startedAt: number,
	seconds: number,
	speed: number,
	axis: Vector3,
	angle: number,
	hop: number,
	bounce: number,
	-- hop k lands at marks[k + 1]; marks[1] is when the first one leaves the road.
	marks: { number },
	landed: number,
	centre: Vector3,
	half: Vector3,
	upY: number,
	hopNow: number,
	confirmBy: number?,
	cancelAt: number?,
	explosive: boolean,
	burning: Attachment?,
	scrape: Sound,
	sparks: ParticleEmitter,
	sparkAtt: Attachment,
}

local localPlayer = Players.LocalPlayer
local rng = Random.new()
local rolls: { [Model]: Roll } = {}
local predictedAt: { [Model]: number } = setmetatable({}, { __mode = "k" }) :: any
local stepConn: RBXScriptConnection? = nil

local function oneShot(name: string, id: string, parent: Instance, volume: number, speed: number?)
	local sound = SoundKit.get(name) or SoundKit.fromId(id)
	sound.Volume = volume
	sound.PlaybackSpeed = speed or rng:NextNumber(0.9, 1.1)
	sound.Parent = parent
	sound:Play()
	SoundKit.reap(sound, sound.PlaybackSpeed)
end

local function plan(r: Roll, variant: Config.RollVariant, speed: number, side: number)
	local turns = Config.rollTurns(variant, speed)
	-- Body space: forward is -X and world-right is -Z, so tipping over to the right is a negative turn about X.
	local axis, sign = Vector3.xAxis, -side
	if variant.axis == "flip" then
		axis, sign = Vector3.zAxis, 1
	elseif variant.axis == "flat" then
		axis, sign = Vector3.yAxis, side
	elseif variant.axis == "tumble" then
		axis, sign = Vector3.new(-side, 0.6, 0.35 * side).Unit, 1
	end
	r.seconds = variant.seconds
	r.speed = speed
	r.axis = axis
	r.angle = sign * turns * 2 * math.pi
	r.hop = variant.hop
	r.bounce = variant.bounce
	-- Airtime goes as the square root of height, so each smaller hop is also a quicker one.
	local weights = 0
	for k = 1, variant.hops do
		weights += variant.bounce ^ ((k - 1) * 0.5)
	end
	local from = variant.seconds * HOP_FROM_SHARE
	local span = variant.seconds * (HOP_TO_SHARE - HOP_FROM_SHARE)
	table.clear(r.marks)
	r.marks[1] = from
	for k = 1, variant.hops do
		from += span * variant.bounce ^ ((k - 1) * 0.5) / weights
		r.marks[k + 1] = from
	end
end

local function hopHeight(r: Roll, t: number): number
	local marks = r.marks
	for k = 1, #marks - 1 do
		local a, b = marks[k], marks[k + 1]
		if t < a then
			return 0
		end
		if t < b then
			local s = (t - a) / (b - a)
			return 4 * r.hop * r.bounce ^ (k - 1) * s * (1 - s)
		end
	end
	return 0
end

local function landedBy(r: Roll, t: number): number
	local n = 0
	for k = 2, #r.marks do
		if t >= r.marks[k] then
			n = k - 1
		end
	end
	return n
end

-- Called by ChassisTilt every frame; smootherstep starts and ends the turn at rest, so neither end pops.
local function poseOf(r: Roll, now: number): CFrame?
	local t = now - r.startedAt
	local fade = 1
	local cancelAt = r.cancelAt
	if cancelAt then
		fade = 1 - (now - cancelAt) / CANCEL_SECONDS
		if fade <= 0 then
			return nil
		end
	elseif t >= r.seconds then
		return nil
	end
	local u = math.clamp(t / r.seconds, 0, 1)
	local eased = u * u * u * (u * (u * 6 - 15) + 10)
	local rot = CFrame.fromAxisAngle(r.axis, r.angle * eased * fade)
	local hop = hopHeight(r, t) * fade
	-- Lowest corner of the turned box, so an edge or the roof rests on the road instead of sinking into it.
	local half = r.half
	local lift = math.abs(rot.XVector.Y) * half.X + math.abs(rot.YVector.Y) * half.Y
		+ math.abs(rot.ZVector.Y) * half.Z - half.Y
	r.upY = rot.YVector.Y
	r.hopNow = hop
	local c = r.centre
	return CFrame.new(c.X, c.Y + lift + hop, c.Z) * rot * CFrame.new(-c.X, -c.Y, -c.Z)
end

local function ignite(r: Roll)
	if r.explosive then
		return
	end
	r.explosive = true
	r.burning = KartImpactFXController.burn(r.body, INFERNO_BURN_SCALE)
	KartImpactFXController.inferno(r.kart, r.body, r.own)
end

local function finish(r: Roll)
	if rolls[r.kart] == r then
		rolls[r.kart] = nil
		ChassisTilt.roll(r.kart, nil)
	end
	r.scrape:Destroy()
	r.sparkAtt:Destroy()
	if r.burning then
		r.burning:Destroy()
	end
	if next(rolls) == nil and stepConn then
		stepConn:Disconnect()
		stepConn = nil
	end
end

local function step()
	local now = os.clock()
	for kart, r in rolls do
		if not kart.Parent or not r.body.Parent then
			finish(r)
			continue
		end
		local confirmBy = r.confirmBy
		if confirmBy and now > confirmBy then
			r.confirmBy = nil
			r.cancelAt = now
		end
		local t = now - r.startedAt
		local cancelAt = r.cancelAt
		if (cancelAt and now - cancelAt >= CANCEL_SECONDS) or (not cancelAt and t >= r.seconds) then
			finish(r)
			continue
		end

		local landed = if cancelAt then r.landed else landedBy(r, t)
		while r.landed < landed do
			r.landed += 1
			local fade = r.bounce ^ (r.landed - 1)
			local pos = r.body.Position
			-- Each landing a step higher and quieter: PAM, pam, pam.
			oneShot(SLAM_SOUND, SLAM_ID, r.body, 0.35 + 0.55 * fade, 0.85 + LAND_PITCH_STEP * r.landed)
			VFX.burstRing(pos - Vector3.new(0, r.half.Y, 0), DUST_COLOR, 2, DUST_STUDS * (0.4 + 0.6 * fade), 0.45)
			if r.own then
				CameraShake.impulse(LAND_SHAKE * fade)
			end
			if r.explosive and r.landed == 1 then
				KartImpactFXController.infernoPop(pos, r.own)
			end
		end

		local speed = r.speed * (1 - (1 - Config.RollKeepSpeed) * math.clamp(t / r.seconds, 0, 1))
		local scraping = not cancelAt and r.upY < SCRAPE_UPRIGHT and r.hopNow < SCRAPE_MAX_HOP
			and speed > SCRAPE_MIN_SPEED
		local volume = if scraping then SCRAPE_VOLUME * math.clamp(speed / SCRAPE_FULL_SPEED, 0.2, 1) else 0
		if math.abs(r.scrape.Volume - volume) > 0.03 then
			r.scrape.Volume = volume
		end
		if r.sparks.Enabled ~= scraping then
			r.sparks.Enabled = scraping
		end
	end
end

local function start(kart: Model, variant: Config.RollVariant, speed: number, side: number, startedAt: number): Roll?
	local body = MatchScene.bodyOf(kart)
	if not body then
		return nil
	end
	local old = rolls[kart]
	if old then
		finish(old)
	end
	local bounds, size = Karts.chassisBounds(kart)
	local centre = body.CFrame:PointToObjectSpace(bounds.Position)
	local half = size * 0.5

	local att = Instance.new("Attachment")
	att.Name = "_KartRollSparks"
	att.Position = centre - Vector3.new(0, half.Y, 0)
	local sparks = Instance.new("ParticleEmitter")
	sparks.Texture = SPARK_TEXTURE
	sparks.Color = ColorSequence.new(SPARK_COLOR)
	sparks.LightEmission = 1
	sparks.Size = NumberSequence.new(0.35, 0)
	sparks.Lifetime = NumberRange.new(0.2, 0.45)
	sparks.Speed = NumberRange.new(18, 34)
	sparks.SpreadAngle = Vector2.new(180, 180)
	sparks.Acceleration = Vector3.new(0, -60, 0)
	sparks.Rate = 80
	sparks.Enabled = false
	sparks.Parent = att
	att.Parent = body
	local scrape = SoundKit.get(SCRAPE_SOUND) or SoundKit.fromId(SCRAPE_ID)
	scrape.Looped = true
	scrape.Volume = 0
	scrape.Parent = body
	scrape:Play()

	local r: Roll = {
		kart = kart,
		body = body,
		own = kart:GetAttribute("OwnerUserId") == localPlayer.UserId,
		startedAt = startedAt,
		seconds = 1,
		speed = speed,
		axis = Vector3.xAxis,
		angle = 0,
		hop = 0,
		bounce = 0,
		marks = {},
		landed = 0,
		centre = centre,
		half = half,
		upY = 1,
		hopNow = 0,
		confirmBy = nil,
		cancelAt = nil,
		explosive = false,
		burning = nil,
		scrape = scrape,
		sparks = sparks,
		sparkAtt = att,
	}
	plan(r, variant, speed, side)
	rolls[kart] = r
	ChassisTilt.roll(kart, function(now: number): CFrame?
		return poseOf(r, now)
	end)
	if not stepConn then
		stepConn = RunService.Heartbeat:Connect(step)
	end
	oneShot(SCREECH_SOUND, SCREECH_ID, body, 0.4 + 0.4 * math.clamp(speed / 150, 0, 1))
	if r.own then
		CameraShake.impulse(HIT_SHAKE)
	end
	if variant == Config.WreckTumble then
		-- The wreck's booms and debris are KartWreckController's; tearing panels off here would outlive the respawn.
		r.explosive = true
		r.burning = KartImpactFXController.burn(body, INFERNO_BURN_SCALE)
	elseif variant.explosive then
		ignite(r)
	end
	return r
end

local function numberAttr(kart: Model, name: string, default: number): number
	local value = kart:GetAttribute(name)
	return if typeof(value) == "number" then value else default
end

local function watch(kart: Model)
	Conns.instance(kart, kart:GetAttributeChangedSignal(Config.RollAttr):Connect(function()
		local at = kart:GetAttribute(Config.RollAttr)
		local elapsed = if typeof(at) == "number" then workspace:GetServerTimeNow() - at else math.huge
		if elapsed > STALE_SECONDS then
			return
		end
		local pick = numberAttr(kart, Config.RollVariantAttr, 1)
		local speed = numberAttr(kart, Config.RollSpeedAttr, 0)
		local side = numberAttr(kart, Config.RollSideAttr, 1)
		local current = rolls[kart]
		if current and not current.cancelAt then
			current.confirmBy = nil
			if os.clock() - current.startedAt < current.seconds * ADOPT_BEFORE_SHARE then
				current.startedAt = os.clock() - elapsed
				plan(current, Config.rollVariant(pick), speed, side)
			end
			if Config.rollVariant(pick).explosive then
				ignite(current)
			end
			return
		end
		if os.clock() - (predictedAt[kart] or -math.huge) < PREDICT_REPLAY_SECONDS then
			return
		end
		if not MatchLayer.perceives(MatchLayer.kartLayer(kart), MatchLayer.perceivedLayer(localPlayer)) then
			return
		end
		start(kart, Config.rollVariant(pick), speed, side, os.clock() - elapsed)
	end))
	-- A wreck tumbles on down the road on fire until KartWreckController blows it apart where it stops.
	Conns.instance(kart, kart:GetAttributeChangedSignal(Config.WreckedAttr):Connect(function()
		local r = rolls[kart]
		if r then
			finish(r)
		end
		local at = kart:GetAttribute(Config.WreckedAttr)
		local elapsed = if typeof(at) == "number" then workspace:GetServerTimeNow() - at else math.huge
		if elapsed > STALE_SECONDS
			or not MatchLayer.perceives(MatchLayer.kartLayer(kart), MatchLayer.perceivedLayer(localPlayer)) then
			return
		end
		local speed = numberAttr(kart, Config.WreckSpeedAttr, Config.WreckMinSpeed)
		start(kart, Config.WreckTumble, speed, 1, os.clock() - elapsed)
	end))
end

-- The kart this client just hit tumbles the same frame instead of a server round trip later.
function KartRollController.predict(kart: Model, victimVel: Vector3, victimYaw: number, away: Vector3, attackerVel: Vector3)
	if rolls[kart] then
		return
	end
	local hp = kart:GetAttribute(Config.HPAttr)
	local left = (if typeof(hp) == "number" then hp else Config.MaxHP)
		- Config.damageTaken(kart, Config.damageFor((attackerVel - victimVel):Dot(away), attackerVel.Magnitude))
	-- A hit that finishes the kart is a wreck, which KartWreckController shows off the server's stamp.
	if left <= 0 then
		return
	end
	local pick = if left < Config.ExplosiveRollBelow then Config.ExplosiveRollVariant else Config.randomRollVariant(rng)
	local forward = Vector3.new(-math.cos(victimYaw), 0, math.sin(victimYaw))
	local speed = math.max(victimVel:Dot(forward), 0)
	local r = start(kart, Config.rollVariant(pick), speed, Config.rollSide(victimYaw, away), os.clock())
	if r then
		r.confirmBy = os.clock() + CONFIRM_SECONDS
		predictedAt[kart] = os.clock()
		KartImpactFXController.predictedRoll(kart)
	end
end

function KartRollController.isRolling(kart: Model): boolean
	return rolls[kart] ~= nil
end

function KartRollController:Init() end

function KartRollController:Start()
	MatchScene.observeKarts(watch, function(kart: Model)
		local r = rolls[kart]
		if r then
			finish(r)
		end
	end)
end

return KartRollController
