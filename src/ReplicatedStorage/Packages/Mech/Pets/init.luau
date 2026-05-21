--!nonstrict
-- Mech/Pets: equippable follower models that orbit a player and aggregate
-- stat boosts. Pure spawn + follow logic; persistence/replication is your
-- job (call equip/unequip from your loader after Save replays).
--
-- Pets.register("Dog", { model = workspace.Templates.Dog, speed = 16, stats = { Luck = 0.1 } })
-- Pets.register("Cat", { model = workspace.Templates.Cat, speed = 14, stats = { Luck = 0.05, Speed = 0.05 } })
-- Pets.equip(player, "Dog")
-- Pets.equip(player, "Cat")
-- Pets.unequip(player, "Dog")
-- Pets.equippedFor(player) -> { "Cat" }
-- Pets.totalStats(player)  -> { Luck = 0.15 }
-- Pets.unequipAll(player)

local Players    = game:GetService("Players")
local RunService = game:GetService("RunService")

local Maid = require(script.Parent.Parent.Maid)

local Pets = {}

local _defs       = {}    -- [petId] = { model, speed, stats }
local _equipped   = {}    -- [player] = { [petId] = { instance, maid } }
local _heartbeat              -- shared RunService.Heartbeat connection

local ORBIT_RADIUS = 5
local ORBIT_HEIGHT = 3
local ORBIT_SPEED  = 1.5

local function orbitOffset(index, count, t)
	local base = (index - 1) / math.max(1, count) * math.pi * 2
	local angle = base + t * ORBIT_SPEED
	return Vector3.new(math.cos(angle) * ORBIT_RADIUS, ORBIT_HEIGHT, math.sin(angle) * ORBIT_RADIUS)
end

local function pivot(model, cf)
	if model:IsA("Model") then model:PivotTo(cf) elseif model:IsA("BasePart") then model.CFrame = cf end
end

local function getRoot(model)
	if model:IsA("BasePart") then return model end
	return model.PrimaryPart or model:FindFirstChildWhichIsA("BasePart")
end

local function ensureHeartbeat()
	if _heartbeat then return end
	local t = 0
	_heartbeat = RunService.Heartbeat:Connect(function(dt)
		t += dt
		for player, set in pairs(_equipped) do
			local char = player.Character
			local root = char and char:FindFirstChild("HumanoidRootPart")
			if not root then continue end
			-- ordered list for stable orbit slots
			local ids = {}
			for id in pairs(set) do table.insert(ids, id) end
			table.sort(ids)
			for i, id in ipairs(ids) do
				local entry = set[id]
				local pet = entry.instance
				local petRoot = getRoot(pet)
				if not petRoot then continue end
				local target = root.Position + orbitOffset(i, #ids, t)
				local def = _defs[id]
				local speed = def and def.speed or 16
				local cur = petRoot.Position
				local delta = target - cur
				local step = math.min(delta.Magnitude, speed * dt)
				if step > 0 then
					local dir = delta.Unit
					pivot(pet, CFrame.new(cur + dir * step, root.Position))
				end
			end
		end
	end)
end

function Pets.register(petId: string, def)
	assert(def.model, "Pets.register: def.model required")
	_defs[petId] = {
		model = def.model,
		speed = def.speed or 16,
		stats = def.stats or {},
	}
end

function Pets.equip(player: Player, petId: string)
	local def = _defs[petId]
	if not def then warn("[Mech/Pets] unknown petId: " .. tostring(petId)); return end
	_equipped[player] = _equipped[player] or {}
	if _equipped[player][petId] then return end

	local inst = def.model:Clone()
	local root = getRoot(inst)
	if root then root.Anchored = true end
	inst.Parent = workspace

	local maid = Maid.new()
	maid:Give(inst)
	_equipped[player][petId] = { instance = inst, maid = maid }
	ensureHeartbeat()
end

function Pets.unequip(player: Player, petId: string)
	local set = _equipped[player]
	if not set or not set[petId] then return end
	set[petId].maid:Destroy()
	set[petId] = nil
	if not next(set) then _equipped[player] = nil end
end

function Pets.unequipAll(player: Player)
	local set = _equipped[player]
	if not set then return end
	for id in pairs(set) do Pets.unequip(player, id) end
end

function Pets.equippedFor(player: Player): { string }
	local out = {}
	local set = _equipped[player]
	if not set then return out end
	for id in pairs(set) do table.insert(out, id) end
	table.sort(out)
	return out
end

function Pets.totalStats(player: Player): { [string]: number }
	local out = {}
	local set = _equipped[player]
	if not set then return out end
	for id in pairs(set) do
		local def = _defs[id]
		if def and def.stats then
			for stat, v in pairs(def.stats) do
				out[stat] = (out[stat] or 0) + v
			end
		end
	end
	return out
end

Players.PlayerRemoving:Connect(function(p) Pets.unequipAll(p) end)

return Pets
