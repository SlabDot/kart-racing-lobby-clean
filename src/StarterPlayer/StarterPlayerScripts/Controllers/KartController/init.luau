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
local ClockDebug = require(script:WaitForChild("Debug"):WaitForChild("ClockDebug"))
local StreamDebug = require(script:WaitForChild("Debug"):WaitForChild("StreamDebug"))
local ContactDebug = require(script:WaitForChild("Debug"):WaitForChild("ContactDebug"))
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local AbilityHUD = Import("AbilityHUD")
local AbilityFX = Import("AbilityFX")
local HitVignette = Import("HitVignette")
local StatsMenu = Import("StatsMenu")
local MenuManager = Import("MenuManager")
local AdminPanel = Import("AdminPanel")
local AdminSizeFX = Import("AdminSizeFX")
local AdminFlyFX = Import("AdminFlyFX")
local AbilitySlotState = Import("AbilitySlotState")
local AnnounceBanner = Import("AnnounceBanner")
local MobileHud = Import("MobileHud")
local OwnKartView = Import("OwnKartView")
local RemoteKartView = Import("RemoteKartView")
local KartNamePlate = Import("KartNamePlate")
local TeammateMarker = Import("TeammateMarker")
local UiConfig = Import("UiConfig")
local MatchScene = Import("Scripts/MatchScene")
local MatchLayer = Import("Scripts/MatchLayer")
local Zones = Import("Scripts/Zones")
local RemoteKartNet = Import("RemoteKartNet")
local KartVisualGraft = require(script:WaitForChild("KartVisualGraft"))

local FALLBACK_KART_ID = "Default"
local IDENTITY_WAIT = 5
local RETRY_DELAY = 0.5
-- Long enough for the scene folder, the pin and the first pose batch to land after a layer change,
-- short enough that the warning is still next to the thing the player just did.
local AUDIT_DELAY = 4
local AUDIT_POSE_STALE = 2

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
-- The layer the freeze was taken on. A kart arriving on a DIFFERENT layer is the next race starting,
-- which is the one case neither release path covers (see onKartAdded).
local frozenLayer = ""
-- While true, the LOCAL player's own kart view stays detached (and won't rebind) so its KartCamera
-- doesn't fight a spectate camera; remote karts keep rendering. Toggled by suspendOwn/resumeOwn.
local ownSuspended = false

-- Read OwnerUserId (nil until replicated) and KartId (falls back to default skin) off a kart model.
local function resolveIdentity(model: Model): (number?, string)
	local owner = model:GetAttribute("OwnerUserId")
	local kartId = model:GetAttribute("KartId")
	return (if typeof(owner) == "number" then owner else nil),
		(if typeof(kartId) == "string" then kartId else FALLBACK_KART_ID)
end

local bindView -- forward decl so the retry closure can call it
local unfreezeViews: () -> () -- forward decl; defined with KartController.unfreeze below

-- Racing wins over spectating, the order MatchStreaming and LayerVisibilityController both resolve in.
local function perceivedLayer(): string
	local lp = Players.LocalPlayer
	if not lp then return "" end
	local own = MatchLayer.kartLayer(lp)
	return if own ~= "" then own else MatchLayer.viewLayer(lp)
end

-- Same predicate LayerVisibilityController hides on, so a kart we cannot see never carries a view either.
local function perceives(layer: string): boolean
	return MatchLayer.perceives(layer, perceivedLayer())
end

function bindView(model: Model, ownerUserId: number, kartId: string)
	if byModel[model] or not model.Parent then return end
	-- Spectating: don't re-grab the camera by rebinding our own kart while it's suspended.
	if ownSuspended and Players.LocalPlayer and ownerUserId == Players.LocalPlayer.UserId then return end
	-- A kart on someone else's layer costs a full view (ground raycasts, tilt, wheels, the LOD thread)
	-- to draw something LayerVisibilityController has already made invisible. Our OWN kart is exempt:
	-- a viewless own kart is never written to at all, which is the worst failure available.
	local lp = Players.LocalPlayer
	if (not lp or ownerUserId ~= lp.UserId) and not perceives(MatchLayer.kartLayer(model)) then
		return
	end

	-- One kart per owner: if this owner already had a different model, drop it.
	local prev = byOwner[ownerUserId]
	if prev and prev.model ~= model then
		byModel[prev.model] = nil
		prev.handle.detach()
	end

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
	-- Before anything binds: a ThinKart replicates as Body/Seat/probes only, and the views, the
	-- nameplate and chassisBounds all expect the full bodywork to be standing in the model.
	KartVisualGraft.ensure(model)
	-- A kart on a layer other than the one we froze for means the cinematic that freeze belonged to is
	-- over. A REMATCH never passes through the lobby, so the Zone stays Match (no transition exit fires)
	-- and the only other release is the Intermission phase packet from a teardown that may not have got
	-- that far. Left frozen, this kart never binds a view -- and a viewless kart is not just
	-- uninterpolated, nothing writes its Body.CFrame at all, so it hangs in the air for the whole race.
	if frozen and MatchLayer.kartLayer(model) ~= frozenLayer then
		unfreezeViews()
	end
	if frozen or byModel[model] or waiting[model] then
		-- Only the skips that STRAND a kart. Already-bound is the ordinary case (a re-parent, a second
		-- ChildAdded) and said nothing worth hearing; frozen or waiting means nothing will ever move it.
		if frozen or waiting[model] then
			warn(string.format("[KartController] %s got NO VIEW -- nothing will move it (frozen=%s frozenLayer=%q waiting=%s)",
				model:GetFullName(), tostring(frozen), frozenLayer, tostring(waiting[model] ~= nil)))
		end
		return
	end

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
	-- Streaming re-parents the SAME Model instance, so a kart that streams out and back inside the
	-- identity wait hits the `waiting[model]` guard in onKartAdded and is silently skipped -- a second,
	-- independent way to end up with a kart nothing ever moves.
	waiting[model] = nil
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
	frozenLayer = MatchLayer.viewLayer(Players.LocalPlayer)
	for model, entry in byModel do
		byModel[model] = nil
		if byOwner[entry.ownerUserId] == entry then
			byOwner[entry.ownerUserId] = nil
		end
		entry.handle.detach()
	end
end

-- Re-enable view binding, and RE-BIND what is already here. ChildAdded is the only other binder, so a
-- kart that merely survived the freeze never gets a view again -- and the freeze outlives the teardown
-- that pivots us back to the lobby, so the karts and training dummies streaming in around us on
-- arrival are exactly what onKartAdded drops. A viewless kart is not merely uninterpolated: the server
-- stopped writing Body.CFrame (Kart_ServerWriteBody), so nothing moves it at all.
function unfreezeViews()
	if not frozen then return end
	frozen = false
	frozenLayer = ""
	for _, model in MatchScene.eachKart() do
		if model.Parent and not byModel[model] then
			onKartAdded(model)
		end
	end
end

function KartController.unfreeze()
	unfreezeViews()
end

-- Detach ONLY the local player's own kart view (releasing its KartCamera) so a spectate camera can
-- take over; every remote kart keeps rendering so the spectated match stays live. Idempotent.
function KartController.suspendOwn()
	ownSuspended = true
	local lp = Players.LocalPlayer
	local entry = lp and byOwner[lp.UserId]
	if entry then
		byModel[entry.model] = nil
		byOwner[entry.ownerUserId] = nil
		entry.handle.detach()
	end
end

-- Re-bind the local player's own kart (KartCamera retakes the camera). Call when spectate stops.
function KartController.resumeOwn()
	ownSuspended = false
	local lp = Players.LocalPlayer
	if not lp then return end
	local model = MatchScene.findByOwner(lp.UserId)
	if model and model.Parent and not byModel[model] then
		local o, k = resolveIdentity(model)
		if o ~= nil then bindView(model, o, k) end
	end
end

-- Bring the bound set in line with the layer we now perceive, in BOTH directions: drop the views for
-- karts we no longer see, bind the ones we now do. Idempotent, so it is safe on every layer change.
local function reconcileLayer()
	if frozen then return end -- the freeze owns the bound set; unfreezeViews rebinds through onKartAdded
	for model, entry in byModel do
		if not entry.isOwn and not perceives(MatchLayer.kartLayer(model)) then
			byModel[model] = nil
			if byOwner[entry.ownerUserId] == entry then
				byOwner[entry.ownerUserId] = nil
			end
			entry.handle.detach()
		end
	end
	-- A kart can also become perceivable without being re-parented (we started spectating its match),
	-- and ChildAdded already fired for it, so nothing else would ever bind it.
	for _, model in MatchScene.eachKart() do
		if model.Parent and not byModel[model] then
			onKartAdded(model)
		end
	end
end

-- EVERY RACE STARTS FROM A KNOWN STATE. Both latches that stop a kart getting a view -- the podium
-- freeze and the spectate suspend -- are released by the thing that raised them, and each of those
-- releases can be missed (a teardown that threw before its phase packet; a spectated match destroyed
-- under the viewer). Miss one and the NEXT race is unrecoverable: a viewless kart is never written to,
-- so it hangs in the air with the player sitting in it for the whole match. Nothing here asks how the
-- last race ended -- taking a match layer is the assertion, and both calls are idempotent.
local function assertClean()
	unfreezeViews()
	if ownSuspended then
		KartController.resumeOwn()
	end
end

local function watchOwnLayer()
	local lp = Players.LocalPlayer
	if not lp then
		return
	end
	-- Off the caller's thread: the rebind inside resumeOwn can yield on kart parts, and the first call
	-- below runs on Init's.
	-- SPECTATING COUNTS AS TAKING A LAYER. A spectator is handed ViewMatchId and never touches MatchId,
	-- so watching our own layer alone left the one case the console keeps reporting uncovered: a podium
	-- freeze outlives its release, we go and watch a match, and every kart on it replicates with no view
	-- (`[KartController/audit] ... replicated but has NO VIEW ... frozen=true`). Nothing then writes
	-- their Body.CFrame, so the whole grid hangs in the air.
	local function onLayer()
		-- ANY layer, not just a MATCH one. Training carries a layer of its own and isMatch() answers false
		-- for it, so taking it asserted nothing -- and training is reached straight from spectating, which
		-- is where the freeze is raised. That is the whole "kart hangs in the air in the training area"
		-- report: no signal on that path ever released the latch.
		if MatchLayer.kartLayer(lp) ~= "" or MatchLayer.viewLayer(lp) ~= "" then
			task.spawn(assertClean)
		end
		-- ...and the other direction, which nothing covered: LEAVING a layer (spectate stop, match
		-- teardown) leaves us holding a view per kart on it. Dropping them was the server's job by
		-- implication -- unpinning the karts (MatchStreaming) unstreams the models, which is what fires
		-- onKartRemoved -- but that is replication timing we do not control, and until it lands every
		-- one of those karts is still raycasting the ground and driving its chassis every frame.
		task.spawn(reconcileLayer)
	end
	for _, attr in { MatchLayer.KART_ATTR, MatchLayer.VIEW_ATTR } do
		lp:GetAttributeChangedSignal(attr):Connect(onLayer)
	end
	onLayer() -- a layer already set before this controller started (a rejoin into a live match)
end

function KartController:Init()
	watchOwnLayer()
	InputGather.startListening()
	if UiConfig.Debug then
		DebugHUD.create() -- single debug overlay, off by default (UiConfig.Debug)
	end
	-- Deliberately NOT behind UiConfig.Debug: the point of the clock readout is diagnosing a live
	-- server, where flipping one workspace boolean has to be the whole procedure. Inert until then.
	ClockDebug.start()
	-- Same one-boolean procedure, for the other half of the picture: what the server SENT us, next to
	-- what we are drawing. The only readout that can see karts we were never meant to have.
	StreamDebug.start(function(model)
		return byModel[model] ~= nil
	end)
	ContactDebug.start()
	AbilityFX.start() -- spectator ability VFX; independent of any authored ability HUD frame
	HitVignette.start() -- screen-edge tint while a hostile effect rides your own kart
	AbilityHUD.attach() -- authored cards + dev panel where that frame ships (no-op under the InGameHUD)
	StatsMenu.attach()
	AdminPanel.attach()
	AdminSizeFX.start()
	AdminFlyFX.start()
	AbilitySlotState.start()
	AnnounceBanner.attach()
	MobileHud.attach()

	-- Start-line gate: RoundService toggles KartDriveEnable to hold/release the driver around GO.
	task.spawn(function()
		local events = ReplicatedStorage:WaitForChild("Events")
		local driveEnable = events:WaitForChild("KartDriveEnable") :: RemoteEvent
		driveEnable.OnClientEvent:Connect(function(enabled)
			InputGather.driveEnabled = enabled ~= false
		end)

		-- (KartPoseBroadcast is now Blink; RemoteKartView's dispatcher owns the single listener, and
		-- Blink drops packets with no handler on its own — no vanilla no-op sink needed.)
	end)
end

-- Why can't I see the other karts? Every way that question is answered is a different file, so name
-- which one it is rather than leave the player looking at an empty track: a scene that never
-- replicated, a kart that replicated but never got a view, or a view sitting on a stream that carries
-- nothing (we are not on the layer the server broadcasts that kart to). Runs itself on every entry to
-- training / spectate / a match, and is callable from the console.
--
-- A settled training dummy is EXCLUDED from the silent-stream check: it stops streaming on purpose
-- once it stops moving, so silence there is the design, not a fault.
function KartController.audit(reason: string?): number
	local lp = Players.LocalPlayer
	if not lp then return 0 end
	local layer = MatchLayer.viewLayer(lp)
	local head = string.format("[KartController/audit] %s layer=%q", reason or "manual", layer)
	local problems = 0

	local folder = MatchScene.kartsFolder(layer)
	if not folder then
		warn(head .. ": this layer's scene has not replicated, so no kart on it can be drawn"
			.. " (server: MatchScene.scene / MatchStreaming pin)")
		return 1
	end

	local seen = 0
	for _, model in folder:GetChildren() do
		if not model:IsA("Model") then continue end
		seen += 1
		local owner = model:GetAttribute("OwnerUserId")
		local who = string.format("%s owner=%s", model.Name, tostring(owner))
		local entry = byModel[model]
		if not entry then
			problems += 1
			warn(string.format("%s: %s replicated but has NO VIEW -- nothing will move it"
				.. " (bind was skipped or dropped; PoseSlot=%s frozen=%s)",
				head, who, tostring(model:GetAttribute("PoseSlot")), tostring(frozen)))
			-- ACT, don't just report. A latch left set here strands the kart for the whole session, and
			-- this audit runs in production while the Transitions leak sweep is Studio-only. Both latches
			-- are idempotent, so this costs nothing when they were not the cause -- and it bounds EVERY
			-- missed release, present and future, to one audit delay instead of forever.
			assertClean()
		elseif not entry.isOwn and model:GetAttribute("IsTrainingDummy") ~= true then
			local at = if typeof(owner) == "number" then RemoteKartNet.lastPoseAt(owner) else nil
			if at == nil or os.clock() - at > AUDIT_POSE_STALE then
				problems += 1
				warn(string.format("%s: %s is bound but its pose stream is silent (%s)"
					.. " -- we are probably not a recipient for its layer (server: PoseRelevance)",
					head, who, if at == nil then "never received a pose" else "stale"))
			end
		end
	end

	if seen == 0 then
		problems += 1
		warn(head .. ": no karts replicated on this layer at all (server: MatchStreaming pin / kart MatchId)")
	end

	-- ...and the opposite question, which nothing asked until karts started arriving from matches we
	-- have nothing to do with. A kart is PersistentPerPlayer, so it reaches only a player MatchStreaming
	-- pinned it to -- anything resident here from a layer we do not perceive was sent to us anyway, and
	-- names the server as the place to look. `bound` is the client's own half: before the bind gate
	-- every one of these also carried a view, raycasting the ground for something drawn invisible.
	local strangers, byStrangerLayer, bound = 0, {}, 0
	for _, model in MatchScene.eachKart() do
		local kartLayer = MatchLayer.kartLayer(model)
		if model:GetAttribute("OwnerUserId") ~= lp.UserId and not perceives(kartLayer) then
			strangers += 1
			byStrangerLayer[kartLayer] = (byStrangerLayer[kartLayer] or 0) + 1
			if byModel[model] then bound += 1 end
		end
	end
	if strangers > 0 then
		problems += 1
		local parts = {}
		for l, n in byStrangerLayer do
			table.insert(parts, string.format("%s=%d", l, n))
		end
		table.sort(parts)
		warn(string.format("%s: %d kart(s) on %d layer(s) we do not perceive are RESIDENT on this client"
			.. " [%s], %d of them still bound -- they are PersistentPerPlayer, so the server replicated"
			.. " them to us unpinned (server: MatchStreaming; set workspace Kart_StreamLog=true and call"
			.. " MatchStreaming.dump())",
			head, strangers, #parts, table.concat(parts, " "), bound))
	end
	if Zones.isKarting(tostring(lp:GetAttribute(Zones.ATTR))) then
		if not byOwner[lp.UserId] then
			problems += 1
			warn(head .. ": we are meant to be driving but our OWN kart has no view")
		-- Lazy: KartCamera pulls in the rider controllers, which is a cycle back to here.
		elseif not Import("KartCamera").isBound() then
			problems += 1
			warn(head .. ": our own kart has a view but the chase camera is UNBOUND -- the lens is"
				.. " stranded wherever it last wrote, and with the rider stowed there is no character"
				.. " for CameraKit to hand it back to")
		end
	end
	if problems == 0 and reason == nil then
		print(string.format("%s: ok, %d kart(s) drawn", head, seen))
	end
	return problems
end

-- Audited zones only. The lobby legitimately has no karts in it, and Match is entered at the VOTE --
-- minutes before a grid exists -- so both would cry wolf. Match is audited by hand: KartController.audit().
local AUDIT_ZONES = {
	[Zones.Zone.Training] = true,
	[Zones.Zone.Spectate] = true,
}
local auditGen = 0

local function scheduleAudit()
	local lp = Players.LocalPlayer
	if not lp then return end
	auditGen += 1
	local myGen = auditGen
	local zone = lp:GetAttribute(Zones.ATTR)
	if not (typeof(zone) == "string" and AUDIT_ZONES[zone]) then return end
	task.delay(AUDIT_DELAY, function()
		-- A later transition supersedes this one; auditing the layer we already left names nothing.
		if myGen ~= auditGen then return end
		KartController.audit(tostring(zone))
	end)
end

function KartController:Start()
	-- Karts live in per-match scenes (Workspace.Matches.<id>.Karts), not a flat folder; observe
	-- them all (present + future matches) through MatchScene.
	MatchScene.observeKarts(onKartAdded, onKartRemoved)

	TeammateMarker.start()
	KartNamePlate.start()

	local lp = Players.LocalPlayer
	if lp then
		lp:GetAttributeChangedSignal(Zones.ATTR):Connect(scheduleAudit)
		lp:GetAttributeChangedSignal(MatchLayer.VIEW_ATTR):Connect(scheduleAudit)
		scheduleAudit()
	end
end

return KartController
