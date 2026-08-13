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
local KartSkinConfig = require(Config.KartSkinConfig)
local PriceConfig = require(Config.PriceConfig)
local DataController = require(Controllers.DataController)
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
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

-- Preview the ability's real effect on the focused kart (reuses the AbilityPreviews engine that
-- AbilityLoadoutPanel used). `cinematic` clears the HUD chrome for the duration.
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
			if price > 0 and Data.coins() >= price then
				Network:FireServer("AbilitySkinBuyRequest", skinId)
				GarageAudio.sprayed("skin")
			else
				GarageRefresh.denyPurchase()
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
			-- Same shelf the StockShop panel sells off, and the same split the kart branch below makes:
			-- out of stock is not a money problem, so it gets the stock refusal rather than the wallet.
			if not GarageStock.abilityInStock(id) then
				GarageRefresh.denyStock()
			elseif Data.coins() >= price then
				Network:FireServer("AbilityBuyRequest", id)
				GarageAudio.bought()
			else
				GarageRefresh.denyPurchase()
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
	-- Scoped to the kart on screen: a paint won for ONE kart still reads locked on the others, and this
	-- is the button that unlocks it for all of them.
	local paintKart = S.currentKart()
	if S.subMode == "paint" and S.selectedSkin ~= "Default"
		and not Data.ownsSkin(S.selectedSkin, paintKart and paintKart.Id) then
		local s = KartShopConfig.skinById(S.selectedSkin)
		if s and Data.coins() >= s.Price then
			Network:FireServer("KartSkinBuyRequest", S.selectedSkin)
			-- Rattle only: the hiss belongs to the cans that fly in when the grant lands (GarageSpray).
			GarageAudio.canShake()
		else
			GarageRefresh.denyPurchase()
		end
		return
	elseif S.subMode == "skins" and S.selectedModelSkin ~= "Default" and not Data.ownsModelSkin(S.selectedModelSkin) then
		local d = S.currentKart()
		local s = d and KartSkinConfig.skinById(d.Id, S.selectedModelSkin)
		if s and Data.coins() >= s.Price then
			Network:FireServer("KartModelSkinBuyRequest", d.Id, S.selectedModelSkin)
			GarageAudio.canShake()
		else
			GarageRefresh.denyPurchase()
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
			GarageRefresh.denyPurchase()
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
end

return GarageActions
