-- Daytime half of the lobby day/night cycle; "Lobby" is the night half.
-- Captured verbatim from the live Lighting of the "Matchmaking system" place — this is the world's
-- authored look, so the day half is now "the lobby as built" and the night half is the variant.
-- Scalars = Lighting's own props; Effects = data the controller builds into Lighting.

return {
	Captured = true,

	Scalars = {
		Ambient = Color3.fromRGB(0, 0, 0),
		OutdoorAmbient = Color3.fromRGB(70, 70, 70),
		Brightness = 2.5,
		ColorShift_Top = Color3.fromRGB(255, 250, 240),
		ColorShift_Bottom = Color3.fromRGB(0, 0, 0),
		EnvironmentDiffuseScale = 1,
		EnvironmentSpecularScale = 1,
		ExposureCompensation = 0,
		GlobalShadows = true,
		ShadowSoftness = 0.05,
		ClockTime = 12,
		GeographicLatitude = 32.887,
		FogColor = Color3.fromRGB(192, 192, 192),
		FogStart = 0,
		FogEnd = 100000,
	},

	Effects = {
		{ ClassName = "Atmosphere", Props = { Density = 0.3, Offset = 0.25, Color = Color3.fromRGB(199, 177, 162), Decay = Color3.fromRGB(106, 112, 125), Glare = 5.26, Haze = 1.93 } },
		{ ClassName = "Sky", Props = { SkyboxBk = "rbxassetid://13107325341", SkyboxDn = "rbxassetid://13107329809", SkyboxFt = "rbxassetid://13107334845", SkyboxLf = "rbxassetid://13107337703", SkyboxRt = "rbxassetid://13107340396", SkyboxUp = "rbxassetid://13107344387", SunTextureId = "rbxasset://sky/sun.jpg", MoonTextureId = "rbxasset://sky/moon.jpg", SunAngularSize = 21, MoonAngularSize = 11, StarCount = 3000, CelestialBodiesShown = false } },
		-- Zero, not disabled: the controller tweens Intensity between presets, so the effect has to
		-- exist for night's 0.1 to fade in and out of rather than popping.
		{ ClassName = "BloomEffect", Props = { Intensity = 0, Size = 15, Threshold = 2, Enabled = true } },
		{ ClassName = "ColorCorrectionEffect", Props = { Brightness = 0.05, Contrast = 0.25, Saturation = 0.1, TintColor = Color3.fromRGB(255, 255, 255), Enabled = true } },
		{ ClassName = "SunRaysEffect", Props = { Intensity = 0.009, Spread = 0.1, Enabled = true } },
		{ ClassName = "BlurEffect", Props = { Size = 25, Enabled = false } },
	},
}
