--!strict
--@title: MatchListController
--[[@description:
	On-screen browser for the live matches (StarterGui.MatchSpetcate): a scrollable list of the active
	match scenes, each row showing the match id + who's in it, with a Spectate button that hands off to
	MatchSpectateController.WatchMatch. Opened from the world "Spectate" surfaces (MatchesBoardController),
	replacing their per-row direct-spectate with this richer list. Loads in the lobby (NOT MatchOnly) so
	lobby players can browse. The live list is read from MatchScene (the replicated Workspace.Matches
	scenes) — the same source the server paints the world board from.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)

local SharedUI = script.Parent.Parent:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local HudScale = require(SharedUI:WaitForChild("HudScale"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))

local MatchSpectate = require(script.Parent:WaitForChild("MatchSpectateController"))

local MatchListController = {}

local MAX_NAMES = 3

local screen: ScreenGui?
local content: ScrollingFrame?
local template: Frame?
local rows: { Frame } = {}
local refreshQueued = false

type MatchInfo = { id: string, names: { string }, extra: number }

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

local function setText(label: any, text: string)
	if label and label:IsA("TextLabel") then
		label.Text = text
	end
end

-- Live match scenes (skip the free-roam Lobby scene). Present players resolve to @username; bots and
-- any owner not in this server fold into the "+N" overflow count.
local function liveMatches(): { MatchInfo }
	local out: { MatchInfo } = {}
	local root = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
	if not root then
		return out
	end
	for _, scene in root:GetChildren() do
		if scene.Name == MatchScene.LOBBY_SCENE then
			continue
		end
		local kf = scene:FindFirstChild("Karts")
		if not kf then
			continue
		end
		local names: { string } = {}
		local extra = 0
		for _, k in kf:GetChildren() do
			if not k:IsA("Model") then
				continue
			end
			local oid = k:GetAttribute("OwnerUserId")
			local p = if typeof(oid) == "number" then Players:GetPlayerByUserId(oid :: number) else nil
			if p and not k:GetAttribute("SimBot") then
				table.insert(names, "@" .. p.Name)
			else
				extra += 1
			end
		end
		table.insert(out, { id = scene.Name, names = names, extra = extra })
	end
	table.sort(out, function(a, b)
		return a.id < b.id
	end)
	return out
end

local function playersText(m: MatchInfo): string
	local shown: { string } = {}
	for i = 1, math.min(MAX_NAMES, #m.names) do
		shown[i] = m.names[i]
	end
	local overflow = (#m.names - #shown) + m.extra
	local s = if #shown > 0 then table.concat(shown, ",") else "—"
	if overflow > 0 then
		s ..= ",+" .. overflow
	end
	return s
end

local function clearRows()
	for _, r in rows do
		r:Destroy()
	end
	table.clear(rows)
end

local function rebuild()
	if not (content and template) then
		return
	end
	clearRows()
	for i, m in liveMatches() do
		local row = template:Clone()
		row.Name = "Match_" .. m.id
		row.Visible = true
		row.LayoutOrder = i
		setText(pathTo(row, "Base", "Match", "Title"), m.id)
		setText(pathTo(row, "Base", "Players", "Title"), playersText(m))

		local btn = pathTo(row, "SpectateButton", "Main")
		if btn and btn:IsA("GuiButton") then
			UIAnim.bindButton(btn)
			btn.Activated:Connect(function()
				MatchListController.Close()
				MatchSpectate.WatchMatch(m.id)
			end)
		end
		row.Parent = content
		table.insert(rows, row)
	end
end

local function scheduleRefresh()
	if refreshQueued or not (screen and screen.Visible) then
		return
	end
	refreshQueued = true
	task.defer(function()
		refreshQueued = false
		if screen and screen.Visible then
			rebuild()
		end
	end)
end

local function makeCloseButton(parent: ScreenGui)
	local b = Instance.new("TextButton")
	b.Name = "CloseButton"
	b.AnchorPoint = Vector2.new(1, 0)
	b.Position = UDim2.new(1, -16, 0, 16)
	b.Size = UDim2.fromOffset(46, 46)
	b.BackgroundColor3 = Color3.fromRGB(28, 32, 50)
	b.TextColor3 = Color3.fromRGB(240, 242, 250)
	b.Text = "✕"
	b.TextScaled = true
	b.Font = Enum.Font.GothamBold
	b.ZIndex = 50
	Instance.new("UICorner").Parent = b
	b.Parent = parent
	UIAnim.bindButton(b)
	b.Activated:Connect(function()
		MatchListController.Close()
	end)
end

function MatchListController.Open(): boolean
	if not screen then
		return false
	end
	rebuild()
	if not screen.Visible then
		UiSound.play(UiSound.OPEN, 0.5)
	end
	screen.Visible = true
	return true
end

-- Not a MenuManager menu (it opens off a world surface, over whatever else is up), so the cue every
-- registered panel gets for free is played here.
function MatchListController.Close()
	if screen and screen.Visible then
		UiSound.close()
		screen.Visible = false
	end
end

function MatchListController:Init()
	local found = UI.wait("MatchSpetcate", 10) :: Frame?
	if not found then
		warn("[MatchListController] MatchUI.MatchSpetcate missing; match list disabled")
		return
	end
	screen = found
	found.Visible = false

	content = pathTo(found, "Content")
	if not content then
		warn("[MatchListController] MatchSpetcate.Content missing; match list disabled")
		screen = nil
		return
	end
	HudScale.attach(content)

	-- The authored Content ships 5 identical Main frames; the first is our row template and the rest are
	-- edit-time samples we drop.
	local mains: { Frame } = {}
	for _, c in content:GetChildren() do
		if c:IsA("Frame") and c.Name == "Main" then
			table.insert(mains, c)
		end
	end
	template = mains[1]
	if not template then
		warn("[MatchListController] no Main template frame in MatchSpetcate.Content; match list disabled")
		screen = nil
		return
	end
	template.Visible = false
	for i = 2, #mains do
		mains[i]:Destroy()
	end

	makeCloseButton(found)
end

function MatchListController:Start()
	if not screen then
		return
	end
	MatchScene.observeKarts(scheduleRefresh, scheduleRefresh)
end

return MatchListController
