--!nonstrict
--@title: GarageFocus
--[[@description:
	Thin glue between the garage's focused index and the 3D scene: hero-shot framing for a pad,
	re-placing the focused kart on a new paint / model skin, and the enter / move / exit camera moves.
	Lives beside GarageShowroom (which owns the pads) rather than inside it, so the scene stays
	independent of the HUD's notion of "focused".
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AbilityPreviews = require(script:FindFirstAncestor("Controllers"):WaitForChild("Shared"):WaitForChild("AbilityPreviews"))
local KartShopConfig = require(ReplicatedStorage.Config.KartShopConfig)
local Cfg = require(script.Parent:WaitForChild("KartShowcaseConfig"))
local GarageCamera = require(script.Parent:WaitForChild("GarageCamera"))
local GarageShowroom = require(script.Parent:WaitForChild("GarageShowroom"))
local S = require(script.Parent:WaitForChild("GarageState"))
local Data = require(script.Parent:WaitForChild("GarageData"))

type Pad = S.Pad

local GarageFocus = {}

function GarageFocus.pad(): Pad?
	return GarageShowroom.pad(S.index)
end

function GarageFocus.kart(): Model?
	return GarageShowroom.kart(S.index)
end

-- Distance multiplier from the footprint of the kart ACTUALLY on the pad — measured off the placed
-- model, so a model skin that's a different size re-frames without knowing skin ids. Length dominates
-- a 3/4 shot, so this is the XZ diagonal, not the full 3D one. 1.0 (no change) until a kart is placed.
function GarageFocus.padFit(pad: Pad): number
	local kart = pad.kart
	if not kart or not kart.Parent then
		return 1
	end
	local _, size = kart:GetBoundingBox()
	local footprint = Vector3.new(size.X, 0, size.Z).Magnitude
	if footprint < 1e-3 then
		return 1
	end
	-- Damp toward 1.0 so the framing tracks size without matching it stud-for-stud.
	local raw = footprint / Cfg.CAM_FIT_REFERENCE
	return math.clamp(1 + (raw - 1) * Cfg.CAM_FIT_STRENGTH, Cfg.CAM_FIT_MIN, Cfg.CAM_FIT_MAX)
end

-- Hero-shot CFrame for a pad at the active stage's distance: browse pulls back, customise moves in.
function GarageFocus.padCamCF(pad: Pad, closeUp: boolean): CFrame
	local fit = GarageFocus.padFit(pad)
	-- Hand the same fit to the camera so ability-preview lens moves scale too (cam.push/pull/kick
	-- are authored in absolute studs). Done here because EVERY re-frame path goes through padCamCF,
	-- so the two can't drift apart.
	GarageCamera.setFit(fit)
	local back = (pad.back + (if closeUp then Cfg.CUSTOMISE_ADD else Cfg.OVERVIEW_ADD)) * fit
	return GarageCamera.podiumCamera(pad.center, pad.outward, back)
end

-- A PAINT is a recolour of the model already standing there, so it is applied in place. It used to
-- destroy and re-place the kart, which detached the driver and re-seated them — and re-seating reloads
-- the idle clip, so every step along the paint strip snapped the animation back to frame 0. That
-- restart is what read as the character glitching.
function GarageFocus.replaceSkin(skinId: string)
	local pad = GarageFocus.pad()
	if not (pad and pad.kart) then
		return
	end
	local desc = S.currentKart()
	local kartId = desc and desc.Id
	-- Crossing the LOCK boundary needs a rebuild, not a recolour: the locked look is baked in at
	-- placement (parts flattened, decals stripped, SurfaceAppearance destroyed), so it can neither be
	-- painted on nor painted off. Owned paint to owned paint stays in place, which is what keeps the
	-- driver's idle from restarting on every step along the strip.
	if kartId then
		local wantLocked = GarageShowroom.lockedFor(kartId, skinId, S.selectedModelSkin)
		if wantLocked ~= (pad.kart:GetAttribute("GarageLocked") == true) then
			GarageShowroom.detachDriver()
			pad.kart:Destroy()
			pad.kart, pad.baseHalfHeight = GarageShowroom.placeKart(kartId, pad, skinId, S.selectedModelSkin)
			return
		end
	end
	KartShopConfig.applySkin(pad.kart, skinId)
end

-- A model skin swaps the whole body, so the footprint changes and the hero shot has to re-frame —
-- glide there rather than cut, since the player is mid-browse. (Paint skins don't resize, so
-- replaceSkin above needs none of this.)
function GarageFocus.replaceModelSkin(modelSkinId: string)
	local pad = GarageFocus.pad()
	if not pad then
		return
	end
	if pad.kart then
		GarageShowroom.detachDriver()
		pad.kart:Destroy()
	end
	local desc = S.currentKart()
	pad.kart, pad.baseHalfHeight = GarageShowroom.placeKart(desc.Id, pad, S.selectedSkin, modelSkinId)
	-- The stand + its two fixtures follow the skin being shown, so stepping along the rail recolours
	-- the podium under the kart. Reverting a preview comes back through here too (resyncSkinPreview).
	GarageShowroom.applyRarity(pad, desc.Id, modelSkinId, desc.Rarity or "Common")
	pad.camCF = GarageFocus.padCamCF(pad, S.card.stage == "customise")
	GarageCamera.moveTo(pad.camCF)
end

-- The camera move is the whole point of opening the garage, so a padless index must not be a silent
-- no-op: that leaves the HUD floating over the untouched lobby camera with nothing in the log. Only
-- reachable if the ring came up short, so re-point the focus at a podium that actually exists.
local function cameraPad(): Pad?
	local pad = GarageFocus.pad()
	if pad then
		return pad
	end
	local i = GarageShowroom.firstPadIndex()
	if not i then
		warn("[KartShowcase] camera move with no podiums resolved")
		return nil
	end
	warn(`[KartShowcase] kart {S.index} has no podium; focusing {i}`)
	S.index = i
	return GarageShowroom.pad(i)
end

function GarageFocus.enterRoom()
	local pad = cameraPad()
	if pad then
		GarageCamera.enter(pad.camCF)
	end
end

function GarageFocus.moveCamera()
	local pad = cameraPad()
	if pad then
		GarageCamera.moveTo(pad.camCF)
	end
end

function GarageFocus.exitRoom()
	GarageCamera.exit()
	AbilityPreviews.clearShowpiece() -- the podium karts persist between visits; the worn gear must not
end

return GarageFocus
