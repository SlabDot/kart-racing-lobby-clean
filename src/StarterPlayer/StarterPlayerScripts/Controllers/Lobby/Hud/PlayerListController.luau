--@title: PlayerListController
--[[@description: Lobby player strip (StarterGui.Lobby.PlayerListUI): one avatar card per player in
	the server, cloned from the authored Player1 template — a circular headshot dropped into the card's
	viewer. Refreshes on join/leave. Client-only; a "lobby" HUD so it hides during matches/spectate. ]]

local Players = game:GetService("Players")

local Controllers = script:FindFirstAncestor("Controllers")
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))

local PlayerListController = {}

local player = Players.LocalPlayer

local listFrame: Frame?
local template: Frame?
local cards: { [number]: Frame } = {}

local function headshot(userId: number): string
	return `rbxthumb://type=AvatarHeadShot&id={userId}&w=150&h=150`
end

local function fillCard(card: Frame, p: Player)
	local viewer = card:FindFirstChild("PlayerViewer")
	local circle = viewer and viewer:FindFirstChild("MainCircle")
	if circle then
		local img = circle:FindFirstChild("Headshot") :: ImageLabel?
		if not img then
			img = Instance.new("ImageLabel")
			img.Name = "Headshot"
			img.BackgroundTransparency = 1
			img.AnchorPoint = Vector2.new(0.5, 0.5)
			img.Position = UDim2.fromScale(0.5, 0.5)
			img.Size = UDim2.fromScale(1, 1)
			img.ScaleType = Enum.ScaleType.Crop
			img.ZIndex = 5
			img.Parent = circle
		end
		img.Image = headshot(p.UserId)
	end
	-- No "add friend" affordance on your own card.
	local add = card:FindFirstChild("Add")
	if add and add:IsA("GuiObject") then
		add.Visible = p ~= player
	end
	local nameLabel = card:FindFirstChild("PlayerName", true)
	if nameLabel and nameLabel:IsA("TextLabel") then
		nameLabel.Text = p.DisplayName
	end
end

local function addPlayer(p: Player)
	if cards[p.UserId] or not template or not listFrame then
		return
	end
	local card = template:Clone()
	card.Name = "P_" .. p.UserId
	card.Visible = true
	card.LayoutOrder = if p == player then 0 else 1 -- keep yourself first
	card.Parent = listFrame
	cards[p.UserId] = card
	fillCard(card, p)
end

local function removePlayer(p: Player)
	local card = cards[p.UserId]
	if card then
		card:Destroy()
		cards[p.UserId] = nil
	end
end

function PlayerListController:Init() end

function PlayerListController:Start()
	task.spawn(function()
		local gui = UI.wait("PlayerListUI", 10)
		listFrame = gui and (gui:FindFirstChild("PlayerList") :: Frame?)
		if not listFrame then
			warn("[PlayerListController] StarterGui.Lobby.PlayerListUI.PlayerList missing; player list disabled")
			return
		end
		local sample = listFrame:FindFirstChild("Player1")
		if not sample then
			warn("[PlayerListController] no Player1 card template; player list disabled")
			return
		end
		template = sample:Clone() :: Frame
		for _, c in listFrame:GetChildren() do
			if c:IsA("GuiObject") and string.match(c.Name, "^Player%d") then
				c:Destroy()
			end
		end

		for _, p in Players:GetPlayers() do
			addPlayer(p)
		end
		Players.PlayerAdded:Connect(addPlayer)
		Players.PlayerRemoving:Connect(removePlayer)
	end)
end

return PlayerListController
