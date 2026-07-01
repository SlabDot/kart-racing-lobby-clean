-- Lobby Lighting preset. Captured from the "Matchmaking system" place (the lobby/hub).
-- Scalars = the Lighting service's own props; Effects = data the controller builds into Lighting.

return {
	Captured = true,

	Scalars = {
		Ambient = Color3.fromRGB(0, 0, 0),
		OutdoorAmbient = Color3.fromRGB(120, 137, 157),
		Brightness = 4,
		ColorShift_Top = Color3.fromRGB(255, 250, 240),
		ColorShift_Bottom = Color3.fromRGB(0, 0, 0),
		EnvironmentDiffuseScale = 1,
		EnvironmentSpecularScale = 1,
		ExposureCompensation = 0,
		GlobalShadows = true,
		ShadowSoftness = 0.05,
		ClockTime = 23.74,
		GeographicLatitude = 32.89,
		FogColor = Color3.fromRGB(192, 192, 192),
		FogStart = 0,
		FogEnd = 100000,
	},

	Effects = {
		{ ClassName = "Atmosphere", Props = { Density = 0.3, Offset = 0.25, Color = Color3.fromRGB(199, 177, 162), Decay = Color3.fromRGB(106, 112, 125), Glare = 5.26, Haze = 1.93 } },
		{ ClassName = "Sky", Props = { SkyboxBk = "rbxassetid://13107325341", SkyboxDn = "rbxassetid://13107329809", SkyboxFt = "rbxassetid://13107334845", SkyboxLf = "rbxassetid://13107337703", SkyboxRt = "rbxassetid://13107340396", SkyboxUp = "rbxassetid://13107344387", SunTextureId = "rbxasset://sky/sun.jpg", MoonTextureId = "rbxasset://sky/moon.jpg", SunAngularSize = 21, MoonAngularSize = 11, StarCount = 3000, CelestialBodiesShown = false } },
		{ ClassName = "BloomEffect", Props = { Intensity = 1, Size = 15, Threshold = 2, Enabled = true } },
		{ ClassName = "ColorCorrectionEffect", Props = { Brightness = 0.05, Contrast = 0.12, Saturation = 0.1, TintColor = Color3.fromRGB(255, 255, 255), Enabled = true } },
		{ ClassName = "SunRaysEffect", Props = { Intensity = 0.009, Spread = 0.1, Enabled = true } },
		{ ClassName = "BlurEffect", Props = { Size = 25, Enabled = false } },
	},
}
