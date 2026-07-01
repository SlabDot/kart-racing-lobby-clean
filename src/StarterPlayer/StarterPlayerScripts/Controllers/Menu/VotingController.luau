--@title: VotingController
--@author: wharkk
--@date: 06/19/26
--[[@description: Client map-voting UI. Drives the authored MapVoting screen
	(StarterGui.Match.MapVoting — a 2×2 map grid) from the OpenVote payload: fills each tile's
	image/name, lays a click button over it to fire CastVote, live-updates per-tile vote tallies as
	badges, and highlights your pick. Registered {show=vote} in the central UI, so it shows only
	while a vote is open. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)

local UI = require(script.Parent.Parent:WaitForChild("Scripts"):WaitForChild("UI"))
local BootGate = require(script.Parent.Parent:WaitForChild("Scripts"):WaitForChild("BootGate"))
local MatchBackdrop = require(script.Parent.Parent:WaitForChild("Scripts"):WaitForChild("MatchBackdrop"))

local VotingController = {}

local player = Players.LocalPlayer

local ACCENT = Color3.fromRGB(120, 200, 255)

type Tile = {
	frame: GuiObject,
	image: ImageLabel?,
	title: TextLabel?,
	shadow: TextLabel?,
	badge: TextLabel,
	stroke: UIStroke,
	candidateId: string?,
	voterRow: Frame?, -- holder laying out this map's voter avatars in a row
	picTemplate: GuiObject?, -- the authored PlayerPic, cloned per voter
}

local titleLabel: TextLabel? = nil
local tiles: { Tile } = {}

-- True only when the authored MapVoting screen bound; guards Start.
local enabled = false

local candidateIds: { string } = {}
local currentVote: string? = nil
local voteEndsAt: number? = nil
local isOpen = false

local function setSelected(id: string?)
	currentVote = id
	for _, t in tiles do
		t.stroke.Enabled = id ~= nil and t.candidateId == id
	end
end

local MAX_AVATARS = 8

-- Each tile carries an authored PlayerPic (Outer/Inner) — the voter-avatar style. We hide that one and
-- use it as a template, laying clones out in a centered horizontal row at its spot.
local function setupVoterRow(frame: GuiObject): (Frame?, GuiObject?)
	local pic = frame:FindFirstChild("PlayerPic")
	if not (pic and pic:IsA("GuiObject")) then
		return nil, nil
	end
	local template = pic:Clone()
	pic.Visible = false
	local holder = Instance.new("Frame")
	holder.Name = "VoterRow"
	holder.BackgroundTransparency = 1
	holder.AnchorPoint = Vector2.new(0.5, 0.5)
	holder.Position = UDim2.new(0.5, 0, pic.Position.Y.Scale, pic.Position.Y.Offset)
	holder.Size = UDim2.new(0.92, 0, pic.Size.Y.Scale, pic.Size.Y.Offset)
	holder.ZIndex = pic.ZIndex + 1
	holder.Parent = frame
	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Horizontal
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.VerticalAlignment = Enum.VerticalAlignment.Center
	layout.Padding = UDim.new(0, 3)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = holder
	return holder, template
end

-- Show one avatar per voter on this tile's map (rebuilt each tally update; cleared with {}).
local function setVoters(tile: Tile, userIds: { number })
	local holder = tile.voterRow
	local template = tile.picTemplate
	if not (holder and template) then
		return
	end
	for _, c in holder:GetChildren() do
		if not c:IsA("UIListLayout") then
			c:Destroy()
		end
	end
	for i, uid in userIds do
		if i > MAX_AVATARS then
			break
		end
		local pic = template:Clone()
		pic.Visible = true
		pic.Size = UDim2.fromScale(0, 1) -- square, sized to the row height (the authored PlayerPic height)
		pic.Position = UDim2.new()
		pic.AnchorPoint = Vector2.new(0, 0)
		pic.LayoutOrder = i
		if not pic:FindFirstChildWhichIsA("UIAspectRatioConstraint") then
			local ar = Instance.new("UIAspectRatioConstraint")
			ar.AspectRatio = 1
			ar.Parent = pic
		end
		local target = pic:FindFirstChild("Inner") or pic
		local img = target:FindFirstChild("Avatar") :: ImageLabel?
		if not img then
			img = Instance.new("ImageLabel")
			img.Name = "Avatar"
			img.BackgroundTransparency = 1
			img.Size = UDim2.fromScale(1, 1)
			img.ZIndex = pic.ZIndex + 1
			local corner = Instance.new("UICorner")
			corner.CornerRadius = UDim.new(1, 0)
			corner.Parent = img
			img.Parent = target
		end
		img.Image = "rbxthumb://type=AvatarHeadShot&id=" .. tostring(uid) .. "&w=150&h=150"
		pic.Parent = holder
	end
end

local function onOpenVote(payload: any)
	-- Don't pop the vote grid under the join loading screen; BootGate.onRelease re-syncs so a vote
	-- in progress opens then, with the server's remaining time.
	if BootGate.isActive() then
		return
	end

	candidateIds = {}
	for i, t in tiles do
		local cand = payload.candidates[i]
		if cand then
			t.candidateId = cand.name
			t.frame.Visible = true
			if t.image then
				t.image.Image = cand.imageId or ""
			end
			if t.title then
				t.title.Text = cand.displayName
			end
			if t.shadow then
				t.shadow.Text = cand.displayName
			end
			t.badge.Text = ""
			t.badge.Visible = false
			t.stroke.Enabled = false
			setVoters(t, {}) -- clear any avatars from a previous vote
			table.insert(candidateIds, cand.name)
		else
			t.candidateId = nil
			t.frame.Visible = false
		end
	end
	if #payload.candidates > #tiles then
		warn(string.format("[VotingController] %d candidates but only %d tiles — extras not shown", #payload.candidates, #tiles))
	end

	if titleLabel then
		titleLabel.Text = "VOTE: NEXT MAP"
	end
	currentVote = nil
	voteEndsAt = os.clock() + (payload.duration or 0)
	isOpen = true
	MatchBackdrop.show()
	UI.setContext("vote", true)
end

-- payload per map is either a voter list { userId, ... } (VoteSession — drives avatars) or a bare count
-- number (legacy VotingService). Handle both: count from the list length or the number; avatars only
-- when we have the list.
local function onVoteUpdated(payload: any)
	for _, t in tiles do
		if t.candidateId then
			local v = payload[t.candidateId]
			local list: { number } = {}
			local count = 0
			if typeof(v) == "table" then
				list = v
				count = #v
			elseif typeof(v) == "number" then
				count = v
			end
			t.badge.Text = if count == 1 then "1 vote" else tostring(count) .. " votes"
			t.badge.Visible = true
			setVoters(t, list)
		end
	end
end

local function onVoteResolved(winner: string)
	setSelected(winner) -- flash the winner before the screen hides
	isOpen = false
	voteEndsAt = nil
	MatchBackdrop.hide()
	UI.setContext("vote", false)
	candidateIds = {}
end

-- The authored map tiles are display Frames, not buttons — lay a transparent TextButton over each.
local function overlayButton(frame: Instance, onClick: () -> ())
	local b = Instance.new("TextButton")
	b.Name = "ClickCapture"
	b.BackgroundTransparency = 1
	b.Text = ""
	b.AutoButtonColor = false
	b.Size = UDim2.fromScale(1, 1)
	b.ZIndex = 50
	b.Active = true
	b.Selectable = true
	b.Parent = frame
	b.Activated:Connect(onClick)
end

local function makeBadge(frame: Instance): TextLabel
	local badge = Instance.new("TextLabel")
	badge.Name = "VoteBadge"
	badge.AnchorPoint = Vector2.new(1, 0)
	badge.Position = UDim2.fromScale(0.97, 0.04)
	badge.Size = UDim2.fromScale(0.4, 0.13)
	badge.BackgroundColor3 = Color3.fromRGB(14, 18, 30)
	badge.BackgroundTransparency = 0.15
	badge.Text = ""
	badge.Visible = false
	badge.TextColor3 = Color3.fromRGB(235, 242, 255)
	badge.TextScaled = true
	badge.Font = Enum.Font.GothamBold
	badge.ZIndex = 60
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 6)
	corner.Parent = badge
	badge.Parent = frame
	return badge
end

local function bind(): boolean
	local screen = UI.wait("MapVoting", 10)
	local main = screen and screen:FindFirstChild("Main")
	local maps = main and main:FindFirstChild("Maps")
	if not maps then
		return false
	end

	-- The shared MatchBackdrop (one ScreenGui, IgnoreGuiInset, matches the selector/loading fill) is what
	-- the vote reads on — shown in onOpenVote. It sits just below the screens, so raise this grid's
	-- ScreenGui above it (and above lobby UI) so the tiles render over the backdrop, not under it.
	if screen:IsA("ScreenGui") then
		screen.DisplayOrder = MatchBackdrop.DISPLAY_ORDER + 2
	end
	titleLabel = (main:FindFirstChild("Header") and main.Header:FindFirstChild("Title")) :: TextLabel?

	-- Fixed display order across the 2×2 grid.
	local order = {
		maps:FindFirstChild("Row1") and maps.Row1:FindFirstChild("Map1"),
		maps:FindFirstChild("Row1") and maps.Row1:FindFirstChild("Map2"),
		maps:FindFirstChild("Row2") and maps.Row2:FindFirstChild("Map1"),
		maps:FindFirstChild("Row2") and maps.Row2:FindFirstChild("Map2"),
	}
	for _, frame in order do
		if not (frame and frame:IsA("GuiObject")) then
			continue
		end
		local mapName = frame:FindFirstChild("MapName")
		local stroke = Instance.new("UIStroke")
		stroke.Thickness = 4
		stroke.Color = ACCENT
		stroke.Enabled = false
		stroke.Parent = frame
		local voterRow, picTemplate = setupVoterRow(frame :: GuiObject)
		local tile: Tile = {
			frame = frame :: GuiObject,
			image = frame:FindFirstChild("MapImage") :: ImageLabel?,
			title = (mapName and mapName:FindFirstChild("Title")) :: TextLabel?,
			shadow = (mapName and mapName:FindFirstChild("Shadow")) :: TextLabel?,
			badge = makeBadge(frame),
			stroke = stroke,
			candidateId = nil,
			voterRow = voterRow,
			picTemplate = picTemplate,
		}
		frame.Visible = false
		overlayButton(frame, function()
			if isOpen and tile.candidateId then
				Network:FireServer("CastVote", tile.candidateId)
				setSelected(tile.candidateId)
			end
		end)
		table.insert(tiles, tile)
	end
	return #tiles > 0
end

function VotingController:Init()
	if not bind() then
		warn("[VotingController] MapVoting screen failed to bind; voting UI disabled")
		enabled = false
		return
	end
	enabled = true
end

function VotingController:Start()
	if not enabled then
		return
	end
	-- These remotes only exist once a match opens a vote (no global VotingService in the lobby), so
	-- their no-timeout WaitForChild must run off the loader thread or it stalls module startup.
	task.spawn(function()
		Network.OnClientEvent("OpenVote"):Connect(onOpenVote)
		Network.OnClientEvent("VoteUpdated"):Connect(onVoteUpdated)
		Network.OnClientEvent("VoteResolved"):Connect(onVoteResolved)
	end)

	-- Loading screen gone: ask the server to replay the current phase, so a vote opened while we
	-- were loading shows now.
	BootGate.onRelease(function()
		pcall(function()
			Network:FireServer("RoundPhaseSyncRequest")
		end)
	end)

	task.spawn(function()
		while true do
			task.wait(0.25)
			if isOpen and voteEndsAt and titleLabel then
				local remaining = math.max(0, math.floor(voteEndsAt - os.clock() + 0.5))
				titleLabel.Text = string.format("VOTE: NEXT MAP — %ds", remaining)
			end
		end
	end)
end

return VotingController
