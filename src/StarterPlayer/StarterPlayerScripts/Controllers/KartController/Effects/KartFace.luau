--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartFace
--[[@description:
	LED face + light colour for karts whose art ships one. Cruise below CRUISE_SPEED, Fast
	above FAST_SPEED, and Hit -- which outranks both -- for HIT_SECONDS after any impact.
	Attached on both driver and spectator sides so every viewer sees the same face.
]]

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Types = require(Shared:WaitForChild("Kart"):WaitForChild("Types"))
local ModuleUtils = require(Shared:WaitForChild("Utilities"):WaitForChild("ModuleUtils"))

local KartFace = {}

export type Handle = {
	hit: () -> (),
	detach: () -> (),
}

type Look = {
	Texture: string,
	Tint: Color3, -- the face decal itself
	Led: Color3, -- the light strips that read as the kart's mood at a distance
}

type FaceSet = { Cruise: Look, Fast: Look, Hit: Look }

-- Lights recoloured alongside the face. The wheel rings are parented to their wheel, so
-- this is matched over descendants rather than direct children. Neon parts NOT listed here
-- (brake lights, indicators) keep their authored colour in every state.
local LED_PARTS: { [string]: boolean } = {
	NeonBlue = true,
	NeonFL = true,
	NeonFR = true,
	NeonBL = true,
	NeonBR = true,
}

-- Keyed by KartTemplates MODEL name, so a skin gets a face without its base kart inheriting
-- one (the spawned model is a clone of the skin's template -- same lookup KartConfigs uses
-- for per-skin engine voices).
local FACES: { [string]: FaceSet } = {
	Kart6_ArminSupercar = {
		Cruise = {
			Texture = "rbxassetid://108381475969625",
			Tint = Color3.fromRGB(0, 251, 255),
			Led = Color3.fromRGB(82, 124, 174),
		},
		Fast = {
			Texture = "rbxassetid://82632586098105",
			Tint = Color3.fromRGB(0, 251, 255),
			Led = Color3.fromRGB(82, 124, 174),
		},
		Hit = {
			Texture = "rbxassetid://76694897217391",
			Tint = Color3.fromRGB(255, 0, 0),
			Led = Color3.fromRGB(208, 0, 0),
		},
	},
}

-- Studs/second, which the HUD already reads out as km/h (1 stud ~ 1 metre). The gap between
-- the two is deliberate: a kart sitting on the threshold would otherwise strobe between faces.
local FAST_SPEED = 130
local CRUISE_SPEED = 120
local HIT_SECONDS = 2.5

local function findDecal(kartModel: Model): Decal?
	local plate = kartModel:FindFirstChild("Decal") :: BasePart?
	return if plate then plate:FindFirstChildOfClass("Decal") else nil
end

local function run(kartModel: Model, state: Types.KartState, faces: FaceSet, decal: Decal): Handle
	local leds: { BasePart } = {}
	for _, d in kartModel:GetDescendants() do
		if LED_PARTS[d.Name] and d:IsA("BasePart") then
			table.insert(leds, d)
		end
	end

	local current: Look? = nil
	local function apply(look: Look)
		if current == look then
			return
		end
		current = look
		decal.Texture = look.Texture
		decal.Color3 = look.Tint
		for _, p in leds do
			p.Color = look.Led
		end
	end
	apply(faces.Cruise)

	local hitUntil = 0
	local fast = false
	local trove = ModuleUtils.Trove.new()
	trove:Connect(RunService.Heartbeat, function()
		if os.clock() < hitUntil then
			apply(faces.Hit)
			return
		end
		local speed = math.abs(state.velocity)
		if speed >= FAST_SPEED then
			fast = true
		elseif speed <= CRUISE_SPEED then
			fast = false
		end
		apply(if fast then faces.Fast else faces.Cruise)
	end)

	return {
		hit = function()
			hitUntil = os.clock() + HIT_SECONDS
		end,
		detach = function()
			trove:Clean()
		end,
	}
end

function KartFace.attach(kartModel: Model, state: Types.KartState): Handle
	local faces = FACES[kartModel.Name]
	if not faces then
		return { hit = function() end, detach = function() end }
	end

	local decal = findDecal(kartModel)
	if decal then
		return run(kartModel, state, faces, decal)
	end

	-- A thin kart replicates as Body + Seat and the client grafts its bodywork a frame or more later
	-- (KartVisualGraft, one kart per frame), so the Decal is routinely absent at attach time. Giving up
	-- here left the kart faceless for the whole race; wait for the plate instead. Only a kart that
	-- arrived WHOLE and still has no Decal is an authoring gap worth saying out loud.
	if kartModel:GetAttribute("ThinKart") ~= true then
		warn(string.format("[KartFace] %s has a face defined but no Decal part; face off", kartModel.Name))
		return { hit = function() end, detach = function() end }
	end

	local live: Handle? = nil
	local detached = false
	local conn: RBXScriptConnection
	conn = kartModel.DescendantAdded:Connect(function(d)
		if detached or not d:IsA("Decal") then
			return
		end
		local found = findDecal(kartModel)
		if not found then
			return
		end
		conn:Disconnect()
		live = run(kartModel, state, faces, found)
	end)

	return {
		hit = function()
			if live then
				(live :: Handle).hit()
			end
		end,
		detach = function()
			detached = true
			conn:Disconnect()
			if live then
				(live :: Handle).detach()
			end
		end,
	}
end

return KartFace
