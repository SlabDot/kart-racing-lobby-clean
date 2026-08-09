--!strict
--@title: Abilities.CloneCar
local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))
local CloneDecoy = require(script.Parent.Util:WaitForChild("CloneDecoy"))

return Runtime.compile({
	Id = "CloneCar",
	Disabled = true, -- parked: not in active roster
	Name = "Clone Car",
	Icon = "👥",
	Image = "rbxassetid://126008053235215",
	Description = "Spawns a decoy kart that drives around you on its own.",
	Cooldown = 16.0,

	OnActivated = CloneDecoy.onActivated,

	-- Resting piece: one decoy standing beside the kart, ghosting in and out on the shared tease.
	-- CloneCar has no prop model — the decoy IS the ability, so the piece is a copy of the kart.
	--
	-- Unlike Mini/Giant this one adds an instance to the side of the kart, which widens
	-- kart:GetBoundingBox() and so the camera fit GarageFocus takes from it. Accepted here rather than
	-- worked around: with a decoy up there genuinely ARE two karts to frame.
	ShowPiece = {
		build = function(kart: Model, kit: any): Instance?
			local twin = kart:Clone()
			twin.Name = "CloneCarDecoy"

			local driver = kit.driver()
			if driver then
				local rider = driver:Clone()
				local hum = rider:FindFirstChildOfClass("Humanoid")
				if hum then
					hum:Destroy() -- a frozen prop; nothing should re-pose or state-machine it
				end
				-- No repositioning: the clone already carries the driver's world pose, and the twin is
				-- still sitting on the kart, so parenting now means the PivotTo below carries the rider
				-- across at the right offset. (The scrub loop then covers its parts too.)
				rider.Parent = twin
			end

			local parts: { BasePart } = {}
			for _, d in twin:GetDescendants() do
				if d:IsA("BasePart") then
					d.Anchored = true
					d.CanCollide = false
					d.CanQuery = false
					d.CanTouch = false
					table.insert(parts, d)
				elseif d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Beam") or d:IsA("Light") then
					(d :: any).Enabled = false -- a second copy of the kart's live VFX would double every effect
				elseif d:IsA("Sound") then
					-- ...and the same is true of its AUDIO, which is the half that was still getting through:
					-- EngineAudio parents its looped beds into the Body, so every decoy carried a second
					-- engine a few studs from the first.
					d:Destroy()
				elseif d:IsA("Sound") or d:IsA("Highlight") or d:IsA("SelectionBox") or d:IsA("BaseScript") then
					d:Destroy()
				end
			end

			-- Kart forward is -RightVector, so the SIDE is LookVector (see Karts / garagePose).
			local cf, size = kart:GetBoundingBox()
			twin:PivotTo(kart:GetPivot() + cf.LookVector * (size.Z * 1.15))
			twin.Parent = kart

			local applied = -1
			kit.idle(twin, function(t: number): CFrame
				-- Inverted: the decoy is SOLID at the peak of the tease and gone at rest, so it reads as
				-- popping into existence rather than fading away.
				local ltm = 1 - kit.tease(t)
				if math.abs(ltm - applied) > 0.004 then
					applied = ltm
					for _, p in parts do
						if p.Parent then
							p.LocalTransparencyModifier = ltm
						end
					end
				end
				return CFrame.identity -- the decoy moves, the real kart does not
			end)
			return twin
		end,
	},

	Preview = function(kart, kit, ctx)
		-- Mirrors CloneDecoy: TWO decoys flank the kart, each popping in with the authored CloneCar
		-- burst AT ITS OWN position (the caster gets no burst in-game) + a Spawn sound, then spinning
		-- out with the burst + a Despawn sound as they vanish.
		local HOLD = 2.0
		kit.sound("Spawn", 0.6)
		for _, dist in { 9, -9 } do
			kit.clone({
				dist = dist,
				hold = HOLD,
				spin = true,
				onSpawn = function(cf)
					kit.vfxAt("CloneCar", cf)
				end,
				onDespawn = function(cf)
					kit.vfxAt("CloneCar", cf)
				end,
			})
		end
		kit.wobble(7, 0.9)
		task.delay(HOLD, function()
			kit.sound("Despawn", 0.6)
		end)
	end,
})
