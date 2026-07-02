-- Studs Map Lighting preset. Captured from the "Studs Map" place.
-- Scalars = the Lighting service's own props; Effects = data the controller builds into Lighting.

return {
	Captured = true,

	Scalars = {
		Ambient = Color3.fromRGB(193, 152, 106),
		OutdoorAmbient = Color3.fromRGB(70, 70, 70),
		Brightness = 3.14,
		ColorShift_Top = Color3.fromRGB(0, 0, 0),
		ColorShift_Bottom = Color3.fromRGB(0, 0, 0),
		EnvironmentDiffuseScale = 1,
		EnvironmentSpecularScale = 1,
		ExposureCompensation = 0,
		GlobalShadows = true,
		ShadowSoftness = 0.2,
		ClockTime = 14.5,
		GeographicLatitude = 0,
		FogColor = Color3.fromRGB(192, 192, 192),
		FogStart = 0,
		FogEnd = 100000,
	},

	Effects = {
		{ ClassName = "Sky", Props = { SkyboxBk = "rbxassetid://6444884337", SkyboxDn = "rbxassetid://6444884785", SkyboxFt = "rbxassetid://6444884337", SkyboxLf = "rbxassetid://6444884337", SkyboxRt = "rbxassetid://6444884337", SkyboxUp = "rbxassetid://6412503613", SunTextureId = "rbxassetid://6196665106", MoonTextureId = "rbxassetid://6444320592", SunAngularSize = 11, MoonAngularSize = 11, StarCount = 3000, CelestialBodiesShown = true } },
		{ ClassName = "Atmosphere", Props = { Density = 0.3, Offset = 0.25, Color = Color3.fromRGB(199, 199, 199), Decay = Color3.fromRGB(106, 112, 125), Glare = 0, Haze = 0 } },
		{ ClassName = "BloomEffect", Props = { Intensity = 1, Size = 24, Threshold = 2, Enabled = true } },
		{ ClassName = "ColorCorrectionEffect", Props = { Brightness = 0, Contrast = 0.1, Saturation = 0.6, TintColor = Color3.fromRGB(255, 255, 255), Enabled = true } },
		{ ClassName = "DepthOfFieldEffect", Props = { FarIntensity = 0.1, FocusDistance = 0.05, InFocusRadius = 30, NearIntensity = 0.75, Enabled = false } },
		{ ClassName = "SunRaysEffect", Props = { Intensity = 0.01, Spread = 0.1, Enabled = true } },
	},
}
