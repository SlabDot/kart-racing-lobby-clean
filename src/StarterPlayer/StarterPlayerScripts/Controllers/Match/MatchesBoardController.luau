--!strict
--@title: MatchesBoardController
--[[@description:
	Client click-handler for the world match-list surfaces: the "Live Matches" leaderboard board and
	every Spectate panel (all painted by LeaderboardService, whichever layout they carry).
	World-space SurfaceGui GuiButtons don't fire .Activated here (clicks pass through with
	gameProcessed=false, like every other world UI in this game), so we raycast the click onto the
	surface part and resolve what it landed on ourselves. Hitting a match row (each carries a `MatchId`
	attribute stamped by LeaderboardService) spectates that match; hitting the panel anywhere else opens
	the on-screen MatchSpetcate list (MatchListController) to browse. No-ops on a place without
	surfaces. ]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local MatchSpectate = require(script.Parent:WaitForChild("MatchSpectateController"))
local MatchList = require(script.Parent:WaitForChild("MatchListController"))

local MatchesBoardController = {}

local player = Players.LocalPlayer
local mouse = player:GetMouse()

local SPECTATE_GUI = "Spectate Display"
local RESCAN_COOLDOWN = 5

-- The parts carrying clickable match rows: the Leaderboards "Matches" board plus every Spectate panel,
-- located by its authored SurfaceGui name so a panel works wherever it's parented.
local surfaces: { BasePart } = {}
local lastScan = -math.huge

local function add(ds: Instance?)
	if ds and ds:IsA("BasePart") and ds:FindFirstChildOfClass("SurfaceGui") and not table.find(surfaces, ds) then
		-- Raycasts skip CanQuery=false parts (even an Include filter); force it on the client so the
		-- click never depends on the saved place property.
		ds.CanQuery = true
		table.insert(surfaces, ds)
	end
end

local function rescan()
	lastScan = os.clock()
	table.clear(surfaces)

	local lb = workspace:FindFirstChild("Leaderboards", true)
	local m = lb and lb:FindFirstChild("Matches")
	add(m and m:FindFirstChild("DisplaySurface"))

	for _, d in workspace:GetDescendants() do
		if d:IsA("SurfaceGui") and d.Name == SPECTATE_GUI then
			add(d.Parent)
		end
	end
end

-- Cached: scanning the whole workspace per click is far too expensive. Only rebuild when the cache is
-- empty or a panel went away (streaming), and never more than once per cooldown.
local function displaySurfaces(): { BasePart }
	local stale = #surfaces == 0
	for _, p in surfaces do
		if not p:IsDescendantOf(workspace) then
			stale = true
			break
		end
	end
	if stale and (os.clock() - lastScan) > RESCAN_COOLDOWN then
		rescan()
	end
	return surfaces
end

-- Which match row sits under a world hit on the board: map the hit into the part's local frame,
-- convert to the SurfaceGui's pixel space (Face=Front → canvas Y is the part's local Y, inverted),
-- then find the row whose pixel band contains it. Layout-agnostic — LeaderboardService stamps
-- `MatchId` on every painted row, whichever design the surface carries.
local function matchIdAtHit(part: BasePart, sg: SurfaceGui, hitPos: Vector3): string?
	local lp = part.CFrame:PointToObjectSpace(hitPos)
	local v = 0.5 - (lp.Y / part.Size.Y) -- 0 = top of the board, 1 = bottom
	local pixelY = v * sg.AbsoluteSize.Y
	for _, row in sg:GetDescendants() do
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
	-- A hit on a painted row (its Spectate button included) watches that match directly; a hit anywhere
	-- else on the panel opens the browse list. Testing the row FIRST is the point — MatchList.Open()
	-- succeeds whenever the screen exists, so checking it first made the per-row path unreachable.
	local id = matchIdAtHit(part, sg, hit.Position)
	if id then
		MatchSpectate.WatchMatch(id)
	else
		MatchList.Open()
	end
end

function MatchesBoardController:Init() end

function MatchesBoardController:Start()
	rescan()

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
