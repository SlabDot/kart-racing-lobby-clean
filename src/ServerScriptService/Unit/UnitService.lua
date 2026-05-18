--[[
	Server-side unit lifecycle: spawn placeholder unit models and place them
	on bench slots or board hexes. Each unit has a server-assigned uid that
	the client uses to refer to it in move/sell requests.

	The visual is intentionally simple — a colored "torso" part with a
	BillboardGui name/cost label. Replace with real models later; the
	contract (uid + Position attributes) stays the same.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Champions = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))
local Hex = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Hex"))
local Items = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Items"))
local UnitOverhead = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("UnitOverhead"))
local Logger       = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Logger"))

local unitLog = Logger.scope("Unit")

local UnitService = {}

local nextUid = 0

local function newUid()
	nextUid = nextUid + 1
	return nextUid
end

local STAR_SCALE = { [1] = 1.0, [2] = 1.15, [3] = 1.35 }
local STAR_TINT  = { [1] = 0.00, [2] = 0.15, [3] = 0.30 }

--------------------------------------------------------------------------
-- Prefab lookup: ReplicatedStorage.Assets.Characters.Cost<N>.<id>/<Model>
--
-- Resolved lazily and cached so we don't pay tree-walk cost every spawn.
-- The first Model under the id folder wins (the plugin renames extras
-- to <id>_2, <id>_3… but any of them is fine for cloning).
--------------------------------------------------------------------------
local prefabCache = {}     -- [championId] = Model | false   (false = none found)
local missingWarned = {}   -- [championId] = true            (one warn per id)

local function findCharactersRoot()
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	return assets and assets:FindFirstChild("Characters")
end

local function findPrefabModel(championId, cost)
	if prefabCache[championId] ~= nil then
		return prefabCache[championId] or nil
	end

	local root = findCharactersRoot()
	if not root then
		prefabCache[championId] = false
		return nil
	end

	-- Try Cost<N>/<id> first (the layout the organizer plugin uses), then
	-- fall back to scanning every CostN folder in case ids were moved.
	local function pickFromIdFolder(idFolder)
		if not idFolder then return nil end
		for _, child in ipairs(idFolder:GetChildren()) do
			if child:IsA("Model") then return child end
		end
	end

	if cost then
		local costFolder = root:FindFirstChild("Cost" .. tostring(cost))
		local idFolder   = costFolder and costFolder:FindFirstChild(championId)
		local hit        = pickFromIdFolder(idFolder)
		if hit then
			prefabCache[championId] = hit
			return hit
		end
	end

	for _, costFolder in ipairs(root:GetChildren()) do
		local idFolder = costFolder:FindFirstChild(championId)
		local hit = pickFromIdFolder(idFolder)
		if hit then
			prefabCache[championId] = hit
			return hit
		end
	end

	prefabCache[championId] = false
	return nil
end

-- Apply uniform star scale to a prefab clone. Uses Model:ScaleTo when the
-- engine supports it (it has since 2022); otherwise no-ops gracefully.
local function applyStarScale(model, star)
	local s = STAR_SCALE[star] or 1
	if s == 1 then return end
	if typeof(model.ScaleTo) == "function" then
		model:ScaleTo(s)
	end
end

-- Anchor every part, kill collisions, ensure a sensible PrimaryPart so
-- PlaceVisual's lift math works regardless of how the rig was authored.
local function normalizePrefabClone(model)
	for _, d in ipairs(model:GetDescendants()) do
		if d:IsA("BasePart") then
			d.Anchored   = true
			d.CanCollide = false
			d.CanTouch   = false
			d.CanQuery   = false
			d.Massless   = true
		elseif d:IsA("Humanoid") then
			-- Strip Humanoids — they trigger Animate scripts and pathfinding
			-- we don't want on a static board piece. The visual stays.
			d:Destroy()
		elseif d:IsA("Script") or d:IsA("LocalScript") then
			d:Destroy()
		end
	end
	if not model.PrimaryPart then
		local hrp = model:FindFirstChild("HumanoidRootPart")
			or model:FindFirstChild("Torso")
			or model:FindFirstChild("UpperTorso")
			or model:FindFirstChildWhichIsA("BasePart", true)
		if hrp then model.PrimaryPart = hrp end
	end
end

-- Thin wrapper kept for any external caller that still references it. New
-- code should require UnitOverhead directly from ReplicatedStorage.
function UnitService.AttachOverhead(body, displayName, star, opts)
	opts = opts or {}
	opts.displayName = displayName
	return UnitOverhead.Attach(body, opts)
end

local function attachStarHighlight(model, star)
	if star < 2 then return end
	local highlight = Instance.new("Highlight")
	highlight.FillTransparency    = 1
	highlight.OutlineColor        = star == 3 and Color3.fromRGB(255, 215, 0) or Color3.fromRGB(180, 220, 255)
	highlight.OutlineTransparency = 0.2
	highlight.Parent              = model
end

local function buildPrefabModel(prefab, champDef, star)
	local model = prefab:Clone()
	model.Name = champDef.id
	normalizePrefabClone(model)
	applyStarScale(model, star)
	attachStarHighlight(model, star)

	local anchor = model.PrimaryPart
	if anchor then
		UnitOverhead.Attach(anchor, {
			displayName = champDef.name .. " " .. string.rep("★", star),
			side = "player",
		})
	end

	model:SetAttribute("ChampionId", champDef.id)
	model:SetAttribute("Star", star)
	return model
end

local function buildPlaceholderModel(champDef, star)
	local model = Instance.new("Model")
	model.Name = champDef.id

	local scale = STAR_SCALE[star] or 1
	local body = Instance.new("Part")
	body.Name = "Body"
	body.Anchored = true
	body.CanCollide = false
	body.Size = Vector3.new(3 * scale, 5 * scale, 3 * scale)
	local tint = STAR_TINT[star] or 0
	body.Color = champDef.color:Lerp(Color3.new(1, 1, 1), tint)
	body.Material = star >= 2 and Enum.Material.Neon or Enum.Material.SmoothPlastic
	body.Parent = model
	model.PrimaryPart = body

	attachStarHighlight(model, star)

	UnitOverhead.Attach(body, {
		displayName = champDef.name .. " " .. string.rep("★", star),
		side = "player",
	})

	model:SetAttribute("ChampionId", champDef.id)
	model:SetAttribute("Star", star)
	return model
end

local function buildModel(champDef, star)
	star = star or 1
	local prefab = findPrefabModel(champDef.id, champDef.cost)
	if prefab then
		return buildPrefabModel(prefab, champDef, star)
	end
	if not missingWarned[champDef.id] then
		missingWarned[champDef.id] = true
		unitLog:warn("no prefab for %s — falling back to placeholder block (expected at Assets/Characters/Cost%d/%s/)",
			champDef.id, champDef.cost or 0, champDef.id)
	end
	return buildPlaceholderModel(champDef, star)
end

function UnitService.Spawn(podium, championId, location, star)
	-- location: { kind = "bench", index = n } | { kind = "board", col, row }
	local champ = Champions.Get(championId)
	if not champ then return nil end
	star = star or 1
	local model = buildModel(champ, star)

	UnitService.PlaceVisual(podium, model, location)
	model.Parent = podium.unitsFolder

	local uid = newUid()
	model:SetAttribute("Uid", uid)
	return { uid = uid, championId = championId, star = star, model = model, location = location }
end

function UnitService.PlaceVisual(podium, model, location)
	-- Lift = half model height + small clearance so the unit sits *on top* of
	-- the tile/slot regardless of star size or prefab proportions. Uses the
	-- bounding box (not PrimaryPart.Size) because humanoid rigs put the
	-- PrimaryPart at the root, not at the center of the mesh.
	local _, size = model:GetBoundingBox()
	local halfH = (size and size.Y or 5) / 2
	local lift = halfH + 0.3

	local boardCF = podium.boardCFrame
	if location.kind == "bench" then
		local slot = podium.benchSlots[location.index]
		if not slot then return end
		local pos = slot.Position + Vector3.new(0, lift, 0)
		model:PivotTo(CFrame.new(pos))
	elseif location.kind == "board" then
		local localPos = Hex.GridToLocal(location.col, location.row)
		local pos = (boardCF * CFrame.new(localPos.X, lift, localPos.Z)).Position
		model:PivotTo(CFrame.new(pos))
	end

	-- Stamp the unit's current location on the model so the client's drag
	-- raycast can resolve "dropped on another unit" → that unit's slot, for
	-- swap support. Clear the unused axis to avoid stale reads.
	model:SetAttribute("LocKind", location.kind)
	if location.kind == "bench" then
		model:SetAttribute("LocIndex", location.index)
		model:SetAttribute("LocCol", nil)
		model:SetAttribute("LocRow", nil)
	elseif location.kind == "board" then
		model:SetAttribute("LocCol", location.col)
		model:SetAttribute("LocRow", location.row)
		model:SetAttribute("LocIndex", nil)
	end
end

function UnitService.Destroy(unit)
	if unit and unit.model then
		unit.model:Destroy()
	end
end

-- Shared: clone the prefab (or nil if none) for a champion id. Used by
-- CombatService to spawn enemy mirrors with the same anime visuals.
function UnitService.ClonePrefab(championId, cost, star)
	local prefab = findPrefabModel(championId, cost)
	if not prefab then return nil end
	local model = prefab:Clone()
	model.Name = championId
	normalizePrefabClone(model)
	applyStarScale(model, star or 1)
	return model
end

-- Write the unit's equipped items onto the model as a CSV attribute (for
-- legacy / external readers) and paint the 3 squares via UnitOverhead.
function UnitService.UpdateItemsAttribute(model, items)
	if not model then return end
	local list = {}
	if items then
		for _, id in ipairs(items) do
			if id then table.insert(list, tostring(id)) end
		end
	end
	model:SetAttribute("Items", table.concat(list, ","))
	UnitOverhead.SetItems(model, list)
end

return UnitService
