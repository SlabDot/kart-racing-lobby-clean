--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: RemoteContactProvider
--[[
	Owns the client-side kart-vs-kart contact prediction. Watches Workspace.Karts
	for sibling karts, keeps a spatial index of their SnapPosition attributes,
	and on each tick produces:
	  * an updated preTickInfoByProbe table for Tick.run's bump resolver,
	  * a preTickOwnContacts list for the upcoming tick's broad phase.

	Also produces the RaycastParams / OverlapParams that exclude other karts'
	models from world raycasts (so wall queries don't trip on neighbour kart
	geometry).

	Constructor returns a handle:
	  provider.preTickContacts: { BasePart }      -- table reference, stable
	  provider.getKartContact(probe): info?        -- live lookup
	  provider.captureContacts()                   -- call once per fixedStep
	  provider.makeRaycastParams(): RaycastParams
	  provider.makeOverlapParams(): OverlapParams
	  provider.onFiltersChanged: Signal-ish (subscribe(cb): unsubscribe)
	  provider.detach()
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Utilities = Shared:WaitForChild("Utilities")
local Kart = Shared:WaitForChild("Kart")
local KartConfigs = require(Kart:WaitForChild("KartConfigs"))
local Types = require(Kart:WaitForChild("Types"))
local MathUtil = require(Kart:WaitForChild("MathUtil"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))

local KART_BODY_TAG = "Kart"

export type Provider = {
	preTickContacts: { BasePart },
	getKartContact: (probe: BasePart) -> Types.KartContactInfo?,
	captureContacts: (ownState: Types.KartState) -> (),
	makeRaycastParams: () -> RaycastParams,
	makeOverlapParams: () -> OverlapParams,
	onFiltersChanged: (cb: () -> ()) -> () -> (),
	detach: () -> (),
}

export type Options = {
	kartModel: Model,
	rootPart: BasePart,
	stats: KartConfigs.Stats,
	trove: any,
}

local function contactQueryPosition(position: Vector3): Vector3
	return Vector3.new(position.X, 0, position.Z)
end

local function remoteQueryPosition(model: Model, body: BasePart): Vector3
	local snapPosAttr = model:GetAttribute("SnapPosition")
	if typeof(snapPosAttr) == "Vector3" then
		return contactQueryPosition(snapPosAttr)
	end
	return contactQueryPosition(body.Position)
end

local RemoteContactProvider = {}

function RemoteContactProvider.new(opts: Options): Provider
	local kartModel = opts.kartModel
	local rootPart = opts.rootPart
	local stats = opts.stats
	local trove = opts.trove

	local preTickInfoByProbe: { [BasePart]: Types.KartContactInfo } = {}
	local preTickOwnContacts: { BasePart } = {}
	local octree = ModuleUtils.Octree.new()
	local nodes: { [BasePart]: any } = {}
	local modelByProbe: { [BasePart]: Model } = {}
	local probeByModel: { [Model]: BasePart } = {}
	local modelTroves: { [Model]: any } = {}

	-- Filter rebuild listeners. Anything that depends on which karts exist
	-- (RaycastParams / OverlapParams) subscribes here.
	local filterListeners: { [() -> ()]: boolean } = {}
	local function notifyFiltersChanged()
		for cb in filterListeners do cb() end
	end

	local function buildIgnoreList(): { Instance }
		local ignore: { Instance } = { kartModel }
		local localPlayer = Players.LocalPlayer
		if localPlayer and localPlayer.Character then
			table.insert(ignore, localPlayer.Character)
		end
		for _, tagged in CollectionService:GetTagged(KART_BODY_TAG) do
			if tagged ~= rootPart then
				local model = tagged:FindFirstAncestorOfClass("Model")
				if model then
					table.insert(ignore, model)
				else
					table.insert(ignore, tagged)
				end
			end
		end
		return ignore
	end

	local function makeRaycastParams(): RaycastParams
		local rcp = RaycastParams.new()
		rcp.FilterType = Enum.RaycastFilterType.Exclude
		rcp.FilterDescendantsInstances = buildIgnoreList()
		rcp.IgnoreWater = false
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
			nodes[probe] = octree:CreateNode(remoteQueryPosition(model, body), probe)
			modelTrove:Connect(model:GetAttributeChangedSignal("SnapPosition"), function()
				local node = nodes[probe]
				if node and body.Parent and model.Parent then
					node:SetPosition(remoteQueryPosition(model, body))
				end
			end)
		end))
	end

	local kartsFolder = workspace:FindFirstChild("Karts")
	if kartsFolder then
		for _, child in kartsFolder:GetChildren() do register(child) end
		trove:Connect(kartsFolder.ChildAdded, register)
		trove:Connect(kartsFolder.ChildRemoved, unregister)
	end

	trove:Connect(CollectionService:GetInstanceAddedSignal(KART_BODY_TAG), function(part)
		if part ~= rootPart then notifyFiltersChanged() end
	end)
	trove:Connect(CollectionService:GetInstanceRemovedSignal(KART_BODY_TAG), function()
		notifyFiltersChanged()
	end)

	local function captureContacts(ownState: Types.KartState)
		table.clear(preTickInfoByProbe)
		table.clear(preTickOwnContacts)
		local ownCosY = math.cos(ownState.yaw)
		local ownSinY = math.sin(ownState.yaw)
		local ownFwdX, ownFwdZ = -ownCosY, ownSinY
		local ownOffset = MathUtil.yawRotate(stats.KartCenter, ownState.yaw)
		local ownCenterX = ownState.position.X + ownOffset.X
		local ownCenterZ = ownState.position.Z + ownOffset.Z

		-- Refresh node positions in case a remote SnapPosition arrived but
		-- the AttributeChanged listener hasn't fired yet (race with frame
		-- ordering).
		for probe, node in nodes do
			local model = modelByProbe[probe]
			local body = if model then model:FindFirstChild("Body") :: BasePart? else nil
			if not model or not model.Parent or not body or not probe.Parent then
				if model then unregister(model) end
				continue
			end
			node:SetPosition(remoteQueryPosition(model, body))
		end

		local broadMargin = 1.0 + math.abs(ownState.velocity) * stats.FixedDt
		local queryRadius = math.sqrt(stats.KartHalfLength * stats.KartHalfLength + stats.KartHalfWidth * stats.KartHalfWidth) + broadMargin + 96
		local candidates = octree:RadiusSearch(contactQueryPosition(Vector3.new(ownCenterX, 0, ownCenterZ)), queryRadius)
		-- Magnet pairs (and any future "paired no-collide" effects) skip
		-- the kart-vs-kart contact resolver so the integrator doesn't
		-- generate pendingImpulse / pendingSeparation between two karts
		-- that are explicitly meant to ghost through each other. The
		-- Roblox CollisionGroup path (MagnetActive ↔ MagnetActive = false)
		-- handles physics-engine collision; this path handles the custom
		-- contact predictor — different pipelines, both need to opt out.
		-- Synced server clock. Effect_NoCollide_Until is stamped server-side
		-- (Effects.luau, on workspace:GetServerTimeNow()) and SnapTimestamp
		-- below is server-stamped too — os.clock() here is a different
		-- per-process timeline, so the comparisons would be garbage in a real
		-- (non-local) server.
		local nowClock = workspace:GetServerTimeNow()
		local ownNoCollideUntil = kartModel:GetAttribute("Effect_NoCollide_Until")
		local ownNoColActive = typeof(ownNoCollideUntil) == "number" and nowClock <= ownNoCollideUntil
		for _, probe in candidates do
			local model = modelByProbe[probe]
			local body = if model then model:FindFirstChild("Body") :: BasePart? else nil
			if not model or not model.Parent or not body or not probe.Parent then continue end
			if ownNoColActive then
				local rUntil = model:GetAttribute("Effect_NoCollide_Until")
				if typeof(rUntil) == "number" and nowClock <= rUntil then
					-- Both karts in a no-collide window: ghost through each
					-- other. Other (non-paired) karts still bump normally.
					continue
				end
			end
			local kartIdAttr = model:GetAttribute("KartId")
			local rKartId = if typeof(kartIdAttr) == "string" then kartIdAttr else "Default"
			local snapTimeAttr = model:GetAttribute("SnapTimestamp")
			local dtSinceSnap = if typeof(snapTimeAttr) == "number" then math.min(math.max(0, nowClock - snapTimeAttr), 0.1) else 0
			local snapYawAttr = model:GetAttribute("SnapYaw")
			local snapYawRateAttr = model:GetAttribute("SnapYawRate")
			local rYaw: number
			if typeof(snapYawAttr) == "number" then
				local yawRate = if typeof(snapYawRateAttr) == "number" then snapYawRateAttr else 0
				rYaw = snapYawAttr - yawRate * dtSinceSnap
			else
				local _, bodyYaw = body.CFrame:ToOrientation()
				rYaw = bodyYaw
			end
			local rBBCFrame, rBBSize = model:GetBoundingBox()
			local rHalfLength = rBBSize.X * 0.5
			local rHalfWidth = rBBSize.Z * 0.5
			local rCenterLocal = body.CFrame:ToObjectSpace(rBBCFrame).Position
			local snapVelAttr = model:GetAttribute("SnapVelocity")
			local rVelocity = if typeof(snapVelAttr) == "Vector3" then snapVelAttr else Vector3.zero
			local snapPosAttr = model:GetAttribute("SnapPosition")
			local curr
			if typeof(snapPosAttr) == "Vector3" and typeof(snapTimeAttr) == "number" then
				curr = snapPosAttr + rVelocity * dtSinceSnap
			else
				curr = body.Position
			end
			preTickInfoByProbe[probe] = {
				position = curr,
				yaw = rYaw,
				velocity = rVelocity,
				mass = KartConfigs.massOf(rKartId),
				grounded = true,
				halfLength = rHalfLength,
				halfWidth = rHalfWidth,
				centerLocal = rCenterLocal,
				ramming = model:GetAttribute("Ramming") == true,
			}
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
			-- Scale own and remote half-extents by the configured hitbox
			-- scale so the contact threshold matches the visual chassis
			-- (not the full model BB, which includes spoilers / antennas
			-- and made kart-vs-kart bumps trigger from too far away).
			local hbs = stats.KartHitboxScale or 1.0
			local rOwn = (math.abs(stats.KartHalfLength * (ownFwdX * nx + ownFwdZ * nz))
				+ math.abs(stats.KartHalfWidth * (ownFwdZ * nx - ownFwdX * nz))) * hbs
			local rRemote = (math.abs(rHalfLength * (rFwdX * nx + rFwdZ * nz))
				+ math.abs(rHalfWidth * (rFwdZ * nx - rFwdX * nz))) * hbs
			local bm = 1.0 + math.abs(ownState.velocity) * stats.FixedDt
			local trigger = dist < rOwn + rRemote + bm
			if trigger then
				table.insert(preTickOwnContacts, probe)
			end

			-- Toggled by workspace.Kart_ContactLog = true. Prints the
			-- contact geometry so you can see when a kart's effective
			-- hitbox is bigger than expected (e.g. AFK kart whose
			-- bounding box has somehow ballooned). Shows the remote
			-- kart's BB size, the projected half-extents (rOwn/rRemote),
			-- the actual contact distance, and the contact threshold.
			-- Compare rHalfLength/rHalfWidth between karts to spot
			-- abnormally large bounding boxes.
			if trigger and workspace:GetAttribute("Kart_ContactLog") == true then
				print(string.format(
					"[Contact] %s  bbSize=(%.2f x %.2f)  rOwn=%.2f rRemote=%.2f  dist=%.2f  threshold=%.2f  ownV=%.1f",
					model.Name,
					rBBSize.X, rBBSize.Z,
					rOwn, rRemote, dist, rOwn + rRemote + bm,
					ownState.velocity))
			end
		end
	end

	local function getKartContact(probe: BasePart): Types.KartContactInfo?
		return preTickInfoByProbe[probe]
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
		getKartContact = getKartContact,
		captureContacts = captureContacts,
		makeRaycastParams = makeRaycastParams,
		makeOverlapParams = makeOverlapParams,
		onFiltersChanged = onFiltersChanged,
		detach = detach,
	}
end

return RemoteContactProvider
