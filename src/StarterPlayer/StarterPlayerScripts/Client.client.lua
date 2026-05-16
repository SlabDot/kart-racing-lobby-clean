local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Remotes  = require(ReplicatedStorage:WaitForChild("Remotes"))
local ShopConfig = require(ReplicatedStorage:WaitForChild("ShopConfig"))

local CameraController = require(script.Parent:WaitForChild("CameraController"))
local DebugCamera      = require(script.Parent:WaitForChild("DebugCamera"))
local DragController   = require(script.Parent:WaitForChild("DragController"))
local PlayerWalk       = require(script.Parent:WaitForChild("PlayerWalk"))
local UI = require(script.Parent:WaitForChild("UI"))

local SlotAssigned        = Remotes.Get("SlotAssigned")
local StateChanged        = Remotes.Get("StateChanged")
local LeaderboardChanged  = Remotes.Get("LeaderboardChanged")
local CarouselOffer       = Remotes.Get("CarouselOffer")
local CarouselPick        = Remotes.Get("CarouselPick")
local AugmentOffer        = Remotes.Get("AugmentOffer")
local AugmentPick         = Remotes.Get("AugmentPick")
local MatchEnded          = Remotes.Get("MatchEnded")
local RoundIntroRemote    = Remotes.Get("RoundIntro")
local MoveRejected        = Remotes.Get("MoveRejected")
local SpaceGodOffer       = Remotes.Get("SpaceGodOffer")
local SpaceGodPick        = Remotes.Get("SpaceGodPick")
local BuyShop             = Remotes.Get("BuyShop")
local Refresh             = Remotes.Get("Refresh")
local BuyXP               = Remotes.Get("BuyXP")
local ToggleShopLock      = Remotes.Get("ToggleShopLock")

local hud         = UI.MountHUD()
local traits      = UI.MountTraits()
local leaderboard = UI.MountLeaderboard()
local itemBench   = UI.MountItemBench()
local statsPanel  = UI.MountStatsPanel()
local carousel    = UI.MountCarousel({
	onPick = function(pedestalIndex) CarouselPick:FireServer(pedestalIndex) end,
})
local augmentPicker = UI.MountAugmentPicker({
	onPick = function(augmentId) AugmentPick:FireServer(augmentId) end,
})
local matchEnd    = UI.MountMatchEnd()
local roundIntro  = UI.MountRoundIntro()
local moveToast   = UI.MountMoveToast()
local spaceGodPicker = UI.MountSpaceGodPicker({
	onPick = function(index) SpaceGodPick:FireServer(index) end,
})
local shop        = UI.MountShop({
	onBuy         = function(index) BuyShop:FireServer(index) end,
	onRefresh     = function() Refresh:FireServer() end,
	onBuyXP       = function() BuyXP:FireServer() end,
	onToggleLock  = function() ToggleShopLock:FireServer() end,
	onSellCarried = function() DragController.SellCarried() end,
})

-- Surface drag state into the shop UI so the bar turns into a SELL drop
-- target whenever a unit is in hand (planning or combat). Note: picking
-- up a unit no longer triggers the stats panel — the stats panel is now
-- driven exclusively by RIGHT-CLICK on a troop (TFT-style: LMB = drag,
-- RMB = inspect / walk).
DragController.SetDragChangedListener(function(info, _model)
	shop:SetDragState(info)
end)

-- RMB on a troop (own or enemy) → open the stats panel for it. RMB on
-- empty walkable ground → walk. Both flows are owned by PlayerWalk so
-- there's exactly one RMB handler.
PlayerWalk.SetUnitClickListener(function(model)
	statsPanel:ShowForModel(model)
end)

-- Click on empty space when nothing is in hand → close the panel.
DragController.SetEmptyClickListener(function()
	statsPanel:Hide()
end)

local selfSlot

-- Track phase end time so the timer can tick locally between snapshots.
local phaseEndsAt = 0
local currentPhase = "planning"

SlotAssigned.OnClientEvent:Connect(function(payload)
	CameraController.LockToBoard(payload.boardCFrame)
	DebugCamera.Init(payload.boardCFrame)
	DragController.Init(payload.boardCFrame)
	PlayerWalk.Init(payload.index)
	-- DebugCamera grabs RMB when its free-fly mode is on; PlayerWalk should
	-- yield to it in that state so RMB still does "look around" for devs.
	if DebugCamera.IsEnabled then
		PlayerWalk.SetSuppressor(DebugCamera.IsEnabled)
	end

	local p = payload.boardCFrame.Position
	print(("[Arena] Assigned slot %d — board origin (%.1f, %.1f, %.1f)"):format(
		payload.index, p.X, p.Y, p.Z))
	print("[DebugCam] press F to toggle free-fly · P to print pose")
	selfSlot = payload.index
	hud:Update({
		slot = payload.index,
		playerName = Players.LocalPlayer.DisplayName,
	})
	leaderboard:Update({ selfSlot = payload.index })
end)

LeaderboardChanged.OnClientEvent:Connect(function(snapshot)
	leaderboard:Update({ snapshot = snapshot, selfSlot = selfSlot })
end)

CarouselOffer.OnClientEvent:Connect(function(payload)
	if not payload then return end
	if payload.phase == "open" then
		carousel:Show(payload)
	elseif payload.phase == "update" then
		carousel:Update(payload)
	elseif payload.phase == "close" then
		carousel:Close()
	end
end)

AugmentOffer.OnClientEvent:Connect(function(payload)
	if not payload then return end
	if payload.phase == "open" then
		augmentPicker:Show(payload)
	elseif payload.phase == "close" then
		augmentPicker:MarkPicked(payload.pickedId)
	end
end)

MatchEnded.OnClientEvent:Connect(function(payload)
	matchEnd:Show(payload, selfSlot)
end)

RoundIntroRemote.OnClientEvent:Connect(function(payload)
	roundIntro:Show(payload)
end)

MoveRejected.OnClientEvent:Connect(function(payload)
	moveToast:Show(payload)
	-- Snap the unit back. Server's PlaceVisual is a no-op when the
	-- server-side CFrame is unchanged (rejects don't move the unit), so
	-- the client must undo its own predicted PivotTo.
	DragController.HandleMoveReject(payload)
end)

SpaceGodOffer.OnClientEvent:Connect(function(payload)
	if not payload then return end
	if payload.phase == "open" then
		spaceGodPicker:Show(payload)
	elseif payload.phase == "close" then
		spaceGodPicker:MarkPicked(payload.pickedIndex)
	end
end)

StateChanged.OnClientEvent:Connect(function(state)
	local xpNeed = ShopConfig.XpToNext[state.level] or 0
	phaseEndsAt = state.phaseEndsAt or 0
	currentPhase = state.phase or currentPhase

	-- Mirror level + board-count to DragController so it can predict the
	-- server's team_cap check and tint over-cap tiles red mid-drag.
	local boardCount = 0
	if state.board then
		for _, slot in pairs(state.board) do
			if slot then boardCount = boardCount + 1 end
		end
	end
	DragController.SetTeamState(state.level or 1, boardCount)

	hud:Update({
		health  = state.health,
		stage   = state.stage,
		round   = state.round,
		phase   = state.phase,
		timer   = math.max(0, math.ceil(phaseEndsAt - workspace:GetServerTimeNow())),
		boardCount = boardCount,
		level      = state.level,
	})
	shop:Update({
		shop       = state.shop,
		gold       = state.gold,
		level      = state.level,
		xp         = state.xp,
		xpNeed     = xpNeed,
		shopLocked = state.shopLocked,
		board      = state.board,
		bench      = state.bench,
	})
	traits:Update({ board = state.board })
	itemBench:Update({ itemBench = state.itemBench, phase = state.phase })
end)

-- Local timer tick (UI smoothness): refreshes HUD timer every frame without
-- another server round-trip. Uses GetServerTimeNow so it stays in sync with
-- the server's os.clock reference.
RunService.RenderStepped:Connect(function()
	if phaseEndsAt <= 0 then return end
	hud:Update({
		timer = math.max(0, math.ceil(phaseEndsAt - workspace:GetServerTimeNow())),
		phase = currentPhase,
	})
end)
