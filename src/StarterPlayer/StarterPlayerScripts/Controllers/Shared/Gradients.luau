--!strict
--@title: Gradients
--[[@description:
	The Studio TAG contract for scrolling gradients: put "SecretGradient" (or Common/Rare/Epic/
	Legendary/Admin/Exclusive/Rainbow + "Gradient") on a UIGradient in Studio and it wears that palette
	and scrolls, with no code at the call site. That contract was `Workspace.Gradients` — eight
	ModuleScripts, each with its own RenderStepped loop and its own copy of a palette.

	All eight were duplicates. The palettes were `RarityConfig.TierRamp` bit for bit (SecretGradient is
	Mythic, AdminGradient is Admin) — the same authored sheet this file's ramps were transcribed from —
	and the scroll was `UIAnim.cycle`, which already runs ONE shared loop and one clock for every
	scrolling gradient in the game, builds one ColorSequence per palette rather than per gradient, drops
	destroyed gradients by itself, and honours Reduced Motion (the rails did none of that). So this is
	the whole of what was left once the duplication went: tag -> ramp, ramp -> the shared rail.

	Only for gradients tagged in STUDIO. A label naming a tier goes through RarityText, and a label that
	changes palette at runtime should too — this is the bridge for authored art, not a second API.
]]

local CollectionService = game:GetService("CollectionService")

local Import = require(script.Parent.Import)
local RarityConfig = Import("Config/RarityConfig")
local RarityPaint = Import("RarityPaint")

local Gradients = {}

-- The tag each palette answers to. These names are the contract with Studio and are deliberately NOT
-- the tier names: art was already tagged with them before the rails were retired.
local RAILS: { [string]: string } = {
	CommonGradient = "Common",
	RareGradient = "Rare",
	EpicGradient = "Epic",
	LegendaryGradient = "Legendary",
	SecretGradient = "Mythic",
	AdminGradient = "Admin",
}
local TIERLESS: { [string]: any } = {
	RainbowGradient = RarityConfig.RAINBOW_RAMP,
	ExclusiveGradient = RarityConfig.EXCLUSIVE_RAMP,
}

local function rampFor(tag: string): any
	local tier = RAILS[tag]
	return if tier then RarityConfig.tierRamp(tier) else TIERLESS[tag]
end

local release = RarityPaint.release

-- The rail is a TAG on someone else's art, so nothing here whitens the host the way a card or a label
-- would: what the gradient sits on belongs to whoever tagged it.
local function ride(inst: Instance, tag: string)
	if not inst:IsA("UIGradient") then
		return
	end
	local ramp = rampFor(tag)
	if ramp then
		RarityPaint.ramp(inst, nil, { ramp = ramp })
	end
end

function Gradients:Init()
	for tag in RAILS do
		self:bind(tag)
	end
	for tag in TIERLESS do
		self:bind(tag)
	end
end

-- Split out so a tag can be bound before Init in a test; not part of the public surface.
function Gradients:bind(tag: string)
	for _, inst in CollectionService:GetTagged(tag) do
		ride(inst, tag)
	end
	-- The authored copy lands in PlayerGui well after boot (StarterGui is copied with the character),
	-- and it carries the tag with it — so the added signal, not a one-shot scan, is what actually
	-- catches the instance the player is looking at.
	CollectionService:GetInstanceAddedSignal(tag):Connect(function(inst)
		ride(inst, tag)
	end)
	CollectionService:GetInstanceRemovedSignal(tag):Connect(function(inst)
		if inst:IsA("UIGradient") then
			release(inst :: UIGradient)
		end
	end)
end

return Gradients
