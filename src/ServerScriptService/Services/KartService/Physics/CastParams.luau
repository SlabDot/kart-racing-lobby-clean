--!strict
--@title: CastParams
--[[
	Builds the per-kart RaycastParams / OverlapParams used by the kart's
	world queries (wall casts, ground probes, overlap tests). The filter
	excludes:
	  * the kart's own model,
	  * its driver's character,
	  * every other tagged kart body in the world,
	so wall queries don't trip on neighbour kart geometry.

	Pure function. The host calls rebuild() whenever the set of karts
	changes (spawn, despawn, character respawn).
]]

local CollectionService = game:GetService("CollectionService")

local CastParams = {}

export type RebuildOpts = {
	bodyTag: string,           -- CollectionService tag identifying kart bodies
	probesGroup: string,       -- collision group name for overlap probes
}

-- Rebuild a kart's world.rcParams and world.overlapParams in place.
-- The KartInstance parameter is loosely typed (any) so this module
-- doesn't import KartInstanceType.
function CastParams.rebuild(inst: any, opts: RebuildOpts)
	local ignore: { Instance } = { inst.kartModel }
	if inst.player and inst.player.Character then
		table.insert(ignore, inst.player.Character)
	end
	-- Exclude every other kart's tagged Body. Mirrors the client's
	-- buildIgnoreList in OwnKartView: without this, server's wall and
	-- ground raycasts can hit another kart's Body when the client's
	-- cannot, producing dead-stops that the client never predicted.
	-- Kart-vs-kart bumps are handled separately via the integrator's
	-- kartBumpedThisTick path, not via wall raycast.
	for _, tagged in CollectionService:GetTagged(opts.bodyTag) do
		if tagged ~= inst.rootPart then
			-- Ignore the whole kart MODEL so non-Body parts (wheels, fenders, decorative meshes) don't leak into overlap queries and trigger wallStuck on side hits.
			local model = tagged:FindFirstAncestorOfClass("Model")
			if model then
				table.insert(ignore, model)
			else
				table.insert(ignore, tagged)
			end
		end
	end

	local rcp = RaycastParams.new()
	rcp.FilterType = Enum.RaycastFilterType.Exclude
	rcp.FilterDescendantsInstances = ignore
	rcp.IgnoreWater = false
	inst.world.rcParams = rcp

	local olp = OverlapParams.new()
	olp.FilterType = Enum.RaycastFilterType.Exclude
	olp.FilterDescendantsInstances = ignore
	-- Probes see Ramps so Integrator.isWallPart can distinguish rideable
	-- top surfaces from side/back faces instead of globally ignoring ramps.
	olp.CollisionGroup = opts.probesGroup
	inst.world.overlapParams = olp
end

return CastParams
