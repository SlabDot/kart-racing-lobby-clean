--!strict
--@title: LobbyFollowController
--[[@description:
	ADMIN. Watch one player who is NOT racing — walking the lobby, standing at the shelf, sitting on a
	queue pad. Spectate can only follow a kart on a match layer, so the half of a first-timer's life
	that happens between races (the lobby guide, the shop, the walk to the pads, and whatever they do
	just before they quit) had no camera at all.

	The readout is the point as much as the camera: their Zone, which guide beat they are on and their
	onboarding stage, all read off replicated attributes and the admin-gated roster remote. A player
	stuck in the Match zone after a race, or one whose guide never advanced, says so here rather than
	being guessed at from the outside.

	HANDS OVER RATHER THAN ENDING. The moment the followed player's MatchId becomes a real match, this
	stops and MatchSpectateController picks them up in it — so following someone out of the lobby, into
	a queue and into their race is one uninterrupted watch.

	Started by the server (SpectateService.followPlayer, from the admin panel's roster rows and
	`/spectate <player>`), which also points ReplicationFocus at them so a lobby 400 studs wide does
	not stream them out from under the camera.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ContextActionService = game:GetService("ContextActionService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local MatchLayer = Import("Scripts/MatchLayer")
local Network = Import("Scripts/Network")
local Zones = Import("Scripts/Zones")
local CameraKit = Import("CameraKit")
local KartController = Import("KartController")
local LobbyGuideConfig = Import("Config/LobbyGuideConfig")

local LobbyFollowController = {}

local player = Players.LocalPlayer
local CAM_OWNER = "LobbyFollow"
local ACTION_LEAVE = "LobbyFollowLeave"
local ROSTER_REMOTE = "OnboardingRoster"
local ROSTER_INTERVAL = 2
local READ_INTERVAL = 0.25

local target: Player? = nil
local readout: TextLabel? = nil
local roster: { [string]: any } = {}
local conn: RBXScriptConnection? = nil

local function subjectOf(who: Player): BasePart?
	local char = who.Character
	local part = char and (char:FindFirstChild("Head") or char:FindFirstChild("HumanoidRootPart"))
	return if part and part:IsA("BasePart") then part :: BasePart else nil
end

local function attr(who: Player, name: string): string
	local v = who:GetAttribute(name)
	return if typeof(v) == "string" then v else ""
end

-- Everything a stuck player looks like, in one line. Zone first: it is the value that is wrong when a
-- race has ended and the lobby never took them back (see docs/zones-and-transitions.md).
local function describe(who: Player): string
	local zone = attr(who, Zones.ATTR)
	local row = roster[tostring(who.UserId)]
	local state = if type(row) == "table" then tostring(row.lessonShort or row.stage) else "?"
	local beat = attr(who, LobbyGuideConfig.ATTR)
	local match = attr(who, MatchLayer.KART_ATTR)
	local view = attr(who, MatchLayer.VIEW_ATTR)
	return string.format("FOLLOWING %s  ·  zone %s  ·  %s%s%s%s", who.DisplayName,
		if zone ~= "" then zone else "?",
		state,
		if beat ~= "" then "  ·  beat " .. beat else "",
		if match ~= "" then "  ·  match " .. match else "",
		if view ~= "" and view ~= match then "  ·  watching " .. view else "")
end

local function setReadout(text: string?)
	if readout then
		readout.Text = text or ""
		readout.Visible = text ~= nil
	end
end

function LobbyFollowController.Stop()
	if not target then
		return
	end
	target = nil
	if conn then
		conn:Disconnect()
		conn = nil
	end
	setReadout(nil)
	ContextActionService:UnbindAction(ACTION_LEAVE)
	Network:FireServer("Spectate", "stop")
	CameraKit.unclaim(CAM_OWNER)
	CameraKit.release()
	task.spawn(KartController.resumeOwn)
end

-- They started racing. Hand the camera to the spectate controller rather than dropping it: following
-- someone into their first race is the whole reason for watching them in the lobby.
local function handOver(who: Player, layer: string)
	LobbyFollowController.Stop()
	-- Lazy: MatchSpectateController has no need of this module, and requiring it at the top would make
	-- the pair a cycle for the sake of one call.
	Import("MatchSpectateController").WatchMatch(layer, who.UserId)
end

local function watch()
	local liveAcc, rosterAcc, pending = 0, ROSTER_INTERVAL, false
	conn = RunService.Heartbeat:Connect(function(dt)
		local who = target
		if not who then
			return
		end
		if who.Parent ~= Players then
			LobbyFollowController.Stop()
			return
		end
		-- Our own race wins over watching anyone: the kart camera is about to want the view back.
		if MatchLayer.isMatch(attr(player, MatchLayer.KART_ATTR)) then
			LobbyFollowController.Stop()
			return
		end
		local layer = attr(who, MatchLayer.KART_ATTR)
		if MatchLayer.isMatch(layer) then
			handOver(who, layer)
			return
		end

		rosterAcc += dt
		if rosterAcc >= ROSTER_INTERVAL and not pending then
			rosterAcc, pending = 0, true
			task.spawn(function()
				local ok, rows = Network.invoke(ROSTER_REMOTE)
				pending = false
				if ok and type(rows) == "table" then
					roster = rows
				end
			end)
		end

		liveAcc += dt
		if liveAcc < READ_INTERVAL then
			return
		end
		liveAcc = 0
		setReadout(describe(who))
		-- Re-taken every pass rather than once: a lobby respawn builds a new character, and the old
		-- subject leaves the camera pointing at a corpse that is about to be destroyed.
		local camera = workspace.CurrentCamera
		local subject = subjectOf(who)
		if camera and subject and camera.CameraSubject ~= subject then
			camera.CameraType = Enum.CameraType.Custom
			camera.CameraSubject = subject
		end
	end)
end

-- Follow `userId` around the lobby. Safe to call while already following someone else.
function LobbyFollowController.Follow(userId: number)
	local who = Players:GetPlayerByUserId(userId)
	if not who or who == player then
		return
	end
	if not target then
		CameraKit.claim(CAM_OWNER)
		KartController.suspendOwn()
		ContextActionService:BindAction(ACTION_LEAVE, function(_, state)
			if state == Enum.UserInputState.Begin then
				LobbyFollowController.Stop()
			end
			return Enum.ContextActionResult.Sink
		end, false, Enum.KeyCode.K)
		watch()
	end
	target = who
	setReadout(describe(who))
end

local function buildReadout()
	local screen = Instance.new("ScreenGui")
	screen.Name = "LobbyFollowReadout"
	screen.ResetOnSpawn = false
	screen.IgnoreGuiInset = true
	screen.DisplayOrder = 20
	screen.Parent = player:WaitForChild("PlayerGui")
	local label = Instance.new("TextLabel")
	label.Name = "Readout"
	label.BackgroundTransparency = 0.45
	label.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
	label.Size = UDim2.new(0, 620, 0, 26)
	label.Position = UDim2.new(0.5, -310, 0, 6)
	label.Font = Enum.Font.GothamBold
	label.TextSize = 15
	label.TextColor3 = Color3.fromRGB(255, 255, 255)
	label.Text = ""
	label.Visible = false
	label.Parent = screen
	readout = label
end

function LobbyFollowController:Init() end

function LobbyFollowController:Start()
	buildReadout()
	-- Its own listener on the shared remote rather than a branch inside MatchSpectateController: that
	-- one ignores every reason it does not know, and this way the two never require each other.
	Network.onClient("Spectate", function(reason, userId)
		if reason ~= "follow" or typeof(userId) ~= "number" then
			return
		end
		task.spawn(LobbyFollowController.Follow, userId)
	end)
end

return LobbyFollowController
