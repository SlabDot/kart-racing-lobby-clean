-- Forest Map Lighting preset. Captured from the "Forest Map" place.
-- Scalars = the Lighting service's own props; Effects = data the controller builds into Lighting.

return {
	Captured = true,

	Scalars = {
		Ambient = Color3.fromRGB(40, 20, 7),
		OutdoorAmbient = Color3.fromRGB(118, 146, 189),
		Brightness = 2,
		ColorShift_Top = Color3.fromRGB(172, 212, 255),
		ColorShift_Bottom = Color3.fromRGB(0, 0, 0),
		EnvironmentDiffuseScale = 1,
		EnvironmentSpecularScale = 1,
		ExposureCompensation = 0,
		GlobalShadows = true,
		ShadowSoftness = 0.2,
		ClockTime = 14.172222,
		GeographicLatitude = 24.995337,
		FogColor = Color3.fromRGB(192, 192, 192),
		FogStart = 0,
		FogEnd = 100000,
	},

	Effects = {
		{ ClassName = "Sky", Props = { SkyboxBk = "rbxassetid://108774465954116", SkyboxDn = "rbxassetid://121882445657156", SkyboxFt = "rbxassetid://100911278523111", SkyboxLf = "rbxassetid://116031373140026", SkyboxRt = "rbxassetid://115644152401292", SkyboxUp = "rbxassetid://121370223532532", SunTextureId = "rbxassetid://125071993092331", MoonTextureId = "rbxasset://sky/moon.jpg", SunAngularSize = 21, MoonAngularSize = 11, StarCount = 3000, CelestialBodiesShown = false } },
		{ ClassName = "Atmosphere", Props = { Density = 0.518, Offset = 0.25, Color = Color3.fromRGB(162, 198, 199), Decay = Color3.fromRGB(101, 113, 125), Glare = 0.64, Haze = 2.45 } },
		{ ClassName = "BloomEffect", Props = { Intensity = 1, Size = 24, Threshold = 2, Enabled = true } },
		{ ClassName = "ColorCorrectionEffect", Props = { Brightness = 0.1, Contrast = 0.1, Saturation = 0.2, TintColor = Color3.fromRGB(255, 255, 255), Enabled = true } },
		{ ClassName = "DepthOfFieldEffect", Props = { FarIntensity = 0.1, FocusDistance = 0.05, InFocusRadius = 30, NearIntensity = 0.75, Enabled = false } },
		{ ClassName = "SunRaysEffect", Props = { Intensity = 0.01, Spread = 0.1, Enabled = true } },
	},
}
