--!strict
--@title: KartController
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Client coordinator for the karts under Workspace.Karts in the
	network-ownership model.

	What it does:
	  - Tracks kart Models entering/leaving Workspace.Karts.
	  - Reads each kart's OwnerUserId + KartId attributes (server-set on clone,
	    replicated with the model).
	  - Routes the local player's kart to an OwnKartView (the locally simulated
	    predictor running under engine network ownership) and every other kart
	    to a RemoteKartView (cosmetic only; the engine replicates the Body CFrame).

	There is no snapshot stream in this build: per-kart motion comes from engine
	physics replication plus a handful of driver-published attributes.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local InputGather = require(script:WaitForChild("InputGather"))
local DebugHUD = require(script:WaitForChild("DebugHUD"))
local AbilityHUD = require(script:WaitForChild("AbilityHUD"))
local AdminPanel = require(script:WaitForChild("AdminPanel"))
local AnnounceBanner = require(script:WaitForChild("AnnounceBanner"))
local MobileHud = require(script:WaitForChild("MobileHud"))
local OwnKartView = require(script:WaitForChild("OwnKartView"))
local RemoteKartView = require(script:WaitForChild("RemoteKartView"))
local TeammateMarker = require(script:WaitForChild("TeammateMarker"))
local TeamSwitchHUD = require(script:WaitForChild("TeamSwitchHUD"))
local KartSwitchHUD = require(script:WaitForChild("KartSwitchHUD"))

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

-- Read OwnerUserId (nil if not replicated yet) and KartId (falling back to the
-- default skin id) off a kart model's attributes.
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
	if byModel[model] or waiting[model] then return end

	local owner, kartId = resolveIdentity(model)
	if owner ~= nil then
		bindView(model, owner, kartId)
		return
	end

	-- OwnerUserId hasn't arrived yet (common on late joins). Wait for it via the
	-- attribute-changed signal with a poll+deadline backstop, then bind.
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

function KartController:Init()
	InputGather.startListening()
	DebugHUD.create()
	AbilityHUD.attach()
	AdminPanel.attach()
	AnnounceBanner.attach()
	MobileHud.attach()

	-- Start-line gate: RoundService toggles KartDriveEnable(false/true) to hold
	-- and release this driver before/after GO. InputGather returns neutral input
	-- while disabled so the kart stays put.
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
	TeamSwitchHUD.start()
	KartSwitchHUD.start()
end

return KartController
