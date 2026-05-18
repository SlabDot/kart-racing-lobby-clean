--[[
	CombatService — owns the enemy lifecycle for each combat round.

	StartCombat(roundDef) runs at the moment the combat phase begins:
	  • Dispatches on roundDef.kind (driven by RoundFormat):
	      "pve" → spawn creeps named in roundDef.enemies
	      "pvp" → mirror a matchmaker-assigned opponent's board on this side
	  • Spawns enemy models on the player's enemy hexes (red-tinted) with a
	    teleport-in tween (EnemyTeleport.In).

	EndCombat() runs at the end of combat (just before post-combat resolution):
	  • Fade + shrink each enemy model out (EnemyTeleport.Out) then destroy.

	Round content is no longer interpreted here — `roundDef` is the whole
	contract. To add a new round type, edit RoundFormat and add a kind
	branch in `enemiesForRound`.
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Remotes = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))

local Champions = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))
local Config    = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("Config"))
local Creeps    = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Creeps"))
local Hex       = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Hex"))
local UnitOverhead = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("UnitOverhead"))
local Logger    = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Logger"))
local combatLog = Logger.scope("Combat")

local PlayerState = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))
local UnitService = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("UnitService"))

local CombatService = {}

-- player -> { models = { Model... }, enemies = { { id, star, isCreep, col, row }... } }
local activeByPlayer = {}
local rivalBanners = {}   -- [player] = { model=Model, part=Part }

local context = {}
function CombatService.Init(opts)
	context.podiumForPlayer = opts.podiumForPlayer
end

local STAR_SCALE = { [1] = 1.0, [2] = 1.15, [3] = 1.35 }

local function isAlive(state)
	return state and not state.eliminated and state.health > 0
end

local function buildEnemyModel(enemy)
	local color, name, scale, champDef
	if enemy.isCreep then
		local def = Creeps.Get(enemy.id)
		if not def then return nil end
		color = def.color
		name  = def.name
		scale = 1.0 + (def.tier - 1) * 0.12
	else
		champDef = Champions.Get(enemy.id)
		if not champDef then return nil end
		color = champDef.color
		name  = champDef.name .. " " .. string.rep("★", enemy.star or 1)
		scale = STAR_SCALE[enemy.star or 1] or 1.0
	end

	-- Try the anime prefab path for champion enemies. Creeps stay block-based
	-- (no prefabs imported for them yet).
	local model
	if champDef then
		model = UnitService.ClonePrefab(champDef.id, champDef.cost, enemy.star or 1)
		if model then
			model.Name = "Enemy_" .. enemy.id
		end
	end

	if not model then
		model = Instance.new("Model")
		model.Name = "Enemy_" .. enemy.id
		local body = Instance.new("Part")
		body.Name = "Body"
		body.Anchored = true
		body.CanCollide = false
		body.Size = Vector3.new(3 * scale, 5 * scale, 3 * scale)
		body.Color = color:Lerp(Color3.fromRGB(120, 30, 30), 0.45)
		body.Material = Enum.Material.SmoothPlastic
		body.Parent = model
		model.PrimaryPart = body
	end

	-- Red enemy tint as a Highlight overlay — works on both prefab and block
	-- bodies and keeps the underlying mesh colors intact.
	local hl = Instance.new("Highlight")
	hl.FillColor = Color3.fromRGB(220, 40, 40)
	hl.FillTransparency = 0.75
	hl.OutlineColor = Color3.fromRGB(255, 80, 80)
	hl.OutlineTransparency = 0
	hl.Parent = model

	local anchor = model.PrimaryPart
	if anchor then
		UnitOverhead.Attach(anchor, {
			displayName = name,
			side = "enemy",
		})
	end

	model:SetAttribute("Enemy", true)
	return model
end

local function placeEnemyModel(model, podium, col, row)
	if not model.PrimaryPart then return end
	-- Use bounding box so anime prefabs (HumanoidRootPart-centered) sit on
	-- the hex correctly, not the PrimaryPart size alone.
	local _, size = model:GetBoundingBox()
	local halfH   = (size and size.Y or 5) / 2
	local localPos = Hex.GridToLocal(col, row)
	local worldPos = (podium.boardCFrame * CFrame.new(localPos.X, halfH + 0.3, localPos.Z)).Position
	model:PivotTo(CFrame.new(worldPos))
	model.Parent = podium.enemiesFolder
end

-- Place creeps role-aware: melee on the front enemy row (closest to the
-- player), ranged on the back row. Within a row, center-out so 1/2/3 creeps
-- look symmetric. Rows 0 = back, PlayerRowStart-1 = front of enemy zone.
local function creepPositions(creepIds)
	local cols = Config.Board.Cols
	local centerCol = math.floor((cols - 1) / 2)
	local frontRow = Config.Board.PlayerRowStart - 1   -- closest to player
	local backRow  = math.max(0, frontRow - 1)         -- one back of that

	local function spread(count, row, takenCols)
		local result = {}
		local i = 0
		while #result < count do
			local offset = math.floor(i / 2)
			local sign = (i % 2 == 0) and 1 or -1
			local col = math.clamp(centerCol + sign * offset, 0, cols - 1)
			-- Avoid stacking on a col already used in this row.
			local key = row .. ":" .. col
			if not takenCols[key] then
				takenCols[key] = true
				table.insert(result, { col = col, row = row })
			end
			i = i + 1
			if i > 64 then break end
		end
		return result
	end

	-- Partition by role; default to "melee" for backwards compat.
	local melees, rangeds = {}, {}
	for idx, id in ipairs(creepIds) do
		local def = Creeps.Get(id)
		if def and def.role == "ranged" then
			rangeds[#rangeds + 1] = idx
		else
			melees[#melees + 1] = idx
		end
	end

	local taken = {}
	local positions = {}
	for slot, pos in ipairs(spread(#melees, frontRow, taken)) do
		positions[melees[slot]] = pos
	end
	for slot, pos in ipairs(spread(#rangeds, backRow, taken)) do
		positions[rangeds[slot]] = pos
	end
	return positions
end

-- Mirror an opponent's board into our enemy zone. Each of their (col, row)
-- becomes (col, MirrorRow(row)) on our side.
local function ghostPositions(snapshot)
	local positions = {}
	for _, slot in ipairs(snapshot) do
		positions[#positions + 1] = { col = slot.col, row = Hex.MirrorRow(slot.row) }
	end
	return positions
end

local function snapshotOpponentBoard(opponent)
	local oppState = PlayerState.Get(opponent)
	if not oppState then return {} end
	local snapshot = {}
	for hexKey, slot in pairs(oppState.board) do
		if slot then
			local c, r = Hex.FromKey(hexKey)
			-- Carry items so the ghost copy fights with the same gear the
			-- opponent equipped (CombatSim reads enemy.items if present).
			local items
			if slot.items then
				items = {}
				for _, id in ipairs(slot.items) do table.insert(items, id) end
			end
			snapshot[#snapshot + 1] = {
				id = slot.championId,
				star = slot.star,
				col = c, row = r,
				items = items,
			}
		end
	end
	return snapshot
end

-- Build a PvE enemy list from a list of creep IDs declared on a RoundFormat
-- round entry. Positions are picked center-out on the back enemy rows so
-- 1/2/3+ creeps look symmetric.
local function buildPveList(creepIds, stage)
	if not creepIds or #creepIds == 0 then return {} end
	local positions = creepPositions(creepIds)
	local list = {}
	for i, id in ipairs(creepIds) do
		local pos = positions[i]
		if pos then
			list[#list + 1] = {
				id = id, isCreep = true, star = 1,
				stage = stage or 1,
				col = pos.col, row = pos.row,
			}
		end
	end
	return list
end

-- Mirror an already-built snapshot (player-row coords) onto this side's
-- enemy rows + drop the CombatService unit shape. Used by both real
-- opponents (snapshotOpponentBoard) and the AI generator.
local function snapshotToEnemyList(snapshot)
	if not snapshot or #snapshot == 0 then return nil end
	local positions = ghostPositions(snapshot)
	local list = {}
	for i, snap in ipairs(snapshot) do
		local pos = positions[i]
		if pos and Hex.IsEnemyRow(pos.row) and pos.col >= 0 and pos.col < Config.Board.Cols then
			list[#list + 1] = {
				id = snap.id,
				isCreep = false,
				star = snap.star,
				items = snap.items,
				col = pos.col,
				row = pos.row,
			}
		end
	end
	return list
end

-- Pick the enemy list for one player on this round. Dispatches on the
-- declarative round def (`kind = "pve" | "pvp"`); PvP also needs the
-- per-round pairings table from Matchmaker.
local function enemiesForRound(player, state, roundDef, pairings)
	if not roundDef then return {} end
	if roundDef.kind == "pve" then
		return buildPveList(roundDef.enemies, (state and state.stage) or 1)
	elseif roundDef.kind == "pvp" then
		local Matchmaker = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Match"):WaitForChild("Matchmaker"))
		local opponent = Matchmaker.PairFor(player, pairings)

		-- Real human opponent: snapshot their actual board.
		if opponent and opponent ~= Matchmaker.AI then
			local list = snapshotToEnemyList(snapshotOpponentBoard(opponent))
			if list and #list > 0 then return list end
			-- Opponent's board is empty (rare; e.g. they sold everything) —
			-- fall through to the AI generator so the fight isn't a freebie.
		end

		-- AI opponent (solo play, odd-count bye, or empty-board opponent).
		local AiOpponent = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Match"):WaitForChild("AiOpponent"))
		local stage = (state and state.stage) or 1
		local round = (state and state.round) or 1
		local list = snapshotToEnemyList(AiOpponent.SnapshotFor(stage, round))
		if list and #list > 0 then return list end

		-- Last-ditch fallback if the AI somehow generated nothing.
		local RoundFormat = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("RoundFormat"))
		return buildPveList(RoundFormat.FallbackBye.enemies, (state and state.stage) or 1)
	end
	return {}
end

local ArenaAvatar = require(ServerScriptService:WaitForChild("World"):WaitForChild("Arena"):WaitForChild("ArenaAvatar"))
local BotManager  = require(ServerScriptService:WaitForChild("Player"):WaitForChild("Bot"):WaitForChild("BotManager"))

local function getRivalBannerWorldPos(player)
	local model = rivalBanners[player]
	if model and model.PrimaryPart and model.PrimaryPart.Parent then
		return model.PrimaryPart.Position
	end
	return nil
end

function CombatService.GetRivalBannerWorldPos(player)
	return getRivalBannerWorldPos(player)
end

function CombatService.FlashRivalBanner(player, won)
	ArenaAvatar.FlashRival(rivalBanners[player], won)
end

-- `roundDef` is the RoundFormat entry for the current (stage, round).
-- RoundManager passes it in so CombatService never has to interpret the
-- stage/round numbers itself.
function CombatService.StartCombat(roundDef, externalPairings)
	combatLog:event("combat_start", {
		kind  = roundDef and roundDef.kind,
		stage = roundDef and roundDef.stage,
		round = roundDef and roundDef.round,
	})
	-- Defensive: ensure nothing leaked from a prior round.
	CombatService.EndCombat()

	-- For PvP rounds, RoundManager may pass pre-computed pairings (so the
	-- same map can drive bot-vs-bot resolution after this returns). If
	-- nothing's passed, compute locally — keeps standalone calls working.
	local pairings = externalPairings
	if not pairings and roundDef and roundDef.kind == "pvp" then
		local Matchmaker = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Match"):WaitForChild("Matchmaker"))
		pairings = Matchmaker.PairAll()
	end
	CombatService._lastPairings = pairings

	local EnemyTeleport = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Match"):WaitForChild("EnemyTeleport"))

	for _, player in ipairs(Players:GetPlayers()) do
		local state = PlayerState.Get(player)
		if not isAlive(state) then continue end
		local podium = context.podiumForPlayer(player)
		if not podium then continue end

		local enemies = enemiesForRound(player, state, roundDef, pairings)
		local liveEnemies = {}
		for _, enemy in ipairs(enemies) do
			local model = buildEnemyModel(enemy)
			if model then
				placeEnemyModel(model, podium, enemy.col, enemy.row)
				EnemyTeleport.In(model)   -- decorative fade + scale-up
				enemy.model = model       -- link so CombatSim can target/animate it
				liveEnemies[#liveEnemies + 1] = enemy
			end
		end
		activeByPlayer[player] = { enemies = liveEnemies }
	end

	-- Spawn enemies for alive bots so their sims run the same as players.
	for _, bot in ipairs(BotManager.All()) do
		local state = PlayerState.Get(bot)
		if not isAlive(state) then continue end
		local podium = context.podiumForPlayer(bot)
		if not podium then continue end

		local enemies = enemiesForRound(bot, state, roundDef, pairings)
		local liveEnemies = {}
		for _, enemy in ipairs(enemies) do
			local model = buildEnemyModel(enemy)
			if model then
				placeEnemyModel(model, podium, enemy.col, enemy.row)
				EnemyTeleport.In(model)
				enemy.model = model
				liveEnemies[#liveEnemies + 1] = enemy
			end
		end
		activeByPlayer[bot] = { enemies = liveEnemies }
	end

	-- Spawn rival banners and notify clients of their opponent.
	local Matchmaker = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Match"):WaitForChild("Matchmaker"))
	local CombatOpponentSet = Remotes.Get("CombatOpponentSet")
	for _, player in ipairs(Players:GetPlayers()) do
		local state = PlayerState.Get(player)
		if not isAlive(state) then continue end
		local podium = context.podiumForPlayer(player)
		if not podium then continue end

		local opponentName, opponentKind
		if roundDef and roundDef.kind == "pvp" then
			opponentKind = "pvp"
			local opp = pairings and Matchmaker.PairFor(player, pairings)
			if opp and opp ~= Matchmaker.AI and opp.DisplayName then
				opponentName = opp.DisplayName
			else
				opponentName = "Ghost"
			end
		else
			opponentKind = "pve"
			opponentName = (roundDef and roundDef.label) or "Creeps"
		end

		local oppState = (pairings and pairings[player.UserId] ~= Matchmaker.AI)
			and pairings[player.UserId]
			and PlayerState.Get(pairings[player.UserId])
		local oppHp  = (oppState and oppState.health) or 100
		local maxHp  = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("Config")).Economy.StartingHealth

		local rivalModel = ArenaAvatar.BuildRival(podium.enemiesFolder, podium.boardCFrame, podium.bounds)
		ArenaAvatar.SetRival(rivalModel, { displayName = opponentName, hp = oppHp, maxHp = maxHp })
		rivalBanners[player] = rivalModel

		-- Mirror the opponent's patron figurine on the rival pedestal of
		-- our podium. PvP-only — PvE rounds leave the rival slot empty.
		if opponentKind == "pvp" and oppState and oppState.patron then
			local Arena = require(ServerScriptService:WaitForChild("World"):WaitForChild("Arena"))
			Arena.SetPatronStatue(podium, oppState.patron, { slot = "rival" })
		end

		CombatOpponentSet:FireClient(player, { name = opponentName, kind = opponentKind })
	end
end

function CombatService.EndCombat()
	combatLog:debug("combat_end")
	-- Clean up rival avatars
	for _, model in pairs(rivalBanners) do
		if model and model.Parent then
			model:Destroy()
		end
	end
	rivalBanners = {}

	-- Clear the rival patron figurine on every podium (PvP only spawned
	-- it; clearing unconditionally is cheap + safe).
	local Arena = require(ServerScriptService:WaitForChild("World"):WaitForChild("Arena"))
	for _, player in ipairs(Players:GetPlayers()) do
		local podium = context.podiumForPlayer and context.podiumForPlayer(player)
		if podium then Arena.ClearPatronStatue(podium, "rival") end
	end

	local EnemyTeleport = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Match"):WaitForChild("EnemyTeleport"))
	for _, active in pairs(activeByPlayer) do
		for _, enemy in ipairs(active.enemies) do
			if enemy.model and enemy.model.Parent then
				-- Fade + shrink, then destroy. Decorative; combat math has
				-- already concluded by the time we hit this path.
				EnemyTeleport.Out(enemy.model)
			end
		end
	end
	activeByPlayer = {}
end

function CombatService.GetEnemiesFor(player)
	local active = activeByPlayer[player]
	return active and active.enemies or nil
end

function CombatService.GetLastPairings()
	return CombatService._lastPairings
end

return CombatService
