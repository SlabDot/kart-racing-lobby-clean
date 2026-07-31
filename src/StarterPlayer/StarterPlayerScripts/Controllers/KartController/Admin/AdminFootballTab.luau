--!strict
--@title: AdminFootballTab
--[[@description:
	The admin panel's Football page — run a kickabout on the lobby pitch. Buttons send
	{ action = "football", op } on the panel's one remote; FootballService owns every rule, this is
	a dumb sender like the rest of the panel.

	Live state comes off replicated attributes rather than a new remote: each player's side is the
	FootballTeam attribute FootballService stamps, and the scoreline is Team1Score/Team2Score on the
	pitch model. Nothing here polls the server.

	Visuals are authored at StarterGui.DebugUI.AdminPanel.Window.Body.RightCol.Content.Football; this
	only clones ActionBtnTemplate / PitchRowTemplate and writes text, team colours and scores.
]]

local Players = game:GetService("Players")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local FootballConfig = Import("Config/FootballConfig")

local AdminFootballTab = {}

export type Ctx = {
	page: Frame,
	send: ({ [string]: any }) -> (),
	setStatus: (msg: string, good: boolean?) -> (),
	targetLabel: () -> string,
	target: () -> (number | string),
	onTargetChange: (() -> ()) -> (),
	track: (Instance) -> (),
	bind: (RBXScriptConnection) -> (),
	motion: (GuiButton) -> (),
	palette: { card: Color3, cardSel: Color3, stroke: Color3, subtle: Color3, accent: Color3, good: Color3, warn: Color3 },
}

local TEAM_ATTR = "FootballTeam" -- written by FootballService

function AdminFootballTab.build(ctx: Ctx)
	local pal = ctx.palette
	local scroll = ctx.page:FindFirstChild("Scroll") :: ScrollingFrame?
	if not scroll then return end

	local board = scroll:FindFirstChild("Scoreboard") :: Frame?
	local pitchState = scroll:FindFirstChild("PitchState") :: TextLabel?
	local actionList = scroll:FindFirstChild("ActionList") :: Frame?
	local actionTemplate = scroll:FindFirstChild("ActionBtnTemplate") :: TextButton?
	local sideTarget = scroll:FindFirstChild("SideTarget") :: TextLabel?
	local sideRow = scroll:FindFirstChild("SideRow") :: Frame?
	local roster = scroll:FindFirstChild("Roster") :: Frame?
	local rowTemplate = scroll:FindFirstChild("PitchRowTemplate") :: Frame?
	local emptyLbl = roster and roster:FindFirstChild("EmptyLbl") :: TextLabel?
	if not (board and pitchState and actionList and actionTemplate and sideTarget and sideRow
		and roster and rowTemplate and emptyLbl) then
		warn("[AdminFootballTab] Football page missing expected structure; tab disabled")
		return
	end

	local teamColor = { FootballConfig.Teams[1].color, FootballConfig.Teams[2].color }
	local scores: { TextLabel } = {}
	local counts: { TextLabel } = {}
	for side = 1, 2 do
		local holder = board:FindFirstChild("Side" .. side) :: Frame?
		if not holder then
			warn("[AdminFootballTab] Scoreboard missing Side" .. side .. "; tab disabled")
			return
		end
		local name = holder:FindFirstChild("TeamName") :: TextLabel?
		if name then
			name.Text = FootballConfig.Teams[side].name
			name.TextColor3 = teamColor[side]
		end
		scores[side] = holder:FindFirstChild("Score") :: TextLabel
		counts[side] = holder:FindFirstChild("Count") :: TextLabel
	end

	local function actionBtn(text: string, hint: string, tint: Color3, order: number, op: string)
		local btn = actionTemplate:Clone()
		btn.Name = "Op_" .. op
		btn.Visible = true
		btn.LayoutOrder = order
		btn.Parent = actionList
		ctx.track(btn)

		local stroke = btn:FindFirstChildOfClass("UIStroke")
		if stroke then stroke.Color = tint end
		local bar = btn:FindFirstChild("Bar") :: Frame?
		if bar then bar.BackgroundColor3 = tint end
		local title = btn:FindFirstChild("ActionTitle") :: TextLabel?
		if title then title.Text = text end
		local sub = btn:FindFirstChild("ActionHint") :: TextLabel?
		if sub then sub.Text = hint end

		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(function()
			ctx.send({ action = "football", op = op })
			ctx.setStatus("⚽ " .. text)
		end))
	end

	actionBtn("▶  Start match", "gather the lobby, wipe the score, kick off", pal.good, 1, "start")
	actionBtn("👥  Gather lobby", "pull everyone on, leave the score alone", pal.accent, 2, "gather")
	actionBtn("🔀  Shuffle teams", "even, randomised re-split", pal.accent, 3, "shuffle")
	actionBtn("0—0  Reset score", "wipe the score and kick off", pal.subtle, 4, "reset")
	actionBtn("⏹  Clear pitch", "send everyone back to the lobby", pal.warn, 5, "stop")

	for side = 1, 2 do
		local btn = sideRow:FindFirstChild("Side" .. side .. "Btn") :: TextButton?
		if btn then
			btn.Text = FootballConfig.Teams[side].name
			btn.TextColor3 = teamColor[side]
			local stroke = btn:FindFirstChildOfClass("UIStroke")
			if stroke then stroke.Color = teamColor[side] end
			ctx.motion(btn)
			ctx.bind(btn.Activated:Connect(function()
				if type(ctx.target()) ~= "number" then
					ctx.setStatus("Pick ONE player in the target column first", false)
					return
				end
				ctx.send({ action = "football", op = "team", team = side })
				ctx.setStatus(string.format("⚽ %s → %s", ctx.targetLabel(), FootballConfig.Teams[side].name))
			end))
		end
	end

	local rosterClones: { Instance } = {}
	local watched: { [Player]: true } = {}
	local refresh: () -> ()
	local dirty = false

	-- gather/shuffle move every player one at a time, and each move fires this twice (drop + join).
	-- Rebuilding per fire meant thousands of clones in one burst, on a page usually not even open;
	-- coalesce to one rebuild per frame instead.
	local function invalidate()
		if dirty then
			return
		end
		dirty = true
		task.defer(function()
			dirty = false
			refresh()
		end)
	end

	local function rosterRow(player: Player, side: number, order: number)
		local row = rowTemplate:Clone()
		row.Name = "On_" .. player.Name
		row.Visible = true
		row.LayoutOrder = order
		row.Parent = roster
		table.insert(rosterClones, row)
		ctx.track(row)

		local bar = row:FindFirstChild("Bar") :: Frame?
		if bar then bar.BackgroundColor3 = teamColor[side] end
		local who = row:FindFirstChild("NameLbl") :: TextLabel?
		if who then who.Text = player.DisplayName end
		local sideLbl = row:FindFirstChild("SideLbl") :: TextLabel?
		if sideLbl then
			sideLbl.Text = FootballConfig.Teams[side].name
			sideLbl.TextColor3 = teamColor[side]
		end
	end

	-- Re-resolved rather than captured once: the pitch is world content and can stream in after the
	-- panel is built, which used to strand the tab in its "not in this place" warning forever.
	local pitchCache: Instance? = nil
	local function pitchRoot(): Instance?
		if pitchCache and pitchCache.Parent then
			return pitchCache
		end
		pitchCache = workspace:FindFirstChild(FootballConfig.RootName, true)
		if pitchCache then
			ctx.bind(pitchCache:GetAttributeChangedSignal("Team1Score"):Connect(invalidate))
			ctx.bind(pitchCache:GetAttributeChangedSignal("Team2Score"):Connect(invalidate))
		end
		return pitchCache
	end

	local function watch(player: Player)
		if watched[player] then return end
		watched[player] = true
		ctx.bind(player:GetAttributeChangedSignal(TEAM_ATTR):Connect(invalidate))
	end

	refresh = function()
		sideTarget.Text = "Target: " .. ctx.targetLabel()

		local pitch = pitchRoot()
		for side = 1, 2 do
			local s = if pitch then pitch:GetAttribute("Team" .. side .. "Score") else nil
			scores[side].Text = tostring(if type(s) == "number" then s else 0)
		end

		for _, inst in rosterClones do
			if inst.Parent then inst:Destroy() end
		end
		rosterClones = {}

		local sides: { { Player } } = { {}, {} }
		for _, p in Players:GetPlayers() do
			local side = p:GetAttribute(TEAM_ATTR)
			if side == 1 or side == 2 then
				table.insert(sides[side], p)
			end
		end
		local order = 1
		for side = 1, 2 do
			for _, p in sides[side] do
				rosterRow(p, side, order)
				order += 1
			end
			counts[side].Text = string.format("%d on", #sides[side])
		end

		local total = #sides[1] + #sides[2]
		emptyLbl.Visible = total == 0

		if not pitch then
			pitchState.Text = `⚠ {FootballConfig.RootName} is not in this place`
			pitchState.TextColor3 = pal.warn
		elseif not FootballConfig.Enabled then
			pitchState.Text = "⚠ FootballConfig.Enabled is false"
			pitchState.TextColor3 = pal.warn
		else
			pitchState.Text = string.format("first to %d  ·  %d on the pitch", FootballConfig.ScoreToWin, total)
			pitchState.TextColor3 = pal.subtle
		end
	end

	for _, p in Players:GetPlayers() do
		watch(p)
	end
	ctx.bind(Players.PlayerAdded:Connect(function(p)
		watch(p)
		invalidate()
	end))
	ctx.bind(Players.PlayerRemoving:Connect(function(p)
		watched[p] = nil
		invalidate()
	end))
	ctx.onTargetChange(invalidate)
	refresh()
end

return AdminFootballTab
