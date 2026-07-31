--@title: AbilitySkinConfig
--[[@description:
	Per-ability SKINS for the garage. A skin swaps the ability's DISPLAYED VFX for an alternate look
	(assets at RS.Assets.AbilityAssets.<AbilityId>.Skins.<skinId>). "Default" (no equipped skin) =
	the ability's own VFX. Skins are owned GLOBALLY and equipped per ability. Mirrors KartSkinConfig.
	Used by the garage ABILITY SKINS rail (KartShowcaseController + GarageAbilitySkins),
	AbilitySkinService (validation), and KartService spawn (stamps Skin_<abilityId> so ability VFX
	pick the equipped variant).

	MOSTLY cosmetic — but not guaranteed. A skin MAY also change how its ability plays: BlackHole's
	Tornado throws racers straight up rather than dragging them into a point. Behavioural variants
	live in the ability module's own SKIN_PLAY table (server-read, never in art attributes), so they
	are reviewable and can't be edited from the art side. Assume a skin is cosmetic unless its
	ability declares otherwise; check SKIN_PLAY before balancing anything.
]]

local AbilityShopConfig = require(script.Parent.AbilityShopConfig)
local PriceConfig = require(script.Parent.PriceConfig)

local AbilitySkinConfig = {}

export type AbilitySkin = {
	Id: string,
	Name: string,
	Rarity: string, -- RarityConfig tier (drives the badge colour)
	Price: number, -- Volts; 0 = free. Owned via grant (crate/premium), not a coin buy.
	Description: string?, -- flavour line for the garage card; falls back to the ability's own
	Icon: string?, -- "rbxassetid://..." for the garage tile; nil = the parent ability's Image.
	-- Asset paths ("Sounds/Hum", "VFX/Burst") this skin must author ITSELF. A skin silently
	-- inherits anything it doesn't override, which is usually right -- but wrong when the new
	-- look implies a different sound. Listing it here makes the gap show up in the Asset
	-- Manager's report instead of shipping the base ability's audio under a new skin.
	Needs: { string }?,
	-- Admin-exclusive: never auto-granted to normal players (AbilitySkinService skips it in the
	-- dev top-up) and the server refuses to equip it for non-admins. Grant to an admin via
	-- /grantabilityskin. Hidden from the garage rail for non-admins.
	AdminOnly: boolean?,
}

-- [abilityId] = skins offered on that ability. Ids must be globally unique (ownership is global).
-- Placeholder catalogue: the Skins asset folders (RS.Shared.Assets.AbilityAssets.<id>.Skins.<skinId>)
-- ship in the place file and are still sparse — art lands later; these entries wire the economy/UI now.
local SKINS: { [string]: { AbilitySkin } } = {
	-- NitroBoost resolves its flames as a SIBLING part VFX/<SkinId> (see NitroFlames.resolveVfxName),
	-- not through the Skins/<SkinId>/ overlay the other abilities use — so these ids must match the
	-- authored part names exactly. Blue Flame is the one with a hand-made pack.
	--
	-- Only Blue is offered for now. The other eight (Toxic / Inferno / Frost / Plasma / Gold Rush /
	-- Void / Aurora / Spectrum) are colour-only variants and their ramps are still staged in
	-- NitroBoost.luau's FLAME_PALETTE — re-listing one here is all it takes to bring it back.
	NitroBoost = {
		{ Id = "NitroBoost_Blue", Name = "Blue Flame", Rarity = "Rare", Price = 1000,
		  Description = "Cold blue burn in place of the stock orange.",
		  Icon = "rbxassetid://119197132214387" },
	},
	Magnetizer = {
		{ Id = "Magnetizer_Voidpull", Name = "Voidpull", Rarity = "Rare", Price = 1000,
		  Description = "Drags racers in on void light rather than magnetism.",
		  Icon = "rbxassetid://102216711907935" },
	},
	-- One rigid wing instead of a poppable bunch: it mounts ON the kart (MountBack/Lift/Pitch on the
	-- model) and fades at the end rather than bursting (NoPop). A balloon-inflate Liftoff under a
	-- glider is wrong, hence the Needs.
	BalloonBoost = {
		{ Id = "BalloonBoost_Paraglider", Name = "Paraglider", Rarity = "Epic", Price = 1500,
		  Description = "One rigid wing instead of a balloon bunch. Fades out rather than popping.",
		  Icon = "rbxassetid://76116550311533", Needs = { "Sounds/Liftoff", "Sounds/Wind" } },
	},
	-- A COLOUR skin: SlimeThrow draws itself procedurally (held gob, drip, ball, lens splat) and its
	-- SKIN_LOOK palette also recolours the shared Slime rigs, so this needs no Skins/ art at all.
	-- The splat sound is the one thing a recolour can't fake -- a tomato bursts, it doesn't squelch.
	SlimeThrow = {
		{ Id = "SlimeThrow_Tomato", Name = "Tomato Throw", Rarity = "Epic", Price = 1500,
		  Description = "Same throw, ripe tomato. Bursts where the slime squelches.",
		  Icon = "rbxassetid://116502359519082", Needs = { "Sounds/Splat" } },
	},
	-- Shield's shell is one authored model shared by every skin; each skin ships its own
	-- Skins/<id>/VFX/Bubble in the place (built via the Studio MCP). ShieldBubble drives them via
	-- SpinSpeed/Pulse/Wobble/Float attributes + the Crystal sub-model emerge.
	-- Crimson = admin-only showpiece (red telescoping crystal spikes). Aegis = 3 upright shields
	-- orbiting the kart on a level ring, each floating on its own phase.
	Shield = {
		{ Id = "Shield_Crimson", Name = "Crimson Shield", Rarity = "Mythic", Price = 0, AdminOnly = true,
		  Description = "Telescoping crystal spikes in deep red.",
		  Icon = "rbxassetid://72707025707070" },
		{ Id = "Shield_Aegis", Name = "Aegis", Rarity = "Epic", Price = 1500,
		  Description = "Three upright shields orbiting on a level ring, each on its own phase." },
	},
	TNTDrop = {
		{ Id = "TNTDrop_TimeBomb", Name = "Time Bomb", Rarity = "Rare", Price = 1000,
		  Description = "A ticking clock face on the charge. Same bang at the end of it.",
		  Icon = "rbxassetid://108675078373557" },
	},
	-- Cosmetic art swap: DiscoFever already threads skinId through every asset call (ball, notes,
	-- music via Karts.getSkin), so the skin is one config row plus a Skins/DiscoFever_Sun/ folder
	-- that reuses the base leaf names (Models/Sphere, VFX/ToPlayers, Sounds/DiscoMusic). Models/Sphere
	-- is the sun: a flat sprite + neon core, so it ships as a Model with `FaceCamera` rather than the
	-- base ball's single part.
	--
	-- Nothing about being caught by it is a disco, so it re-authors the whole victim layer: a sunrise
	-- swell instead of the track, a fire bed instead of silence, and a sun engulfing the racer instead
	-- of the music notes (all built from the sun's own emitters, so the palette matches the ball).
	-- The preview choreography swaps with it — see SKIN_CHOREO in DiscoFever.luau.
	DiscoFever = {
		{ Id = "DiscoFever_Sun", Name = "The Sun", Rarity = "Legendary", Price = 3000,
		  Description = "The disco ball becomes a small sun. Everyone still dances.",
		  Icon = "rbxassetid://128624363542690",
		  Needs = { "Sounds/DiscoMusic", "Sounds/ToPlayers", "VFX/ToPlayers" } },
	},
	-- Behavioural (not art): the gunner IS one of the CASTER's own friends' avatars, cycling to a
	-- different buddy on each cast (RocketLauncher's Wingman roster). No Skins/ folder — the look comes
	-- from the friends' Humanoid Descriptions, not authored assets.
	Rocket = {
		{ Id = "Rocket_Wingman", Name = "Wingman", Rarity = "Legendary", Price = 2500,
		  Description = "Your gunner is one of your own friends. A different one every cast.",
		  Icon = "rbxassetid://126545557239291" },
	},
	UFO = {
		{ Id = "UFO_Mothership", Name = "Mothership", Rarity = "Mythic", Price = 5000,
		  Description = "A hull four times the width of the stock saucer, hovering twice as high.",
		  Icon = "rbxassetid://83573647324659" },
	},
	-- A genuine behavioural variant (Jump.luau SKIN_PLAY), not a recolour: it re-shapes the whole arc
	-- and swaps the somersault for a yaw pirouette, so it needs its own launch audio — a spring
	-- "Boing" under a helicopter is the giveaway.
	Jump = {
		{ Id = "Jump_Chopper", Name = "Chopper", Rarity = "Epic", Price = 1800,
		  Description = "Rotor assisted lift. Higher, wider, and a pirouette instead of a somersault.",
		  Icon = "rbxassetid://81703530123441",
		  Needs = { "Sounds/Boing", "VFX/Wind Effects" } }, -- rotor spin-up + downwash, not a spring
	},
	-- Industrial IS the ability's original look (a black slab with an energy beam across it), demoted
	-- when the brick-and-caution-tape wall became the default. Inherits everything else, and has no
	-- Tape* parts, so it raises as one rigid slab.
	BEWARE = {
		{ Id = "BEWARE_Industrial", Name = "Industrial", Rarity = "Rare", Price = 1000,
		  Description = "The original slab: black steel and an energy beam, no caution tape.",
		  Icon = "rbxassetid://106058358536815" },
	},
	-- Singularity is the ability's ORIGINAL look, demoted to a skin when the new default
	-- landed. Tornado swaps the singularity for a funnel and drops the lensing warp
	-- (Skins/BlackHole_Tornado/VFX has Lensing = false); the pull itself is unchanged.
	BlackHole = {
		-- Tornado needs its own bed: inheriting the base singularity Hum puts a black-hole
		-- drone under a funnel cloud. Singularity IS the original look, so it inherits.
		{ Id = "BlackHole_Tornado", Name = "Tornado", Rarity = "Epic", Price = 1500,
		  Description = "A funnel cloud instead of a collapse. Throws racers straight up, not in.",
		  Icon = "rbxassetid://94089048631294", Needs = { "Sounds/Hum" } },
		{ Id = "BlackHole_Singularity", Name = "Singularity", Rarity = "Legendary", Price = 3000,
		  Description = "The original collapse, lensing warp and all.",
		  Icon = "rbxassetid://113920066076578" },
	},
}

-- Prices live in PriceConfig (one file for every purchasable) and are stamped on here, so the Price
-- written in each entry above is a placeholder the stamp overwrites.
for _, list in SKINS do
	PriceConfig.stampPrices("AbilitySkins", list)
end

AbilitySkinConfig.Skins = SKINS

function AbilitySkinConfig.skinsFor(abilityId: string): { AbilitySkin }
	return SKINS[abilityId] or {}
end

function AbilitySkinConfig.skinById(abilityId: string, skinId: string): AbilitySkin?
	for _, s in AbilitySkinConfig.skinsFor(abilityId) do
		if s.Id == skinId then
			return s
		end
	end
	return nil
end

-- The tier an ability PRESENTS as: an equipped skin outranks the ability's own price-derived tier, so
-- a UFO wearing the Mythic Mothership reads Mythic rather than dropping back to the ability's Rare.
-- `skinId` nil/""/"Default" = no skin.
function AbilitySkinConfig.rarityOf(abilityId: string, skinId: string?): string
	local skin = if skinId and skinId ~= "" and skinId ~= "Default"
		then AbilitySkinConfig.skinById(abilityId, skinId)
		else nil
	return if skin then skin.Rarity else AbilityShopConfig.rarityOf(abilityId)
end

-- Find a skin by its (globally unique) id across every ability. Returns the skin + its ability id.
function AbilitySkinConfig.findSkin(skinId: string): (AbilitySkin?, string?)
	for abilityId, list in SKINS do
		for _, s in list do
			if s.Id == skinId then
				return s, abilityId
			end
		end
	end
	return nil, nil
end

return AbilitySkinConfig
