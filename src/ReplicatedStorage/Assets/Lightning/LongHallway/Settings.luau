-- Long Hallway map Lighting preset. Captured from the "overtake1" place file.
-- Scalars = the Lighting service's own props; Effects = data the controller builds into Lighting.

return {
	Captured = true,

	Scalars = {
		Ambient = Color3.fromRGB(225, 203, 255),
		OutdoorAmbient = Color3.fromRGB(212, 218, 255),
		Brightness = 2.29,
		ColorShift_Top = Color3.fromRGB(173, 147, 108),
		ColorShift_Bottom = Color3.fromRGB(255, 255, 255),
		EnvironmentDiffuseScale = 0.4,
		EnvironmentSpecularScale = 0.3,
		ExposureCompensation = 0.1,
		GlobalShadows = true,
		ShadowSoftness = 0.65,
		ClockTime = 13,
		GeographicLatitude = 30,
		FogColor = Color3.fromRGB(192, 192, 192),
		FogStart = 0,
		FogEnd = 100000,
	},

	Effects = {
		{ ClassName = "Sky", Props = { SkyboxBk = "rbxassetid://6723457641", SkyboxDn = "rbxassetid://6723459185", SkyboxFt = "rbxassetid://6723466949", SkyboxLf = "rbxassetid://6723467797", SkyboxRt = "rbxassetid://6723468355", SkyboxUp = "rbxassetid://6723477494", SunTextureId = "rbxasset://sky/sun.jpg", MoonTextureId = "rbxasset://sky/moon.jpg", SunAngularSize = 21, MoonAngularSize = 11, StarCount = 3000, CelestialBodiesShown = false } },
		{ ClassName = "Atmosphere", Props = { Density = 0.18, Offset = 0.25, Color = Color3.fromRGB(255, 184, 151), Decay = Color3.fromRGB(197, 203, 255), Glare = 0.8, Haze = 1.75 } },
		{ ClassName = "BloomEffect", Props = { Intensity = 0.25, Size = 0, Threshold = 0.8, Enabled = true } },
		{ ClassName = "ColorCorrectionEffect", Props = { Brightness = 0, Contrast = 0.28, Saturation = 0.35, TintColor = Color3.fromRGB(255, 247, 247), Enabled = true } },
		-- Captured at zero on both intensities, which draws nothing and still costs a full-screen pass,
		-- so it ships off. Give it a real FarIntensity and turn it on together.
		{ ClassName = "DepthOfFieldEffect", Props = { FarIntensity = 0, FocusDistance = 0, InFocusRadius = 3, NearIntensity = 0, Enabled = false } },
		{ ClassName = "SunRaysEffect", Props = { Intensity = 0.045, Spread = 0.12, Enabled = true } },
	},
}
