--!nonstrict
--@title: PrizeModel
--[[@description:
	What a reward looks like in THREE DIMENSIONS — the thing the prize wheel hands you instead of a
	picture of one. A kart or a kart skin comes back as the body you will drive, an ability SKIN as the
	prop it bolts to your kart, a paint as a can of itself, Volts as the bolt off the track. An ability
	itself — and anything the game has no model for — comes back as a struck coin wearing its icon.

	Everything comes back ready to hang in front of a camera: anchored, silent, uncollidable, scaled to
	fit inside a sphere of diameter `span` however it is turned, and pivoted on its own visual centre
	with the side you should be looking at along the pivot's +Z — which is where the camera is when the
	pivot is placed with no rotation.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local AbilityConfigs = Import("Scripts/Abilities")
local Assets = Import("Scripts/Abilities/Util/Assets")
local AbilitySkinConfig = Import("Config/AbilitySkinConfig")
local KartConfigs = Import("Scripts/Kart/Config/KartConfigs")
local KartShopConfig = Import("Config/KartShopConfig")
local KartSkinConfig = Import("Config/KartSkinConfig")
local AbilityIcon = Import("AbilityIcon")
local IconBadge = Import("IconBadge")

local PrizeModel = {}

-- How the piece should be PRESENTED once it is out. `spin` is degrees/second about the vertical
-- (0 = it sways instead, for something flat that reads as nothing edge-on) and `yaw` the resting angle
-- off head-on. `pitch` tips the near end DOWN, so the piece is seen from above — positive is the whole
-- point on a kart, whose roof, bonnet and livery are the sides worth showing; negative would put the
-- player under it looking at its floor.
export type Hint = { spin: number, yaw: number, pitch: number }

local KART_HINT: Hint = { spin = 26, yaw = 34, pitch = 20 }
local PROP_HINT: Hint = { spin = 52, yaw = 20, pitch = 16 }
local UPRIGHT_HINT: Hint = { spin = 64, yaw = 0, pitch = 8 }
local FLAT_HINT: Hint = { spin = 0, yaw = 0, pitch = 0 }

local COIN_FACE = 6 -- studs across, before the fit; only the RATIO to its thickness survives
local COIN_THICK = 0.14

local function wrap(inst: Instance): Model
	if inst:IsA("Model") then
		return inst
	end
	local model = Instance.new("Model")
	model.Name = inst.Name
	inst.Parent = model
	return model
end

local function sanitize(model: Model)
	for _, d in model:GetDescendants() do
		-- Sound above all: a kart template carries EngineAudio's looped beds, and a prize is a prop.
		if d:IsA("Script") or d:IsA("LocalScript") or d:IsA("ModuleScript") or d:IsA("Humanoid")
			or d:IsA("Sound") or d:IsA("SelectionBox") or d:IsA("BillboardGui")
		then
			d:Destroy()
		elseif d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
			d.CastShadow = false
		end
	end
end

local CORNERS = {
	Vector3.new(1, 1, 1), Vector3.new(1, 1, -1), Vector3.new(1, -1, 1), Vector3.new(1, -1, -1),
	Vector3.new(-1, 1, 1), Vector3.new(-1, 1, -1), Vector3.new(-1, -1, 1), Vector3.new(-1, -1, -1),
}

-- The box the player can actually SEE, in the model's own pivot frame. An authored pack is mostly
-- SCAFFOLDING — emitter hosts, a mount root, an invisible collider the effect is sized against — and
-- measuring that gets the visible art wrong twice over: the Voidpull magnet's scaffolding is 53 studs
-- across while its ring is 7, so fitted to the whole box the ring lands a fraction of a stud wide, and
-- centred on it the ring hangs off to one side. Nothing visible (an all-emitter pack) falls back to
-- the real box, which is all there is to go on.
local function visibleBox(model: Model): (Vector3, number)
	local pivot = model:GetPivot()
	local min: Vector3?, max: Vector3? = nil, nil
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") and d.Transparency < 1 then
			local rel = pivot:ToObjectSpace(d.CFrame)
			local half = d.Size * 0.5
			for _, corner in CORNERS do
				local at = rel * (half * corner)
				min = if min then min:Min(at) else at
				max = if max then max:Max(at) else at
			end
		end
	end
	if not (min and max) then
		local cf, size = model:GetBoundingBox()
		return cf.Position, size.Magnitude
	end
	return (pivot * ((min + max) * 0.5)), (max - min).Magnitude
end

-- `span` is the diameter of the SPHERE the piece has to fit inside, not its longest side. A prize is
-- presented turning, and a prize framed by its longest side swings its corners out past wherever that
-- side was measured — a cube-ish prop (the Mothership) then leaves the bottom of the screen halfway
-- through its turn. Bound the sphere and no orientation can be bigger than any other.
local function fit(model: Model, span: number)
	local _, across = visibleBox(model)
	if across > 1e-3 and span > 0 then
		model:ScaleTo(model:GetScale() * (span / across))
	end
end

-- Anchored, sized and centred, with `front` (a world direction, horizontal part only) turned to face
-- the camera. PrimaryPart is cleared so the pose is driven by the pivot we set here and not by
-- whatever part the artist happened to leave nominated.
local function finish(inst: Instance, span: number, front: Vector3?): Model
	local model = wrap(inst)
	sanitize(model)
	model.PrimaryPart = nil

	local flat = if front then Vector3.new(front.X, 0, front.Z) else nil
	local rot = if flat and flat.Magnitude > 1e-3
		-- lookAt's LookVector is -Z, so aiming it AWAY from the front puts the front on +Z.
		then CFrame.lookAt(Vector3.zero, -flat.Unit).Rotation
		else CFrame.identity
	-- Posed BEFORE it is fitted, and centred again after. The box is measured in the PIVOT's frame,
	-- so a model whose authored pivot is turned (several of the ability skins) is measured across a
	-- different side than the one it will be presented on, and comes out of the fit oversized.
	model.WorldPivot = CFrame.new((visibleBox(model))) * rot
	fit(model, span)
	model.WorldPivot = CFrame.new((visibleBox(model))) * rot
	return model
end

-- ── per kind ────────────────────────────────────────────────────────────────

local function kartTemplate(kartId: string, modelSkinId: string?): Model?
	local folder = ReplicatedStorage:FindFirstChild("KartTemplates")
	if not folder then
		return nil
	end
	local tmpl = KartSkinConfig.findTemplate(folder, KartSkinConfig.modelFor(kartId, modelSkinId))
		or KartSkinConfig.findTemplate(folder, kartId)
	return tmpl and tmpl:Clone()
end

-- The kart's TRUE forward is -Body.RightVector (local -X), the same reference the game drives it by,
-- so the prize turns the way you'll actually see it on the track.
local function kartFront(model: Model): Vector3?
	local body = model:FindFirstChild("Body", true)
	return if body and body:IsA("BasePart") then -(body :: BasePart).CFrame.RightVector else nil
end

local function template(name: string): Model?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local templates = assets and assets:FindFirstChild("Templates")
	local tmpl = templates and templates:FindFirstChild(name)
	return if tmpl and tmpl:IsA("Model") then tmpl:Clone() else nil
end

-- Resolved off the LIVE folder rather than through Assets.get: that door tags its clone for the
-- ability sweep, and a sweep firing mid-reveal would take the prize with it.
local function assetClone(abilityId: string, path: string, skinId: string?): Instance?
	local dir, leaf = string.match(path, "^(.*)/([^/]+)$")
	if not dir then
		dir, leaf = "", path
	end
	local folder = Assets.getFolder(abilityId, dir, skinId)
	local found = folder and folder:FindFirstChild(leaf)
	if not found and skinId then
		folder = Assets.getFolder(abilityId, dir)
		found = folder and folder:FindFirstChild(leaf)
	end
	return found and found:Clone()
end

local function firstModelIn(folder: Instance?): Instance?
	if not folder then
		return nil
	end
	for _, child in folder:GetChildren() do
		if child:IsA("Model") or child:IsA("BasePart") then
			return child:Clone()
		end
		-- One level of grouping (NitroBoost keeps its flame sets in Models/<scheme>).
		if child:IsA("Folder") then
			local nested = firstModelIn(child)
			if nested then
				return nested
			end
		end
	end
	return nil
end

-- The prop the ability puts on your kart. `ShowPiece.asset` is the garage podium's answer to the same
-- question, so a prize and a podium never disagree about what an ability looks like.
--
-- `Models/Held` next, for a podium piece that BUILDS itself and so names no asset (SlimeThrow, whose
-- driver cocks back with the gob in hand): what the driver holds is the object you would hand someone.
-- The first model in the pack is the last resort, and only that -- it is as likely to be a
-- projectile's collision root, which is how the Tomato used to be handed over as a translucent ball.
local function abilityProp(abilityId: string, skinId: string?): Instance?
	local desc = AbilityConfigs.get(abilityId)
	local piece = desc and (desc :: any).ShowPiece
	if type(piece) == "table" and type(piece.asset) == "string" then
		local prop = assetClone(abilityId, piece.asset, skinId)
		if prop then
			return prop
		end
	end
	return assetClone(abilityId, "Models/Held", skinId) or firstModelIn(Assets.getFolder(abilityId, "Models", skinId))
end

-- A tier-coloured medal with the reward's icon struck on both faces, so it reads from either side as
-- it turns. Every ABILITY comes back as one of these on purpose — half of them have no prop at all,
-- and an ability is a capability rather than an object: its icon is how the game names it on the
-- hotbar, in the shop and on every card, so it is what the player already recognises.
local function coin(icon: string?, emoji: string, accent: Color3): Model
	local model = Instance.new("Model")
	model.Name = "PrizeCoin"

	local rim = Instance.new("Part")
	rim.Name = "Rim"
	rim.Shape = Enum.PartType.Cylinder
	rim.Size = Vector3.new(COIN_FACE * COIN_THICK * 0.6, COIN_FACE * 1.1, COIN_FACE * 1.1)
	rim.Color = accent:Lerp(Color3.new(1, 1, 1), 0.45)
	rim.Material = Enum.Material.Neon
	-- A cylinder's faces are on its own X axis; turned a quarter so the face looks along +Z, which is
	-- the side `finish` points at the camera.
	rim.CFrame = CFrame.Angles(0, -math.pi / 2, 0)
	rim.Parent = model

	local disc = Instance.new("Part")
	disc.Name = "Face"
	disc.Shape = Enum.PartType.Cylinder
	disc.Size = Vector3.new(COIN_FACE * COIN_THICK, COIN_FACE, COIN_FACE)
	disc.Color = accent
	disc.Material = Enum.Material.Metal
	disc.CFrame = rim.CFrame
	disc.Parent = model

	for _, face in { Enum.NormalId.Right, Enum.NormalId.Left } do
		local gui = Instance.new("SurfaceGui")
		gui.Name = "Face" .. face.Name
		gui.Face = face
		gui.LightInfluence = 0
		gui.PixelsPerStud = 140
		gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
		gui.Parent = disc
		local label = Instance.new("TextLabel")
		label.Name = "Icon"
		label.BackgroundTransparency = 1
		label.AnchorPoint = Vector2.new(0.5, 0.5)
		label.Position = UDim2.fromScale(0.5, 0.5)
		label.Size = UDim2.fromScale(0.66, 0.66)
		label.Font = Enum.Font.GothamBold
		label.Text = ""
		label.TextScaled = true
		label.TextColor3 = Color3.new(1, 1, 1)
		label.Parent = gui
		IconBadge.apply(label, icon, emoji)
	end
	return model
end

-- ── the door ────────────────────────────────────────────────────────────────

-- The reward's own art, where a config has any. CatalogKinds.look answers this too, but its icon is
-- one emoji per KIND — fine for a toast, far too vague for the face of a medal.
function PrizeModel.icon(reward): string?
	if reward.kind == "Karts" then
		local desc = KartConfigs.descriptorOf(reward.id)
		return desc and desc.Image
	elseif reward.kind == "Abilities" then
		return AbilityIcon.image(reward.id)
	elseif reward.kind == "ModelSkins" then
		local skin = KartSkinConfig.findSkin(reward.id)
		return skin and skin.Icon
	elseif reward.kind == "AbilitySkins" then
		local skin, abilityId = AbilitySkinConfig.findSkin(reward.id)
		return (skin and skin.Icon) or AbilityIcon.image(abilityId)
	end
	return nil
end

-- The ability whose authored VFX stands in for a prize that has no prop, and the skin to resolve it
-- through. Only ever consulted for a reward that came back as a coin: an ability is a capability
-- rather than an object, and for the ones that are PURELY an effect (BlackHole, the Tornado skin over
-- it) the medal is the only thing the reveal has to show. Nil for anything you can hold.
function PrizeModel.effect(reward): (string?, string?)
	if reward.kind == "Abilities" then
		return reward.id, nil
	elseif reward.kind == "AbilitySkins" then
		local _, abilityId = AbilitySkinConfig.findSkin(reward.id)
		return abilityId, reward.id
	end
	return nil, nil
end

-- `reward` is a CatalogKinds.Reward; `look` its CatalogKinds.look. Never nil: a kind with no art of
-- its own still comes back as a coin, so the reveal always has something to open onto. The third
-- return says it IS that coin, which is what tells the caller to play the reward's effect instead.
function PrizeModel.build(reward, look, accent: Color3, span: number): (Model, Hint, boolean)
	local kind = reward.kind
	local prize: Instance? = nil
	local hint: Hint = PROP_HINT
	local kart = false

	if kind == "Karts" then
		prize = kartTemplate(reward.id, nil)
		hint, kart = KART_HINT, true
	elseif kind == "ModelSkins" then
		local skin, kartId = KartSkinConfig.findSkin(reward.id)
		if skin and kartId then
			prize = kartTemplate(kartId, reward.id)
			hint, kart = KART_HINT, true
		end
	elseif kind == "Paints" then
		-- A paint IS a colour, and a kart wearing one would read as having won the kart. The can it
		-- came out of says "paint" and nothing else — dressed in the wrap it is selling, exactly as
		-- the garage's own cans are.
		local can = template("SprayCan")
		if can then
			KartShopConfig.dressSprayCan(can, reward.id)
			prize = can
			hint = UPRIGHT_HINT
		end
	elseif kind == "AbilitySkins" then
		local _, abilityId = AbilitySkinConfig.findSkin(reward.id)
		if abilityId then
			prize = abilityProp(abilityId, reward.id)
		end
	elseif kind == "Volts" then
		prize = template("VoltVfx") or template("VoltPickup")
		hint = UPRIGHT_HINT
	end

	local front = if kart and prize and prize:IsA("Model") then kartFront(prize :: Model) else nil
	local plain = prize == nil
	if plain then
		prize = coin(PrizeModel.icon(reward), look.icon, accent)
		hint = FLAT_HINT
	end
	return finish(prize :: Instance, span, front), hint, plain
end

-- ── the tease ───────────────────────────────────────────────────────────────

local BLACK = Color3.new(0, 0, 0)

-- Black the prize out while it is still shut inside the wheel, so what shows through the widening
-- seam is a SHAPE and not the answer. Returns the undo, which is what the burst plays under its flash.
--
-- Colour alone is not enough: a SurfaceAppearance outranks it, a decal carries its own art, and an
-- emitter would keep glowing in full colour through the silhouette. All of it is put back — this is a
-- clone, but it is the clone the player is about to be shown.
function PrizeModel.silhouette(model: Model): () -> ()
	local undo: { () -> () } = {}
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			local part, color, material, variant, reflectance = d, d.Color, d.Material, d.MaterialVariant, d.Reflectance
			part.Color = BLACK
			part.Material = Enum.Material.SmoothPlastic
			part.MaterialVariant = ""
			part.Reflectance = 0
			table.insert(undo, function()
				part.Color = color
				part.Material = material
				part.MaterialVariant = variant
				part.Reflectance = reflectance
			end)
		elseif d:IsA("Decal") or d:IsA("Texture") then
			local decal, was = d, d.Transparency
			decal.Transparency = 1
			table.insert(undo, function()
				decal.Transparency = was
			end)
		elseif d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Beam") or d:IsA("Light") or d:IsA("Highlight") then
			local fx, was = d, (d :: any).Enabled
			;(fx :: any).Enabled = false
			table.insert(undo, function()
				(fx :: any).Enabled = was
			end)
		elseif d:IsA("SurfaceAppearance") then
			local look, parent = d, d.Parent
			look.Parent = nil
			table.insert(undo, function()
				look.Parent = parent
			end)
		end
	end
	return function()
		for _, fn in undo do
			fn()
		end
		table.clear(undo)
	end
end

return PrizeModel
