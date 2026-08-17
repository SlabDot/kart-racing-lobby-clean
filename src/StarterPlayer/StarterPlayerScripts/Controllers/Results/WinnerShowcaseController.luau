--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: WinnerShowcaseController
--[[@description:
	Victory cinematic at the start of PostRace, before the scoreboard card. Driven by the server's
	WinnerShowcase remote (payload: hero-line anchor CFrame, winner rows, team info). On the event:
	freezes local kart views (KartController.freezeAll) so the server's anchored poses show; takes the
	camera Scriptable and HOLDS it on the map's fixed Camera marker; reveals the AUTHORED banner at
	StarterGui.WinPanel.Banner — Title / Subtitle holders, each a Title + Shadow label pair.

	What the banner LOOKS like is Studio's: font, size, stroke, gradient, placement. Wording and the
	per-team colour are attributes on the Banner frame, so they are editable there too:
	  YourTeamTitle "YOUR TEAM WINS" (blue, YourTeamColor) · EnemyTeamTitle "ENEMY TEAM WINS"
	  (red, EnemyTeamColor) — the
	  TeamTitleFormat "{TEAM} TEAM WINS" naming is only for a viewer who was in no team (a spectator)
	  SoloTitleFormat "{NAME} WINS" · SoloSubtitle · NameSeparator
	  Team1..4Name / Team1..4Color · SoloColor · RiseOffset
	Delete a colour attribute and the authored colour stands. A missing banner only disables the
	banner — the camera move and the kart freeze still run.

	Audio is this section's: a finish sting on every showcase, plus a fanfare layered on it when the
	local player is among the winners. `payload.uiOnly` (the /testwin dev command) draws the banner
	only — no camera claim, no kart freeze, no ability sweep.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Network = require(Shared:WaitForChild("Network"))
local Enums = require(Shared:WaitForChild("Enums"))
local MatchLayer = require(Shared:WaitForChild("MatchLayer"))
local AbilitySweep = require(Shared:WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("AbilitySweep"))
local KartController = require(script.Parent.Parent:WaitForChild("KartController"))
local SharedControllers = script.Parent.Parent:WaitForChild("Shared")
local CameraKit = require(SharedControllers:WaitForChild("CameraKit"))
local ScreenFade = require(SharedControllers:WaitForChild("ScreenFade"))
local Transitions = require(SharedControllers:WaitForChild("Transitions"))
local UI = require(SharedControllers:WaitForChild("UI"))
local UIAnim = require(SharedControllers:WaitForChild("UIAnim"))
local UiSound = require(SharedControllers:WaitForChild("UiSound"))

local CAMERA_BIND = "WinnerShowcaseCam"
local CAM_OWNER = "WinnerShowcase"
local FOV = 50 -- default lens when the Camera marker carries no FOV attribute
local LOOK_HEIGHT = 4.5 -- fallback aim height above the ground (driver/kart height)
local FALLBACK_DIST = 28 -- fallback shot: studs in front of the anchor when there's no Camera marker
local FALLBACK_HEIGHT = 12 -- fallback shot: camera height above the anchor

local LATE_SWEEP = 0.5 -- second ability sweep, for an effect broadcast on the last racing frame

local RISE_DEFAULT = 46
local SUB_DELAY = 0.12
local FADE_OUT = 0.45

-- The sting lands with the title on every showcase; the fanfare is layered on top only when the
-- local player is one of the winners, so watching someone else win doesn't sound like your own.
-- It is delayed a frame rather than fired alongside: UiSound throttles same-instant cues.
local STING, STING_VOL = "Finish", 0.55
local FANFARE, FANFARE_VOL, FANFARE_DELAY = "Summon Rarity 4", 0.5, 0.06
local TITLE_TILT = 2.5 -- degrees the title comes in off-square
-- The result, not the side: blue you won, red you lost, whichever team you were put on.
local YOUR_TEAM_COLOR = Color3.fromRGB(64, 156, 255)
local ENEMY_TEAM_COLOR = Color3.fromRGB(255, 62, 62)

local WinnerShowcaseController = {}

local player = Players.LocalPlayer

-- One cinematic at a time; a new event supersedes the old.
local generation = 0
local cameraBound = false
local showing = false
local heldScene = false -- true once we own the camera + frozen karts; a UI-only payload never does

local banner: Frame? = nil
local titleHolder: Frame? = nil
local subHolder: Frame? = nil

local function attrString(name: string, default: string): string
	local v = if banner then banner:GetAttribute(name) else nil
	return if type(v) == "string" and v ~= "" then v else default
end

local function attrColor(name: string): Color3?
	local v = if banner then banner:GetAttribute(name) else nil
	return if typeof(v) == "Color3" then v else nil
end

-- Authored widgets ship their text as a Title + Shadow pair; both carry the same string.
local function setPair(holder: Frame?, text: string)
	if not holder then
		return
	end
	for _, name in { "Title", "Shadow" } do
		local label = holder:FindFirstChild(name)
		if label and label:IsA("TextLabel") then
			label.Text = text
		end
	end
end

-- Tint only the front label; the Shadow keeps whatever it was authored as.
local function paint(holder: Frame?, color: Color3?)
	if not (holder and color) then
		return
	end
	local label = (holder :: Frame):FindFirstChild("Title")
	if label and label:IsA("TextLabel") then
		label.TextColor3 = color
	end
end

-- Static shot: sit the camera on the authored Camera marker (payload.cameraCFrame) and HOLD it there
-- every frame so nothing steals it. No orbit, no drift — one fixed angle the map author framed. If a
-- map has no Camera marker, fall back to a fixed shot derived from the anchor.
local function startShot(payload: any)
	local cam = workspace.CurrentCamera
	if not cam then
		return
	end
	CameraKit.claim(CAM_OWNER, CameraKit.Scope.Match)
	cam.CameraType = Enum.CameraType.Scriptable
	cam.FieldOfView = if type(payload.cameraFOV) == "number" then payload.cameraFOV else FOV

	local focus = if typeof(payload.focusPosition) == "Vector3" then payload.focusPosition else nil
	local shot: CFrame
	if typeof(payload.cameraCFrame) == "CFrame" then
		-- Sit AT the marker's position and LOOK AT the karts (focus centroid) — matches the Studio
		-- preview plugin. The marker's rotation is irrelevant, so the shot always frames the karts and
		-- stays upright. Falls back to the marker's own facing if there's no focus.
		local c: CFrame = payload.cameraCFrame
		shot = if focus then CFrame.lookAt(c.Position, focus) else CFrame.lookAt(c.Position, c.Position + c.LookVector)
	else
		local anchor: CFrame = payload.anchorCFrame
		local aim = focus or anchor.Position
		local camPos = anchor.Position + anchor.LookVector * FALLBACK_DIST + Vector3.new(0, FALLBACK_HEIGHT, 0)
		shot = CFrame.lookAt(camPos, aim + Vector3.new(0, LOOK_HEIGHT, 0))
	end

	cameraBound = true
	RunService:BindToRenderStep(CAMERA_BIND, Enum.RenderPriority.Camera.Value + 1, function()
		-- Park if our claim was retired out from under us (the return to the lobby can land before this
		-- sequence's own teardown timer), or we'd fight the default camera until teardown.
		if not CameraKit.isTop(CAM_OWNER) then
			return
		end
		local cam2 = workspace.CurrentCamera
		if cam2 then
			cam2.CFrame = shot
		end
	end)
end

local function stopOrbit()
	if cameraBound then
		cameraBound = false
		pcall(function()
			RunService:UnbindFromRenderStep(CAMERA_BIND)
		end)
	end
	local cam = workspace.CurrentCamera
	if cam then
		cam.FieldOfView = 70
	end
	CameraKit.unclaim(CAM_OWNER)
	-- Hand the camera back to OUR character explicitly. Without this it stays on whatever subject the
	-- race left (the kart Body), which despawns on match-end -> camera stranded off the player.
	if not CameraKit.isOwned() then
		CameraKit.release()
	end
end

-- The scene we're viewing (own match / spectated / lobby) is the one whose ability leftovers we own.
local function sweepLocal()
	local view = player and player:GetAttribute("ViewMatchId")
	AbilitySweep.purge(if typeof(view) == "string" then view else nil)
end

local function teamName(teamId: any): string
	local n = tonumber(teamId)
	local authored = if n then attrString(`Team{n}Name`, "") else ""
	return if authored ~= "" then authored else `TEAM {tostring(teamId or "?")}`
end

local function localWon(payload: any): boolean
	for _, w in payload.winners or {} do
		if tonumber(w.userId) == player.UserId then
			return true
		end
	end
	return false
end

-- A team result is read from where the viewer sat, not by its colour: "YOUR TEAM" / "ENEMY TEAM" is
-- the only phrasing that means anything to the player who just raced. `payload.teams` is the whole
-- roster (the showcase is ONE broadcast, so the side has to be worked out per client). nil = we
-- weren't in it -- a spectator has no team, and the authored TEAM name is the honest answer there.
local function teamStance(payload: any): string?
	if localWon(payload) then
		return "yours"
	end
	local roster = payload.teams
	local mine = if type(roster) == "table" then roster[tostring(player.UserId)] else nil
	if mine == nil then
		return nil
	end
	return if tostring(mine) == tostring(payload.teamId) then "yours" else "enemy"
end

-- Title / subtitle / tint from the payload, spelled with the authored formats.
local function bannerText(payload: any): (string, string, Color3?)
	local winners = payload.winners or {}
	local names = {}
	for _, w in winners do
		table.insert(names, tostring(w.name))
	end
	if payload.isTeam then
		local n = tonumber(payload.teamId)
		local color = (if n then attrColor(`Team{n}Color`) else nil) or attrColor("SoloColor")
		local stance = teamStance(payload)
		local title
		if stance == "yours" then
			title = attrString("YourTeamTitle", "YOUR TEAM WINS")
			color = attrColor("YourTeamColor") or YOUR_TEAM_COLOR
		elseif stance == "enemy" then
			title = attrString("EnemyTeamTitle", "ENEMY TEAM WINS")
			color = attrColor("EnemyTeamColor") or ENEMY_TEAM_COLOR
		else
			local team = teamName(payload.teamId)
			title = (attrString("TeamTitleFormat", "{TEAM} TEAM WINS"):gsub("{TEAM}", function()
				return team
			end))
		end
		return title, table.concat(names, attrString("NameSeparator", "   ·   ")), color
	end
	local who = names[1] or "WINNER"
	local title = attrString("SoloTitleFormat", "{NAME} WINS"):gsub("{NAME}", function()
		return who
	end)
	return title, attrString("SoloSubtitle", "VICTORY"), attrColor("SoloColor")
end

local function hideBanner()
	local b = banner
	if not b then
		return
	end
	UIAnim.fadeTree(b, 1, FADE_OUT, function()
		if not showing then
			b.Visible = false
		end
	end)
end

-- Slide the title up into its authored home, subtitle a beat behind it.
local function showBanner(payload: any)
	local b = banner
	if not b then
		return
	end
	local title, sub, color = bannerText(payload)
	setPair(titleHolder, title)
	setPair(subHolder, sub)
	paint(titleHolder, color)

	local rise = b:GetAttribute("RiseOffset")
	local offset = Vector2.new(0, if type(rise) == "number" then rise else RISE_DEFAULT)
	b.Visible = true
	UIAnim.fadeTree(b, 0, 0)
	-- The title swings square as it lands. Rotation, not scale: the labels are TextScaled under an
	-- authored UITextSizeConstraint, and a UIScale above them resizes the TEXT.
	if titleHolder then
		UIAnim.slideIn(titleHolder, offset, { rotate = TITLE_TILT })
	end
	if subHolder then
		UIAnim.slideIn(subHolder, offset, { delay = SUB_DELAY })
	end

	UiSound.play(STING, STING_VOL)
	if localWon(payload) then
		task.delay(FANFARE_DELAY, function()
			UiSound.play(FANFARE, FANFARE_VOL)
		end)
	end
end

local function awayFromMatch(): boolean
	for _, attr in { MatchLayer.KART_ATTR, MatchLayer.VIEW_ATTR } do
		local v = player:GetAttribute(attr)
		if typeof(v) == "string" and v ~= "" then
			return false
		end
	end
	return true
end

-- Handing the camera back and being pivoted home are two events on two machines, and the gap between
-- them is the arena seen from the driver's seat — the thing the end screen just spent ten seconds
-- moving on from. So black out FIRST, release under the cover, and only reveal once the layer attrs
-- say we are actually out of the match (HOME_TIMEOUT so a server that never clears them can't leave
-- the player staring at black).
local HOME_TIMEOUT = 1.2
local HOME_SETTLE = 0.12

local function releaseScene(cover: boolean)
	if not heldScene then
		return
	end
	heldScene = false
	if not cover then
		stopOrbit()
		KartController.unfreeze()
		return
	end
	task.spawn(function()
		local tk = ScreenFade.fadeOut()
		stopOrbit()
		KartController.unfreeze()
		local deadline = os.clock() + HOME_TIMEOUT
		while os.clock() < deadline and not awayFromMatch() do
			task.wait(0.05)
		end
		task.wait(HOME_SETTLE)
		ScreenFade.fadeIn(nil, tk)
	end)
end

-- `cover` is false only when a NEW showcase is superseding this one: it claims the camera on the next
-- line, so there is no gap to hide.
local function teardown(cover: boolean?)
	showing = false
	releaseScene(cover == true)
	hideBanner()
end

local function onWinnerShowcase(payload: any)
	if type(payload) ~= "table" or typeof(payload.anchorCFrame) ~= "CFrame" then
		return
	end
	-- Supersede any cinematic still running.
	generation += 1
	local myGen = generation
	teardown()

	showing = true
	-- `uiOnly` is the dev test payload (/testwin): draw the screen over wherever the player is standing
	-- without claiming the camera or freezing kart views, so it can be run in the lobby.
	local uiOnly = payload.uiOnly == true
	heldScene = not uiOnly
	if heldScene then
		KartController.freezeAll()
	end

	-- Kill every ability effect the race left running on this client: in-flight Scopes first, then the
	-- viewer scene's VFX/props and every tagged rig / hand prop / sound riding a kart or character.
	-- Celebration bursts (VictoryVfx) are spawned after this and aren't ability-tagged, so they survive.
	if heldScene then
		sweepLocal()
		-- An effect broadcast on the last racing frame can land after the sweep, so sweep once more a beat
		-- later — by then no further AbilityActivated can be in flight.
		task.delay(LATE_SWEEP, function()
			if myGen == generation and showing then
				sweepLocal()
			end
		end)
	end

	local duration = if type(payload.duration) == "number" then payload.duration else 6

	if heldScene then
		startShot(payload)
	end
	showBanner(payload)

	-- The banner leaves before the shot does, so the podium reads clean for the last beat.
	task.delay(math.max(0, duration - FADE_OUT), function()
		if myGen == generation and showing then
			hideBanner()
		end
	end)

	-- `duration` times the BANNER only; the shot itself is held until the match actually ends (the
	-- RoundPhase handler below, Rematch/Leave, or the zone exit). Releasing it on this timer instead
	-- dropped the camera back onto the player's own kart for the rest of PostRace — ten seconds of
	-- sitting in the arena behind the stat cards before the pivot to the lobby.
end

-- Same contract as WinStatsController.dismiss: RematchBarController closes the end screen off the
-- Rematch / Leave click, which beats the phase packet. Fades the banner and hands the camera back.
function WinnerShowcaseController.dismiss()
	if showing then
		teardown(true)
	end
end

function WinnerShowcaseController:Init()
	local root = UI.wait("WinPanel", 10)
	local found = if root then root:FindFirstChild("Banner") else nil
	if found and found:IsA("Frame") then
		local frame = found :: Frame
		banner = frame
		frame.Visible = false -- layering is the section's ZIndex inside WinPanel, not a DisplayOrder
		-- A WinPanel section is a unit an exclusive context blanks and hands back; claimed so the restore
		-- can't put a finished cinematic's banner back on screen (see UI.own).
		UI.own(frame, function()
			return showing
		end)
		titleHolder = frame:FindFirstChild("Title") :: Frame?
		subHolder = frame:FindFirstChild("Subtitle") :: Frame?
	else
		warn("[WinnerShowcase] WinPanel.Banner missing; victory banner disabled")
	end
end

function WinnerShowcaseController:Start()
	Network.OnClientEvent("WinnerShowcase"):Connect(onWinnerShowcase)
	-- Release on the actual match-end, not just our own `duration` timer: once the match leaves PostRace
	-- (-> Intermission/lobby) the camera bind + freeze must drop or the view stays stranded on the podium.
	Network.OnClientEvent("RoundPhase"):Connect(function(payload)
		if type(payload) == "table" and payload.phase ~= Enums.Phase.PostRace then
			teardown(true)
		end
	end)

	-- Backstop for the two remotes above: if the phase packet never lands, the render-step bind and
	-- frozen kart views would outlive the match -- MatchCameraScope only retires the camera claim.
	Transitions.register("WinnerShowcase", {
		zones = { Transitions.Zone.Match, Transitions.Zone.Spectate },
		exit = function()
			if showing then
				teardown(true)
			end
		end,
		audit = function()
			if showing or cameraBound then
				return "victory cinematic still running (camera bind / frozen karts / banner)"
			end
			return nil
		end,
	})
end

return WinnerShowcaseController
