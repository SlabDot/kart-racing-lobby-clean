--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: SurfaceMaterials
--[[@description:
	Named surface materials -> speed/accel multipliers. Tag a track part with a
	string attribute "Material" (e.g. "Concrete", "Desert") and the kart's top speed
	and acceleration scale by that material's entry. Two resolution sources:

	  1. The part's "Material" STRING ATTRIBUTE (authoring tag) -- highest priority.
	  2. The raycast hit's Roblox MATERIAL enum (covers Terrain + untagged parts):
	     terrain Sand reads as Desert, Grass as Grass, etc.

	Untagged / unknown -> nil (the caller falls back to its own default, which is
	DEFAULT_SPEED below -- 0.8x, so you only get full speed on a tagged road).

	resolve(instance, hitMaterial) returns {speed, accel} or nil.
]]

local CollectionService = game:GetService("CollectionService")

local SurfaceMaterials = {}

-- Parts already carry the CollectionService tag "RoadSurface" (used for normal
-- smoothing); treat that tag as the road material so the existing road just works.
local ROAD_SURFACE_TAG = "RoadSurface"

-- Fallback when no material is matched at all (untagged ground). Roads should be
-- tagged "Concrete"/"Road" to get the full 1.0; everything else is a bit slower.
SurfaceMaterials.DEFAULT_SPEED = 0.8
SurfaceMaterials.DEFAULT_ACCEL = 1.0
-- friction multiplier on the kart's coast/brake deceleration. 1.0 = normal grip;
-- BELOW 1 = you slide / take longer to stop (loose, low-grip surfaces). The road is
-- full grip (1.0); off-road surfaces are reduced ~0.1-0.15 so they feel looser.
SurfaceMaterials.DEFAULT_FRICTION = 0.9

export type Entry = { speed: number, accel: number, friction: number }

-- The authoring table. Add rows freely; the attribute string must match a key.
-- speed/accel scale top speed + acceleration; friction scales how fast you stop.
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

-- Roblox Material enum -> a BY_NAME key, so Terrain and untagged parts still get a
-- sensible material from their built-in material.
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
	-- 1. Explicit authoring: "Material" string attribute, or the existing
	--    RoadSurface CollectionService tag = the road.
	if instance then
		local mat = instance:GetAttribute("Material")
		if typeof(mat) == "string" then
			local e = BY_NAME[mat]
			if e then
				return e
			end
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
