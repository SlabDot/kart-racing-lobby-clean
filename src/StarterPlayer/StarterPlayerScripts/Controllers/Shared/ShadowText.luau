--!strict
--@title: ShadowText
--[[@description:
	The one writer for the authored shadow twin. This design draws every string TWICE -- a
	"Foo[Shadow]" label with a "Foo[Text]" copy nested inside it -- and both halves have to carry the
	same characters or the shadow shows through as whatever sample text the designer left behind.

	It lived as four byte-identical local `setText` copies (stock shop, gift picker, item detail, vs
	hud) plus half a dozen that write one half and trust the caller for the other, which is how a
	label ends up updating in one place and not in the one behind it.

	  ShadowText.set(node, "1200")   -- node is the OUTER label, or a holder/button wrapping it

	Pass the node whose WHOLE subtree is that one string: this writes every text-bearing descendant,
	so handing it a row that holds a name AND a value stamps the value over both.
]]

local ShadowText = {}

-- Same string, different LOOK. The two halves only render alike while they occupy the same box: both
-- are TextScaled, so a shadow a couple of percent shorter than its text resolves a different font
-- size, and one wrap decision later the shadow reads on one line and the text on two. It is never
-- intentional -- the drop-shadow offset lives in Position, which doesn't touch TextScaled -- so the
-- inner is pinned to fill its parent exactly. Auto-sized halves are left alone: there the parent
-- hugs its own text and the scale means something.
--
-- Call once per cloned card, not per repaint; the geometry doesn't move after that.
local FILL = UDim2.fromScale(1, 1)

local function pinPair(shadow: Instance)
	if not shadow:IsA("TextLabel") then
		return
	end
	local base = string.match(shadow.Name, "^(.+)%[Shadow%]$")
	if not base then
		return
	end
	local inner = shadow:FindFirstChild(base .. "[Text]")
	if inner and inner:IsA("TextLabel") and inner.AutomaticSize == Enum.AutomaticSize.None and inner.Size ~= FILL then
		inner.Size = FILL
	end
end

-- The ROOT counts, not just its descendants: the usual call hands over the "Foo[Shadow]" label itself,
-- and a descendants-only walk quietly pinned nothing at all for exactly the callers that needed it.
function ShadowText.pin(root: Instance?)
	if not root then
		return
	end
	pinPair(root)
	for _, d in root:GetDescendants() do
		pinPair(d)
	end
end

function ShadowText.set(node: Instance?, value: string)
	if not node then
		return
	end
	-- Pinned on the way in rather than left to the caller: forgetting it costs a wrong-looking shadow on
	-- SOME strings only (whichever ones land near a TextScaled step), which is the kind of bug that gets
	-- reported months later and can't be reproduced on the string anyone tries first.
	ShadowText.pin(node)
	if node:IsA("TextLabel") or node:IsA("TextButton") then
		(node :: any).Text = value
	end
	for _, child in node:GetDescendants() do
		if child:IsA("TextLabel") or child:IsA("TextButton") then
			(child :: any).Text = value
		end
	end
end

return ShadowText
