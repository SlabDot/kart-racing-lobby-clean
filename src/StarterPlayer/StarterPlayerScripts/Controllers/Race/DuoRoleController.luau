--!strict
--@title: DuoRoleController
--[[@description:
	The duo gamemode's seat pick (server: DuoMode). Opens at the head of Selection with two cards —
	DRIVE or GUN — and whichever one you take hands your partner the other, so a pair only ever
	answers once. Built in code rather than authored: it lives inside the match flow, is two buttons
	wide, and never appears outside a duo match.

	The ability picker (SelectionController) waits on the same DuoRoleState packet this closes on:
	the driver gets it, the gunner never does.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Network = require(ReplicatedStorage.Scripts.Network)
local Enums = require(ReplicatedStorage.Scripts.Enums)
local DuoConfig = require(ReplicatedStorage.Config.DuoConfig)
local NoticeConfig = require(ReplicatedStorage.Config.NoticeConfig)
local IconConfig = require(ReplicatedStorage.Config.IconConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local Notice = require(SharedUI:WaitForChild("Notice"))

local DuoRoleController = {}

local player = Players.LocalPlayer

local PANEL_BG = Color3.fromRGB(16, 18, 28)
local CARD_BG = Color3.fromRGB(30, 34, 50)
local DRIVE_TINT = Color3.fromRGB(70, 176, 255)
local GUN_TINT = Color3.fromRGB(255, 138, 46)
local TEXT = Color3.fromRGB(232, 238, 252)

local screen: ScreenGui? = nil
local titleLabel: TextLabel? = nil
local partnerLabel: TextLabel? = nil
local timerLabel: TextLabel? = nil
local cards: { [string]: TextButton } = {}

local endsAt: number? = nil
local picked = false
local VOTE_HANDOFF_WAIT = 3

local function card(parent: Instance, role: string, heading: string, blurb: string, tint: Color3, x: number): TextButton
	local btn = Instance.new("TextButton")
	btn.Name = role
	btn.AnchorPoint = Vector2.new(0.5, 0.5)
	btn.Position = UDim2.fromScale(x, 0.56)
	btn.Size = UDim2.fromScale(0.42, 0.62)
	btn.BackgroundColor3 = CARD_BG
	btn.AutoButtonColor = false
	btn.Text = ""
	btn.Parent = parent

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0.08, 0)
	corner.Parent = btn

	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 3
	stroke.Color = tint
	stroke.Parent = btn

	local head = Instance.new("TextLabel")
	head.Name = "Heading"
	head.AnchorPoint = Vector2.new(0.5, 0)
	head.Position = UDim2.fromScale(0.5, 0.16)
	head.Size = UDim2.fromScale(0.86, 0.3)
	head.BackgroundTransparency = 1
	head.Font = Enum.Font.GothamBlack
	head.Text = heading
	head.TextColor3 = tint
	head.TextScaled = true
	head.Parent = btn

	local body = Instance.new("TextLabel")
	body.Name = "Blurb"
	body.AnchorPoint = Vector2.new(0.5, 1)
	body.Position = UDim2.fromScale(0.5, 0.84)
	body.Size = UDim2.fromScale(0.82, 0.26)
	body.BackgroundTransparency = 1
	body.Font = Enum.Font.GothamMedium
	body.Text = blurb
	body.TextColor3 = TEXT
	body.TextScaled = true
	body.TextWrapped = true
	body.Parent = btn

	return btn
end

local function buildUI()
	local gui = Instance.new("ScreenGui")
	gui.Name = "DuoRole"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 34
	gui.Enabled = false
	gui.Parent = player:WaitForChild("PlayerGui")

	local panel = Instance.new("Frame")
	panel.Name = "Panel"
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.Position = UDim2.fromScale(0.5, 0.5)
	panel.Size = UDim2.fromScale(0.52, 0.44)
	panel.BackgroundColor3 = PANEL_BG
	panel.BackgroundTransparency = 0.06
	panel.Parent = gui

	-- Width-dominant, so the two cards keep their shape on a phone instead of squashing (see
	-- docs/responsive-ui.md).
	local ratio = Instance.new("UIAspectRatioConstraint")
	ratio.AspectRatio = 1.7
	ratio.DominantAxis = Enum.DominantAxis.Width
	ratio.Parent = panel

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0.05, 0)
	corner.Parent = panel

	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 3
	stroke.Color = Color3.fromRGB(58, 66, 92)
	stroke.Parent = panel

	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.AnchorPoint = Vector2.new(0.5, 0)
	title.Position = UDim2.fromScale(0.5, 0.05)
	title.Size = UDim2.fromScale(0.8, 0.13)
	title.BackgroundTransparency = 1
	title.Font = Enum.Font.GothamBlack
	title.Text = "TAKE YOUR SEAT"
	title.TextColor3 = TEXT
	title.TextScaled = true
	title.Parent = panel

	local partner = Instance.new("TextLabel")
	partner.Name = "Partner"
	partner.AnchorPoint = Vector2.new(0.5, 0)
	partner.Position = UDim2.fromScale(0.5, 0.175)
	partner.Size = UDim2.fromScale(0.7, 0.08)
	partner.BackgroundTransparency = 1
	partner.Font = Enum.Font.GothamMedium
	partner.Text = ""
	partner.TextColor3 = Color3.fromRGB(160, 170, 196)
	partner.TextScaled = true
	partner.Parent = panel

	local clock = Instance.new("TextLabel")
	clock.Name = "Timer"
	clock.AnchorPoint = Vector2.new(1, 0)
	clock.Position = UDim2.fromScale(0.96, 0.05)
	clock.Size = UDim2.fromScale(0.12, 0.11)
	clock.BackgroundTransparency = 1
	clock.Font = Enum.Font.GothamBlack
	clock.Text = ""
	clock.TextColor3 = GUN_TINT
	clock.TextScaled = true
	clock.Parent = panel

	cards[DuoConfig.Driver] = card(panel, DuoConfig.Driver, "DRIVE", "You race the kart", DRIVE_TINT, 0.28)
	cards[DuoConfig.Shooter] = card(panel, DuoConfig.Shooter, "GUN", "Back seat, rocket launcher", GUN_TINT, 0.72)

	screen, titleLabel, partnerLabel, timerLabel = gui, title, partner, clock
end

local function setOpen(open: boolean)
	if screen then
		(screen :: ScreenGui).Enabled = open
	end
	if not open then
		endsAt = nil
	end
end

local function pick(role: string)
	if picked then
		return
	end
	picked = true
	Network:FireServer(DuoConfig.PickRemote, role)
	UiSound.play(UiSound.TICK, 0.6, 1.05)
	local btn = cards[role]
	if btn then
		UIAnim.punch(btn, 1.08)
	end
	if titleLabel then
		(titleLabel :: TextLabel).Text = if role == DuoConfig.Driver then "YOU DRIVE" else "YOU GUN"
	end
	if partnerLabel then
		(partnerLabel :: TextLabel).Text = "waiting for the grid…"
	end
end

local function onOpen(payload: any)
	if type(payload) ~= "table" then
		return
	end
	picked = payload.locked == true
	endsAt = os.clock() + (tonumber(payload.duration) or DuoConfig.RoleTime)
	if titleLabel then
		(titleLabel :: TextLabel).Text = "TAKE YOUR SEAT"
	end
	if partnerLabel then
		local name = if type(payload.partnerName) == "string" and payload.partnerName ~= ""
			then payload.partnerName
			else nil
		;(partnerLabel :: TextLabel).Text = if name then `with {name} — first pick takes it` else "pick your seat"
	end
	-- The map vote holds its winner on screen for a beat after resolving; opening under it would draw
	-- the seat pick over the map grid. Bounded, so a stuck vote context can't swallow the pick.
	task.spawn(function()
		local deadline = os.clock() + VOTE_HANDOFF_WAIT
		while UI.contextActive("vote") and os.clock() < deadline do
			task.wait(0.05)
		end
		if not endsAt then
			return -- the pick was already resolved while we waited
		end
		setOpen(true)
		local panel = if screen then (screen :: ScreenGui):FindFirstChild("Panel") else nil
		if panel then
			UIAnim.punch(panel :: GuiObject, 1.04)
		end
	end)
end

local function onState(payload: any)
	if type(payload) ~= "table" then
		return
	end
	setOpen(false)
	local role = payload.role
	local partner = if type(payload.partnerName) == "string" and payload.partnerName ~= "" then payload.partnerName else nil
	if type(payload.notice) == "string" and payload.notice ~= "" then
		Notice.ok(payload.notice, { icon = IconConfig.FLAG })
	elseif role == DuoConfig.Shooter then
		Notice.ok(if partner
			then NoticeConfig.fill(NoticeConfig.Say.DuoGunnerWith, { who = partner })
			else NoticeConfig.Text.DuoGunner, { icon = IconConfig.ABILITY })
	elseif role == DuoConfig.Driver then
		Notice.ok(if partner
			then NoticeConfig.fill(NoticeConfig.Say.DuoDriverWith, { who = partner })
			else NoticeConfig.Text.DuoDriver, { icon = IconConfig.KART })
	end
end

local function onRoundPhase(payload: any)
	-- Any phase past Selection: the pick is over whatever happened to it (a dev skip, a torn-down
	-- match), and a picker left on screen would sit over the countdown.
	if type(payload) == "table" and payload.phase ~= Enums.Phase.Selection then
		setOpen(false)
	end
end

function DuoRoleController:Init()
	buildUI()
	-- "manual": nothing else may raise this screen; only a duo match's own role packet does.
	UI.register("DuoRole", "manual")
end

function DuoRoleController:Start()
	for role, btn in cards do
		UIAnim.bindButton(btn)
		btn.Activated:Connect(function()
			pick(role)
		end)
	end

	task.spawn(function()
		Network.OnClientEvent(DuoConfig.OpenRemote):Connect(onOpen)
	end)
	task.spawn(function()
		Network.OnClientEvent(DuoConfig.StateRemote):Connect(onState)
	end)
	task.spawn(function()
		Network.OnClientEvent("RoundPhase"):Connect(onRoundPhase)
	end)

	RunService.Heartbeat:Connect(function()
		if not (timerLabel and endsAt) then
			return
		end
		local left = math.max(0, math.floor((endsAt :: number) - os.clock() + 0.5))
		;(timerLabel :: TextLabel).Text = left .. "s"
	end)
end

return DuoRoleController
