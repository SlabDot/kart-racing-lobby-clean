--[[
	CombatSpawn — summon a generic-model combatant into an in-progress fight.

	Trait procs like Shepherd's Bia/Bayin need to add an ally to the team
	mid-combat. Real Champion units come with rigged models from
	UnitService; that machinery doesn't apply for summons. Instead we
	build a simple Part-based model and inject a combatant entry that the
	tick loop treats like any other unit.

	  Spawn(opts) returns the new combatant (also pushed into opts.combatants).

	opts = {
	  side       = "player" | "enemy",
	  col, row   = hex coords to place at,
	  template   = {
	    name, color (Color3),
	    hp, ad, as, range,
	  },
	  combatants = the combatant list to insert into,
	  podium     = the player's combat podium,
	  source     = combatant that spawned this (for back-references / VFX),
	}
--]]

local Workspace = game:GetService("Workspace")
local ServerScriptService = game:GetService("ServerScriptService")

local CombatBars = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Visuals"):WaitForChild("CombatBars"))
local CombatVfx  = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Visuals"):WaitForChild("CombatVfx"))

local CombatSpawn = {}

local function buildModel(template, podium)
	-- Park the summon under the podium's Effects folder so its lifetime is
	-- bound to the same scope as combat VFX. Falls back to workspace if for
	-- some reason the folder isn't there (e.g. mid teardown).
	local parent = (podium and podium.effectsFolder) or Workspace

	local model = Instance.new("Model")
	model.Name = template.name or "Summon"

	local body = Instance.new("Part")
	body.Name = "Body"
	body.Anchored = true
	body.CanCollide = false
	body.CastShadow = false
	body.Shape = Enum.PartType.Ball
	body.Material = Enum.Material.Neon
	body.Color = template.color or Color3.fromRGB(180, 220, 255)
	body.Size = Vector3.new(2.4, 2.4, 2.4)
	body.Parent = model
	model.PrimaryPart = body

	local glow = Instance.new("PointLight")
	glow.Color = body.Color
	glow.Brightness = 3
	glow.Range = 8
	glow.Parent = body

	model.Parent = parent
	return model
end

function CombatSpawn.Spawn(opts)
	local template = opts.template
	if not template or not opts.combatants then return nil end

	-- Build the visual model under the podium so it's positioned relative
	-- to the player's board, not the world origin.
	local model = buildModel(template, opts.podium)
	local hpFill, manaFill = CombatBars.Attach(model, opts.side or "player")

	local c = {
		side = opts.side or "player",
		col = opts.col, row = opts.row,
		hp = template.hp, maxHp = template.hp,
		ad = template.ad, as = math.max(0.2, template.as or 0.8),
		range = template.range or 1,
		cooldown = 0, moveCooldown = 0,
		model = model, healthFill = hpFill, manaFill = manaFill,
		dead = false, target = nil,
		def = nil, star = 1,
		ability = nil, maxMana = 0, mana = 0,
		buffs = nil, dots = nil,
		shield = 0, shieldExpiresAt = nil,
		stunnedUntil = nil,
		armor = 0, ward = 0,
		critChance = 0, critDmg = 0,
		lifesteal = 0, thorns = 0,
		regen = 0, regenAccum = 0,
		magicAmp = 0, manaPerHit = 0, rampPerHit = 0,
		shred = 0, armorPen = 0, armorDebuff = 0,
		dodgeChance = 0, maxHpDmg = 0, trueDmgPct = 0,
		execThresh = 0, execBonus = 0,
		abilityCanCrit = false, doubleCast = false,
		ccImmune = false, ccReduce = 0,
		manaOnDmgTaken = 0, manaOnCrit = 0,
		castGainAD = 0, castShield = 0,
		healOnCast = 0, manaOnCastAlly = 0,
		postCastAS = 0, postCastASDur = 0,
		missingHpToAD = 0,
		damageDealt = 0, damageTaken = 0, healingDone = 0,
		-- Mark this combatant as a summon so kill/award logic can skip it
		-- (no XP / no streak credit / can't be sold).
		isSummon = true,
		summonSource = opts.source,
	}

	-- Inherit the existing combat's combatants back-ref so death-fired
	-- hooks can see the list without a global.
	c._combatants = opts.combatants

	table.insert(opts.combatants, c)

	-- Position the model on the right hex; ensures it appears on the board
	-- rather than at workspace origin.
	if opts.podium and opts.col and opts.row then
		CombatVfx.MoveToHex(c, opts.col, opts.row, opts.podium)
	end

	-- "Emerge" VFX so the summon doesn't pop in cold.
	if CombatVfx.SummonEmerge then CombatVfx.SummonEmerge(c) end

	return c
end

return CombatSpawn
