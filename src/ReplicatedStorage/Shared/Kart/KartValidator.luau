--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: KartValidator
--[[
	Structural validator for kart Model templates.

	Spawn.luau hands every kart template through validateAndLog before
	cloning, so malformed templates fail loudly at spawn time with a
	specific issue code rather than half-spawning a broken assembly and
	exploding later inside the integrator or driver mount.

	Errors block the spawn outright. Warnings are surfaced via warn() so
	an artist can see them in the output but the kart still spawns; this
	keeps the validator useful even for in-progress templates.

	Issue codes are short, stable identifiers so other tooling (custom
	editor plugins, test harnesses) can filter findings by code.
]]

local KartValidator = {}

export type Issue = {
	severity: "error" | "warning",
	code: string,
	message: string,
}

export type Result = {
	ok: boolean,
	issues: { Issue },
}

local MOUNT_FRONT_NAME = "FrontMount"
local MOUNT_BACK_NAME = "BackMount"
local MOUNT_PREFIX = "AbilityMount_"
local BODY_NAME = "Body"
local MIN_BOUNDING_DIM = 0.1
local BODY_SIZE_DRIFT_TOLERANCE = 0.5

local function pushError(issues: { Issue }, code: string, message: string)
	table.insert(issues, { severity = "error", code = code, message = message })
end

local function pushWarning(issues: { Issue }, code: string, message: string)
	table.insert(issues, { severity = "warning", code = code, message = message })
end

function KartValidator.validate(model: Model): Result
	local issues: { Issue } = {}

	local numBaseParts = 0
	local numBodies = 0
	local numNonBaseBodies = 0
	local numSeats = 0
	local hasFrontMount = false
	local hasBackMount = false
	local hasAbilityMount = false
	local firstBody: BasePart? = nil

	for _, descendant in model:GetDescendants() do
		if descendant.Name == BODY_NAME then
			if descendant:IsA("BasePart") then
				numBodies += 1
				if not firstBody then
					firstBody = descendant
				end
			else
				numNonBaseBodies += 1
			end
		end
		if descendant:IsA("BasePart") then
			numBaseParts += 1
		end
		if descendant:IsA("Seat") or descendant:IsA("VehicleSeat") then
			numSeats += 1
		end
		if descendant:IsA("Attachment") then
			local name = descendant.Name
			if name == MOUNT_FRONT_NAME then
				hasFrontMount = true
			elseif name == MOUNT_BACK_NAME then
				hasBackMount = true
			elseif string.sub(name, 1, #MOUNT_PREFIX) == MOUNT_PREFIX then
				hasAbilityMount = true
			end
		end
	end

	-- Errors ----------------------------------------------------------------
	if numBaseParts == 0 then
		pushError(issues, "NoBasePart", "model contains zero BaseParts")
	end

	if not firstBody then
		pushError(issues, "MissingBody",
			"model has no descendant named \"Body\" that IsA BasePart")
	else
		if not firstBody.Anchored then
			pushError(issues, "BodyNotAnchored",
				"Body part is not Anchored in the template")
		end
	end

	local bbOk = false
	local bbSize: Vector3 = Vector3.zero
	do
		local ok, cf, size = pcall(function()
			local c, s = model:GetBoundingBox()
			return c, s
		end)
		if ok and cf then
			bbSize = size
			bbOk = true
			if bbSize.X < MIN_BOUNDING_DIM
				or bbSize.Y < MIN_BOUNDING_DIM
				or bbSize.Z < MIN_BOUNDING_DIM then
				pushError(issues, "BoundingBoxEmpty", string.format(
					"model bounding box is collapsed (%.3f, %.3f, %.3f); likely missing parts",
					bbSize.X, bbSize.Y, bbSize.Z))
			end
		end
	end

	-- Warnings --------------------------------------------------------------
	if model.PrimaryPart == nil then
		pushWarning(issues, "NoPrimaryPart",
			"model.PrimaryPart is nil; Spawn will auto-resolve to Body but artists should set it explicitly")
	end

	if numSeats == 0 then
		pushWarning(issues, "NoVehicleSeat",
			"no Seat / VehicleSeat descendant; driver mount will fail")
	end

	if not hasFrontMount and not hasAbilityMount then
		pushWarning(issues, "NoFrontMount",
			"no Attachment named \"FrontMount\" or \"AbilityMount_*\"; ability props will use body-local offsets")
	end

	if not hasBackMount then
		pushWarning(issues, "NoBackMount",
			"no Attachment named \"BackMount\"; ability props will use body-local offsets")
	end

	if numBodies > 1 then
		pushWarning(issues, "MultipleBodies", string.format(
			"%d descendants named \"Body\" found; Spawn picks the first, the rest are likely duplicates",
			numBodies))
	end

	if numNonBaseBodies > 0 then
		pushWarning(issues, "NonBasePartNamedBody",
			"a descendant named \"Body\" exists but isn't a BasePart; Spawn skips it - consider renaming")
	end

	if firstBody and bbOk then
		local bs = firstBody.Size
		local function drift(a: number, b: number): number
			local denom = math.max(math.abs(b), 1e-3)
			return math.abs(a - b) / denom
		end
		if drift(bs.X, bbSize.X) > BODY_SIZE_DRIFT_TOLERANCE
			or drift(bs.Y, bbSize.Y) > BODY_SIZE_DRIFT_TOLERANCE
			or drift(bs.Z, bbSize.Z) > BODY_SIZE_DRIFT_TOLERANCE then
			pushWarning(issues, "UnusualBodySize", string.format(
				"Body size (%.2f, %.2f, %.2f) differs from model bounding box (%.2f, %.2f, %.2f) by >50%% in some axis; check weld assembly",
				bs.X, bs.Y, bs.Z, bbSize.X, bbSize.Y, bbSize.Z))
		end
	end

	local hasError = false
	for _, issue in issues do
		if issue.severity == "error" then
			hasError = true
			break
		end
	end

	return {
		ok = not hasError,
		issues = issues,
	}
end

function KartValidator.validateAndLog(model: Model, kartId: string): boolean
	local result = KartValidator.validate(model)
	for _, issue in result.issues do
		local prefix = string.format("[KartValidator/%s]", kartId)
		if issue.severity == "error" then
			warn(string.format("%s ERROR %s: %s", prefix, issue.code, issue.message))
		else
			warn(string.format("%s WARN %s: %s", prefix, issue.code, issue.message))
		end
	end
	return result.ok
end

return KartValidator
