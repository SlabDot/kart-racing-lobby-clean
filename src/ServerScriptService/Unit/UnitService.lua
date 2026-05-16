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

local UnitService = {}

local nextUid = 0

local function newUid()
	nextUid = nextUid + 1
	return nextUid
end

local STAR_SCALE = { [1] = 1.0, [2] = 1.15, [3] = 1.35 }
local STAR_TINT  = { [1] = 0.00, [2] = 0.15, [3] = 0.30 }

-- Thin wrapper kept for any external caller that still references it. New
-- code should require UnitOverhead directly from ReplicatedStorage.
function UnitService.AttachOverhead(body, displayName, star, opts)
	opts = opts or {}
	opts.displayName = displayName
	return UnitOverhead.Attach(body, opts)
end

local function buildModel(champDef, star)
	local model = Instance.new("Model")
	model.Name = champDef.id
	star = star or 1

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

	if star >= 2 then
		local highlight = Instance.new("Highlight")
		highlight.FillTransparency = 1
		highlight.OutlineColor = star == 3 and Color3.fromRGB(255, 215, 0) or Color3.fromRGB(180, 220, 255)
		highlight.OutlineTransparency = 0.2
		highlight.Parent = model
	end

	UnitOverhead.Attach(body, {
		displayName = champDef.name .. " " .. string.rep("★", star),
		side = "player",
	})

	model:SetAttribute("ChampionId", champDef.id)
	model:SetAttribute("Star", star)
	return model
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
	-- Lift = half body height + small clearance so the unit sits *on top* of
	-- the tile/slot regardless of star size (1/2/3-star use different scales).
	local body = model.PrimaryPart
	local halfH = (body and body.Size.Y or 5) / 2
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
