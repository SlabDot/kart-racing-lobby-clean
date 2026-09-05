--!nonstrict
--@title: GarageActions
--[[@description:
	What the garage's buttons and tiles actually do: the BUY / EQUIP / PREVIEW CTA, paint and
	model-skin selection, and playing an ability's preview on the focused kart.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Controllers = script:FindFirstAncestor("Controllers")
local Network = require(Shared.Network)
local AbilityConfigs = require(Shared.Abilities)
local AbilityShopConfig = require(Config.AbilityShopConfig)
local KartShopConfig = require(Config.KartShopConfig)
local ShopConfig = require(Config.ShopConfig)
local KartSkinConfig = require(Config.KartSkinConfig)
local PriceConfig = require(Config.PriceConfig)
local DataController = require(Controllers.DataController)
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
local MenuManager = require(Controllers:WaitForChild("Shared"):WaitForChild("MenuManager"))
local PlayerState = require(Controllers:WaitForChild("Shared"):WaitForChild("PlayerState"))
local AbilityPreviews = require(Controllers:WaitForChild("Shared"):WaitForChild("AbilityPreviews"))
local Cfg = require(script.Parent:WaitForChild("KartShowcaseConfig"))
local Data = require(script.Parent:WaitForChild("GarageData"))
local AbilitySkins = require(script.Parent:WaitForChild("GarageAbilitySkins"))
local GarageAudio = require(script.Parent:WaitForChild("GarageAudio"))
local GarageCamera = require(script.Parent:WaitForChild("GarageCamera"))
local GarageShowroom = require(script.Parent:WaitForChild("GarageShowroom"))
local GarageFocus = require(script.Parent:WaitForChild("GarageFocus"))
local GarageHud = require(script.Parent:WaitForChild("GarageHud"))
local GarageRefresh = require(script.Parent:WaitForChild("GarageRefresh"))
local GarageStock = require(script.Parent:WaitForChild("GarageStock"))
local S = require(script.Parent:WaitForChild("GarageState"))
local W = require(script.Parent:WaitForChild("GarageWidgets"))
local Telemetry = require(Controllers:WaitForChild("Shared"):WaitForChild("Telemetry"))
local RewardNotice = require(Controllers:WaitForChild("Shared"):WaitForChild("RewardNotice"))

local GarageActions = {}

-- The channels a preview is allowed to drive. Shared by play and stopPreview so a teardown snaps back
-- exactly what a preview could have moved — a stop that misses a channel is how a stuck lens or a
-- tilted kart survives into browsing.
local function previewCtx(desc, locked: boolean?)
	return {
		locked = locked,
		color = (desc and Cfg.SHAPE_COLOR[desc.Shape or "self"]) or W.BLUE,
		shape = desc and desc.Shape,
		setOffset = function(cf: CFrame?)
			GarageShowroom.setPreviewOffset(cf)
		end,
		hold = GarageShowroom.holdFacing,
		cam = GarageCamera.setPreview,
		aim = GarageCamera.setPreviewAim,
		preview = desc and (desc :: any).Preview,
	}
end

-- One teardown for every way a preview can end early: a tab switch, closing the garage, the zone
-- changing out from under us. Bumping previewToken first is what stops the pending clean-view restore
-- from firing afterwards and re-mounting a showpiece for a tab we already left.
function GarageActions.stopPreview()
	S.previewToken += 1
	AbilityPreviews.stop(GarageFocus.kart(), previewCtx(nil))
	GarageShowroom.clearPreviewPose() -- release the face-hold too, or the turntable stays frozen
	GarageHud.setCinematic(false)
end

-- Preview the ability's real effect on the focused kart. `cinematic` clears the HUD chrome for the
-- duration.
function GarageActions.previewAbilityLocal(id: string, cinematic: boolean?)
	local kart = GarageFocus.kart()
	if not kart then
		return
	end
	local desc = AbilityConfigs.get(id)
	-- Same lock test the showpiece uses, so the clip plays in the silhouette the parked piece was
	-- already wearing rather than showing the paid look for free.
	local locked = AbilitySkins.lockedLookFor(id, S.subMode == "abilitySkins")
	if not AbilityPreviews.play(id, kart, previewCtx(desc, locked)) then
		return -- debounced re-tap; the running clip and its pending restore keep ownership
	end
	if cinematic then
		GarageHud.setCinematic(true)
		S.previewToken += 1
		local token = S.previewToken
		-- Same skin the preview will resolve its shot from, so the clean-view holds for the variant's
		-- length rather than the base ability's.
		task.delay(AbilityPreviews.duration(id, AbilityPreviews.skinOf(kart, id)), function()
			if S.previewToken == token then
				GarageHud.setCinematic(false)
				-- put the resting gear back on, idle channel included
				-- Same lock test as the panel's own paint: the piece comes back after a preview, and it
				-- must come back in the state it left in rather than in full detail.
				AbilityPreviews.showpiece(id, GarageFocus.kart(), {
					setIdle = GarageShowroom.setIdleOffset,
					locked = AbilitySkins.lockedLookFor(id, S.subMode == "abilitySkins"),
				})
			end
		end)
	end
end

-- Preview the focused ability wearing the SELECTED skin rather than the equipped one, so a skin can
-- be looked at before committing. Ability VFX read the skin off the kart's Skin_<abilityId> attribute
-- (KartService spawn stamps it from saved data); the podium kart is display-only, so stamping the
-- selection here is safe and needs no restore — every refresh re-stamps.
function GarageActions.previewAbilitySkin()
	local id = S.currentAbility()
	if not id then
		return
	end
	-- No stamping here: refreshAbility already put the rail's selection on the kart, and it runs on
	-- every selection change rather than only on this button — which is what keeps the worn prop and
	-- the played effect showing the same skin.
	GarageActions.previewAbilityLocal(id, true)
end

-- Whether the payment result landing next is OURS. The shop panel and the ability stand prompt through
-- the same signal, so without this the garage would congratulate you for a purchase made elsewhere.
local robuxPending = false
local robuxHooked = false

-- The result arrives from the server, not from the prompt call: ShopPaymentFinished(false) covers a
-- refusal (already owned, no such product, rate-limited) AND the player closing the dialog, true covers
-- a completed receipt. Sounding "bought" at prompt time is what made a purchase that never happened —
-- and, with no developer products on this place, could not happen — announce itself as a success.
local function hookRobuxResult()
	if robuxHooked then
		return
	end
	robuxHooked = true
	Monetization.OnPaymentFinished:Connect(function(success)
		if not robuxPending then
			return
		end
		robuxPending = false
		if success then
			GarageAudio.bought()
		else
			GarageAudio.denied()
		end
	end)
end

function GarageActions.buyWithRobux()
	local target = S.robuxTarget
	if not target then
		return
	end
	hookRobuxResult()
	robuxPending = true
	-- A prompt that is never answered (dialog dismissed in a way the server never hears about) must not
	-- leave the flag armed, or the next unrelated purchase plays the garage's cue.
	task.delay(90, function()
		robuxPending = false
	end)
	Monetization:PromptCatalog(target.kind, target.id)
end

-- Where a spray that is not on the hourly shelf comes from. Closing the shop puts the garage back on
-- the same spray: the player went to look at where it comes from, and landing back at the top of the
-- kart browser reads as having lost their place.
--
-- BOTH requires below are lazy and must stay that way. The shop's crate previews deep-link INTO the
-- garage (ShopWheels -> KartShowcaseController), and KartShowcaseController requires this module, so a
-- top-level require of either would close the cycle.
-- Where the garage was standing when a button sent the player out of it. Every trip from in here is a
-- DETOUR — they pressed something in the garage and are coming back to it — so closing the shop puts
-- them back on that same item rather than at the top of the kart browser.
local returnTo: { tab: string?, id: string? }? = nil
local shopReturnHooked = false

-- The panel that answers this trip. Both are "panel"-group menus, so either one closing is the moment
-- the detour is over.
local RETURN_FROM = { Shop = true, StockShop = true }

local function hookShopReturn()
	if shopReturnHooked then
		return
	end
	shopReturnHooked = true
	MenuManager.observe(function(id, open, silent)
		if open or not returnTo or not RETURN_FROM[id] then
			return
		end
		-- A detour ends when the PLAYER closes the shop, and only where the showroom is a place they can
		-- be. A silent close is one they did not ask for -- walking into training, a match starting, a
		-- crate reveal clearing the screen -- and reopening the garage on top of one of those is how the
		-- showroom ended up built over the training area.
		-- The zone is asked as well, because it answers a different question: this hook fires a frame
		-- later, so even a close the player DID ask for can land somewhere the garage cannot follow.
		-- Training counts -- the M prompt opens the showroom from in there -- so the test is "not racing",
		-- not "in the lobby". The breadcrumb goes either way: the detour is over.
		if silent or not (PlayerState.isLobby() or PlayerState.isTraining()) then
			returnTo = nil
			return
		end
		local target = returnTo
		returnTo = nil
		-- Deferred so the shop's own close finishes before another panel opens, the same beat the shop
		-- uses coming back the other way.
		task.defer(function()
			-- The shop also closes because something ELSE opened the garage -- a crate pip deep-links
			-- into it, and that trip has its own target. Ours would land second and steer the strip off
			-- the drop the player actually clicked.
			if MenuManager.isOpen("Garage") then
				return
			end
			require(script.Parent:WaitForChild("KartShowcaseController")).OpenTo(target.tab, target.id)
		end)
	end)
end

-- What the garage is showing right now, in the shape KartShowcaseController.OpenTo takes, so a trip can
-- record where to come back to without every caller working it out again.
local function markReturn(tab: string?, id: string?)
	hookShopReturn()
	if tab then
		returnTo = { tab = tab, id = id }
		return
	end
	if S.mode == "abilities" then
		local abilityId = S.currentAbility()
		returnTo = { tab = if S.subMode == "abilitySkins" then "abilitySkins" else "abilities", id = abilityId }
		return
	end
	if S.subMode == "paint" then
		returnTo = { tab = "sprays", id = S.selectedSkin }
		return
	end
	local desc = S.currentKart()
	returnTo = { tab = "karts", id = desc and desc.Id }
end

function GarageActions.spraysToWheels()
	markReturn("sprays", S.selectedSkin)
	local Shop = require(Controllers:WaitForChild("Lobby"):WaitForChild("Panels"):WaitForChild("ExclusiveShopController"))
	Shop.OpenTo("Wheels")
end

-- Bundle content has no shelf and no wheel: the bundle IS the only door. Sending someone to the
-- Wheels for the VIP spray is directions to a place it cannot be found, which is what the button used
-- to do for every item a bundle owns.
-- The hourly ("daily") shelf, for a skin that is real and wanted but simply not carried today.
function GarageActions.toHourly()
	markReturn()
	local Shop = require(Controllers:WaitForChild("Lobby"):WaitForChild("Panels"):WaitForChild("ExclusiveShopController"))
	Shop.OpenTo("Hourly")
end

-- Not enough Volts. The refusal cue still plays -- it is the answer to "why didn't that buy" -- and the
-- press is answered with the pack that covers what is missing, prompted over the garage the player is
-- already standing in. No wallet flash: the pill it flashes is lobby chrome, which the shop blanks in
-- the same frame.
--
-- The trip to the packs shelf is the FALLBACK, for when there is no pack to offer (none priced on the
-- dashboard yet). A refusal has to lead somewhere.
function GarageActions.topUpVolts(cost: number?)
	GarageAudio.denied()
	if RewardNotice.shortOnVolts(cost) then
		return
	end
	markReturn()
	local Shop = require(Controllers:WaitForChild("Lobby"):WaitForChild("Panels"):WaitForChild("ExclusiveShopController"))
	Shop.OpenTo("Volts")
end

-- The ability shelf, for an ability that is real but not carried this cycle. The garage panel is in the
-- same menu group, so opening this closes it. Deferred reveal: the wall is only laid out once the panel
-- has rendered, so scrolling to the card before that measures positions that do not exist yet.
function GarageActions.toStockShop(abilityId: string?)
	markReturn()
	local Shop = require(Controllers:WaitForChild("Lobby"):WaitForChild("Panels"):WaitForChild("StockShopController"))
	MenuManager.open("StockShop")
	if abilityId then
		task.defer(function()
			if Shop.IsOpen() then
				Shop.reveal(abilityId)
			end
		end)
	end
end

-- The thing a skin goes ON. Stays INSIDE the garage: a kart and an ability are both bought from their
-- own tab here, so this is a jump across the garage rather than a trip to the shop.
function GarageActions.toParent(kind: string?, id: string)
	local Showcase = require(script.Parent:WaitForChild("KartShowcaseController"))
	Showcase.OpenTo(if kind == "Karts" then "karts" else "abilities", id)
	-- The trip lands on a panel that looks like every other one, so the button it was FOR gets lit.
	-- Deferred: OpenTo navigates in place and the CTA is painted by the refresh that navigation fires.
	task.defer(GarageRefresh.flashBuy)
end

-- The one CTA a locked skin or spray has (GarageRefresh sets S.shopTarget alongside the button). Three
-- destinations, because a skin comes from a different shelf depending on the cycle: bundle content has
-- only ever its bundle, something the hourly shelf is not carrying today comes out of a Wheel, and one
-- it IS carrying is bought from the shelf itself.
function GarageActions.toShop()
	local target = S.shopTarget
	if not target then
		GarageAudio.denied()
		warn("[Garage] Shop did nothing: no skin focused")
		return
	end
	-- The SHELF alone, not GarageStock.offered: that one also answers false for a skin whose kart or
	-- ability you don't own, and owning the parent has nothing to do with which section carries the skin.
	local onShelf = if target.kind == "Paints"
		then GarageStock.sprayOffer(target.id) ~= nil
		else GarageStock.skinOffer(target.kind, target.id) ~= nil
	local section = if ShopConfig.passGranting(target.kind, target.id)
		then "Bundles"
		elseif onShelf then "Hourly"
		else "Wheels"
	markReturn()
	local Shop = require(Controllers:WaitForChild("Lobby"):WaitForChild("Panels"):WaitForChild("ExclusiveShopController"))
	Shop.OpenTo(section)
end

function GarageActions.toBundles()
	markReturn()
	local Shop = require(Controllers:WaitForChild("Lobby"):WaitForChild("Panels"):WaitForChild("ExclusiveShopController"))
	Shop.OpenTo("Bundles")
end

-- Both remotes validate ownership and persist EquippedKart; they differ in where the live kart comes
-- back. KartEquipRequest respawns on the lobby pads, which would throw a training player out of the
-- area they opened the garage from, so training equips go through TrainingSwitchKart instead — it
-- respawns on the training floor, ready for when the garage closes.
local function equipRemote(): string
	return if PlayerState.isTraining() then "TrainingSwitchKart" else "KartEquipRequest"
end

-- A press that reaches no branch sends nothing, so the server never answers and the refusal listener
-- has nothing to speak for it. That silence is what let a missing ownership local swallow every skin
-- equip unnoticed, so every dead end says so out loud instead. Not denyPurchase: that flashes the
-- WALLET, which points at money for refusals that have nothing to do with it.
local function refused(what: string, why: string)
	GarageAudio.denied()
	warn(`[Garage] {what} did nothing: {why}`)
end

-- Equip whatever the tile that was just tapped selected. EQUIP ONLY — it never buys and never asks the
-- wallet for anything. That separation is the whole point: the rail equips on tap now that the CTA's
-- Equip button is gone, and routing a tap through onAction() would have made one click on a LOCKED
-- tile spend Volts with no confirmation. A locked or unowned item silently does nothing here; buying
-- is still the BUY button's job.
function GarageActions.equipSelected()
	local desc = S.currentKart()
	if not desc then
		return
	end
	local kartId = desc.Id
	if Data.ownedKartSet()[kartId] ~= true then
		return -- can't equip anything onto a kart that isn't yours; the panel is showing BUY
	end
	if S.subMode == "paint" then
		local sel = S.selectedSkin
		if sel ~= "Default" and not Data.ownsSkin(sel, kartId) then
			return
		end
		if Data.equippedSkinOf(kartId) ~= sel then
			Network:FireServer("KartSkinEquipRequest", kartId, sel)
			GarageAudio.equipped(desc.Rarity)
		end
	elseif S.subMode == "skins" then
		local sel = S.selectedModelSkin
		if sel ~= "Default" and not Data.ownsModelSkin(sel) then
			return
		end
		if Data.equippedModelSkinOf(kartId) ~= sel then
			Network:FireServer("KartModelSkinEquipRequest", kartId, sel)
			GarageAudio.equipped(desc.Rarity)
		end
	elseif DataController:Get("EquippedKart") ~= kartId then
		Network:FireServer(equipRemote(), kartId)
		GarageAudio.equipped(desc.Rarity)
	end
end

function GarageActions.onAction()
	if S.mode == "abilities" and S.subMode == "abilitySkins" then
		local abilityId = S.currentAbility()
		local skinId = AbilitySkins.selected
		-- A locked skin BUYS, an owned one equips -- the same two-state CTA the paint and model-skin
		-- strips have. Without the buy half the panel advertised a Volts price for ability skins that
		-- nothing on the client could ever spend, so the button read ⚡5000 and did nothing.
		if skinId ~= "Default" and not Data.ownsAbilitySkin(skinId) then
			local price = PriceConfig.voltsOr("AbilitySkins", skinId)
			-- Same split the kart-skin branch makes: off the daily shelf the button reads "Shop" and the
			-- press goes there; not owning the ability under it sends you to the ability.
			local blocked = GarageStock.skinBlocked("AbilitySkins", skinId)
			if blocked then
				if blocked.reason == "parent" and blocked.parentId then
					GarageActions.toParent(blocked.parentKind, blocked.parentId)
				else
					GarageActions.toHourly()
				end
			elseif price > 0 and Data.coins() >= price then
				Network:FireServer("AbilitySkinBuyRequest", skinId)
				GarageAudio.sprayed("skin")
			else
				GarageActions.topUpVolts(price)
			end
			return
		end
		AbilitySkins.equip(abilityId) -- owned; PREVIEW is its own button
		return
	end
	if S.mode == "abilities" then
		local id = S.currentAbility()
		if not id then
			return refused("Ability action", "no ability focused")
		end
		if Data.ownedAbilitySet()[id] then
			GarageActions.previewAbilityLocal(id, true) -- owned → preview the effect
		else
			local price = AbilityShopConfig.Prices[id] or AbilityShopConfig.DefaultPrice
			-- Same shelf the StockShop panel sells off. Off-shelf the button reads "No Stock!" rather than a
			-- price (GarageRefresh.setCta noStock); the press still opens the shelf rather than refusing.
			if not GarageStock.abilityInStock(id) then
				GarageActions.toStockShop(id)
			elseif Data.coins() >= price then
				Network:FireServer("AbilityBuyRequest", id)
				GarageAudio.bought()
			else
				GarageActions.topUpVolts(price)
			end
		end
		return
	end
	-- On the PAINT/SKINS sub-tabs, a focused locked skin owns the BUY button: spend currency to unlock
	-- it (global unlock), mirroring the kart/ability buy. Equipping stays a separate tap on the tile.
	--
	-- Owning the kart is NOT a condition. It used to be, and the panel never agreed: the readout shows
	-- the SKIN and its price whether or not the kart is owned, so standing the branch down meant a
	-- button reading "🔒 PAINT ⚡800" spent 12,000 on a kart instead. The server sells skins on their
	-- own now, so the press does what the button says and the kart is bought from its own tab.
	-- Scoped to the kart on screen, buy included: a paint is held per kart everywhere else it comes from
	-- (crate, quest, hourly card), so this button unlocks it HERE and reads locked on the next kart.
	local paintKart = S.currentKart()
	if S.subMode == "paint" and S.selectedSkin ~= "Default"
		and not Data.ownsSkin(S.selectedSkin, paintKart and paintKart.Id) then
		-- Sold only while the hourly shelf carries it; off that shelf the button is a trip to the Wheels,
		-- which is where the spray actually comes from. The price comes off the OFFER rather than off
		-- KartShopConfig so the two surfaces can never disagree about what a press costs.
		local offer = GarageStock.sprayOffer(S.selectedSkin)
		-- Bundle first: the VIP and Slime sprays are off every shelf AND out of the crates, so "no
		-- offer" means the bundle, not the Wheels.
		if ShopConfig.passGranting("Paints", S.selectedSkin) then
			GarageActions.toBundles()
		elseif not offer then
			GarageActions.spraysToWheels()
		elseif not paintKart then
			refused("Paint buy", "no kart focused to unlock it on")
		elseif Data.coins() >= offer.volts then
			Network:FireServer("KartSkinBuyRequest", paintKart.Id, S.selectedSkin)
			-- Rattle only: the hiss belongs to the cans that fly in when the grant lands (GarageSpray).
			GarageAudio.canShake()
		else
			GarageActions.topUpVolts(offer.volts)
		end
		return
	elseif S.subMode == "skins" and S.selectedModelSkin ~= "Default" and not Data.ownsModelSkin(S.selectedModelSkin) then
		local d = S.currentKart()
		local s = d and KartSkinConfig.skinById(d.Id, S.selectedModelSkin)
		-- Same rule as the sprays: the Slime and VIP karts only exist inside their bundle, and their
		-- Price is a placeholder no buy path honours. The press goes to the bundle, not to a refusal.
		local blocked = GarageStock.skinBlocked("ModelSkins", S.selectedModelSkin)
		if ShopConfig.passGranting("ModelSkins", S.selectedModelSkin) then
			GarageActions.toBundles()
		elseif blocked then
			-- The button said what was missing; the press goes and gets it. Off-shelf is the one
			-- case with somewhere to send them that is not a purchase -- the shelf that would carry it.
			if blocked.reason == "soldout" then
				-- Nowhere to send them: every copy is gone and no shelf brings one back.
				refused("Skin buy", "sold out")
			elseif blocked.reason == "parent" and blocked.parentId then
				GarageActions.toParent(blocked.parentKind, blocked.parentId)
			else
				GarageActions.toHourly()
			end
		elseif s and Data.coins() >= s.Price then
			Network:FireServer("KartModelSkinBuyRequest", d.Id, S.selectedModelSkin)
			GarageAudio.canShake()
		else
			GarageActions.topUpVolts(s and s.Price)
		end
		return
	end
	local desc = S.currentKart()
	if not desc then
		return refused("Equip", "no kart focused")
	end
	local kartId = desc.Id
	local ownsFocusKart = Data.ownedKartSet()[kartId] == true
	-- On the PAINT / SKINS strips the CTA belongs to the focused SKIN, and it TOGGLES: the button reads
	-- Equip or Unequip, so a press has to do whichever it says. Taking one off is equipping "Default",
	-- the kart's own look. Locked skins never reach here (they BUY, handled above), and Default itself
	-- cannot be unequipped — there is nothing underneath it.
	-- WORN, not merely equipped (Data.skinIsWorn): a skin saved on a kart the player isn't riding still
	-- reads Equip, and pressing it puts them on that kart wearing it, rather than taking off a skin they
	-- can't currently see.
	local function toggleSkin(remote: string, current: string, selected: string)
		local worn = Data.skinIsWorn(kartId, current, selected)
		if worn and selected == "Default" then
			return refused("Equip", `{kartId} is already on its own look — nothing to take off`)
		end
		local target = if worn then "Default" else selected
		Network:FireServer(remote, kartId, target)
		GarageAudio.equipped(desc.Rarity)
	end
	-- Guarded on the kart as well: without it, Equip on an unowned kart fired an equip the server drops
	-- with "need-kart" and nothing said why. Unowned falls through to the kart buy below, which is what
	-- the panel is showing.
	if ownsFocusKart and S.subMode == "paint" then
		toggleSkin("KartSkinEquipRequest", Data.equippedSkinOf(kartId), S.selectedSkin)
		return
	elseif ownsFocusKart and S.subMode == "skins" then
		toggleSkin("KartModelSkinEquipRequest", Data.equippedModelSkinOf(kartId), S.selectedModelSkin)
		return
	end
	if not ownsFocusKart then
		-- Checked here as well as on the server: the server is the authority, but a press that can only
		-- come back "not-on-shelf" should sound like a refusal now rather than after a round trip.
		if not GarageStock.inStock(kartId) then
			-- Sold out is not a money problem: flashing the wallet for it points at a balance that may be
			-- perfectly fine, so the stock readout answers instead.
			GarageRefresh.denyStock()
		elseif Data.coins() >= (KartShopConfig.priceOf(kartId) or math.huge) then
			Network:FireServer("KartBuyRequest", kartId)
			GarageAudio.bought()
		else
			GarageActions.topUpVolts(KartShopConfig.priceOf(kartId))
		end
	elseif DataController:Get("EquippedKart") ~= kartId then
		Network:FireServer(equipRemote(), kartId)
		GarageAudio.equipped(desc.Rarity)
	end
end

-- Paint (colour) and model-skin (full model) both PREVIEW on the podium. Tapping a tile no longer
-- equips: the CTA owns that, so the strip is safe to browse and the button's Equip / Equipped label
-- can't be contradicted by the tap that selected the tile. Taking a skin back off is picking the
-- "None" tile and pressing Equip, rather than a second tap that silently meant something else.
-- `ownedKart` / `owned` are still taken so the tiles' call sites stay unchanged; focusing a locked
-- skin is what swings the right panel over to its BUY view.
function GarageActions.selectPaint(kartId: string, skinId: string, ownedKart: boolean, owned: boolean)
	Telemetry.step("Garage", "SkinPreviewed", { kartId = kartId, skinId = skinId })
	S.selectedSkin = skinId
	GarageFocus.sprayTo(skinId) -- the cans put it on: going spray-to-spray IS the animation
	GarageShowroom.applyFocusVisibility()
	GarageRefresh.refresh()
end

function GarageActions.selectModelSkin(kartId: string, skinId: string, ownedKart: boolean, owned: boolean)
	Telemetry.step("Garage", "SkinPreviewed", { kartId = kartId, skinId = skinId })
	S.selectedModelSkin = skinId
	GarageFocus.replaceModelSkin(skinId)
	GarageShowroom.applyFocusVisibility()
	GarageRefresh.refresh()
	-- Tapping a locked tile points at whatever has to be bought for it -- the kart under it when that is
	-- what is missing, the skin itself otherwise. Self-limiting: nothing is lit when nothing is for sale.
	GarageRefresh.flashBuy()
end

return GarageActions
