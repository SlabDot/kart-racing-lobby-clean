--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: RemoteKartView_FocusPosition
--[[ Local-viewer focus position for cosmetic LOD distance checks (camera, else HRP). ]]

local Players = game:GetService("Players")

-- Camera first, because LOD is about what's on SCREEN. Preferring the HRP broke spectating: the
-- watcher's character stands in the lobby, so every kart they were staring at measured past
-- TILT_DIST and rendered as "far" -- no particles and no ground raycasts, i.e. flat over ramps.
local function getLocalFocusPosition(): Vector3?
	local camera = workspace.CurrentCamera
	if camera then return camera.CFrame.Position end
	local localPlayer = Players.LocalPlayer
	local character = localPlayer and localPlayer.Character
	local hrp = character and character:FindFirstChild("HumanoidRootPart")
	if hrp and hrp:IsA("BasePart") then return hrp.Position end
	return nil
end

return getLocalFocusPosition
