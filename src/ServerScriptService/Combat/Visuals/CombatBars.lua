--[[
	CombatBars — refs to + updates of the HP / mana bar inside each unit's
	UnitOverhead billboard.

	Attach(model, side) — locate the existing HP + mana fills in the
	    persistent UnitOverhead (the overhead is NOT recreated; CombatSim
	    just grabs refs). Tints HP green for player, red for enemy, resets
	    both fills to full / empty respectively. Returns (hpFill, manaFill,
	    hpGhost).
	UpdateHp(c)         — write c.hp/c.maxHp into c.healthFill, then tween
	                      the white "ghost" slice down to the new value so
	                      the chunk lost flashes white for ~0.45s before
	                      it settles (TFT-style).
	UpdateMana(c)       — write c.mana/c.maxMana into c.manaFill.

	Extracted from CombatSim. No state of its own.
--]]

local TweenService = game:GetService("TweenService")

local CombatBars = {}

-- How long the white "lost-HP" slice lingers before catching up to the
-- live fill. Slightly slower for big hits so the chunk is readable.
local GHOST_DELAY = 0.18
local GHOST_TWEEN = TweenInfo.new(0.32, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
-- Mana fill tween: short enough that bars feel responsive but smooth
-- enough that the player can see mana building toward a cast instead of
-- popping in chunks. Cancelled on each new update so rapid mana gains
-- don't queue stale tweens.
local MANA_TWEEN  = TweenInfo.new(0.14, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)

function CombatBars.Attach(model, side)
	local body = model.PrimaryPart
	if not body then return nil, nil, nil end
	local overhead = body:FindFirstChild("UnitOverhead")
	local container = overhead and overhead:FindFirstChild("Container")
	if not container then return nil, nil, nil end

	local hpBg = container:FindFirstChild("HpBg")
	local hpFill = hpBg and hpBg:FindFirstChild("HpFill")
	local hpGhost = hpBg and hpBg:FindFirstChild("HpGhost")
	local manaBg = container:FindFirstChild("ManaBg")
	local manaFill = manaBg and manaBg:FindFirstChild("ManaFill")

	if hpFill then
		hpFill.BackgroundColor3 = side == "player"
			and Color3.fromRGB(90, 220, 110)
			or Color3.fromRGB(220, 80, 80)
		hpFill.Size = UDim2.fromScale(1, 1)   -- reset to full at combat start
	end
	if hpGhost then
		hpGhost.Size = UDim2.fromScale(1, 1)
	end
	if manaFill then
		manaFill.Size = UDim2.fromScale(0, 1) -- reset mana to empty
	end
	return hpFill, manaFill, hpGhost
end

function CombatBars.UpdateHp(c)
	if not c.healthFill then return end
	local frac = math.clamp(c.hp / c.maxHp, 0, 1)
	c.healthFill.Size = UDim2.fromScale(frac, 1)

	-- Ghost trails behind on damage, snaps forward on heal. Cancel any
	-- in-flight tween so a fresh hit always starts from where the ghost
	-- visually is — never from a stale target value.
	local ghost = c.healthGhost
	if not ghost then return end
	if c._ghostTween then c._ghostTween:Cancel() end

	local current = ghost.Size.X.Scale
	if frac >= current then
		-- Heal (or no-op): snap the ghost to the new value so it never
		-- lags ABOVE the live bar — that would look like phantom HP.
		ghost.Size = UDim2.fromScale(frac, 1)
		c._ghostTween = nil
		return
	end

	-- Damage: hold for a beat, then tween down to the live fill so the
	-- lost chunk reads as a white slice for ~0.5s.
	c._ghostTween = TweenService:Create(ghost, GHOST_TWEEN, {
		Size = UDim2.fromScale(frac, 1),
	})
	local tw = c._ghostTween
	task.delay(GHOST_DELAY, function()
		if c._ghostTween == tw and ghost.Parent then
			tw:Play()
		end
	end)
end

function CombatBars.UpdateMana(c)
	if not (c.manaFill and c.maxMana and c.maxMana > 0) then return end
	local frac = math.clamp(c.mana / c.maxMana, 0, 1)
	-- Cancel any in-flight tween so a fresh mana gain doesn't fight
	-- a stale animation toward an older value.
	if c._manaTween then c._manaTween:Cancel() end
	-- Snap downward (cast just consumed mana → don't visually animate
	-- "drain" since the cast effects already communicate that). Tween
	-- upward so the player sees the bar building.
	local current = c.manaFill.Size.X.Scale
	if frac < current then
		c.manaFill.Size = UDim2.fromScale(frac, 1)
		c._manaTween = nil
		return
	end
	c._manaTween = TweenService:Create(c.manaFill, MANA_TWEEN, {
		Size = UDim2.fromScale(frac, 1),
	})
	c._manaTween:Play()
end

return CombatBars
