--[[
	CombatBars — refs to + updates of the HP / mana bar inside each unit's
	UnitOverhead billboard.

	Attach(model, side) — locate the existing HP + mana fills in the
	    persistent UnitOverhead (the overhead is NOT recreated; CombatSim
	    just grabs refs). Tints HP green for player, red for enemy, resets
	    both fills to full / empty respectively. Returns (hpFill, manaFill).
	UpdateHp(c)         — write c.hp/c.maxHp into c.healthFill.
	UpdateMana(c)       — write c.mana/c.maxMana into c.manaFill.

	Extracted from CombatSim. No state of its own.
--]]

local CombatBars = {}

function CombatBars.Attach(model, side)
	local body = model.PrimaryPart
	if not body then return nil, nil end
	local overhead = body:FindFirstChild("UnitOverhead")
	local container = overhead and overhead:FindFirstChild("Container")
	if not container then return nil, nil end

	local hpBg = container:FindFirstChild("HpBg")
	local hpFill = hpBg and hpBg:FindFirstChild("HpFill")
	local manaBg = container:FindFirstChild("ManaBg")
	local manaFill = manaBg and manaBg:FindFirstChild("ManaFill")

	if hpFill then
		hpFill.BackgroundColor3 = side == "player"
			and Color3.fromRGB(90, 220, 110)
			or Color3.fromRGB(220, 80, 80)
		hpFill.Size = UDim2.fromScale(1, 1)   -- reset to full at combat start
	end
	if manaFill then
		manaFill.Size = UDim2.fromScale(0, 1) -- reset mana to empty
	end
	return hpFill, manaFill
end

function CombatBars.UpdateHp(c)
	if c.healthFill then
		c.healthFill.Size = UDim2.fromScale(math.clamp(c.hp / c.maxHp, 0, 1), 1)
	end
end

function CombatBars.UpdateMana(c)
	if c.manaFill and c.maxMana and c.maxMana > 0 then
		c.manaFill.Size = UDim2.fromScale(math.clamp(c.mana / c.maxMana, 0, 1), 1)
	end
end

return CombatBars
