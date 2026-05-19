-- Blinding snow-mist environment: atmosphere, depth-of-field, fog, lighting tint.

local Lighting = game:GetService("Lighting")

local Environment = {}

local function ensure(className, name)
	local existing = Lighting:FindFirstChildOfClass(className)
	if existing then return existing end
	local i = Instance.new(className)
	i.Name = name
	i.Parent = Lighting
	return i
end

function Environment.Init()
	if not Lighting:FindFirstChildOfClass("Sky") then
		ensure("Sky", "DefaultSky")
	end

	local atmosphere = ensure("Atmosphere", "Atmosphere")
	atmosphere.Density = 0.35
	atmosphere.Offset = 0.85
	atmosphere.Color = Color3.fromRGB(245, 250, 255)
	atmosphere.Decay = Color3.fromRGB(255, 255, 255)
	atmosphere.Glare = 0
	atmosphere.Haze = 5

	local dof = ensure("DepthOfFieldEffect", "DOF")
	dof.FarIntensity = 0.85
	dof.FocusDistance = 20
	dof.InFocusRadius = 200
	dof.NearIntensity = 0

	Lighting.Ambient = Color3.fromRGB(150, 180, 210)
	Lighting.Brightness = 2.5
	Lighting.GlobalShadows = true
	Lighting.FogColor = Color3.fromRGB(255, 255, 255)
	Lighting.FogStart = 250
	Lighting.FogEnd = 800
end

function Environment.Start() end

return Environment
