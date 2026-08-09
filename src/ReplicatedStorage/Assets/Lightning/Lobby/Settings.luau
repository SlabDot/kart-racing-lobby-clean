-- Night half of the lobby day/night cycle; "LobbyDay" is the day half and the captured world look.
-- Deliberately the SAME skybox as day: a skybox is a fixed texture, so ClockTime can't darken it. Night
-- comes from the sun dropping below the horizon (geometry, shadows, sun direction) plus an ambient below
-- day's -- leave OutdoorAmbient at or above the day value and the sunless scene just reads as flat day.
-- Scalars = the Lighting service's own props; Effects = data the controller builds into Lighting.

return {
	Captured = true,

	Scalars = {
		Ambient = Color3.fromRGB(0, 0, 0),
		OutdoorAmbient = Color3.fromRGB(45, 50, 68),
		-- Higher than day's, which reads backwards until you see the bloom: night runs almost none
		-- (0.1 against day's 0), so nothing is being lifted by glare and the raw level carries the scene.
		Brightness = 3,
		ColorShift_Top = Color3.fromRGB(255, 250, 240),
		ColorShift_Bottom = Color3.fromRGB(0, 0, 0),
		EnvironmentDiffuseScale = 1,
		EnvironmentSpecularScale = 1,
		ExposureCompensation = 0,
		GlobalShadows = true,
		ShadowSoftness = 0.05,
		ClockTime = 0,
		GeographicLatitude = 32.887,
		FogColor = Color3.fromRGB(192, 192, 192),
		FogStart = 0,
		FogEnd = 100000,
	},

	Effects = {
		{ ClassName = "Atmosphere", Props = { Density = 0.3, Offset = 0.25, Color = Color3.fromRGB(199, 177, 162), Decay = Color3.fromRGB(106, 112, 125), Glare = 5.26, Haze = 1.93 } },
		{ ClassName = "Sky", Props = { SkyboxBk = "rbxassetid://13107325341", SkyboxDn = "rbxassetid://13107329809", SkyboxFt = "rbxassetid://13107334845", SkyboxLf = "rbxassetid://13107337703", SkyboxRt = "rbxassetid://13107340396", SkyboxUp = "rbxassetid://13107344387", SunTextureId = "rbxasset://sky/sun.jpg", MoonTextureId = "rbxasset://sky/moon.jpg", SunAngularSize = 21, MoonAngularSize = 11, StarCount = 3000, CelestialBodiesShown = false } },
		{ ClassName = "BloomEffect", Props = { Intensity = 0.1, Size = 15, Threshold = 2, Enabled = true } },
		{ ClassName = "ColorCorrectionEffect", Props = { Brightness = 0.05, Contrast = 0.25, Saturation = 0.1, TintColor = Color3.fromRGB(255, 255, 255), Enabled = true } },
		{ ClassName = "SunRaysEffect", Props = { Intensity = 0.009, Spread = 0.1, Enabled = true } },
		{ ClassName = "BlurEffect", Props = { Size = 25, Enabled = false } },
	},
}
