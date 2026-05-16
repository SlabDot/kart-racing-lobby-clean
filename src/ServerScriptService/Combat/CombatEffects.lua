--[[
	CombatEffects — declarative ability effect handlers + cast dispatch.

	Each ability is a list of effects (`type` + params). The Handlers table
	maps effect.type → function(eff, caster, target, combatants, podium).
	`Cast(caster, combatants, podium)` resolves the target for each effect
	via CombatTargeting and dispatches into the handler.

	Adding a new effect type = one new entry in the Handlers table; any
	champion referencing the type via `ability.effects[].type` picks it up.

	Extracted from CombatSim.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Hex = require(ReplicatedStorage:WaitForChild("Hex"))

local CombatBars      = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("CombatBars"))
local CombatDamage    = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("CombatDamage"))
local CombatHex       = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("CombatHex"))
local CombatStats     = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("CombatStats"))
local CombatTargeting = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("CombatTargeting"))
local CombatVfx       = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("CombatVfx"))

local CombatEffects = {}

local Handlers = {}

Handlers.damage = function(eff, caster, target, combatants, podium)
	if not target or target.dead then return end
	local amount = CombatStats.PickByStar(eff.amount, caster.star, caster)
	if not amount then return end
	CombatDamage.ApplyAbility(target, amount, caster)
	CombatVfx.Beam(caster, target, eff.color or "spell")
end

Handlers.execute = function(eff, caster, target, combatants, podium)
	if not target or target.dead then return end
	local amount = CombatStats.PickByStar(eff.amount, caster.star, caster)
	CombatDamage.ApplyAbility(target, amount, caster)
	CombatVfx.Beam(caster, target, eff.color or "spell")
	if not target.dead and (target.hp / target.maxHp) <= (eff.threshold or 0.25) then
		CombatDamage.Apply(target, target.hp + 1, caster, "true")
	end
end

Handlers.aoe_damage = function(eff, caster, target, combatants, podium)
	local center = (eff.center == "self") and caster or target
	if not center then return end
	local amount = CombatStats.PickByStar(eff.amount, caster.star, caster)
	local radius = eff.radius or 1
	CombatVfx.AoeBurst(center, radius, eff.color or "fire")
	for _, c in ipairs(combatants) do
		if not c.dead and c.side ~= caster.side then
			if CombatHex.Distance(c, center) <= radius then
				CombatDamage.ApplyAbility(c, amount, caster)
			end
		end
	end
end

Handlers.aoe_stun = function(eff, caster, target, combatants, podium)
	local center = (eff.center == "self") and caster or target
	if not center then return end
	local radius = eff.radius or 1
	local duration = eff.duration or 1.5
	for _, c in ipairs(combatants) do
		if not c.dead and c.side ~= caster.side then
			if CombatHex.Distance(c, center) <= radius then
				CombatDamage.ApplyStun(c, duration)
			end
		end
	end
end

Handlers.chain_damage = function(eff, caster, target, combatants, podium)
	if not target or target.dead then return end
	local initial = CombatStats.PickByStar(eff.initial or eff.amount, caster.star, caster)
	local falloff = eff.falloff or 0.7
	local jumps = eff.jumps or 2
	local colorKey = eff.color or "chain"

	local hitSet = { [target] = true }
	CombatDamage.ApplyAbility(target, initial, caster)
	CombatVfx.Beam(caster, target, colorKey)

	local prev = target
	local damage = initial
	for _ = 1, jumps do
		damage = damage * falloff
		local nextT, nextDist
		for _, c in ipairs(combatants) do
			if not c.dead and c.side ~= caster.side and not hitSet[c] then
				local d = CombatHex.Distance(prev, c)
				if not nextDist or d < nextDist then nextT, nextDist = c, d end
			end
		end
		if not nextT then break end
		hitSet[nextT] = true
		CombatDamage.ApplyAbility(nextT, damage, caster)
		CombatVfx.Beam(prev, nextT, colorKey)
		prev = nextT
	end
end

Handlers.heal = function(eff, caster, target, combatants, podium)
	if not target or target.dead then return end
	local amount = CombatStats.PickByStar(eff.amount, caster.star, caster)
	target.hp = math.min(target.maxHp, target.hp + amount)
	CombatBars.UpdateHp(target)
	CombatVfx.FlashHeal(target)
	if caster ~= target then CombatVfx.Beam(caster, target, "heal") end
end

Handlers.buff = function(eff, caster, target, combatants, podium)
	if not target then return end
	local mult = CombatStats.PickByStar(eff.multiplier or eff.amount, caster.star, caster) or 1
	target.buffs = target.buffs or {}
	table.insert(target.buffs, {
		stat = eff.stat,
		multiplier = mult,
		expiresAt = CombatStats.Now() + (eff.duration or 4),
	})
end

Handlers.shield = function(eff, caster, target, combatants, podium)
	if not target then return end
	local amount = CombatStats.PickByStar(eff.amount, caster.star, caster)
	target.shield = (target.shield or 0) + amount
	target.shieldExpiresAt = CombatStats.Now() + (eff.duration or 6)
end

Handlers.stun = function(eff, caster, target, combatants, podium)
	CombatDamage.ApplyStun(target, eff.duration or 1.5)
end

Handlers.dot = function(eff, caster, target, combatants, podium)
	if not target or target.dead then return end
	local total = CombatStats.PickByStar(eff.totalAmount or eff.amount, caster.star, caster)
	local duration = eff.duration or 4
	target.dots = target.dots or {}
	table.insert(target.dots, {
		dps = total / duration,
		expiresAt = CombatStats.Now() + duration,
	})
end

Handlers.dash = function(eff, caster, target, combatants, podium)
	if not target or target.dead then return end
	local occupied = {}
	for _, c in ipairs(combatants) do
		if not c.dead and c ~= caster then
			occupied[c.col .. "," .. c.row] = true
		end
	end
	local bestHex, bestDist
	for _, n in ipairs(CombatHex.Neighbors(target.col, target.row)) do
		local nc, nr = n[1], n[2]
		if Hex.InBounds(nc, nr) and not occupied[nc .. "," .. nr] then
			-- Prefer a neighbor closer to the caster's current side (less likely to walk into a wall).
			local d = CombatHex.Distance({col = nc, row = nr}, caster)
			if not bestDist or d < bestDist then bestHex, bestDist = {nc, nr}, d end
		end
	end
	if bestHex then
		CombatVfx.MoveToHex(caster, bestHex[1], bestHex[2], podium)
	end
end

CombatEffects.Handlers = Handlers

function CombatEffects.Cast(caster, combatants, podium)
	local ability = caster.ability
	if not ability or not ability.effects then return end
	for _, effect in ipairs(ability.effects) do
		local target = CombatTargeting.Resolve(effect.targeting or ability.targeting, caster, combatants)
		local handler = Handlers[effect.type]
		if handler then
			handler(effect, caster, target, combatants, podium)
		end
	end
end

return CombatEffects
