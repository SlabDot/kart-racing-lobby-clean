--!strict
--@title: AdminPageFootball
--[[@description:
	The Football category: run a kickabout on the lobby pitch. Buttons send
	{ action = "football", op }; FootballService owns every rule.

	The scoreline comes off replicated attributes rather than a remote -- each player's side is the
	FootballTeam attribute FootballService stamps, and the score is Team1Score/Team2Score on the
	pitch model. Nothing here polls the server.
]]

local Players = game:GetService("Players")

local Controllers = script:FindFirstAncestor("Controllers")
local Import = require(Controllers.Shared.Import)
local FootballConfig = Import("Config/FootballConfig")
local AdminKit = require(script.Parent.AdminKit)

local AdminPageFootball = {}

local TEAM_ATTR = "FootballTeam" -- written by FootballService
local OPS = { Start = "start", TPEveryone = "gather", Shuffle = "shuffle", Reset = "reset", Stop = "stop" }

function AdminPageFootball.build(section: Frame, ctx: AdminKit.Ctx)
	local buttons = section:FindFirstChild("Buttons")
	local stats = section:FindFirstChild("Stats")
	if not (buttons and stats) then
		warn("[AdminPageFootball] Football section missing Buttons / Stats; page disabled")
		return
	end

	for name, op in OPS do
		local node = buttons:FindFirstChild(name) :: GuiObject?
		if not node then
			continue
		end
		local label = AdminKit.title(node)
		local text = if label then label.Text else name
		local btn = AdminKit.clicker(node)
		ctx.motion(btn)
		-- Clearing the pitch and kicking off both move everyone at once, so they cost two clicks.
		local confirm = if op == "stop" or op == "start" then text else nil
		ctx.bind(btn.Activated:Connect(function()
			ctx.send({ action = "football", op = op }, confirm)
		end))
	end

	local scores = { stats:FindFirstChild("ScoreRed") :: TextLabel?, stats:FindFirstChild("ScoreBlue") :: TextLabel? }
	local counts = { stats:FindFirstChild("PlayersRed") :: TextLabel?, stats:FindFirstChild("PlayersBlue") :: TextLabel? }

	local refresh: () -> ()
	local dirty = false
	-- gather/shuffle move players one at a time and each move fires twice (drop + join); coalesce to
	-- one repaint per frame instead of one per fire.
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

	-- Re-resolved rather than captured once: the pitch is world content and can stream in after the
	-- panel is built.
	local pitchCache: Instance? = nil
	local function pitch(): Instance?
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

	refresh = function()
		local root = pitch()
		local on = { 0, 0 }
		for _, p in Players:GetPlayers() do
			local side = p:GetAttribute(TEAM_ATTR)
			if side == 1 or side == 2 then
				on[side] += 1
			end
		end
		for side = 1, 2 do
			local score = scores[side]
			if score then
				local s = if root then root:GetAttribute("Team" .. side .. "Score") else nil
				score.Text = tostring(if type(s) == "number" then s else 0)
			end
			local count = counts[side]
			if count then
				count.Text = string.format("%d players", on[side])
			end
		end
	end

	local watched: { [Player]: true } = {}
	local function watch(p: Player)
		if watched[p] then
			return
		end
		watched[p] = true
		ctx.bind(p:GetAttributeChangedSignal(TEAM_ATTR):Connect(invalidate))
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
	refresh()
end

return AdminPageFootball
