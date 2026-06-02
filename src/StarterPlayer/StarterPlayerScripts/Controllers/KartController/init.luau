--!strict
--@title: KartController
--@author: wharkk
--@date: 05/23/26
--[[@description:
	Client-side coordinator for karts in Workspace.Karts under the
	network-ownership sync model.

	Responsibilities:
	  - Watch Workspace.Karts for kart models appearing and disappearing.
	  - For each kart, read OwnerUserId + KartId attributes (set by the
	    server on clone, replicated atomically with the parent).
	  - If OwnerUserId == LocalPlayer.UserId, attach an OwnKartView (runs
	    the local kinematic predictor under engine network ownership).
	  - Otherwise attach a RemoteKartView (cosmetics only — engine
	    replicates the Body CFrame natively).

	No KartSnapshotBatch wiring: there are no server snapshots in this
	build. Per-kart state arrives via engine physics replication (CFrame)
	plus a few driver-published attributes (SnapVelocity, etc.).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local InputGather = require(script:WaitForChild("InputGather"))
local DebugHUD = require(script:WaitForChild("DebugHUD"))
local AbilityHUD = require(script:WaitForChild("AbilityHUD"))
local MobileHud = require(script:WaitForChild("MobileHud"))
local OwnKartView = require(script:WaitForChild("OwnKartView"))
local RemoteKartView = require(script:WaitForChild("RemoteKartView"))
local TeammateMarker = require(script:WaitForChild("TeammateMarker"))
local TeamSwitchHUD = require(script:WaitForChild("TeamSwitchHUD"))
local KartSwitchHUD = require(script:WaitForChild("KartSwitchHUD"))

local DEFAULT_KART_ID = "Default"

type ViewHandle = {
	onSnapshot: (snap: any) -> (),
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
local pendingAttach: { [Model]: boolean } = {}

local function readKartIdentity(model: Model): (number?, string)
	local owner = model:GetAttribute("OwnerUserId")
	local kartId = model:GetAttribute("KartId")
	local ownerNum = if typeof(owner) == "number" then owner else nil
	local kartIdStr = if typeof(kartId) == "string" then kartId else DEFAULT_KART_ID
	return ownerNum, kartIdStr
end

local function doAttach(model: Model, ownerUserId: number, kartId: string)
	if entries[model] then return end
	if not model.Parent then return end

	local existing = entriesByOwner[ownerUserId]
	if existing and existing.model ~= model then
		entries[existing.model] = nil
		existing.handle.detach()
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
end

local function attachKart(model: Model)
	if entries[model] or pendingAttach[model] then return end
	local ownerUserId, kartId = readKartIdentity(model)
	if ownerUserId ~= nil then
		doAttach(model, ownerUserId, kartId)
		return
	end

	-- OwnerUserId hasn't replicated yet. Wait for it via the attribute
	-- change signal. Without this retry the kart would be permanently
	-- un-routed in a late-joining server.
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
end

function KartController:Init()
	InputGather.startListening()
	DebugHUD.create()
	AbilityHUD.attach()
	MobileHud.attach()

	-- Race start-line gate: RoundService fires KartDriveEnable(false) to freeze
	-- this driver's kart before GO and (true) to release it. InputGather returns
	-- neutral input while disabled so the kart holds on the line.
	task.spawn(function()
		local events = ReplicatedStorage:WaitForChild("Events")
		local driveEnable = events:WaitForChild("KartDriveEnable") :: RemoteEvent
		driveEnable.OnClientEvent:Connect(function(enabled)
			InputGather.driveEnabled = enabled ~= false
		end)
	end)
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

	for _, child in kartsFolder:GetChildren() do
		if child:IsA("Model") then
			task.spawn(attachKart, child)
		end
	end

	TeammateMarker.start()
	TeamSwitchHUD.start()
	KartSwitchHUD.start()
end

return KartController
