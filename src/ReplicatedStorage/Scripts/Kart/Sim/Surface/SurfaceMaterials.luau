--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: SurfaceMaterials
--[[@description:
	Named surface materials -> speed/accel/friction multipliers. Resolved from the
	part's "Material" string attribute (highest priority), then the raycast hit's
	Roblox material enum (Terrain + untagged parts). Unknown -> nil (caller defaults).
]]

local CollectionService = game:GetService("CollectionService")

local SurfaceMaterials = {}

-- The RoadSurface CollectionService tag (used for normal smoothing) doubles as the
-- road material so the existing road just works.
local ROAD_SURFACE_TAG = "RoadSurface"

-- Unauthored ground is road: slowdown is opt-IN via a "Material" attribute. The old
-- 0.8 default meant an untagged track could never reach BaseTopSpeed, and any
-- authored surface that failed to resolve came out FASTER than the track itself.
SurfaceMaterials.DEFAULT_SPEED = 1.0
SurfaceMaterials.DEFAULT_ACCEL = 1.0
-- Friction multiplier on coast/brake deceleration. 1.0 = full grip (road); below 1
-- = slidier (loose surfaces).
SurfaceMaterials.DEFAULT_FRICTION = 1.0

export type Entry = { speed: number, accel: number, friction: number }

-- Authoring table; the "Material" attribute string must match a key.
local BY_NAME: { [string]: Entry } = {
	RoadSurface = { speed = 1.0, accel = 1.0, friction = 1.0 },
	Concrete = { speed = 1.0, accel = 1.0, friction = 1.0 },
	Road = { speed = 1.0, accel = 1.0, friction = 1.0 },
	Asphalt = { speed = 1.0, accel = 1.0, friction = 1.0 },
	Track = { speed = 1.0, accel = 1.0, friction = 1.0 },
	Desert = { speed = 0.65, accel = 0.7, friction = 0.85 },
	Sand = { speed = 0.65, accel = 0.7, friction = 0.85 },
	Dirt = { speed = 0.72, accel = 0.8, friction = 0.9 },
	Grass = { speed = 0.78, accel = 0.85, friction = 0.9 },
	Mud = { speed = 0.55, accel = 0.6, friction = 0.8 },
	Ice = { speed = 1.0, accel = 0.9, friction = 0.4 }, -- fast but very slippery
	Boost = { speed = 1.2, accel = 1.2, friction = 1.0 },
}
SurfaceMaterials.BY_NAME = BY_NAME

-- Attribute strings are hand-typed in Studio, so match them case-insensitively.
local BY_LOWER: { [string]: Entry } = {}
for name, entry in pairs(BY_NAME) do
	BY_LOWER[string.lower(name)] = entry
end

local warned: { [string]: true } = {}

-- Roblox Material enum -> BY_NAME key, so Terrain / untagged parts get a sensible
-- material from their built-in material.
local ENUM_TO_NAME: { [Enum.Material]: string } = {
	[Enum.Material.Concrete] = "Concrete",
	[Enum.Material.Asphalt] = "Asphalt",
	[Enum.Material.Pavement] = "Concrete",
	[Enum.Material.Rock] = "Concrete",
	[Enum.Material.Sand] = "Desert",
	[Enum.Material.Sandstone] = "Desert",
	[Enum.Material.Ground] = "Dirt",
	[Enum.Material.Mud] = "Mud",
	[Enum.Material.Grass] = "Grass",
	[Enum.Material.LeafyGrass] = "Grass",
	[Enum.Material.Ice] = "Ice",
	[Enum.Material.Glacier] = "Ice",
	[Enum.Material.Snow] = "Ice",
}

function SurfaceMaterials.resolve(instance: Instance?, hitMaterial: Enum.Material?): Entry?
	-- 1. Explicit authoring: "Material" attribute, or the RoadSurface tag = road.
	if instance then
		local mat = instance:GetAttribute("Material")
		if typeof(mat) == "string" then
			local e = BY_LOWER[string.lower(mat)]
			if e then
				return e
			end
			-- An unrecognised name is an authoring typo, not a road. Falling through to
			-- the tag below would hand a slow surface full road speed.
			if not warned[mat] then
				warned[mat] = true -- resolve() runs per wheel per tick; warning every time would stall the sim
				warn(`[SurfaceMaterials] unknown Material "{mat}" on {instance:GetFullName()}`)
			end
			return nil
		end
		if CollectionService:HasTag(instance, ROAD_SURFACE_TAG) then
			return BY_NAME.RoadSurface
		end
	end
	-- 2. Built-in material (terrain / untagged parts).
	if hitMaterial then
		local name = ENUM_TO_NAME[hitMaterial]
		if name then
			return BY_NAME[name]
		end
	end
	return nil
end

return SurfaceMaterials
