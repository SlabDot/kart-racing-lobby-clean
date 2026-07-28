--@title: spr
--[[@description:
	Re-export of the vendored spr, which now lives beside the Tweener that wraps it
	(ReplicatedStorage.Scripts.Tweener.Spring). Kept under this name so the existing
	`Import("spr")` / require("spr") call sites keep working unchanged.

	A re-export rather than a second copy on purpose: spr holds its springs in a module-level state
	table driven by one RenderStepped loop, so two copies would each animate the same property from
	their own state and fight. New motion goes through UIAnim, or Tweener directly.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Scripts = ReplicatedStorage:WaitForChild("Scripts")
return require(Scripts:WaitForChild("Tweener"):WaitForChild("Spring"))
