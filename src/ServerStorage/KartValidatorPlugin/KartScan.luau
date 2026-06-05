--!nonstrict
-- nonstrict: Studio plugin support module; plugin/Studio APIs aren't in Luau's strict defs.
--@title: KartScan
--[[@description:
	Pure scan / resolve helpers extracted from KartValidator.plugin. Owns the
	single-pass model scan (gathering BaseParts, attachments, wheels, seat, etc.),
	the selection->Model resolver, and the mount-attachment finder. Reads names
	from the sibling PartNames.config; never hard-codes one. Studio-only.
]]

local Selection = game:GetService("Selection")

local configModule = script.Parent and script.Parent:FindFirstChild("PartNames.config")
if not configModule or not configModule:IsA("ModuleScript") then
	error(
		"[KartValidator] KartScan could not find the sibling ModuleScript \"PartNames.config\". "
			.. "Keep KartScan and PartNames.config together under one folder."
	)
end
local config = require(configModule)

local KartScan = {}

-- Scan: one pass over the model, gathering everything the checks need.

export type Scan = {
	model: Model,
	baseParts: { BasePart },
	byName: { [string]: { BasePart } }, -- name -> all baseparts with that name
	attachments: { Attachment },
	primaryPart: BasePart?,
	wheels: { BasePart },
	steeringWheel: BasePart?,
	seat: Instance?,
	seatCount: number,
}

-- Resolve the single Model the user means (selected Model, or adopt a selected
-- BasePart's nearest Model ancestor). Returns nil + reason when ambiguous/wrong.
function KartScan.resolveModel(): (Model?, string?)
	local sel = Selection:Get()
	if #sel == 0 then
		return nil, "nothing selected -- select the kart Model in the Explorer"
	end
	if #sel > 1 then
		return nil, string.format("%d items selected -- select exactly ONE kart Model", #sel)
	end

	local inst = sel[1]
	if inst:IsA("Model") then
		return inst, nil
	end

	if inst:IsA("BasePart") then
		local model = inst:FindFirstAncestorOfClass("Model")
		if model then
			return model, string.format("(adopted Model \"%s\" from selected part \"%s\")", model.Name, inst.Name)
		end
		return nil, string.format("selected \"%s\" is a BasePart with no Model ancestor", inst.Name)
	end

	return nil, string.format("selected \"%s\" is a %s, not a Model", inst.Name, inst.ClassName)
end

local function nameMatchesPattern(name: string, pattern: string): boolean
	-- Guard a bad pattern so a config typo doesn't error the whole plugin.
	local ok, matched = pcall(function()
		return string.match(name, pattern) ~= nil
	end)
	return ok and matched == true
end

function KartScan.scanModel(model: Model): Scan
	local baseParts: { BasePart } = {}
	local byName: { [string]: { BasePart } } = {}
	local attachments: { Attachment } = {}
	local wheels: { BasePart } = {}
	local seatCount = 0
	local seat: Instance? = nil

	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			table.insert(baseParts, d)
			local bucket = byName[d.Name]
			if not bucket then
				bucket = {}
				byName[d.Name] = bucket
			end
			table.insert(bucket, d)
		elseif d:IsA("Attachment") then
			table.insert(attachments, d)
		end
		if d:IsA("Seat") or d:IsA("VehicleSeat") then
			seatCount += 1
			if not seat then
				seat = d
			end
		end
	end

	-- Primary part by configured name.
	local primaryPart: BasePart? = nil
	do
		local bucket = byName[config.primaryPart]
		if bucket and bucket[1] then
			primaryPart = bucket[1]
		end
	end

	-- Wheels: explicit names OR pattern.
	if config.wheels.mode == "names" then
		for _, wname in config.wheels.names do
			local bucket = byName[wname]
			if bucket then
				for _, p in bucket do
					table.insert(wheels, p)
				end
			end
		end
	else
		for _, p in baseParts do
			if nameMatchesPattern(p.Name, config.wheels.pattern) then
				table.insert(wheels, p)
			end
		end
	end

	-- Steering wheel.
	local steeringWheel: BasePart? = nil
	if config.steeringWheel ~= "" then
		local bucket = byName[config.steeringWheel]
		if bucket and bucket[1] then
			steeringWheel = bucket[1]
		end
	end

	return {
		model = model,
		baseParts = baseParts,
		byName = byName,
		attachments = attachments,
		primaryPart = primaryPart,
		wheels = wheels,
		steeringWheel = steeringWheel,
		seat = seat,
		seatCount = seatCount,
	}
end

-- Find an attachment by name (optionally constrained to a parent BasePart name).
-- Returns the attachment and whether the parent matched expectation.
function KartScan.findMount(scan: Scan, spec): (Attachment?, boolean)
	for _, att in scan.attachments do
		if att.Name == spec.name then
			if spec.expectedParent == nil then
				return att, true
			end
			local parent = att.Parent
			local parentOk = parent ~= nil and parent.Name == spec.expectedParent
			return att, parentOk
		end
	end
	return nil, false
end

return KartScan
