--@title: _UIInputProbe  (temporary input-blocker probe — delete when done)
--[[@description:
	For "most buttons dead" and for a WORLD panel (leaderboard board, ability stand) that only takes
	presses from some angles. Studio only, and OFF until F10 arms it. While on:
	  • HOVER — prints a one-line "what is under the cursor right now", only when it changes.
	  • CLICK — the full dump: the GuiObject stack (an invisible full-screen eater sits at the top),
	    the world raycast chain, and every enabled ScreenGui by DisplayOrder.

	The world chain is the half that matters for a surface panel: it takes input through a raycast at
	its part, so ANY queryable part in front of it — your own character included — eats the press. The
	chain lists the hits in order, so the blocker is whatever prints above the panel's own surface.
]]

local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Log = require(game:GetService("ReplicatedStorage").Scripts.Log)

local player = Players.LocalPlayer
-- OFF until F10 arms it. This is a probe you reach for, not a monitor: armed on join it prints a line
-- every time the cursor crosses anything, which buries the log you were actually reading.
local on = false

local CHAIN_DEPTH = 6
local HOVER_POLL = 0.1

local function describe(o: GuiObject): string
	local sg = o:FindFirstAncestorOfClass("ScreenGui")
	local bgT = if o:IsA("Frame") or o:IsA("TextButton") or o:IsA("ImageButton") or o:IsA("TextLabel") or o:IsA("ImageLabel")
		then string.format("%.2f", o.BackgroundTransparency)
		else "-"
	return string.format(
		"%-11s Active=%-5s bgT=%-4s z=%-3d gui=%s(do=%d)  %s",
		o.ClassName,
		tostring(o.Active),
		bgT,
		o.ZIndex,
		if sg then sg.Name else "?",
		if sg then sg.DisplayOrder else 0,
		o:GetFullName()
	)
end

local function cursor(): Vector2
	return UserInputService:GetMouseLocation() - GuiService:GetGuiInset()
end

-- Who does this part belong to, in the terms that explain a swallowed click.
local function owner(part: BasePart): string
	local character = player.Character
	if character and part:IsDescendantOf(character) then
		return "YOUR OWN CHARACTER"
	end
	for _, p in Players:GetPlayers() do
		if p ~= player and p.Character and part:IsDescendantOf(p.Character) then
			return "player " .. p.Name
		end
	end
	local model = part:FindFirstAncestorOfClass("Model")
	return if model then "in " .. model.Name else "loose part"
end

-- The parts the engine's own hit test would meet, nearest first. CanQuery = false parts are absent
-- because a raycast skips them — which is the same reason they cannot block a panel.
local function worldChain(): { string }
	local camera = Workspace.CurrentCamera
	local out: { string } = {}
	if not camera then
		return out
	end
	local m = cursor()
	local ray = camera:ViewportPointToRay(m.X, m.Y)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local ignored: { Instance } = {}
	for i = 1, CHAIN_DEPTH do
		params.FilterDescendantsInstances = ignored
		local hit = Workspace:Raycast(ray.Origin, ray.Direction * 500, params)
		if not hit then
			break
		end
		local part = hit.Instance
		local surface = part:FindFirstChildOfClass("SurfaceGui")
		table.insert(out, string.format("  %d. %5.1f studs  %-28s %-22s%s",
			i, hit.Distance, part.Name, owner(part),
			if surface then "  <- SurfaceGui " .. surface.Name .. " (Enabled=" .. tostring(surface.Enabled) .. ")" else ""))
		table.insert(ignored, part)
	end
	return out
end

-- Every world panel this client has, and whether it is currently hittable at all. A panel whose part
-- is CanQuery = false is inert everywhere, which is a different bug from one blocked at some angles.
local function dumpPanels()
	local pg = player:FindFirstChildOfClass("PlayerGui")
	if not pg then
		return
	end
	for _, g in pg:GetDescendants() do
		local adornee = if g:IsA("SurfaceGui") then g.Adornee else nil
		if adornee and adornee:IsA("BasePart") then
			Log.printf("[UIProbe] panel %-22s Enabled=%-5s  part %s CanQuery=%s streamed=%s",
				g.Name, tostring(g.Enabled), adornee.Name, tostring(adornee.CanQuery),
				tostring(adornee:IsDescendantOf(Workspace)))
		end
	end
end

local function dumpAtCursor()
	local pg = player:FindFirstChildOfClass("PlayerGui")
	if not pg then
		return
	end
	local inset = GuiService:GetGuiInset()
	local m = UserInputService:GetMouseLocation()
	local objs = pg:GetGuiObjectsAtPosition(m.X - inset.X, m.Y - inset.Y)
	Log.printf("[UIProbe] MouseBehavior=%s  cursor=(%d,%d)  %d object(s), top first:",
		UserInputService.MouseBehavior.Name, m.X, m.Y, #objs)
	for i, o in objs do
		Log.printf("  %2d. %s", i, describe(o))
	end
	local chain = worldChain()
	Log.printf("[UIProbe] world ray, nearest first (%d hit(s)) — anything above the panel's surface is the blocker:", #chain)
	for _, line in chain do
		Log.print(line)
	end
end

-- One line, and only when it changes: hold the cursor on the dead spot and the moment it starts
-- naming something other than the panel is the moment you found what eats the press.
-- The topmost object that could actually EAT the press. GetGuiObjectsAtPosition returns the raw stack,
-- inert decoration included — and the toast layer is a full-screen Active=false frame at DisplayOrder
-- 150, so the raw top named it at every cursor position and the line said nothing. A plain frame that
-- is not Active and is not a button receives no input, so it is skipped here.
local function topEater(pg: Instance, m: Vector2): GuiObject?
	for _, o in (pg :: any):GetGuiObjectsAtPosition(m.X, m.Y) :: { GuiObject } do
		if o:IsA("GuiButton") or o.Active then
			return o
		end
	end
	return nil
end

local function hoverLine(): string
	local pg = player:FindFirstChildOfClass("PlayerGui")
	local m = cursor()
	local top = if pg then topEater(pg, m) else nil
	local camera = Workspace.CurrentCamera
	local hit = if camera
		then (function()
			local ray = camera:ViewportPointToRay(m.X, m.Y)
			return Workspace:Raycast(ray.Origin, ray.Direction * 500)
		end)()
		else nil
	return string.format("gui=%s   world=%s",
		if top then top.ClassName .. " " .. top:GetFullName() else "-",
		if hit then hit.Instance:GetFullName() .. " (" .. owner(hit.Instance) .. ")" else "-")
end

local function dumpScreenGuis()
	local pg = player:FindFirstChildOfClass("PlayerGui")
	if not pg then
		return
	end
	local guis: { ScreenGui } = {}
	for _, g in pg:GetDescendants() do
		if g:IsA("ScreenGui") and g.Enabled then
			table.insert(guis, g)
		end
	end
	table.sort(guis, function(a, b)
		return a.DisplayOrder > b.DisplayOrder
	end)
	Log.printf("[UIProbe] %d enabled ScreenGui(s), top first:", #guis)
	for _, g in guis do
		Log.printf("  do=%-5d %s", g.DisplayOrder, g.Name)
	end
end

if RunService:IsStudio() then
UserInputService.InputBegan:Connect(function(input, _gameProcessed)
	-- Deliberately ignores gameProcessed: the whole point is to probe when a GUI is eating input.
	if input.KeyCode == Enum.KeyCode.F10 then
		on = not on
		Log.printf("[UIProbe] %s — hover prints what is under the cursor; click for the full dump",
			if on then "ON" else "OFF")
		if on then
			dumpPanels()
			dumpScreenGuis()
		end
	elseif on and input.UserInputType == Enum.UserInputType.MouseButton1 then
		dumpAtCursor()
	end
end)

task.spawn(function()
	task.wait(3) -- let the HUD finish building, or the first lines describe a half-built screen
	local last = ""
	while true do
		task.wait(HOVER_POLL)
		if on and Log.isVerbose() then
			local line = hoverLine()
			if line ~= last then
				last = line
				Log.print("[UIProbe] " .. line)
			end
		end
	end
end)
end
