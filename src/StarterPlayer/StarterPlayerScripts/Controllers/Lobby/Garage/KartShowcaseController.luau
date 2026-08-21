--@title: KartShowcaseController
--[[@description:
	In-world kart showroom. Pressing Karts flies the camera into Workspace.Garage.Podium — a ring of
	podiums (Podium1..N) with the single top-rarity "legendary" kart on the centre piece
	(Podium Legendary). One kart sits per podium in rarity order; the camera orbits from the ring
	centre and looks OUTWARD at the focused podium, and the ‹ › arrows spin it podium-to-podium. Any
	neon on a podium is tinted to its kart's rarity — Mythic cycles a rainbow. Only the focused kart
	is shown (neighbours ghosted) so the hero podium reads cleanly, and the kart can be drag-rotated
	with the cursor / finger. The 3D scene shows through the empty centre of the authored 2D design
	StarterGui.KartsGarage. Everything is client-side (each player sees their own).

	This file is the lifecycle shell only: open / close / release, the roster build, and the input +
	data wiring. State lives in GarageState; the scene in GarageShowroom + GarageFocus, the HUD in
	GarageHud + GarageRefresh, and navigation / actions in GarageNav + GarageActions.

	Reads the replicated profile via DataController; talks to KartShopService and KartService
	(KartEquipRequest). Opened by LobbyUIController's Karts button; closed by its own ✕. This
	controller fully owns KartsGarage's visibility (it is intentionally NOT in UI.Huds chrome).
]]

local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local NoticeConfig = require(Config.NoticeConfig)
local Network = require(Shared.Network)
local KartConfigs = require(Shared.Kart.Config.KartConfigs)
local DriverSeat = require(Shared.Kart.Util.DriverSeat)
local KartSkinConfig = require(Config.KartSkinConfig)
local KartShopConfig = require(Config.KartShopConfig)
local RarityConfig = require(Config.RarityConfig)
local AbilityShopConfig = require(Config.AbilityShopConfig)
local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
local MenuManager = require(Controllers:WaitForChild("Shared"):WaitForChild("MenuManager"))
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))
local TransitionCover = require(Controllers:WaitForChild("System"):WaitForChild("TransitionCoverController"))
local GarageAudio = require(script.Parent:WaitForChild("GarageAudio"))
local AbilityConfigs = require(Shared.Abilities)
local RocketLauncher = require(Shared.Abilities.Util.RocketLauncher)
local Cfg = require(script.Parent:WaitForChild("KartShowcaseConfig"))
local Data = require(script.Parent:WaitForChild("GarageData"))
local GarageShowroom = require(script.Parent:WaitForChild("GarageShowroom"))
local GarageCamera = require(script.Parent:WaitForChild("GarageCamera"))
local AbilitySkins = require(script.Parent:WaitForChild("GarageAbilitySkins"))
local S = require(script.Parent:WaitForChild("GarageState"))
local GarageFocus = require(script.Parent:WaitForChild("GarageFocus"))
local GarageHud = require(script.Parent:WaitForChild("GarageHud"))
local GarageRefresh = require(script.Parent:WaitForChild("GarageRefresh"))
local GarageNav = require(script.Parent:WaitForChild("GarageNav"))
local GarageTiles = require(script.Parent:WaitForChild("GarageTiles"))
local Log = require(Shared.Log)
local GarageActions = require(script.Parent:WaitForChild("GarageActions"))
local GarageUnlock = require(script.Parent:WaitForChild("GarageUnlock"))
local PlayerState = require(Controllers:WaitForChild("Shared"):WaitForChild("PlayerState"))

local KartShowcaseController = {}

local open = false
-- Bumped by every Open, Close and release. Open's setup yields several times (streaming, the podium
-- build) and a panel opening over it tears the room down MID-SETUP -- the rest of that setup then
-- claimed the camera back after the teardown had already handed it to the lobby, which is the shop
-- that opens with the garage camera still on screen. Everything after a yield checks its own
-- generation and bails.
local sessionGen = 0
-- Whether THIS showroom was opened from the training area (the M prompt), captured at Open. Training
-- outranks Garage and the Transitions owner is active in both zones, so nothing else can tell a garage
-- that belongs in training from one that was dragged into it. See the zone watcher in Init.
local openedInTraining = false

KartShowcaseController.setCinematic = GarageHud.setCinematic

-- CHARACTER PIN -- MenuManager stands the PlayerModule controls down on the way in, but that only
-- takes the player's INPUT away: the humanoid itself is still walkable, so a shove or anything that
-- writes MoveTo walks a body the player can't see (the camera is 2000 studs
-- away in the showroom) into whatever it happens to touch. Pinning the humanoid is what makes the
-- garage a place you stand still in.
-- Values are captured per HUMANOID rather than assumed: a respawn while the room is up hands us a
-- fresh one, and restoring the previous character's numbers onto it would be a guess.
local pinned: { hum: Humanoid, walk: number, jumpPower: number, jumpHeight: number }? = nil
local respawnConn: RBXScriptConnection? = nil

local function pinHumanoid(char: Model?)
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not hum then
		return
	end
	-- The kart mount already froze this rider and holds their real speed, so there is nothing here to
	-- pin — and pinning anyway is what bricked players: the garage opened from training (M) captured the
	-- mount's zeroes as "the original", and leaving training (L) while it was open wrote them back over
	-- the speed the unmount had just restored. WalkSpeed 0 in the lobby, and reopening the garage only
	-- captured the zero again.
	if DriverSeat.mountHolds(hum) then
		return
	end
	pinned = { hum = hum, walk = hum.WalkSpeed, jumpPower = hum.JumpPower, jumpHeight = hum.JumpHeight }
	hum.WalkSpeed = 0
	-- Both, because which one the humanoid obeys is Workspace.CharacterUseJumpPower; writing the
	-- inactive one is free and means this doesn't break if that setting ever changes.
	hum.JumpPower = 0
	hum.JumpHeight = 0
end

local function setCharacterPinned(on: boolean)
	if respawnConn then
		respawnConn:Disconnect()
		respawnConn = nil
	end
	local lp = Players.LocalPlayer
	if on then
		if not pinned then
			pinHumanoid(lp and lp.Character)
		end
		if lp then
			respawnConn = lp.CharacterAdded:Connect(function(char)
				pinned = nil
				pinHumanoid(char)
			end)
		end
		return
	end
	local held = pinned
	pinned = nil
	-- Only if it is still the character we froze: a respawn we somehow missed already gave the player a
	-- humanoid with its own speed, and writing ours onto it would be the restore doing the damage. Same
	-- for a rider who has since mounted a kart — the mount owns the humanoid now and restores it itself.
	if held and held.hum.Parent and not DriverSeat.mountHolds(held.hum) then
		held.hum.WalkSpeed = held.walk
		held.hum.JumpPower = held.jumpPower
		held.hum.JumpHeight = held.jumpHeight
	end
end

-- Skin art that has to be fetched from the web can't be built on the frame it's first shown, so start
-- it at OPEN — by the time the abilities rail is reached it's ready. Today that's just Wingman, whose
-- gunners are the player's friends' real avatars (seconds of web calls + rig builds).
local function prewarmAbilityArt()
	if Data.equippedAbilitySkinOf("Rocket") ~= "Rocket_Wingman" then
		return
	end
	local lp = Players.LocalPlayer
	RocketLauncher.prewarmWingman(lp and lp.UserId)
end

-- Move the focus onto a named kart, for a deep link that knows which one it wants. Silent when the id
-- is nil or names nothing in the roster: the caller's other half (the strip, the skin) is still worth
-- landing on, on whichever kart the garage opened with.
local function focusKart(kartId: string?)
	if not kartId then
		return
	end
	for i, desc in S.roster do
		if desc.Id == kartId then
			GarageNav.show(i, true)
			return
		end
	end
end

-- The two "land selected" halves, applied AFTER their strip is entered: entering one re-syncs the
-- selection to whatever is equipped, so anything set before this is thrown away.
local function selectModelSkin(skinId: string?)
	local kart = S.currentKart()
	if not (skinId and kart) then
		return
	end
	GarageActions.selectModelSkin(kart.Id, skinId, Data.owns("Karts", kart.Id), Data.owns("ModelSkins", skinId))
end

local function selectAbilitySkin(skinId: string?)
	if not skinId then
		return
	end
	AbilitySkins.selected = skinId
	GarageRefresh.styleTiles()
	GarageRefresh.refresh()
end

-- Put a deep-linked spray on the focused kart. The strip previews rather than equips, so this lands
-- you looking at the paint on a real kart with the BUY/EQUIP panel already swung round to it.
local function previewSpray(skinId: string?)
	local kart = S.currentKart()
	if not (skinId and kart) then
		return
	end
	GarageActions.selectPaint(kart.Id, skinId, Data.owns("Karts", kart.Id), Data.owns("Paints", skinId))
end

-- Deep-link target (S.card.pendingTarget) captured by OpenTo before Open runs, so Open's (async,
-- under-fade) setup can land on the right kart/ability instead of the default kart tab. Consumed
-- once, then cleared.
-- The two browsable lists. Both are mutated IN PLACE: GarageShowroom and GarageTiles were handed these
-- exact tables at Init, and reassigning would leave them reading the old ones.
--
-- Rebuilt on every open rather than fixed at Init, which is what makes something handed over mid-session
-- show up without a rejoin. Init runs before the profile has necessarily replicated, so it can only be
-- the allowlist's answer; by the time the room opens, ownership is the better one.
--
-- Special karts (Tank/Skate) and the admin abilities belong to no catalogue — no price, no shelf, only
-- an allowlist or an admin handing one over — so they appear for whoever has one and stay hidden from
-- everyone else, who would otherwise be looking at a locked item with no way to get it.
local function buildRosters()
	local localUserId = Players.LocalPlayer.UserId
	local ownedKarts = Data.ownedKartSet()
	local function showsInGarage(id: string): boolean
		if KartShopConfig.isSpecialKart(id) then
			return KartShopConfig.isInnateKart(id, localUserId) or ownedKarts[id] == true
		end
		-- Skip karts that only exist as a skin's swap model (Kart8 = Kart5's Titan skin), and the
		-- stat preset (Default) that has no template of its own.
		return id:match("^Kart%d+$") ~= nil and not KartSkinConfig.isSkinModel(id)
	end

	table.clear(S.roster)
	S.statMax.Speed, S.statMax.Accel, S.statMax.Brake = 1, 1, 1 -- re-derived below, not accumulated across rebuilds
	for _, desc in KartConfigs.allDescriptors() do
		if showsInGarage(desc.Id) then
			table.insert(S.roster, desc)
			S.statMax.Speed = math.max(S.statMax.Speed, desc.BaseTopSpeed)
			S.statMax.Accel = math.max(S.statMax.Accel, desc.BaseAccel)
			S.statMax.Brake = math.max(S.statMax.Brake, desc.BrakeAccel)
		end
	end
	-- Cfg.KART_ORDER is the aisle; a kart it doesn't name falls in behind it, by rarity then Id.
	local aisle: { [string]: number } = {}
	for i, id in Cfg.KART_ORDER do
		aisle[id] = i
	end
	table.sort(S.roster, function(a, b)
		local oa, ob = aisle[a.Id], aisle[b.Id]
		if oa and ob then
			return oa < ob
		elseif oa or ob then
			return oa ~= nil
		end
		local ra, rb = RarityConfig.rank(a.Rarity), RarityConfig.rank(b.Rarity)
		if ra ~= rb then
			return ra < rb
		end
		return a.Id < b.Id
	end)

	table.clear(S.abilityRoster)
	for _, id in AbilityConfigs.visibleIds(DataController:Get("OwnedAbilities")) do
		table.insert(S.abilityRoster, id)
	end
	-- Same low-to-high aisle as the karts; the catalogue's own order read as random tiers. Sorted on the
	-- ability's OWN tier, not the equipped skin's: keying it off a skin would reshuffle the rail every
	-- time one was equipped. Cheapest first WITHIN a tier, the same ladder the stock shop wall sorts on,
	-- so an ability sits in the same place in both. Alphabetical put Balloon Boost (600) ahead of Dance
	-- Party (500) and Giant Mode (550) even though the tier is a price band -- the rail read as unordered
	-- inside each colour.
	table.sort(S.abilityRoster, function(a, b)
		local ra, rb = RarityConfig.rank(AbilityShopConfig.rarityOf(a)), RarityConfig.rank(AbilityShopConfig.rarityOf(b))
		if ra ~= rb then
			return ra < rb
		end
		local pa, pb = AbilityShopConfig.priceOf(a), AbilityShopConfig.priceOf(b)
		if pa ~= pb then
			return pa < pb
		end
		local ca, cb = AbilityConfigs.get(a), AbilityConfigs.get(b)
		return (if ca then ca.Name else a) < (if cb then cb.Name else b)
	end)

	-- Re-published even though it is the same table: the showroom latches its podium resolve against the
	-- roster LENGTH, and a list that just grew has to unlatch it. See GarageShowroom.setRoster.
	GarageShowroom.setRoster(S.roster)
end

-- "Is this Open still the one the game wants?" Asked at EVERY claim boundary in the setup below, not
-- once at the top of it: the room is built across a dozen yields, and a close landing in any of those
-- gaps tore it down while this thread carried on RE-taking the camera, the lighting and the showcase
-- context behind it. That is the wedge — MenuManager flagged shut, the garage on screen, and no path
-- left that could close it (close() early-returns on a menu it already has down).
-- The registry is in here for the same reason: `sessionGen` only moves for a Close that reached the
-- controller, and a close can also be one that no-oped on its own guards.
local function staleOpen(gen: number): boolean
	return gen ~= sessionGen or not open or not MenuManager.isOpen("Garage")
end

function KartShowcaseController.Open()
	if open then
		return
	end
	open = true
	sessionGen += 1
	local gen = sessionGen
	-- Before anything reads a roster: awaitResolved sizes the podium ring against it, and the tiles and
	-- the focus index are both built off it further down.
	buildRosters()
	-- Read BEFORE the GarageState fire below: that is what moves the zone, and after it the answer is
	-- whatever the showroom itself caused.
	openedInTraining = PlayerState.isTraining()
	prewarmAbilityArt()
	local target = S.card.pendingTarget
	S.card.pendingTarget = nil
	-- The garage is ~2000 studs from spawn, so the camera jump into it (and any stream-in hitch)
	-- would be jarring if seen. Do all of it UNDER the zone cover -- the same wipe the lobby uses to
	-- reach training or an arena, because to the player this is the same kind of trip. It yields until
	-- solid, so the cut lands unseen and the wipe pulls back off the dolly-in. Runs on its own thread
	-- so button handlers / OpenTo don't block on it.
	Network:FireServer("GarageState", true) -- ZoneService flips us to the Garage zone
	task.spawn(function()
		local reveal = TransitionCover.cover()
		-- Did we get as far as taking anything? `S.card.held` cannot answer it: a Close that landed
		-- mid-setup has already cleared it, and this thread may have re-claimed since.
		local claimed = false
		-- The one way out of the setup below. Hands back whatever this session took and reveals.
		local function standDown()
			if gen ~= sessionGen and open then
				reveal() -- a NEWER open owns the room; it tears down what we took
				return
			end
			if claimed then
				S.card.held = true -- re-took what a Close let go of; releaseGarage has to see it
			else
				-- The zone was claimed before this thread even started (GarageState above) and only
				-- releaseGarage gives it back — so a stand-down that never got as far as the room still
				-- has to, or the server leaves us InGarage with no garage.
				Network:FireServer("GarageState", false)
			end
			KartShowcaseController.releaseGarage() -- no-op if we never claimed: won't re-run a teardown
			reveal()
		end
		-- Everything below runs under black and holds real resources (a camera claim, a
		-- ReplicationFocus pin, cloned podium karts). A throw used to abandon all three AND leave the
		-- screen black, so keep the fade-in and the teardown outside the protected body.
		local ok, err = pcall(function()
			-- Streaming the room in is the server's job (GarageStreaming, off the Garage zone) — both
			-- RequestStreamAroundAsync and ReplicationFocus are server-only, so doing it here was a
			-- no-op swallowed by a pcall. We only wait for the result.
			GarageShowroom.awaitResolved(6)
			if staleOpen(gen) then -- closed (or re-opened) during the fade-out
				standDown()
				return
			end
			if not GarageShowroom.isUsable() then
				open = false
				Network:FireServer("GarageState", false)
				reveal()
				warn(`[KartShowcase] Open aborted: no usable podiums\n{GarageShowroom.diagnose()}`)
				-- Tell the registry we never opened, or it keeps us flagged open: prompts would stay
				-- suppressed and the hotbar button would try to close a garage that isn't there.
				MenuManager.close("Garage")
				return
			end
			-- From here on we hold real resources, so releaseGarage has something to do. Set before the
			-- first of them: everything below can throw, and the recovery path has to be able to let go
			-- of whatever got as far as being acquired.
			S.card.held = true
			claimed = true
			GarageAudio.holdMusic(true)
			setCharacterPinned(true)
			-- Snapshot ownership as it stands NOW: everything the profile already holds (and anything
			-- granted while the garage was shut) must not read as a purchase on the first replication
			-- after opening.
			GarageUnlock.prime()
			-- Open focused on the deep-link kart if given, else the first unlocked kart.
			S.index = S.firstOwnedIndex()
			if target and target.tab ~= "abilities" and target.id then
				for i, desc in S.roster do
					if desc.Id == target.id then
						S.index = i
						break
					end
				end
			end
			GarageShowroom.build() -- place every kart on its podium + colour any LEDs by rarity
			GarageShowroom.applyFocusVisibility() -- reveal only the focused kart
			-- build() yields, and a panel opening over us tears the room down while it does. Anything
			-- past this line CLAIMS things (the showcase context, the camera), so re-claiming them for a
			-- session that is already over is what stranded the lobby under the garage camera.
			if staleOpen(gen) then
				standDown()
				return
			end
			UI.setContext("showcase", true, "Garage")
			-- Kick off the rise reveal: drop every Upper Part and cascade them (+ their karts) up the ring.
			GarageShowroom.triggerRiseAll(Cfg.RISE_TIME, Cfg.RISE_STAGGER)
			S.card.stage = "browse" -- every open starts in the browse (kart-pick) stage
			-- The pads' camCF was computed in makePad, BEFORE build() placed any karts, so it carries no
			-- size fit. Re-frame the focused pad now or the dolly-in lands at the unscaled distance and
			-- only self-corrects on the first kart switch.
			do
				local pad = GarageFocus.pad()
				if pad then
					pad.camCF = GarageFocus.padCamCF(pad, false)
				end
			end
			GarageFocus.enterRoom() -- snapTo the entry pose (under black) then dolly to the hero shot as we fade in
			S.screen.Enabled = true
			GarageHud.animateIn()
			S.abilityIndex = 1
			if target and (target.tab == "abilities" or target.tab == "abilitySkins") then
				-- Deep-link to an ability → jump straight into the customise stage on the ABILITIES rail.
				S.card.stage = "customise"
				GarageNav.applyStageUI()
				local pad = GarageFocus.pad()
				if pad then
					pad.camCF = GarageFocus.padCamCF(pad, true)
					GarageFocus.moveCamera()
				end
				GarageNav.setMode("abilities")
				if target.id then
					for i, id in S.abilityRoster do
						if id == target.id then
							GarageNav.showAbility(i)
							break
						end
					end
				end
				if target.tab == "abilitySkins" then
					GarageNav.enterSub("abilitySkins")
					selectAbilitySkin(target.skin)
				end
			else
				GarageNav.applyStageUI() -- browse chrome: CUSTOMISE button, rail + tabs hidden
				GarageNav.setMode("karts")
				S.index = S.defaultIndex()
				-- A sprays link's id names a PAINT, not a kart, so it carries the kart separately; every
				-- other link's id IS the kart.
				local wantKart = if target then (if target.tab == "sprays" then target.kart else target.id) else nil
				if wantKart then
					-- Deep-link to a specific kart (world shop pads) wins over the equipped default.
					for i, desc in S.roster do
						if desc.Id == wantKart then
							S.index = i
							break
						end
					end
				end
				GarageNav.show(S.index)
				if target and target.tab == "sprays" then
					GarageNav.enterSub("paint")
					previewSpray(target.id)
				elseif target and target.tab == "skins" then
					GarageNav.enterSub("skins")
					selectModelSkin(target.skin)
				end
			end
			-- The LAST word, and the one the wedge needed: every claim above (the showcase context, the
			-- room camera, the screen) happened after the check further up, across yields of its own. If
			-- the answer changed while we were dressing the room, hand it all back instead of revealing a
			-- garage the registry has down as shut.
			if staleOpen(gen) then
				standDown()
				return
			end
			reveal() -- wipe back off the dolly-in + HUD rise
		end)
		if not ok then
			warn(`[KartShowcase] Open failed mid-setup: {err}`)
			KartShowcaseController.releaseGarage()
			reveal()
		end
	end)
end

-- Deep-link open (used by the world shop pads and the shop's crate previews): open the garage and land
-- on a specific tab + focused item.
--   "karts" (default) -- targetId is a kart id
--   "abilities"       -- targetId is an ability id
--   "abilitySkins"    -- targetId is the ability id whose skins strip to open
--   "sprays"          -- targetId is a PAINT id, previewed on whichever kart is focused
--   "skins"           -- targetId is a kart id; extra.skin is the model skin to preview on it
-- `extra.kart` pins a sprays link to a PARTICULAR kart (the shop knows which one the offer is for);
-- `extra.skin` is the skin to land selected, applied after the strip is built because entering one
-- re-syncs the selection to whatever is equipped.
function KartShowcaseController.OpenTo(tab: string?, targetId: string?, extra: { kart: string?, skin: string? }?)
	if open then
		-- Already open: navigate in place, no re-fade.
		if tab == "skins" then
			GarageNav.setStage("customise")
			focusKart(targetId)
			GarageNav.enterSub("skins")
			selectModelSkin(extra and extra.skin)
		elseif tab == "abilities" or tab == "abilitySkins" then
			GarageNav.setStage("customise") -- abilities live on the customise-stage rail
			GarageNav.setMode("abilities")
			if targetId then
				for i, id in S.abilityRoster do
					if id == targetId then
						GarageNav.showAbility(i)
						break
					end
				end
			end
			if tab == "abilitySkins" then
				GarageNav.enterSub("abilitySkins")
				selectAbilitySkin(extra and extra.skin)
			end
		elseif tab == "sprays" then
			GarageNav.setStage("customise")
			focusKart(extra and extra.kart)
			GarageNav.enterSub("paint")
			previewSpray(targetId)
		else
			GarageNav.setStage("browse")
			if targetId then
				for i, desc in S.roster do
					if desc.Id == targetId then
						GarageNav.show(i, true)
						break
					end
				end
			end
		end
		return
	end
	S.card.pendingTarget = { tab = tab, id = targetId, kart = extra and extra.kart, skin = extra and extra.skin }
	MenuManager.open("Garage") -- closes the other panels first; its setOpen calls Open()
end

-- Open the garage on ONE item and nothing else: the shop's cards press through here. What the item IS
-- decides only which door it goes through -- the chrome is stripped the same way for all three
-- (GarageHud.applyPreviewChrome), and `previewOnly` is cleared by Close.
-- `parentId` is the thing the item goes ON: the kart for a spray or a kart skin, the ability for an
-- ability skin. Without it a spray would land on whichever kart happened to be focused.
function KartShowcaseController.PreviewItem(kind: string, id: string, parentId: string?)
	S.previewOnly = true
	-- Applied HERE and not left to the refresh at the end of the trip: every navigation below can
	-- legitimately no-op (setStage on the stage it is already on, enterSub on the strip it is already
	-- showing, previewSpray with no kart focused), and a trip that changes nothing runs no refresh -- so
	-- the second visit to the same item arrived with the whole browsing chrome still up.
	GarageHud.applyPreviewChrome()
	if kind == "AbilitySkins" then
		KartShowcaseController.OpenTo("abilitySkins", parentId, { skin = id })
	elseif kind == "ModelSkins" then
		KartShowcaseController.OpenTo("skins", parentId, { skin = id })
	else
		KartShowcaseController.OpenTo("sprays", id, { kart = parentId })
	end
end

-- onDone fires once the teardown + reveal has finished (the Panels registry waits on it before it
-- opens the next panel, so nothing rises under our fade).
function KartShowcaseController.Close(onDone: (() -> ())?)
	-- The stripped chrome belongs to THIS visit only, and it is cleared ABOVE the bail below: a close
	-- that finds nothing to tear down still ends the visit, and leaving the flag set there is what sent
	-- the next ordinary open into a garage with no rail, no tabs and no buttons.
	S.previewOnly = false
	GarageHud.applyPreviewChrome() -- puts the frames back now, under the cover, rather than owing it to a later refresh
	-- `S.card.held` and not `open` alone: a close that lands while Open is still setting up finds the
	-- intent already false but the room's resources — the camera above all — very much taken. Bailing
	-- there is what let the next panel open with the showroom camera still on screen.
	if not open and not S.card.held then
		if onDone then
			onDone()
		end
		return
	end
	open = false
	sessionGen += 1 -- any in-flight Open is now stale and stands down instead of re-claiming
	-- Cover, then tear everything down UNDER it — the camera fly-back to the lobby, the lens/kart-pose
	-- reset, and the lobby chrome coming back all happen unseen, and the wipe pulls back off the clean
	-- lobby. Same screen as the way in, so the round trip reads as one journey.
	task.spawn(function()
		GarageAudio.close()
		local reveal = TransitionCover.cover()
		if open then
			if onDone then
				onDone()
			end
			return -- re-opened during the fade-out; Open owns the overlay + teardown now
		end
		local ok, err = pcall(KartShowcaseController.releaseGarage)
		if not ok then
			warn(`[KartShowcase] Close teardown errored: {err}`)
		end
		reveal()
		if onDone then
			onDone()
		end
	end)
end

-- Every resource the garage holds, released in one idempotent call: the streaming pin, the preview
-- lens, the popups, the chrome context, the camera claim, the character pin and the cloned podium
-- karts. Close runs it
-- under a fade; the Transitions owner below runs it unconditionally when the zone leaves Garage (a
-- match starting while the showroom is open), and Open runs it if its setup throws part-way.
function KartShowcaseController.releaseGarage()
	-- `open` is intent, `S.card.held` is whether we actually hold anything. Close already releases, and
	-- the Transitions owner fires again once the server echoes the zone back a round-trip later -- a
	-- second pass would re-run exitRoom() with no fade cover, yanking a camera something else may have
	-- claimed by then.
	if not S.card.held then
		return
	end
	S.card.held = false
	open = false
	sessionGen += 1 -- the zone-driven teardown ends the session too, so a mid-setup Open stands down
	-- Each step in its own pcall: `held` is already false above, so there is NO retry path -- a throw
	-- in any one step used to skip every step after it, and skipping exitRoom + GarageState(false)
	-- is the player standing in the showroom with the garage closed (camera claim never released,
	-- server never told to drop the streaming hold).
	local function sure(step: () -> ())
		local ok, err = pcall(step)
		if not ok then
			warn(`[KartShowcase] release step errored: {err}`)
		end
	end
	sure(function()
		GarageAudio.holdMusic(false)
	end)
	sure(function()
		setCharacterPinned(false)
	end)
	-- The streaming hold is released server-side by GarageStreaming when the zone leaves Garage.
	-- Closing mid-preview must end the session, not just the pose: its per-frame loops and delayed
	-- bursts would otherwise keep running (and its world FX keep sitting in AbilityPreviewFX) after
	-- the garage is gone.
	sure(GarageActions.stopPreview)
	sure(GarageUnlock.stop) -- a card mid-hold, its shine loop and the lens shudder all die with the room
	sure(function()
		GarageCamera.setPreview(nil, nil) -- reset the lens so a reopen starts on the clean hero shot
	end)
	if S.card.overviewPopup then
		S.card.overviewPopup.Visible = false
	end
	if S.card.statsPopup then
		S.card.statsPopup.Visible = false
	end
	sure(function()
		UI.setContext("showcase", false, "Garage") -- lobby chrome returns under black
	end)
	sure(GarageFocus.exitRoom) -- snap the camera back to the lobby (hidden under black)
	if S.screen then
		S.screen.Enabled = false
	end
	sure(GarageShowroom.clear)
	Network:FireServer("GarageState", false)
end

function KartShowcaseController.IsOpen(): boolean
	return open
end

function KartShowcaseController:Init()
	-- async: Close tears down under a fade, so a panel opening after us waits for onDone rather than
	-- rising into the black.
	MenuManager.register("Garage", {
		group = "panel",
		async = true,
		cue = false, -- GarageAudio has its own open/close, timed to the podium fade
		setOpen = function(on, onDone)
			if on then
				KartShowcaseController.Open()
			else
				KartShowcaseController.Close(onDone)
			end
		end,
	})

	-- THE INVARIANT FROM OUR SIDE. MenuManager guarantees "open menu => on screen"; the other half —
	-- "closed menu => nothing held" — is ours, because this room is built across a dozen yields that the
	-- registry cannot see into. A close landing in one of them left the registry shut and the camera,
	-- lighting and showcase context taken, and close() refuses a menu it already has down: the player is
	-- stuck in a garage nothing can leave. The checks in Open cover the paths we know of; this covers the
	-- rest. Not silent — a heal here means one of those checks missed.
	local HEAL_DELAY = 2 -- longer than the close fade + its teardown, short enough to beat a stuck player
	MenuManager.observe(function(id, isOpen)
		if id ~= "Garage" or isOpen then
			return
		end
		task.delay(HEAL_DELAY, function()
			if MenuManager.isOpen("Garage") or not (open or S.card.held) then
				return
			end
			warn("[KartShowcase] registry has the garage shut while it is still held — tearing down")
			KartShowcaseController.Close()
		end)
	end)

	buildRosters() -- pads pair 1:1 with roster; the scene reads it to place karts
	GarageShowroom.init() -- bind KartTemplates + make the live holder

	-- resolvePads() is deferred to Open() via GarageShowroom.ensureResolved(): the room is far from spawn and
	-- StreamingEnabled means it isn't replicated to the client at Init time.
	GarageHud.build()
	-- KartsGarage is a screen of its own, so an exclusive context blanks it whole and hands it back when
	-- it clears — the 2D garage sitting over the race you were pulled into. Added here rather than at
	-- register: GarageHud.build waits on the authored screen, and holding the registration behind that
	-- wait would leave the M prompt opening nothing.
	if S.screen then
		MenuManager.addRoots("Garage", { S.screen :: Instance })
	end
end

function KartShowcaseController:Start()
	-- KartShopService has always sent a refusal reason for every kart/skin buy and equip, and nothing
	-- in the game subscribed — so "click BUY, nothing happens" (not enough Volts, kart not owned,
	-- skin not for sale) produced no output anywhere. Console-only for now; the garage has no
	-- purchase-error UI yet.
	local Notice = require(Controllers:WaitForChild("Shared"):WaitForChild("Notice"))
	local RewardNotice = require(Controllers:WaitForChild("Shared"):WaitForChild("RewardNotice"))
	local IconConfig = require(Config.IconConfig)
	-- Every reason both economy services can send. A refusal with no words used to pass silently, which
	-- is indistinguishable from a button that does nothing at all — the state a broken equip guard sat in
	-- unnoticed. Anything not listed still speaks, via the fallback.
	local REFUSAL = NoticeConfig.Reason.Garage
	-- Unlisted reasons take the red card's padlock, which is already what "you can't have this" looks like.
	local REFUSAL_ICON = {
		["not-on-shelf"] = IconConfig.HOURGLASS,
		["no-profile"] = IconConfig.HOURGLASS,
		["need-kart"] = IconConfig.KART,
		["need-ability"] = IconConfig.ABILITY,
		["unknown-ability"] = IconConfig.ABILITY,
	}
	-- Which widget flinches, for the refusals that name one. Each entry plays the deny cue itself, so the
	-- bare cue below is only for reasons that point at nothing in particular.
	--
	-- "You don't own it" points at the BUY button, never at the wallet: the balance is not what is wrong,
	-- and lighting the Volts pill for it answers a question nobody asked.
	local function flinchBuy()
		GarageAudio.denied()
		GarageRefresh.flashBuy()
	end
	local FLINCH = {
		["not-on-shelf"] = GarageRefresh.denyStock,
		["not-enough"] = GarageRefresh.denyPurchase,
		["not-enough-volts"] = GarageRefresh.denyPurchase,
		["need-kart"] = flinchBuy,
		["need-ability"] = flinchBuy,
		["not-owned"] = flinchBuy,
	}
	local function refused(action, id, reason)
		-- Priced out gets its own wording (the price flinches alongside it), not the generic refusal card.
		if reason == "not-enough" or reason == "not-enough-volts" then
			-- Sized off the price the buy button is showing: that is the number the press was answering,
			-- and the refusal only reaches here when the server disagreed with the client's own check.
			RewardNotice.shortOnVolts(S.buyVolts)
		else
			Notice.fail(REFUSAL[reason] or NoticeConfig.Text.GarageRefused, { icon = REFUSAL_ICON[reason] })
		end
		local flinch = FLINCH[reason]
		if flinch then
			flinch()
		else
			GarageAudio.denied()
		end
		Log.printf("[KartShowcase] %s refused for %s: %s", tostring(action), tostring(id), tostring(reason))
	end
	for _, remote in { "KartShopResult", "AbilitySkinResult" } do
		Network.onClient(remote, function(action, ok, id, reason)
			if ok == false then
				refused(action, id, reason)
			end
		end)
	end

	-- Which items have a Robux price is a round trip, and it can land after the garage is already up.
	-- Repaint when it does, or the BUY-ROBUX button stays hidden until the next time focus moves.
	Monetization.onStorefront(function()
		if open then
			GarageRefresh.refresh()
		end
	end)

	local Transitions = require(Controllers:WaitForChild("Shared"):WaitForChild("Transitions"))
	-- The garage is opened by the player but can be ended by the server (a match starting, the queue
	-- launching). Nothing else revokes it, so without this the showroom stayed built and the camera
	-- claim held while the race ran underneath it.
	-- Training is in the zone list because the garage is reachable from it (the M prompt) and Training
	-- outranks Garage in ZoneService.compute — so a garage opened there never leaves the Training zone,
	-- and a Garage-only registration would call exit on it the moment it opened.
	Transitions.register("Garage", {
		zones = { Transitions.Zone.Garage, Transitions.Zone.Training },
		exit = function()
			if open then
				-- Through the registry, NOT Close() directly: a bare Close leaves MenuManager's entry
				-- reading open, and its next open() returns early as a no-op — the garage that could
				-- never be reopened for the rest of the session after a match revoked it.
				MenuManager.close("Garage", true)
			else
				KartShowcaseController.releaseGarage()
			end
		end,
		audit = function()
			if open then
				return "showroom still open outside the Garage zone"
			end
			if pinned then
				return "character still pinned at WalkSpeed 0"
			end
			return if S.card.held then "showroom resources still held (camera / focus pin / pad karts)" else nil
		end,
	})

	-- The hole the owner above cannot see: Garage -> Training is active-zone to active-zone, so no exit
	-- fires, and a showroom opened in the LOBBY survives being pulled into the training area — the
	-- podium left sitting under the training HUD. TrainingService refuses the pad while InGarage is set,
	-- so this is the backstop for every other path that can stamp InTraining (admin, MatchDebug).
	-- A garage opened FROM training is the legitimate case and is left alone.
	PlayerState.observe(function()
		if open and not openedInTraining and PlayerState.isTraining() then
			-- Through the registry for the same reason the exit above is: a bare Close leaves
			-- MenuManager reading open, and the garage can never be reopened.
			MenuManager.close("Garage", true)
		end
	end)

	RunService.RenderStepped:Connect(function(dt)
		if open then
			GarageShowroom.step(S.index, dt) -- reveal + turntable + idle drift for the focused pad
		end
	end)

	-- Drag-to-rotate: click/touch the 3D view and drag to spin the focused kart. `gameProcessed`
	-- is true when the input landed on the HUD, so buttons/arrows aren't hijacked.
	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if not open or gameProcessed then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			GarageShowroom.beginDrag(input.Position.X)
		end
	end)
	UserInputService.InputChanged:Connect(function(input)
		if not open then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then
			GarageShowroom.updateDrag(input.Position.X)
		elseif input.UserInputType == Enum.UserInputType.MouseWheel and S.kartScroll then
			-- Route the vertical wheel to the horizontal kart strip (it won't drive an X-only frame itself).
			local maxX = math.max(0, S.kartScroll.AbsoluteCanvasSize.X - S.kartScroll.AbsoluteSize.X)
			local x = math.clamp(S.kartScroll.CanvasPosition.X - input.Position.Z * 90, 0, maxX)
			S.kartScroll.CanvasPosition = Vector2.new(x, 0)
		end
	end)
	UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			GarageShowroom.endDrag()
		end
	end)

	local function refreshIfOpen()
		if open then
			GarageRefresh.refresh()
		end
	end
	DataController:OnReady(function()
		DataController:OnChange("Coins", refreshIfOpen)
		DataController:OnChange("KartLevels", refreshIfOpen)
		DataController:OnChange("KartXP", refreshIfOpen)
		-- Repainted, not rebuilt: buying an ability only retires its padlock, and the roster it sits in is
		-- unchanged, so the strip keeps its tiles and its scroll position.
		DataController:OnChange("OwnedAbilities", function()
			if not open then
				return
			end
			-- Nothing on the podium changes when an ability is bought — the kart standing there is not
			-- the product — so this unlock has no reveal to hand over: the stand, the burst and the card
			-- are the whole payoff.
			GarageUnlock.claim("OwnedAbilities", if S.mode == "abilities" then S.currentAbility() else nil)
			if S.mode == "abilities" then
				GarageTiles.repaintLocks()
				GarageRefresh.refresh()
			end
		end)
		-- Buying the focused kart flips it from locked silhouette to its real look, so re-place it
		-- (placeKart re-checks ownership) rather than only refreshing the panel text.
		DataController:OnChange("OwnedKarts", function()
			if not open then
				return
			end
			-- Ownership moved for the WHOLE lineup, not just the kart on screen: a purchase (or /lock)
			-- has to re-place every kart whose silhouette no longer matches, because that look is baked
			-- in at placement and cannot be toggled off. Handed to the unlock when the kart that just
			-- became ours is the one being looked at, so the swap lands under its white flash instead of
			-- the silhouette quietly gaining colour a beat before the celebration starts.
			local desc = S.currentKart()
			local function reveal()
				GarageShowroom.refreshLocked(S.index, S.selectedSkin, S.selectedModelSkin)
			end
			if not GarageUnlock.claim("OwnedKarts", desc and desc.Id, reveal) then
				reveal()
			end
			-- Repainted, NOT rebuilt: the tiles, their order and the scroll position stay put and only the
			-- padlock and the art tint change. A rebuild here re-dealt the whole rail with a stagger and
			-- dropped you back at the scroll position's restore, which is a lot of motion to retire a badge.
			GarageTiles.repaintLocks()
			GarageRefresh.refresh()
		end)
		DataController:OnChange("EquippedKart", refreshIfOpen)
		-- Ownership/equip badges are baked into the paint/skin tiles, so rebuild the strip when the
		-- matching sub-mode is showing (a crate grant or an equip elsewhere should update the ✓/🔒).
		-- Buying a skin retires its padlock in place, for the same reason the kart buy does: the strip you
		-- were scrolled through should not re-deal itself to change one badge.
		-- Ownership moving under a live garage cuts two ways, and both have to be handled or the podium
		-- gets stuck: BUYING has to de-shadow (the silhouette is baked in at placement, so it survives
		-- until the kart is placed again), and REVOKING can leave the SELECTION pointing at something no
		-- longer owned. On that skin's own strip an unowned selection is legitimate -- focusing one is
		-- how you reach its BUY view -- but anywhere else it is stale, and the equipped value is the
		-- truth (GarageData now answers Default for an equip row it no longer owns).
		local function resyncSkinSelection()
			local desc = S.currentKart()
			if not desc then
				return
			end
			if S.subMode ~= "paint" then
				S.selectedSkin = Data.equippedSkinOf(desc.Id)
			end
			if S.subMode ~= "skins" then
				S.selectedModelSkin = Data.equippedModelSkinOf(desc.Id)
			end
		end

		DataController:OnChange("OwnedKartSkins", function()
			if not open then
				return
			end
			local function reveal()
				resyncSkinSelection()
				GarageFocus.replaceSkin(S.selectedSkin) -- recolours, or rebuilds if the lock state moved
				GarageShowroom.refreshLocked(S.index, S.selectedSkin, S.selectedModelSkin)
				GarageShowroom.applyFocusVisibility()
			end
			-- A paint is only "on the podium" while its own strip is up: anywhere else the kart is
			-- wearing whatever is equipped, and flaring the stand for a colour that isn't on it would
			-- celebrate the wrong thing.
			local focused = if S.subMode == "paint" then S.selectedSkin else nil
			if not GarageUnlock.claim("OwnedKartSkins", focused, reveal) then
				reveal()
			end
			GarageTiles.repaintLocks()
			GarageRefresh.refresh()
		end)
		DataController:OnChange("OwnedKartModelSkins", function()
			if not open then
				return
			end
			local function reveal()
				local before = S.selectedModelSkin
				resyncSkinSelection()
				-- replaceModelSkin ALWAYS rebuilds (the body swaps), so unlike the paint path it is asked
				-- for only when something actually moved: the displayed skin changed, or its lock state
				-- did. Otherwise an unrelated grant re-places the kart and restarts the driver's idle.
				local pad = GarageFocus.pad()
				local desc = S.currentKart()
				if pad and pad.kart and desc then
					local want = GarageShowroom.lockedFor(desc.Id, S.selectedModelSkin)
					if before ~= S.selectedModelSkin or want ~= (pad.kart:GetAttribute("GarageLocked") == true) then
						GarageFocus.replaceModelSkin(S.selectedModelSkin)
					end
				end
				GarageShowroom.refreshLocked(S.index, S.selectedSkin, S.selectedModelSkin)
				GarageShowroom.applyFocusVisibility()
			end
			local focused = if S.subMode == "skins" then S.selectedModelSkin else nil
			if not GarageUnlock.claim("OwnedKartModelSkins", focused, reveal) then
				reveal()
			end
			GarageTiles.repaintLocks()
			GarageRefresh.refresh()
		end)
		-- Equipping does NOT rebuild the strip. Which tiles exist is decided by ownership, and the only
		-- per-tile equip marker was a `sub` string makeTile never renders (the authored slot has no
		-- subtitle) — so a rebuild here re-dealt every tile, replayed the stagger and bounced the scroll
		-- to show nothing that had changed. refresh() restyles, which is all an equip actually moves.
		DataController:OnChange("EquippedKartSkins", function()
			if open then
				S.selectedSkin = Data.equippedSkinOf(S.currentKart().Id)
				GarageFocus.replaceSkin(S.selectedSkin, true) -- an equip lands the same way a browse does
				GarageShowroom.applyFocusVisibility()
				GarageRefresh.refresh()
			end
		end)
		DataController:OnChange("EquippedKartModelSkins", function()
			if open then
				S.selectedModelSkin = Data.equippedModelSkinOf(S.currentKart().Id)
				GarageFocus.replaceModelSkin(S.selectedModelSkin)
				GarageShowroom.applyFocusVisibility()
				GarageRefresh.refresh()
			end
		end)
		local function refreshAbilitySkins()
			if not open then
				return
			end
			-- Deliberately NO syncTo here. That re-parks the strip on the EQUIPPED skin, which is right
			-- when you step to another ability (GarageNav does it there) and wrong for a data change on
			-- the one you are looking at: buying a skin does not equip it, so re-parking threw the
			-- selection off the skin that had just been bought and back onto Default — the podium went on
			-- showing the stock look for something you had paid for a second earlier.
			-- The ability tiles carry the equipped skin's name/art, so they go stale on an equip too --
			-- not just the skin strip.
			if S.mode == "abilities" then
				GarageNav.rebuildChooser()
			end
			GarageRefresh.refresh()
		end
		DataController:OnChange("OwnedAbilitySkins", function()
			if not open then
				return
			end
			local focused = if S.subMode == "abilitySkins" then AbilitySkins.shownSkinOf(S.currentAbility(), true) else nil
			if not GarageUnlock.claim("OwnedAbilitySkins", focused, refreshAbilitySkins) then
				refreshAbilitySkins()
			end
		end)
		DataController:OnChange("EquippedAbilitySkins", refreshAbilitySkins)
	end)
end

return KartShowcaseController
