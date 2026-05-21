--!nonstrict
-- Mech/Checkpoint: obby-style checkpoint tracking. Register parts as stage
-- markers (touch sets the player's highest reached stage). Provides hooks for
-- KeepInventory-style respawn placement; you wire the actual CharacterAdded
-- handler that calls respawnAt(player) and PivotTos the character.
--
-- local Checkpoint = require(Packages.Mech.Checkpoint)
-- Checkpoint.register(part, { stage = 3 })       -- explicit stage
-- Checkpoint.touchAuto(workspace.Checkpoints)    -- read part:GetAttribute("Stage")
-- Checkpoint.respawnAt(player) -> CFrame
-- Checkpoint.setStage(player, n)
-- Checkpoint.stageOf(player)  -> n
-- Checkpoint.Reached:Connect(function(player, stage) end)
--
-- Set Players.RespawnTime separately if you want fast respawns.

local Players = game:GetService("Players")

local Signal = require(script.Parent.Parent.Signal)
local Maid   = require(script.Parent.Parent.Maid)

local Checkpoint = {}

local _maid    = Maid.new()
local _stages  = {}     -- [stageNumber] = BasePart
local _players = {}     -- [player] = stage

Checkpoint.Reached = Signal.new()

local function onPartTouched(part, stage)
	return part.Touched:Connect(function(other)
		local char = other:FindFirstAncestorWhichIsA("Model")
		local player = char and Players:GetPlayerFromCharacter(char)
		if not player then return end
		local cur = _players[player] or 0
		if stage <= cur then return end
		_players[player] = stage
		Checkpoint.Reached:Fire(player, stage)
	end)
end

function Checkpoint.register(part: BasePart, opts)
	opts = opts or {}
	local stage = opts.stage or part:GetAttribute("Stage")
	assert(stage, "Checkpoint.register: stage required (arg or attribute)")
	_stages[stage] = part
	_maid:Give(onPartTouched(part, stage))
end

function Checkpoint.touchAuto(folder: Instance)
	for _, child in ipairs(folder:GetChildren()) do
		if child:IsA("BasePart") and child:GetAttribute("Stage") then
			Checkpoint.register(child)
		end
	end
	_maid:Give(folder.ChildAdded:Connect(function(child)
		if child:IsA("BasePart") and child:GetAttribute("Stage") then
			Checkpoint.register(child)
		end
	end))
end

function Checkpoint.setStage(player: Player, n: number)
	_players[player] = n
end

function Checkpoint.stageOf(player: Player): number
	return _players[player] or 0
end

function Checkpoint.respawnAt(player: Player): CFrame?
	local stage = _players[player] or 0
	local part = _stages[stage]
	if not part then
		-- fall back to lowest registered stage
		local lowest, lowestPart
		for s, p in pairs(_stages) do
			if not lowest or s < lowest then lowest, lowestPart = s, p end
		end
		part = lowestPart
	end
	if not part then return nil end
	return part.CFrame + Vector3.new(0, 3, 0)
end

_maid:Give(Players.PlayerRemoving:Connect(function(p) _players[p] = nil end))

function Checkpoint.Destroy()
	_maid:Destroy()
	_maid    = Maid.new()
	_stages  = {}
	_players = {}
end

return Checkpoint
