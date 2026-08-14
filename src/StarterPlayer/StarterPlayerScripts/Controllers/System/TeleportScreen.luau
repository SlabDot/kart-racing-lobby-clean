--!strict
--@title: TeleportScreen
--[[@description:
	The boot loading screen, raised a second time over a teleport into a match. Covers the reserve +
	TeleportAsync round trip on this side (MatchLaunchStatus / the TeleportPending attribute), and is
	handed to Roblox as the teleport GUI so the trip itself wears the same art instead of the default
	blue screen.

	Dormant while MatchmakingConfig.MatchPlaceId is 0 — nothing teleports, so nothing raises this.
]]

local ContextActionService = game:GetService("ContextActionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TeleportService = game:GetService("TeleportService")
local TweenService = game:GetService("TweenService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Network = Import("Scripts/Network")
local Notice = Import("Notice")
local IconConfig = Import("Config/IconConfig")

local TeleportScreen = {}

local player = Players.LocalPlayer

-- Stamped by ReplicatedFirst/LoadingScreen when the JOIN overlay is finally gone. Raising over a
-- screen that is already up would stack two copies of the same art and destroy the wrong one.
local DONE_ATTR = "BootScreenDone"
-- MatchLaunch's "you are about to travel" flag. Also read by the boot screen, which holds instead of
-- lifting; this only picks it up once that screen has already gone.
local PENDING_ATTR = "TeleportPending"
-- The intro script's own exit contract: its ambient loops disconnect on this rather than fight the
-- fade for the properties they animate.
local FADING_ATTR = "FadingOut"

local FADE_IN = 0.35
local FADE_OUT = 0.4
-- Nothing on the client can tell a teleport that is merely slow from one that will never land, and
-- MatchLaunch's own retries run to about 20s. Past this the cover comes down rather than trapping
-- someone in a lobby they can still play.
local RAISE_LIMIT = 45

local SINK = "TeleportInputSink"

local spare: ScreenGui? = nil
local Settle: any = nil
local live: ScreenGui? = nil
local raiseToken: any = nil
-- A raise asked for before the spare had resolved. The spare is stamped by a ReplicatedFirst script
-- with its own boot to finish, and the tutorial marks a player pending seconds into the session — so
-- the first raise of a session can genuinely arrive first, and dropping it on the floor is the one
-- teleport in the game that shows no cover at all.
local wanted: string? = nil

-- Why a launch died, in the player's words. Anything unrecognised says nothing beyond "try again":
-- a reason string is a server-side label, not a sentence to show someone.
local FAIL_LINES: { [string]: string } = {
	["reserve-failed"] = "Couldn't get a server. Try again.",
	["teleport-failed"] = "The teleport didn't go through. Try again.",
	["party-left"] = "Your party left before it started.",
	["begin-failed"] = "No free arena right now. Try again.",
}

local function backgroundOf(gui: ScreenGui): Frame?
	local bg = gui:FindFirstChild("Background")
	return if bg and bg:IsA("Frame") then bg else nil
end

-- Same two locks the boot screen uses, and for the same reason: an Active full-screen button eats
-- mouse and touch aimed at the HUD underneath, and a max-priority ContextAction eats the keyboard,
-- including the movement keys the default control module binds through the same service.
local function lockInput(gui: ScreenGui)
	local blocker = Instance.new("TextButton")
	blocker.Name = "InputBlocker"
	blocker.Size = UDim2.fromScale(1, 1)
	blocker.BackgroundTransparency = 1
	blocker.Text = ""
	blocker.AutoButtonColor = false
	blocker.Active = true
	blocker.Modal = true
	blocker.ZIndex = 1000
	blocker.Parent = gui

	local inputs: { any } = {
		Enum.UserInputType.MouseButton1,
		Enum.UserInputType.MouseButton2,
		Enum.UserInputType.MouseButton3,
	}
	for _, key in Enum.KeyCode:GetEnumItems() do
		table.insert(inputs, key)
	end
	ContextActionService:BindActionAtPriority(SINK, function()
		return Enum.ContextActionResult.Sink
	end, false, Enum.ContextActionPriority.High.Value + 1000, table.unpack(inputs))
end

-- A plain black sheet over the art, faded off on the way in. The art itself can't be faded up: the
-- intro script owns the transparency of nearly everything under it from its first frame, so a tween
-- on those properties would be two writers on one value.
local function fadeInFrom(gui: ScreenGui)
	local sheet = Instance.new("Frame")
	sheet.Name = "FadeIn"
	sheet.Size = UDim2.fromScale(1, 1)
	sheet.BackgroundColor3 = Color3.new(0, 0, 0)
	sheet.BorderSizePixel = 0
	sheet.ZIndex = 999
	sheet.Parent = gui
	TweenService:Create(sheet, TweenInfo.new(FADE_IN), { BackgroundTransparency = 1 }):Play()
	task.delay(FADE_IN + 0.05, function()
		sheet:Destroy()
	end)
end

local function fadeOutAndDestroy(gui: ScreenGui)
	gui:SetAttribute(FADING_ATTR, true) -- the ambient loops hand their properties over rather than fight
	local info = TweenInfo.new(FADE_OUT)
	for _, d in gui:GetDescendants() do
		if d:IsA("ImageLabel") or d:IsA("ImageButton") then
			TweenService:Create(d, info, { ImageTransparency = 1 }):Play()
		elseif d:IsA("TextLabel") or d:IsA("TextButton") then
			TweenService:Create(d, info, { TextTransparency = 1, BackgroundTransparency = 1 }):Play()
		elseif d:IsA("Frame") or d:IsA("CanvasGroup") then
			TweenService:Create(d, info, { BackgroundTransparency = 1 }):Play()
		end
	end
	task.delay(FADE_OUT + 0.05, function()
		gui:Destroy()
	end)
end

-- PUBLIC --------------------------------------------------------------------

function TeleportScreen.setStatus(text: string)
	if live and Settle then
		live:SetAttribute(Settle.STATUS_ATTR, text)
	end
end

function TeleportScreen.raise(status: string?)
	if live then
		if status then
			TeleportScreen.setStatus(status)
		end
		return
	end
	if not (spare and Settle) then
		wanted = status or "Loading\226\128\166" -- raised by Init the moment the spare lands
		return
	end
	if player:GetAttribute(DONE_ATTR) ~= true then
		-- The join screen is still up and already covering this. Remembered, not dropped: the boot
		-- screen holds for a pending teleport and lifts when it clears, and the handoff between the two
		-- is the moment this cover exists for.
		wanted = status or "Loading\226\128\166"
		return
	end
	wanted = nil

	local gui = (spare :: ScreenGui):Clone()
	-- Both set BEFORE parenting: the intro script reads them on its first line, and a SkipIntro that
	-- lands a frame late is the whole logo sequence playing anyway.
	gui:SetAttribute(Settle.SKIP_ATTR, true)
	gui:SetAttribute(Settle.STATUS_ATTR, status or "Loading\226\128\166")
	gui.Enabled = true
	gui.Parent = player:WaitForChild("PlayerGui")
	live = gui
	lockInput(gui)
	fadeInFrom(gui)

	local token = {}
	raiseToken = token
	task.delay(RAISE_LIMIT, function()
		if raiseToken == token then
			warn(`[TeleportScreen] held past {RAISE_LIMIT}s with no teleport and no failure; dropping it`)
			TeleportScreen.lower()
		end
	end)
end

function TeleportScreen.lower()
	raiseToken = nil
	local gui = live
	if not gui then
		return
	end
	live = nil
	ContextActionService:UnbindAction(SINK)
	fadeOutAndDestroy(gui)
end

function TeleportScreen.isUp(): boolean
	return live ~= nil
end

-- WIRING --------------------------------------------------------------------

local function onLaunchStatus(payload: any)
	if type(payload) ~= "table" then
		return
	end
	local state = payload.state
	if state == "launching" then
		TeleportScreen.raise(if payload.tutorial == true then "Setting up your first race\226\128\166" else "Finding a server\226\128\166")
	elseif state == "retrying" then
		TeleportScreen.raise()
		TeleportScreen.setStatus(string.format("Connection failed \226\128\148 retrying (%d/%d)\226\128\166",
			tonumber(payload.attempt) or 2, tonumber(payload.of) or 3))
	elseif state == "fallback" then
		-- The teleport is off and the match is being built on this server instead. Nothing is
		-- travelling any more, so the cover has no trip left to hide.
		TeleportScreen.setStatus("Starting here instead\226\128\166")
		task.delay(1, TeleportScreen.lower)
	elseif state == "failed" then
		TeleportScreen.lower()
		Notice.fail("Couldn't start the match",
			FAIL_LINES[tostring(payload.reason)] or "Something went wrong. Try again.", { duration = 6, icon = IconConfig.FLAG })
	end
end

-- THE TRIP ITSELF. Roblox renders this GUI while the player is between servers; without it that gap
-- is the default teleport screen, which is the one moment in the whole handoff the game doesn't look
-- like itself. NO SCRIPTS RUN in a teleport GUI, so the pose is baked in with Settle and the script
-- is stripped — it is a still frame of the loading screen, not a running copy of it.
local function armTeleportGui()
	local gui = (spare :: ScreenGui):Clone()
	gui.Name = "TeleportGui"
	gui.Enabled = true
	local bg = backgroundOf(gui)
	if bg then
		Settle.apply(bg)
		local status = bg:FindFirstChild("LoadingText")
		if status and status:IsA("TextLabel") then
			status.Visible = true
			status.Text = "Loading\226\128\166"
		end
		local intro = bg:FindFirstChild("LocalScript")
		if intro then
			intro:Destroy() -- and with it the tip rotator; the authored tip is what shows
		end
	end
	TeleportService:SetTeleportGui(gui)
end

function TeleportScreen:Init()
	-- Off the Init thread: the spare is stamped by a ReplicatedFirst script that has its own boot to
	-- get through, and no lifecycle module may sit waiting on it.
	task.spawn(function()
		local gui = ReplicatedStorage:WaitForChild("LoadingSpare", 20)
		if not (gui and gui:IsA("ScreenGui")) then
			warn("[TeleportScreen] no ReplicatedStorage.LoadingSpare; teleports fall back to the default screen")
			return
		end
		spare = gui
		local bg = backgroundOf(gui)
		local module = bg and bg:FindFirstChild("LocalScript")
		module = module and module:FindFirstChild("Settle")
		if not (module and module:IsA("ModuleScript")) then
			warn("[TeleportScreen] LoadingSpare has no Settle module; teleport cover disabled")
			spare = nil
			return
		end
		Settle = require(module) :: any
		-- pcall'd on its own: SetTeleportGui failing is a worse-looking teleport, not a reason to lose
		-- the cover on this side too.
		local ok, err = pcall(armTeleportGui)
		if not ok then
			warn("[TeleportScreen] couldn't arm the teleport GUI: " .. tostring(err))
		end
		if wanted then
			TeleportScreen.raise(wanted) -- a trip that started before there was anything to cover it with
		end
	end)
end

function TeleportScreen:Start()
	-- Spawned: OnClientEvent resolves the remote with a WaitForChild, and no lifecycle thread may
	-- block on one.
	task.spawn(function()
		Network.OnClientEvent("MatchLaunchStatus"):Connect(onLaunchStatus)
	end)

	-- The attribute and the remote are two views of the same trip, and either can arrive first: the
	-- tutorial marks a player pending before it launches anything, while a queue's launch fires the
	-- remote first. Whichever lands first raises; the status line is the remote's job either way.
	player:GetAttributeChangedSignal(PENDING_ATTR):Connect(function()
		if player:GetAttribute(PENDING_ATTR) == true then
			TeleportScreen.raise()
		elseif live then
			-- Cleared without a "failed" — MatchLaunch drops it on every path that stops travelling.
			TeleportScreen.lower()
		end
	end)

	-- A player marked pending WHILE the join screen was still up (the tutorial decides that early) gets
	-- no second attribute change to raise on, so pick it up the moment that screen finally leaves.
	player:GetAttributeChangedSignal(DONE_ATTR):Connect(function()
		if player:GetAttribute(DONE_ATTR) == true and player:GetAttribute(PENDING_ATTR) == true then
			TeleportScreen.raise()
		end
	end)

	-- BOTH FLAGS AS THEY ALREADY ARE, not only as they change. The tutorial marks a player pending
	-- during their boot, which is before this controller Starts — so on that path neither signal above
	-- ever fires and the cover would never go up at all. A changed-signal only ever tells you about the
	-- future; this is the present.
	if player:GetAttribute(PENDING_ATTR) == true then
		TeleportScreen.raise()
	end
end

return TeleportScreen
