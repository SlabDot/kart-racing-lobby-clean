--[[
	LoadingScreen — full-screen black overlay shown from the very first
	frame of the client until the match world is ready to look at.

	"Ready" means:
	  • `SlotAssigned` arrived — we know our podium / camera target.
	  • First `StateChanged` arrived — HUD has data to render.
	  • The LL prefab has replicated in (Arena.SeatPlayerCharacter ran on
	    the server and the part exists on the client).

	Hides via a quick fade. Mounted before any other UI so it covers the
	intermediate "blank world / camera not placed / patron card flashes"
	beat that the player otherwise sees during initial replication.
--]]

local Players      = game:GetService("Players")
local RunService   = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

-- Read sizing from the central Tokens module so this screen tunes the
-- same way every Component-based screen does. Resolved at module-load
-- time; LoadingScreen runs early enough that the camera viewport is
-- already populated for the desktop/touch detection.
local Framework = Players.LocalPlayer:WaitForChild("PlayerScripts")
	:WaitForChild("UI"):WaitForChild("Framework")
local Tokens = require(Framework:WaitForChild("Tokens"))

local LoadingScreen = {}

local gui
local titleLabel
local subLabel
local hidden = false

local gotSlot, gotState, gotPrefab = false, false, false

local function buildGui()
	local playerGui = Players.LocalPlayer:WaitForChild("PlayerGui")
	gui = Instance.new("ScreenGui")
	gui.Name = "LoadingOverlay"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 999     -- above every other screen
	gui.Parent = playerGui

	local dim = Instance.new("Frame")
	dim.Name = "Dim"
	dim.Size = UDim2.fromScale(1, 1)
	dim.BackgroundColor3 = Color3.fromRGB(8, 10, 16)
	dim.BorderSizePixel = 0
	dim.Parent = gui

	-- Larger title + wider label on desktop so the text doesn't read as a
	-- small island on a 1920×1080 monitor. Mobile shrinks via Tokens.
	local titleSize = Tokens.Pick(Tokens.Loading.TitleSize)
	local subSize   = Tokens.Pick(Tokens.Loading.SubSize)
	local titleW    = Tokens.Pick(Tokens.Loading.TitleW)
	local subW      = Tokens.Pick(Tokens.Loading.SubW)

	titleLabel = Instance.new("TextLabel")
	titleLabel.Name = "Title"
	titleLabel.AnchorPoint = Vector2.new(0.5, 0.5)
	titleLabel.Position = UDim2.fromScale(0.5, 0.5)
	titleLabel.Size = UDim2.new(0, titleW, 0, titleSize + 24)
	titleLabel.BackgroundTransparency = 1
	titleLabel.Font = Enum.Font.GothamBold
	titleLabel.TextSize = titleSize
	titleLabel.TextColor3 = Color3.fromRGB(220, 225, 240)
	titleLabel.Text = "ENTERING THE ARENA"
	titleLabel.Parent = gui

	subLabel = Instance.new("TextLabel")
	subLabel.Name = "Sub"
	subLabel.AnchorPoint = Vector2.new(0.5, 0)
	subLabel.Position = UDim2.new(0.5, 0, 0.5, titleSize + 4)
	subLabel.Size = UDim2.new(0, subW, 0, subSize + 12)
	subLabel.BackgroundTransparency = 1
	subLabel.Font = Enum.Font.Gotham
	subLabel.TextSize = subSize
	subLabel.TextColor3 = Color3.fromRGB(150, 158, 180)
	subLabel.Text = "Loading…"
	subLabel.Parent = gui
end

-- Try to find a Little Legend prefab — any descendant Model under
-- workspace.Arena tagged with an OwnerSlot. We don't filter by our own
-- slot here because the LoadingScreen runs before SlotAssigned has set
-- selfSlot; the existence of *any* seated prefab means the arena has
-- replicated enough to look at.
local function prefabReady()
	local arena = workspace:FindFirstChild("Arena")
	if not arena then return false end
	for _, podium in ipairs(arena:GetChildren()) do
		local avatar = podium:FindFirstChild("PlayerAvatar")
		local folder = avatar and avatar:FindFirstChild("Avatar")
		if folder and folder:FindFirstChildOfClass("Model") then
			return true
		end
	end
	return false
end

local function tryHide()
	if hidden then return end
	if not (gotSlot and gotState and gotPrefab) then return end
	hidden = true
	if not gui then return end
	local fade = TweenService:Create(gui:FindFirstChild("Dim"),
		TweenInfo.new(0.5, Enum.EasingStyle.Quad), { BackgroundTransparency = 1 })
	local fadeT = TweenService:Create(titleLabel,
		TweenInfo.new(0.5, Enum.EasingStyle.Quad), { TextTransparency = 1 })
	local fadeS = TweenService:Create(subLabel,
		TweenInfo.new(0.5, Enum.EasingStyle.Quad), { TextTransparency = 1 })
	fade:Play(); fadeT:Play(); fadeS:Play()
	task.delay(0.55, function()
		if gui then gui:Destroy(); gui = nil end
	end)
end

function LoadingScreen.Mount()
	buildGui()
	-- Poll for the prefab — replication is async and there's no signal
	-- to subscribe to. Cheap; runs until prefabReady() flips or we hide.
	task.spawn(function()
		while not hidden and not gotPrefab do
			if prefabReady() then
				gotPrefab = true
				tryHide()
				return
			end
			task.wait(0.1)
		end
	end)
	-- Hard timeout — never trap the player on the loading screen if the
	-- world genuinely never replicates. 10 seconds is well past the slowest
	-- real load we've measured.
	task.delay(10, function()
		if not hidden then
			gotSlot, gotState, gotPrefab = true, true, true
			tryHide()
		end
	end)
end

function LoadingScreen.SlotReady()
	gotSlot = true
	if subLabel then subLabel.Text = "Preparing your podium…" end
	tryHide()
end

function LoadingScreen.StateReady()
	gotState = true
	tryHide()
end

return LoadingScreen
