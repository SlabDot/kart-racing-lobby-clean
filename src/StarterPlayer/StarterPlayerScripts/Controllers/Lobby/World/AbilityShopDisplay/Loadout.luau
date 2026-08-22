--!strict
--@title: AbilityShopDisplay.Loadout
--[[@description:
	The ThreeAbillitiesDisplay counter: the LOCAL player's last RACED loadout, on parts carrying a
	LoadoutSlot attribute. Client-side because it is per-player -- every client repaints the same world
	gui and sees only its own answer.

	Shows LastMatchAbilities, not what is equipped now: the stand is a record of the last round.
	AbilityService writes it at GO and nothing in training calls it, so this is races only. A profile
	that has never raced carries the starter three, which is what a new player sees -- no special case.

	Two authored layouts are supported: the three-card AbilityBar, and the older one-part-per-slot
	Holder. Parts are found by the LoadoutSlot ATTRIBUTE, so moving or renaming one cannot unbind it.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Controllers = script:FindFirstAncestor("Controllers")
local Shared = Controllers:WaitForChild("Shared")
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local AbilityShopConfig = require(ReplicatedStorage.Config.AbilityShopConfig)
local KeybindConfig = require(ReplicatedStorage.Config.KeybindConfig)
local DataController = require(Controllers:WaitForChild("DataController"))
local Keybinds = require(Shared:WaitForChild("Keybinds"))
local PadHint = require(Shared:WaitForChild("PadHint"))
local AbilityIcon = require(Shared:WaitForChild("AbilityIcon"))
local AbilityCard = require(Shared:WaitForChild("AbilityCard"))
local Panels = require(script.Parent:WaitForChild("Panels"))

local Loadout = {}

-- Weak-keyed for the same reason Panels' caches are: the stand streams out and back all session.
local live: { [BasePart]: number } = setmetatable({}, { __mode = "k" }) :: any
-- The shine tweens hold their gradients alive, so a repaint has to stop the previous dressing first --
-- and so does a part streaming out, or a lap of the lobby leaves a looping tween per cycle.
local barShines: { [GuiObject]: () -> () } = setmetatable({}, { __mode = "k" }) :: any

local function lastRaced(): { any }
	local loadout = DataController:Get("LastMatchAbilities")
	return if type(loadout) == "table" then loadout else {}
end

function Loadout.releaseShines(root: Instance)
	for card, stop in barShines do
		if card == root or card:IsDescendantOf(root) then
			stop()
			barShines[card] = nil
		end
	end
end

-- The slot's key badge, in whatever the player can actually press. On a pad that is the engine's own
-- button artwork, not a letter: Keybinds.slotLabel answers for the KEYBOARD, and its gamepad names are
-- Xbox-lettered anyway, so "X" on a DualSense would name Cross while the bind is actually Square.
-- `chip` is what the glyph draws into, `label` the text it replaces; on the older layout they are the
-- same node, which is fine -- the glyph centres on the label it blanked.
local function setSlotKey(chip: GuiObject, label: TextLabel, slot: number)
	local pad = Keybinds.get(KeybindConfig.abilityAction(slot), "gamepad")[1]
	local showing = PadHint.setKeyGlyph(chip, pad :: any)
	label.Text = if showing then "" else Keybinds.slotLabel(slot)
end

local function paintBar(bar: GuiObject)
	local loadout = lastRaced()
	-- All three cards share the name "Ability", so slot order is the UIListLayout's, not GetChildren's:
	-- the leftmost card has to be the one the leftmost key fires.
	local cards: { GuiObject } = {}
	for _, card in bar:GetChildren() do
		if card:IsA("GuiObject") and card.Name == "Ability" then
			table.insert(cards, card)
		end
	end
	table.sort(cards, function(a, b)
		return a.LayoutOrder < b.LayoutOrder
	end)

	for index, card in cards do
		local abilityId = loadout[index]
		if type(abilityId) ~= "string" then
			abilityId = nil
		end
		-- The in-race card ships a cooldown sheet, Visible in the design so it can be authored. Nothing
		-- here counts down, so a copy of that art would sit on the wall reading "30s" forever.
		local cooldown = card:FindFirstChild("Cooldown")
		if cooldown and cooldown:IsA("GuiObject") then
			cooldown.Visible = false
		end
		local label = card:FindFirstChild("Ability") :: TextLabel?
		if label then
			label.Text = AbilityIcon.name(abilityId) or "—"
		end
		local icon = card:FindFirstChild("AbilityIcon", true) :: ImageLabel?
		if icon then
			local image = if abilityId then AbilityIcon.image(abilityId) else nil
			icon.Image = if type(image) == "string" then image else ""
			icon.ImageTransparency = if icon.Image == "" then 1 else 0 -- emoji-only abilities have no art
		end
		-- The live binding, not the authored glyph: slot keys are Q/E/R by default and a player can
		-- rebind them, so the authored "SHIFT" would start wrong and drift further.
		local keybind = card:FindFirstChild("Keybind")
		local keyLabel = keybind and keybind:FindFirstChildWhichIsA("TextLabel", true)
		if keyLabel then
			setSlotKey(keybind :: GuiObject, keyLabel, index)
		end
		local stop = barShines[card :: GuiObject]
		if stop then
			stop()
		end
		barShines[card :: GuiObject] = AbilityCard.dress(card :: GuiObject, AbilityIcon.rarity(abilityId))
	end
end

local function paintSlot(part: BasePart, slot: number)
	local gui = part:FindFirstChild("LoadoutDisplay")
	if not gui then
		return
	end
	local bar = gui:FindFirstChild("AbilityBar")
	if bar and bar:IsA("GuiObject") then
		return paintBar(bar)
	end
	local holder = gui:FindFirstChild("Holder") -- the older one-part-per-slot layout
	if not holder then
		return
	end
	local key = holder:FindFirstChild("Key") :: TextLabel?
	local icon = holder:FindFirstChild("Icon") :: ImageLabel?
	local name = holder:FindFirstChild("AbilityName") :: TextLabel?
	local shine = holder:FindFirstChild("Shine") :: ImageLabel?

	local abilityId = lastRaced()[slot]
	local ability = if type(abilityId) == "string" then AbilityConfigs.get(abilityId) else nil
	if key then
		setSlotKey(key, key, slot)
	end
	if icon then
		icon.Image = (ability and (ability :: any).Image) or ""
	end
	if name then
		name.Text = if ability then string.upper(ability.Name) else "-"
	end
	Panels.tintShine(shine, if ability then AbilityShopConfig.rarityOf(abilityId :: string) else nil)
end

function Loadout.isBound(part: Instance): boolean
	return live[part :: BasePart] ~= nil
end

function Loadout.forget(part: Instance)
	if live[part :: BasePart] then
		live[part :: BasePart] = nil
		Loadout.releaseShines(part)
	end
end

function Loadout.bind(part: BasePart, slot: number)
	local gui = part:FindFirstChild("LoadoutDisplay")
	if not (gui and (gui:FindFirstChild("AbilityBar") or gui:FindFirstChild("Holder"))) then
		warn(string.format("[AbilityShopDisplay] %s has no LoadoutDisplay gui", part:GetFullName()))
		return
	end
	live[part] = slot
	paintSlot(part, slot)
end

function Loadout.repaintAll()
	for part, slot in live do
		paintSlot(part, slot)
	end
end

return Loadout
