--!nonstrict
-- nonstrict: Studio plugin; `plugin` + plugin APIs aren't in Luau's strict defs.
--@title: KartValidator.plugin
--[[@description:
	Studio plugin to check / build / validate a kart Model. Three toolbar buttons:
	Check Kart (PASS/FAIL checklist), Build Kart (weld every BasePart to the Body
	via WeldConstraint, set PrimaryPart + flags per config, undoable), and Full
	Report (Check + weld/mass/wheel/mount stats). All names live in the sibling
	PartNames.config; this script never hard-codes one. Studio-only.
]]

local Selection = game:GetService("Selection")
local ChangeHistoryService = game:GetService("ChangeHistoryService")

local configModule = script.Parent and script.Parent:FindFirstChild("PartNames.config")
if not configModule or not configModule:IsA("ModuleScript") then
	error(
		"[KartValidator] Could not find the sibling ModuleScript \"PartNames.config\". "
			.. "Keep KartValidator.plugin and PartNames.config together under one folder. "
			.. "(See README -> Install.)"
	)
end
local config = require(configModule)

local PLUGIN_NAME = "Kart Validator"
local LOG_PREFIX = "[KartValidator]"
local TICK = "\u{2713}" -- ✓
local CROSS = "\u{2717}" -- ✗
local DASH = "\u{2022}" -- •

-- Output helpers

local function line(msg: string)
	print(string.format("%s %s", LOG_PREFIX, msg))
end

local function header(title: string)
	print("")
	print(string.format("%s ===== %s =====", LOG_PREFIX, title))
end

-- Returns true if `pass`, also prints the checklist row.
local function checkItem(label: string, pass: boolean, detail: string?): boolean
	local mark = if pass then TICK else CROSS
	if detail and detail ~= "" then
		print(string.format("%s  %s  %s -- %s", LOG_PREFIX, mark, label, detail))
	else
		print(string.format("%s  %s  %s", LOG_PREFIX, mark, label))
	end
	return pass
end

local function infoRow(label: string, detail: string)
	print(string.format("%s  %s  %s: %s", LOG_PREFIX, DASH, label, detail))
end

local function vecStr(v: Vector3): string
	return string.format("(%.2f, %.2f, %.2f)", v.X, v.Y, v.Z)
end

-- Resolve the single Model the user means (selected Model, or adopt a selected
-- BasePart's nearest Model ancestor). Returns nil + reason when ambiguous/wrong.
local function resolveModel(): (Model?, string?)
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

-- Scan: one pass over the model, gathering everything the checks need.

type Scan = {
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

local function nameMatchesPattern(name: string, pattern: string): boolean
	-- Guard a bad pattern so a config typo doesn't error the whole plugin.
	local ok, matched = pcall(function()
		return string.match(name, pattern) ~= nil
	end)
	return ok and matched == true
end

local function scanModel(model: Model): Scan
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
local function findMount(scan: Scan, spec): (Attachment?, boolean)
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

-- Is `part` rigidly joined to `body` via a WeldConstraint or Weld/Motor6D
-- referencing both? Checks joints parented anywhere under the model that
-- reference the pair (constraints don't have to live on the Body).
local function isWeldedTo(scan: Scan, part: BasePart, body: BasePart): boolean
	if part == body then
		return true
	end
	for _, d in scan.model:GetDescendants() do
		if d:IsA("WeldConstraint") then
			local a, b = d.Part0, d.Part1
			if (a == part and b == body) or (a == body and b == part) then
				return true
			end
		elseif d:IsA("Weld") or d:IsA("Motor6D") or d:IsA("Snap") then
			local a, b = d.Part0, d.Part1
			if (a == part and b == body) or (a == body and b == part) then
				return true
			end
		end
	end
	return false
end

-- CHECK

type CheckResult = {
	pass: boolean,
	scan: Scan?,
	failCount: number,
	warnCount: number,
}

local function runCheck(): CheckResult
	header("CHECK KART")

	local model, note = resolveModel()
	if not model then
		checkItem("Selection is a kart Model", false, note)
		line("FAIL -- fix the selection and try again.")
		return { pass = false, scan = nil, failCount = 1, warnCount = 0 }
	end
	if note then
		line(note)
	end
	checkItem("Selection is a Model", true, string.format("\"%s\"", model.Name))

	local scan = scanModel(model)
	local fails = 0
	local warns = 0

	local function fail(label: string, ok: boolean, detail: string?)
		if not checkItem(label, ok, detail) then
			fails += 1
		end
	end
	-- Soft check: prints a cross but counts as a WARNING, not a hard fail.
	local function soft(label: string, ok: boolean, detail: string?)
		if not checkItem(label, ok, detail) then
			warns += 1
		end
	end

	-- Has any BaseParts at all.
	fail("Model contains BaseParts", #scan.baseParts > 0,
		string.format("%d found", #scan.baseParts))

	-- PrimaryPart present (the configured Body).
	local body = scan.primaryPart
	fail(string.format("Has \"%s\" part (PrimaryPart)", config.primaryPart), body ~= nil,
		if body then nil else string.format("no BasePart named \"%s\"", config.primaryPart))

	-- Model.PrimaryPart is set AND points at the configured Body.
	if body then
		local pp = model.PrimaryPart
		soft("Model.PrimaryPart is set to Body",
			pp == body,
			if pp == nil then "PrimaryPart is nil -- Build will set it"
			elseif pp ~= body then string.format("PrimaryPart is \"%s\", expected \"%s\"", pp.Name, config.primaryPart)
			else nil)
	end

	-- Other required parts.
	for _, reqName in config.requiredParts do
		if reqName == config.primaryPart then
			continue -- already covered by the PrimaryPart check
		end
		local bucket = scan.byName[reqName]
		fail(string.format("Required part \"%s\" present", reqName), bucket ~= nil and #bucket > 0)
	end

	-- Wheels.
	do
		local desc = if config.wheels.mode == "names"
			then string.format("names {%s}", table.concat(config.wheels.names, ", "))
			else string.format("pattern \"%s\"", config.wheels.pattern)
		fail(string.format("Wheels found (%s)", desc),
			#scan.wheels >= config.wheels.minCount,
			string.format("%d found, need >= %d", #scan.wheels, config.wheels.minCount))
	end

	-- Steering wheel.
	if config.steeringWheel ~= "" then
		fail(string.format("Steering wheel \"%s\" present", config.steeringWheel),
			scan.steeringWheel ~= nil)
	end

	-- Seat.
	if config.seat ~= "" then
		local namedSeat = scan.byName[config.seat]
		local hasNamedSeat = namedSeat ~= nil and #namedSeat > 0
		-- Pass if either the named seat exists OR any Seat/VehicleSeat exists.
		soft(string.format("Driver seat present (\"%s\" or any Seat)", config.seat),
			hasNamedSeat or scan.seatCount > 0,
			string.format("%d Seat/VehicleSeat in model", scan.seatCount))
	end

	-- VFX mount attachments.
	for _, spec in config.mounts do
		local att, parentOk = findMount(scan, spec)
		local found = att ~= nil
		local detail: string? = nil
		if found and not parentOk and spec.expectedParent then
			detail = string.format("found but parented to \"%s\", expected \"%s\"",
				(att :: Attachment).Parent and (att :: Attachment).Parent.Name or "?",
				spec.expectedParent)
		elseif not found then
			detail = "attachment missing"
		end
		local label = string.format("Mount attachment \"%s\"%s", spec.name,
			if spec.expectedParent then string.format(" on \"%s\"", spec.expectedParent) else "")
		if spec.required then
			fail(label, found and parentOk, detail)
		else
			soft(label .. " (optional)", found and parentOk, detail)
		end
	end

	-- Every BasePart welded to Body.
	if body then
		local unwelded: { string } = {}
		for _, p in scan.baseParts do
			if p ~= body and not isWeldedTo(scan, p, body) then
				table.insert(unwelded, p.Name)
			end
		end
		fail("Every BasePart welded to Body",
			#unwelded == 0,
			if #unwelded == 0 then string.format("%d part(s) joined", #scan.baseParts - 1)
			else string.format("%d not welded: %s", #unwelded, table.concat(unwelded, ", ")))
	end

	-- Loose / unanchored geometry. Body should be anchored (build flag),
	-- every other part should NOT be anchored (so welds drive it).
	if body then
		soft(string.format("Body \"%s\" anchored", config.primaryPart),
			body.Anchored == config.build.anchorBody,
			string.format("Anchored=%s, config expects %s", tostring(body.Anchored), tostring(config.build.anchorBody)))

		local strayAnchored: { string } = {}
		for _, p in scan.baseParts do
			if p ~= body and p.Anchored then
				table.insert(strayAnchored, p.Name)
			end
		end
		soft("No stray anchored non-Body parts",
			#strayAnchored == 0,
			if #strayAnchored == 0 then nil
			else string.format("%d anchored: %s", #strayAnchored, table.concat(strayAnchored, ", ")))
	end

	-- Duplicate names.
	do
		local dups: { string } = {}
		for name, bucket in scan.byName do
			if #bucket > 1 then
				table.insert(dups, string.format("%s x%d", name, #bucket))
			end
		end
		table.sort(dups)
		soft("No duplicate BasePart names",
			#dups == 0,
			if #dups == 0 then nil else table.concat(dups, ", "))
	end

	-- Summary line.
	print("")
	if fails == 0 then
		line(string.format("RESULT: %s PASS  (%d warning%s)", TICK, warns, if warns == 1 then "" else "s"))
	else
		line(string.format("RESULT: %s FAIL  (%d failure%s, %d warning%s)",
			CROSS, fails, if fails == 1 then "" else "s", warns, if warns == 1 then "" else "s"))
	end

	return { pass = fails == 0, scan = scan, failCount = fails, warnCount = warns }
end

-- BUILD

-- Strip Body<->part WeldConstraints before a rebuild so stale joints don't pile up
-- (the rebuild re-creates them).
local function clearStaleJoints(scan: Scan, body: BasePart)
	if not config.build.clearStaleWelds then
		return
	end
	local toRemove: { Instance } = {}
	for _, d in scan.model:GetDescendants() do
		if d:IsA("WeldConstraint") then
			local a, b = d.Part0, d.Part1
			local touchesBody = a == body or b == body
			if touchesBody then
				table.insert(toRemove, d)
			end
		end
	end
	for _, d in toRemove do
		d:Destroy()
	end
end

local function buildKart()
	header("BUILD KART")

	local model, note = resolveModel()
	if not model then
		line(string.format("%s ABORT -- %s", CROSS, note))
		return
	end
	if note then
		line(note)
	end

	local scan = scanModel(model)
	local body = scan.primaryPart
	if not body then
		line(string.format("%s ABORT -- no BasePart named \"%s\" to weld to. Set config.primaryPart or rename the part.",
			CROSS, config.primaryPart))
		return
	end

	-- Warn (but proceed) on missing required parts / wheels.
	for _, reqName in config.requiredParts do
		if reqName ~= config.primaryPart and not scan.byName[reqName] then
			line(string.format("%s WARN -- required part \"%s\" missing; building anyway.", DASH, reqName))
		end
	end
	if #scan.wheels < config.wheels.minCount then
		line(string.format("%s WARN -- only %d wheel(s), config wants >= %d; building anyway.",
			DASH, #scan.wheels, config.wheels.minCount))
	end

	local recording = ChangeHistoryService:TryBeginRecording("KartValidator.Build", "Build Kart (weld to Body)")
	if not recording then
		line(string.format("%s ABORT -- could not begin a ChangeHistory recording (another recording in progress?).", CROSS))
		return
	end

	local ok, err = pcall(function()
		clearStaleJoints(scan, body)

		local weldCount = 0
		local collideOn = 0
		local collideOff = 0
		local unanchored = 0

		-- PrimaryPart.
		model.PrimaryPart = body

		-- Body flags.
		body.Anchored = config.build.anchorBody
		if config.build.canCollidePolicy == "bodyOnly" then
			body.CanCollide = true
		end

		for _, part in scan.baseParts do
			if part == body then
				continue
			end

			-- Pins at current relative CFrame; no geometry is moved.
			local weld = Instance.new("WeldConstraint")
			weld.Name = "KV_Weld_" .. part.Name
			weld.Part0 = body
			weld.Part1 = part
			weld.Parent = body
			weldCount += 1

			-- Anchoring: welded parts must be un-anchored to follow the Body.
			if config.build.unanchorNonBody and part.Anchored then
				part.Anchored = false
				unanchored += 1
			end

			-- Collision policy.
			if config.build.canCollidePolicy == "off" then
				part.CanCollide = false
				collideOff += 1
			elseif config.build.canCollidePolicy == "bodyOnly" then
				part.CanCollide = false
				collideOff += 1
			end
		end

		if config.build.canCollidePolicy == "bodyOnly" then
			collideOn = 1 -- the Body
		end

		line(string.format("%s welded %d part(s) to \"%s\" via WeldConstraint (Part0=Body).",
			TICK, weldCount, body.Name))
		line(string.format("%s PrimaryPart set to \"%s\".", TICK, body.Name))
		line(string.format("%s Body.Anchored = %s; un-anchored %d non-Body part(s).",
			TICK, tostring(body.Anchored), unanchored))
		if config.build.canCollidePolicy ~= "leave" then
			line(string.format("%s CanCollide policy \"%s\": %d off, %d on.",
				TICK, config.build.canCollidePolicy, collideOff, collideOn))
		else
			line(string.format("%s CanCollide left untouched (policy \"leave\").", DASH))
		end
	end)

	if ok then
		ChangeHistoryService:FinishRecording(recording, Enum.FinishRecordingOperation.Commit)
		line(string.format("%s BUILD COMPLETE -- undoable (Ctrl+Z).", TICK))
	else
		ChangeHistoryService:FinishRecording(recording, Enum.FinishRecordingOperation.Cancel)
		line(string.format("%s BUILD FAILED -- changes rolled back. Error: %s", CROSS, tostring(err)))
	end
end

-- FULL REPORT

local function fullReport()
	local result = runCheck()
	local scan = result.scan
	if not scan then
		return
	end

	header("FULL REPORT")
	local model = scan.model
	local body = scan.primaryPart

	-- Counts.
	infoRow("BaseParts", tostring(#scan.baseParts))
	infoRow("Attachments", tostring(#scan.attachments))
	infoRow("Wheels matched", tostring(#scan.wheels))
	infoRow("Seats", tostring(scan.seatCount))

	local weldCount = 0
	for _, d in model:GetDescendants() do
		if d:IsA("WeldConstraint") then
			weldCount += 1
		end
	end
	infoRow("WeldConstraints", tostring(weldCount))

	local totalMass = 0
	for _, p in scan.baseParts do
		totalMass += p.Mass
	end
	infoRow("Total part mass", string.format("%.3f", totalMass))
	if body then
		local okm, am = pcall(function()
			return body.AssemblyMass
		end)
		if okm and typeof(am) == "number" then
			infoRow("Body.AssemblyMass", string.format("%.3f", am))
		end
	end

	-- Bounding box.
	do
		local okbb, _, size = pcall(function()
			return model:GetBoundingBox()
		end)
		if okbb and typeof(size) == "Vector3" then
			infoRow("Bounding box size", vecStr(size))
		end
	end

	-- Wheel world positions (sorted by name for stable output).
	if #scan.wheels > 0 then
		print("")
		line("Wheel positions (world):")
		local wheels = table.clone(scan.wheels)
		table.sort(wheels, function(a, b)
			return a.Name < b.Name
		end)
		for _, w in wheels do
			infoRow(w.Name, vecStr(w.Position))
		end
	end

	-- Mount attachment world positions -- for placing VFX exactly.
	if #config.mounts > 0 then
		print("")
		line("Mount attachment world positions (for VFX placement):")
		for _, spec in config.mounts do
			local att = findMount(scan, spec)
			if att then
				local wp = att.WorldPosition
				local parentName = att.Parent and att.Parent.Name or "?"
				infoRow(spec.name, string.format("%s  on \"%s\"", vecStr(wp), parentName))
			else
				infoRow(spec.name, "MISSING")
			end
		end
	end

	print("")
	line("END OF REPORT")
end

-- Toolbar / buttons

local toolbar = plugin:CreateToolbar(PLUGIN_NAME)

local checkButton = toolbar:CreateButton(
	"Check Kart",
	"Validate the selected kart Model and print a PASS/FAIL checklist to Output.",
	"rbxasset://textures/ui/GuiImagePlaceholder.png"
)
checkButton.ClickableWhenViewportHidden = true

local buildButton = toolbar:CreateButton(
	"Build Kart",
	"Weld every BasePart to the Body (WeldConstraint Part0=Body), set PrimaryPart, anchor/collide per config. Undoable.",
	"rbxasset://textures/ui/GuiImagePlaceholder.png"
)
buildButton.ClickableWhenViewportHidden = true

local reportButton = toolbar:CreateButton(
	"Full Report",
	"Run Check plus a summary: weld count, mass, wheel positions, and mount world positions for VFX placement.",
	"rbxasset://textures/ui/GuiImagePlaceholder.png"
)
reportButton.ClickableWhenViewportHidden = true

-- Buttons stay visually "pressed" until reset.
local function wrap(button, fn)
	button.Click:Connect(function()
		local ok, err = pcall(fn)
		if not ok then
			warn(string.format("%s internal error: %s", LOG_PREFIX, tostring(err)))
		end
		button:SetActive(false)
	end)
end

wrap(checkButton, runCheck)
wrap(buildButton, buildKart)
wrap(reportButton, fullReport)

line(string.format("loaded. Config: primaryPart=\"%s\", wheels mode=\"%s\". Edit PartNames.config to retarget.",
	config.primaryPart, config.wheels.mode))
