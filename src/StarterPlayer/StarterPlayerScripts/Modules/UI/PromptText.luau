-- Per-viewer ActionText override for ProximityPrompts that have an OwnerId
-- attribute. Used so the brainrot pickup prompt on each plot stand reads
-- "Pick Up" to the owner and "Steal" to everyone else — the server side
-- creates a single prompt with a default text; we just rewrite it locally
-- when the prompt is about to be shown.
--
-- ActionText writes from the client are local-only, so each player gets
-- their own correct label without confusing the others.

local Players = game:GetService("Players")
local ProximityPromptService = game:GetService("ProximityPromptService")
local MarketplaceService = game:GetService("MarketplaceService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Remotes = require(ReplicatedStorage.Shared.Remotes)

local PromptText = {}

local localPlayer = Players.LocalPlayer

function PromptText.Init() end

function PromptText.Start()
	-- Per-viewer prompt customization based on PromptKind + OwnerId attribute.
	ProximityPromptService.PromptShown:Connect(function(prompt)
		local kind = prompt:GetAttribute("PromptKind")
		if not kind then return end

		local ownerId = prompt:GetAttribute("OwnerId")
		local isOwner = (ownerId == localPlayer.UserId)

		if kind == "PlotStand" then
			-- Pickup/steal prompt on a placed brainrot. Both can see it,
			-- text differs.
			if isOwner then
				prompt.ActionText = "Pick Up"
				prompt.HoldDuration = 0
			else
				prompt.ActionText = "Steal"
				prompt.HoldDuration = 1.5
			end
		elseif kind == "PlotStandPlace" then
			-- Only the plot owner should see the "Place" prompt.
			if not isOwner then
				prompt.Enabled = false
			end
		elseif kind == "PlayerHeldSteal" then
			-- Steal-from-hand prompt on another player's torso. Hidden for
			-- the target themselves; non-targets see "Steal Brainrot".
			if isOwner then
				prompt.Enabled = false
			else
				prompt.ActionText = "Steal Brainrot"
				prompt.HoldDuration = 1.5
			end
		end
	end)

	-- Server tells us to open the Robux purchase prompt for a tier whenever
	-- the player triggers a non-owner steal. The actual purchase + grant
	-- runs through ProductHandler → StealBrainrot.Execute on receipt.
	Remotes.OpenStealPrompt.OnClientEvent:Connect(function(productId)
		print("[PromptText] OpenStealPrompt productId=", productId)
		MarketplaceService:PromptProductPurchase(localPlayer, productId)
	end)
end

return PromptText
