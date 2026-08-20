--!strict
--@title: NameTagController
--[[@description:
	The overhead plate every lobby player wears. The art is AUTHORED — a clone of
	Assets.Templates.PlayerNameplate — and this only fills its slots: Main.DisplayName, Username,
	Rank (staff), one of Main.Streak / Main.Level, Main.Platform (device icon) and Main.Plus
	(Premium). Nothing here sets a position or a size; move the pieces in Studio.

	Every value replicates as a player attribute, so there are no remotes: `Role` (RoleService),
	`DeviceType` (DeviceService), `Level` + `WinStreak` (DataService PUBLIC_ATTRS). Hidden the moment a player
	is karting — a driver already wears the kart nameplate, and two plates on one head is a mess.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local DisplayName = Import("Scripts/DisplayName")
local IconConfig = Import("Config/IconConfig")
local RoleConfig = Import("Config/RoleConfig")
local SafeWait = Import("SafeWait")
local UIAnim = Import("UIAnim")
local PlayerCard = Import("Scripts/PlayerCard")
local Zones = Import("Scripts/Zones")
local MatchLayer = Import("Scripts/MatchLayer")

local NameTagController = {}

-- The plate rides exactly where the template was authored — Denis composed it against the head with
-- no offset, so adding one only pushed it off. Tune the height on
-- Assets.Templates.PlayerNameplate's StudsOffsetWorldSpace in Studio, not here.
local FOLDER_NAME = "RoleNameTags"
-- MatchLaunch's reserved-server handoff: the body is hidden for the whole round trip, so no plate.
local TELEPORT_ATTR = "TeleportPending"
local TEMPLATE_PATH = { "Assets", "Templates", "PlayerNameplate" }

-- TextScaled is hard-capped at 100px by the engine, so once the plate is drawn taller than ~125px the
-- name stops growing while every badge around it (all pure scale) keeps going: the star/flame, Plus and
-- platform glyphs visibly slide away from the name as a phone pinch-zooms in, and snap back on zoom out.
-- Past that size the plate is frozen in pixels instead, which keeps the row's proportions fixed.
local MAX_PLATE_PX = 120

type Entry = {
	gui: BillboardGui,
	name: TextLabel,
	user: TextLabel,
	rank: TextLabel,
	level: TextLabel?,
	levelBadge: GuiObject?,
	streak: TextLabel?,
	streakBadge: GuiObject?,
	platform: ImageLabel?,
	plus: ImageLabel?,
	rankShine: (() -> ())?,
	pinned: boolean?,
}

local entries: { [Player]: Entry } = {}
local conns: { [Player]: { RBXScriptConnection } } = {}
local pending: { [Player]: Model } = {}
local hushed: { [Model]: true } = (setmetatable({}, { __mode = "k" }) :: any)
local folder: Folder? = nil
local template: BillboardGui? = nil

local function tagFolder(): Instance?
	if folder and folder.Parent then return folder end
	local pg = Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
	if not pg then return nil end
	local existing = pg:FindFirstChild(FOLDER_NAME)
	if existing then
		folder = existing :: Folder
	else
		local f = Instance.new("Folder")
		f.Name = FOLDER_NAME
		f.Parent = pg
		folder = f
	end
	return folder
end

local function build(player: Player, head: BasePart): Entry?
	local source = template
	if not source then return nil end
	local gui = source:Clone()
	gui.Name = "NameTag_" .. player.Name
	gui.Adornee = head
	-- Owned here, not left to the template: this plate is 10 studs wide and floats in front of the
	-- world leaderboard / ability stand, and a hit-testable billboard eats the press over its whole
	-- rectangle — that slice of the panel just goes dead. `Active = false` on the billboard is NOT
	-- enough: it only stops the ROOT taking input, and every label inside is still hit-tested on its
	-- own. Interactable is the switch that takes a subtree out of the test entirely.
	gui.Active = false
	for _, d in gui:GetDescendants() do
		if d:IsA("GuiObject") then
			d.Interactable = false
		end
	end
	-- Drawn over the world rather than occluded by it: in a crowded lobby the plate is how you find a
	-- player, and half a name behind a prop is worse than no name. Safe here in a way it is not on the
	-- kart plate (TeammateMarker keeps enemies occluded so a plate can't leak their position).
	gui.AlwaysOnTop = true
	-- No offset applied at all. The template's Size is SCALE-based (relative to the adornee), so the
	-- plate shrinks with distance on its own — which is what stops it climbing into the character
	-- when the camera pulls back.
	gui.Parent = tagFolder() or head

	local main = gui:FindFirstChild("Main")
	local levelBadge = main and main:FindFirstChild("Level")
	-- The streak badge's number label is authored as "Level" too — same plate art, flame Icon instead
	-- of the star.
	local streakBadge = main and main:FindFirstChild("Streak")
	DisplayName.fit(main and main:FindFirstChild("DisplayName"))
	DisplayName.fit(gui:FindFirstChild("Username"))
	return {
		gui = gui,
		name = main and main:FindFirstChild("DisplayName") :: TextLabel,
		user = gui:FindFirstChild("Username") :: TextLabel,
		rank = gui:FindFirstChild("Rank") :: TextLabel,
		levelBadge = levelBadge :: GuiObject?,
		level = levelBadge and levelBadge:FindFirstChild("Level") :: TextLabel?,
		streakBadge = streakBadge :: GuiObject?,
		streak = streakBadge and streakBadge:FindFirstChild("Level") :: TextLabel?,
		platform = main and main:FindFirstChild("Platform") :: ImageLabel?,
		plus = main and main:FindFirstChild("Plus") :: ImageLabel?,
		rankShine = nil,
		pinned = nil,
	}
end

local function pinnedSize(): UDim2
	local size = (template :: BillboardGui).Size
	local aspect = if size.Y.Scale > 0 then size.X.Scale / size.Y.Scale else 8
	return UDim2.fromOffset(MAX_PLATE_PX * aspect, MAX_PLATE_PX)
end

local function clampPlates()
	local camera = workspace.CurrentCamera
	local source = template
	if not (camera and source) then return end
	local studsToPixels = camera.ViewportSize.Y / (2 * math.tan(math.rad(camera.FieldOfView) * 0.5))
	local eye = camera.CFrame.Position
	for _, entry in entries do
		local adornee = entry.gui.Adornee
		if not (adornee and adornee:IsA("BasePart")) then continue end
		local distance = (adornee.Position - eye).Magnitude
		if distance <= 0 then continue end
		local pin = source.Size.Y.Scale * studsToPixels / distance > MAX_PLATE_PX
		if pin ~= entry.pinned then
			entry.pinned = pin
			entry.gui.Size = if pin then pinnedSize() else source.Size
		end
	end
end

local function paint(player: Player, entry: Entry)
	if entry.name then
		entry.name.Text = player.DisplayName
	end
	if entry.user then
		entry.user.Text = DisplayName.user(player.Name)
	end

	-- Staff rank: the authored label carries its own rainbow gradient, so only the TEXT is touched --
	-- the ramp is Denis's and is never recoloured per role.
	--
	-- It is lit the way the garage's rarity word is (UIAnim.shine): the colours travel through the ramp
	-- so OWNER reads as a live tag rather than a printed one. Started once per plate and left alone --
	-- every role shares the one ramp, so a rank change has nothing to restart.
	if entry.rank then
		local roleId = player:GetAttribute("Role")
		local role = RoleConfig.get(if type(roleId) == "string" then roleId else nil)
		entry.rank.Visible = role ~= nil
		if role then
			entry.rank.Text = string.upper(role.label or "")
			if not entry.rankShine then
				local gradient = entry.rank:FindFirstChildOfClass("UIGradient")
				entry.rankShine = if gradient then UIAnim.scroll({ gradient }) else nil
			end
		elseif entry.rankShine then
			entry.rankShine()
			entry.rankShine = nil
		end
	end

	-- The two badges share one slot in Main's list layout: a live win streak is the more interesting
	-- number, so it takes the row and the level steps aside until the streak breaks.
	local level = tonumber(player:GetAttribute("Level"))
	local streak = tonumber(player:GetAttribute("WinStreak")) or 0
	local onStreak = streak >= 1
	if entry.streak then
		entry.streak.Text = tostring(streak)
	end
	if entry.streakBadge then
		entry.streakBadge.Visible = onStreak
	end
	if entry.level then
		entry.level.Text = tostring(level or 1)
	end
	if entry.levelBadge then
		entry.levelBadge.Visible = level ~= nil and not onStreak
	end

	if entry.platform then
		local device = player:GetAttribute("DeviceType")
		local icon = if type(device) == "string" then PlayerCard.DEVICE_ICON[device] else nil
		-- The authored art is a placeholder platform glyph; swap in the one for the device they are
		-- actually on, and hide the slot until the client has reported it.
		entry.platform.Visible = icon ~= nil
		if icon then
			entry.platform.Image = icon
		end
	end

	if entry.plus then
		entry.plus.Image = IconConfig.PREMIUM
		entry.plus.Visible = player.MembershipType == Enum.MembershipType.Premium
	end
end

local function clear(player: Player)
	local entry = entries[player]
	if not entry then return end
	if entry.rankShine then
		entry.rankShine()
	end
	entry.gui:Destroy()
	entries[player] = nil
end

-- Karting players wear the kart nameplate instead; everyone else standing in the lobby world gets
-- this one. An unset Zone (a player mid-join) counts as lobby rather than as nothing.
-- Nothing overhead while WE are in a race or watching one: the plate is drawn AlwaysOnTop out of a
-- ScreenGui, so LayerVisibilityController hiding the body underneath leaves the name floating over
-- the track. Kart plates cover everyone we should see from there.
local function wantsPlate(player: Player): boolean
	local me = Players.LocalPlayer
	if MatchLayer.isMatch(MatchLayer.kartLayer(me)) or MatchLayer.isMatch(MatchLayer.viewLayer(me)) then
		return false
	end
	if player:GetAttribute(TELEPORT_ATTR) == true then
		return false
	end
	local zone = player:GetAttribute(Zones.ATTR)
	return type(zone) ~= "string" or Zones.isLobbySide(zone)
end

-- Streaming replicates a distant player's character model before (and sometimes long before) its
-- parts, so a fixed timeout here would permanently drop their plate. Waits out the character
-- instead: this ends when they respawn, leave, or stream in.
local function awaitHead(player: Player, character: Model): BasePart?
	while player.Character == character and character.Parent do
		local head = character:FindFirstChild("Head")
		if head and head:IsA("BasePart") then
			return head
		end
		task.wait(0.5)
	end
	return nil
end

local function silence(character: Model): boolean
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid then
		return false
	end
	humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
	return true
end

-- The DEFAULT name is drawn by the engine off the Humanoid, not off any instance, so it outlives both
-- the rules above and LayerVisibilityController dimming the body: a player claimed by a match stands
-- in the lobby through the whole vote, invisible, wearing their username. Nothing here wants it --
-- lobby bodies get the plate above, drivers get the kart's -- so it is silenced and never restored.
local function hushName(player: Player, character: Model)
	if silence(character) or hushed[character] then
		return
	end
	-- Streaming can replicate the model before its Humanoid -- waited out like awaitHead, once per
	-- character rather than once per refresh.
	hushed[character] = true
	task.spawn(function()
		while player.Character == character and character.Parent do
			task.wait(0.5)
			if silence(character) then return end
		end
	end)
end

local function refresh(player: Player)
	local wanted = wantsPlate(player)
	if not wanted then
		clear(player)
	end
	local character = player.Character
	if not character then return end
	hushName(player, character)
	if not wanted then return end

	local existing = entries[player]
	if existing and existing.gui.Adornee and (existing.gui.Adornee :: Instance).Parent == character then
		paint(player, existing)
		return
	end
	clear(player)

	-- The head can lag the CharacterAdded fire; off the caller's thread so nothing blocks on it.
	pending[player] = character
	task.spawn(function()
		local head = awaitHead(player, character)
		if not head or pending[player] ~= character or not wantsPlate(player) then return end
		pending[player] = nil
		local entry = build(player, head)
		if not entry then return end
		entries[player] = entry
		paint(player, entry)
	end)
end

local function repaint(player: Player)
	local entry = entries[player]
	if entry then
		paint(player, entry)
	end
end

local function track(player: Player)
	if conns[player] then return end
	-- Every value on the plate is a replicated attribute, so a change signal each is the whole
	-- update path — no polling, and the level lands whenever the profile finishes loading.
	conns[player] = {
		player:GetAttributeChangedSignal("Role"):Connect(function() repaint(player) end),
		player:GetAttributeChangedSignal("DeviceType"):Connect(function() repaint(player) end),
		player:GetAttributeChangedSignal("Level"):Connect(function() repaint(player) end),
		-- Premium can resolve a beat after the player joins; without this the badge would just never
		-- appear for them that session.
		player:GetPropertyChangedSignal("MembershipType"):Connect(function() repaint(player) end),
		player:GetAttributeChangedSignal(Zones.ATTR):Connect(function() refresh(player) end),
		player:GetAttributeChangedSignal(TELEPORT_ATTR):Connect(function() refresh(player) end),
		player.CharacterAdded:Connect(function() refresh(player) end),
	}
	refresh(player)
end

local function forget(player: Player)
	for _, c in conns[player] or {} do
		c:Disconnect()
	end
	conns[player] = nil
	pending[player] = nil
	clear(player)
end

function NameTagController:Init() end

function NameTagController:Start()
	task.spawn(function()
		local node: Instance? = ReplicatedStorage
		for _, name in TEMPLATE_PATH do
			node = SafeWait.child(node, name, 15)
			if not node then break end
		end
		if not (node and node:IsA("BillboardGui")) then
			warn("[NameTag] Assets.Templates.PlayerNameplate missing — overhead plates disabled")
			return
		end
		template = node :: BillboardGui

		RunService.RenderStepped:Connect(clampPlates)

		Players.PlayerAdded:Connect(track)
		Players.PlayerRemoving:Connect(forget)
		for _, p in Players:GetPlayers() do
			track(p)
		end

		-- Entering or leaving a race (or a spectate) flips the answer for every plate at once.
		for _, attr in { MatchLayer.VIEW_ATTR, MatchLayer.KART_ATTR } do
			Players.LocalPlayer:GetAttributeChangedSignal(attr):Connect(function()
				for _, p in Players:GetPlayers() do
					refresh(p)
				end
			end)
		end
	end)
end

return NameTagController
