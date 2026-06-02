--@title: ServerInit
--@author: wharkk
--@date: 04/22/26
--[[@description:
    Client entry point. Hands StarterPlayerScripts.Controllers to the
    ModuleLoader which requires every child, calls :Init() on each,
    then :Start() on each (two sequential phases).

    Add new controllers by dropping a ModuleScript under
    StarterPlayerScripts.Controllers, add :Init()/:Start() 
    and you're good to go!
]]

local StarterPlayer = game:GetService("StarterPlayer")

if script.Parent == StarterPlayer.StarterPlayerScripts then
	return
end

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local ModuleLoader = require(ReplicatedStorage.ModuleLoader)

ModuleLoader.Start(script.Parent.Controllers)