--@title: KartWreckController
--[[@description:
	A wreck as every viewer sees it: a boom, the burning kart tumbling on down its road (KartRollController),
	then where it stops it bursts into debris and its rider flies out as a flailing ragdoll, sailed back into
	the respawned kart. Your own camera follows the body from the blast, then hands back. Keyed off WreckedAt.
]]

local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Util = ReplicatedStorage.Scripts.Abilities.Util
local Assets = require(Util.Assets)
local VFX = require(Util.VFX)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local Config = require(ReplicatedStorage.Config.KartHealthConfig)
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Conns = Import("Conns")
local CameraKit = Import("CameraKit")
local CameraShake = Import("CameraShake")
local KartCamera = Import("KartCamera")
local BotRiderController = Import("BotRiderController")
local TeammateMarker = Import("TeammateMarker")
local RiderRagdoll = require(script.Parent._RiderRagdoll)
local WreckDelivery = require(script.Parent._WreckDelivery)

local KartWreckController = {}

-- Same authored boom as the bomb and the training barrels until the wreck gets its own.
local ABILITY_ID = "TNTDrop"
local FALLBACK_BOOM_ID = "rbxassetid://138081500"
local BOOM_COLOR = Color3.fromRGB(255, 140, 30)
local PEAK_STUDS = 34
local OPENING_BOOM = 0.6
local OPENING_SHAKE = 0.5
-- A kart that streams in carrying an old stamp must not explode on arrival.
local STALE_SECONDS = 1
local FLAIL_STOP_BEFORE = 0.4
-- How long past RespawnDelay to wait for the server's RespawnedAt before putting the rider back anyway.
local RESPAWN_WAIT = 1.2
-- A respawn that rebuilds the kart draws its rider a few frames after the model arrives.
local RIG_WAIT = 0.6

local RAGDOLL_GROUP = "BounceBall"
local DEBRIS_MIN_STUDS = 0.6

local CAM_OWNER = "KartWreck"
local CAM_BIND = "KartWreckCamera"
local CAM_FAR = 30
local CAM_NEAR = 13
local CAM_UP = 10
local CAM_ORBIT = 0.6
local CAM_TAU = 0.3
local LOOK_TAU = 0.28
-- The pick-up is watched from beside the road near the respawn point: (ahead, up, out) per candidate, best first.
local SIDE_SPOTS = {
	Vector3.new(6, 7, 18),
	Vector3.new(2, 6, 16),
	Vector3.new(10, 8, 20),
	Vector3.new(0, 9, 14),
}
local SIDE_SIGNS = { 1, -1 }
local SIDE_GROUND_DROP = 30
local SIDE_HEADROOM = 5
-- Share of the way the side lens creeps toward the landing point while the kart arrives.
local SIDE_DOLLY = 0.25
local SIDE_DOLLY_SECONDS = 1.2
local FALLBACK_BACK = 18
local FALLBACK_UP = 10
-- The ONE move back: at the swap KartCamera lerps from wherever this lens stands onto its own live chase pose.
local HANDOFF_SECONDS = 1
local CAM_FAILSAFE = 2
local MAX_LEAD_SPEED = 250
local CAM_LIMIT = Config.RespawnDelay - Config.WreckBlastSeconds + RESPAWN_WAIT + RIG_WAIT + Config.DropInSeconds
	+ CAM_FAILSAFE

local localPlayer = Players.LocalPlayer
local rng = Random.new()
local playing: { [Model]: number } = {}

local camFocus: BasePart? = nil
local camOwner = 0
local camBack = Vector3.xAxis
local camStartedAt = 0
local camToken = 0
local following = false
local camChase: BasePart? = nil
local camChaseBack = Vector3.xAxis
local camChaseLast: Vector3? = nil
local camFallbackOffset = Vector3.zero
local camSide: Vector3? = nil
local camSideAim = Vector3.zero
local camSideAt = 0
local camLeapBody: BasePart? = nil
local camLeapAt: number? = nil
local camLook = Vector3.zero
-- A side spot needs both clear: the kart sim's wall set (Probes ignores CanCollide) and the drawn world.
local probeCast = RaycastParams.new()
probeCast.FilterType = Enum.RaycastFilterType.Exclude
probeCast.CollisionGroup = "Probes"
local worldCast = RaycastParams.new()
worldCast.FilterType = Enum.RaycastFilterType.Exclude

-- Also the Inferno roll's blasts (KartImpactFXController); a `scale` under 1 is a smaller pop without the authored burst.
function KartWreckController.boom(pos: Vector3, scale: number?)
	local s = scale or 1
	local cf = CFrame.new(pos)
	local anchor = Instance.new("Part")
	anchor.Transparency = 1
	anchor.Size = Vector3.one
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanQuery = false
	anchor.CanTouch = false
	anchor.CFrame = cf
	anchor.Parent = MatchScene.localVfxParent()
	Debris:AddItem(anchor, 3)
	if s < 1 or not Assets.burstVFX(ABILITY_ID, "Explosion", cf) then
		VFX.burstSphere(pos, BOOM_COLOR, 1, PEAK_STUDS * s, 0.4)
	end
	Assets.playSoundWithFallback(ABILITY_ID, "Boom", anchor, 0.8 * s, FALLBACK_BOOM_ID, 0.8 * s)
end

-- Clones of the biggest visible pieces, thrown outward, so the kart comes apart rather than vanishing.
-- `detach` keeps the biggest (the shell) on `source` and hides the rest there, so they read as torn off.
function KartWreckController.burst(source: Instance, center: Vector3, max: number, detach: boolean?): { BasePart }
	local pieces: { BasePart } = {}
	for _, d in source:GetDescendants() do
		if d:IsA("BasePart") and d.Transparency < 1 and d.Size.Magnitude >= DEBRIS_MIN_STUDS then
			table.insert(pieces, d)
		end
	end
	table.sort(pieces, function(a, b)
		return a.Size.Magnitude > b.Size.Magnitude
	end)
	local parent = MatchScene.localVfxParent()
	local chunks: { BasePart } = {}
	local first = if detach then 2 else 1
	for i = first, math.min(#pieces, max + first - 1) do
		local src = pieces[i]
		local chunk = src:Clone()
		for _, c in chunk:GetChildren() do
			if not (c:IsA("DataModelMesh") or c:IsA("SurfaceAppearance") or c:IsA("Decal")) then
				c:Destroy()
			end
		end
		chunk.Anchored = false
		chunk.Massless = false
		chunk.CanCollide = true
		chunk.CanQuery = false
		chunk.CanTouch = false
		chunk.LocalTransparencyModifier = 0
		pcall(function()
			chunk.CollisionGroup = RAGDOLL_GROUP
		end)
		chunk.CFrame = src.CFrame
		chunk.Parent = parent
		local out = src.Position - center
		local flat = Vector3.new(out.X, 0, out.Z)
		local dir = if flat.Magnitude > 1e-3 then flat.Unit else Vector3.new(rng:NextNumber(-1, 1), 0, rng:NextNumber(-1, 1))
		chunk.AssemblyLinearVelocity = (dir + Vector3.new(0, 1.3, 0)).Unit * Config.WreckDebrisSpeed * rng:NextNumber(0.6, 1.2)
		chunk.AssemblyAngularVelocity = Vector3.new(rng:NextNumber(-15, 15), rng:NextNumber(-15, 15), rng:NextNumber(-15, 15))
		Debris:AddItem(chunk, Config.WreckDebrisLife)
		if detach then
			src.Transparency = 1
		end
		table.insert(chunks, chunk)
	end
	return chunks
end

local function releaseCamera(evicted: boolean?)
	if not following then
		return
	end
	following = false
	camFocus, camChase, camChaseLast, camSide, camLeapBody, camLeapAt = nil, nil, nil, nil, nil, nil
	RunService:UnbindFromRenderStep(CAM_BIND)
	CameraKit.unclaim(CAM_OWNER)
	if not evicted then
		KartCamera.handoff(HANDOFF_SECONDS)
	end
end

local function cameraStep(dt: number)
	-- Outranked or evicted (KartCamera does after a long park): yield rather than fight over the lens.
	if not CameraKit.isTop(CAM_OWNER) then
		releaseCamera(true)
		return
	end
	local cam = workspace.CurrentCamera
	local now = os.clock()
	-- By owner, not by Model: a respawn can rebuild the kart as a new one.
	local kart = MatchScene.findByOwner(camOwner)
	local focus = camFocus
	local target: Vector3
	local want: Vector3
	local posTau, lookTau = CAM_TAU, LOOK_TAU
	if camChase and camChase.Parent then
		local kartPos = camChase.Position
		local last = camChaseLast or kartPos
		camChaseLast = kartPos
		local lead = if dt > 1e-4 then (kartPos - last) / dt else Vector3.zero
		if lead.Magnitude > MAX_LEAD_SPEED then
			lead = lead.Unit * MAX_LEAD_SPEED
		end
		local leapBody, leapAt = camLeapBody, camLeapAt
		local aim = kartPos
		if leapBody and leapBody.Parent and leapAt and workspace:GetServerTimeNow() >= leapAt then
			aim = leapBody.Position:Lerp(kartPos, 0.5)
		end
		local side = camSide
		if side then
			local creep = math.clamp((now - camSideAt) / SIDE_DOLLY_SECONDS, 0, 1)
			want = side:Lerp(camSideAim, creep * SIDE_DOLLY)
			-- Aimed where the kart will be one look-tau on, so the smoothed aim sits on it instead of trailing.
			target = aim + lead * lookTau
		else
			local offset = camChaseBack * FALLBACK_BACK + Vector3.new(0, FALLBACK_UP, 0)
			camFallbackOffset = camFallbackOffset:Lerp(offset, 1 - math.exp(-dt / CAM_TAU))
			want = kartPos + camFallbackOffset
			target = aim
			posTau, lookTau = 0, 0
		end
	elseif focus and focus.Parent then
		local progress = math.clamp((now - camStartedAt) / (Config.RespawnDelay - Config.WreckBlastSeconds), 0, 1)
		local dist = CAM_FAR + (CAM_NEAR - CAM_FAR) * progress
		local orbit = CFrame.fromAxisAngle(Vector3.yAxis, (now - camStartedAt) * CAM_ORBIT)
		target = focus.Position
		want = target + orbit:VectorToWorldSpace(camBack) * dist + Vector3.new(0, CAM_UP, 0)
	elseif kart then
		-- The body fell out of the world: frame the kart rather than freeze.
		target = kart:GetPivot().Position
		want = target + camBack * CAM_NEAR + Vector3.new(0, CAM_UP, 0)
	else
		return
	end
	local pos = if posTau > 0 then cam.CFrame.Position:Lerp(want, 1 - math.exp(-dt / posTau)) else want
	camLook = if lookTau > 0 then camLook:Lerp(target, 1 - math.exp(-dt / lookTau)) else target
	cam.CFrame = CameraShake.apply(CFrame.lookAt(pos, camLook), dt)
end

-- A frame that throws must not leave the lens frozen on a claim: release instead, once.
local function guardedStep(dt: number)
	local ok, err = pcall(cameraStep, dt)
	if not ok then
		warn("[KartWreckController] camera step failed, releasing: " .. tostring(err))
		releaseCamera()
	end
end

local function clearLine(from: Vector3, to: Vector3): boolean
	local dir = to - from
	return not workspace:Raycast(from, dir, probeCast) and not workspace:Raycast(from, dir, worldCast)
end

-- Beside the road near the respawn point, on whichever side sees both the kart coming in and where it lands.
local function sideSpot(stamp: CFrame, ignore: { Instance }): Vector3?
	local forward = Vector3.new(-stamp.RightVector.X, 0, -stamp.RightVector.Z)
	forward = if forward.Magnitude > 1e-3 then forward.Unit else Vector3.xAxis
	local side = Vector3.new(-forward.Z, 0, forward.X)
	probeCast.FilterDescendantsInstances = ignore
	worldCast.FilterDescendantsInstances = ignore
	local landing = stamp.Position + Vector3.new(0, 3, 0)
	local incoming = landing - forward * Config.WreckDeliveryStuds
	local best: Vector3? = nil
	local bestScore = -math.huge
	for i, spot in SIDE_SPOTS do
		for _, sign in SIDE_SIGNS do
			local p = stamp.Position + forward * spot.X + Vector3.new(0, spot.Y, 0) + side * (spot.Z * sign)
			if clearLine(landing, p) and clearLine(p, incoming)
				and not workspace:Raycast(p, Vector3.new(0, SIDE_HEADROOM, 0), worldCast) then
				local grounded = workspace:Raycast(p, Vector3.new(0, -SIDE_GROUND_DROP, 0), worldCast) ~= nil
				local score = (if grounded then 1 else 0) - i * 0.1
				if score > bestScore then
					best, bestScore = p, score
				end
			end
		end
	end
	return best
end

local function followCamera(body: Model, owner: number)
	local focus = RiderRagdoll.focus(body)
	if not focus then
		return
	end
	local cam = workspace.CurrentCamera
	local look = cam.CFrame.LookVector
	local flat = Vector3.new(-look.X, 0, -look.Z)
	camBack = if flat.Magnitude > 1e-3 then flat.Unit else Vector3.xAxis
	camFocus, camOwner = focus, owner
	camChase, camChaseLast, camSide, camLeapBody, camLeapAt = nil, nil, nil, nil, nil
	-- Aim starts on what the lens already looks at, at the body's range, so the first frame never swings.
	camLook = cam.CFrame.Position + look * (focus.Position - cam.CFrame.Position).Magnitude
	camStartedAt = os.clock()
	camToken += 1
	local token = camToken
	-- Armed before the claim: anything that throws below must still hand the lens back.
	task.delay(CAM_LIMIT, function()
		if camToken == token then
			releaseCamera()
		end
	end)
	CameraKit.claim(CAM_OWNER, CameraKit.Scope.Match, CameraKit.Priority.Foreground)
	cam.CameraType = Enum.CameraType.Scriptable
	if not following then
		following = true
		RunService:BindToRenderStep(CAM_BIND, Enum.RenderPriority.Camera.Value + 1, guardedStep)
	end
end

-- The kart the rider goes back into: this Model once the server stamps RespawnedAt, or whatever replaced it.
local function awaitRespawn(kart: Model, owner: number?, at: number): Model?
	local deadline = os.clock() + RESPAWN_WAIT
	repeat
		local stamp = kart:GetAttribute(Config.RespawnedAttr)
		if typeof(stamp) == "number" and stamp >= at then
			return kart
		end
		local current = if owner then MatchScene.findByOwner(owner) else nil
		if current and current ~= kart then
			return current
		end
		task.wait()
	until os.clock() >= deadline
	if owner then
		return MatchScene.findByOwner(owner)
	end
	return if kart.Parent then kart else nil
end

local function awaitRider(kart: Model): Model?
	local deadline = os.clock() + RIG_WAIT
	repeat
		local rig = BotRiderController.rigFor(kart)
		if rig then
			return rig
		end
		task.wait()
	until os.clock() >= deadline
	return nil
end

local function blowApart(kart: Model, at: number, owner: number?, own: boolean)
	local chassis = MatchScene.bodyOf(kart)
	local center = if chassis then chassis.Position else kart:GetPivot().Position
	KartWreckController.boom(center)
	KartWreckController.burst(kart, center, Config.WreckDebrisMax)
	RiderRagdoll.paint(kart, true)
	if own then
		CameraShake.impulse(1, Vector3.yAxis)
	end

	local flying: Model? = nil
	local rig = BotRiderController.rigFor(kart)
	if rig and RiderRagdoll.jointed(rig) then
		local kartCF = if chassis then chassis.CFrame else rig:GetPivot()
		-- Kart forward is -RightVector, so +RightVector throws the rider out behind it.
		local backDir = Vector3.new(kartCF.RightVector.X, 0, kartCF.RightVector.Z)
		local launch = Vector3.new(0, Config.WreckEjectUp, 0)
		if backDir.Magnitude > 1e-3 then
			launch += backDir.Unit * Config.WreckEjectOut
		end
		local body, parts = RiderRagdoll.spawn(rig, launch, Config.WreckEjectSpin, Config.WreckBounce)
		flying = body
		RiderRagdoll.popAccessories(body, Config.WreckHatPop)
		RiderRagdoll.paint(rig, true)
		if own and owner then
			followCamera(body, owner)
		end
		task.spawn(function()
			local stopAt = at + Config.RespawnDelay - math.max(FLAIL_STOP_BEFORE, Config.WreckJumpSeconds)
			while playing[kart] == at and body.Parent and workspace:GetServerTimeNow() < stopAt do
				RiderRagdoll.flail(parts, Config.WreckFlailImpulse)
				task.wait(Config.WreckFlailInterval)
			end
		end)
	end
	-- The name rides the thrown rider; with no rider there is nothing left to label.
	local standIn: BasePart | false = (if flying then RiderRagdoll.focus(flying) else nil) or false
	TeammateMarker.follow(kart, standIn)

	local delivery: WreckDelivery.Handle? = nil
	local jump: RiderRagdoll.Jump? = nil
	local seatRig = rig
	local deliverIn = at + Config.RespawnDelay - WreckDelivery.leadSeconds() - workspace:GetServerTimeNow()
	task.delay(math.max(0, deliverIn), function()
		if playing[kart] ~= at then
			return
		end
		delivery = WreckDelivery.start(kart, at, own)
		local stamp = kart:GetAttribute(Config.WreckRespawnAttr)
		if delivery and own and following then
			camChase, camChaseBack, camChaseLast = delivery.focus, delivery.back, nil
			camFallbackOffset = workspace.CurrentCamera.CFrame.Position - delivery.focus.Position
			if typeof(stamp) == "CFrame" then
				local ignore: { Instance } = { kart, delivery.model, MatchScene.localVfxParent() }
				if flying then
					table.insert(ignore, flying)
				end
				camSide, camSideAim, camSideAt = sideSpot(stamp, ignore), stamp.Position + Vector3.new(0, 3, 0), os.clock()
			end
		end
		local ride = delivery
		if ride and flying and flying.Parent and seatRig then
			jump = RiderRagdoll.jumpInto(flying, seatRig, kart:GetPivot(), function()
				return ride.pivot
			end, at + Config.RespawnDelay, Config.WreckJumpSeconds, Config.WreckJumpApex)
			if own and following then
				camLeapBody, camLeapAt = RiderRagdoll.focus(flying), at + Config.RespawnDelay - Config.WreckJumpSeconds
			end
			if own then
				ride.onArrive = function()
					CameraShake.impulse(0.25, Vector3.yAxis)
				end
			end
		end
	end)

	local delay = math.max(0, at + Config.RespawnDelay - workspace:GetServerTimeNow())
	task.delay(delay, function()
		local live = awaitRespawn(kart, owner, at)
		if playing[kart] ~= at then
			RiderRagdoll.stopJump(jump)
			if flying then
				flying:Destroy()
			end
			WreckDelivery.stop(delivery)
			return
		end
		local handle = delivery
		local swapped = handle == nil
		local onSwapped: (() -> ())? = nil
		if handle then
			-- The copy keeps rolling and converges onto the real kart once its snap reaches this view, then they swap.
			if live and live ~= kart then
				RiderRagdoll.paint(live, true)
			end
			WreckDelivery.handOver(handle, live or kart, function()
				RiderRagdoll.paint(kart, false)
				if live and live ~= kart then
					RiderRagdoll.paint(live, false)
				end
				if camChase == handle.focus and own and following then
					releaseCamera()
				end
				local riding = jump
				local liveKart = live
				if riding and liveKart then
					riding.follow = function()
						return if liveKart.Parent then liveKart:GetPivot() else nil
					end
				end
				WreckDelivery.stop(handle)
				swapped = true
				if onSwapped then
					onSwapped()
				end
			end)
		else
			RiderRagdoll.paint(kart, false)
		end
		if own and live then
			WreckDelivery.autoDrive(live)
		end
		local seated = if live then awaitRider(live) else nil
		local function finish()
			RiderRagdoll.stopJump(jump)
			if flying then
				flying:Destroy()
			end
			if seated then
				RiderRagdoll.paint(seated, false)
			end
			TeammateMarker.unfollow(kart, standIn)
			if own and following then
				releaseCamera()
			end
			if playing[kart] == at then
				playing[kart] = nil
			end
		end
		if jump and flying and flying.Parent then
			-- Already landed on the delivery kart: it rides it until the swap, then the seated rider takes over.
			if swapped then
				finish()
			else
				onSwapped = finish
			end
		elseif flying and flying.Parent and seated then
			RiderRagdoll.pullBack(flying, seated, Config.DropInSeconds, finish, Config.WreckDropArc)
		else
			finish()
		end
	end)
end

local function play(kart: Model, at: number)
	playing[kart] = at
	local ownerAttr = kart:GetAttribute("OwnerUserId")
	local owner: number? = if typeof(ownerAttr) == "number" then ownerAttr else nil
	local own = owner ~= nil and owner == localPlayer.UserId
	local chassis = MatchScene.bodyOf(kart)
	KartWreckController.boom(if chassis then chassis.Position else kart:GetPivot().Position, OPENING_BOOM)
	if own then
		CameraShake.impulse(OPENING_SHAKE, Vector3.yAxis)
	end
	task.delay(math.max(0, at + Config.WreckBlastSeconds - workspace:GetServerTimeNow()), function()
		if playing[kart] == at and kart.Parent then
			blowApart(kart, at, owner, own)
		end
	end)
end

local function watch(kart: Model)
	Conns.instance(kart, kart:GetAttributeChangedSignal(Config.WreckedAttr):Connect(function()
		local at = kart:GetAttribute(Config.WreckedAttr)
		if typeof(at) ~= "number" or workspace:GetServerTimeNow() - at > STALE_SECONDS then
			return
		end
		if not MatchLayer.perceives(MatchLayer.kartLayer(kart), MatchLayer.perceivedLayer(localPlayer)) then
			return
		end
		play(kart, at)
	end))
end

function KartWreckController:Init() end

function KartWreckController:Start()
	MatchScene.observeKarts(watch, function() end)
end

return KartWreckController
