--!strict
--@title: Abilities.BalloonBoost
local TweenService = game:GetService("TweenService")

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))
local BalloonRig = require(script.Parent.Util:WaitForChild("BalloonRig"))

-- Garage placement for the balloon bunch / paraglider wing, as fractions of the kart's bounding box.
-- Shared with the preview clip so the prop doesn't jump between resting and played.
--
-- All zero: the bunch hangs exactly on BackMount. `ahead` is a fraction of kart LENGTH, so a
-- nonzero value shoved it 3.7 studs off the mount on a 24-stud kart and 1.8 on a 12-stud one.
--
-- NO `clear` here, deliberately. That option raises a prop until its BOUNDING-BOX BOTTOM meets the
-- kart's roofline, which is right for something that sits on the roof and badly wrong for something
-- that HANGS: this bunch's box bottom is the end of the strings, so seating that on the roof lifted
-- the balloons themselves a whole string-length into the sky.
local PIECE_LIFT, PIECE_AHEAD, PIECE_CLEAR = 0, 0, false

return Runtime.compile({
	Id = "BalloonBoost",
	Name = "Balloon Boost",
	Icon = "🎈",
	Image = "rbxassetid://93172920526541",
	Description = "Lifts the kart high for a short float.",
	Cooldown = 14.5,

	-- The float IS the cast, so the recharge waits it out in FULL (ActiveShare 1) instead of running
	-- down while you hang in the air -- landing with the bar already half back made a 14.5s cooldown
	-- read as 8. The rig reports touchdown, so a short float pays only what it flew.
	ActiveSeconds = BalloonRig.floatSeconds(),
	ActiveShare = 1,
	ReportsFinish = true,

	-- Worn on the podium kart at rest, so the roster shows the balloons (or the Paraglider's wing —
	-- `asset` resolves through the skin chain, so the equipped skin swaps it for free) before you
	-- play anything.
	ShowPiece = {
		asset = "Models/Balloon",
		mount = "BackMount",
		lift = PIECE_LIFT,
		ahead = PIECE_AHEAD,
		clear = PIECE_CLEAR,
	},

	Preview = function(kart, kit, ctx)
		-- Mirrors BalloonRig.onActivated: rise up, then each balloon pops AT ITS HEAD (burst + smoke +
		-- Pop, and the balloon vanishes) one at a time, THEN the kart drops, THEN the finale full-pop.
		-- HOLD is the glide itself, so it carries most of the runtime. In a race the float lasts 6s;
		-- 1.8 here was over before it read as flight. Bumping it means the CAMERA + HOLD_FACING
		-- entries for BalloonBoost have to grow with it, or the HUD slides back mid-glide.
		local RISE, HOLD, DROP, PEAK = 0.4, 3.4, 0.5, 8
		local total = RISE + HOLD + DROP

		-- LAUNCH: liftoff whoosh, speed-lines + wind, balloons onto the tail. NOTE: no kit.lean here —
		-- PreviewKit.anim keeps ONE token, so the float curve below would cancel it instantly. The
		-- tilt is folded into that curve instead.
		-- Mount FIRST: whether the prop carries its own effects decides if the ability's generic ones
		-- play at all. A prop with `OwnVfx` (the Paraglider, whose kite has its own wind trails and
		-- streaks baked in) skips Air Up / Wind Effects — layering the balloon speed-lines on top of
		-- them just muddies the shot.
		local bunch = kit.mountModel("Models/Balloon", "BackMount", total + 0.5)
		local ownVfx = bunch ~= nil and bunch:GetAttribute("OwnVfx") == true

		if bunch then
			kit.garagePose(bunch, PIECE_LIFT, PIECE_AHEAD, PIECE_CLEAR)
		end

		kit.sound("Liftoff", 0.7)
		kit.sound("Wind", 0.6) -- glider skins only; the stock bunch has no bed and resolves nil
		if not ownVfx then
			kit.vfx("Air Up Effect", "above")
			-- WIND: streaks sustained through the whole float — Wind Effects fires as one-shot bursts,
			-- so re-emit it until every balloon has popped (RISE + HOLD), then let it stop.
			task.spawn(function()
				local el = 0
				while el <= RISE + HOLD do
					kit.vfx("Wind Effects", "center")
					task.wait(0.3)
					el += 0.3
				end
			end)
		end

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

		-- FLOAT: rise, hold up while the balloons pop, then drop back down — ONE curve carrying the
		-- tilt too (see above: a second anim would cancel this one). The kart hangs off a rear mount,
		-- so it swings like a pendulum and banks INTO each swing instead of hovering dead level.
		-- Everything scales by `air` so it starts and lands neutral with no snap.
		-- SINK: fraction of the apex given back during the hold. The old curve rose linearly, held a
		-- DEAD-LEVEL altitude, then dropped linearly — which reads as hovering, not flying. Now it
		-- punches up and decelerates into the apex, sinks continuously across the hold (a canopy
		-- trades height for time; balloons sink as they pop), then lets go.
		local SINK = 0.3
		kit.anim(total, function(_, el)
			local y, climb
			if el < RISE then
				local t = el / RISE
				y, climb = PEAK * (1 - (1 - t) * (1 - t)), 1 -- ease-out: fast off the line, float into the apex
			elseif el < RISE + HOLD then
				local t = (el - RISE) / HOLD
				y, climb = PEAK * (1 - SINK * t * t), -0.35 -- gentle accelerating sink
			else
				local t = (el - RISE - HOLD) / DROP
				y, climb = PEAK * (1 - SINK) * (1 - t * t), -1
			end
			local air = y / PEAK
			-- Lazy S-turn rather than a wobble: two slow desynced sines so it never visibly loops.
			local swing = math.sin(el * 1.1) * 0.75 + math.sin(el * 0.7 + 0.9) * 0.25
			-- Nose UP while climbing, DOWN while sinking, on top of the hang-back lean. Bank hard INTO
			-- each turn — that roll is what sells it as flying rather than being carried.
			local pitch = math.rad(15) * air + math.rad(10) * climb * air + math.sin(el * 1.4) * math.rad(3) * air
			return CFrame.new(0, y, 0)
				* CFrame.Angles(pitch, swing * math.rad(12) * air, swing * math.rad(24) * air)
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
		-- A one-piece prop (the Paraglider wing) declares NoPop and fades instead — same gate the
		-- in-game rig uses, or the preview bursts a wing that never bursts in a race.
		task.delay(total, function()
			if bunch and bunch:GetAttribute("NoPop") == true then
				for _, d in bunch:GetDescendants() do
					if d:IsA("BasePart") then
						TweenService:Create(d, TweenInfo.new(0.45), { Transparency = 1 }):Play()
					end
				end
			else
				kit.vfx("FullPopEffect", "center")
				kit.sound("Pop", 0.9)
			end
			kit.lean(-10, 0, 0.14, 0.08) -- nose-down rebound as it sets back down
		end)
	end,

	Apply = BalloonRig.apply,
	OnActivated = BalloonRig.onActivated,
})
