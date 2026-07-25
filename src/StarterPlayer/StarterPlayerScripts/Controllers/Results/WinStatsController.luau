--!nonstrict
--@title: WinStatsController
--[[@description:
	Post-race win screen on the authored StarterGui.Match.WinStats:
		Render.Title                 -- VICTORY / DEFEAT / RESULTS
		Render.Viewport              -- racers as kart MODELS in a formation (see below)
		Bottom                       -- one racer readout: UserPanel (DisplayName / @Username / place /
		                                avatar bust) + Stats (4 rows: PLACE / TIME / LAPS / VOLTS)

	Two modes off the same design, decided from the results' team sizes:
	  * TEAM (any team has >1 member): viewport = the LOCAL player's team, owner centred/front; ONE
	    Bottom panel (you), centred.
	  * FFA (everyone their own team): viewport = the TOP 3 as a podium (1st centre-front, 2nd/3rd
	    behind); the Bottom panel is CLONED into a row (2nd-left, 1st-centre, 3rd-right), one per racer.

	Driven by Scoreboard (Match.luau in-lobby, RoundService on a match server); entries carry teamId +
	kartId. Coexists with the MatchOnly RaceResults card. A missing authored node disables it gracefully.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local Enums = require(Shared.Enums)

local SharedUI = script.Parent.Parent:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("UIAnim"))
local UiSound = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("UiSound"))

local WinStatsController = {}

local player = Players.LocalPlayer

local WIN_COLOR = Color3.fromRGB(120, 220, 140)
local LOSE_COLOR = Color3.fromRGB(255, 90, 90)
local NEUTRAL_COLOR = Color3.fromRGB(235, 235, 245)

-- Viewport formation slots, owner/1st FIRST (index 1) = centre + front (z = 0); the rest fill rows
-- behind (z < 0). Unit offsets, scaled by SPACING. Camera sits on +Z so index 1 reads foremost.
local SPACING_X = 6.5
local SPACING_Z = 7.0
local FORMATIONS: { [number]: { { number } } } = {
	[1] = { { 0, 0 } },
	[2] = { { 0, 0 }, { 0, -1 } },
	[3] = { { 0, 0 }, { -1, -1 }, { 1, -1 } },
	[4] = { { 0, 0 }, { -1, -1 }, { 1, -1 }, { 0, -2 } },
	[5] = { { 0, 0 }, { -1, -1 }, { 1, -1 }, { -0.5, -2 }, { 0.5, -2 } },
	[6] = { { 0, 0 }, { -1, -1 }, { 1, -1 }, { -1.5, -2 }, { 0, -2 }, { 1.5, -2 } },
}

-- FFA panel row: which finish RANK fills each left→right slot (podium keeps 1st in the middle).
local PANEL_RANKS: { [number]: { number } } = {
	[1] = { 1 },
	[2] = { 1, 2 },
	[3] = { 2, 1, 3 },
}

local screen: ScreenGui?
local titleLabel: TextLabel?
local viewport: ViewportFrame?
local bottomFrame: Frame?
local bottomHome: UDim2? -- authored (centred) position of Bottom, restored between shows

local templates: Instance? = nil
local worldModel: WorldModel?
local orbitConn: RBXScriptConnection?
local extraPanels: { Frame } = {} -- cloned Bottom panels for FFA, cleared each rebuild

-- Walk a name path, nil if any link is missing (authored trees vary; never assume).
local function pathTo(root: Instance?, ...): any
	local node: any = root
	for _, name in { ... } do
		if not node then
			return nil
		end
		node = node:FindFirstChild(name)
	end
	return node
end

local function setText(label: TextLabel?, text: string)
	if label then
		label.Text = text
	end
end

local function ordinal(n: number): string
	local two = n % 100
	if two >= 11 and two <= 13 then
		return `{n}th`
	end
	local suffix = ({ "st", "nd", "rd" })[n % 10] or "th"
	return `{n}{suffix}`
end

local function formatTime(sec: number): string
	local m = math.floor(sec / 60)
	return string.format("%d:%04.1f", m, sec - m * 60)
end

-- ── viewport ────────────────────────────────────────────────────────────────
local function stopOrbit()
	if orbitConn then
		orbitConn:Disconnect()
		orbitConn = nil
	end
end

local function clearViewport()
	stopOrbit()
	if worldModel then
		worldModel:Destroy()
		worldModel = nil
	end
	if viewport then
		local cam = viewport:FindFirstChildOfClass("Camera")
		if cam then
			cam:Destroy()
		end
	end
end

-- Face the kart's visual front (kart forward = -Body.RightVector, the repo convention) toward +Z
-- (the camera side), then drop it onto its slot. Rotating the whole pivot keeps the body rigid.
local function poseKart(model: Model, slotPos: Vector3)
	local body = model:FindFirstChild("Body")
	if not (body and body:IsA("BasePart")) then
		body = model.PrimaryPart or model:FindFirstChildWhichIsA("BasePart")
	end
	if not body then
		return
	end
	model.PrimaryPart = body
	local right = (body :: BasePart).CFrame.RightVector
	local fwd = Vector3.new(-right.X, 0, -right.Z)
	fwd = if fwd.Magnitude > 1e-3 then fwd.Unit else Vector3.new(0, 0, 1)
	local target = Vector3.new(0, 0, 1)
	local ang = math.atan2(fwd:Cross(target).Y, math.clamp(fwd:Dot(target), -1, 1))
	model:PivotTo(CFrame.new(slotPos) * CFrame.Angles(0, ang, 0) * model:GetPivot().Rotation)
end

-- members: entries ordered so index 1 is the focal kart (owner in team mode, 1st in FFA).
local function buildViewport(members: { any })
	if not viewport then
		return
	end
	clearViewport()
	local wm = Instance.new("WorldModel")
	wm.Parent = viewport
	worldModel = wm

	local slots = FORMATIONS[#members] or FORMATIONS[6]
	for i, entry in members do
		local slot = slots[i] or slots[#slots]
		local tmpl = templates and templates:FindFirstChild(tostring(entry.kartId or ""))
		if not tmpl then
			continue
		end
		local model = tmpl:Clone()
		for _, d in model:GetDescendants() do
			if d:IsA("LuaSourceContainer") then
				d:Destroy()
			elseif d:IsA("BasePart") then
				d.Anchored = true -- no sim in a viewport; freeze the pose
				d.CanCollide = false
			end
		end
		poseKart(model, Vector3.new(slot[1] * SPACING_X, 0, slot[2] * SPACING_Z))
		model.Parent = wm
	end

	local boxCF, size = wm:GetBoundingBox()
	local center = boxCF.Position
	local yUp = size.Y * 0.5 + 3
	local dist = size.Z * 0.5 + math.max(size.X, 10) * 0.85 + 10
	local lookAt = center + Vector3.new(0, size.Y * 0.12, 0)
	local rel = Vector3.new(0, yUp, dist)

	local cam = Instance.new("Camera")
	cam.FieldOfView = 40
	cam.CFrame = CFrame.new(center + rel, lookAt)
	cam.Parent = viewport
	viewport.CurrentCamera = cam
	viewport.Ambient = Color3.fromRGB(150, 150, 160)
	viewport.LightColor = Color3.fromRGB(255, 255, 255)
	viewport.LightDirection = Vector3.new(-0.4, -1, -0.6)

	local startClock = os.clock()
	stopOrbit()
	orbitConn = RunService.RenderStepped:Connect(function()
		if not (viewport and viewport.Parent and cam.Parent) then
			stopOrbit()
			return
		end
		local yaw = math.rad(9) * math.sin((os.clock() - startClock) * 0.5)
		cam.CFrame = CFrame.new(center + (CFrame.Angles(0, yaw, 0) * rel), lookAt)
	end)
end

-- ── panels ──────────────────────────────────────────────────────────────────
-- Fill one Bottom readout (the authored frame or a clone) from a result entry.
local function fillPanel(panelRoot: Frame?, entry: any)
	if not (panelRoot and entry) then
		return
	end
	local uid = tonumber(entry.userId) or 0
	local p = Players:GetPlayerByUserId(uid)
	local display = (p and p.DisplayName) or entry.name or "Racer"
	local place = ordinal(tonumber(entry.position) or 0)

	setText(pathTo(panelRoot, "UserPanel", "User", "DisplayName", "Title"), display)
	setText(pathTo(panelRoot, "UserPanel", "User", "DisplayName", "Shadow"), display)
	setText(pathTo(panelRoot, "UserPanel", "User", "Username", "Title"), if p then `@{p.Name}` else "")
	setText(pathTo(panelRoot, "UserPanel", "Tier", "Tier", "Title"), place)
	setText(pathTo(panelRoot, "UserPanel", "Tier", "Tier", "Shadow"), place)
	local avatar = pathTo(panelRoot, "UserPanel", "Model")
	if avatar then
		avatar.Image = if uid > 0 then ("rbxthumb://type=AvatarBust&id=%d&w=420&h=420"):format(uid) else ""
	end

	local content = pathTo(panelRoot, "Stats", "Main", "Content")
	local rows: { Frame } = {}
	if content then
		for _, c in content:GetChildren() do
			if c:IsA("Frame") and c.Name == "Stat1" then
				table.insert(rows, c)
			end
		end
	end
	local function setStat(i: number, label: string, value: string)
		local f = rows[i]
		if not f then
			return
		end
		f.LayoutOrder = i -- the 4 authored rows are identical clones; force a deterministic order
		setText(pathTo(f, "Header", "Title"), label)
		setText(pathTo(f, "Header", "Shadow"), label)
		setText(pathTo(f, "Assists", "Title"), value)
		setText(pathTo(f, "Assists", "Shadow"), value)
	end
	setStat(1, "PLACE", place)
	setStat(2, "TIME", if type(entry.raceTime) == "number" then formatTime(entry.raceTime) else "DNF")
	setStat(3, "LAPS", tostring(tonumber(entry.lap) or 0))
	setStat(4, "VOLTS", `+{tonumber(entry.coins) or 0}`)
end

-- REVEAL ---------------------------------------------------------------------
-- The screen used to appear whole, in one frame, in silence. It is the payoff for a whole race, so
-- it is dealt out instead: panels arrive worst-place first so the run builds to the winner, each
-- panel's stat rows fade in behind it, and the VOLTS reward counts up rather than being printed.
local PANEL_GAP = 0.16 -- between panels
local ROW_GAP = 0.07 -- between a panel's stat rows
local VOLTS_COUNT_TIME = 0.7
local revealToken = 0

-- Stat rows sit under a UIListLayout, so they FADE in -- scaling or moving one would reflow the row
-- above it. The panels themselves are absolutely placed in WinStats, so those are free to travel.
local function revealPanel(panel: Frame, delay: number, token: number)
	UIAnim.fadeTree(panel, 1, 0)
	task.delay(delay, function()
		if token ~= revealToken or not panel.Parent then
			return
		end
		UIAnim.fadeTree(panel, 0, 0.16)
		UIAnim.slideIn(panel, Vector2.new(0, 46), { skipFade = true })
		UiSound.play(UiSound.TICK, 0.3, 1.15)
		local content = panel:FindFirstChild("Stats")
		content = content and content:FindFirstChild("Main")
		content = content and content:FindFirstChild("Content")
		if not content then
			return
		end
		local i = 0
		for _, row in content:GetChildren() do
			if row:IsA("Frame") then
				i += 1
				local r, at = row, ROW_GAP * (i - 1)
				UIAnim.fadeTree(r, 1, 0)
				task.delay(at, function()
					if token == revealToken and r.Parent then
						UIAnim.fadeTree(r, 0, 0.14)
					end
				end)
			end
		end
	end)
end

-- Count the reward up. It is the one number on this screen the player actually earned, and printing
-- it instantly wastes it. Written straight (not sprung): the label is text, not a numeric property.
local function countVolts(panel: Frame, total: number, delay: number, token: number)
	local content = panel:FindFirstChild("Stats")
	content = content and content:FindFirstChild("Main")
	content = content and content:FindFirstChild("Content")
	if not (content and total > 0) then
		return
	end
	local row
	for _, c in content:GetChildren() do
		if c:IsA("Frame") and c.LayoutOrder == 4 then
			row = c
		end
	end
	if not row then
		return
	end
	local main = pathTo(row, "Assists", "Title")
	local shadow = pathTo(row, "Assists", "Shadow")
	task.delay(delay, function()
		if token ~= revealToken or not row.Parent then
			return
		end
		local t0 = os.clock()
		while os.clock() - t0 < VOLTS_COUNT_TIME do
			if token ~= revealToken then
				return
			end
			local a = (os.clock() - t0) / VOLTS_COUNT_TIME
			local shown = math.floor(total * a * a * (3 - 2 * a)) -- smoothstep, so it eases to the total
			setText(main, `+{shown}`)
			setText(shadow, `+{shown}`)
			task.wait()
		end
		setText(main, `+{total}`)
		setText(shadow, `+{total}`)
		if row.Parent then
			UIAnim.punch(row, 1.18)
			UiSound.play(UiSound.REWARD, 0.5)
		end
	end)
end

local function clearPanels()
	for _, p in extraPanels do
		if p and p.Parent then
			p:Destroy()
		end
	end
	table.clear(extraPanels)
	if bottomFrame and bottomHome then
		bottomFrame.Visible = true
		bottomFrame.Position = bottomHome
	end
end

-- Lay out `n` Bottom panels in a centred row and fill them with `ranked` (1st..nth). PANEL_RANKS
-- maps each slot to the rank that sits there (podium: 1st in the middle for n == 3).
local function layoutPanels(n: number, ranked: { any })
	if not (bottomFrame and bottomHome) then
		return
	end
	local step = bottomFrame.Size.X.Scale + 0.015
	local xs: { number }
	if n <= 1 then
		xs = { 0.5 }
	elseif n == 2 then
		xs = { 0.5 - step / 2, 0.5 + step / 2 }
	else
		xs = { 0.5 - step, 0.5, 0.5 + step }
	end
	local ranks = PANEL_RANKS[n] or PANEL_RANKS[3]

	local frames: { Frame } = { bottomFrame }
	for i = 2, n do
		local clone = bottomFrame:Clone()
		clone.Name = "Bottom_" .. i
		clone.Parent = screen
		table.insert(extraPanels, clone)
		table.insert(frames, clone)
	end
	local token = revealToken
	for k = 1, n do
		local f = frames[k]
		f.Visible = true
		f.Position = UDim2.new(xs[k] or 0.5, 0, bottomHome.Y.Scale, bottomHome.Y.Offset)
		local rank = ranks[k] or k
		local entry = ranked[rank]
		fillPanel(f, entry)
		-- Ordered by RANK, not by slot: last place lands first and the winner last, so the reveal
		-- builds instead of arriving left-to-right regardless of who won.
		local at = PANEL_GAP * (n - rank)
		revealPanel(f, at, token)
		countVolts(f, tonumber(entry and entry.coins) or 0, at + 0.24, token)
	end
end

-- ── results plumbing ──────────────────────────────────────────────────────────
-- FFA = no team has more than one member (each racer their own team).
local function isFFA(results: { any }): boolean
	local sizes: { [any]: number } = {}
	local maxSize = 0
	for _, e in results do
		local key = if e.teamId ~= nil then e.teamId else e.userId
		sizes[key] = (sizes[key] or 0) + 1
		maxSize = math.max(maxSize, sizes[key])
	end
	return maxSize <= 1
end

local function findMine(results: { any }): any?
	for _, e in results do
		if e.userId == player.UserId then
			return e
		end
	end
	return nil
end

local function sortedByPosition(results: { any }): { any }
	local out: { any } = {}
	for _, e in results do
		table.insert(out, e)
	end
	table.sort(out, function(a, b)
		return (tonumber(a.position) or 99) < (tonumber(b.position) or 99)
	end)
	return out
end

-- Local player's team, owner first (centre), teammates by finish order.
local function teamMembers(mine: any, results: { any }): { any }
	local rest: { any } = {}
	for _, e in results do
		if e.teamId == mine.teamId and e.userId ~= mine.userId then
			table.insert(rest, e)
		end
	end
	table.sort(rest, function(a, b)
		return (tonumber(a.position) or 99) < (tonumber(b.position) or 99)
	end)
	local ordered: { any } = { mine }
	for _, e in rest do
		table.insert(ordered, e)
	end
	return ordered
end

local function setTitle(state: boolean?)
	if not titleLabel then
		return
	end
	if state == nil then
		titleLabel.Text = "RESULTS"
		titleLabel.TextColor3 = NEUTRAL_COLOR
	elseif state then
		titleLabel.Text = "VICTORY"
		titleLabel.TextColor3 = WIN_COLOR
	else
		titleLabel.Text = "DEFEAT"
		titleLabel.TextColor3 = LOSE_COLOR
	end
end

-- WinStats is now the only post-race screen; keep the legacy RaceResults card (MatchOnly, so it only
-- exists on a reserved match server) from showing over it.
local function suppressOldPanel()
	local old = UI.get("RaceResults")
	if old and old:IsA("ScreenGui") then
		old.Enabled = false
	end
end

local function hide()
	revealToken += 1 -- retire any in-flight reveal so it can't animate a screen that is gone
	if screen then
		screen.Visible = false
	end
	clearViewport()
	clearPanels()
end

-- The full-screen results overlay: the authored WinStats drawn over the frozen showcase karts (the
-- server sends Scoreboard DURING the showcase, while the fixed camera holds on them).
local function onScoreboard(results: any)
	if type(results) ~= "table" or not screen then
		return
	end
	suppressOldPanel()
	clearViewport()
	clearPanels()

	-- Any reveal still running from a previous scoreboard is retired here; without this a re-sent
	-- Scoreboard would leave two count-ups fighting over the same VOLTS label.
	revealToken += 1
	local mine = findMine(results)
	if isFFA(results) then
		local ranked = sortedByPosition(results)
		local top: { any } = {}
		for i = 1, math.min(3, #ranked) do
			top[i] = ranked[i]
		end
		if #top == 0 then
			return
		end
		buildViewport(top) -- podium: 1st centre-front
		setTitle(if mine then mine.won == true else nil)
		layoutPanels(#top, top)
	else
		if not mine then
			return -- spectated a team match: nothing of "yours" to show
		end
		local members = teamMembers(mine, results)
		buildViewport(members)
		setTitle(mine.won == true)
		fillPanel(bottomFrame, mine)
		if bottomFrame then
			revealPanel(bottomFrame, 0, revealToken)
			countVolts(bottomFrame, tonumber(mine.coins) or 0, 0.24, revealToken)
		end
	end
	screen.Visible = true
	UiSound.play(UiSound.OPEN, 0.45)
end

local function onRoundPhase(payload: any)
	if type(payload) ~= "table" then
		return
	end
	local phase = payload.phase
	if phase == Enums.Phase.Intermission or phase == Enums.Phase.Voting or phase == Enums.Phase.Racing then
		hide()
	end
end

function WinStatsController:Init()
	templates = ReplicatedStorage:WaitForChild("KartTemplates", 10)
	local found = UI.wait("WinStats", 10) :: Frame?
	if not found then
		warn("[WinStats] MatchUI.WinStats missing; win screen disabled")
		return
	end
	screen = found
	found.Visible = false -- layering is MatchUI.WinStats' ZIndex now, not a DisplayOrder

	-- Render.Title / Render.Viewport are OPTIONAL now: the world podium cinematic replaced the in-UI
	-- kart viewport, and the WinnerShowcase banner replaced the title. Only the Bottom stat panel is
	-- required (drives both the full-screen card and the podium world cards). Every use of
	-- titleLabel/viewport below is nil-guarded.
	titleLabel = pathTo(found, "Render", "Title")
	viewport = pathTo(found, "Render", "Viewport")
	bottomFrame = pathTo(found, "Bottom")
	if bottomFrame then
		bottomHome = bottomFrame.Position
	end

	if not bottomFrame then
		warn("[WinStats] authored Bottom panel missing; win screen disabled")
		screen = nil
	end
end

function WinStatsController:Start()
	if not screen then
		return
	end
	suppressOldPanel()
	Network.OnClientEvent("Scoreboard"):Connect(onScoreboard)
	Network.OnClientEvent("RoundPhase"):Connect(onRoundPhase)
end

return WinStatsController
