--@title: AbilityCard
--[[@description: The one painter for the shared ability card art. The in-race bar, the Selection/training
	picker and the player profile all ship the SAME authored card — Main fill, its rim UIStroke, and the
	Glow halo, at the "NEW ABILITY COLORS" sheet's own rotations — so they tint and shine through here
	instead of each walking the tree itself.

	Rarity is passed IN, never resolved here: your own cards read it skin-aware (AbilityIcon.rarity),
	while another player's profile can only know the ability's base tier. ]]

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local RarityConfig = Import("Config/RarityConfig")
local RarityPaint = Import("RarityPaint")
local UIAnim = Import("UIAnim")

local AbilityCard = {}

-- Spread the shimmer by the golden ratio: consecutive cards land far apart in the cycle, so light
-- crosses a grid instead of every card breathing together.
function AbilityCard.phaseFor(index: number): number
	return (index * 0.618) % 1
end

-- Colour + rotation only. Transparency belongs to the cooldown veil and the deal-in stagger, and
-- Visible to the selected/active halo; writing either here would fight them.
--
-- The card's rake is WRITTEN rather than left to the art: this card is cloned into rails that a
-- re-import can leave at any angle, and one number is what keeps its three layers agreeing.
function AbilityCard.paint(root: GuiObject, rarity: string?): { UIGradient }
	-- Pinned, not name-resolved: this card is cloned into rails whose OTHER parts are also called Main
	-- (a buy button, a holder), and the ability card has always meant this one.
	local body = root:FindFirstChild("Main", true)
	return RarityPaint.card(root, rarity or "Common", {
		body = body or {},
		-- The rim IS the body's own stroke here; this card has no separate outline node.
		rim = (body and body:FindFirstChildOfClass("UIStroke")) or {},
		glow = root:FindFirstChild("Glow", true) or {},
		rotation = RarityConfig.CARD_ROTATION,
	})
end

-- Paint AND animate. The card carries a TIER, so its light is the rarity scroll (UIAnim.scroll) rather
-- than the offset slide every other card in the game wears -- and that rail has one clock, so there is
-- no phase to stagger: two Epic cards side by side must read as one tier.
-- Returns stop(): call it before the card is repainted, or the new tier's ramp is captured as the
-- resting colour of the old one.
function AbilityCard.dress(root: GuiObject, rarity: string?): () -> ()
	return UIAnim.scroll(AbilityCard.paint(root, rarity))
end

return AbilityCard
