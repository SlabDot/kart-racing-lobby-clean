--!strict
--@title: StateArt
--[[@description:
	The one switch for two-state authored art. Interactive widgets across this game ship BOTH looks as
	same-shaped UIGradients named for the state they belong to -- InStock/OutStock, InStock/NoStock,
	Customize/Back, Equip/Equipped, ON/OFF -- so changing state is enabling one and disabling the
	other. Nothing here writes a colour: every look stays in the design, where an artist can retint it
	without touching code.

	This lived as three byte-identical local copies (garage panel, stock shop, lobby pedestals), which
	is how the same state ends up looking different in two places.

	  StateArt.toggle(root, on, "InStock", "OutStock")   -- the usual form
	  StateArt.set(root, wanted, other)                  -- when the pair isn't a boolean

	Pair names are per surface because the art names them, not us. STOCK below is the shared one: it
	is the same red in the garage readout, on the shop badge and on the pedestal signs.
]]

local StateArt = {}

-- The stock pair, by the names the art uses. NEGATIVE differs by widget: a readout says OutStock, a
-- buy button says NoStock -- same state, two authored spellings, so the caller picks.
StateArt.IN_STOCK = "InStock"
StateArt.OUT_STOCK = "OutStock"
StateArt.NO_STOCK = "NoStock"

-- Walks descendants, not just children: a widget's two looks are usually spread over its fill, its
-- rim UIStroke and its label, and all of them flip together.
function StateArt.set(root: Instance?, wanted: string, other: string)
	if not root then
		return
	end
	for _, d in root:GetDescendants() do
		if d:IsA("UIGradient") then
			if d.Name == wanted then
				d.Enabled = true
			elseif d.Name == other then
				d.Enabled = false
			end
		end
	end
end

-- `on` picks which half of the pair is live. Exists because every call site was spelling the same
-- ternary twice, mirrored -- which is a typo waiting to enable both halves at once.
function StateArt.toggle(root: Instance?, on: boolean, onName: string, offName: string)
	StateArt.set(root, if on then onName else offName, if on then offName else onName)
end

return StateArt
