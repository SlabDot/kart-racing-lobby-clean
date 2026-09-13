--@title: KartWreckController
--[[@description:
	A wreck as every viewer sees it: the boom, the kart bursting into debris, its rider launched as a
	flailing ragdoll that loses its hat, then sailed back into the respawned kart. Your own wreck hands the
	camera to the flying body, then back to whichever kart you own once it respawns. Keyed off WreckedAt.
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
local BotRiderController = Import("BotRiderController")
local TeammateMarker = Import("TeammateMarker")
local RiderRagdoll = require(script.Parent._RiderRagdoll)

local KartWreckController = {}

-- Same authored boom as the bomb and the training barrels until the wreck gets its own.
local ABILITY_ID = "TNTDrop"
local FALLBACK_BOOM_ID = "rbxassetid://138081500"
local BOOM_COLOR = Color3.fromRGB(255, 140, 30)
local PEAK_STUDS = 34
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
local CAM_TAU = 0.18
local HANDBACK_SECONDS = 0.35
local HANDBACK_BACK = 16
local HANDBACK_UP = 6
local CAM_FAILSAFE = 2

local localPlayer = Players.LocalPlayer
local rng = Random.new()
local playing: { [Model]: number } = {}

local camFocus: BasePart? = nil
local camOwner = 0
local camBack = Vector3.xAxis
local camStartedAt = 0
local camHandbackAt: number? = nil
local camToken = 0
local following = false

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

local function releaseCamera()
	if not following then
		return
	end
	following = false
	camFocus, camHandbackAt = nil, nil
	RunService:UnbindFromRenderStep(CAM_BIND)
	CameraKit.unclaim(CAM_OWNER)
end

local function cameraStep(dt: number)
	-- Outranked or evicted (KartCamera does after a long park): yield rather than fight over the lens.
	if not CameraKit.isTop(CAM_OWNER) then
		releaseCamera()
		return
	end
	local cam = workspace.CurrentCamera
	local now = os.clock()
	-- By owner, not by Model: a respawn can rebuild the kart as a new one.
	local kart = MatchScene.findByOwner(camOwner)
	local focus = camFocus
	local handbackAt = camHandbackAt
	local target: Vector3
	local want: Vector3
	if handbackAt then
		if not kart or now - handbackAt >= HANDBACK_SECONDS then
			releaseCamera()
			return
		end
		local pivot = kart:GetPivot()
		target = pivot.Position
		-- Kart forward is -RightVector, so +RightVector is the chase side the kart camera resumes from.
		want = target + pivot.RightVector * HANDBACK_BACK + Vector3.new(0, HANDBACK_UP, 0)
	elseif focus and focus.Parent then
		local progress = math.clamp((now - camStartedAt) / Config.RespawnDelay, 0, 1)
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
	local pos = cam.CFrame.Position:Lerp(want, 1 - math.exp(-dt / CAM_TAU))
	cam.CFrame = CameraShake.apply(CFrame.lookAt(pos, target), dt)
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
	camFocus, camOwner, camHandbackAt = focus, owner, nil
	camStartedAt = os.clock()
	camToken += 1
	local token = camToken
	CameraKit.claim(CAM_OWNER, CameraKit.Scope.Match, CameraKit.Priority.Foreground)
	cam.CameraType = Enum.CameraType.Scriptable
	if not following then
		following = true
		RunService:BindToRenderStep(CAM_BIND, Enum.RenderPriority.Camera.Value + 1, cameraStep)
	end
	local limit = Config.RespawnDelay + RESPAWN_WAIT + RIG_WAIT + Config.DropInSeconds + HANDBACK_SECONDS + CAM_FAILSAFE
	task.delay(limit, function()
		if camToken == token then
			releaseCamera()
		end
	end)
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

local function play(kart: Model, at: number)
	playing[kart] = at
	local ownerAttr = kart:GetAttribute("OwnerUserId")
	local owner: number? = if typeof(ownerAttr) == "number" then ownerAttr else nil
	local own = owner ~= nil and owner == localPlayer.UserId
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
			local stopAt = at + Config.RespawnDelay - FLAIL_STOP_BEFORE
			while playing[kart] == at and body.Parent and workspace:GetServerTimeNow() < stopAt do
				RiderRagdoll.flail(parts, Config.WreckFlailImpulse)
				task.wait(Config.WreckFlailInterval)
			end
		end)
	end
	-- The name rides the thrown rider; with no rider there is nothing left to label.
	local standIn: BasePart | false = (if flying then RiderRagdoll.focus(flying) else nil) or false
	TeammateMarker.follow(kart, standIn)

	local delay = math.max(0, at + Config.RespawnDelay - workspace:GetServerTimeNow())
	task.delay(delay, function()
		local live = awaitRespawn(kart, owner, at)
		if playing[kart] ~= at then
			if flying then
				flying:Destroy()
			end
			return
		end
		RiderRagdoll.paint(kart, false)
		local seated = if live then awaitRider(live) else nil
		local function finish()
			if flying then
				flying:Destroy()
			end
			if seated then
				RiderRagdoll.paint(seated, false)
			end
			TeammateMarker.unfollow(kart, standIn)
			if own and following then
				camHandbackAt = os.clock()
			end
			if playing[kart] == at then
				playing[kart] = nil
			end
		end
		if flying and flying.Parent and seated then
			RiderRagdoll.pullBack(flying, seated, Config.DropInSeconds, finish, Config.WreckDropArc)
		else
			finish()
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
