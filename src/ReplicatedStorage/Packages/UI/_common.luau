--!nonstrict
-- UI/_common: one require for the bedrock every component needs. Eliminates
-- the 7-line preamble at the top of every component file.
--
-- Before (every component):
--   local RS = game:GetService("ReplicatedStorage")
--   local Packages = RS:WaitForChild("Packages")
--   local Theme  = require(Packages.UI.Theme)
--   local Core   = require(Packages.UI.Core)
--   local Motion = require(Packages.Motion)
--   local Signal = require(Packages.Signal)
--   local Maid   = require(Packages.Maid)
--
-- After:
--   local C = require(script.Parent.Parent._common)        -- from UI/<Group>/<X>.luau
--   local C = require(script.Parent._common)               -- from UI/<X>.luau
--   C.Theme.color("accent"); C.Motion.tween(...); C.UI.Frame{...}; C.Maid.new()
--
-- Foundations (Theme/Core/Layout/Scaler) must NOT require _common — they're
-- _common's transitive deps. Leaf components opt in.

local RS = game:GetService("ReplicatedStorage")
local Packages = RS:WaitForChild("Packages")

return {
	-- UI foundations
	Theme    = require(Packages.UI.Theme),
	UI       = require(Packages.UI.Core),     -- builders (Frame/Text/Button/Image/Corner/Stroke/...)
	Layout   = require(Packages.UI.Layout),
	-- Cross-package primitives
	Motion   = require(Packages.Motion),
	Signal   = require(Packages.Signal),
	Maid     = require(Packages.Maid),
	Promise  = require(Packages.Promise),
	Spring   = require(Packages.Spring),
	Platform = require(Packages.Platform),
	Format   = require(Packages.Format),
}
