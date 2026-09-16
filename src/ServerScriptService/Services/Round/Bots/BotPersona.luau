--@title: BotPersona
--[[@description:
	Rolls the identity a race bot wears: a username + display name, a kart, a model skin, an avatar rig
	and a skill tier (Config/BotConfig owns the pools). One roll per bot at spawn; BotDriver stamps the
	names onto the kart as BotLabel / BotUser, which is the only channel any client reads a bot's name
	from.

	The name comes from BotIdentity when its pool has one — a REAL account (a player's friend, or a
	random one), which also carries a userId for the avatar headshot and that account's outfit for the
	driver. The generated <Word><Word><digits> handles are the fallback for a dry pool, and are built
	rather than listed because a 30-name list repeats inside a session.

	Names are held in a live set so no two bots on a server share one -- two "TurboOtter" karts in one
	race is the tell the whole roll exists to avoid. release() gives a name back when the bot dies.

	Pure helper: no Init/Start. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local BotConfig = require(ReplicatedStorage.Config.BotConfig)
local BotIdentity = require(script.Parent.BotIdentity)
local AbilitySkinConfig = require(ReplicatedStorage.Config.AbilitySkinConfig)
local KartSkinConfig = require(ReplicatedStorage.Config.KartSkinConfig)
local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local AbilityShopConfig = require(ReplicatedStorage.Config.AbilityShopConfig)

local BotPersona = {}

export type Persona = {
	user: string, -- the @handle; what a scoreboard shows under the display name
	display: string, -- the overhead plate / action feed name
	-- Set only when this persona wears a REAL account: the id every avatar thumbnail is drawn from.
	-- nil = a generated name, and the UI falls back to a blank headshot rather than a broken one.
	realUserId: number?,
	identity: BotIdentity.Identity?, -- held so release() hands the account back to the pool
	kartId: string,
	modelName: string?, -- kart-skin model, nil = the plain kart
	rigName: string?, -- Assets.Rigs child to seat, nil = whatever DummyRider picks
	avatarRig: Model?, -- the real account's own avatar, when we got one; wins over rigName
	look: { skinTone: Color3?, shirt: string?, pants: string? }, -- rolled over the rig's own look
	abilities: { string }, -- the rack, boost/assist/fun order (BotConfig.KitRoles)
	abilitySkins: { [string]: string }, -- abilityId -> skinId, stamped as Skin_<abilityId> on the kart
	abilityId: string?, -- rack slot 1, for callers that only want one
	tier: BotConfig.Tier,
}

local takenNames: { [string]: boolean } = {}

local function pick<T>(list: { T }): T
	return list[math.random(1, #list)]
end

-- The 8 numbered player karts. allKartIds also carries the admin shells (Tank, Skate), and a bot grid
-- full of admin karts reads as a staff event rather than a lobby.
local function raceKartIds(): { string }
	local out: { string } = {}
	for _, id in KartConfigs.allKartIds() do
		if id:match("^Kart%d+$") then
			table.insert(out, id)
		end
	end
	if #out == 0 then
		table.insert(out, "Kart1")
	end
	return out
end

-- Every jointed R15 under Assets.Rigs, however that folder is organised (they currently sit a level
-- down under RocketGunners) -- same test DummyRider resolves one by. Drop more rigs in there and the
-- grid gets more faces for free; with none, DummyRider falls back and every bot shares an avatar.
local function rigNames(): { string }
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local rigs = assets and assets:FindFirstChild("Rigs")
	local out: { string } = {}
	if not rigs then
		return out
	end
	for _, d in rigs:GetDescendants() do
		if d:IsA("Model") and d:FindFirstChildOfClass("Humanoid") and d:FindFirstChild("HumanoidRootPart") then
			table.insert(out, d.Name)
		end
	end
	return out
end

-- Skins for `kartId` that have a MODEL to show. A skin whose template is missing silently falls back
-- to the plain kart in buildKartInstance, so rolling one is a roll that does nothing.
--
-- ReplicatedStorage.KartTemplates, because that is the folder the SPAWN path resolves against
-- (KartService/Main sets templatesFolder from it). There is a second, stale KartTemplates in
-- ServerStorage that is missing skins the live one has — filtering against that one silently drops
-- skins that work perfectly.
local function wearableSkins(kartId: string): { any }
	local templates = ReplicatedStorage:FindFirstChild("KartTemplates")
	local out = {}
	for _, s in KartSkinConfig.skinsFor(kartId) do
		local modelName = KartSkinConfig.modelFor(kartId, s.Id)
		if templates and modelName and KartSkinConfig.findTemplate(templates, modelName) then
			table.insert(out, s)
		end
	end
	return out
end

-- The template name to spawn for a skin the bot has been GIVEN (an owner cameo), or nil when that
-- skin has no model here — a missing template spawns the plain kart anyway, and nil says so honestly.
local function wornSkin(kartId: string, skinId: string?): string?
	if not skinId then
		return nil
	end
	local modelName = KartSkinConfig.modelFor(kartId, skinId)
	local templates = ReplicatedStorage:FindFirstChild("KartTemplates")
	if modelName and KartSkinConfig.findTemplate(templates, modelName) then
		return modelName
	end
	warn(`[BotPersona] skin {skinId} has no template for {kartId}; plain kart instead`)
	return nil
end

local function rollUser(): string
	for _ = 1, 40 do
		local name = pick(BotConfig.NameFirst) .. pick(BotConfig.NameSecond) .. pick(BotConfig.NameSuffixes)
		if math.random() < 0.6 then
			name ..= tostring(math.random(2, 999))
		end
		if not takenNames[name] then
			takenNames[name] = true
			return name
		end
	end
	-- Every shape collided (a server holding hundreds of bots): fall through to something unique
	-- rather than handing two karts the same plate.
	local name = pick(BotConfig.NameFirst) .. tostring(math.random(10000, 99999))
	takenNames[name] = true
	return name
end

-- Held in the same set as the handles: the overhead plate shows the DISPLAY name and nothing else,
-- so two bots reading "Turbo" is the same duplicate as two "TurboOtter"s -- and display names collide
-- where handles cannot (the trim below draws one word out of NameFirst, and two real accounts may
-- simply share theirs). Falls back to the handle, which is unique by construction.
local function claimDisplay(candidate: string, fallback: string): string
	if not takenNames[candidate] then
		takenNames[candidate] = true
		return candidate
	end
	takenNames[fallback] = true
	return fallback
end

-- A display name that isn't the handle, the way most accounts read: usually the first word alone,
-- sometimes with a space where the handle runs the two together. The shape that is still free wins.
local function rollDisplay(user: string): string
	if math.random() > BotConfig.DisplayNameChance then
		return claimDisplay(user, user)
	end
	local first = user:match("^(%u%l+)")
	if not first then
		return claimDisplay(user, user)
	end
	local second = user:match("^%u%l+(%u%l+)")
	local both = if second then first .. " " .. second else nil
	local shapes = if both and math.random() < 0.5 then { both, first } else { first, both }
	for _, shape in shapes do
		if shape and not takenNames[shape] then
			takenNames[shape] = true
			return shape
		end
	end
	return claimDisplay(user, user)
end

-- Only self-cast abilities are safe to fire blind; a targeted one is cast with an explicit victim
-- (BotDriver picks the nearest enemy), so both halves of the roster are worth carrying.
-- `allowed` restricts the roster to a mode's own list (Config/BotConfig.Profiles); empty = all of it.
-- An id in the list that is disabled or unknown is dropped rather than trusted.
function BotPersona.abilityPools(allowed: { string }?): ({ string }, { string })
	local selfCast: { string } = {}
	local targeted: { string } = {}
	for _, id in AbilityConfigs.playerIds() do
		if allowed and #allowed > 0 and not table.find(allowed, id) then
			continue
		end
		local cfg = AbilityConfigs.get(id)
		if cfg and not AbilityConfigs.isDisabled(id) then
			table.insert(if cfg.CanActivate then targeted else selfCast, id)
		end
	end
	return selfCast, targeted
end

-- Is this id something a bot may actually carry? The kit lists in BotConfig are hand-written, so they
-- are treated as candidates: an id that is misspelled, disabled, admin-only or on the deny list is
-- dropped here rather than reaching a bot and failing at cast time, where the only symptom is a bot
-- that mysteriously never uses its ability.
local function castable(id: string, allowed: { string }?, strong: boolean?): boolean
	if table.find(BotConfig.KitDeny, id) then
		return false
	end
	if strong == false and BotConfig.StrongKit.Rarities[AbilityShopConfig.rarityOf(id)] then
		return false
	end
	if allowed and #allowed > 0 and not table.find(allowed, id) then
		return false
	end
	if AbilityConfigs.isDisabled(id) or not AbilityConfigs.get(id) then
		return false
	end
	return table.find(AbilityConfigs.playerIds(), id) ~= nil
end

-- An ability's power, borrowed from the rarity AbilityShopConfig already derives from its price.
local function abilityLevel(id: string): number
	return BotConfig.KitLevels[AbilityShopConfig.rarityOf(id)] or BotConfig.Kit.DefaultLevel
end

-- At or below the bot's own level: full weight, so an `ace` still gets variety rather than the same
-- three every race. Above it the weight decays, so a `rookie` can draw a surprise but not the best
-- thing on the roster.
local function kitWeight(id: string, level: number?): number
	if not level then
		return 1
	end
	local over = (abilityLevel(id) - level) / math.max(BotConfig.Kit.Reach, 1e-3)
	if over <= 0 then
		return 1
	end
	return math.max(math.exp(-over * over), BotConfig.Kit.Floor)
end

local function pickWeighted(ids: { string }, level: number?): string
	local total = 0
	for _, id in ids do
		total += kitWeight(id, level)
	end
	local roll = math.random() * total
	for _, id in ids do
		roll -= kitWeight(id, level)
		if roll <= 0 then
			return id
		end
	end
	return ids[#ids]
end

-- One ability per role (BotConfig.KitRoles), so every bot can both keep up and do something to you.
-- Order is the roles' order, which is also the order a spectator's ability row shows them in.
-- `level` is the bot's own tier level: the better it drives, the better it is armed.
-- `strong` false withholds BotConfig.StrongKit rarities; nil (bot-only sim) allows them.
function BotPersona.rollKit(allowed: { string }?, level: number?, strong: boolean?): { string }
	local kit: { string } = {}
	for _, role in BotConfig.KitRoles do
		local candidates: { string } = {}
		for _, id in BotConfig.Kits[role] or {} do
			if castable(id, allowed, strong) and not table.find(kit, id) then
				table.insert(candidates, id)
			end
		end
		if #candidates > 0 then
			table.insert(kit, pickWeighted(candidates, level))
		end
	end
	if #kit > 0 then
		return kit
	end
	-- Every role came up empty (a mode whose `abilities` list shares nothing with the kits). Fall back
	-- to the old behaviour — one ability off the general roster — rather than a bot with none at all.
	local selfCast, targeted = BotPersona.abilityPools(allowed)
	for _, list in { selfCast, targeted } do
		for i = #list, 1, -1 do
			if not castable(list[i], allowed, strong) then
				table.remove(list, i)
			end
		end
	end
	local pool = if #targeted > 0 and math.random() < 0.5 then targeted else selfCast
	if #pool == 0 then
		pool = if #selfCast > 0 then selfCast else targeted
	end
	return if #pool > 0 then { pick(pool) } else {}
end

-- A skin per ability, keyed by abilityId. Stamped onto the kart as `Skin_<abilityId>` at spawn, which
-- is the single hook the entire skin chain reads — held prop, projectile art, victim screen overlay,
-- action-feed verb. Admin-only skins are never rolled: they are showpieces, not roster.
function BotPersona.rollAbilitySkins(kit: { string }): { [string]: string }
	local worn: { [string]: string } = {}
	for _, abilityId in kit do
		if math.random() >= BotConfig.AbilitySkinChance then
			continue
		end
		local options: { string } = {}
		for _, skin in AbilitySkinConfig.skinsFor(abilityId) do
			if not skin.AdminOnly then
				table.insert(options, skin.Id)
			end
		end
		if #options > 0 then
			worn[abilityId] = pick(options)
		end
	end
	return worn
end

-- Keep only what this bot can really cast, in the given order. Used for a PINNED roster rack, which is
-- hand-written and gets the same treatment as a kit list.
-- Warns on what it drops. A PINNED rack is hand-written, so an id that vanishes here is a typo, a
-- disabled ability or a KitDeny entry — and the symptom is a bot that quietly never uses the thing
-- the roster says it carries, which reads as a bug in the bot rather than in the config.
local warnedKit: { [string]: boolean } = {}

function BotPersona.filterKit(ids: { string }, allowed: { string }?): { string }
	local kit: { string } = {}
	for _, id in ids do
		if castable(id, allowed) and not table.find(kit, id) then
			table.insert(kit, id)
		elseif not table.find(kit, id) and not warnedKit[id] then
			warnedKit[id] = true -- once per id per server, not once per bot spawned
			warn(string.format("[BotPersona] pinned ability %q dropped: unknown, disabled, admin-only,"
				.. " on BotConfig.KitDeny, or outside this mode's `abilities` list", tostring(id)))
		end
	end
	return kit
end

-- `tierPool` is the mode's allowed skill tiers (Config/BotConfig.Profiles); empty = all of them.
-- `skill` is the rating of the humans this grid is for (BotSkill), which the tier is drawn around.
function BotPersona.roll(tierPool: { string }?, abilityPool: { string }?, skill: number?, strong: boolean?): Persona
	-- Rarely, this bot IS one of the owners: their account, their kart, their admin skin. It outranks
	-- both the identity pool and the flat kart, and is the only bot allowed to wear a skin.
	local cameo = if math.random() < BotConfig.OwnerChance then BotIdentity.takeOwner() else nil
	-- A real account first; it brings a userId (avatar) and that account's outfit with it.
	local identity = if cameo then cameo.identity else BotIdentity.take()
	local user = if identity then identity.user else rollUser()
	if identity then
		takenNames[user] = true
	end
	local kartId = if cameo then cameo.kartId
		elseif BotConfig.KartId ~= "" then BotConfig.KartId
		else pick(raceKartIds())

	local modelName: string? = nil
	if cameo then
		modelName = wornSkin(kartId, cameo.skin)
	elseif BotConfig.SkinChance > 0 and math.random() < BotConfig.SkinChance then
		local skins = wearableSkins(kartId)
		if #skins > 0 then
			modelName = wornSkin(kartId, pick(skins).Id)
		end
	end

	local rigs = rigNames()
	local outfit = if #BotConfig.Outfits > 0 then pick(BotConfig.Outfits) else nil
	-- Tier first: it decides how well this bot drives AND how good its kit is allowed to be.
	local tier = BotConfig.rollTier(tierPool, skill)
	local kit = BotPersona.rollKit(abilityPool, tier.level, strong)

	return {
		user = user,
		display = if identity then claimDisplay(identity.display, identity.user) else rollDisplay(user),
		realUserId = if identity then identity.userId else nil,
		identity = identity,
		kartId = kartId,
		modelName = modelName,
		rigName = if #rigs > 0 then pick(rigs) else nil,
		avatarRig = identity and identity.rig,
		-- A real account's own skin tone when we have one, else a rolled one so three rigs don't read
		-- as three people repeated. The outfit is always the curated roll — see BotIdentity on why a
		-- fetched account's clothing ids are not used.
		look = {
			skinTone = (identity and identity.look and identity.look.skinTone)
				or (if #BotConfig.SkinTones > 0 then pick(BotConfig.SkinTones) else nil),
			shirt = outfit and outfit.shirt,
			pants = outfit and outfit.pants,
		},
		abilities = kit,
		abilitySkins = BotPersona.rollAbilitySkins(kit),
		-- Slot 1, kept for everything that still asks a bot for "its" ability (the spectator row's
		-- first card, logs). The rack is the real answer.
		abilityId = kit[1],
		tier = tier,
	}
end

function BotPersona.release(persona: Persona?)
	if persona then
		takenNames[persona.user] = nil
		takenNames[persona.display] = nil
		BotIdentity.release(persona.identity)
	end
end

return BotPersona
