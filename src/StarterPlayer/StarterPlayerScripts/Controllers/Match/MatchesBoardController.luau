--!strict
--@title: MatchesBoardController
--[[@description:
	Client click-handler for the world match-list surfaces: the "Live Matches" leaderboard board and
	the two Spectate panels in the Spawn Area (all painted by LeaderboardService, same authored design).
	World-space SurfaceGui GuiButtons don't fire .Activated here (clicks pass through with
	gameProcessed=false, like every other world UI in this game), so we raycast the click onto the
	surface part. A click anywhere on a matches/spectate surface opens the on-screen MatchSpecate list
	(MatchListController) to browse + pick a match. If that screen is unavailable we fall back to the
	legacy behaviour: find the row under the hit (each carries a `MatchId` attribute set by
	LeaderboardService) and spectate it directly. No-ops on a place without surfaces. ]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local MatchSpectate = require(script.Parent:WaitForChild("MatchSpectateController"))
local MatchList = require(script.Parent:WaitForChild("MatchListController"))

local MatchesBoardController = {}

local player = Players.LocalPlayer
local mouse = player:GetMouse()

-- The DisplaySurface parts carrying clickable match rows: the Leaderboards "Matches" board plus the
-- two Spectate panels in the Spawn Area.
local function displaySurfaces(): { BasePart }
	local out: { BasePart } = {}
	local function add(ds: Instance?)
		if ds and ds:IsA("BasePart") and ds:FindFirstChildOfClass("SurfaceGui") then
			-- Raycasts skip CanQuery=false parts (even an Include filter); force it on the client so the
			-- click never depends on the saved place property.
			ds.CanQuery = true
			table.insert(out, ds)
		end
	end

	local lb = workspace:FindFirstChild("Leaderboards", true)
	local m = lb and lb:FindFirstChild("Matches")
	add(m and m:FindFirstChild("DisplaySurface"))

	local spawn = workspace:FindFirstChild("Spawn Area", true)
	local spectate = spawn and spawn:FindFirstChild("Spectate")
	if spectate then
		for _, d in spectate:GetDescendants() do
			if d.Name == "DisplaySurface" then
				add(d)
			end
		end
	end
	return out
end

-- Which match row sits under a world hit on the board: map the hit into the part's local frame,
-- convert to the SurfaceGui's pixel space (Face=Front → canvas Y is the part's local Y, inverted),
-- then find the row whose pixel band contains it.
local function matchIdAtHit(part: BasePart, sg: SurfaceGui, hitPos: Vector3): string?
	local rows = sg:FindFirstChild("Rows", true)
	if not rows then
		return nil
	end
	local lp = part.CFrame:PointToObjectSpace(hitPos)
	local v = 0.5 - (lp.Y / part.Size.Y) -- 0 = top of the board, 1 = bottom
	local pixelY = v * sg.AbsoluteSize.Y
	for _, row in rows:GetChildren() do
		if row:IsA("GuiObject") and row.Visible then
			local id = row:GetAttribute("MatchId")
			if typeof(id) == "string" then
				local y0 = row.AbsolutePosition.Y
				if pixelY >= y0 and pixelY <= y0 + row.AbsoluteSize.Y then
					return id :: string
				end
			end
		end
	end
	return nil
end

local function tryClick(ray: Ray)
	local parts = displaySurfaces()
	if #parts == 0 then
		return
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Include
	params.FilterDescendantsInstances = parts
	local hit = workspace:Raycast(ray.Origin, ray.Direction.Unit * 1000, params)
	if not hit then
		return
	end
	local part = hit.Instance
	local sg = part:FindFirstChildOfClass("SurfaceGui")
	if not sg then
		return
	end
	if MatchList.Open() then
		return
	end
	local id = matchIdAtHit(part, sg, hit.Position)
	if id then
		MatchSpectate.WatchMatch(id)
	end
end

function MatchesBoardController:Init() end

function MatchesBoardController:Start()
	UserInputService.InputBegan:Connect(function(input)
		-- Don't gate on gameProcessed: the board click is a world click (gameProcessed=false).
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			tryClick(mouse.UnitRay)
		end
	end)

	UserInputService.TouchTap:Connect(function(positions: { any })
		if #positions == 0 then
			return
		end
		local camera = workspace.CurrentCamera
		if not camera then
			return
		end
		local pos = positions[1]
		tryClick(camera:ViewportPointToRay(pos.X, pos.Y))
	end)
end

return MatchesBoardController
