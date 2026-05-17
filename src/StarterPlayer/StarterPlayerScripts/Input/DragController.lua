--[[
	Click-and-drag placement — TFT-tight.

	Goal: zero visible "snap back" flicker. We achieve that with two halves:

	  • Client predicts. While dragging, the unit magnets to the *exact* rest
	    position of whatever valid target the cursor is over. On drop with a
	    valid target, we KEEP the predicted position — no snap-back. If the
	    server agrees the visual is already correct; replication of its
	    PivotTo is a no-op write.

	  • Server corrects. Every rejection path in BoardService.MoveUnit calls
	    placeVisual() on the source unit, which re-PivotTos at the *true*
	    server-side location and replicates. If the client predicted wrong,
	    this single replication snaps the unit back to its real slot.

	Drop targets (resolved by walking up the raycast ancestry):
	  • Tile_c,r  (board hex)        attrs Col, Row
	  • Bench_n   (bench slot)       attr  BenchIndex
	  • SellZone  (red strip)        attr  SellZone = true
	  • Another unit model           attrs OwnerUserId + LocKind / LocIndex
	                                                   / LocCol / LocRow
	    → resolved to the slot *underneath* that unit (its tile/bench part),
	    so the hover highlight + snap target are the slot, not the unit body.
--]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Remotes      = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))
local Champions    = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))
local SoundManager = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("SoundManager"))
local MoveUnit     = Remotes.Get("MoveUnit")
local SellUnit     = Remotes.Get("SellUnit")
local StateChanged = Remotes.Get("StateChanged")

local DragController = {}

-- ── Carry-motion tunables ────────────────────────────────────────────────
-- The dragged unit trails the cursor through a damped lerp instead of
-- being glued to the raycast hit; the lag is what makes it feel weighty
-- rather than pasted. Tilt is derived from smoothed XZ velocity so the
-- unit leans into its motion. Bob is a tiny vertical oscillation that
-- reads as "held". Settle tweens unify pickup-lift, drop-snap, snap-back,
-- and no-target restore through one queue advanced in RenderStepped.
local FOLLOW_TAU           = 0.045  -- carry-follow smoothing time constant (s); ~3τ ≈ settle
local TILT_SMOOTH_TAU      = 0.06   -- velocity-smoothing for tilt (s)
local TILT_DEG_PER_STUD_S  = 1.2    -- degrees of lean per stud/sec of cursor motion
local TILT_MAX_DEG         = 7      -- clamp on lean to avoid flopping
local BOB_AMP              = 0.08   -- studs
local BOB_FREQ             = 6.0    -- rad/sec
local DROP_TWEEN_DUR       = 0.10   -- commit snap
local SNAPBACK_TWEEN_DUR   = 0.14   -- server-reject snap-back (slightly longer to read as a reject)
local NOTARGET_TWEEN_DUR   = 0.12   -- click-release with no valid target

-- ── Tile color tunables ──────────────────────────────────────────────────
-- Cells (hex tile edges, bench slots, sell zone) fade between rest/hover/
-- swap colors instead of clicking instantly. On enter we briefly overshoot
-- to a brighter "peak" before settling, so a tile catches the eye rather
-- than passively lighting up. Swap markers fan out from the picked-up
-- unit on a short stagger so the board reads as opening up for the carry.
local TILE_TWEEN_DUR    = 0.08
local FLASH_PEAK_HOLD   = 0.05  -- time spent at peak before settling to steady
local FLASH_PEAK_SCALE  = 1.22  -- peak color brightness multiplier (clamped to 255)
local SWAP_STAGGER      = 0.022 -- per-rank delay outward from drag origin

local LocalPlayer = Players.LocalPlayer
local dragging  -- { uid, model, originalCF, lastTarget, smoothPos, smoothVel, lastTargetPos }
local hoverHighlight
local unitHover  -- { model, highlight } — outline on troop under cursor
local statueHover  -- { instance, highlight, kind } — outline on augment/patron statue under cursor
local currentPhase = "planning"  -- still tracked for HUD purposes; pickup is no longer phase-gated
local dragChangedListener = nil  -- notified with (info, model) on start, (nil, nil) on end
local enemyClickListener  = nil  -- notified with model when player clicks a non-owned unit
local emptyClickListener  = nil  -- notified when a click hits no unit and nothing is in hand
local unitHoverCallback   = nil  -- notified with championId (or nil) on unit hover enter/exit
local statueClickListener = nil  -- notified with slotIndex when the augment statue orb is clicked
local patronClickListener = nil  -- notified with (godId, slotName, podiumIndex) on patron statue click
local tilesVisible = nil  -- last podium whose tiles we toggled on
local HIDDEN_T = 1
local SHOWN_T = 0.1
local SWAP_BLUE = Color3.fromRGB(120, 220, 255)  -- swap-target slot outline
local SWAP_GOLD = Color3.fromRGB(255, 215, 90)   -- slot under cursor
local OVER_CAP  = Color3.fromRGB(220, 90, 90)    -- hex tinted red when team_cap would be exceeded
local swapMarkers = {}  -- set of bench-slot parts tinted blue this drag

-- Snapshot of the local player's team state, pushed in via SetTeamState by
-- the StateChanged subscriber. Used to predict the server-side team_cap
-- check so empty board tiles tint red instead of blue when at the limit.
local teamLevel = 1
local teamBoardCount = 0

-- Walk up from a hit to find a unit Model owned by the local player.
local function findOwnedUnitModel(instance)
	local cur = instance
	while cur and cur ~= Workspace do
		if cur:IsA("Model") and cur:GetAttribute("OwnerUserId") == LocalPlayer.UserId then
			return cur
		end
		cur = cur.Parent
	end
	return nil
end

-- Given a unit model, locate the slot Part it's standing on by walking the
-- podium folder structure (Podium/Bench/Bench_N or Podium/Tiles/Tile_c,r).
local function findSlotForUnit(unitModel)
	local unitsFolder = unitModel.Parent
	local podium = unitsFolder and unitsFolder.Parent
	if not podium then return nil end
	local locKind = unitModel:GetAttribute("LocKind")
	if locKind == "bench" then
		local idx = unitModel:GetAttribute("LocIndex")
		local folder = podium:FindFirstChild("Bench")
		return folder and folder:FindFirstChild("Bench_" .. tostring(idx))
	elseif locKind == "board" then
		local c = unitModel:GetAttribute("LocCol")
		local r = unitModel:GetAttribute("LocRow")
		local folder = podium:FindFirstChild("Tiles")
		return folder and folder:FindFirstChild("Tile_" .. tostring(c) .. "," .. tostring(r))
	end
end

-- Walk up the ancestry chain to find which podium an instance belongs to.
local function podiumOf(instance)
	local cur = instance
	while cur and cur ~= Workspace do
		if cur:IsA("Model") and cur.Name:sub(1, 7) == "Podium_" then
			return cur
		end
		cur = cur.Parent
	end
	return nil
end

-- Returns (target, slotPart, hitUnit). slotPart is the part to highlight +
-- snap onto. hitUnit is the friendly unit the cursor was over (or nil if
-- the cursor was over an empty slot) — callers use this to distinguish
-- "drop on empty slot" from "swap with that unit".
-- Rejects anything outside `localPodium` (the dragging player's own podium)
-- and any board tile that isn't on the player's half.
local function findDropTarget(instance, localPodium)
	local cur = instance
	while cur and cur ~= Workspace do
		if cur:IsA("BasePart") then
			if podiumOf(cur) ~= localPodium then return nil end
			if cur:GetAttribute("SellZone") then
				return { kind = "sell" }, cur, nil
			end
			local benchIndex = cur:GetAttribute("BenchIndex")
			if benchIndex then
				return { kind = "bench", index = benchIndex }, cur, nil
			end
			local col = cur:GetAttribute("Col")
			local row = cur:GetAttribute("Row")
			if col ~= nil and row ~= nil then
				if cur:GetAttribute("PlayerRow") == false then return nil end
				return { kind = "board", col = col, row = row }, cur, nil
			end
		elseif cur:IsA("Model") and cur:GetAttribute("OwnerUserId") then
			if cur:GetAttribute("OwnerUserId") ~= LocalPlayer.UserId then return nil end
			local slot = findSlotForUnit(cur)
			if slot then
				local locKind = cur:GetAttribute("LocKind")
				if locKind == "bench" then
					return { kind = "bench", index = cur:GetAttribute("LocIndex") }, slot, cur
				elseif locKind == "board" then
					return {
						kind = "board",
						col = cur:GetAttribute("LocCol"),
						row = cur:GetAttribute("LocRow"),
					}, slot, cur
				end
			end
		end
		cur = cur.Parent
	end
	return nil
end

local function mouseRay()
	local cam = Workspace.CurrentCamera
	if not cam then return nil end
	local mp = UserInputService:GetMouseLocation()
	return cam:ScreenPointToRay(mp.X, mp.Y - 36)  -- subtract GuiInset
end

local function raycast()
	local ray = mouseRay()
	if not ray then return nil end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = dragging and { dragging.model } or {}
	return Workspace:Raycast(ray.Origin, ray.Direction * 2000, params)
end

-- ── Cell tinting ──────────────────────────────────────────────────────────
-- Cells (hex tiles, bench slots, sell zone) all signal state by changing
-- their own color rather than overlaying a SelectionBox. For a hex tile that
-- means tinting its 6 child edge parts; for a bench/sell slot it's the part
-- itself.

-- Per-instance tween registry. Cancelling the prior tween on the same
-- part before starting a new one avoids two tweens fighting over .Color
-- when the target color flips mid-fade (e.g. hover→exceed-cap).
local activeTileTweens = {}
local TILE_INFO = TweenInfo.new(TILE_TWEEN_DUR, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)

local function tweenColor(inst, color)
	local prev = activeTileTweens[inst]
	if prev then prev:Cancel() end
	local tw = TweenService:Create(inst, TILE_INFO, { Color = color })
	activeTileTweens[inst] = tw
	tw.Completed:Connect(function()
		if activeTileTweens[inst] == tw then activeTileTweens[inst] = nil end
	end)
	tw:Play()
end

-- Hex tiles carry their visual on six child edge parts (HexEdge=true);
-- bench/sell slots tint the part itself. Hexes are detected by the
-- presence of the PlayerRow attribute on the parent tile part.
local function tintCell(part, color)
	if part:GetAttribute("PlayerRow") ~= nil then
		for _, c in ipairs(part:GetChildren()) do
			if c:GetAttribute("HexEdge") then tweenColor(c, color) end
		end
	else
		tweenColor(part, color)
	end
end

-- Build a brighter variant of `c` for the enter-flash overshoot. Each
-- channel is scaled, then clamped to 1 (Color3 components are 0..1).
local function brighter(c, scale)
	return Color3.new(
		math.min(1, c.R * scale),
		math.min(1, c.G * scale),
		math.min(1, c.B * scale)
	)
end

local function restingColor(part)
	if part:GetAttribute("PlayerRow") ~= nil then
		return part:GetAttribute("EdgeColor")
	end
	return part:GetAttribute("RestColor")
end

local function restoreCell(part)
	local c = restingColor(part)
	if c then tintCell(part, c) end
end

-- True if dropping at `target` while `hitUnit==nil` (empty tile) would
-- bounce off the server's team_cap check. Predicts the same condition used
-- in BoardService.validateMove so the tile turns red BEFORE the drop fires.
local function wouldExceedCap(target, hitUnit)
	if not dragging or not target then return false end
	if target.kind ~= "board" then return false end
	if hitUnit then return false end                          -- swaps don't grow the army
	if dragging.fromLoc.kind == "board" then return false end  -- board→board doesn't grow
	return teamBoardCount >= teamLevel
end

local function hoverColor(part, target, hitUnit)
	if part:GetAttribute("SellZone") then return Color3.fromRGB(255, 90, 90) end
	if wouldExceedCap(target, hitUnit) then return OVER_CAP end
	return SWAP_GOLD
end

-- Bumped each time `hoverHighlight` changes so a scheduled flash-settle
-- step from a previous hover bails out instead of fighting the new tile.
local hoverVersion = 0

local function setHover(part, target, hitUnit)
	if hoverHighlight == part then
		-- Same tile, but target context may have changed (e.g. an enemy unit
		-- walked off it) — re-tint to the new steady color without re-flashing.
		if part then tintCell(part, hoverColor(part, target, hitUnit)) end
		return
	end
	if hoverHighlight then
		-- Restore: bench slots stay blue if a drag is active and the slot is
		-- one of the swap-target slots; otherwise back to their rest color.
		if dragging and swapMarkers[hoverHighlight] then
			tintCell(hoverHighlight, SWAP_BLUE)
		else
			restoreCell(hoverHighlight)
		end
	end
	hoverHighlight = part
	hoverVersion += 1
	if part then
		-- Enter flash: overshoot to a brighter peak, then settle to the
		-- steady hover color. Gives each tile entry a small visual "catch"
		-- so moving across the board reads as attention-grabbing rather
		-- than passively trailing the cursor.
		local steady = hoverColor(part, target, hitUnit)
		local peak   = brighter(steady, FLASH_PEAK_SCALE)
		local ver    = hoverVersion
		tintCell(part, peak)
		task.delay(FLASH_PEAK_HOLD, function()
			if hoverVersion == ver and hoverHighlight == part then
				tintCell(part, steady)
			end
		end)
	end
end

-- Half-body height of the dragged unit (so it sits *on top* of the slot,
-- not embedded in it). UnitService uses the same +0.3 clearance.
local function halfBodyHeight(model)
	local body = model.PrimaryPart
	return (body and body.Size.Y or 5) / 2
end

-- Compute the raw target position for the carried unit: cursor hit lifted
-- by half-body + clearance, with a tiny vertical bob layered on so the
-- unit reads as held in hand rather than impaled on the cursor.
local function carryTargetPos(hit, model)
	local hH = halfBodyHeight(model)
	local bob = math.sin(os.clock() * BOB_FREQ) * BOB_AMP
	return hit.Position + Vector3.new(0, hH + 0.9 + bob, 0)
end

-- Advance the carry simulation by `dt` toward the cursor's lifted target.
-- Damped lerp on position, smoothed XZ velocity drives a leaning tilt.
-- Called every RenderStepped while a drag is active.
local function updateCarry(hit, dt)
	if not dragging or not dragging.model or not dragging.model.PrimaryPart then return end
	local target = carryTargetPos(hit, dragging.model)

	-- First-frame init: snap state to the model's current pose so the
	-- pickup-lift animates smoothly from rest, and zero out the velocity
	-- so the initial frame doesn't produce a tilt spike.
	if not dragging.smoothPos then
		dragging.smoothPos = dragging.model:GetPivot().Position
		dragging.smoothVel = Vector3.zero
		dragging.lastTargetPos = target
	end

	local rawVel = (target - dragging.lastTargetPos) / math.max(dt, 1e-3)
	dragging.lastTargetPos = target

	local posAlpha = 1 - math.exp(-dt / FOLLOW_TAU)
	local velAlpha = 1 - math.exp(-dt / TILT_SMOOTH_TAU)
	dragging.smoothPos = dragging.smoothPos:Lerp(target, posAlpha)
	dragging.smoothVel = dragging.smoothVel:Lerp(rawVel, velAlpha)

	local function clampAbs(v, m) return math.max(-m, math.min(m, v)) end
	local pitch = math.rad(clampAbs( dragging.smoothVel.Z * TILT_DEG_PER_STUD_S, TILT_MAX_DEG))
	local roll  = math.rad(clampAbs(-dragging.smoothVel.X * TILT_DEG_PER_STUD_S, TILT_MAX_DEG))

	dragging.model:PivotTo(CFrame.new(dragging.smoothPos) * CFrame.Angles(pitch, 0, roll))
end

-- Settle queue: ease-out tween from a model's current pivot to a target
-- CFrame over `dur` seconds. Used for drop-snap, server-reject snap-back,
-- and no-target restore. Centralised so commit / reject / cancel all read
-- as the same "drop into place" motion to the player.
local settling = {}  -- list of { model, startCF, targetCF, startT, dur }

local function cancelSettle(model)
	for i = #settling, 1, -1 do
		if settling[i].model == model then table.remove(settling, i) end
	end
end

local function startSettle(model, targetCF, dur)
	if not model or not model.PrimaryPart or not model.Parent then return end
	cancelSettle(model)
	table.insert(settling, {
		model   = model,
		startCF = model:GetPivot(),
		targetCF = targetCF,
		startT  = os.clock(),
		dur     = math.max(dur, 1e-3),
	})
end

local function advanceSettles()
	local now = os.clock()
	for i = #settling, 1, -1 do
		local s = settling[i]
		if not s.model.Parent or not s.model.PrimaryPart then
			table.remove(settling, i)
		else
			local t = (now - s.startT) / s.dur
			if t >= 1 then
				s.model:PivotTo(s.targetCF)
				table.remove(settling, i)
			else
				-- Ease-out quad: 1 - (1 - t)^2.  Quick start, soft landing.
				local k = 1 - (1 - t) * (1 - t)
				s.model:PivotTo(s.startCF:Lerp(s.targetCF, k))
			end
		end
	end
end

-- Build the rest CFrame for a model sitting on a slot. Matches the
-- UnitService.PlaceVisual formula so client prediction is pixel-perfect;
-- used as the target of a settle tween (drop-snap, snap-back, restore).
local function restCFOnSlot(model, slotPart)
	local hH = halfBodyHeight(model)
	return CFrame.new(slotPart.Position + Vector3.new(0, hH + 0.3, 0))
end

-- Show/hide the hex grid tiles on a podium. Tiles default to ~0.45/0.7
-- transparency; we hide them with transparency 1 and restore on toggle off.
local function podiumFromUnit(unitModel)
	local unitsFolder = unitModel and unitModel.Parent
	return unitsFolder and unitsFolder.Parent or nil
end

-- Toggle the hex grid's edge visibility for a podium. Only PlayerRow tiles
-- are ever revealed — the enemy spawn rows on the local podium stay hidden
-- so the player never sees red enemy tiles while placing.
local function setPodiumTilesTransparency(podium, t)
	local tiles = podium and podium:FindFirstChild("Tiles")
	if not tiles then return end
	for _, tile in ipairs(tiles:GetChildren()) do
		if tile:IsA("BasePart") and tile:GetAttribute("PlayerRow") then
			for _, edge in ipairs(tile:GetChildren()) do
				if edge:GetAttribute("HexEdge") then
					edge.Transparency = t
				end
			end
		end
	end
end

local function setGridVisible(podium)
	if tilesVisible == podium then return end
	if tilesVisible then setPodiumTilesTransparency(tilesVisible, HIDDEN_T) end
	tilesVisible = podium
	if podium then setPodiumTilesTransparency(podium, SHOWN_T) end
end

-- Hide every podium's tiles. The grid only becomes visible when the player
-- picks up a troop, and only on their own podium.
local function hidePodiumGrid(podium)
	setPodiumTilesTransparency(podium, HIDDEN_T)
end

-- Arena is destroyed and rebuilt between rounds, and podiums may be parented
-- after Arena exists. Listen for both so newly-built grids start hidden.
local function watchArena(arena)
	for _, podium in ipairs(arena:GetChildren()) do
		hidePodiumGrid(podium)
	end
	arena.ChildAdded:Connect(function(podium)
		-- Tiles folder is parented before the podium model is parented, but
		-- be defensive in case ordering ever changes.
		task.defer(hidePodiumGrid, podium)
	end)
end

local function watchWorkspaceForArena()
	local existing = Workspace:FindFirstChild("Arena")
	if existing then watchArena(existing) end
	Workspace.ChildAdded:Connect(function(child)
		if child.Name == "Arena" then
			tilesVisible = nil
			watchArena(child)
		end
	end)
end

-- While dragging, tint every bench slot blue so the player sees the full
-- spawn area as valid drop targets. Board tiles are NOT tinted — the hex
-- grid already does that job. Tints fan out from the picked-up unit's
-- position on a short stagger so the board reads as opening up for the
-- carry rather than flashing on all at once.
local function showSwapMarkers(podium)
	local bench = podium and podium:FindFirstChild("Bench")
	if not bench then return end

	-- Origin: the dragged model's current position (just-picked-up unit).
	-- Fall back to the bench's pivot if for some reason the model is gone.
	local origin
	if dragging and dragging.model and dragging.model.PrimaryPart then
		origin = dragging.model:GetPivot().Position
	else
		origin = bench:GetPivot().Position
	end

	local slots = {}
	for _, slot in ipairs(bench:GetChildren()) do
		if slot:IsA("BasePart") then
			-- Record the marker upfront so a fast drag-end still cleans up
			-- every slot — even ones whose visual tint hasn't started yet.
			swapMarkers[slot] = true
			table.insert(slots, slot)
		end
	end
	table.sort(slots, function(a, b)
		return (a.Position - origin).Magnitude < (b.Position - origin).Magnitude
	end)

	local dragSnapshot = dragging  -- guard against a stale drag's stagger
	for i, slot in ipairs(slots) do
		local delay = (i - 1) * SWAP_STAGGER
		if delay <= 0 then
			tintCell(slot, SWAP_BLUE)
		else
			task.delay(delay, function()
				-- Bail if the drag ended, was replaced, or this slot is the
				-- current hover (the hover flash already owns its color).
				if dragging ~= dragSnapshot then return end
				if not swapMarkers[slot] then return end
				if slot == hoverHighlight then return end
				tintCell(slot, SWAP_BLUE)
			end)
		end
	end
end

-- Walk up from a raycast hit to find any unit Model (either team).
local function findAnyUnitModel(instance)
	local cur = instance
	while cur and cur ~= Workspace do
		if cur:IsA("Model") and cur:GetAttribute("OwnerUserId") then
			return cur
		end
		cur = cur.Parent
	end
	return nil
end

local function setUnitHover(model)
	if unitHover and unitHover.model == model then return end
	if unitHover then
		unitHover.highlight:Destroy()
		unitHover = nil
	end
	if model then
		local hl = Instance.new("Highlight")
		hl.Name = "UnitHover"
		hl.FillTransparency = 1
		hl.OutlineColor = Color3.fromRGB(255, 240, 180)
		hl.OutlineTransparency = 0
		hl.Adornee = model
		hl.Parent = Workspace.CurrentCamera
		unitHover = { model = model, highlight = hl }
	end
	-- Notify the tooltip hook. Suppressed while dragging — the tooltip during
	-- a carry is just noise.
	if unitHoverCallback and not dragging then
		local champId = model and model:GetAttribute("ChampionId") or nil
		unitHoverCallback(champId)
	end
end

function DragController.SetUnitHoverCallback(fn)
	unitHoverCallback = fn
end

-- Statue hover: in-world augment orb + patron pedestals. Walks the raycast
-- ancestry to find a part carrying AugmentStatue or PatronStatue. Adds a
-- Highlight on the parent Model on enter, tears it down on exit. Notifies
-- the registered callback with a `{ kind, slotIndex|godId|... }` table so
-- the client can show a preview panel ("hover the statue → peek augments").
local statueHoverCallback = nil

-- Resolve a raycast hit to a statue marker part. The AugmentStatue model
-- carries its attribute on the orb; the PatronStatue model puts it on the
-- pedestal `base` while the figurine head/body are unattributed siblings.
-- We walk up the ancestry — but ONLY recurse into descendants when we cross
-- a Model whose Name identifies it as a statue. A naive descendant scan on
-- every ancestor Model would match the podium's far-away augment orb when
-- the cursor was on an unrelated tile, causing "clicks everywhere".
-- Returns (markerPart, "augment"|"patron") or nil.
local function findStatueInstance(part)
	local cur = part
	for _ = 1, 6 do
		if not cur then return nil end
		if cur:GetAttribute("AugmentStatue") then return cur, "augment" end
		if cur:GetAttribute("PatronStatue")  then return cur, "patron"  end
		if cur:IsA("Model") then
			local n = cur.Name
			if n == "AugmentStatue" then
				local orb = cur:FindFirstChild("Orb")
				if orb and orb:GetAttribute("AugmentStatue") then return orb, "augment" end
			elseif n:sub(1, 13) == "PatronStatue_" then
				local base = cur:FindFirstChild("Pedestal")
				if base and base:GetAttribute("PatronStatue") then return base, "patron" end
			end
		end
		cur = cur.Parent
	end
	return nil
end

local function setStatueHover(part, kind)
	-- Same-instance fast path.
	if statueHover and statueHover.instance == part then return end

	-- Tear down previous.
	if statueHover then
		if statueHover.highlight then statueHover.highlight:Destroy() end
		print(("[DragController] statue hover EXIT (kind=%s)"):format(tostring(statueHover.kind)))
		statueHover = nil
		if statueHoverCallback then statueHoverCallback(nil) end
	end

	if part then
		-- Highlight the whole model so the pedestal + orb glow together.
		local adornee = part:FindFirstAncestorOfClass("Model") or part
		local hl = Instance.new("Highlight")
		hl.Name = "StatueHover"
		hl.FillTransparency = 0.85
		hl.FillColor = (kind == "augment")
			and Color3.fromRGB(255, 220, 100)
			or  Color3.fromRGB(220, 200, 255)
		hl.OutlineColor = (kind == "augment")
			and Color3.fromRGB(255, 240, 180)
			or  Color3.fromRGB(240, 220, 255)
		hl.OutlineTransparency = 0
		hl.Adornee = adornee
		hl.Parent = Workspace.CurrentCamera
		statueHover = { instance = part, highlight = hl, kind = kind }

		if kind == "augment" then
			local slotIndex = part:GetAttribute("AugmentStatue")
			print(("[DragController] statue hover ENTER kind=augment slot=%s"):format(tostring(slotIndex)))
			if statueHoverCallback then
				statueHoverCallback({ kind = "augment", slotIndex = slotIndex })
			end
		else
			local slotName = part:GetAttribute("PatronSlot")
			local podiumIndex = part:GetAttribute("PatronStatue")
			local godId = part:GetAttribute("PatronGodId")
			print(("[DragController] statue hover ENTER kind=patron slot=%s podium=%s god=%s")
				:format(tostring(slotName), tostring(podiumIndex), tostring(godId)))
			if statueHoverCallback then
				statueHoverCallback({
					kind = "patron",
					slotName = slotName,
					podiumIndex = podiumIndex,
					godId = godId,
				})
			end
		end
	end
end

function DragController.SetStatueHoverCallback(fn)
	statueHoverCallback = fn
end

local function clearSwapMarkers()
	for slot, _ in pairs(swapMarkers) do
		if slot ~= hoverHighlight then restoreCell(slot) end
	end
	swapMarkers = {}
end

-- Read the unit's current server-authoritative location off the model
-- attributes. Returns the same shape we send on the wire: { kind, ... }.
local function readLocFromModel(model)
	local locKind = model:GetAttribute("LocKind")
	if locKind == "bench" then
		local idx = model:GetAttribute("LocIndex")
		if type(idx) == "number" then return { kind = "bench", index = idx } end
	elseif locKind == "board" then
		local col = model:GetAttribute("LocCol")
		local row = model:GetAttribute("LocRow")
		if type(col) == "number" and type(row) == "number" then
			return { kind = "board", col = col, row = row }
		end
	end
	return nil
end

-- Find the slot Part (bench cell or hex tile) on `podium` for a given
-- location. Returns nil if the location is malformed or the part is
-- missing.
local function findSlotPart(podium, loc)
	if not podium or not loc then return nil end
	if loc.kind == "bench" then
		local folder = podium:FindFirstChild("Bench")
		return folder and folder:FindFirstChild("Bench_" .. tostring(loc.index))
	elseif loc.kind == "board" then
		local folder = podium:FindFirstChild("Tiles")
		return folder and folder:FindFirstChild("Tile_" .. tostring(loc.col) .. "," .. tostring(loc.row))
	end
	return nil
end

-- Cache of recently-dragged models so a server reject (which fires AFTER
-- `endDrag` has already cleared `dragging`) can snap the model back.
-- Tracked by uid so the MoveRejected handler can route reliably even if
-- multiple drops are in flight.
local lastDrags = {}        -- [uid] = { model, fromLoc, expiresAt }
local LAST_DRAG_TTL = 3

local function rememberDrag(uid, model, fromLoc)
	if not uid then return end
	lastDrags[uid] = { model = model, fromLoc = fromLoc, expiresAt = os.clock() + LAST_DRAG_TTL }
end

-- Snap one of the local player's units back to its server-authoritative
-- slot. Called when the server rejects a move; the server's PivotTo
-- doesn't replicate when the server-side CFrame is already at the target
-- (rejects don't move the unit), so we have to undo the client-side
-- prediction here. `payload` is the MoveRejected wire payload.
function DragController.HandleMoveReject(payload)
	if not payload then return end
	local fromLoc = payload.from
	if type(fromLoc) ~= "table" then return end

	-- Garbage-collect any expired drag entries while we're here.
	local now = os.clock()
	for uid, info in pairs(lastDrags) do
		if info.expiresAt < now or not info.model or not info.model.Parent then
			lastDrags[uid] = nil
		end
	end

	-- Find the dragged model — prefer the most-recent drag (any uid) that
	-- matches the rejected `from` location. If we miss, fall back to any
	-- model owned by the local player at that location (the server has
	-- the LocKind/LocIndex attrs still pointing at the source slot,
	-- since the rejected move didn't update them).
	local model
	for _, info in pairs(lastDrags) do
		if info.fromLoc and info.fromLoc.kind == fromLoc.kind then
			if (fromLoc.kind == "bench" and info.fromLoc.index == fromLoc.index)
				or (fromLoc.kind == "board" and info.fromLoc.col == fromLoc.col and info.fromLoc.row == fromLoc.row) then
				model = info.model
				break
			end
		end
	end
	if not model or not model.Parent then
		-- Fallback search: walk owned models for one with matching loc attrs.
		for _, podium in ipairs(Workspace:GetDescendants()) do
			if podium:IsA("Model") and podium.Name:sub(1, 7) == "Podium_" then
				local units = podium:FindFirstChild("Units")
				if units then
					for _, m in ipairs(units:GetChildren()) do
						if m:IsA("Model")
							and m:GetAttribute("OwnerUserId") == LocalPlayer.UserId
							and m:GetAttribute("LocKind") == fromLoc.kind
							and (fromLoc.kind ~= "bench" or m:GetAttribute("LocIndex") == fromLoc.index)
							and (fromLoc.kind ~= "board" or (m:GetAttribute("LocCol") == fromLoc.col
								and m:GetAttribute("LocRow") == fromLoc.row)) then
							model = m
							break
						end
					end
				end
				if model then break end
			end
		end
	end

	if not model or not model.PrimaryPart or not model.Parent then return end
	local podium = model.Parent and model.Parent.Parent
	local slot = findSlotPart(podium, fromLoc)
	if not slot then return end
	startSettle(model, restCFOnSlot(model, slot), SNAPBACK_TWEEN_DUR)
	print(("[DRAG] snap-back uid=%s -> %s (server rejected)"):format(
		tostring(model:GetAttribute("Uid")), fromLoc.kind))
end

local function startDrag(unitModel)
	if not unitModel.PrimaryPart then return end
	-- If the unit is mid-settle (e.g. a server reject just snapped it back
	-- and the player immediately re-picks it up), cancel that tween so the
	-- carry loop owns the pivot from this frame on.
	cancelSettle(unitModel)
	local uid = unitModel:GetAttribute("Uid")
	local champ = unitModel:GetAttribute("ChampionId")
	local star  = unitModel:GetAttribute("Star") or 1
	local fromLoc = readLocFromModel(unitModel)
	if not fromLoc then
		print(("[DRAG] start aborted — model has no LocKind (uid=%s)"):format(tostring(uid)))
		return
	end
	print(("[DRAG] start uid=%s champ=%s ★%d from=%s"):format(
		tostring(uid), tostring(champ), star, fromLoc.kind))
	dragging = {
		uid = uid,
		fromLoc = fromLoc,     -- captured at drag-start; stays valid even if uid changes mid-drag (combine)
		model = unitModel,
		originalCF = unitModel:GetPivot(),
		lastTarget = nil,
		lastSlot = nil,
		podium = podiumFromUnit(unitModel),
	}
	-- Cache this drag for the MoveRejected handler — server reject events
	-- fire AFTER endDrag has cleared `dragging`, so we need a separate
	-- ledger to look up the model.
	rememberDrag(uid, unitModel, fromLoc)
	-- Cancel-on-destroy: if the dragged model gets unparented mid-drag (combine
	-- destroyed it, sold mid-air, podium torn down), drop the drag cleanly so
	-- we don't keep referencing a dead instance and don't FireServer with a
	-- stale identity.
	dragging.ancestryConn = unitModel.AncestryChanged:Connect(function(_, parent)
		if parent == nil and dragging and dragging.model == unitModel then
			print(("[DRAG] cancel — dragged model destroyed mid-drag (uid=%s)"):format(tostring(uid)))
			-- Defer to next frame so endDrag(false) sees a clean state.
			task.defer(function()
				if dragging and dragging.model == unitModel then
					dragging.lastTarget = nil
					-- Use the same end-of-drag teardown path:
					local hl = dragging.highlight
					if hl then hl:Destroy() end
					if dragging.ancestryConn then dragging.ancestryConn:Disconnect() end
					dragging = nil
					setHover(nil)
					setGridVisible(nil)
					clearSwapMarkers()
					if dragChangedListener then dragChangedListener(nil, nil) end
				end
			end)
		end
	end)
	local hl = Instance.new("Highlight")
	hl.Name = "DragHL"
	hl.FillColor = Color3.fromRGB(255, 255, 200)
	hl.FillTransparency = 0.6
	hl.OutlineColor = Color3.fromRGB(255, 230, 120)
	hl.OutlineTransparency = 0
	hl.Parent = unitModel
	dragging.highlight = hl
	SoundManager.play("pickup")
end

-- Compute info to surface to the shop UI's SELL preview while a unit is in
-- hand: champion display name and the TFT-style sell value at this star.
local function carriedInfo(unitModel)
	local champId = unitModel:GetAttribute("ChampionId")
	local star = unitModel:GetAttribute("Star") or 1
	local champ = champId and Champions.Get(champId)
	if not champ then return nil end
	local v = champ.cost
	if star == 2 then v = champ.cost * 3 - 1 end
	if star == 3 then v = champ.cost * 9 - 1 end
	return { name = champ.name, star = star, sellValue = v }
end

local function endDrag(commit)
	if not dragging then return end
	local hadTarget = dragging.lastTarget ~= nil

	if commit and hadTarget then
		SoundManager.play("place")
		-- Snap-to-slot happens on release: unit floats freely under cursor
		-- while dragging, then settles into the exact rest position here
		-- via a short ease-out tween. Server will either agree (replication
		-- is a no-op) or reject and re-PlaceVisual the unit at its true
		-- location, snapping us back.
		if dragging.lastSlot then
			startSettle(dragging.model, restCFOnSlot(dragging.model, dragging.lastSlot), DROP_TWEEN_DUR)
		end
		local t = dragging.lastTarget
		local tStr
		if t.kind == "bench" then tStr = "bench[" .. tostring(t.index) .. "]"
		elseif t.kind == "board" then tStr = "board[" .. tostring(t.col) .. "," .. tostring(t.row) .. "]"
		else tStr = tostring(t.kind) end
		print(("[DRAG] drop uid=%s from=%s -> %s"):format(
			tostring(dragging.uid), dragging.fromLoc.kind, tStr))
		-- New protocol: (from-location, target-location, expectedUid). Server
		-- resolves the unit by the source slot — uid drift from a combine
		-- mid-drag is logged but tolerated.
		MoveUnit:FireServer(dragging.fromLoc, dragging.lastTarget, dragging.uid)
	else
		-- No valid drop → ease back to original visual. The pivot may be
		-- stale if the unit was being shoved around by CombatSim during
		-- the carry, but server will re-place it on the next sim tick.
		if dragging.model and dragging.model.Parent then
			startSettle(dragging.model, dragging.originalCF, NOTARGET_TWEEN_DUR)
		end
	end

	if dragging.highlight then dragging.highlight:Destroy() end
	if dragging.ancestryConn then dragging.ancestryConn:Disconnect() end
	dragging = nil
	setHover(nil)
	setGridVisible(nil)
	clearSwapMarkers()
	if dragChangedListener then dragChangedListener(nil, nil) end
end

-- Drop a carried unit back to its origin and clear all drag UI. Used for
-- phase / mode transitions where the player shouldn't keep carrying a unit
-- (e.g. teleport to the altar mid-drag). Unlike SellCarried this does NOT
-- destroy the unit — it just bails out cleanly, same as releasing the mouse
-- over empty space.
function DragController.CancelDrag()
	endDrag(false)
end

-- Fired by the shop UI's SELL overlay when the player clicks it while
-- carrying a unit. We skip the "restore to originalCF" flicker because the
-- server will destroy the model in response to SellUnit; replication will
-- remove it from the workspace on its own.
function DragController.SellCarried()
	if not dragging then return end
	SellUnit:FireServer(dragging.uid)
	if dragging.highlight then dragging.highlight:Destroy() end
	if dragging.ancestryConn then dragging.ancestryConn:Disconnect() end
	dragging = nil
	setHover(nil)
	setGridVisible(nil)
	clearSwapMarkers()
	if dragChangedListener then dragChangedListener(nil, nil) end
end

function DragController.SetDragChangedListener(fn)
	dragChangedListener = fn
end

function DragController.SetEnemyClickListener(fn)
	enemyClickListener = fn
end

function DragController.SetEmptyClickListener(fn)
	emptyClickListener = fn
end

function DragController.SetStatueClickListener(fn)
	statueClickListener = fn
end

function DragController.SetPatronClickListener(fn)
	patronClickListener = fn
end

-- Mirror the player's level + occupied-board-slot count so the drag
-- controller can predict the server's team_cap check and tint forbidden
-- tiles red during a bench→board carry.
function DragController.SetTeamState(level, count)
	if type(level) == "number" then teamLevel = level end
	if type(count) == "number" then teamBoardCount = count end
end

-- While spectating another player's board, suppress all drag interactions.
local _spectating = false
function DragController.SetSpectating(on)
	_spectating = on
	if on and dragging then
		-- Drop anything currently held so we don't ghost a unit. CancelDrag
		-- restores the unit to its origin; it does NOT sell it (previous
		-- behaviour silently destroyed units on phase transitions).
		DragController.CancelDrag()
	end
end
function DragController.IsSpectating() return _spectating end

local function isPickInput(input)
	return input.UserInputType == Enum.UserInputType.MouseButton1
		or input.UserInputType == Enum.UserInputType.Touch
end

function DragController.Init()
	-- Phase still tracked so other code can read it, but pickup/drop are now
	-- allowed during combat too (the shop sell flow needs mid-combat pickup).
	StateChanged.OnClientEvent:Connect(function(state)
		if state and state.phase then
			currentPhase = state.phase
		end
	end)

	-- Click toggles: first click picks up, second click drops at cursor.
	UserInputService.InputBegan:Connect(function(input, processed)
		if processed then return end  -- a UI element (e.g. the shop sell overlay) handled it
		if not isPickInput(input) then return end
		if _spectating then return end  -- visiting another player's board
		if dragging then
			endDrag(true)
			return
		end
		local hit = raycast()
		if not hit then
			if emptyClickListener then emptyClickListener() end
			return
		end
		local unit = findOwnedUnitModel(hit.Instance)
		if unit then
			-- During combat, board units are actively fighting and cannot be moved.
			-- Only bench units may be picked up (to sell or rearrange on the bench).
			if currentPhase ~= "planning" and unit:GetAttribute("LocKind") == "board" then
				return
			end
			local podium = podiumFromUnit(unit)
			setUnitHover(nil)
			setStatueHover(nil)
			startDrag(unit)
			-- Show the hex grid only during planning (board placement is locked
			-- during combat). Always show bench slot markers so the player can
			-- see valid bench-to-bench drop targets regardless of phase.
			if currentPhase == "planning" then
				setGridVisible(podium)
			end
			showSwapMarkers(podium)
			if dragChangedListener then dragChangedListener(carriedInfo(unit), unit) end
			return
		end
		-- Augment / patron statue click. Walk a few parents so a click on
		-- the pedestal-base of either statue still resolves (previously this
		-- only checked `hit.Instance` directly, which silently dropped
		-- clicks that landed on a child decoration).
		local statuePart, statueKind = findStatueInstance(hit.Instance)
		if statuePart then
			if statueKind == "augment" then
				local slotIndex = statuePart:GetAttribute("AugmentStatue")
				print(("[DragController] augment statue CLICK slot=%s"):format(tostring(slotIndex)))
				if statueClickListener then statueClickListener(slotIndex) end
			else
				local godId       = statuePart:GetAttribute("PatronGodId")
				local slotName    = statuePart:GetAttribute("PatronSlot")
				local podiumIndex = statuePart:GetAttribute("PatronStatue")
				print(("[DragController] patron statue CLICK slot=%s podium=%s god=%s")
					:format(tostring(slotName), tostring(podiumIndex), tostring(godId)))
				if patronClickListener then patronClickListener(godId, slotName, podiumIndex) end
			end
			return
		end

		-- Non-owned model (enemy / other player's troop) → just show stats,
		-- don't pick up.
		local anyUnit = findAnyUnitModel(hit.Instance)
		if anyUnit then
			if enemyClickListener then enemyClickListener(anyUnit) end
		else
			if emptyClickListener then emptyClickListener() end
		end
	end)

	-- Keep every podium's tiles hidden until a pickup. Re-applies whenever the
	-- Arena is rebuilt (between rounds) or new podiums are parented.
	watchWorkspaceForArena()

	RunService.RenderStepped:Connect(function(dt)
		-- Always advance pending settles (commit-snap, snap-back, no-target
		-- restore). They run independently of `dragging` so a reject that
		-- fires after endDrag still tweens.
		advanceSettles()

		if dragging then
			local hit = raycast()
			if not hit then
				setHover(nil)
				dragging.lastTarget = nil
				dragging.lastSlot = nil
				return
			end
			-- Unit always floats freely under the cursor with damped follow +
			-- velocity-driven tilt + idle bob; the slot under it is just a
			-- drop hint. Snap-into-slot happens on release click via settle.
			updateCarry(hit, dt)
			local target, slotPart, hitUnit = findDropTarget(hit.Instance, dragging.podium)
			-- Outside planning, bench units can move to other bench slots or the
			-- sell zone. Board units are locked at pickup time, so only bench
			-- carries reach this point during combat.
			if target and currentPhase ~= "planning" then
				local fromIsBench = dragging.model:GetAttribute("LocKind") == "bench"
				local isBenchMove = fromIsBench and (target.kind == "bench" or target.kind == "sell")
				if not isBenchMove then
					target, slotPart = nil, nil
				end
			end
			if target and slotPart then
				setHover(slotPart, target, hitUnit)
				dragging.lastTarget = target
				dragging.lastSlot = slotPart
			else
				setHover(nil)
				dragging.lastTarget = nil
				dragging.lastSlot = nil
			end
			return
		end

		-- Not dragging: grid and swap markers stay hidden. They only appear
		-- after the player clicks a troop to pick it up. Outline any troop
		-- the cursor is over (either team) for inspection.
		setGridVisible(nil)
		-- While spectating / at the altar, suppress all cursor hover effects.
		-- The mode switch already calls cleanupTransients to hide the tooltip
		-- once, but RenderStepped would otherwise re-trigger ENTER the moment
		-- the cursor moves over a statue in the spectated podium.
		if _spectating then
			setStatueHover(nil)
			setUnitHover(nil)
			return
		end
		local hit = raycast()
		local hitInst = hit and hit.Instance or nil
		-- Statue hover takes priority over unit hover — they live on
		-- separate parts and we want pedestal/orb to glow when pointed at.
		local statuePart, statueKind = nil, nil
		if hitInst then statuePart, statueKind = findStatueInstance(hitInst) end
		if statuePart then
			setStatueHover(statuePart, statueKind)
			setUnitHover(nil)
		else
			setStatueHover(nil)
			setUnitHover(hitInst and findAnyUnitModel(hitInst) or nil)
		end
	end)
end

return DragController
