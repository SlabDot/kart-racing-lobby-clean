--!nonstrict
-- Mech/Crafting: recipe registry + ingredient consume + delayed result via
-- Promise. Pure logic against a Mech/Inventory bag — no Roblox state.
--
-- local Crafting = require(Packages.Mech.Crafting)
-- Crafting.register("Sword", {
--   ingredients = { { item = "Iron", count = 3 }, { item = "Wood", count = 1 } },
--   result      = { item = "Sword", count = 1 },
--   time        = 2,
-- })
-- Crafting.canCraft(inv, "Sword") -> bool
-- Crafting.craft(inv, "Sword"):andThen(function() print("done") end)
-- Crafting.recipe("Sword") -> def

local Promise = require(script.Parent.Parent.Promise)

local Crafting = {}

local _recipes = {}

function Crafting.register(recipeId: string, def)
	assert(def.ingredients, "Crafting.register: ingredients required")
	assert(def.result, "Crafting.register: result required")
	_recipes[recipeId] = {
		ingredients = def.ingredients,
		result      = def.result,
		time        = def.time or 0,
	}
end

function Crafting.recipe(recipeId: string)
	return _recipes[recipeId]
end

function Crafting.canCraft(inv, recipeId: string): boolean
	local def = _recipes[recipeId]
	if not def then return false end
	for _, ing in ipairs(def.ingredients) do
		if not inv:has(ing.item, ing.count) then return false end
	end
	return true
end

local function consume(inv, def)
	for _, ing in ipairs(def.ingredients) do
		inv:remove(ing.item, ing.count)
	end
end

function Crafting.craft(inv, recipeId: string)
	local def = _recipes[recipeId]
	if not def then
		return Promise.reject("unknown recipe: " .. tostring(recipeId))
	end
	if not Crafting.canCraft(inv, recipeId) then
		return Promise.reject("missing ingredients for: " .. recipeId)
	end
	-- Consume up-front so a second craft started before completion can't
	-- double-use the same materials.
	consume(inv, def)

	return Promise.new(function(resolve)
		if def.time > 0 then
			task.delay(def.time, function()
				inv:add(def.result.item, def.result.count)
				resolve(def.result)
			end)
		else
			inv:add(def.result.item, def.result.count)
			resolve(def.result)
		end
	end)
end

function Crafting.all(): { [string]: any }
	local out = {}
	for k, v in pairs(_recipes) do out[k] = v end
	return out
end

return Crafting
