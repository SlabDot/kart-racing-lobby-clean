--!nonstrict
-- Mech/Drops: spawn a pickup at a position, auto-despawn after N seconds,
-- pickup on touch by the assigned player (or anyone if global).
--
-- local drop = Drops.spawn({
--   template = workspace.Templates.CoinDrop,  -- BasePart or Model w/ PrimaryPart
--   cframe   = CFrame.new(x, y, z),
--   owner    = player,         -- nil = anyone can pick up
--   ttl      = 30,             -- seconds
--   onPickup = function(player, drop) ... end,
-- })

local Players = game:GetService("Players")

local Maid = require(script.Parent.Parent.Maid)

local Drops = {}

local function getRoot(model)
	if model:IsA("BasePart") then return model end
	return model.PrimaryPart or model:FindFirstChildWhichIsA("BasePart")
end

function Drops.spawn(cfg)
	assert(cfg.template, "Drops.spawn: template required")
	assert(cfg.cframe, "Drops.spawn: cframe required")
	local inst = cfg.template:Clone()
	local root = getRoot(inst)
	if inst:IsA("Model") then inst:PivotTo(cfg.cframe) else root.CFrame = cfg.cframe end
	inst.Parent = cfg.parent or workspace

	local maid = Maid.new()
	maid:Give(inst)

	local picked = false
	local function pickup(player)
		if picked then return end
		picked = true
		if cfg.onPickup then cfg.onPickup(player, inst) end
		maid:Destroy()
	end

	maid:Give(root.Touched:Connect(function(other)
		local char = other:FindFirstAncestorWhichIsA("Model")
		local player = char and Players:GetPlayerFromCharacter(char)
		if not player then return end
		if cfg.owner and player ~= cfg.owner then return end
		pickup(player)
	end))

	if cfg.ttl then
		maid:Give(task.delay(cfg.ttl, function() maid:Destroy() end))
	end

	return { instance = inst, Destroy = function() maid:Destroy() end }
end

return Drops
