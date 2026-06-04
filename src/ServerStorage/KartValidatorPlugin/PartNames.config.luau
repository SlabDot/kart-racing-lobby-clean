--!strict
--@title: PartNames.config
--[[@description:
	Editable name config for the Kart Validator plugin. The ONE place to change
	names; the plugin never hard-codes one. Parts/steeringWheel/wheels.names match
	by exact BasePart name; wheels.pattern is a Lua string pattern; mounts match by
	Attachment name (with an optional expected parent BasePart).

	Pattern cheat-sheet (Lua patterns, NOT regex):
	    "^Wheel"        -> STARTS WITH "Wheel"
	    "Wheel"         -> CONTAINS "Wheel"
	    "^Wheel%u%u$"   -> "Wheel" + two upper-case letters
	    "Tire$"         -> ENDS WITH "Tire"
]]

export type MountSpec = {
	-- Attachment name to look for.
	name: string,
	-- Expected BasePart name this attachment should be parented to.
	-- nil = "don't care where it lives, just that it exists".
	expectedParent: string?,
	-- If false, a missing mount is only a soft warning (not a FAIL item).
	required: boolean,
}

export type WheelSpec = {
	-- "names" -> match the explicit names list below.
	-- "pattern" -> match any BasePart name against `pattern`.
	mode: "names" | "pattern",
	names: { string },
	pattern: string,
	-- Minimum wheel count to PASS (e.g. a 4-wheel kart wants 4).
	minCount: number,
}

export type Config = {
	-- The part the plugin sets as Model.PrimaryPart and welds everything to.
	primaryPart: string,

	-- BaseParts that MUST exist (by exact name) for a PASS. `primaryPart`
	-- is implicitly required; list any others (decor hubs, hitbox, etc.).
	requiredParts: { string },

	wheels: WheelSpec,

	-- Exact name of the visible steering wheel cosmetic. "" disables the check.
	steeringWheel: string,

	-- Exact name of the driver seat (Seat / VehicleSeat). "" disables the check.
	seat: string,

	-- Cosmetic / optional BaseParts -- presence is reported but never fails.
	optionalParts: { string },

	-- VFX mount attachments (FrontMount, BackMount, AbilityMount_*, nitro, exhaust...).
	mounts: { MountSpec },

	-- Build-time behavior --------------------------------------------------
	build: {
		-- Body anchored after build? Templates usually are; runtime un-anchors on spawn.
		anchorBody: boolean,
		-- Force non-Body parts un-anchored so the weld rig drives them.
		unanchorNonBody: boolean,
		-- "leave" don't touch | "off" all non-Body false | "bodyOnly" non-Body false, Body true.
		canCollidePolicy: "leave" | "off" | "bodyOnly",
		-- Remove non-Body<->part welds before re-welding so rebuilds stay clean.
		clearStaleWelds: boolean,
	},
}

local CONFIG: Config = {
	primaryPart = "Body",

	requiredParts = {
		"Body",
		-- "Hitbox",      -- uncomment / rename to match your template
		-- "Chassis",
	},

	wheels = {
		-- Switch to "names" if your wheels have fixed, known names.
		mode = "pattern",
		names = { "WheelFL", "WheelFR", "WheelRL", "WheelRR" },
		pattern = "^Wheel", -- any BasePart whose name starts with "Wheel"
		minCount = 4,
	},

	steeringWheel = "SteeringWheel",

	seat = "DriverSeat", -- e.g. a VehicleSeat; "" to skip the seat check

	optionalParts = {
		-- Cosmetics that are nice-to-have but never required.
		"Spoiler",
		"Bumper",
		"Headlight",
	},

	mounts = {
		-- Live-kart convention: FrontMount + BackMount + AbilityMount_* on the Body.
		{ name = "FrontMount", expectedParent = "Body", required = true },
		{ name = "BackMount", expectedParent = "Body", required = true },
		{ name = "AbilityMount_Center", expectedParent = "Body", required = false },
		{ name = "AbilityMount_Front", expectedParent = "Body", required = false },
		{ name = "AbilityMount_Back", expectedParent = "Body", required = false },
		-- Exhaust / nitro emitter anchors.
		{ name = "ExhaustMount", expectedParent = "Body", required = false },
		{ name = "NitroMountLeft", expectedParent = "Body", required = false },
		{ name = "NitroMountRight", expectedParent = "Body", required = false },
	},

	build = {
		anchorBody = true,
		unanchorNonBody = true,
		canCollidePolicy = "bodyOnly",
		clearStaleWelds = true,
	},
}

return CONFIG
