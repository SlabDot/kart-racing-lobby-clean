--@title: KartSkinConfig
--[[@description:
	Per-kart model-swap SKINS for the garage. A skin swaps the kart's DISPLAYED model for a different
	KartTemplates model while keeping the kart's own stats/gameplay — purely cosmetic. Distinct from
	KartShopConfig "paint" (a colour recolour that stacks on top). "Default" (no equipped skin) = the
	kart's own template. Skins are owned globally and equipped per kart. Used by KartShowcaseController
	(preview + UI), KartShopService (validation), and KartService spawn (shows the skin model while racing).

	Adding a skin: author the model, name it exactly `<kartId>_<SkinId suffix>`, drop it in KartTemplates
	alongside the base karts, and add one row here. Nothing else is keyed off the model.
]]

local PriceConfig = require(script.Parent.PriceConfig)
-- Safe to require: ShopConfig is a leaf, it pulls in nothing of its own.
local ShopConfig = require(script.Parent.ShopConfig)
local RoleConfig = require(script.Parent.RoleConfig)

local KartSkinConfig = {}

-- Where a skin comes from. Drives the "Obtained from" line in the garage/crate UI.
-- Garage = buyable for Price; Crate = drop-only (Price is ignored, never listed for sale);
-- Gamepass = handed over by a ShopConfig.Gamepasses row's `grant`, so it must stay unpriced —
-- a Volts price would make the garage's buy remote a second, cheaper door onto a Robux pass.
export type Source = "Garage" | "Crate" | "Gamepass"

export type KartSkin = {
	Id: string,
	Name: string,
	Description: string?, -- flavour line for the garage card; falls back to the base kart's
	Icon: string?, -- "rbxassetid://..." for the garage tile; nil = the tile template's own art
	Rarity: string, -- RarityConfig tier (drives the badge colour)
	Price: number, -- Volts; 0 = not purchasable (Crate skins)
	Model: string, -- KartTemplates child to display instead of the kart's own model
	Source: Source,
	-- The ShopConfig.Gamepasses row that hands a Source == "Gamepass" skin over. Neither buy button
	-- can offer such a skin (no Volts price, no developer product), so the garage names the pass on
	-- the locked card instead of showing a card with nothing on it.
	Gamepass: string?,
	-- Engine voice for this skin, overriding the base kart's while it's equipped. Keys are
	-- KartConfigs.Sounds roles (EngineIdle / EngineDrive / EngineReverse / BoostPop / AmbientLoop);
	-- values are SoundLibrary names, by convention "<SkinId> <Role>". Anything omitted falls through
	-- to the kart's own sound, and a skin with no Sounds at all just sounds like its kart.
	-- Swapped in by KartConfigs.resolveForModel — see SoundManifest's PER-SKIN section.
	Sounds: { [string]: string }?,
	-- Geometry lies, for a model whose bodywork is not its silhouette. Both default to the measured
	-- bounding box and only ever grow it; every skin but the skateboard leaves them nil.
	-- CameraHalfHeight: what KartCamera frames against, so a rider-height model isn't shot from
	-- deck level. HitboxHeight: the wall probe's height, which is what caps Wallcast's step-climb
	-- band -- a flat model otherwise clears nothing and a kerb lip reads as a wall.
	-- Deliberately here and not model attributes: attributes on place-only KartTemplates models do
	-- not live in src, and a value the game depends on should.
	CameraHalfHeight: number?,
	HitboxHeight: number?,
	-- Multiplies the wheel roll rate. Roll is speed/radius, which is honest but unwatchable on a tiny
	-- wheel -- the skateboard's is 0.22 studs against a kart's 1.34, so it strobes. Cosmetic only.
	WheelSpinScale: number?,
	-- Extra studs the camera's aim point is dropped, on top of the shared LOOK_DOWN_OFFSET. Tilts
	-- the view down onto the rider rather than out level with them.
	CameraLookDown: number?,
	-- Studs added to the camera's distance and height AFTER the size reframe, so they read as
	-- authored offsets rather than being scaled away on a small model.
	CameraDistBonus: number?,
	CameraHeightBonus: number?,
	-- Multiplies the camera's vertical follow tau; < 1 tracks altitude harder. The shared taus are
	-- tuned for a kart that meets ramps nose-first, and a board that rockets up one leaves the lens
	-- behind in Y. 1 = untouched.
	CameraYTauScale: number?,
	-- Multiplies the touchdown dip. It is a fixed drop per landing, which reads as weight on a kart
	-- that lands occasionally and as a twitch on something that hops every few seconds. 1 = shared.
	CameraLandDipScale: number?,
	-- Cockpit lens FOV, PINNED in first person. See KartConfigs.PerKart.FirstPersonFov -- an
	-- enclosed skin (a van body over an open kart) wants it where its base kart does not.
	FirstPersonFov: number?,
	-- Per-skin DRIVING overrides, merged over the base kart's stats by KartConfigs.resolveForModel.
	-- Deliberately rare: a skin is normally cosmetic (docs/skins.md says so), and every entry here is
	-- a skin that plays differently from the kart it sits on — which the garage card does not
	-- advertise. Any Stats field is valid except identity (Id/Name/Sounds), which the merge refuses.
	Play: { [string]: any }?,
	-- PERSONAL skin. The UserIds that START with it, and the only players it can be WON from:
	-- the sole way anyone else gets one is to beat an owner in a 1v1 while they are driving it
	-- (KartWager, settled from Match's payout). Winning does not take it off the owner, and a
	-- winner is not themselves a target -- every copy in circulation traces back to beating a
	-- listed owner in person, so the kart can't spread on its own.
	-- Never sold, never dropped, never handed out by a dev top-up.
	-- Deliberately NOT AdminAuth: that returns true for everyone in Studio, and these are personal.
	Owners: { number }?,
	-- Total copies that will EVER be sold, game-wide. The count lives in one cross-server DataStore
	-- key (Economy/LimitedStockService) rather than on the shelf clock, because this is the one kind
	-- of scarcity a server hop must not reset -- every other shelf in this game runs on TIME (see
	-- KartStockConfig). Set it and the shop refuses a prompt once they are gone; unset means
	-- unlimited, which is every other skin.
	Limited: number?,
}

-- Staff at Manager+ (the AdminAuth bar), for a personal skin the whole admin team tests on.
local function withAdmins(ids: { number }): { number }
	local out = table.clone(ids)
	for userId, role in RoleConfig.Staff do
		if RoleConfig.rank(role) >= RoleConfig.rank("Manager") and not table.find(out, userId) then
			table.insert(out, userId)
		end
	end
	return out
end

-- [kartId] = skins offered on that kart. Ids must be globally unique (ownership is global).
-- Convention: Id == Model == "<kartId>_<Name with no spaces>". Keeping the three equal means a skin
-- is one row here plus one correctly-named model — no cross-referencing table to keep in sync.
local SKINS: { [string]: { KartSkin } } = {
	Kart1 = {
		{
			Id = "Kart1_HoverKart",
			Name = "HoverKart",
			Description = "Flies instead of using traditional wheels.",
			Icon = "rbxassetid://138498861700121",
			Rarity = "Mythic",
			Price = 0,
			Model = "Kart1_HoverKart",
			Source = "Crate",
			-- Electric hover voice + a levitation hum the base ATV has no equivalent for.
			Sounds = {
				EngineIdle = "Kart1_HoverKart EngineIdle",
				EngineDrive = "Kart1_HoverKart EngineDrive",
				EngineReverse = "Kart1_HoverKart EngineReverse",
				AmbientLoop = "Kart1_HoverKart AmbientLoop",
			},
		},
	},
	Kart2 = {
		{
			Id = "Kart2_Voltquad",
			Name = "Voltquad",
			Description = "An electric quad with lightning running through every wheel.",
			Icon = "rbxassetid://108263167417149",
			Rarity = "Epic",
			Price = 0,
			Model = "Kart2_Voltquad",
			Source = "Crate",
		},
	},
	Kart3 = {
		{ Id = "Kart3_Ambulance", Name = "Ambulance", Rarity = "Epic", Price = 0, Icon = "rbxassetid://105240385939093", Model = "Kart3_Ambulance", Source = "Crate",
			Description = "Emergency livery. Nobody is being rescued.",
			-- The siren is the AmbientLoop the base Kart3 leaves commented out.
			Sounds = {
				EngineIdle = "Kart3_Ambulance EngineIdle",
				EngineDrive = "Kart3_Ambulance EngineDrive",
				EngineReverse = "Kart3_Ambulance EngineReverse",
				BoostPop = "Kart3_Ambulance BoostPop",
				AmbientLoop = "Kart3_Ambulance AmbientLoop",
			} },
	},
	Kart4 = {
		{ Id = "Kart4_ApexGT", Name = "Apex GT", Icon = "rbxassetid://131776729759161", Rarity = "Epic", Price = 0, Model = "Kart4_ApexGT", Source = "Crate",
			Description = "Low, wide and built for the apex it's named after." },
		-- Id/Model keep the BananaDenis spelling; the displayed Name is deliberately just "denis".
		{ Id = "Kart4_BananaDenis", Name = "denis", Icon = "rbxassetid://114109973887695", Rarity = "Legendary", Price = 0, Model = "Kart4_BananaDenis", Source = "Garage",
			Description = "A banana on four wheels. Ripens at speed, bruises on contact.",
			Sounds = {
				EngineIdle = "Kart4_BananaDenis EngineIdle",
				EngineDrive = "Kart4_BananaDenis EngineDrive",
				EngineReverse = "Kart4_BananaDenis EngineReverse",
				BoostPop = "Kart4_BananaDenis BoostPop",
			} },
		-- Id/Model/sounds keep the Kart6 spelling from before it moved here; ownership keys off the Id.
		{ Id = "Kart6_Cheese", Name = "The Cheeser", Icon = "rbxassetid://140564893757189", Rarity = "Admin", Price = 0, Model = "Kart6_Cheese", Source = "Crate",
			Description = "Cruz's worst nightmare, now on four wheels.",
			Owners = withAdmins({ 42306452 }), -- cruzz; admins until testing is done
			Sounds = {
				EngineIdle = "Kart6_Cheese EngineIdle",
				EngineDrive = "Kart6_Cheese EngineDrive",
				EngineReverse = "Kart6_Cheese EngineReverse",
				BoostPop = "Kart6_Cheese BoostPop",
			} },
	},
	Kart5 = {
		{
			Id = "Kart5_HotShot",
			Name = "Hotshot",
			Description = "A fully upgraded Octane with a bold flame design and a louder, meaner engine sound",
			Icon = "rbxassetid://108330694027097",
			Rarity = "Legendary",
			Price = 0,
			Model = "Kart5_HotShot",
			Source = "Crate",
			Sounds = {
				EngineIdle = "Kart5_HotShot EngineIdle",
				EngineDrive = "Kart5_HotShot EngineDrive",
				EngineReverse = "Kart5_HotShot EngineReverse",
				BoostPop = "Kart5_HotShot BoostPop",
			},
		},
		{
			Id = "Kart5_Slime",
			Name = "Slime",
			Description = "A kart taken over by slime, covering almost every inch from front to back.",
			Icon = "rbxassetid://83045606152888",
			Rarity = "Epic",
			Price = 0,
			Model = "Kart5_Slime",
			Source = "Crate",
			Sounds = {
				EngineIdle = "Kart5_Slime EngineIdle",
				EngineDrive = "Kart5_Slime EngineDrive",
				EngineReverse = "Kart5_Slime EngineReverse",
				BoostPop = "Kart5_Slime BoostPop",
			},
		},
		{
			Id = "Kart5_VIP",
			Name = "VIP",
			Description = "A VIP ride with a full gold finish, custom interior, and details that make it stand out on the track.",
			Icon = "rbxassetid://78011833442354",
			Rarity = "Legendary",
			Price = 0,
			Model = "Kart5_VIP",
			Source = "Gamepass",
			Gamepass = "VIP",
			Sounds = {
				EngineIdle = "Kart5_VIP EngineIdle",
				EngineDrive = "Kart5_VIP EngineDrive",
				EngineReverse = "Kart5_VIP EngineReverse",
				BoostPop = "Kart5_VIP BoostPop",
			},
		},
	},
	Kart6 = {
		{ Id = "Kart6_Hypercar", Name = "Hypercar", Icon = "rbxassetid://78176430613994", Rarity = "Legendary", Price = 0, Model = "Kart6_Hypercar", Source = "Crate",
			Description = "A super fast hypercar with a low body, sharp design, and a powerful look." },
		{ Id = "Kart6_ArminSupercar", Name = "Armin's Supercar", Icon = "rbxassetid://131177199405283", Rarity = "Admin", Price = 0, Model = "Kart6_ArminSupercar", Source = "Crate",
			Description = "Don't hit Armin's kart... it has a temper. Only obtainable by defeating Armin in a race.",
			Owners = { 4859807019 }, -- Armin
			Sounds = {
				EngineIdle = "Kart6_ArminSupercar EngineIdle",
				EngineDrive = "Kart6_ArminSupercar EngineDrive",
				EngineReverse = "Kart6_ArminSupercar EngineReverse",
				BoostPop = "Kart6_ArminSupercar BoostPop",
			} },
		{ Id = "Kart6_ShadowDrifter", Name = "Shadow Drifter", Icon = "rbxassetid://117083349697370", Rarity = "Admin", Price = 0, Model = "Kart6_ShadowDrifter", Source = "Crate",
			Description = "Sunder's Drifter. Only obtainable by beating Sunder in a race.",
			Owners = { 5662903226 } }, -- sunder
	},
	Kart7 = {
		{
			Id = "Kart7_RoadHog",
			Name = "Road Hog",
			Description = "A big, powerful truck with a bold design, built to take over the track.",
			Icon = "rbxassetid://83114000488906",
			Rarity = "Rare",
			Price = 0,
			Model = "Kart7_RoadHog",
			Source = "Crate",
			Sounds = {
				EngineIdle = "Kart7_RoadHog EngineIdle",
				EngineDrive = "Kart7_RoadHog EngineDrive",
				EngineReverse = "Kart7_RoadHog EngineReverse",
				BoostPop = "Kart7_RoadHog BoostPop",
			},
		},
		-- The only finite thing in the game. Robux-only on purpose: a Volts price would let the shelf
		-- economy drain a supply that never comes back.
		{
			Id = "Kart7_AmethystTruck",
			Name = "Amethyst Truck",
			Description = "Purple and gold, and two hundred and fifty of them, ever.",
			Icon = "rbxassetid://131815311003145",
			Rarity = "Mythic",
			Price = 0,
			Model = "Kart7_AmethystTruck",
			Source = "Garage",
			Limited = 250,
			-- Borrowed from Road Hog rather than named "<SkinId> <Role>" like every other row here,
			-- and deliberately: the base Truck ships NO Sounds block, so a skin that stays quiet
			-- inherits the shared car engine. Road Hog's is the only truck voice authored, and this
			-- is the same truck. Give Kart7 its own and these four can go.
			Sounds = {
				EngineIdle = "Kart7_RoadHog EngineIdle",
				EngineDrive = "Kart7_RoadHog EngineDrive",
				EngineReverse = "Kart7_RoadHog EngineReverse",
				BoostPop = "Kart7_RoadHog BoostPop",
			},
		},
	},
}

-- Prices live in PriceConfig (one file for every purchasable) and are stamped on here, so the Price
-- written in each entry above is a placeholder the stamp overwrites.
for _, list in SKINS do
	PriceConfig.stampPrices("ModelSkins", list)
end

KartSkinConfig.Skins = SKINS

function KartSkinConfig.skinsFor(kartId: string): { KartSkin }
	return SKINS[kartId] or {}
end

function KartSkinConfig.skinById(kartId: string, skinId: string): KartSkin?
	for _, s in KartSkinConfig.skinsFor(kartId) do
		if s.Id == skinId then
			return s
		end
	end
	return nil
end

-- True if `modelName` is a kart used as a skin's swap model, so it must NOT show up as its own kart
-- in the showcase — it's cosmetic-only, reachable only via the skin.
function KartSkinConfig.isSkinModel(modelName: string): boolean
	for _, list in SKINS do
		for _, s in list do
			if s.Model == modelName then
				return true
			end
		end
	end
	return false
end

-- Find a skin by its (globally unique) id across every kart. Returns the skin + the kart it belongs to.
function KartSkinConfig.findSkin(skinId: string): (KartSkin?, string?)
	for kartId, list in SKINS do
		for _, s in list do
			if s.Id == skinId then
				return s, kartId
			end
		end
	end
	return nil, nil
end

function KartSkinConfig.isPersonal(skin: KartSkin): boolean
	return skin.Owners ~= nil
end

-- How many copies of this skin exist in total, or nil for the unlimited ones. Both halves of the
-- supply gate ask this, so a skin becomes limited by gaining one field and nothing else.
function KartSkinConfig.limitOf(skinId: string): number?
	local skin = KartSkinConfig.findSkin(skinId)
	return if skin then skin.Limited else nil
end

-- Every limited skin id, for the service that publishes their remaining counts.
function KartSkinConfig.limitedIds(): { string }
	local out: { string } = {}
	for _, list in SKINS do
		for _, s in list do
			if s.Limited then
				table.insert(out, s.Id)
			end
		end
	end
	table.sort(out)
	return out
end

-- True for a skin this player is BORN with — no Owners list (public), or their id on it. This is the
-- predicate for "may be granted freely": the starter grant, the KartDevMode top-up and /unlock all
-- read it, so none of them can hand a dev's kart to anyone else. It is NOT "may equip" — a duel
-- winner is false here and still owns the skin. Ownership lives in the profile; ask
-- KartShopService.ownsModelSkin.
function KartSkinConfig.isInnate(skin: KartSkin, userId: number): boolean
	if not skin.Owners then
		return true
	end
	return table.find(skin.Owners, userId) ~= nil
end

function KartSkinConfig.isInnateId(skinId: string, userId: number): boolean
	local skin = KartSkinConfig.findSkin(skinId)
	return skin == nil or KartSkinConfig.isInnate(skin, userId)
end

-- The personal skins `userId` starts with, granted on every profile load so a dev keeps their own
-- kart across a wipe.
function KartSkinConfig.innateSkinIds(userId: number): { string }
	local ids: { string } = {}
	for _, list in SKINS do
		for _, s in list do
			if s.Owners and table.find(s.Owners, userId) then
				table.insert(ids, s.Id)
			end
		end
	end
	return ids
end

-- Every skin a gamepass carries, as (skin id, pass name). Re-read on each profile load rather than
-- left to the pass's own one-off award: that award flag is per PASS, so anyone who bought the pass
-- before its kart existed is already marked awarded and would never be given it.
function KartSkinConfig.gamepassSkins(): { { Id: string, Gamepass: string } }
	local out: { { Id: string, Gamepass: string } } = {}
	for _, list in SKINS do
		for _, s in list do
			if s.Source == "Gamepass" and s.Gamepass then
				table.insert(out, { Id = s.Id, Gamepass = s.Gamepass })
			end
		end
	end
	return out
end

-- Where a locked skin comes from, when that is something other than the two the buy buttons already
-- say by being there. nil = the card's rarity line stands on its own.
function KartSkinConfig.obtainedFrom(skin: KartSkin): string?
	-- Asked of the GRANTS first, because a skin can be bundle content without being marked
	-- Source == "Gamepass": Kart5_Slime is a "Crate" skin that the Slime Bundle also hands over, and it
	-- is kept out of the crates precisely so the bundle stays the only way to get it. Reading the grant
	-- is what makes the card name the bundle instead of quietly showing nothing.
	local pass = ShopConfig.passGranting("ModelSkins", skin.Id)
	if pass then
		return pass.title
	end
	if skin.Source ~= "Gamepass" then
		return nil
	end
	return if skin.Gamepass then skin.Gamepass .. " Gamepass" else "Gamepass"
end

-- Only Garage skins are purchasable; a Crate skin's Price is not a valid buy price.
function KartSkinConfig.isPurchasable(skin: KartSkin): boolean
	return skin.Source == "Garage" and skin.Price > 0
end

-- Resolve a template model by name inside KartTemplates. Accepts either a flat folder or one level
-- of grouping subfolders (Base/ + Skins/), so the roster can be organised without touching callers.
-- Only one level deep — a template nested any further won't be found.
function KartSkinConfig.findTemplate(folder: Instance?, modelName: string): Model?
	if not folder then
		return nil
	end
	local direct = folder:FindFirstChild(modelName)
	if direct and direct:IsA("Model") then
		return direct
	end
	for _, sub in folder:GetChildren() do
		if sub:IsA("Folder") then
			local hit = sub:FindFirstChild(modelName)
			if hit and hit:IsA("Model") then
				return hit
			end
		end
	end
	return nil
end

-- The KartTemplates model name to DISPLAY for (kartId, skinId). Default / unknown → the kart itself.
function KartSkinConfig.modelFor(kartId: string, skinId: string?): string
	if skinId and skinId ~= "" and skinId ~= "Default" then
		local s = KartSkinConfig.skinById(kartId, skinId)
		if s then
			return s.Model
		end
	end
	return kartId
end

return KartSkinConfig
