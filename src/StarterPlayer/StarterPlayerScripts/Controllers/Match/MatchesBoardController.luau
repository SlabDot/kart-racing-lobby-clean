--!strict
--@title: MatchesBoardController
--[[@description:
	Makes the world match-list surfaces interactive: every Spectate panel in the lobby plus the
	"Matches" leaderboard board, both painted by LeaderboardService.

	  * A match row -> watches that match (the row carries a `MatchId` stamped by LeaderboardService,
	    whichever of the two authored layouts the surface is wearing).
	  * Anywhere else on the panel -> browses, because walking up to a Spectate panel and pressing it
	    is a request to watch SOMETHING.

	Input is the SurfaceGui's own, exactly as the leaderboard board takes it: a world SurfaceGui's
	buttons behave the way they do on screen as soon as the part is queryable, so a transparent hit
	target per row is the whole mechanism. That replaced a hand-rolled click raycast which mapped the
	hit into the part's local frame and searched rows by pixel band -- it could not see ZIndex or
	clipping, was only correct while the surface's Face and PixelsPerStud agreed with its arithmetic,
	and swept the whole workspace behind a cooldown on the click path.

	Rows are server-painted and destroyed on every repaint, so they bind as they arrive rather than
	once at startup. Client-only; no surfaces in this place (a match server) = nothing to bind. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Controllers = script:FindFirstAncestor("Controllers")
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local Loop = require(Controllers:WaitForChild("Shared"):WaitForChild("Loop"))
local UiSound = require(Controllers:WaitForChild("Shared"):WaitForChild("UiSound"))
local WorldPanelInput = require(Controllers:WaitForChild("Shared"):WaitForChild("WorldPanelInput"))
local MatchSpectate = require(script.Parent:WaitForChild("MatchSpectateController"))
local Config = require(ReplicatedStorage.Config.LeaderboardConfig)

local MatchesBoardController = {}

local SPECTATE_GUI = "Spectate Display"
local USE_HOVER = 1.08
local PRESS_GAP = 0.3

-- Nodes wearing a hover pose, each with the call that takes it off. A hover here can end without
-- MouseLeave twice over: a repaint destroys the row under the cursor, and a menu opening drops the
-- whole surface's input. Either way the pose would stick for the rest of the session.
-- Weak keys: a panel that streams out mid-hover never fires MouseLeave, so a strong table kept the
-- dead GuiObject and its closure alive for the session, once per stream-out.
local hoverPosed: { [GuiObject]: () -> () } = (setmetatable({}, { __mode = "k" }) :: any)

-- The row's clock is a DEADLINE (server time), so the count down runs here rather than as a label the
-- server repaints every second onto a world surface.
local clockLists: { [Instance]: boolean } = {}

local function releaseHover()
	for node, release in hoverPosed do
		if node.Parent then
			release()
		end
	end
	table.clear(hoverPosed)
end

local function trackHover(hit: GuiButton, node: GuiObject, pose: (boolean) -> ()): { RBXScriptConnection }
	local enter = hit.MouseEnter:Connect(function()
		hoverPosed[node] = function()
			pose(false)
		end
		pose(true)
	end)
	local leave = hit.MouseLeave:Connect(function()
		hoverPosed[node] = nil
		pose(false)
	end)
	return { enter, leave }
end

-- The authored art has no press targets, so each one gets a transparent button on top. Above its
-- siblings (a slot ships a texture, a stroke and a gradient) so nothing can eat the press.
local function hitTarget(parent: Instance, name: string, zIndex: number): TextButton
	local existing = parent:FindFirstChild(name)
	if existing and existing:IsA("TextButton") then
		return existing
	end
	local hit = Instance.new("TextButton")
	hit.Name = name
	hit.Size = UDim2.fromScale(1, 1)
	hit.BackgroundTransparency = 1
	hit.Text = ""
	hit.ZIndex = zIndex
	hit.Active = true
	hit.Parent = parent
	return hit
end

-- Bound for ANY row, with the identity read at PRESS time rather than here: a row arrives by
-- replication and there is no guarantee its attributes land in the same frame as the instance, so a
-- bind gated on MatchId would leave rows that missed the check dead forever. A row with no id is the
-- "no matches running" slot, and falling through to the browse list is what that slot is inviting.
local function bindRow(row: GuiObject, template: GuiObject?)
	if row == template or not row:IsA("Frame") or row:FindFirstChild("RowHit") then
		return
	end
	local hit = hitTarget(row, "RowHit", 50)
	local conns: { RBXScriptConnection } = {}
	local disposers: { () -> () } = {}

	-- The slot art ships its own UseButton, so the hover lives on THAT rather than on the row: the
	-- slot is a white fill under a gradient over a texture, and tinting it fights both. Rows from the
	-- board layout have no button and simply don't pose.
	local use = row:FindFirstChild("UseButton", true)
	if use and use:IsA("GuiObject") then
		table.insert(disposers, UIAnim.bindButton(hit, { hover = USE_HOVER, target = use }))
		for _, c in trackHover(hit, use, function(on)
			if not on then
				UIAnim.scaleTo(use, 1)
			end
		end) do
			table.insert(conns, c)
		end
	end

	local lastFire = 0
	table.insert(conns, hit.Activated:Connect(function()
		-- Belt and braces with the CanQuery drop: a press already in flight when a menu opened still
		-- lands, and spectating from behind a screen you can't see the panel through is nonsense.
		if WorldPanelInput.blocked() or os.clock() - lastFire < PRESS_GAP then
			return
		end
		lastFire = os.clock()
		UiSound.play(UiSound.OPEN, 0.5)
		local id = row:GetAttribute("MatchId")
		if typeof(id) == "string" then
			MatchSpectate.WatchMatch(id :: string)
		else
			MatchSpectate.WatchAny()
		end
	end))

	-- A repaint DESTROYS the row on the SERVER, but that replicates as "parent = nil" -- the client
	-- never calls Destroy, so these connections stay live, and a live connection is a GC root that
	-- keeps the dead row and everything its closures captured. Once per row per repaint, forever.
	local gone: RBXScriptConnection
	gone = row.AncestryChanged:Connect(function()
		if row:IsDescendantOf(game) then
			return
		end
		gone:Disconnect()
		for _, c in conns do
			c:Disconnect()
		end
		for _, dispose in disposers do
			dispose()
		end
	end)
end

-- Under Sibling ZIndex a lower-ZIndex sibling sits behind the row list's whole branch, so this only
-- ever catches what the rows didn't.
local function bindPanel(gui: SurfaceGui)
	local hit = hitTarget(gui, "PanelHit", 0)
	hit.Activated:Connect(function()
		if WorldPanelInput.blocked() then
			return
		end
		UiSound.play(UiSound.OPEN, 0.5)
		MatchSpectate.WatchAny()
	end)
end

-- The two authored layouts, resolved the way the server resolves them to paint into: the Spectate
-- panel's DisplayHolder (whose UserSlot template stays parented in the holder, so it must never be
-- bound; rows go in the `Rows` scroller LeaderboardService builds there) or the board's Holder/Body/Rows.
-- No scroller yet means the panel has not been painted once — nil, so the sweep comes back for it.
local function listOf(gui: SurfaceGui): (Instance?, GuiObject?)
	local holder = gui:FindFirstChild("DisplayHolder")
	local slot = holder and holder:FindFirstChild("UserSlot")
	if holder and slot and slot:IsA("Frame") then
		return holder:FindFirstChild("Rows"), slot
	end
	local body = gui:FindFirstChild("Body", true)
	return body and body:FindFirstChild("Rows"), nil
end

local bound: { [SurfaceGui]: boolean } = {}

-- Each surface disowns itself when its part leaves, so the sweep below picks up the replacement.
-- Doing it here rather than after a sweep is what keeps one connection per bind: re-arming from the
-- sweep would re-connect every surface that was still bound, once per panel that ever streamed out.
local function bindSurface(part: BasePart, gui: SurfaceGui)
	local list, template = listOf(gui)
	if not list or bound[gui] then
		return
	end
	bound[gui] = true
	local conn: RBXScriptConnection
	local added: RBXScriptConnection? = nil
	conn = part.AncestryChanged:Connect(function()
		if not part:IsDescendantOf(Workspace) then
			conn:Disconnect()
			if added then
				added:Disconnect()
			end
			bound[gui] = nil
		end
	end)

	-- Ownership of CanQuery passes to WorldPanelInput, which drops it while a lobby menu is open.
	-- Local-only either way -- the saved place property is left alone.
	WorldPanelInput.register(part, releaseHover)
	bindPanel(gui)
	-- An Active layout frame absorbs the presses meant for the panel behind it, which would make the
	-- gaps between slots dead. The leaderboard's own list ships Active=false; these two don't. The
	-- scroller is the exception: it has to keep input to be draggable/scrollable at all.
	local frame = if list:IsA("GuiObject") then list :: GuiObject else nil
	if frame and not frame:IsA("ScrollingFrame") then
		frame.Active = false
	end
	clockLists[list] = true

	for _, child in list:GetChildren() do
		if child:IsA("GuiObject") then
			bindRow(child, template)
		end
	end
	-- Dropped with the part above: a surface that streams out leaves this connected to a list that is
	-- no longer in the DataModel, pinning it and the template once per stream-out.
	added = list.ChildAdded:Connect(function(child)
		if child:IsA("GuiObject") then
			bindRow(child, template)
		end
	end)
end

local function clockText(endsAt: number): string
	local left = math.max(0, math.floor(endsAt - workspace:GetServerTimeNow() + 0.5))
	return string.format("%d:%02d", left // 60, left % 60)
end

local function tickClocks()
	for list in clockLists do
		if not list:IsDescendantOf(Workspace) then
			clockLists[list] = nil
			continue
		end
		for _, row in list:GetChildren() do
			local endsAt = row:GetAttribute("RaceEndsAt")
			if typeof(endsAt) ~= "number" then
				continue
			end
			local label = row:FindFirstChild("Round", true) or row:FindFirstChild("MatchId", true)
			if label and label:IsA("TextLabel") then
				label.Text = clockText(endsAt :: number)
			end
		end
	end
end

local function sweep()
	local lb = Workspace:FindFirstChild("Leaderboards", true)
	local model = lb and lb:FindFirstChild(Config.MatchesBoardModel)
	local boardGui = model and model:FindFirstChild("MatchesDisplay", true)
	if boardGui and boardGui:IsA("SurfaceGui") and boardGui.Parent and boardGui.Parent:IsA("BasePart") then
		bindSurface(boardGui.Parent :: BasePart, boardGui)
	end
	-- Found by the authored SurfaceGui's name rather than by folder, so a panel works wherever it is
	-- parented -- the same rule LeaderboardService paints them by.
	for _, d in Workspace:GetDescendants() do
		if d:IsA("SurfaceGui") and d.Name == SPECTATE_GUI and d.Parent and d.Parent:IsA("BasePart") then
			bindSurface(d.Parent :: BasePart, d)
		end
	end
end

function MatchesBoardController:Init() end

-- The panels STREAM: they arrive after the client boots, and walking far enough away replaces them
-- with new instances on return -- which would leave the hit targets on a dead part and the panel
-- silently inert for the rest of the session. So the sweep never stops; it only slows down, because
-- "everything is bound" is not a state this can observe (a panel that has not streamed in yet is
-- indistinguishable from one that does not exist in this place).
local FAST_POLL, FAST_TICKS, SLOW_POLL = 1, 30, 10

function MatchesBoardController:Start()
	-- Gated on there being a board registered at all: the panels STREAM, so most sessions spend most of
	-- their time with nothing to count down.
	Loop.every(0.25, tickClocks, {
		active = function()
			return next(clockLists) ~= nil
		end,
	})
	task.spawn(function()
		local ticks = 0
		while true do
			sweep()
			ticks += 1
			task.wait(if ticks < FAST_TICKS then FAST_POLL else SLOW_POLL)
		end
	end)
end

return MatchesBoardController
