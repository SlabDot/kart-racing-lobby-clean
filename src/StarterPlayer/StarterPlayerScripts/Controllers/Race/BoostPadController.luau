--@title: BoostPadController
--[[@description:
	Draws boost pads only for players who can actually use one. Pads are a ranked feature, and
	arenas are SHARED -- one Underwater clone serves every match that voted for it -- so a casual
	racer is driving over instances a ranked match owns. The server keeps them from paying out (the
	BoostPads kart attribute, read by the sim); this keeps the whole model off screen, so a casual
	racer is not looking at a pad that does nothing.

	Local-only: every write here is to a property the server never touches on static map art, so
	nothing can reach another player's view.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local MatchLayer = require(Shared.MatchLayer)
local MatchScene = require(Shared.MatchScene)
local BoostPadConfig = require(ReplicatedStorage.Config.BoostPadConfig)

local player = Players.LocalPlayer

local BoostPadController = {}

-- Rebound whenever the layer changes: either the scene we belong to (waiting on its Mode) or, while
-- that scene has not replicated yet, the Matches folder that will hold it.
local sceneConn: RBXScriptConnection? = nil
-- Pads we have hooked for late-arriving descendants, and what each part looked like before we hid it.
local hooked: { [Instance]: RBXScriptConnection } = {}
-- Weak-keyed: a pad part that streams out is destroyed, and its row has to go with it or a long
-- session accumulates one per stream cycle.
local original: { [Instance]: { transparency: number, castShadow: boolean } } =
	setmetatable({}, { __mode = "k" }) :: any
local showing = true

-- NOT LocalTransparencyModifier. It is the obvious tool and it does not hold here: a part that
-- streams back in comes with it reset, so a pad crossed twice reappears in pieces. Transparency is
-- a plain local write on art the server never re-sends, and it is the only one of the two that also
-- lets us kill CastShadow -- an invisible pad still lays a pad-shaped shadow across the road
-- otherwise, which is most of what "hidden" was failing to hide.
local function paintOne(d: Instance, show: boolean)
	if d:IsA("BasePart") then
		if not original[d] then
			original[d] = { transparency = d.Transparency, castShadow = d.CastShadow }
		end
		local was = original[d]
		d.Transparency = if show then was.transparency else 1
		d.CastShadow = if show then was.castShadow else false
	elseif d:IsA("Beam") or d:IsA("ParticleEmitter") or d:IsA("Trail") then
		(d :: any).Enabled = show
	end
end

local function paint(pad: Instance, show: boolean)
	for _, d in pad:GetDescendants() do
		paintOne(d, show)
	end
	-- The pad model arrives before the parts inside it do, so painting once on arrival paints a
	-- nearly empty model. Everything that lands later has to be caught as it lands.
	if not hooked[pad] then
		hooked[pad] = pad.DescendantAdded:Connect(function(d)
			paintOne(d, showing)
		end)
	end
end

-- Every pad in the world, not just this arena's: a pad belonging to some other arena is tens of
-- thousands of studs away and streamed out, so scoping the scan would cost a filter to save nothing.
local function repaint()
	showing = BoostPadConfig.activeForLayer(MatchLayer.viewLayer(player))
	-- An arena the server drops reaches us as Parent = nil with the tag still on, so the tag-removed
	-- signal never fires for its pads: this is the only place their rows come out. `original` is weak
	-- and heals itself; `hooked` holds a connection per pad and cannot.
	for pad, conn in hooked do
		if not pad.Parent then
			conn:Disconnect()
			hooked[pad] = nil
		end
	end
	for _, pad in CollectionService:GetTagged(BoostPadConfig.TAG) do
		if pad.Parent then
			paint(pad, showing)
		end
	end
end

-- A match stamps its scene's Mode, and the player's ViewMatchId can arrive before that scene has
-- replicated -- so on a layer change we either watch the scene we found or watch for it to show up.
local function rebind()
	if sceneConn then
		sceneConn:Disconnect()
		sceneConn = nil
	end
	local layer = MatchLayer.viewLayer(player)
	if layer == "" then
		return
	end
	local scene = MatchScene.scene(layer)
	if scene then
		sceneConn = scene:GetAttributeChangedSignal("Mode"):Connect(repaint)
		return
	end
	local root = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
	if root then
		sceneConn = root.ChildAdded:Connect(function(child)
			if child.Name == layer then
				rebind()
				repaint()
			end
		end)
	end
end

function BoostPadController:Init() end

function BoostPadController:Start()
	rebind()
	repaint()
	CollectionService:GetInstanceAddedSignal(BoostPadConfig.TAG):Connect(function(pad)
		paint(pad, showing)
	end)
	CollectionService:GetInstanceRemovedSignal(BoostPadConfig.TAG):Connect(function(pad)
		local conn = hooked[pad]
		if conn then
			conn:Disconnect()
			hooked[pad] = nil
		end
	end)
	player:GetAttributeChangedSignal(MatchLayer.VIEW_ATTR):Connect(function()
		rebind()
		repaint()
	end)
end

return BoostPadController
