--@title: EventBadgeController
--[[@description: The corner badge for a running event. One badge, one event today (Disco Party): the
	ability's own icon, the shop's own restock clock counting the event down, and the Chances card art
	as a hover panel saying what the event does.

	Read off the same Workspace attributes the ball is (DiscoPartyService writes them) -- no remote, no
	join handshake, and the badge cannot disagree with the disco ball hanging over the lobby. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Controllers = script:FindFirstAncestor("Controllers")
local Import = require(Controllers:WaitForChild("Shared"):WaitForChild("Import"))
local UI = Import("UI")
local UIAnim = Import("UIAnim")
local Loop = Import("Loop")
local ShadowText = Import("ShadowText")
local InputMode = Import("InputMode")

local Format = require(ReplicatedStorage.Scripts.Format)
local Config = require(ReplicatedStorage.Config.DiscoPartyConfig)
local DiscoFever = require(ReplicatedStorage.Scripts.Abilities.DiscoFever)

local EventBadgeController = {}

local badge: GuiObject? = nil
local info: GuiObject? = nil
local countdown: TextLabel? = nil
local shown = false

local function endsAt(): number?
	local ends = Workspace:GetAttribute(Config.EndsAttr)
	return if typeof(ends) == "number" then ends else nil
end

local function partyIsOn(): boolean
	local ends = endsAt()
	return Workspace:GetAttribute(Config.Attr) ~= nil and ends ~= nil and os.time() < ends
end

local function setInfo(on: boolean)
	if info then
		info.Visible = on
	end
end

local function paint()
	local root = badge
	if not root then
		return
	end
	local live = partyIsOn()
	if live ~= shown then
		shown = live
		root.Visible = live
		if not live then
			setInfo(false)
		end
	end
	if not (live and countdown) then
		return
	end
	-- The shop's own clock format, so the event's countdown and the restock countdown read as the same
	-- widget rather than two dialects of the same minute.
	ShadowText.set(countdown :: TextLabel, Format.clock(math.max(0, (endsAt() or 0) - os.time())))
end

local function bind(root: GuiObject)
	badge = root
	info = root:FindFirstChild("Info") :: GuiObject?
	local timer = root:FindFirstChild("Timer")
	local digits = timer and timer:FindFirstChild("Countdown")
	countdown = if digits and digits:IsA("TextLabel") then digits else nil
	if not countdown then
		warn("[EventBadge] Timer has no Countdown label; the event clock is off")
	end

	local tile = root:FindFirstChild("Tile")
	local icon = tile and tile:FindFirstChild("Icon", true)
	if icon and icon:IsA("ImageLabel") then
		icon.Image = DiscoFever.Image
	end

	if info then
		local title = info:FindFirstChild("Title")
		if title and title:IsA("TextLabel") then
			ShadowText.set(title, Config.Title)
		end
		local blurb = info:FindFirstChild("Description")
		if blurb and blurb:IsA("TextLabel") then
			ShadowText.set(blurb, Config.Blurb)
		end
		setInfo(false)
	end

	local hit = tile and tile:FindFirstChild("Button")
	if hit and hit:IsA("GuiButton") then
		UIAnim.bindButton(hit, { target = tile :: GuiObject })
		-- GuiState is the engine's own hit test: MouseEnter/Leave miss the edges of a moving button,
		-- and this one grows under the cursor the moment it is hovered.
		hit:GetPropertyChangedSignal("GuiState"):Connect(function()
			local state = hit.GuiState
			if state == Enum.GuiState.Idle or state == Enum.GuiState.NonInteractable then
				setInfo(false)
			elseif state == Enum.GuiState.Hover then
				setInfo(true)
			end
		end)
		-- A phone has no hover, so there the tap is what opens it -- and closes it again.
		hit.Activated:Connect(function()
			if InputMode.isTouch() then
				setInfo(not (info ~= nil and info.Visible))
			end
		end)
	end

	shown = not partyIsOn() -- force the first paint to write Visible either way
	paint()
end

function EventBadgeController:Start()
	-- NO UI.Huds policy. The badge is a child of LobbyHUD, so the zone answer (down in a match, in the
	-- garage, behind a panel) already reaches it through its parent -- and a policy would also DRIVE its
	-- Visible, which is this controller's: two owners on one Visible showed the badge reading 00:00 in a
	-- lobby with no event running, every time a context flip re-ran the policy pass.
	UI.observe("EventBadge", function(root)
		if root:IsA("GuiObject") then
			bind(root)
		end
	end)

	-- Parked between events, which for almost every session is the whole session. The attribute wakes
	-- it so the badge lands with the announcement rather than up to a second after it.
	Loop.every(1, paint, { active = function()
		return badge ~= nil and (shown or partyIsOn())
	end, idle = 2 })
	Workspace:GetAttributeChangedSignal(Config.Attr):Connect(paint)
end

return EventBadgeController
