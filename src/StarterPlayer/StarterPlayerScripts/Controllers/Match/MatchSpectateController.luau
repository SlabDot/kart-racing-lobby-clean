--!strict
--@title: MatchSpectateController
--[[@description:
	Lobby / multi-match spectator. With no kart of your own, press V to watch live matches; the
	camera follows a racer and ◀/▶ cycle through them. Each pick tells the server (Spectate remote)
	to set our ViewMatchId to that kart's match layer, so we see/hear ONLY that match — visibility +
	server-side VFX scoping follow. Drives the authored SpectateUI (StarterGui.Match.SpectateUI),
	registered {show=spectate} in the central UI, so the bar is present ONLY while actively
	spectating. Loads in the lobby (NOT MatchOnly, unlike the legacy in-race SpectateController).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ContextActionService = game:GetService("ContextActionService")
local RunService = game:GetService("RunService")

local Network = require(ReplicatedStorage.Scripts.Network)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local UI = require(script.Parent.Parent:WaitForChild("Scripts"):WaitForChild("UI"))
local KartController = require(script.Parent.Parent:WaitForChild("KartController"))
local LoadingScreen = require(script.Parent.Parent:WaitForChild("System"):WaitForChild("LoadingScreenController"))
local PlayMenu = require(script.Parent.Parent:WaitForChild("Lobby"):WaitForChild("PlayMenuController"))
local PlayerState = require(script.Parent.Parent:WaitForChild("Scripts"):WaitForChild("PlayerState"))
local LightingController = require(script.Parent.Parent:WaitForChild("System"):WaitForChild("LightingController"))

local MatchSpectateController = {}

local player = Players.LocalPlayer
local OWNER_ATTR = "OwnerUserId"

local spectating = false
local currentTargetId: number? = nil
local currentMatchId: string? = nil
local spectateGen = 0 -- bumped on each (re)entry so a stale "wait for karts" task can't hijack
local savedCamType: Enum.CameraType? = nil
local savedCamCFrame: CFrame? = nil

-- Authored SpectateUI label refs (bound once in Init). The display name is drawn twice — a Shadow
-- label behind the DisplayName label — so both must be set together or the shadow shows stale text.
local nameLabel: TextLabel? = nil
local nameShadow: TextLabel? = nil
local userLabel: TextLabel? = nil

local ACTION_PREV = "MatchSpectatePrev"
local ACTION_NEXT = "MatchSpectateNext"
local ACTION_LEAVE = "MatchSpectateLeave"

type Target = { userId: number, name: string, user: string? }

local function findKartByOwner(ownerId: number): Model?
	return MatchScene.findByOwner(ownerId)
end

-- In an actual match (vs free-roaming the lobby, where you still own a kart). Racers keep their
-- own view; lobby free-roamers may spectate.
local function inMatch(): boolean
	local mid = player:GetAttribute("MatchId")
	return typeof(mid) == "string" and mid ~= ""
end

-- A spectate Target from a kart (its owner's display + @username), or nil if it's ours / ownerless.
local function entryForKart(k: Instance): Target?
	local oid = k:GetAttribute(OWNER_ATTR)
	if typeof(oid) ~= "number" or oid == player.UserId then
		return nil
	end
	local p = Players:GetPlayerByUserId(oid :: number)
	local display = if p then p.DisplayName elseif k:GetAttribute("SimBot") then "Bot" else "Racer"
	return { userId = oid :: number, name = display, user = if p then p.Name else nil }
end

-- Spectatable racers in ONE match only — ◀/▶ and the target-gone fallback stay inside the match
-- we're watching (an empty result means the match is over → caller drops back to the lobby).
local function targetsInMatch(matchId: string): { Target }
	local list: { Target } = {}
	local kf = MatchScene.kartsFolder(matchId)
	if kf then
		for _, k in kf:GetChildren() do
			if k:IsA("Model") then
				local entry = entryForKart(k)
				if entry then
					table.insert(list, entry)
				end
			end
		end
	end
	table.sort(list, function(a, b)
		return a.userId < b.userId
	end)
	return list
end

local function setName(display: string, user: string?)
	if nameLabel then
		nameLabel.Text = display
	end
	if nameShadow then
		nameShadow.Text = display -- keep the drop-shadow in sync with the name
	end
	if userLabel then
		userLabel.Text = if user then "@" .. user else ""
	end
end

-- Bind the camera to one racer. The match is already pinned by beginSpectate, so this just tells the
-- server to refocus replication on this racer and waits for its Body to stream in. Assumes we're
-- already in the spectate state (set up by beginSpectate); called there and by cycle().
local function follow(entry: Target)
	local kart = findKartByOwner(entry.userId)
	if not kart then
		return
	end
	local layerAttr = kart:GetAttribute("MatchId")
	if typeof(layerAttr) == "string" then
		currentMatchId = layerAttr -- the match we're watching; ◀/▶ + fallback stay inside it
	end
	currentTargetId = entry.userId
	local gen = spectateGen -- so this task can't re-bind the camera after stop()/a re-entry bumps it
	print(`[Spectate] follow start user={entry.userId} gen={gen}`)
	setName(entry.name, entry.user)
	-- Refocus server replication on this racer (ViewMatchId + ReplicationFocus) so the area around them
	-- streams in. The whole match is already pinned, so this is just a focus move (no stream churn).
	Network:FireServer("Spectate", "watch", entry.userId)
	-- The Body may take a moment to stream in. Wait in a spawned task so follow() never yields its
	-- caller (Heartbeat / ContextAction); re-find the kart in case streaming swaps the Model, and bail
	-- if we cycled to another target meanwhile.
	task.spawn(function()
		local camera = workspace.CurrentCamera
		for _ = 1, 80 do
			if currentTargetId ~= entry.userId or not spectating or spectateGen ~= gen then
				print(`[Spectate] follow-loop bail user={entry.userId} gen={gen} spectating={spectating} curTarget={currentTargetId} curGen={spectateGen}`)
				return
			end
			local k = findKartByOwner(entry.userId)
			local b = k and k:FindFirstChild("Body")
			if b and b:IsA("BasePart") and camera then
				camera.CameraType = Enum.CameraType.Custom
				camera.CameraSubject = b
				print(`[Spectate] camera→Body user={entry.userId} gen={gen}`)
				LoadingScreen.hideSpectate() -- racer is on screen now; drop the handoff overlay
				return
			end
			task.wait(0.1)
		end
	end)
end

local function stop()
	if not spectating then
		return
	end
	spectating = false
	spectateGen += 1 -- invalidate any in-flight follow/beginSpectate task so it can't re-pin the camera
	print(`[Spectate] stop → gen now {spectateGen}`)
	currentTargetId = nil
	currentMatchId = nil
	LightingController.setSpectating(false) -- back to the lobby look
	LoadingScreen.hideSpectate() -- in case we bailed before a racer ever showed
	UI.setContext("spectate", false) -- bar hides, lobby chrome returns
	Network:FireServer("Spectate", "stop")
	ContextActionService:UnbindAction(ACTION_PREV)
	ContextActionService:UnbindAction(ACTION_NEXT)
	ContextActionService:UnbindAction(ACTION_LEAVE)

	local camera = workspace.CurrentCamera
	if camera then
		-- Put the camera back on our character directly (the reliable lobby state) rather than trusting a
		-- nil-subject Custom auto-pick; without this the view can stay welded to the racer's kart Body.
		local humanoid = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
		print(`[Spectate] stop camera restore humanoid={humanoid ~= nil} camPos={camera.CFrame.Position}`)
		if humanoid then
			camera.CameraType = Enum.CameraType.Custom
			camera.CameraSubject = humanoid
		else
			camera.CameraSubject = nil
			camera.CameraType = savedCamType or Enum.CameraType.Scriptable
			if camera.CameraType == Enum.CameraType.Scriptable and savedCamCFrame then
				camera.CFrame = savedCamCFrame
			end
		end
	end
	KartController.resumeOwn() -- rebind our own kart; its KartCamera retakes the camera if we have one
end

local function cycle(delta: number)
	if not spectating or not currentMatchId then
		return
	end
	-- Stay within the watched match; if no one's left in it (match ended / everyone left), the
	-- spectator drops back to the lobby.
	local list = targetsInMatch(currentMatchId)
	if #list == 0 then
		stop()
		return
	end
	local idx = 1
	for i, e in list do
		if e.userId == currentTargetId then
			idx = i
			break
		end
	end
	idx = (idx - 1 + delta) % #list + 1
	follow(list[idx])
end

local function bindCycle()
	ContextActionService:BindAction(ACTION_PREV, function(_, state)
		if state == Enum.UserInputState.Begin then
			cycle(-1)
		end
		return Enum.ContextActionResult.Sink
	end, false, Enum.KeyCode.Left, Enum.KeyCode.ButtonL1)
	ContextActionService:BindAction(ACTION_NEXT, function(_, state)
		if state == Enum.UserInputState.Begin then
			cycle(1)
		end
		return Enum.ContextActionResult.Sink
	end, false, Enum.KeyCode.Right, Enum.KeyCode.ButtonR1)
	-- K leaves spectate back to the lobby (only bound while spectating, so it doesn't shadow K elsewhere).
	ContextActionService:BindAction(ACTION_LEAVE, function(_, state)
		if state == Enum.UserInputState.Begin then
			MatchSpectateController.Leave()
		end
		return Enum.ContextActionResult.Sink
	end, false, Enum.KeyCode.K)
end

-- Enter spectate for `matchId` (from the board) or any active match (nil, the V key). A lobby player
-- can't see an overlaid match's karts until the server pins them, so we ask the server to pin, then
-- wait for a racer to stream in and follow them — falling back to the lobby if nothing shows up.
local function beginSpectate(matchId: string?, action: string?)
	if inMatch() then
		return -- racing in our own match — keep our view
	end
	local prevMatchId = currentMatchId -- for "switch": wait until the server moves us off this one
	if not spectating then
		local camera = workspace.CurrentCamera
		if camera then
			savedCamType = camera.CameraType
			savedCamCFrame = camera.CFrame
		end
		KartController.suspendOwn() -- release our own kart's KartCamera so it doesn't fight the spectate cam
		bindCycle()
	end
	spectating = true
	currentMatchId = matchId
	LightingController.setSpectating(true) -- arena look while watching (we're in the lobby zone)
	UI.setContext("spectate", true) -- show the spectate bar, hide lobby chrome
	spectateGen += 1
	local gen = spectateGen
	print(`[Spectate] begin matchId={matchId} action={action} gen={gen}`)
	LoadingScreen.showSpectate() -- cover the stream-in until the camera lands on a racer
	-- Pin the match server-side (streams its karts in for us alone), then follow the first racer.
	local serverAction = action or (if matchId then "watchMatch" else "watchAny")
	Network:FireServer("Spectate", serverAction, matchId)
	task.spawn(function()
		for _ = 1, 80 do
			if not spectating or spectateGen ~= gen then
				return
			end
			-- For watchAny/watchNext we don't know the match up front — trust the ViewMatchId the server
			-- stamps. For a "switch", wait until it actually moves off the match we were just watching.
			local mid = matchId
			if not mid then
				local v = player:GetAttribute("ViewMatchId")
				v = if typeof(v) == "string" and v ~= "" then v else nil
				if action == "watchNext" and v == prevMatchId then
					v = nil
				end
				mid = v
			end
			if mid then
				currentMatchId = mid
				local list = targetsInMatch(mid)
				if #list > 0 then
					follow(list[1])
					return
				end
			end
			task.wait(0.1)
		end
		if spectateGen == gen then
			if action == "watchNext" and prevMatchId then
				-- No other live match to switch to — stay on the one we were watching.
				currentMatchId = prevMatchId
				local list = targetsInMatch(prevMatchId)
				if #list > 0 then
					follow(list[1])
				else
					stop()
				end
			else
				stop()
			end
		end
	end)
end

function MatchSpectateController.Toggle()
	if spectating then
		stop()
	else
		beginSpectate(nil)
	end
end

-- Spectate bar buttons (also K for Leave). Leave → lobby; Play → lobby + open matchmaking; Switch →
-- hop to another live match.
function MatchSpectateController.Leave()
	stop()
end

function MatchSpectateController.Play()
	stop()
	PlayMenu.Open()
end

function MatchSpectateController.SwitchMatch()
	if not spectating then
		return
	end
	beginSpectate(nil, "watchNext")
end

-- Spectate a SPECIFIC match — used by the world Matches board's per-row Spectate button.
function MatchSpectateController.WatchMatch(matchId: string)
	if typeof(matchId) ~= "string" or matchId == "" then
		return
	end
	beginSpectate(matchId)
end

-- The authored ◀/▶/exit controls are display Frames (Active=false), not GuiButtons, so we lay a
-- transparent TextButton over each to capture clicks without editing the authored layout.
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

local function bindGui()
	local screen = UI.wait("SpectateUI", 10)
	if not screen then
		warn("[MatchSpectateController] authored SpectateUI not found; spectate UI disabled")
		return
	end
	local nameTab = screen:FindFirstChild("NameTab", true)
	if nameTab then
		local dn = nameTab:FindFirstChild("DisplayName")
		nameLabel = (dn and dn:FindFirstChild("DisplayName")) :: TextLabel?
		nameShadow = (dn and dn:FindFirstChild("Shadow")) :: TextLabel?
		local main = nameTab:FindFirstChild("Main")
		if main then
			userLabel = main:FindFirstChild("Username") :: TextLabel?
			local prev = main:FindFirstChild("PreviousPlayer")
			local nxt = main:FindFirstChild("NextPlayer")
			if prev then
				overlayButton(prev, function()
					cycle(-1)
				end)
			end
			if nxt then
				overlayButton(nxt, function()
					cycle(1)
				end)
			end
		end
	end
	-- Bottom-bar buttons (visible only while spectating). Switch (authored as the "Spectate" frame) hops
	-- to another live match; Play returns to the lobby and opens matchmaking; Leave returns to the lobby.
	local switchFrame = screen:FindFirstChild("Switch", true) or screen:FindFirstChild("Spectate", true)
	if switchFrame then
		overlayButton(switchFrame, function()
			MatchSpectateController.SwitchMatch()
		end)
	end
	local playFrame = screen:FindFirstChild("Play", true)
	if playFrame then
		overlayButton(playFrame, function()
			MatchSpectateController.Play()
		end)
	end
	local leaveFrame = screen:FindFirstChild("Leave", true)
	if leaveFrame then
		overlayButton(leaveFrame, function()
			MatchSpectateController.Leave()
		end)
	end
end

function MatchSpectateController:Init()
	bindGui()
end

function MatchSpectateController:Start()
	ContextActionService:BindAction("MatchSpectateToggle", function(_, state)
		if state == Enum.UserInputState.Begin then
			MatchSpectateController.Toggle()
		end
		return Enum.ContextActionResult.Pass
	end, false, Enum.KeyCode.V)

	-- SAFETY NET: whenever we return to the LOBBY, guarantee the camera is back on our character and not
	-- left welded to a racer's kart Body. The in-race SpectateController restores the camera on a clean
	-- RoundPhase handoff, but it's MatchOnly (unloaded in the lobby) — if a match ends without that
	-- handoff (e.g. a debug/reserved-server return), the camera can stay stuck on the kart. This
	-- lobby-resident guard catches every zone → Lobby transition. (The garage keeps its own camera and
	-- never changes PlayerState, so this never fights it.) Retry briefly: the character may still be
	-- streaming/respawning at the transition instant.
	PlayerState.observe(function(zone)
		if zone ~= PlayerState.Zone.Lobby then
			return
		end
		if spectating then
			stop()
		end
		task.spawn(function()
			for _ = 1, 30 do
				local camera = workspace.CurrentCamera
				local char = player.Character
				local humanoid = char and char:FindFirstChildOfClass("Humanoid")
				if camera and humanoid then
					if camera.CameraSubject ~= humanoid then
						camera.CameraType = Enum.CameraType.Custom
						camera.CameraSubject = humanoid
					end
					return
				end
				task.wait(0.1)
			end
		end)
	end)

	-- Backstop (~3Hz): drop spectate if the watched kart vanishes (match ended) or we gain our own.
	local acc = 0
	RunService.Heartbeat:Connect(function(dt)
		if not spectating then
			return
		end
		acc += dt
		if acc < 0.3 then
			return
		end
		acc = 0
		if inMatch() then
			stop() -- we just entered a match of our own; hand the view back to our kart
			return
		end
		if currentTargetId and not findKartByOwner(currentTargetId) then
			cycle(1)
		end
	end)
end

return MatchSpectateController
