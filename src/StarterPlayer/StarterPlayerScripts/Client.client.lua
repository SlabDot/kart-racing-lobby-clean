local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players           = game:GetService("Players")
local RunService        = game:GetService("RunService")

local Remotes      = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))
local ShopConfig   = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("ShopConfig"))
local SoundManager = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("SoundManager"))
local Logger       = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Logger"))

local bootLog   = Logger.scope("Boot")
local camLog    = Logger.scope("Camera")
local walkLog   = Logger.scope("Walk")
local phaseLog  = Logger.scope("Phase")
bootLog:info("client boot started")

local Boot   = script.Parent:WaitForChild("Boot")
local Camera = script.Parent:WaitForChild("Camera")
local Input  = script.Parent:WaitForChild("Input")
local World  = script.Parent:WaitForChild("World")

local LoadingScreen    = require(Boot:WaitForChild("LoadingScreen"))
LoadingScreen.Mount()  -- hide world before replication

local CameraController = require(Camera:WaitForChild("CameraController"))
local DebugCamera      = require(Camera:WaitForChild("DebugCamera"))
local DragController     = require(Input:WaitForChild("DragController"))
local ItemDragController = require(Input:WaitForChild("ItemDragController"))
local PlayerWalk         = require(Input:WaitForChild("PlayerWalk"))
local OrbPickup        = require(World:WaitForChild("OrbPickup"))
local AltarVote        = require(World:WaitForChild("AltarVote"))
local UI               = require(script.Parent:WaitForChild("UI"))
local ClientEffects    = require(World:WaitForChild("ClientEffects"))

-- ─── Remotes ─────────────────────────────────────────────────────────────────
local SlotAssigned        = Remotes.Get("SlotAssigned")
local StateChanged        = Remotes.Get("StateChanged")
local LeaderboardChanged  = Remotes.Get("LeaderboardChanged")
local CarouselOffer       = Remotes.Get("CarouselOffer")
local CarouselPick        = Remotes.Get("CarouselPick")
local AugmentOffer        = Remotes.Get("AugmentOffer")
local AnvilOffer          = Remotes.Get("AnvilOffer")
local AnvilPick           = Remotes.Get("AnvilPick")
local AugmentPick         = Remotes.Get("AugmentPick")
local MatchEnded          = Remotes.Get("MatchEnded")
local RoundIntroRemote    = Remotes.Get("RoundIntro")
local MoveRejected        = Remotes.Get("MoveRejected")
local SpaceGodOffer       = Remotes.Get("SpaceGodOffer")
local SpaceGodPick        = Remotes.Get("SpaceGodPick")
local SpaceGodTeleportIn  = Remotes.Get("SpaceGodTeleportIn")
local SpaceGodTeleportOut = Remotes.Get("SpaceGodTeleportOut")
local PatronOffer         = Remotes.Get("PatronOffer")
local PatronPick          = Remotes.Get("PatronPick")
local BuyShop             = Remotes.Get("BuyShop")
local Refresh             = Remotes.Get("Refresh")
local BuyXP               = Remotes.Get("BuyXP")
local ToggleShopLock      = Remotes.Get("ToggleShopLock")
local CombatOpponentSet   = Remotes.Get("CombatOpponentSet")
local CombatResultFX      = Remotes.Get("CombatResultFX")

-- ─── Early UI mounts (no shop/planning deps) ─────────────────────────────────
local hud          = UI.MountHUD()
local traits       = UI.MountTraits()
local traitTooltip = UI.MountTraitTooltip()
local rightPanel   = UI.MountRightPanel()    -- merged leaderboard + combat stats
local minimap      = UI.MountMinimap()
local itemBench    = UI.MountItemBench()
local settingsBtn     = UI.MountSettingsButton()
local spectateOverlay = UI.MountSpectateOverlay()

traits:SetHoverHandler(function(traitName, count, anchorY)
	if traitName then traitTooltip:Show(traitName, count, anchorY)
	else traitTooltip:Hide() end
end)

-- ─── Shared client state ──────────────────────────────────────────────────────
local selfSlot      = nil
local boardCFrames  = {}     -- [slot] = CFrame, populated by LeaderboardChanged
local currentAugmentIds = {}
local lastSelfState = {}
local phaseEndsAt   = 0
local currentPhase  = "planning"
local lastSeenStage = nil       -- bumped on every stage rollover for the splash

-- ─── Remaining UI mounts ──────────────────────────────────────────────────────
local statsPanel    = UI.MountStatsPanel()
local favoredGods   = UI.MountFavoredGods()
local boonAwakening = UI.MountBoonAwakening()
local combatResult  = UI.MountCombatResult()
local phaseFlash    = UI.MountPhaseFlash()
local currencyHUD   = UI.MountCurrencyHUD()

local ProfileStore = require(Boot:WaitForChild("ProfileStore"))
ProfileStore.Changed:Connect(function(snap) currencyHUD:Update(snap) end)
do
	local existing = ProfileStore.Get()
	if existing then currencyHUD:Update(existing) end
end

local carousel = UI.MountCarousel({
	onPick = function(i) SoundManager.play("select") CarouselPick:FireServer(i) end,
})
local augmentPicker = UI.MountAugmentPicker({
	onPick = function(id) SoundManager.play("select") AugmentPick:FireServer(id) end,
})
local anvilPicker = UI.MountAnvilPicker({
	onPick = function(anvilId, choiceIndex)
		SoundManager.play("select")
		AnvilPick:FireServer(anvilId, choiceIndex)
	end,
})
local matchEnd   = UI.MountMatchEnd()
local roundIntro = UI.MountRoundIntro()
local moveToast  = UI.MountMoveToast()
local matchLobby = UI.MountMatchLobby()
matchLobby:SetReadyHandler(function()
	Remotes.Get("ToggleReady"):FireServer()
end)
-- Snapshot subscription + lobby ↔ mode hand-off are wired below, after the
-- PLANNING_PANELS / PERSISTENT_PANELS locals are declared.

local spaceGodPicker
spaceGodPicker = UI.MountSpaceGodPicker({
	onPick = function(index)
		SoundManager.play("select")
		local mode = spaceGodPicker._currentMode
		if mode == "patron"      then PatronPick:FireServer(index)
		elseif mode == "gunGoddess"  then Remotes.Get("GunGoddessPick"):FireServer(index)
		elseif mode == "arbiter"     then Remotes.Get("ArbiterPick"):FireServer(index)
		elseif mode == "novaStriker" then Remotes.Get("NovaStrikerPick"):FireServer(index)
		else SpaceGodPick:FireServer(index) end
	end,
})

local shopTooltip    = UI.MountShopTooltip()
DragController.SetUnitHoverCallback(function(championId)
	if championId then shopTooltip:Show(championId) else shopTooltip:Hide() end
end)
local augmentDisplay = UI.MountAugmentDisplay()
local statueTooltip  = UI.MountStatueTooltip()
local shop = UI.MountShop({
	onBuy         = function(i) BuyShop:FireServer(i) end,
	onRefresh     = function() Refresh:FireServer() end,
	onBuyXP       = function() BuyXP:FireServer() end,
	onToggleLock  = function() ToggleShopLock:FireServer() end,
	onSellCarried = function() DragController.SellCarried() end,
	onHoverCard   = function(id)
		if id then shopTooltip:Show(id) else shopTooltip:Hide() end
	end,
})

-- Mobile shell: bottom tab bar that toggles the togglable panels on phones.
-- On desktop/tablet the shell stays hidden and panels behave normally.
-- Transient panels (statsPanel, augmentDisplay, tooltips) aren't registered:
-- they open via in-world interactions (RMB on unit, augment offer) and have
-- their own show/hide entry points — putting them in the shell would just
-- duplicate the trigger.
local mobileShell = UI.MountMobileShell()
mobileShell:RegisterPanel("traits", traits,     { label = "Traits" })
mobileShell:RegisterPanel("score",  rightPanel, { label = "Score"  })
mobileShell:RegisterPanel("items",  itemBench,  { label = "Items"  })

-- ─── MODE SYSTEM ─────────────────────────────────────────────────────────────
--
-- The client is always in exactly one of three modes:
--
--   "normal"     — on the home board. Full planning UI visible. Drag enabled.
--   "spectating" — camera on another player's board. UI hidden. Overlay shown.
--   "altar"      — teleported to the God Altar. UI hidden. Overlay shown.
--
-- ALL mode changes go through setMode(). No scattered flags, no forward refs.
-- Defined here so every UI panel variable above is guaranteed in scope.

local clientMode = "normal"

-- Panels hidden when spectating AND at the altar.
-- traits is mobile-shell-managed (see SHELL_PLANNING_PANELS below) so it's
-- excluded here — direct SetEnabled on a shell-managed panel would fight
-- the shell on mobile and re-show it without an active tab.
local PLANNING_PANELS = { shop, shopTooltip, settingsBtn }

-- Panels that stay visible while spectating but are hidden at the altar.
-- itemBench is mobile-shell-managed; see SHELL_PERSISTENT_PANELS below.
local PERSISTENT_PANELS = { hud }

-- Shell-managed panel IDs that follow the same gating rules as their
-- non-shell counterparts. Mode logic toggles allowance on the shell;
-- on desktop the shell ignores allowance and the panels stay visible
-- because the shell's own SetEnabled path is mobile-only.
local SHELL_PLANNING_PANELS   = { "traits" }
local SHELL_PERSISTENT_PANELS = { "items" }
local SHELL_OTHER_PANELS      = { "score" }  -- rightPanel: always available

-- Transient floating overlays (tooltips + info popups) that the player may
-- have opened mid-planning. They aren't part of the planning chrome but they
-- linger on-screen until explicitly dismissed — so any mode transition needs
-- to close them or they'd hover over the altar / spectate overlay.
local TRANSIENT_OVERLAYS = { statsPanel, traitTooltip, augmentDisplay, shopTooltip, statueTooltip, favoredGods }

local function dismissTransientOverlays()
	for _, panel in ipairs(TRANSIENT_OVERLAYS) do
		if panel and panel.Hide then panel:Hide() end
	end
end

-- One-stop cleanup the client runs on EVERY mode / phase transition so
-- carried units, in-flight item drags, and lingering tooltips don't leak
-- across the seam. Fixes "I had a troop in hand and got teleported to the
-- altar — the unit ghosted forever" class of bugs.
local function cleanupTransients()
	if DragController.CancelDrag then DragController.CancelDrag() end
	if ItemDragController.CancelDrag then ItemDragController.CancelDrag() end
	dismissTransientOverlays()
end

local function hidePlanningUI()
	for _, panel in ipairs(PLANNING_PANELS) do panel:SetEnabled(false) end
	for _, id in ipairs(SHELL_PLANNING_PANELS) do mobileShell:SetPanelAllowed(id, false) end
	cleanupTransients()
	DragController.SetSpectating(true)
end

local function showPlanningUI()
	for _, panel in ipairs(PLANNING_PANELS) do panel:SetEnabled(true) end
	for _, panel in ipairs(PERSISTENT_PANELS) do panel:SetEnabled(true) end
	for _, id in ipairs(SHELL_PLANNING_PANELS)   do mobileShell:SetPanelAllowed(id, true) end
	for _, id in ipairs(SHELL_PERSISTENT_PANELS) do mobileShell:SetPanelAllowed(id, true) end
	DragController.SetSpectating(false)
end

local function setMode(mode, opts)
	-- ── Exit current mode ──────────────────────────────────────────────────
	if clientMode == "spectating" or clientMode == "altar" then
		spectateOverlay:Hide()
		showPlanningUI()
	end

	clientMode = mode

	-- ── Enter new mode ─────────────────────────────────────────────────────
	if mode == "normal" then
		CameraController.ReturnHome()

	elseif mode == "spectating" then
		local cf   = opts and opts.boardCFrame
		local name = (opts and opts.name) or "Player"
		spectateOverlay:Show("spectating", name)
		hidePlanningUI()
		-- hud and itemBench stay visible so the player keeps their context
		if cf then CameraController.SpectateBoard(cf) end

	elseif mode == "altar" then
		spectateOverlay:Show("altar")
		hidePlanningUI()
		for _, panel in ipairs(PERSISTENT_PANELS) do panel:SetEnabled(false) end
		for _, id in ipairs(SHELL_PERSISTENT_PANELS) do mobileShell:SetPanelAllowed(id, false) end
	end
end

-- ─── Lobby snapshot subscription + hand-off ─────────────────────────────────
-- While the pre-match lobby modal is up, suppress the spectate overlay (the
-- altar "Return to your board" prompt) and any planning chrome that might
-- have flashed in before the snapshot arrived. On hide we deliberately do
-- nothing — the lifecycle's transition to RUNNING fires the patron ceremony
-- / round intro which drive their own UI states.
matchLobby:SetShownChangedHandler(function(shown)
	if not shown then return end
	spectateOverlay:Hide()
	for _, panel in ipairs(PLANNING_PANELS) do panel:SetEnabled(false) end
	for _, panel in ipairs(PERSISTENT_PANELS) do panel:SetEnabled(false) end
	cleanupTransients()
end)
Remotes.Get("MatchLobbyState").OnClientEvent:Connect(function(snapshot)
	matchLobby:Update(snapshot)
end)

-- Click a leaderboard/minimap row: fly to that player or return home.
local function scoutSlot(slot)
	if slot == selfSlot then
		setMode("normal")
		return
	end
	local cf = boardCFrames[slot]
	if not cf then return end
	local name = "Player"
	local snap = rightPanel.state and rightPanel.state.snapshot
	if snap and snap[slot] then name = snap[slot].name or name end
	setMode("spectating", { slot = slot, boardCFrame = cf, name = name })
end

-- Wire the return button and settings button to the mode system.
spectateOverlay:SetReturnCallback(function() setMode("normal") end)
settingsBtn:SetReturnCallback(function() setMode("normal") end)

-- Wire leaderboard + minimap click handlers.
rightPanel:SetRowClickHandler(scoutSlot)
minimap:SetPortraitClickHandler(scoutSlot)

-- ─── Drag / click listeners ───────────────────────────────────────────────────
DragController.SetDragChangedListener(function(info, _model)
	shop:SetDragState(info)
end)

PlayerWalk.SetUnitClickListener(function(model)
	statsPanel:ShowForModel(model)
end)

DragController.SetEmptyClickListener(function()
	statsPanel:Hide()
	augmentDisplay:Hide()
end)

DragController.SetStatueClickListener(function(slotIndex)
	print(("[Client] augment statue click — slot=%s self=%s active=%d"):format(
		tostring(slotIndex), tostring(selfSlot), #currentAugmentIds))
	if slotIndex ~= selfSlot then return end
	augmentDisplay:Toggle(currentAugmentIds)
end)

-- Hover affordance — TFT-style: a small panel pops up next to the cursor
-- summarizing the augment list / patron god. The visual highlight is still
-- applied in DragController. We gate the augment tooltip to the local
-- player's own statue so you don't peek opponents' augments by accident.
DragController.SetStatueHoverCallback(function(info)
	if not info then
		statueTooltip:Hide()
		return
	end
	if info.kind == "augment" then
		if info.slotIndex ~= selfSlot then
			statueTooltip:Hide()
			return
		end
		print(("[Client] statue hover augment slot=%s active=%d")
			:format(tostring(info.slotIndex), #currentAugmentIds))
		statueTooltip:ShowAugments(currentAugmentIds)
	elseif info.kind == "patron" then
		print(("[Client] statue hover patron god=%s slot=%s podium=%s")
			:format(tostring(info.godId), tostring(info.slotName), tostring(info.podiumIndex)))
		statueTooltip:ShowPatron(info.godId)
	else
		statueTooltip:Hide()
	end
end)

DragController.SetPatronClickListener(function(godId, slotName, podiumIndex)
	if slotName == "self" and podiumIndex == selfSlot then
		favoredGods:Toggle(lastSelfState)
	elseif godId then
		favoredGods:ShowPreview(godId)
	end
end)

-- ─── Remote event handlers ───────────────────────────────────────────────────

SlotAssigned.OnClientEvent:Connect(function(payload)
	bootLog:event("slot_assigned_received", { slot = payload and payload.index })
	if not payload or not payload.boardCFrame then
		bootLog:error("SlotAssigned arrived with bad payload — boardCFrame missing")
		return
	end
	LoadingScreen.SlotReady()
	selfSlot = payload.index
	local p = payload.boardCFrame.Position
	camLog:info("LockToBoard slot=%d at (%.1f, %.1f, %.1f)", payload.index, p.X, p.Y, p.Z)
	camLog:guard("LockToBoard",      CameraController.LockToBoard, payload.boardCFrame)
	camLog:guard("DebugCamera.Init", DebugCamera.Init,             payload.boardCFrame)
	camLog:guard("DragController.Init", DragController.Init,       payload.boardCFrame)
	walkLog:guard("PlayerWalk.Init", PlayerWalk.Init,              payload.index)
	bootLog:guard("OrbPickup.Init",  OrbPickup.Init,                payload.index)
	bootLog:guard("AltarVote.Init",  AltarVote.Init,                payload.index)
	if DebugCamera.IsEnabled then
		PlayerWalk.SetSuppressor(DebugCamera.IsEnabled)
	end
	hud:Update({ slot = payload.index, playerName = Players.LocalPlayer.DisplayName })
	rightPanel:Update({ selfSlot = payload.index })
	minimap:Update({ selfSlot = payload.index })
	bootLog:info("client fully wired — slot=%d ready to play", payload.index)
end)

LeaderboardChanged.OnClientEvent:Connect(function(snapshot)
	for slot, entry in pairs(snapshot or {}) do
		if entry.boardCFrame then boardCFrames[slot] = entry.boardCFrame end
	end
	rightPanel:Update({ snapshot = snapshot, selfSlot = selfSlot })
	minimap:Update({ snapshot = snapshot, selfSlot = selfSlot })
end)

CarouselOffer.OnClientEvent:Connect(function(payload)
	if not payload then return end
	if payload.phase == "open"   then carousel:Show(payload)
	elseif payload.phase == "update" then carousel:Update(payload)
	elseif payload.phase == "close"  then carousel:Close() end
end)

AugmentOffer.OnClientEvent:Connect(function(payload)
	if not payload then return end
	if payload.phase == "open"  then augmentPicker:Show(payload)
	elseif payload.phase == "close" then augmentPicker:MarkPicked(payload.pickedId) end
end)

AnvilOffer.OnClientEvent:Connect(function(payload)
	if not payload then return end
	if payload.phase == "open"  then anvilPicker:Show(payload)
	elseif payload.phase == "close" then anvilPicker:MarkPicked(payload.pickedId) end
end)

MatchEnded.OnClientEvent:Connect(function(payload)
	matchEnd:Show(payload, selfSlot)
end)

RoundIntroRemote.OnClientEvent:Connect(function(payload)
	roundIntro:Show(payload)
end)

MoveRejected.OnClientEvent:Connect(function(payload)
	moveToast:Show(payload)
	DragController.HandleMoveReject(payload)
end)

SpaceGodOffer.OnClientEvent:Connect(function(payload)
	if not payload then return end
	if payload.phase == "open" then
		spaceGodPicker._currentMode = "offer"
		spaceGodPicker:Show(payload)
		AltarVote.SetActive(true, "offer")
	elseif payload.phase == "close" then
		spaceGodPicker:MarkPicked(payload.pickedIndex)
		AltarVote.SetActive(false)
	end
end)

PatronOffer.OnClientEvent:Connect(function(payload)
	if not payload then return end
	if payload.phase == "open" then
		spaceGodPicker._currentMode = "patron"
		spaceGodPicker:Show(payload)
		AltarVote.SetActive(true, "patron")
	elseif payload.phase == "close" then
		spaceGodPicker:MarkPicked(payload.pickedIndex)
		AltarVote.SetActive(false)
	end
end)

-- Trait pickers (Gun Goddess / Arbiter / N.O.V.A. Striker) reuse the
-- SpaceGodPicker UI. The picker only renders two cards and expects the
-- SpaceGod card shape; we adapt the trait-choice payload accordingly and
-- truncate to the first 2 choices. A dedicated 3-card TraitPicker is a
-- follow-up; for now this gets the flows working end-to-end.
local TRAIT_PICKER_ACCENT = {
	gunGoddess  = { r = 240, g = 200, b = 80 },
	arbiter     = { r = 255, g = 200, b = 100 },
	novaStriker = { r = 90,  g = 220, b = 255 },
}

local function adaptTraitPayload(payload, mode)
	local cards = {}
	local choices = payload.choices or {}
	local color = TRAIT_PICKER_ACCENT[mode] or { r = 200, g = 200, b = 200 }
	for i = 1, math.min(2, #choices) do
		local ch = choices[i]
		cards[i] = {
			godId    = ch.id,
			godName  = ch.name,
			title    = ch.desc,
			color    = color,
			icon     = "",
			kind     = mode,
			label    = ch.name,
		}
	end
	return {
		phase   = payload.phase,
		mode    = mode,
		cards   = cards,
		endsAt  = payload.endsAt,
	}
end

local function wireTraitPicker(remoteName, mode)
	Remotes.Get(remoteName).OnClientEvent:Connect(function(payload)
		if not payload then return end
		if payload.phase == "open" then
			spaceGodPicker._currentMode = mode
			spaceGodPicker:Show(adaptTraitPayload(payload, mode))
		elseif payload.phase == "close" then
			spaceGodPicker:MarkPicked(payload.pickedIndex)
		end
	end)
end
wireTraitPicker("GunGoddessOffer",  "gunGoddess")
wireTraitPicker("ArbiterOffer",     "arbiter")
wireTraitPicker("NovaStrikerOffer", "novaStriker")

SpaceGodTeleportIn.OnClientEvent:Connect(function(payload)
	if not payload or not payload.position then return end
	setMode("altar")
	minimap:Update({ altarActive = true })
	PlayerWalk.TeleportTo(payload.position)
	CameraController.LookAtPoint(Vector3.new(0, payload.position.Y, 0), {
		height = 60, distance = 110, lookY = 8,
	})
end)

SpaceGodTeleportOut.OnClientEvent:Connect(function()
	PlayerWalk.RestoreHome()
	CameraController.RestoreBoard()
	setMode("normal")
	minimap:Update({ altarActive = false })
end)

Remotes.Get("BoonAwakened").OnClientEvent:Connect(function(payload)
	if payload then boonAwakening:Show(payload) end
end)

Remotes.Get("CombatStatsReport").OnClientEvent:Connect(function(payload)
	if payload then rightPanel:ShowStats(payload) end
end)

StateChanged.OnClientEvent:Connect(function(state)
	LoadingScreen.StateReady()
	lastSelfState = state
	statsPanel:SetBoard(state.board)
	local xpNeed = ShopConfig.XpToNext[state.level] or 0
	phaseEndsAt  = state.phaseEndsAt or 0

	-- ── TFT-style phase flashes ────────────────────────────────────────────
	-- Triggered on PHASE/STAGE transitions only, before currentPhase /
	-- lastSeenStage are overwritten below.
	local prevPhase = currentPhase
	local prevStage = lastSeenStage
	local newPhase  = state.phase or currentPhase
	local newStage  = state.stage

	if newPhase ~= prevPhase then
		phaseLog:event("phase_change", { from = prevPhase, to = newPhase, stage = newStage, round = state.round })
	end
	if newStage and newStage ~= prevStage then
		phaseLog:info("stage rollover → %s", tostring(newStage))
	end

	-- Stage rollover (X-1 with X > 1): big "STAGE N" splash. Fires once per
	-- stage thanks to the prevStage compare.
	if newStage and newStage > 1 and newStage ~= prevStage and state.round == 1 then
		phaseFlash:Show({
			title = "STAGE " .. tostring(newStage),
			color = Color3.fromRGB(180, 200, 255),
			holdSeconds = 1.7,
		})
	end
	-- Match begin: Round 1-1 entering planning for the first time.
	if newStage == 1 and state.round == 1 and prevPhase ~= "planning" and newPhase == "planning" then
		phaseFlash:Show({
			title = "MATCH BEGIN",
			subtitle = "Stage 1 · Round 1",
			color = Color3.fromRGB(255, 220, 110),
			holdSeconds = 2.0,
		})
	end
	-- Combat start flash.
	if prevPhase ~= "combat" and newPhase == "combat" then
		phaseFlash:Show({
			title = "COMBAT",
			color = Color3.fromRGB(255, 110, 110),
			holdSeconds = 1.3,
		})
	end
	-- Universal transition cleanup. Runs on any phase change so a dragged
	-- unit / item / open tooltip doesn't bleed across the seam (e.g. you
	-- were carrying a unit when combat started, or you got teleported to
	-- the altar mid-drag for the patron pick).
	if prevPhase ~= newPhase then
		cleanupTransients()
	end
	currentPhase  = newPhase
	lastSeenStage = newStage

	if state.phase == "planning" then
		hud:Update({ opponent = nil })
	end
	-- The stats panel intentionally is NOT hidden when planning starts —
	-- the previous combat's stats stay readable so the player can study
	-- DMG / tanking / healing while they re-arrange their board for the
	-- next round. Stats refresh on the next CombatStatsReport.

	local boardCount = 0
	if state.board then
		for _, slot in pairs(state.board) do
			if slot then boardCount = boardCount + 1 end
		end
	end
	DragController.SetTeamState(state.level or 1, boardCount)

	hud:Update({
		health     = state.health,
		stage      = state.stage,
		round      = state.round,
		phase      = state.phase,
		timer      = math.max(0, math.ceil(phaseEndsAt - workspace:GetServerTimeNow())),
		boardCount = boardCount,
		level      = state.level,
	})
	shop:Update({
		shop       = state.shop,
		gold       = state.gold,
		level      = state.level,
		xp         = state.xp,
		xpNeed     = xpNeed,
		shopLocked = state.shopLocked,
		board      = state.board,
		bench      = state.bench,
	})
	traits:Update({ board = state.board })
	itemBench:Update({ itemBench = state.itemBench, phase = state.phase })
	if state.augments then
		currentAugmentIds = state.augments
		augmentDisplay:UpdateIfVisible(currentAugmentIds)
	end
end)

CombatOpponentSet.OnClientEvent:Connect(function(payload)
	if not payload then return end
	hud:Update({ opponent = payload.name, opponentKind = payload.kind })
end)

CombatResultFX.OnClientEvent:Connect(function(payload)
	if not payload then return end

	-- HUD-side banner: VICTORY / DEFEAT + HP delta. Always fires, even if
	-- world positions are missing (e.g. for spectators with no podium).
	combatResult:Show({ won = payload.won, damage = payload.damage })

	local bannerPos = payload.bannerPos
	local avatarPos = payload.avatarPos
	local boardPos  = payload.boardPos
	if typeof(bannerPos) ~= "Vector3" or typeof(avatarPos) ~= "Vector3" then return end

	if payload.won then
		local src = typeof(boardPos) == "Vector3" and boardPos or avatarPos
		ClientEffects.SpawnProjectile(src, bannerPos, Color3.fromRGB(255, 80, 50), 2.5, 0.5)
		task.delay(0.45, function() ClientEffects.PlayWinBurst(avatarPos) end)
	else
		ClientEffects.SpawnProjectile(bannerPos, avatarPos, Color3.fromRGB(255, 60, 60), 2.5, 0.55)
	end
end)

-- ─── Local timer tick ─────────────────────────────────────────────────────────
RunService.RenderStepped:Connect(function()
	if phaseEndsAt <= 0 then return end
	hud:Update({
		timer = math.max(0, math.ceil(phaseEndsAt - workspace:GetServerTimeNow())),
		phase = currentPhase,
	})
end)
