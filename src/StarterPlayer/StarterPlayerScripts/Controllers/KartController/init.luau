--!strict
--@title: KartController
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Client coordinator for karts under Workspace.Karts. Local player's kart goes to OwnKartView
	(locally simulated under network ownership), all others to RemoteKartView (cosmetic; engine
	replicates the Body CFrame). No snapshot stream -- just physics replication plus a few attributes.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local InputGather = require(script:WaitForChild("Input"):WaitForChild("InputGather"))
local DebugHUD = require(script:WaitForChild("Debug"):WaitForChild("DebugHUD"))
local AbilityHUD = require(script:WaitForChild("Abilities"):WaitForChild("AbilityHUD"))
local StatsMenu = require(script:WaitForChild("Debug"):WaitForChild("StatsMenu"))
local MenuManager = require(script.Parent:WaitForChild("Scripts"):WaitForChild("MenuManager"))
local AdminPanel = require(script:WaitForChild("Admin"):WaitForChild("AdminPanel"))
local AdminSizeFX = require(script:WaitForChild("Admin"):WaitForChild("AdminSizeFX"))
local AdminFlyFX = require(script:WaitForChild("Admin"):WaitForChild("AdminFlyFX"))
local AbilitySlotState = require(script:WaitForChild("Abilities"):WaitForChild("AbilitySlotState"))
local AnnounceBanner = require(script:WaitForChild("UI"):WaitForChild("AnnounceBanner"))
local MobileHud = require(script:WaitForChild("UI"):WaitForChild("MobileHud"))
local OwnKartView = require(script:WaitForChild("Views"):WaitForChild("OwnKartView"))
local RemoteKartView = require(script:WaitForChild("Views"):WaitForChild("RemoteKartView"))
local TeammateMarker = require(script:WaitForChild("TeammateMarker"))
local UiConfig = require(script.Parent:WaitForChild("Scripts"):WaitForChild("UiConfig"))

local FALLBACK_KART_ID = "Default"
local IDENTITY_WAIT = 5
local RETRY_DELAY = 0.5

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

local byModel: { [Model]: KartEntry } = {}
local byOwner: { [number]: KartEntry } = {}
local waiting: { [Model]: boolean } = {}
-- While true, every kart view is detached and none rebind. Used by the PostRace
-- winner cinematic so the server's authoritative (anchored) Body pose is the
-- single source of truth — no local sim / RemoteKartView fighting the hero line.
local frozen = false

-- Read OwnerUserId (nil until replicated) and KartId (falls back to default skin) off a kart model.
local function resolveIdentity(model: Model): (number?, string)
	local owner = model:GetAttribute("OwnerUserId")
	local kartId = model:GetAttribute("KartId")
	return (if typeof(owner) == "number" then owner else nil),
		(if typeof(kartId) == "string" then kartId else FALLBACK_KART_ID)
end

local bindView -- forward decl so the retry closure can call it

function bindView(model: Model, ownerUserId: number, kartId: string)
	if byModel[model] or not model.Parent then return end

	-- One kart per owner: if this owner already had a different model, drop it.
	local prev = byOwner[ownerUserId]
	if prev and prev.model ~= model then
		byModel[prev.model] = nil
		prev.handle.detach()
	end

	local lp = Players.LocalPlayer
	local isOwn = lp ~= nil and ownerUserId == lp.UserId
	local handle: ViewHandle = if isOwn
		then OwnKartView.attach(model, kartId)
		else RemoteKartView.attach(model, kartId)

	-- A failed view (e.g. parts not ready) gets one delayed retry.
	if handle.failed then
		task.delay(RETRY_DELAY, function()
			if model.Parent and not byModel[model] then
				local o, k = resolveIdentity(model)
				if o ~= nil then bindView(model, o, k) end
			end
		end)
		return
	end

	local entry: KartEntry = { model = model, handle = handle, ownerUserId = ownerUserId, isOwn = isOwn }
	byModel[model] = entry
	byOwner[ownerUserId] = entry
end

local function onKartAdded(model: Model)
	if frozen or byModel[model] or waiting[model] then return end

	local owner, kartId = resolveIdentity(model)
	if owner ~= nil then
		bindView(model, owner, kartId)
		return
	end

	-- OwnerUserId not here yet (common on late joins): wait via attribute signal + poll/deadline, then bind.
	waiting[model] = true
	task.spawn(function()
		local deadline = os.clock() + IDENTITY_WAIT
		local resolved = false
		local conn = model:GetAttributeChangedSignal("OwnerUserId"):Connect(function()
			resolved = true
		end)
		while not resolved and os.clock() < deadline and model.Parent do
			task.wait(0.05)
			if model:GetAttribute("OwnerUserId") ~= nil then resolved = true end
		end
		conn:Disconnect()
		waiting[model] = nil
		if not model.Parent then return end
		local o, k = resolveIdentity(model)
		if o == nil then
			warn(string.format("[KartController] Kart %s never got OwnerUserId; skipping", model.Name))
			return
		end
		bindView(model, o, k)
	end)
end

local function onKartRemoved(model: Model)
	local entry = byModel[model]
	if not entry then return end
	byModel[model] = nil
	if byOwner[entry.ownerUserId] == entry then
		byOwner[entry.ownerUserId] = nil
	end
	entry.handle.detach()
end

-- Detach every kart view (stops local sim, chase camera, and spectator pose
-- writes) and block rebinds, handing kart poses to the server for the cinematic.
function KartController.freezeAll()
	frozen = true
	for model, entry in byModel do
		byModel[model] = nil
		if byOwner[entry.ownerUserId] == entry then
			byOwner[entry.ownerUserId] = nil
		end
		entry.handle.detach()
	end
end

-- Re-enable view binding. Karts present at this point have no view; the next
-- round's freshly spawned karts (the normal case) bind cleanly via ChildAdded.
function KartController.unfreeze()
	frozen = false
end

function KartController:Init()
	InputGather.startListening()
	if UiConfig.Debug then
		DebugHUD.create() -- single debug overlay, off by default (UiConfig.Debug)
	end
	AbilityHUD.attach()
	StatsMenu.attach()
	AdminPanel.attach()
	AdminSizeFX.start()
	AdminFlyFX.start()
	AbilitySlotState.start()
	AnnounceBanner.attach()
	MobileHud.attach()
	MenuManager.attachLauncher() -- the "☰" menu button (touch entry point for every menu)

	-- Start-line gate: RoundService toggles KartDriveEnable to hold/release the driver around GO.
	task.spawn(function()
		local events = ReplicatedStorage:WaitForChild("Events")
		local driveEnable = events:WaitForChild("KartDriveEnable") :: RemoteEvent
		driveEnable.OnClientEvent:Connect(function(enabled)
			InputGather.driveEnabled = enabled ~= false
		end)
	end)
end

function KartController:Start()
	local folder = Workspace:WaitForChild("Karts") :: Folder

	folder.ChildAdded:Connect(function(child)
		if child:IsA("Model") then onKartAdded(child) end
	end)
	folder.ChildRemoved:Connect(function(child)
		if child:IsA("Model") then onKartRemoved(child) end
	end)
	for _, child in folder:GetChildren() do
		if child:IsA("Model") then task.spawn(onKartAdded, child) end
	end

	TeammateMarker.start()
end

return KartController
