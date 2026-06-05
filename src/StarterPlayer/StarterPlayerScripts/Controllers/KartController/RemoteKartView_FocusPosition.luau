--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: RemoteKartView_FocusPosition
--[[ Local-viewer focus position for cosmetic LOD distance checks (HRP, else camera). ]]

local Players = game:GetService("Players")

local function getLocalFocusPosition(): Vector3?
	local localPlayer = Players.LocalPlayer
	local character = localPlayer and localPlayer.Character
	local hrp = character and character:FindFirstChild("HumanoidRootPart")
	if hrp and hrp:IsA("BasePart") then return hrp.Position end
	local camera = workspace.CurrentCamera
	if camera then return camera.CFrame.Position end
	return nil
end

return getLocalFocusPosition
