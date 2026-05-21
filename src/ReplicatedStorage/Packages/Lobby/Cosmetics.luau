--!nonstrict
-- Lobby/Cosmetics: cosmetic registry + preview. Apply / preview / equip
-- skins, hats, trails on the player's character.
--
-- Cosmetics.register("hat:Crown", { kind = "Accessory", template = workspace.Templates.CrownHat })
-- Cosmetics.equip(player, "hat:Crown")
-- Cosmetics.preview(player, "trail:Fire")    -- non-persistent visual
-- Cosmetics.unequip(player, "hat:Crown")

local Players = game:GetService("Players")

local Cosmetics = {}
local registry = {}    -- [id] = def
local equipped = {}    -- [player] = { [id] = instance }

function Cosmetics.register(id: string, def)
	registry[id] = def
end

local function getRig(player: Player)
	return player.Character and player.Character:FindFirstChildWhichIsA("Humanoid")
end

function Cosmetics.equip(player: Player, id: string)
	local def = registry[id]; if not def then return end
	local hum = getRig(player); if not hum then return end
	equipped[player] = equipped[player] or {}
	-- Replace existing of same kind if exclusive
	if def.exclusive then
		for otherId, inst in pairs(equipped[player]) do
			if registry[otherId] and registry[otherId].kind == def.kind then
				inst:Destroy(); equipped[player][otherId] = nil
			end
		end
	end
	local clone = def.template:Clone()
	if def.kind == "Accessory" and clone:IsA("Accessory") then
		hum:AddAccessory(clone)
	else
		clone.Parent = player.Character
	end
	equipped[player][id] = clone
end

function Cosmetics.unequip(player: Player, id: string)
	local set = equipped[player]; if not set then return end
	local inst = set[id]; if inst then inst:Destroy() end
	set[id] = nil
end

function Cosmetics.preview(player: Player, id: string, durationSecs: number?)
	Cosmetics.equip(player, id)
	if durationSecs then
		task.delay(durationSecs, function() Cosmetics.unequip(player, id) end)
	end
end

function Cosmetics.equippedOf(player: Player)
	local out = {}
	for id in pairs(equipped[player] or {}) do table.insert(out, id) end
	return out
end

Players.PlayerRemoving:Connect(function(p) equipped[p] = nil end)

return Cosmetics
