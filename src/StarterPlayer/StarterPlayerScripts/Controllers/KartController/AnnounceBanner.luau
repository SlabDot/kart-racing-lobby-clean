--!strict
--@title: AnnounceBanner
--[[@description:
	Server-wide announcement banner. Listens on the AdminAnnounce RemoteEvent
	(fired by AdminActions when an admin sends a message) and shows a top-center
	banner to EVERY player — so this is attached for all clients, not gated to
	admins like the panel. Slides in, holds, slides out.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local AnnounceBanner = {}

local HOLD = 4.5 -- seconds the banner stays fully on screen

local function findRemote(name: string): RemoteEvent?
	local events = ReplicatedStorage:FindFirstChild("Events")
	if not events then return nil end
	local r = events:FindFirstChild(name)
	return if r and r:IsA("RemoteEvent") then r else nil
end

function AnnounceBanner.attach()
	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui") :: PlayerGui

	local gui = Instance.new("ScreenGui")
	gui.Name = "AnnounceBanner"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 60
	gui.Parent = playerGui

	-- token guards overlapping announcements: a newer one supersedes the older's
	-- pending hide/slide-out so the banner doesn't flicker away early.
	local token = 0

	local card = Instance.new("Frame")
	card.AnchorPoint = Vector2.new(0.5, 0)
	card.Position = UDim2.new(0.5, 0, 0, -90) -- parked just off the top
	card.Size = UDim2.new(0, 560, 0, 64)
	card.BackgroundColor3 = Color3.fromRGB(24, 18, 28)
	card.BorderSizePixel = 0
	card.Visible = false
	card.Parent = gui
	do
		local c = Instance.new("UICorner")
		c.CornerRadius = UDim.new(0, 14)
		c.Parent = card
		local s = Instance.new("UIStroke")
		s.Thickness = 2
		s.Color = Color3.fromRGB(236, 72, 153)
		s.Parent = card
		local grad = Instance.new("UIGradient")
		grad.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, Color3.fromRGB(44, 22, 38)),
			ColorSequenceKeypoint.new(1, Color3.fromRGB(20, 20, 32)),
		})
		grad.Rotation = 6
		grad.Parent = card
	end

	local heading = Instance.new("TextLabel")
	heading.BackgroundTransparency = 1
	heading.Position = UDim2.new(0, 16, 0, 8)
	heading.Size = UDim2.new(1, -32, 0, 16)
	heading.Font = Enum.Font.GothamBold
	heading.TextSize = 12
	heading.TextXAlignment = Enum.TextXAlignment.Left
	heading.TextColor3 = Color3.fromRGB(255, 150, 190)
	heading.Text = "📢  ANNOUNCEMENT"
	heading.Parent = card

	local body = Instance.new("TextLabel")
	body.BackgroundTransparency = 1
	body.Position = UDim2.new(0, 16, 0, 26)
	body.Size = UDim2.new(1, -32, 0, 30)
	body.Font = Enum.Font.GothamMedium
	body.TextSize = 18
	body.TextXAlignment = Enum.TextXAlignment.Left
	body.TextWrapped = true
	body.TextColor3 = Color3.fromRGB(255, 240, 246)
	body.Text = ""
	body.Parent = card

	local SHOWN = UDim2.new(0.5, 0, 0, 24)
	local HIDDEN = UDim2.new(0.5, 0, 0, -90)

	local function show(fromName: string, text: string)
		token += 1
		local myToken = token
		heading.Text = string.format("📢  ANNOUNCEMENT  ·  %s", fromName)
		body.Text = text
		card.Visible = true
		TweenService:Create(card, TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
			Position = SHOWN,
		}):Play()
		task.delay(HOLD, function()
			if myToken ~= token then return end -- superseded by a newer announcement
			TweenService:Create(card, TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
				Position = HIDDEN,
			}):Play()
			task.delay(0.3, function()
				if myToken == token then card.Visible = false end
			end)
		end)
	end

	local function bind(remote: RemoteEvent)
		remote.OnClientEvent:Connect(function(fromName, text)
			if type(text) ~= "string" then return end
			show(if type(fromName) == "string" then fromName else "Admin", text)
		end)
	end

	local remote = findRemote("AdminAnnounce")
	if remote then
		bind(remote)
	else
		local events = ReplicatedStorage:WaitForChild("Events")
		local r = events:WaitForChild("AdminAnnounce", 30)
		if r and r:IsA("RemoteEvent") then bind(r) end
	end
end

return AnnounceBanner
