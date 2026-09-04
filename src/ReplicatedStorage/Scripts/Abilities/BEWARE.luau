--!strict
--@title: Abilities.BEWARE
-- Drops a collidable wall (Track collision group) behind the caster.

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local MatchScene = require(script.Parent.Parent:WaitForChild("MatchScene"))
local Threat = require(script.Parent.Util:WaitForChild("Threat"))

local CONFIG = {
	SpawnBehind = 14,
	PopupTime = 0.35,
	Lifetime = 5,
	DescentTime = 0.4,
	WallSize = Vector3.new(18, 18, 1),
	TrimSize = Vector3.new(17, 17, 0.6),
	WallRise = 5,
	WallCollisionGroup = "Track",
	WallModelPath = "Models/BewareDefault",
	WallModelYawOffsetDeg = 90, -- broad face blocks across the track
	VfxPath = "VFX/Beware",
	WallColor = Color3.fromRGB(170, 75, 50),
	TrimColor = Color3.fromRGB(110, 50, 35),
	Cooldown = 18.0,
	-- Breaking on contact: the shudder, then the slab sinking back under the road.
	BreakShudder = 0.12,
	BreakSink = 0.45,
	BreakTiltDeg = 5,
	BreakKick = 0.8,
	-- Garage resting idle only: the slab is 18 studs, which would tower over the podium and crowd the
	-- neighbouring pads at full size.
	IdleScale = 0.4,
	-- Fraction of the kart's LENGTH to sit off its rear, measured centre-to-centre. Around 0.5 puts the
	-- wall on the rear bumper; much past 0.8 and it reads as a separate object across the podium
	-- rather than something the kart just dropped.
	IdleBehind = 0.65,
	-- EXTRA yaw for the resting piece, on top of WallModelYawOffsetDeg. Separate from it on purpose:
	-- that one is what the live cast and the Preview both use to block across the track, and is
	-- correct there — only the podium placement reads a quarter-turn out.
	IdleYawExtraDeg = 90,
}

-- Parts under the wall model whose name starts with this rock independently of the slab (the default
-- look's two "WATCH OUT!" caution banners). A skin that authors none just gets a rigid wall.
local TAPE_PREFIX = "Tape"
local TAPE_ROCK_DEG = 4
local TAPE_PUSH = 0.28  -- studs off the wall face, so the banners read as hanging rather than painted on
local TAPE_RATE = 2.4
local TAPE_WHIP = 2     -- extra amplitude at the slam; the slab is only ~3 studs thick, so keep it modest
local TAPE_SETTLE = 0.9 -- that whip decays over this long

type Tape = { part: BasePart, offset: CFrame, phase: number }

-- Must run while the model is still in its authored pose. The cast moves `primary` on its own (the
-- anchored banners don't follow), so capturing after that would bake in the displacement.
local function captureTapes(root: Instance, anchor: BasePart): { Tape }
	local tapes: { Tape } = {}
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") and d ~= anchor and d.Name:sub(1, #TAPE_PREFIX) == TAPE_PREFIX then
			table.insert(tapes, {
				part = d,
				offset = anchor.CFrame:ToObjectSpace(d.CFrame),
				phase = #tapes * 1.7,
			})
		end
	end
	return tapes
end

-- Drive the banners from the slab's CFrame each frame rather than welding them: the live cast tweens
-- `primary` while the garage preview pivots the whole model, and reading the anchor covers both. Ends
-- itself when the wall despawns.
local function animateTapes(root: Instance, anchor: BasePart, tapes: { Tape })
	if #tapes == 0 then return end

	local t0 = os.clock()
	local conn: RBXScriptConnection
	conn = RunService.Heartbeat:Connect(function()
		if not (root.Parent and anchor.Parent) then
			conn:Disconnect()
			return
		end
		local t = os.clock() - t0
		local whip = 1 + math.max(0, 1 - t / TAPE_SETTLE) * TAPE_WHIP
		for _, tape in tapes do
			local s = math.sin(t * TAPE_RATE + tape.phase)
			-- Rocking about the slab's X (its thin axis) swings the banner within the wall face, which is
			-- how a strung tape actually moves; the push rides its normal so it lifts off as it rocks.
			local wobble = CFrame.Angles(s * math.rad(TAPE_ROCK_DEG) * whip, 0, 0)
				* CFrame.new(s * TAPE_PUSH * whip, 0, 0)
			tape.part.CFrame = anchor.CFrame * wobble * tape.offset
		end
	end)
end

-- Half-extent of an oriented box along a world axis -- the wall and the kart both sit at arbitrary
-- yaw, so an overlap test needs their reach along the WALL's axes, not their raw sizes.
local function extentAlong(rot: CFrame, half: Vector3, axis: Vector3): number
	return math.abs(rot.RightVector:Dot(axis)) * half.X
		+ math.abs(rot.UpVector:Dot(axis)) * half.Y
		+ math.abs(rot.LookVector:Dot(axis)) * half.Z
end

local function mountBewareVfx(primary: BasePart, skinId: string?)
	local vfx = Assets.get("BEWARE", CONFIG.VfxPath, skinId)
	if not vfx then return end
	vfx.Parent = primary
	local function enable(d: Instance)
		if d:IsA("ParticleEmitter") then d.Enabled = true end
	end
	enable(vfx)
	for _, d in vfx:GetDescendants() do enable(d) end
end

return Runtime.compile({
	Id = "BEWARE",
	Name = "BEWARE",
	Icon = "🚧",
	Image = "rbxassetid://139109733795279",
	Description = "Drops a brick wall behind you to block whoever's chasing.",
	Cooldown = CONFIG.Cooldown,
	Shape = "self",

	-- Resting piece: the wall already standing off the kart's rear, banners rocking. Unlike most of the
	-- roster this ability HAS a real prop, so the piece is simply that prop parked where the cast puts
	-- it — no stand-in needed.
	--
	-- Static, not the slam: the rise is the cast's payoff and should stay exclusive to PREVIEW. The
	-- tapes still animate, which is all the life a resting piece needs — and animateTapes ends itself
	-- when the wall despawns, so clearShowpiece destroying it is the whole teardown.
	ShowPiece = {
		build = function(kart: Model, _kit: any): Instance?
			local wall = Assets.get("BEWARE", CONFIG.WallModelPath, Karts.getSkin(kart, "BEWARE"))
			if not (wall and wall:IsA("Model")) then
				if wall then
					wall:Destroy()
				end
				return nil -- no authored art; the procedural slab is a gameplay fallback, not a display piece
			end
			for _, d in wall:GetDescendants() do
				if d:IsA("BasePart") then
					d.Anchored = true
					d.CanCollide = false
					d.CanQuery = false
					d.CanTouch = false
				elseif d:IsA("Sound") or d:IsA("Highlight") or d:IsA("SelectionBox") then
					d:Destroy()
				end
			end
			-- Many authored props ship without one, and captureTapes/PivotTo both need it.
			if not wall.PrimaryPart then
				wall.PrimaryPart = wall:FindFirstChildWhichIsA("BasePart")
			end
			if not wall.PrimaryPart then
				wall:Destroy()
				return nil
			end
			wall:ScaleTo(wall:GetScale() * CONFIG.IdleScale)

			-- Kart forward is -RightVector, so its REAR is +RightVector. The yaw is the same one the cast
			-- applies, turning the broad face across the track instead of leaving it edge-on.
			local cf, size = kart:GetBoundingBox()
			local rot = (cf - cf.Position)
				* CFrame.Angles(0, math.rad(CONFIG.WallModelYawOffsetDeg + CONFIG.IdleYawExtraDeg), 0)
			local pos = kart:GetPivot().Position + cf.RightVector * (size.X * CONFIG.IdleBehind)
			wall:PivotTo(CFrame.new(pos) * rot)
			-- Same lift the Preview uses: puts the base near the floor so it TOWERS rather than centring
			-- on the kart.
			wall:PivotTo(wall:GetPivot() + Vector3.new(0, wall:GetExtentsSize().Y * 0.35, 0))

			wall.Parent = kart -- ride the turntable, and let clearShowpiece own it

			-- Capture AFTER the pivots: they move the model rigidly, so this is still the authored pose.
			animateTapes(wall, wall.PrimaryPart, captureTapes(wall, wall.PrimaryPart))
			return wall
		end,
	},

	Preview = function(kart, kit, ctx)
		-- The kart first spins to show its REAR (HOLD_FACING yaw 180); only AFTER it settles does the wall
		-- SLAM UP from underground behind it (Back overshoot), like the in-game popup.
		local TURN = 0.5 -- lets the kart finish rotating before the wall appears
		local RISE = 0.4

		task.delay(TURN, function()
			-- Kart shows its REAR to the camera, so "behind the kart" (off its rear) is the camera-SIDE:
			-- "kartfront" = toward the camera. The camera sits high + looks down over the wall to the kart.
			local wall = kit.dropModel("Models/BewareDefault", "kartfront", 2.0, 10)
			kit.sound("Spawn", 0.85)

			if wall then
				-- Same yaw the live cast applies: turn the broad face toward the camera so the wall reads as
				-- a wall, not a thin edge-on slab.
				wall:PivotTo(wall:GetPivot() * CFrame.Angles(0, math.rad(CONFIG.WallModelYawOffsetDeg), 0))
				local h = wall:GetExtentsSize().Y
				-- raise so the wall TOWERS above the kart (base near the ground) instead of centring on it.
				local finalCF = wall:GetPivot() + Vector3.new(0, h * 0.35, 0)
				wall:PivotTo(finalCF * CFrame.new(0, -h, 0)) -- start fully sunk underground
				local cv = Instance.new("CFrameValue")
				cv.Value = wall:GetPivot()
				local conn: RBXScriptConnection
				conn = cv.Changed:Connect(function(v)
					if wall.Parent then
						wall:PivotTo(v)
					else
						conn:Disconnect()
					end
				end)
				local tw = TweenService:Create(cv, TweenInfo.new(RISE, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
					Value = finalCF,
				})
				tw.Completed:Once(function()
					conn:Disconnect()
					cv:Destroy()
				end)
				tw:Play()

				-- Whole-model pivots above preserve relative pose, so capturing here is still authored-pose.
				local anchor = wall.PrimaryPart
				if anchor then
					animateTapes(wall, anchor, captureTapes(wall, anchor))
				end
			end

			-- Impact as it lands: burst AT the wall + the kart jolts, then settles into a lean-back.
			task.delay(RISE * 0.7, function()
				if wall then
					kit.vfxAt("Beware", wall:GetPivot())
				else
					kit.vfx("Beware", "front")
				end
				kit.shake(1.6, 0.3)
			end)
			task.delay(RISE + 0.1, function()
				kit.lean(6, 0, 0.15, 0.5)
			end)
		end)
	end,

	Steps = {},

	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?, ctx: any)
		local kart = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart then return end

		-- A PLACED drop: the caller names where the slab goes instead of it coming off the caster's own
		-- rear. Same convention as a kart CFrame -- RightVector is the "behind" direction -- so every
		-- line below is unchanged. Only the tutorial sends one (act.dropCF), because a lesson that has
		-- to wait for a bot to be standing in exactly the right place waits forever.
		local act = if typeof(ctx) == "table" then ctx.act else nil
		local placed = if typeof(act) == "table" and typeof(act.dropCF) == "CFrame" then act.dropCF else nil

		local cf = placed or Karts.getCFrame(kart)
		if not cf then return end
		local behind = cf.RightVector
		local behindFlat = Vector3.new(behind.X, 0, behind.Z)
		if behindFlat.Magnitude < 0.01 then behindFlat = Vector3.new(0, 0, -1) end
		behindFlat = behindFlat.Unit

		-- root = parent/despawn handle; primary = collidable part we tween.
		local root: Instance
		local primary: BasePart
		local spin = CFrame.identity
		local tapes: { Tape } = {}

		local skinId = Karts.getSkin(kart, "BEWARE")

		local authored = Assets.get("BEWARE", CONFIG.WallModelPath, skinId)
		if authored and authored:IsA("Model") then
			local prim = authored.PrimaryPart or authored:FindFirstChildWhichIsA("BasePart")
			if prim then
				authored.PrimaryPart = prim
				for _, d in authored:GetDescendants() do
					if d:IsA("BasePart") then
						d.CanQuery = false
						d.CanTouch = false
						if d ~= prim then
							d.CanCollide = false
							-- Banners stay anchored: animateTapes drives their CFrame, and a weld would
							-- pin them rigid to the slab.
							if d.Name:sub(1, #TAPE_PREFIX) ~= TAPE_PREFIX then
								d.Anchored = false
								local w = Instance.new("WeldConstraint")
								w.Part0 = prim
								w.Part1 = d
								w.Parent = d
							end
						end
					end
				end
				prim.Anchored = true
				prim.CanCollide = true
				prim.CanQuery = true
				prim.CollisionGroup = CONFIG.WallCollisionGroup
				tapes = captureTapes(authored, prim)
				root, primary = authored, prim
				spin = CFrame.Angles(0, math.rad(CONFIG.WallModelYawOffsetDeg), 0)
			else
				authored:Destroy()
			end
		end

		if not primary then
			local wall = Instance.new("Part")
			wall.Name = "BewareWall"
			wall.Size = CONFIG.WallSize
			wall.Anchored = true
			wall.CanCollide = true
			wall.CanQuery = true
			wall.CollisionGroup = CONFIG.WallCollisionGroup
			wall.Material = Enum.Material.Brick
			wall.Color = CONFIG.WallColor

			local trim = Instance.new("Part")
			trim.Name = "BewareWallTrim"
			trim.Size = CONFIG.TrimSize
			trim.Anchored = false
			trim.CanCollide = false
			trim.CanQuery = false
			trim.Material = Enum.Material.Brick
			trim.Color = CONFIG.TrimColor
			trim.CFrame = wall.CFrame * CFrame.new(0, 0, -0.5)
			trim.Parent = wall
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = wall
			weld.Part1 = trim
			weld.Parent = trim

			root, primary = wall, wall
		end

		-- Rise distance = wall height, so it starts fully underground and sinks fully on retract.
		local riseDist = primary.Size.Y
		local centerPos = cf.Position + behindFlat * CONFIG.SpawnBehind + Vector3.new(0, CONFIG.WallRise, 0)
		local finalCFrame = CFrame.lookAt(centerPos, centerPos + behindFlat)
		local startCFrame = finalCFrame - Vector3.new(0, riseDist, 0)

		primary.CFrame = startCFrame * spin
		root.Parent = MatchScene.localPropsParent()
		-- Marked on `primary`, not `root`: the authored version's root is a Model whose pivot sits at the
		-- authored origin while the slab is tweened up from below it, so the pivot is not where the wall
		-- actually is. This is also the one hazard that physically BLOCKS rather than trips, which is
		-- exactly what makes the distance readout worth having.
		Threat.mark(primary, ownerId)

		mountBewareVfx(primary, skinId)
		Assets.playSound("BEWARE", "Spawn", primary, 0.85, skinId)
		animateTapes(root, primary, tapes)

		TweenService:Create(primary, TweenInfo.new(CONFIG.PopupTime, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
			CFrame = finalCFrame * spin,
		}):Play()

		-- One slab, one hit. Every client builds its own copy and runs this same test against the
		-- REPLICATED karts (not just the local one), so the wall breaks on all of them at once
		-- instead of only for whoever drove into it.
		local broken = false
		local wallHalf = primary.Size * 0.5
		local wallRot = finalCFrame * spin
		local halfWidth = extentAlong(wallRot, wallHalf, finalCFrame.RightVector)
		local halfThick = extentAlong(wallRot, wallHalf, finalCFrame.LookVector)
		local halfHeight = extentAlong(wallRot, wallHalf, Vector3.yAxis)

		local function breakWall()
			if broken then return end
			broken = true
			primary.CanCollide = false
			primary.CanQuery = false

			if not Assets.playSound("BEWARE", "Break", primary, 0.9, skinId) then
				Assets.playSound("BEWARE", "Spawn", primary, 0.6, skinId)
			end
			mountBewareVfx(primary, skinId)

			-- Toppled the way the chaser was travelling (toward the caster, the wall's local +Z), then
			-- riding that pose down: the slab reads as knocked over and swallowed, not switched off.
			local kicked = finalCFrame
				* CFrame.new(0, 0, CONFIG.BreakKick)
				* CFrame.Angles(math.rad(CONFIG.BreakTiltDeg), 0, 0)
			TweenService:Create(primary, TweenInfo.new(CONFIG.BreakShudder, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
				CFrame = kicked * spin,
			}):Play()
			task.delay(CONFIG.BreakShudder, function()
				if not primary.Parent then return end
				TweenService:Create(primary, TweenInfo.new(CONFIG.BreakSink, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
					CFrame = (kicked - Vector3.new(0, riseDist, 0)) * spin,
				}):Play()
			end)
			Debris:AddItem(root, CONFIG.BreakShudder + CONFIG.BreakSink)
		end

		local watch: RBXScriptConnection
		watch = RunService.Heartbeat:Connect(function()
			if broken or not primary.Parent then
				watch:Disconnect()
				return
			end
			for other in Karts.iterateAll() do
				-- The caster is 14 studs out in front and driving away; testing them too lets a drop
				-- made at low speed break on the kart that just placed it.
				if other == kart or not Karts.isAlive(other) or not Karts.sameLayer(kart, other) then
					continue
				end
				local pos = Karts.getPos(other)
				if not pos then continue end
				if pos.Y > centerPos.Y + halfHeight then continue end -- jumped clean over it

				local kartCF, kartHalf = Karts.chassisFootprint(other)
				local p = finalCFrame:PointToObjectSpace(pos)
				if math.abs(p.X) <= halfWidth + extentAlong(kartCF, kartHalf, finalCFrame.RightVector)
					and math.abs(p.Z) <= halfThick + extentAlong(kartCF, kartHalf, finalCFrame.LookVector) then
					breakWall()
					break
				end
			end
		end)

		task.delay(CONFIG.Lifetime - CONFIG.DescentTime, function()
			if broken or not primary.Parent then return end
			TweenService:Create(primary, TweenInfo.new(CONFIG.DescentTime, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
				CFrame = startCFrame * spin,
			}):Play()
		end)
		Debris:AddItem(root, CONFIG.Lifetime)
	end,
})
