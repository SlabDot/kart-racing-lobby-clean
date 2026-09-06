--!strict
--@title: BoostPadService
--[[@description:
	Makes an authored BoostPad model drivable: the pad's surface part becomes the only thing under it
	the kart sim can see, carrying the BoostPower/BoostDuration attributes SurfaceFollow already
	reads. Runs on every pad that enters the world, so each arena clone is prepared as it loads.

	Whether a kart may CLAIM the boost is not decided here -- pads are ranked-only and the arena is
	shared, so that gate rides on the kart (BoostPadConfig.KART_ATTR, stamped at spawn).
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local BoostPadConfig = require(ReplicatedStorage.Config.BoostPadConfig)
local SurfaceMaterials = require(ReplicatedStorage.Scripts.Kart.Sim.Surface.SurfaceMaterials)

local BoostPadService = {}

-- The sim's ground ray runs on the kart's own collision group, so the audit below has to as well or
-- it proves nothing about what the sim will hit.
local PROBE_GROUP = "Probes"
-- How far above the pad the audit ray starts. Comfortably over the border rim and under any bridge.
local AUDIT_HEIGHT = 8

local prepped: { [Instance]: true } = {}
-- Pads already told about. An arena clone re-runs the audit every time it is parented, and four
-- sibling pads all named "BoostPad" printed four identical lines that named none of them.
local audited: { [Instance]: true } = {}

-- A pad sits ON the road, and the boost only fires if the pad -- not the road under it -- is what
-- the ground ray returns. That is a question about authored geometry that nothing else in the game
-- would ever notice: a buried pad still renders, still reads as a boost pad, and simply never pays.
-- So say so, once, with the path needed to go fix it.
local function auditReachable(pad: Instance, surface: BasePart)
	if audited[pad] then
		return
	end
	local params = RaycastParams.new()
	params.CollisionGroup = PROBE_GROUP
	local hit = workspace:Raycast(
		surface.Position + Vector3.new(0, AUDIT_HEIGHT, 0),
		Vector3.new(0, -(AUDIT_HEIGHT * 2), 0),
		params
	)
	if hit and hit.Instance:IsDescendantOf(pad) then
		return
	end
	audited[pad] = true
	warn(string.format(
		"[BoostPadService] %s at %s is buried -- a ground ray finds %s instead of its %s, so it will"
			.. " never boost. Raise the pad clear of the road.",
		pad:GetFullName(),
		string.format("(%.0f, %.0f, %.0f)", surface.Position.X, surface.Position.Y, surface.Position.Z),
		if hit then hit.Instance.Name else "nothing",
		BoostPadConfig.SURFACE
	))
end

local function prep(pad: Instance)
	if prepped[pad] then
		return
	end
	local surface = pad:FindFirstChild(BoostPadConfig.SURFACE, true)
	if not (surface and surface:IsA("BasePart")) then
		warn(string.format("[BoostPadService] %s has no '%s' part -- not a drivable pad", pad:GetFullName(), BoostPadConfig.SURFACE))
		return
	end
	prepped[pad] = true

	for _, part in pad:GetDescendants() do
		if part:IsA("BasePart") then
			part.CanCollide = false
			part.CanTouch = false
			-- Only the surface answers a ground ray. The border rim stands 0.33 studs proud of it, so
			-- left queryable it is what four wheels rest on -- the kart climbs the lip and the surface
			-- underneath is never sampled.
			part.CanQuery = part == surface
		end
	end

	-- Authored numbers win, so one pad can be dialled in by hand in Studio without a config row.
	if surface:GetAttribute(BoostPadConfig.POWER_ATTR) == nil then
		surface:SetAttribute(BoostPadConfig.POWER_ATTR, BoostPadConfig.Power)
	end
	if surface:GetAttribute(BoostPadConfig.DURATION_ATTR) == nil then
		surface:SetAttribute(BoostPadConfig.DURATION_ATTR, BoostPadConfig.Duration)
	end
	-- Without this the pad's own Roblox material decides its grip, and a pad built out of Sand hands
	-- back 0.65 speed at the exact moment it is meant to hand out a boost.
	if surface:GetAttribute("Material") == nil then
		surface:SetAttribute("Material", "Road")
	end
	-- The sim memoises a surface's authored metadata per part (it reads it per wheel per substep), so
	-- the one place that writes any of it at runtime has to say so. Cheap and idempotent.
	SurfaceMaterials.invalidate(surface)
end

function BoostPadService:Init() end

function BoostPadService:Start()
	if not RunService:IsServer() then
		return
	end
	local function onPad(pad: Instance)
		if not pad:IsDescendantOf(workspace) then
			return -- a library template; its clones are prepped as they land in the world
		end
		prep(pad)
		-- Deferred: an arena clone is parented whole, and a ray cast mid-parent can miss the road it
		-- is being measured against.
		task.defer(function()
			local surface = pad.Parent and pad:FindFirstChild(BoostPadConfig.SURFACE, true)
			if surface and surface:IsA("BasePart") then
				auditReachable(pad, surface)
			end
		end)
	end
	for _, pad in CollectionService:GetTagged(BoostPadConfig.TAG) do
		onPad(pad)
	end
	CollectionService:GetInstanceAddedSignal(BoostPadConfig.TAG):Connect(onPad)
	CollectionService:GetInstanceRemovedSignal(BoostPadConfig.TAG):Connect(function(pad)
		prepped[pad] = nil
		audited[pad] = nil
	end)
end

return BoostPadService
