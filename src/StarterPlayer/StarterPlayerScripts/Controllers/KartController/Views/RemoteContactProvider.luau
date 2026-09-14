--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: RemoteContactProvider
--[[
	Client-side kart-vs-kart contact prediction. Watches every match scene's karts, keeps a
	spatial index of sibling karts' live poses, and each tick produces the
	preTickInfoByProbe table for Tick.run's bump resolver plus a preTickOwnContacts
	broad-phase list. Also makes the RaycastParams / OverlapParams that exclude other
	karts so wall queries don't trip on neighbour geometry. See the Provider type below.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Utilities = Shared:WaitForChild("Utilities")
local Kart = Shared:WaitForChild("Kart")
local KartConfigs = require(Kart:WaitForChild("Config"):WaitForChild("KartConfigs"))
local Types = require(Kart:WaitForChild("Types"))
local MathUtil = require(Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))
local MatchLayer = require(Shared:WaitForChild("MatchLayer"))
local MatchScene = require(Shared:WaitForChild("MatchScene"))
local Karts = require(Shared:WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("Karts"))
local KartPoseCache = require(script.Parent:WaitForChild("KartPoseCache"))
local RemoteKartNet = require(script.Parent:WaitForChild("RemoteKartNet"))
local LiveAttr = require(Kart:WaitForChild("Util"):WaitForChild("LiveAttr"))
local ContactNudge = require(script.Parent:WaitForChild("ContactNudge"))
local KartHealthConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("KartHealthConfig"))
local BotRiderController = require(script:FindFirstAncestor("Controllers").Shared.Import)("BotRiderController")
local KartRollController = require(script:FindFirstAncestor("Controllers").Shared.Import)("KartRollController")
local Log = require(Shared:WaitForChild("Log"))
local Network = require(Shared:WaitForChild("Network"))

local KART_BODY_TAG = "Kart"

-- Only a moving kart is led, and never turned far: a crawl or a spin would lead a phantom.
local LEAD_MIN_SPEED = 5
local LEAD_MAX_YAW = math.rad(20)
local PING_SAMPLE_SECONDS = 0.5
local halfRtt = 0
local pingSampledAt = -math.huge

-- KartHealthService rewinds the kart we hit by this, so the server judges it where our screen drew it.
local VIEW_DELAY_STEP = 0.01
local sentViewDelay = -1

local function reportViewDelay(delay: number)
	if math.abs(delay - sentViewDelay) < VIEW_DELAY_STEP then
		return
	end
	local remote = Network.findEvent(KartHealthConfig.ViewDelayRemote)
	if remote then
		sentViewDelay = delay
		remote:FireServer(delay)
	end
end

export type Provider = {
	preTickContacts: { BasePart },
	preTickNearby: { Types.KartContactInfo },
	getKartContact: (probe: BasePart) -> Types.KartContactInfo?,
	onContactPush: (probe: BasePart, dirX: number, dirZ: number, closing: number, share: number) -> (),
	captureContacts: (ownState: Types.KartState) -> (),
	makeRaycastParams: () -> RaycastParams,
	makeOverlapParams: () -> OverlapParams,
	onFiltersChanged: (cb: () -> ()) -> () -> (),
	detach: () -> (),
}

export type Options = {
	kartModel: Model,
	stats: KartConfigs.Stats,
	trove: any,
}

local function contactQueryPosition(position: Vector3): Vector3
	return Vector3.new(position.X, 0, position.Z)
end

-- A kart's drawn pose reaches us two ways. The VIEW that draws it publishes every frame through
-- KartPoseCache (client-local, so no attribute traffic), and the SERVER writes the Snap* attributes
-- on a respawn/unstuck retarget (Main.respawnAt, Unstuck.resetKartAt, PoseGuard, Inbound) -- a fact
-- no client-side interpolation can know about. Whichever stamp is fresher wins.
--
-- Either way it has to be FRESH. Trusting a stale snap pinned a respawned kart's contact hitbox to
-- its respawn point while the visible kart drove away; past this age the live Body (moved every
-- frame by RemoteKartView) wins instead.
local SNAP_MAX_AGE = 0.25

-- Returns nil (as the first value) when there is no fresh snap. Multiple returns rather than a
-- record: this runs per neighbour per tick, and a table per call would be the allocation the
-- attribute reads were just removed to avoid.
local function readSnap(model: Model, now: number): (Vector3?, number?, Vector3, number, number)
	local cached = KartPoseCache.get(model)
	local stampAttr = model:GetAttribute("SnapTimestamp")
	local attrT = if typeof(stampAttr) == "number" then stampAttr else nil

	if cached and (attrT == nil or cached.t >= attrT) then
		if now - cached.t > SNAP_MAX_AGE then
			return nil, nil, Vector3.zero, 0, 0
		end
		return cached.pos, cached.yaw, cached.vel, cached.yawRate, cached.t
	end

	if attrT == nil or now - attrT > SNAP_MAX_AGE then
		return nil, nil, Vector3.zero, 0, 0
	end
	local pos = model:GetAttribute("SnapPosition")
	if typeof(pos) ~= "Vector3" then
		return nil, nil, Vector3.zero, 0, 0
	end
	local yawAttr = model:GetAttribute("SnapYaw")
	local velAttr = model:GetAttribute("SnapVelocity")
	local rateAttr = model:GetAttribute("SnapYawRate")
	return pos,
		(if typeof(yawAttr) == "number" then yawAttr else nil),
		(if typeof(velAttr) == "Vector3" then velAttr else Vector3.zero),
		(if typeof(rateAttr) == "number" then rateAttr else 0),
		attrT
end

local function remoteQueryPosition(model: Model, body: BasePart, now: number?): Vector3
	local snapPos = readSnap(model, now or KartPoseCache.serverNow())
	return contactQueryPosition(snapPos or body.Position)
end

local RemoteContactProvider = {}

export type DebugView = {
	kartModel: Model,
	stats: KartConfigs.Stats,
	nearby: { Types.KartContactInfo },
	ownState: () -> Types.KartState?,
}
local debugView: DebugView? = nil

--- The own kart's live contact picture, for Debug/ContactDebug.
function RemoteContactProvider.debugView(): DebugView?
	return debugView
end

--- Everything a kart's world probes must see THROUGH: every other kart, the locally drawn riders and
--- our own character. Karts are found by TAG, not by folder — they live in per-match scenes, so
--- anything walking Workspace.Karts sees an empty folder for the whole race and every ground ray then
--- lands on a neighbour's Body (the packed start grid, where they pump each other up and down).
function RemoteContactProvider.probeExclusions(ownKart: Model): { Instance }
	local ignore: { Instance } = { ownKart }
	local localPlayer = Players.LocalPlayer
	if localPlayer and localPlayer.Character then
		table.insert(ignore, localPlayer.Character)
	end
	-- The drawn riders sit OUTSIDE the kart model, so the kart exclusions miss them. A driver stands in
	-- the ground probe's path: the cast reads him as ground, the chassis pops up to meet him, loses him,
	-- drops. A folder rather than the rigs, so one built later is covered.
	local riders = BotRiderController.ridersFolder()
	if riders then
		table.insert(ignore, riders)
	end
	for _, tagged in CollectionService:GetTagged(KART_BODY_TAG) do
		local model = tagged:FindFirstAncestorOfClass("Model")
		local inst: Instance = if model then model else tagged
		if inst ~= ownKart then
			table.insert(ignore, inst)
		end
	end
	return ignore
end

--- Fires whenever probeExclusions would return a different list. The riders folder is created lazily
--- by the first rider drawn, which on a fresh grid lands AFTER the first snapshot — so watching kart
--- tags alone leaves every driver hittable for the whole countdown.
function RemoteContactProvider.onExclusionsChanged(trove: any, cb: () -> ())
	trove:Connect(CollectionService:GetInstanceAddedSignal(KART_BODY_TAG), cb)
	trove:Connect(CollectionService:GetInstanceRemovedSignal(KART_BODY_TAG), cb)
	trove:Connect(workspace.ChildAdded, function(child)
		if child == BotRiderController.ridersFolder() then cb() end
	end)
	local localPlayer = Players.LocalPlayer
	if localPlayer then
		trove:Connect(localPlayer.CharacterAdded, cb)
	end
end

function RemoteContactProvider.new(opts: Options): Provider
	local kartModel = opts.kartModel
	local stats = opts.stats
	local trove = opts.trove

	local preTickInfoByProbe: { [BasePart]: Types.KartContactInfo } = {}
	local preTickOwnContacts: { BasePart } = {}
	-- Every neighbour in range this tick, touching or not: the slipstream looks for a pocket in it.
	local preTickNearby: { Types.KartContactInfo } = {}
	local octree = ModuleUtils.Octree.new()
	local nodes: { [BasePart]: any } = {}
	local modelByProbe: { [BasePart]: Model } = {}
	-- Body cached at register time so the per-tick loops don't FindFirstChild("Body") on
	-- every kart twice a tick; invalidated in unregister (skin swap -> re-register).
	local bodyByProbe: { [BasePart]: BasePart } = {}
	-- Contact dims measured ONCE at register, off the chassis alone. The old per-tick
	-- GetBoundingBox followed ability props parented into the model (balloon bunch, magnet prop,
	-- a ragdolling rocket gunner), ballooning the contact hitbox mid-race — the random "invisible
	-- wall" near a kart that had just cast something. Registering once is not enough on its own:
	-- a kart that streams in mid-cast is bare at no point, so the measurement excludes the props
	-- rather than hoping to miss them. Giant/Mini still track via GetScale.
	type ContactDims = { halfL: number, halfW: number, sizeY: number, centerLocal: Vector3, scale: number }
	local dimsByProbe: { [BasePart]: ContactDims } = {}
	local probeByModel: { [Model]: BasePart } = {}
	local modelTroves: { [Model]: any } = {}

	-- Filter rebuild listeners. Anything that depends on which karts exist
	-- (RaycastParams / OverlapParams) subscribes here.
	local filterListeners: { [() -> ()]: boolean } = {}
	local function notifyFiltersChanged()
		for cb in filterListeners do cb() end
	end

	local function buildIgnoreList(): { Instance }
		return RemoteContactProvider.probeExclusions(kartModel)
	end

	local function makeRaycastParams(): RaycastParams
		local rcp = RaycastParams.new()
		rcp.FilterType = Enum.RaycastFilterType.Exclude
		rcp.FilterDescendantsInstances = buildIgnoreList()
		rcp.IgnoreWater = false
		-- Match makeOverlapParams' group so the wall-sweep Blockcast / ground raycasts skip
		-- parts non-collidable with the kart group (e.g. BounceBall). Raycasts ignore
		-- collision groups unless one is set here.
		rcp.CollisionGroup = "Probes"
		return rcp
	end

	local function makeOverlapParams(): OverlapParams
		local olp = OverlapParams.new()
		olp.FilterType = Enum.RaycastFilterType.Exclude
		olp.FilterDescendantsInstances = buildIgnoreList()
		olp.CollisionGroup = "Probes"
		return olp
	end

	local function unregister(modelInstance: Instance)
		if not modelInstance:IsA("Model") then return end
		local model = modelInstance :: Model
		local probe = probeByModel[model]
		if probe then
			local node = nodes[probe]
			if node then node:Destroy() end
			nodes[probe] = nil
			modelByProbe[probe] = nil
			bodyByProbe[probe] = nil
			dimsByProbe[probe] = nil
			probeByModel[model] = nil
		end
		local modelTrove = modelTroves[model]
		if modelTrove then
			modelTroves[model] = nil
			modelTrove:Clean()
		end
	end

	local function register(modelInstance: Instance)
		if not modelInstance:IsA("Model") or modelInstance == kartModel then return end
		local model = modelInstance :: Model
		if modelTroves[model] then return end
		local modelTrove = trove:Extend()
		modelTroves[model] = modelTrove
		modelTrove:Add(task.spawn(function()
			local body = model:WaitForChild("Body", 5) :: BasePart?
			local probe = model:WaitForChild("_overlapProbe", 5) :: BasePart?
			if not body or not probe or not model.Parent or probeByModel[model] then return end
			probeByModel[model] = probe
			modelByProbe[probe] = model
			bodyByProbe[probe] = body
			local bbCF, bbSize = Karts.chassisBounds(model)
			dimsByProbe[probe] = {
				halfL = bbSize.X * 0.5,
				halfW = bbSize.Z * 0.5,
				sizeY = bbSize.Y,
				centerLocal = body.CFrame:ToObjectSpace(bbCF).Position,
				scale = model:GetScale(),
			}
			nodes[probe] = octree:CreateNode(remoteQueryPosition(model, body), probe)
			-- No SnapPosition listener here: captureContacts re-positions EVERY node every tick
			-- (see the loop below it), so a per-write listener was doing the same move a second time
			-- -- once per kart per frame, back when the pose rode the attribute.
		end))
	end

	-- Karts live in per-match scenes; observe them all (present + future matches) via MatchScene.
	trove:Add(MatchScene.observeKarts(register, unregister))

	RemoteContactProvider.onExclusionsChanged(trove, notifyFiltersChanged)

	local lastOwnState: Types.KartState? = nil
	local view: DebugView = {
		kartModel = kartModel,
		stats = stats,
		nearby = preTickNearby,
		ownState = function()
			return lastOwnState
		end,
	}
	debugView = view
	trove:Add(function()
		if debugView == view then
			debugView = nil
		end
	end)

	local function captureContacts(ownState: Types.KartState)
		lastOwnState = ownState
		table.clear(preTickInfoByProbe)
		table.clear(preTickOwnContacts)
		table.clear(preTickNearby)
		local ownCosY = math.cos(ownState.yaw)
		local ownSinY = math.sin(ownState.yaw)
		local ownFwdX, ownFwdZ = -ownCosY, ownSinY
		local ownOffset = MathUtil.yawRotate(stats.KartCenter, ownState.yaw)
		local ownCenterX = ownState.position.X + ownOffset.X
		local ownCenterZ = ownState.position.Z + ownOffset.Z

		-- Must use server time, not os.clock(): Effect_NoCollide_Until and the snap stamps
		-- are server-stamped, so a per-process os.clock() would compare garbage.
		local nowClock = KartPoseCache.serverNow()

		-- Every tick, not just on the SnapPosition signal: a remote kart's live pose is its Body, which
		-- fires no attribute change. The signal only covers the respawn retarget.
		for probe, node in nodes do
			local model = modelByProbe[probe]
			local body = bodyByProbe[probe]
			if not model or not model.Parent or not body or not body.Parent or not probe.Parent then
				if model then unregister(model) end
				continue
			end
			node:SetPosition(remoteQueryPosition(model, body, nowClock))
		end

		-- Runtime size (GiantMode / MiniMode / admin resize) grows OUR footprint the same way
		-- the integrator grows the OBB; without it a giant's contacts are never even offered
		-- to KartContact, so it drives through everything it should be shouldering aside.
		local ownSize = if typeof(ownState.hitboxScale) == "number" then ownState.hitboxScale else 1
		local ownHalfL = stats.KartHalfLength * ownSize
		local ownHalfW = stats.KartHalfWidth * ownSize
		local broadMargin = 1.0 + math.abs(ownState.velocity) * stats.FixedDt
		-- Sized for the slipstream pocket, not for contact, which only needs the hulls.
		local queryRadius = math.sqrt(ownHalfL * ownHalfL + ownHalfW * ownHalfW) + broadMargin + stats.DraftRange
		local candidates = octree:RadiusSearch(contactQueryPosition(Vector3.new(ownCenterX, 0, ownCenterZ)), queryRadius)
		-- No-collide pairs skip the custom contact resolver (the CollisionGroup path
		-- handles physics-engine collision separately; both pipelines must opt out).
		local ownNoCollideUntil = kartModel:GetAttribute("Effect_NoCollide_Until")
		local ownNoColActive = typeof(ownNoCollideUntil) == "number" and nowClock <= ownNoCollideUntil
		-- A levitated kart (UFO tractor beam) floats well above the road, but kart-vs-kart contact is
		-- resolved flat in XZ — so without this it still bumps grounded karts driving underneath it. Mark
		-- either side's contact "not grounded" while lifted; KartContact's grounded gate then skips it.
		local ownLevUntil = kartModel:GetAttribute("Effect_Levitate_Until")
		local ownLevitating = typeof(ownLevUntil) == "number" and nowClock <= ownLevUntil
		local ownHidden = kartModel:GetAttribute("NoContactUntil")
		if typeof(ownHidden) == "number" and nowClock <= ownHidden then
			return
		end
		-- Others are drawn in the past and resolve against our past; leading the contact pose meets near the present.
		local sampleClock = os.clock()
		if sampleClock - pingSampledAt >= PING_SAMPLE_SECONDS then
			pingSampledAt = sampleClock
			local localPlayer = Players.LocalPlayer
			local ok, ping = pcall(localPlayer.GetNetworkPing, localPlayer)
			halfRtt = if ok and typeof(ping) == "number" then ping * 0.5 else 0
			reportViewDelay(RemoteKartNet.renderDelay())
		end
		local lead = 0
		if LiveAttr.bool("Kart_ContactLead", true) then
			lead = math.clamp(RemoteKartNet.renderDelay() + halfRtt, 0, stats.KartContactLeadMax)
		end
		-- A ghosted kart (KartGhostService) still drafts and is still drafted, so it stays in preTickNearby.
		local ownGhosted = kartModel:GetAttribute("Ghosted") == true
		for _, probe in candidates do
			local model = modelByProbe[probe]
			local body = bodyByProbe[probe]
			if not model or not model.Parent or not body or not body.Parent or not probe.Parent then continue end
			-- Match instancing: only ever contact a kart on the EXACT same layer as our own kart, so
			-- overlapping matches (and the lobby) sharing one physical map never bump across instances.
			-- Strict equality, NOT shares(): a lobby kart ("") can SEE a racing match kart but must not
			-- collide with it. Per-frame so it follows layer changes (entering a match / leaving it).
			if not MatchLayer.collides(MatchLayer.kartLayer(model), MatchLayer.kartLayer(kartModel)) then
				continue
			end
			-- Held on the start line (countdown) — don't push off it, or a packed grid jitters.
			if model:GetAttribute("Parked") == true then
				continue
			end
			-- KartHealthConfig.NoContactAttr: a rolling or wrecked kart passes through every contact path.
			local hiddenUntil = model:GetAttribute("NoContactUntil")
			if (typeof(hiddenUntil) == "number" and nowClock <= hiddenUntil) or KartRollController.isRolling(model) then
				continue
			end
			if ownNoColActive then
				local rUntil = model:GetAttribute("Effect_NoCollide_Until")
				if typeof(rUntil) == "number" and nowClock <= rUntil then
					-- Both in a no-collide window: ghost through each other.
					continue
				end
			end
			local kartIdAttr = model:GetAttribute("KartId")
			local rKartId = if typeof(kartIdAttr) == "string" then kartIdAttr else "Default"
			local snapPos, snapYaw, snapVel, snapYawRate, snapT = readSnap(model, nowClock)
			local dtSinceSnap = if snapPos then math.min(math.max(0, nowClock - snapT), 0.1) else 0
			local rYaw: number
			if snapYaw then
				rYaw = snapYaw - snapYawRate * dtSinceSnap
			else
				local _, bodyYaw = body.CFrame:ToOrientation()
				rYaw = bodyYaw
			end
			local dims = dimsByProbe[probe]
			if not dims then continue end
			-- Live scale ratio keeps Giant/Mini contact sizing without re-measuring the model.
			local sr = model:GetScale() / dims.scale
			local rHalfLength = dims.halfL * sr
			local rHalfWidth = dims.halfW * sr
			local rSizeY = dims.sizeY * sr
			local rCenterLocal = dims.centerLocal * sr
			local rLevUntil = model:GetAttribute("Effect_Levitate_Until")
			local rLevitating = typeof(rLevUntil) == "number" and nowClock <= rLevUntil
			local rVelocity = if snapPos then snapVel else Vector3.zero
			local drawn = if snapPos then snapPos + rVelocity * dtSinceSnap else body.Position
			local curr = drawn
			-- A stale pose (snapPos nil) is never led.
			if lead > 0 and snapPos and rVelocity.Magnitude >= LEAD_MIN_SPEED then
				curr = drawn + rVelocity * lead
				rYaw -= math.clamp(snapYawRate * lead, -LEAD_MAX_YAW, LEAD_MAX_YAW)
			end
			-- Contact resolves flat in XZ (dx/dz below discard Y), so a kart hovering overhead shares the
			-- footprint of one driving underneath. Gate on real box overlap in Y: anything lifted clear —
			-- balloon, jump, dive, fling, fly — stops bumping, while karts level with each other (side by
			-- side off a ramp) still do. yawRotate leaves Y alone, so the centre offsets are used raw.
			local vScale = stats.KartHitboxScale or 1.0
			local vGap = math.abs((curr.Y + rCenterLocal.Y) - (ownState.position.Y + stats.KartCenter.Y))
			local vOverlap = vGap <= (stats.KartHalfHeight * ownSize + rSizeY * 0.5) * vScale

			preTickInfoByProbe[probe] = {
				source = probe,
				position = curr,
				drawnPosition = drawn,
				yaw = rYaw,
				velocity = rVelocity,
				-- Live scale feeds mass too: a giant remote wins the separation split against us
					-- and shrugs off our bump, exactly as its own client resolves the pair.
					mass = KartConfigs.massOf(rKartId) * KartConfigs.massScaleFor(sr),
				-- Levitate stays in the gate: its release eases back to BaseY, and dropping below the
				-- height threshold mid-ease shouldn't re-enable bumping before the effect ends.
				grounded = vOverlap and not (ownLevitating or rLevitating),
				halfLength = rHalfLength,
				halfWidth = rHalfWidth,
				centerLocal = rCenterLocal,
				-- Server-stamped window (AbilityService.grantRamWindow), on the shared server clock. This
				-- decides whether WE get flung, so it can't come from the rammer's own client.
				ramming = (tonumber(model:GetAttribute("RamUntil")) or 0) > workspace:GetServerTimeNow(),
				ally = Karts.areAllies(kartModel, model),
			}
			table.insert(preTickNearby, preTickInfoByProbe[probe])
			if ownGhosted or model:GetAttribute("Ghosted") == true then
				continue
			end
			local rOffset = MathUtil.yawRotate(rCenterLocal, rYaw)
			local dx = (curr.X + rOffset.X) - ownCenterX
			local dz = (curr.Z + rOffset.Z) - ownCenterZ
			local dist = math.sqrt(dx * dx + dz * dz)
			if dist < 1e-3 then continue end
			local nx = dx / dist
			local nz = dz / dist
			local cosRY = math.cos(rYaw)
			local sinRY = math.sin(rYaw)
			local rFwdX, rFwdZ = -cosRY, sinRY
			-- Scale half-extents by the hitbox scale so the threshold matches the
			-- visual chassis, not the full BB (spoilers/antennas bumped from too far).
			local hbs = stats.KartHitboxScale or 1.0
			local rOwn = (math.abs(ownHalfL * (ownFwdX * nx + ownFwdZ * nz))
				+ math.abs(ownHalfW * (ownFwdZ * nx - ownFwdX * nz))) * hbs
			local rRemote = (math.abs(rHalfLength * (rFwdX * nx + rFwdZ * nz))
				+ math.abs(rHalfWidth * (rFwdZ * nx - rFwdX * nz))) * hbs
			local bm = 1.0 + math.abs(ownState.velocity) * stats.FixedDt
			local trigger = dist < rOwn + rRemote + bm
			if trigger then
				table.insert(preTickOwnContacts, probe)
			end

			-- Kart_ContactLog: dump contact geometry to spot a kart whose effective
			-- hitbox ballooned past expected (compare rHalfLength/rHalfWidth).
			if trigger and workspace:GetAttribute("Kart_ContactLog") == true and Log.isVerbose() then
				Log.printf(
					"[Contact] %s  dims=(%.2f x %.2f)  rOwn=%.2f rRemote=%.2f  dist=%.2f  threshold=%.2f  ownV=%.1f",
					model.Name,
					rHalfLength * 2, rHalfWidth * 2,
					rOwn, rRemote, dist, rOwn + rRemote + bm,
					ownState.velocity)
			end
		end
	end

	local function getKartContact(probe: BasePart): Types.KartContactInfo?
		return preTickInfoByProbe[probe]
	end

	-- Once per contact episode (KartContact). The tip is the health system's, so it follows its switch and thresholds.
	local function onContactPush(probe: BasePart, dirX: number, dirZ: number, closing: number, share: number)
		local model = modelByProbe[probe]
		if not model then
			return
		end
		ContactNudge.begin(model, dirX, dirZ, closing, share)
		if not KartHealthConfig.enabled() or model:GetAttribute(KartHealthConfig.ActiveAttr) ~= true
			or Karts.areAllies(kartModel, model) then
			return
		end
		local strength = math.clamp((closing - KartHealthConfig.TiltMinClosing)
			/ (KartHealthConfig.TiltFullClosing - KartHealthConfig.TiltMinClosing), 0, 1)
		local amount = strength * share
		if amount >= KartHealthConfig.TiltMinAmount then
			ContactNudge.tip(model, Vector3.new(dirX, 0, dirZ), amount)
		end
		local own = lastOwnState
		local info = preTickInfoByProbe[probe]
		if not own or not info or kartModel:GetAttribute(KartHealthConfig.ActiveAttr) ~= true or Karts.isImmune(model) then
			return
		end
		-- Same flank-only knock KartHealthService.knock stamps, drawn now instead of a round trip late.
		if closing >= KartHealthConfig.TiltMinClosing then
			local fx, fz = -math.cos(info.yaw), math.sin(info.yaw)
			local along = dirX * fx + dirZ * fz
			local lx, lz = dirX - fx * along, dirZ - fz * along
			local lateral = math.sqrt(lx * lx + lz * lz)
			local studs = KartHealthConfig.knockStuds(closing, share)
			if lateral > 1e-3 and studs >= KartHealthConfig.KnockMinStuds then
				ContactNudge.knock(model, lx / lateral * studs, lz / lateral * studs, KartHealthConfig.KnockSeconds)
			end
		end
		-- Same rule and inputs as KartHealthService.impactRoll, so the server's stamp confirms what we already show.
		local vx, vz = -math.cos(own.velDirAngle) * own.velocity, math.sin(own.velDirAngle) * own.velocity
		local drove = math.min(vx * dirX + vz * dirZ, closing)
		local side = math.abs(dirX * math.sin(info.yaw) + dirZ * math.cos(info.yaw))
		if KartHealthConfig.rollsOnImpact(math.sqrt(vx * vx + vz * vz), drove, side) then
			KartRollController.predict(model, info.velocity, info.yaw, Vector3.new(dirX, 0, dirZ), Vector3.new(vx, 0, vz))
		end
	end

	local function onFiltersChanged(cb: () -> ()): () -> ()
		filterListeners[cb] = true
		return function() filterListeners[cb] = nil end
	end

	local function detach()
		filterListeners = {}
	end

	return {
		preTickContacts = preTickOwnContacts,
		preTickNearby = preTickNearby,
		getKartContact = getKartContact,
		onContactPush = onContactPush,
		captureContacts = captureContacts,
		makeRaycastParams = makeRaycastParams,
		makeOverlapParams = makeOverlapParams,
		onFiltersChanged = onFiltersChanged,
		detach = detach,
	}
end

return RemoteContactProvider
