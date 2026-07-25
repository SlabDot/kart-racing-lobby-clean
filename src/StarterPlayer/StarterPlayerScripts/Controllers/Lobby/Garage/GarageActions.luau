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
local DataController = require(Controllers.DataController)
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
local S = require(script.Parent:WaitForChild("GarageState"))
local W = require(script.Parent:WaitForChild("GarageWidgets"))
local Telemetry = require(Controllers:WaitForChild("Shared"):WaitForChild("Telemetry"))

local GarageActions = {}

-- The channels a preview is allowed to drive. Shared by play and stopPreview so a teardown snaps back
-- exactly what a preview could have moved — a stop that misses a channel is how a stuck lens or a
-- tilted kart survives into browsing.
local function previewCtx(desc)
	return {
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
	if not AbilityPreviews.play(id, kart, previewCtx(desc)) then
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
				AbilityPreviews.showpiece(id, GarageFocus.kart(), { setIdle = GarageShowroom.setIdleOffset })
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

-- Both remotes validate ownership and persist EquippedKart; they differ in where the live kart comes
-- back. KartEquipRequest respawns on the lobby pads, which would throw a training player out of the
-- area they opened the garage from, so training equips go through TrainingSwitchKart instead — it
-- respawns on the training floor, ready for when the garage closes.
local function equipRemote(): string
	return if PlayerState.isTraining() then "TrainingSwitchKart" else "KartEquipRequest"
end

function GarageActions.onAction()
	if S.mode == "abilities" and S.subMode == "abilitySkins" then
		AbilitySkins.equip(S.currentAbility()) -- equip only; PREVIEW is its own button
		return
	end
	if S.mode == "abilities" then
		local id = S.currentAbility()
		if not id then
			return
		end
		if Data.ownedAbilitySet()[id] then
			GarageActions.previewAbilityLocal(id, true) -- owned → preview the effect
		else
			local price = AbilityShopConfig.Prices[id] or AbilityShopConfig.DefaultPrice
			if Data.coins() >= price then
				Network:FireServer("AbilityBuyRequest", id)
				GarageAudio.bought()
			end
		end
		return
	end
	-- On the PAINT/SKINS sub-tabs, a focused locked skin owns the BUY button: spend currency to unlock
	-- it (global unlock), mirroring the kart/ability buy. Equipping stays a separate tap on the tile.
	if S.subMode == "paint" and S.selectedSkin ~= "Default" and not Data.ownsSkin(S.selectedSkin) then
		local s = KartShopConfig.skinById(S.selectedSkin)
		if s and Data.coins() >= s.Price then
			Network:FireServer("KartSkinBuyRequest", S.selectedSkin)
			GarageAudio.bought()
		end
		return
	elseif S.subMode == "skins" and S.selectedModelSkin ~= "Default" and not Data.ownsModelSkin(S.selectedModelSkin) then
		local d = S.currentKart()
		local s = d and KartSkinConfig.skinById(d.Id, S.selectedModelSkin)
		if s and Data.coins() >= s.Price then
			Network:FireServer("KartModelSkinBuyRequest", d.Id, S.selectedModelSkin)
			GarageAudio.bought()
		end
		return
	end
	local desc = S.currentKart()
	if not desc then
		return
	end
	local kartId = desc.Id
	local owned = Data.ownedKartSet()[kartId] == true
	if not owned then
		if Data.coins() >= (KartShopConfig.priceOf(kartId) or math.huge) then
			Network:FireServer("KartBuyRequest", kartId)
			GarageAudio.bought()
		end
	elseif DataController:Get("EquippedKart") ~= kartId then
		Network:FireServer(equipRemote(), kartId)
		GarageAudio.equipped(desc.Rarity)
	end
end

-- Paint (colour) and model-skin (full model) both preview on the podium and equip if owned. The
-- cells are cloned from the shared CarTemplate in buildPaintTiles/buildSkinTiles (same strip as karts).
function GarageActions.selectPaint(kartId: string, skinId: string, ownedKart: boolean, owned: boolean)
	Telemetry.step("Garage", "SkinPreviewed", { kartId = kartId, skinId = skinId })
	if owned and ownedKart then
		-- Owned: equip, and re-tapping the equipped paint takes it back OFF (Default). One per kart.
		local target = if skinId ~= "Default" and Data.equippedSkinOf(kartId) == skinId then "Default" else skinId
		S.selectedSkin = target
		GarageFocus.replaceSkin(target)
		GarageShowroom.applyFocusVisibility()
		Network:FireServer("KartSkinEquipRequest", kartId, target)
	else
		-- Locked (or kart not owned): just preview + focus it so the right panel offers BUY.
		S.selectedSkin = skinId
		GarageFocus.replaceSkin(skinId)
		GarageShowroom.applyFocusVisibility()
	end
	GarageRefresh.refresh()
end

function GarageActions.selectModelSkin(kartId: string, skinId: string, ownedKart: boolean, owned: boolean)
	Telemetry.step("Garage", "SkinPreviewed", { kartId = kartId, skinId = skinId })
	if owned and ownedKart then
		-- Owned: equip, and re-tapping the equipped skin dequips it back to the kart's own model.
		local target = if skinId ~= "Default" and Data.equippedModelSkinOf(kartId) == skinId then "Default" else skinId
		S.selectedModelSkin = target
		GarageFocus.replaceModelSkin(target)
		GarageShowroom.applyFocusVisibility()
		Network:FireServer("KartModelSkinEquipRequest", kartId, target)
	else
		-- Locked: preview the model swap + focus it so the right panel offers BUY.
		S.selectedModelSkin = skinId
		GarageFocus.replaceModelSkin(skinId)
		GarageShowroom.applyFocusVisibility()
	end
	GarageRefresh.refresh()
end

return GarageActions
