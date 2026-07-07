--!strict
--@title: Abilities.BalloonBoost
local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))
local BalloonRig = require(script.Parent.Util:WaitForChild("BalloonRig"))

return Runtime.compile({
	Id = "BalloonBoost",
	Name = "Balloon Boost",
	Icon = "🎈",
	Image = "rbxassetid://93172920526541",
	Description = "Lifts the kart high for a short float.",
	Cooldown = 11.0,

	Preview = function(kart, kit, ctx)
		-- Mirrors BalloonRig.onActivated: rise up, then each balloon pops AT ITS HEAD (burst + smoke +
		-- Pop, and the balloon vanishes) one at a time, THEN the kart drops, THEN the finale full-pop.
		local RISE, HOLD, DROP, PEAK = 0.4, 1.8, 0.5, 8
		local total = RISE + HOLD + DROP

		-- LAUNCH: lean back, liftoff whoosh, speed-lines + wind, balloons onto the tail.
		kit.lean(4, 0, 0.16, 0)
		kit.sound("Liftoff", 0.7)
		kit.vfx("Air Up Effect", "above")
		local bunch = kit.mountModel("Models/Balloon", "BackMount", total + 0.5)

		-- WIND: streaks sustained through the whole float — Wind Effects fires as one-shot bursts, so
		-- re-emit it until every balloon has popped (RISE + HOLD), then let it stop.
		task.spawn(function()
			local el = 0
			while el <= RISE + HOLD do
				kit.vfx("Wind Effects", "center")
				task.wait(0.3)
				el += 0.3
			end
		end)

		-- Collect the individual balloon sub-models (each a Model with a Head); drop the outline.
		local balloons: { Model } = {}
		if bunch then
			for _, c in bunch:GetDescendants() do
				if c:IsA("Highlight") then
					c:Destroy()
				end
			end
			for _, c in bunch:GetChildren() do
				if c:IsA("Model") and c:FindFirstChild("Head") then
					table.insert(balloons, c)
				end
			end
		end

		-- FLOAT: rise, hold up while the balloons pop, then drop back down — one curve.
		kit.anim(total, function(_, el)
			local y
			if el < RISE then
				y = PEAK * (el / RISE)
			elseif el < RISE + HOLD then
				y = PEAK
			else
				y = PEAK * (1 - (el - RISE - HOLD) / DROP)
			end
			return CFrame.new(0, y, 0) * CFrame.Angles(0, 0, math.sin(el * 4) * math.rad(5))
		end)

		-- POPS: each balloon bursts AT its head then vanishes — staggered across the hold (mirrors popUnit).
		local n = #balloons
		for i, b in balloons do
			task.delay(RISE + HOLD * ((i - 0.5) / math.max(n, 1)), function()
				local head = b:FindFirstChild("Head")
				local at = if head and head:IsA("BasePart") then head.CFrame else b:GetPivot()
				kit.vfxAt("Pop Effect", at)
				kit.vfxAt("Pop Smoke", at)
				kit.sound("Pop", 0.6)
				b:Destroy()
			end)
		end

		-- LANDING: after the drop, the finale full-pop AT THE KART (in-game body.CFrame) + settle.
		task.delay(total, function()
			kit.vfx("FullPopEffect", "center")
			kit.sound("Pop", 0.9)
			kit.lean(-4, 0, 0.12, 0.06)
		end)
	end,

	Apply = BalloonRig.apply,
	OnActivated = BalloonRig.onActivated,
})
