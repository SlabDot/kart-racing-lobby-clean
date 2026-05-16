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

local Remotes = require(ReplicatedStorage:WaitForChild("Remotes"))
local Champions = require(ReplicatedStorage:WaitForChild("Champions"))
local MoveUnit = Remotes.Get("MoveUnit")
local SellUnit = Remotes.Get("SellUnit")
local StateChanged = Remotes.Get("StateChanged")

local DragController = {}

local LocalPlayer = Players.LocalPlayer
local dragging  -- { uid, model, originalCF, lastTarget }
local hoverHighlight
local unitHover  -- { model, highlight } — outline on troop under cursor
local currentPhase = "planning"  -- still tracked for HUD purposes; pickup is no longer phase-gated
local dragChangedListener = nil  -- notified with (info, model) on start, (nil, nil) on end
local enemyClickListener  = nil  -- notified with model when player clicks a non-owned unit
local emptyClickListener  = nil  -- notified when a click hits no unit and nothing is in hand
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

local function tintCell(part, color)
	if part:GetAttribute("PlayerRow") ~= nil then
		for _, c in ipairs(part:GetChildren()) do
			if c:GetAttribute("HexEdge") then c.Color = color end
		end
	else
		part.Color = color
	end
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

local function setHover(part, target, hitUnit)
	if hoverHighlight == part then
		-- Same tile, but target context may have changed (e.g. an enemy unit
		-- walked off it) — re-tint without churning the restore path.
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
	if part then
		tintCell(part, hoverColor(part, target, hitUnit))
	end
end

-- Half-body height of the dragged unit (so it sits *on top* of the slot,
-- not embedded in it). UnitService uses the same +0.3 clearance.
local function halfBodyHeight(model)
	local body = model.PrimaryPart
	return (body and body.Size.Y or 5) / 2
end

-- Snap the dragged unit to a slot's exact resting position. This matches
-- UnitService.PlaceVisual's formula so the client prediction is pixel-perfect.
local function snapToSlot(slotPart)
	if not dragging then return end
	local hH = halfBodyHeight(dragging.model)
	dragging.model:PivotTo(CFrame.new(slotPart.Position + Vector3.new(0, hH + 0.3, 0)))
end

-- When the cursor isn't over a valid target, let the unit hover under the
-- cursor with a small "carry" lift so it reads as held but unplaced.
local function floatAtCursor(hit)
	if not dragging then return end
	local hH = halfBodyHeight(dragging.model)
	dragging.model:PivotTo(CFrame.new(hit.Position + Vector3.new(0, hH + 0.9, 0)))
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
-- grid already does that job.
local function showSwapMarkers(podium)
	local bench = podium and podium:FindFirstChild("Bench")
	if not bench then return end
	for _, slot in ipairs(bench:GetChildren()) do
		if slot:IsA("BasePart") then
			tintCell(slot, SWAP_BLUE)
			swapMarkers[slot] = true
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
	local body = model.PrimaryPart
	local lift = body.Size.Y / 2 + 0.3
	model:PivotTo(CFrame.new(slot.Position + Vector3.new(0, lift, 0)))
	print(("[DRAG] snap-back uid=%s -> %s (server rejected)"):format(
		tostring(model:GetAttribute("Uid")), fromLoc.kind))
end

local function startDrag(unitModel)
	if not unitModel.PrimaryPart then return end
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
		-- Snap-to-slot happens on release: unit floats freely under cursor
		-- while dragging, then settles into the exact rest position here.
		-- Server will either agree (replication is a no-op) or reject and
		-- re-PlaceVisual the unit at its true location, snapping us back.
		if dragging.lastSlot then
			snapToSlot(dragging.lastSlot)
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
		-- No valid drop → restore original visual immediately. The pivot may
		-- be stale if the unit was being shoved around by CombatSim during
		-- the carry, but server will re-place it on the next sim tick.
		if dragging.model and dragging.model.Parent then
			dragging.model:PivotTo(dragging.originalCF)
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

-- Mirror the player's level + occupied-board-slot count so the drag
-- controller can predict the server's team_cap check and tint forbidden
-- tiles red during a bench→board carry.
function DragController.SetTeamState(level, count)
	if type(level) == "number" then teamLevel = level end
	if type(count) == "number" then teamBoardCount = count end
end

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
			local podium = podiumFromUnit(unit)
			setUnitHover(nil)
			startDrag(unit)
			-- During combat the bench is non-interactive (no placement, no
			-- bench-bench shuffles allowed) and only board-board swaps are
			-- legal, so we skip the grid + bench tinting to avoid implying
			-- otherwise. Sell still works via the shop UI overlay.
			if currentPhase == "planning" then
				setGridVisible(podium)
				showSwapMarkers(podium)
			end
			if dragChangedListener then dragChangedListener(carriedInfo(unit), unit) end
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

	RunService.RenderStepped:Connect(function()
		if dragging then
			local hit = raycast()
			if not hit then
				setHover(nil)
				dragging.lastTarget = nil
				dragging.lastSlot = nil
				return
			end
			-- Unit always floats freely at the cursor; the slot under it is
			-- just highlighted as a drop hint. Snap happens on release click.
			floatAtCursor(hit)
			local target, slotPart, hitUnit = findDropTarget(hit.Instance, dragging.podium)
			-- Outside planning, the only legal in-world drop is a board↔board
			-- swap. Empty tiles, bench slots, and the sell zone all fall away
			-- here — sell still works via the shop overlay UI (separate path).
			if target and currentPhase ~= "planning" then
				local carryingBoard = dragging.model:GetAttribute("LocKind") == "board"
				local isBoardSwap = target.kind == "board"
					and carryingBoard
					and hitUnit ~= nil
					and hitUnit ~= dragging.model
				if not isBoardSwap then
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
		local hit = raycast()
		setUnitHover(hit and findAnyUnitModel(hit.Instance) or nil)
	end)
end

return DragController
