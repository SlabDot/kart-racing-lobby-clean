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

local kartScanModule = script.Parent and script.Parent:FindFirstChild("KartScan")
if not kartScanModule or not kartScanModule:IsA("ModuleScript") then
	error(
		"[KartValidator] Could not find the sibling ModuleScript \"KartScan\". "
			.. "Keep KartValidator.plugin and KartScan together under one folder."
	)
end
local KartScan = require(kartScanModule)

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

-- Is `part` rigidly joined to `body` via a WeldConstraint or Weld/Motor6D
-- referencing both? Checks joints parented anywhere under the model that
-- reference the pair (constraints don't have to live on the Body).
local function isWeldedTo(scan: KartScan.Scan, part: BasePart, body: BasePart): boolean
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
	scan: KartScan.Scan?,
	failCount: number,
	warnCount: number,
}

local function runCheck(): CheckResult
	header("CHECK KART")

	local model, note = KartScan.resolveModel()
	if not model then
		checkItem("Selection is a kart Model", false, note)
		line("FAIL -- fix the selection and try again.")
		return { pass = false, scan = nil, failCount = 1, warnCount = 0 }
	end
	if note then
		line(note)
	end
	checkItem("Selection is a Model", true, string.format("\"%s\"", model.Name))

	local scan = KartScan.scanModel(model)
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
		local att, parentOk = KartScan.findMount(scan, spec)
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
local function clearStaleJoints(scan: KartScan.Scan, body: BasePart)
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

	local model, note = KartScan.resolveModel()
	if not model then
		line(string.format("%s ABORT -- %s", CROSS, note))
		return
	end
	if note then
		line(note)
	end

	local scan = KartScan.scanModel(model)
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
			local att = KartScan.findMount(scan, spec)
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

-- Anchor / un-anchor every BasePart in the kart (quick in-place editing toggle).
-- Undoable. Anchoring a template before moving it stops the rig from drifting.
local function setAnchored(anchored: boolean)
	local model, note = KartScan.resolveModel()
	if not model then
		line(string.format("%s %s", CROSS, note or "no model selected"))
		return
	end
	if note then line(note) end
	local scan = KartScan.scanModel(model)

	local recording = ChangeHistoryService:TryBeginRecording(
		"KartValidator.Anchor",
		if anchored then "Anchor Kart" else "Un-anchor Kart")
	if not recording then
		line(string.format("%s ABORT -- could not begin a ChangeHistory recording.", CROSS))
		return
	end
	local changed = 0
	local ok, err = pcall(function()
		for _, part in scan.baseParts do
			if part.Anchored ~= anchored then
				part.Anchored = anchored
				changed += 1
			end
		end
	end)
	ChangeHistoryService:FinishRecording(
		recording,
		if ok then Enum.FinishRecordingOperation.Commit else Enum.FinishRecordingOperation.Cancel)
	if ok then
		line(string.format("%s %s %d part(s) in \"%s\".",
			TICK, if anchored then "anchored" else "un-anchored", changed, model.Name))
	else
		warn(string.format("%s anchor failed: %s", LOG_PREFIX, tostring(err)))
	end
end

-- Create stubs for everything the config says the kart NEEDS but is missing:
-- PrimaryPart, required parts, named wheels, seat, steering wheel, and every mount
-- Attachment (parented to its expected Body part). Undoable; selects what it made.
local function addMissing()
	local model, note = KartScan.resolveModel()
	if not model then
		line(string.format("%s %s", CROSS, note or "no model selected"))
		return
	end
	if note then line(note) end
	local scan = KartScan.scanModel(model)

	local recording = ChangeHistoryService:TryBeginRecording(
		"KartValidator.AddMissing", "Add missing kart parts")
	if not recording then
		line(string.format("%s ABORT -- could not begin a ChangeHistory recording.", CROSS))
		return
	end

	local created: { Instance } = {}
	local ok, err = pcall(function()
		local function stubPart(name: string, size: Vector3): BasePart
			local p = Instance.new("Part")
			p.Name = name
			p.Size = size
			p.Anchored = true
			p.CanCollide = false
			p.Transparency = 0.5
			p.Parent = model
			table.insert(created, p)
			return p
		end

		-- PrimaryPart / Body.
		local body = scan.primaryPart
		if not body then
			body = stubPart(config.primaryPart, Vector3.new(6, 2, 12))
			body.Transparency = 0
			model.PrimaryPart = body
		end

		-- Required parts (Body handled above).
		for _, reqName in config.requiredParts do
			if reqName ~= config.primaryPart and not scan.byName[reqName] then
				stubPart(reqName, Vector3.new(2, 2, 2))
			end
		end

		-- Named wheels (pattern-mode names can't be inferred -- reported below).
		if config.wheels.mode == "names" then
			for _, wname in config.wheels.names do
				if not scan.byName[wname] then
					local w = stubPart(wname, Vector3.new(1, 2, 2))
					w.Shape = Enum.PartType.Cylinder
				end
			end
		end

		-- Seat.
		if config.seat ~= "" and not scan.seat then
			local seat = Instance.new("Seat")
			seat.Name = config.seat
			seat.Size = Vector3.new(2, 1, 2)
			seat.Anchored = true
			seat.Parent = model
			table.insert(created, seat)
		end

		-- Steering wheel.
		if config.steeringWheel ~= "" and not scan.steeringWheel then
			local sw = stubPart(config.steeringWheel, Vector3.new(0.3, 2, 2))
			sw.Shape = Enum.PartType.Cylinder
		end

		-- Mount attachments, parented to their expected Body part (fallback: PrimaryPart).
		local existingAtt: { [string]: boolean } = {}
		for _, a in scan.attachments do existingAtt[a.Name] = true end
		for _, spec in config.mounts do
			if not existingAtt[spec.name] then
				local parent: BasePart? = body
				if spec.expectedParent and scan.byName[spec.expectedParent] then
					parent = scan.byName[spec.expectedParent][1]
				end
				if parent then
					local att = Instance.new("Attachment")
					att.Name = spec.name
					att.Parent = parent
					table.insert(created, att)
				end
			end
		end
	end)

	ChangeHistoryService:FinishRecording(
		recording,
		if ok and #created > 0 then Enum.FinishRecordingOperation.Commit else Enum.FinishRecordingOperation.Cancel)

	if not ok then
		warn(string.format("%s add-missing failed: %s", LOG_PREFIX, tostring(err)))
		return
	end
	if #created == 0 then
		line(string.format("%s nothing missing -- kart already has every configured part.", TICK))
		return
	end
	Selection:Set(created)
	line(string.format("%s created %d missing item(s) in \"%s\" (selected). Position them, then Build Kart.",
		TICK, #created, model.Name))
	if config.wheels.mode == "pattern" then
		line(string.format("%s wheels use pattern \"%s\" -- can't auto-name; add wheels by hand.",
			DASH, config.wheels.pattern))
	end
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

local addMissingButton = toolbar:CreateButton(
	"Add Missing",
	"Create stubs for every configured part the kart is missing (PrimaryPart, parts, named wheels, seat, steering wheel, mount Attachments). Undoable.",
	"rbxasset://textures/ui/GuiImagePlaceholder.png"
)
addMissingButton.ClickableWhenViewportHidden = true

local anchorButton = toolbar:CreateButton(
	"Anchor",
	"Anchor every BasePart in the selected kart (edit-in-place). Undoable.",
	"rbxasset://textures/ui/GuiImagePlaceholder.png"
)
anchorButton.ClickableWhenViewportHidden = true

local unanchorButton = toolbar:CreateButton(
	"Un-anchor",
	"Un-anchor every BasePart in the selected kart. Undoable.",
	"rbxasset://textures/ui/GuiImagePlaceholder.png"
)
unanchorButton.ClickableWhenViewportHidden = true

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
wrap(addMissingButton, addMissing)
wrap(anchorButton, function() setAnchored(true) end)
wrap(unanchorButton, function() setAnchored(false) end)

line(string.format("loaded. Config: primaryPart=\"%s\", wheels mode=\"%s\". Edit PartNames.config to retarget.",
	config.primaryPart, config.wheels.mode))
