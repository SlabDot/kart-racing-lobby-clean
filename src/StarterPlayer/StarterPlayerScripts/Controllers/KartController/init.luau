--!strict
--@title: KartController
--@author: wharkk
--@date: 05/10/26
--[[@description:
	Client-side coordinator for N concurrent karts in Workspace.Karts.

	Responsibilities:
	  - Watch Workspace.Karts for kart models appearing and disappearing.
	  - For each kart, read OwnerUserId + KartId attributes (set by
	    the server on clone, replicated atomically with the parent).
	  - If OwnerUserId == LocalPlayer.UserId, attach an OwnKartView
	    (prediction + rollback + own input + camera + cosmetics).
	  - Otherwise attach a RemoteKartView (snapshot interpolation +
	    cosmetics, no camera, no input gather).
	  - Route batched KartSnapshot entries to the matching handle.

	The Workspace.Karts ChildAdded/Removed events drive the lifecycle.
	Existing children at :Start are enumerated explicitly so late
	joiners and Studio-restart cases pick up already-replicated karts.

	InputGather.startListening and DebugHUD.create are session-singleton
	concerns that run at :Init regardless of own-kart presence.
	OwnKartView wires InputGather.coinDeltaCallback at attach time and
	clears it at detach time, so coin keys only fire when an own kart
	is alive.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Kart = Shared:WaitForChild("Kart")
local Types = require(Kart:WaitForChild("Types"))
local Tuning = require(Kart:WaitForChild("Tuning"))
local ZapClient = require(ReplicatedStorage:WaitForChild("ZapClient"))

local InputGather = require(script:WaitForChild("InputGather"))
local DebugHUD = require(script:WaitForChild("DebugHUD"))
local OwnKartView = require(script:WaitForChild("OwnKartView"))
local RemoteKartView = require(script:WaitForChild("RemoteKartView"))

local DEFAULT_KART_ID = "Default"
local DEBUG_KART_NET = Tuning.DEBUG_KART_NET == true
local DEBUG_KART_NET_INTERVAL = 2

type ViewHandle = {
	onSnapshot: (snap: Types.Snapshot) -> (),
	detach: () -> (),
	failed: boolean?,
}

type KartEntry = {
	model: Model,
	handle: ViewHandle,
	ownerUserId: number,
	isOwn: boolean,
}

local KartController = {}

local kartsFolder: Folder
local entries: { [Model]: KartEntry } = {}
local entriesByOwner: { [number]: KartEntry } = {}
local lastSnapshotByOwner: { [number]: Types.Snapshot } = {}
local lastSnapshotAtByOwner: { [number]: number } = {}
local lastClientNetDebugAt = 0

local function debugKartNet(message: string)
	if DEBUG_KART_NET then
		local localPlayer = Players.LocalPlayer
		local prefix = if localPlayer then string.format("[KartNet][Client:%s/%d] ", localPlayer.Name, localPlayer.UserId) else "[KartNet][Client] "
		print(prefix .. message)
	end
end

local function debugKartNetThrottled(message: string)
	if not DEBUG_KART_NET then return end
	local now = os.clock()
	if now - lastClientNetDebugAt < DEBUG_KART_NET_INTERVAL then return end
	lastClientNetDebugAt = now
	debugKartNet(message)
end

local function readKartIdentity(model: Model): (number?, string)
	local owner = model:GetAttribute("OwnerUserId")
	local kartId = model:GetAttribute("KartId")
	local ownerNum = if typeof(owner) == "number" then owner else nil
	local kartIdStr = if typeof(kartId) == "string" then kartId else DEFAULT_KART_ID
	return ownerNum, kartIdStr
end

local pendingAttach: { [Model]: boolean } = {}

local function doAttach(model: Model, ownerUserId: number, kartId: string)
	if entries[model] then return end
	if not model.Parent then return end

	local existing = entriesByOwner[ownerUserId]
	if existing and existing.model ~= model then
		entries[existing.model] = nil
		existing.handle.detach()
		debugKartNet(string.format("replaced stale entry owner=%d old=%s new=%s", ownerUserId, existing.model.Name, model.Name))
	end

	local localPlayer = Players.LocalPlayer
	local isOwn = localPlayer ~= nil and ownerUserId == localPlayer.UserId

	local handle: ViewHandle
	if isOwn then
		handle = OwnKartView.attach(model, kartId)
	else
		handle = RemoteKartView.attach(model, kartId)
	end
	if handle.failed then
		debugKartNet(string.format("attach failed owner=%d kartId=%s own=%s model=%s; retrying", ownerUserId, kartId, tostring(isOwn), model.Name))
		task.delay(0.5, function()
			if model.Parent and not entries[model] then
				local owner2, kartId2 = readKartIdentity(model)
				if owner2 ~= nil then
					doAttach(model, owner2, kartId2)
			end
			end
		end)
		return
	end

	local entry: KartEntry = {
		model = model,
		handle = handle,
		ownerUserId = ownerUserId,
		isOwn = isOwn,
	}
	entries[model] = entry
	entriesByOwner[ownerUserId] = entry
	debugKartNet(string.format("attach owner=%d kartId=%s own=%s model=%s", ownerUserId, kartId, tostring(isOwn), model.Name))

	local pendingSnap = lastSnapshotByOwner[ownerUserId]
	if pendingSnap then
		handle.onSnapshot(pendingSnap)
	end
end

local function attachKart(model: Model)
	if entries[model] or pendingAttach[model] then return end
	local ownerUserId, kartId = readKartIdentity(model)
	if ownerUserId ~= nil then
		doAttach(model, ownerUserId, kartId)
		return
	end

	-- OwnerUserId hasn't replicated yet. Wait for it via the attribute
	-- change signal. Happens when a new player joins an existing server
	-- and ChildAdded fires before the model's attributes have caught up.
	-- Without this retry the kart would be permanently un-routed: snapshots
	-- for it would have no matching entry, so the driver's OwnKartView
	-- never bootstraps and they can't drive.
	pendingAttach[model] = true
	task.spawn(function()
		local deadline = os.clock() + 5
		local conn: RBXScriptConnection? = nil
		local resolved = false
		conn = model:GetAttributeChangedSignal("OwnerUserId"):Connect(function()
			resolved = true
		end)
		while not resolved and os.clock() < deadline and model.Parent do
			task.wait(0.05)
			if model:GetAttribute("OwnerUserId") ~= nil then
				resolved = true
			end
		end
		if conn then conn:Disconnect() end
		pendingAttach[model] = nil
		if not model.Parent then return end
		local owner2, kartId2 = readKartIdentity(model)
		if owner2 == nil then
			warn(string.format("[KartController] Kart %s OwnerUserId never replicated, skipping", model.Name))
			return
		end
		doAttach(model, owner2, kartId2)
	end)
end

local function detachKart(model: Model)
	local entry = entries[model]
	if not entry then return end
	entries[model] = nil
	if entriesByOwner[entry.ownerUserId] == entry then
		entriesByOwner[entry.ownerUserId] = nil
	end
	entry.handle.detach()
	debugKartNet(string.format("detach owner=%d own=%s model=%s", entry.ownerUserId, tostring(entry.isOwn), model.Name))
end

local function findKartModelByOwner(ownerUserId: number): Model?
	if not kartsFolder then return nil end
	for _, child in kartsFolder:GetChildren() do
		if child:IsA("Model") then
			local owner, _kartId = readKartIdentity(child)
			if owner == ownerUserId then
				return child
			end
		end
	end
	return nil
end

local function ensureEntryForOwner(ownerUserId: number): KartEntry?
	local entry = entriesByOwner[ownerUserId]
	if entry and entry.model.Parent then
		return entry
	end
	local model = findKartModelByOwner(ownerUserId)
	if not model then
		return nil
	end
	attachKart(model)
	return entriesByOwner[ownerUserId]
end

local function onSnapshotBatch(payload)
	for _, batchEntry in payload.Entries do
		local s = batchEntry.Snap
		local snap: Types.Snapshot = {
			tick = s.Tick,
			kartId = s.KartId,
			position = s.Position,
			yaw = s.Yaw,
			velDirAngle = s.VelDirAngle,
			velocity = s.Velocity,
			drift = s.Drift,
			boostRemaining = s.BoostRemaining,
			coins = s.Coins,
			surfaceName = s.SurfaceName,
			onGround = s.OnGround,
			verticalVel = s.VerticalVel,
			airHorizontalVel = s.AirHorizontalVel,
			steer = s.Steer,
			lastGroundNormal = s.LastGroundNormal,
			appliedClientTick = s.AppliedClientTick,
			stalled = s.Stalled,
			stallCount = s.StallCount,
			clientLagOffset = s.ClientLagOffset,
			collidedThisTick = batchEntry.Snap.CollidedThisTick,
			sustainTimer = s.SustainTimer,
			sustainBonus = s.SustainBonus,
		}
		local ownerUserId = batchEntry.OwnerUserId
		lastSnapshotByOwner[ownerUserId] = snap
		lastSnapshotAtByOwner[ownerUserId] = os.clock()
		local entry = ensureEntryForOwner(ownerUserId)
		if entry then
			entry.handle.onSnapshot(snap)
		elseif DEBUG_KART_NET then
			debugKartNet(string.format("snapshot dropped owner=%d reason=no-model tick=%d pos=(%.1f,%.1f,%.1f)", ownerUserId, snap.tick, snap.position.X, snap.position.Y, snap.position.Z))
		end
	end
	if DEBUG_KART_NET then
		local owners = {}
		for ownerUserId, entry in entriesByOwner do
			local lastAt = lastSnapshotAtByOwner[ownerUserId]
			local age = if lastAt then os.clock() - lastAt else -1
			table.insert(owners, string.format("%d own=%s model=%s age=%.1f", ownerUserId, tostring(entry.isOwn), entry.model.Name, age))
		end
		debugKartNetThrottled(string.format("snapBatch entries=%d views=[%s]", #payload.Entries, table.concat(owners, " | ")))
	end
end

function KartController:Init()
	InputGather.startListening()
	DebugHUD.create()
end

function KartController:Start()
	kartsFolder = Workspace:WaitForChild("Karts") :: Folder

	kartsFolder.ChildAdded:Connect(function(child)
		if child:IsA("Model") then
			attachKart(child)
		end
	end)

	kartsFolder.ChildRemoved:Connect(function(child)
		if child:IsA("Model") then
			detachKart(child)
		end
	end)
	
	ZapClient.KartSnapshotBatch.On(onSnapshotBatch)

	for _, child in kartsFolder:GetChildren() do
		if child:IsA("Model") then
			task.spawn(attachKart, child)
		end
	end
end
return KartController
