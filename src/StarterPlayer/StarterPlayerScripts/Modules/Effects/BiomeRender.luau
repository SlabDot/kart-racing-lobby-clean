-- Distance-cull stage biomes 3-10. Stages 1 and 2 stay always-visible.

local Players = game:GetService("Players")
local PlotConfig = require(game:GetService("ReplicatedStorage").Shared.Config.PlotConfig)

local BiomeRender = {}

local RENDER_DISTANCE = 300

-- Mapping is named (Stage3_PurpleIce, ...) but the Z coordinates come from PlotConfig
-- so we don't drift if biome positions change.
local STAGES_TO_CULL = {
	{ stage = 3, folder = "Stage3_PurpleIce" },
	{ stage = 4, folder = "Stage4_GoldIce" },
	{ stage = 5, folder = "Stage5_RedIce" },
	{ stage = 6, folder = "Stage6_DarkBlueIce" },
	{ stage = 7, folder = "Stage7_WhiteIce" },
	{ stage = 8, folder = "Stage8_SageGreenIce" },
	{ stage = 9, folder = "Stage9_OrangeIce" },
	{ stage = 10, folder = "Stage10_GreyIce" },
}

local hiddenStorage

function BiomeRender.Init()
	local f = Instance.new("Folder")
	f.Name = "HiddenBiomeStorage"
	f.Parent = script
	hiddenStorage = f
end

function BiomeRender.Start()
	local player = Players.LocalPlayer
	task.spawn(function()
		while task.wait(0.5) do
			local char = player.Character
			local hrp = char and char:FindFirstChild("HumanoidRootPart")
			if not hrp then continue end

			local pos = hrp.Position
			for _, entry in ipairs(STAGES_TO_CULL) do
				local center = PlotConfig.GetStageCenter(entry.stage)
				local biomeFolder = workspace:FindFirstChild(entry.folder)
					or (hiddenStorage and hiddenStorage:FindFirstChild(entry.folder))
				if biomeFolder then
					local distance = (pos - center).Magnitude
					if distance > RENDER_DISTANCE then
						if biomeFolder.Parent ~= hiddenStorage then biomeFolder.Parent = hiddenStorage end
					else
						if biomeFolder.Parent ~= workspace then biomeFolder.Parent = workspace end
					end
				end
			end
		end
	end)
end

return BiomeRender
