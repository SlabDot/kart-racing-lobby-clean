--@title: EventBadgeController
--[[@description: The corner badge for a running event: the thing's own icon, the shop's own restock
	clock counting the event down, and the Chances card art as a hover panel saying what it does.

	TWO events reach it. The Disco Party, and an admin FORCE event -- "everyone drives Skate for 10
	minutes" -- which is what most of them are. ONE badge is enough because the disco IS a force event
	underneath (AdminForceLoadout with `quiet`), so only one of the two can ever be running: the quiet
	flag is how the force half stands down and lets the disco describe itself in its own words.

	Read off Workspace attributes both services already write -- no remote, no join handshake, and the
	badge cannot disagree with the disco ball hanging over the lobby or with the kart under the player.

	It lives in the SHARED container, not the lobby's: a forced kart is something you are sitting on for
	the whole race, so the one place the countdown must not vanish is the race. ]]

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
local CatalogKinds = require(ReplicatedStorage.Config.CatalogKinds)
local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)
local Config = require(ReplicatedStorage.Config.DiscoPartyConfig)
local DiscoFever = require(ReplicatedStorage.Scripts.Abilities.DiscoFever)
local AbilityIcon = Import("AbilityIcon")

-- Written by AdminForceLoadout onto Workspace. Spelled out here the way AdminPageForce spells them:
-- the module is server-side, so there is nothing for a client to require.
local FORCE_ENDS_ATTR = "ForceLoadoutEnds"
local FORCE_KART_ATTR = "ForceLoadoutKart"
local FORCE_ABILITY_ATTR = "ForceLoadoutAbility"
local FORCE_QUIET_ATTR = "ForceLoadoutQuiet"

local EventBadgeController = {}

type Live = {
	key: string, -- what the badge is showing; its words are rewritten only when this changes
	icon: string?,
	tile: string, -- the word on the badge itself
	title: string,
	blurb: string,
	endsAt: number,
}

local badge: GuiObject? = nil
local info: GuiObject? = nil
local countdown: TextLabel? = nil
local tileTitle: Instance? = nil -- the ShadowText PAIR's frame; set writes both halves
local tileIcon: ImageLabel? = nil
local infoIcon: ImageLabel? = nil
local infoTitle: TextLabel? = nil
local infoBlurb: TextLabel? = nil
local painted: string? = nil

local function attrString(name: string): string?
	local value = Workspace:GetAttribute(name)
	return if typeof(value) == "string" and #value > 0 then value else nil
end

local function endsFrom(name: string): number?
	local ends = Workspace:GetAttribute(name)
	return if typeof(ends) == "number" and os.time() < ends then ends else nil
end

local function discoLive(): Live?
	local ends = endsFrom(Config.EndsAttr)
	if not (ends and Workspace:GetAttribute(Config.Attr) ~= nil) then
		return nil
	end
	return {
		key = `disco:{ends}`,
		icon = DiscoFever.Image,
		tile = "Disco!",
		title = Config.Title,
		blurb = Config.Blurb,
		endsAt = ends,
	}
end

local function nameOf(kind: string, id: string): string
	return CatalogKinds.look({ kind = kind, id = id }).name
end

local function kartImage(kartId: string): string?
	local desc = KartConfigs.descriptorOf(kartId)
	return if desc then desc.Image else nil
end

-- The wording is built from the event rather than configured, for the same reason the toast composer's
-- is: a second copy of "everyone gets X" drifts from what the event actually does the first time one of
-- them is edited. The KART leads when there are two halves; it is the one the player is sitting on.
local function forceLive(): Live?
	local ends = endsFrom(FORCE_ENDS_ATTR)
	if not ends or Workspace:GetAttribute(FORCE_QUIET_ATTR) == true then
		return nil
	end
	local kartId, abilityId = attrString(FORCE_KART_ATTR), attrString(FORCE_ABILITY_ATTR)
	local kart = if kartId then nameOf("Karts", kartId) else nil
	local ability = if abilityId then nameOf("Abilities", abilityId) else nil
	local lead = kart or ability
	if not lead then
		return nil
	end

	local both = if kart and ability then `{kart} + {ability}` else lead
	local blurb: string
	if kart and ability then
		blurb = `Everyone drives the {kart} with {ability} while it runs. Your own loadout comes back when it ends.`
	elseif kart then
		blurb = `Everyone drives the {kart} while it runs. Your own kart comes back when it ends.`
	else
		blurb = `Everyone gets {ability} in their last ability slot while it runs.`
	end
	return {
		key = `force:{kartId or ""}:{abilityId or ""}:{ends}`,
		icon = if kartId then kartImage(kartId) else AbilityIcon.image(abilityId),
		tile = lead,
		title = string.upper(`Everyone gets {both}`),
		blurb = blurb,
		endsAt = ends,
	}
end

-- Disco first: it is the richer event (a ball, music, a pinned shelf) and the only one with wording of
-- its own. A force event reaches the badge only when it is not the disco's own.
local function liveEvent(): Live?
	return discoLive() or forceLive()
end

local function setInfo(on: boolean)
	if info then
		info.Visible = on
	end
end

local function describe(live: Live)
	if live.key == painted then
		return
	end
	painted = live.key
	if tileIcon and live.icon then
		tileIcon.Image = live.icon
	end
	if infoIcon and live.icon then
		infoIcon.Image = live.icon
	end
	ShadowText.set(tileTitle, live.tile)
	ShadowText.set(infoTitle, live.title)
	ShadowText.set(infoBlurb, live.blurb)
end

local function paint()
	local root = badge
	if not root then
		return
	end
	local live = liveEvent()
	if (live ~= nil) ~= root.Visible then
		root.Visible = live ~= nil
		if not live then
			setInfo(false)
			painted = nil -- the next event rewrites the words even if it ends on the same second
		end
	end
	if not live then
		return
	end
	describe(live)
	-- The shop's own clock format, so the event's countdown and the restock countdown read as the same
	-- widget rather than two dialects of the same minute.
	ShadowText.set(countdown, Format.clock(math.max(0, live.endsAt - os.time())))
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
	tileIcon = if icon and icon:IsA("ImageLabel") then icon else nil
	-- The FRAME, not the lit label inside it: ShadowText.set writes every text descendant, which is how
	-- the word and its shadow twin stay the same string.
	tileTitle = tile and tile:FindFirstChild("Title")

	if info then
		local title = info:FindFirstChild("Title")
		infoTitle = if title and title:IsA("TextLabel") then title else nil
		local blurb = info:FindFirstChild("Description")
		infoBlurb = if blurb and blurb:IsA("TextLabel") then blurb else nil
		local art = info:FindFirstChild("Icon")
		infoIcon = if art and art:IsA("ImageLabel") then art else nil
		-- Authored "99%" from the Chances slot this panel was cloned out of. An event has no odds.
		local chance = info:FindFirstChild("Chance")
		if chance and chance:IsA("TextLabel") then
			chance.Visible = false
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

	painted = nil
	paint()
end

function EventBadgeController:Start()
	-- NO UI.Huds policy: a policy DRIVES Visible, and this controller already does. Two owners on one
	-- Visible is what showed the badge reading 00:00 in an eventless lobby on every context flip.
	--
	-- `UI.own` is the other half, and it is required now the badge sits in SharedUI rather than under
	-- LobbyHUD. It is a top-level frame in a container, so the exclusive pass treats it as a unit and
	-- blanks it for the garage/shop/profile -- then hands it back when the context clears. The claim is
	-- what it asks at restore time, so an event that ended while the shop was open stays down.
	UI.observe("EventBadge", function(root)
		if root:IsA("GuiObject") then
			bind(root)
			UI.own(root, function()
				return liveEvent() ~= nil
			end)
		end
	end)

	-- Parked between events, which for almost every session is the whole session. The attribute wakes
	-- it so the badge lands with the announcement rather than up to a second after it.
	Loop.every(1, paint, { active = function()
		return badge ~= nil and (badge.Visible or liveEvent() ~= nil)
	end, idle = 2 })
	-- Both arming attributes, so the badge lands with the announcement rather than up to a second after
	-- it. Each service writes its ENDS in the same breath, and a stop clears them together.
	Workspace:GetAttributeChangedSignal(Config.Attr):Connect(paint)
	Workspace:GetAttributeChangedSignal(FORCE_ENDS_ATTR):Connect(paint)
end

return EventBadgeController
