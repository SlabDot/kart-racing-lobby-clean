-- CombatStatsPanel is superseded by CombatStats.lua.
-- This stub exists only to prevent require() errors during the transition.
local Framework = script.Parent.Parent:WaitForChild("Framework")
local Component = require(Framework:WaitForChild("Component"))
local Stub = Component.extend("CombatStatsPanel")
Component.bindNew(Stub)

Stub.Transitions = { enter = "Fade", exit = "Fade" }
function Stub:Render()
    local e = require(Framework:WaitForChild("Create"))
    return e("ScreenGui", { Name = "CombatStatsPanelStub", ResetOnSpawn = false, Enabled = false })
end
return Stub
