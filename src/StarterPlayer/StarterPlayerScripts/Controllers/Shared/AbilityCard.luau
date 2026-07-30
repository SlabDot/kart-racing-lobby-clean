--@title: AbilityCard
--[[@description: The one painter for the shared ability card art. The in-race bar, the Selection/training
	picker and the player profile all ship the SAME authored card — Main fill, its rim UIStroke, and the
	Glow halo, at the "NEW ABILITY COLORS" sheet's own rotations — so they tint and shine through here
	instead of each walking the tree itself.

	Rarity is passed IN, never resolved here: your own cards read it skin-aware (AbilityIcon.rarity),
	while another player's profile can only know the ability's base tier. ]]

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local RarityConfig = Import("Config/RarityConfig")
local UIAnim = Import("UIAnim")

local AbilityCard = {}

-- Spread the shimmer by the golden ratio: consecutive cards land far apart in the cycle, so light
-- crosses a grid instead of every card breathing together.
function AbilityCard.phaseFor(index: number): number
	return (index * 0.618) % 1
end

-- Colour + rotation only. Transparency belongs to the cooldown veil and the deal-in stagger, and
-- Visible to the selected/active halo; writing either here would fight them.
function AbilityCard.paint(root: GuiObject, rarity: string?): { UIGradient }
	local art = RarityConfig.cardArt(rarity)
	local painted: { UIGradient } = {}

	local function repaint(node: Instance?, seq: ColorSequence, rotation: number)
		local gradient = node and node:FindFirstChildOfClass("UIGradient")
		if gradient then
			gradient.Color = seq
			gradient.Rotation = rotation
			table.insert(painted, gradient)
		end
	end

	local body = root:FindFirstChild("Main", true)
	repaint(body, art.body, art.bodyRotation)
	repaint(body and body:FindFirstChildOfClass("UIStroke"), art.rim, art.rimRotation)
	repaint(root:FindFirstChild("Glow", true), art.rim, art.rimRotation) -- sheet gives rim + halo one ramp
	return painted
end

-- Paint AND animate. Returns stop(): call it before the card is destroyed or repainted — a playing
-- tween holds its instance alive, and the shine slides along each gradient's angle, which a new tier
-- rotates.
function AbilityCard.dress(root: GuiObject, rarity: string?, phase: number?): () -> ()
	return UIAnim.shine(AbilityCard.paint(root, rarity), { phase = phase })
end

return AbilityCard
