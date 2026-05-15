--[[
	Creep definitions for PvE rounds.

	Combat stats: hp / ad / as / range — same shape as Champions. tier is a
	rough difficulty bucket used by ArmyForStage to pick which mobs spawn
	per stage.
--]]

local Creeps = {}

Creeps.List = {
	{ id = "wolf",   name = "Wolf",   tier = 1, hp =  250, ad = 30, as = 0.60, range = 1, color = Color3.fromRGB(140, 110,  80) },
	{ id = "boar",   name = "Boar",   tier = 1, hp =  350, ad = 35, as = 0.70, range = 1, color = Color3.fromRGB(160, 130, 100) },
	{ id = "bear",   name = "Bear",   tier = 2, hp =  550, ad = 50, as = 0.65, range = 1, color = Color3.fromRGB(120,  80,  60) },
	{ id = "raptor", name = "Raptor", tier = 2, hp =  400, ad = 55, as = 0.80, range = 2, color = Color3.fromRGB(120, 150,  90) },
	{ id = "ogre",   name = "Ogre",   tier = 3, hp =  850, ad = 75, as = 0.50, range = 1, color = Color3.fromRGB( 90, 120,  90) },
	{ id = "boss",   name = "Boss",   tier = 4, hp = 1500, ad = 110,as = 0.60, range = 1, color = Color3.fromRGB(200,  60,  60) },
}

Creeps.ById = {}
for _, c in ipairs(Creeps.List) do Creeps.ById[c.id] = c end

function Creeps.Get(id) return Creeps.ById[id] end

function Creeps.CombatStats(id)
	local def = Creeps.Get(id)
	if not def then return nil end
	return { hp = def.hp, ad = def.ad, as = def.as, range = def.range }
end

function Creeps.ArmyForStage(stage)
	if stage <= 1 then return { "wolf", "wolf", "wolf" } end
	if stage == 2 then return { "wolf", "boar", "boar", "bear" } end
	if stage == 3 then return { "bear", "bear", "raptor", "raptor" } end
	if stage == 4 then return { "raptor", "raptor", "ogre", "ogre" } end
	if stage >= 5 then return { "ogre", "ogre", "boss" } end
	return { "wolf" }
end

return Creeps
