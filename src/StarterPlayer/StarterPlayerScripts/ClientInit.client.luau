--@title: ServerInit
--@author: Catalizn9
--@date: 04/22/26
--[[@description:
    Client entry point. Hands Controllers to the ModuleLoader, which requires each
    child then runs :Init() on all, then :Start() on all. Add a controller by
    dropping a ModuleScript under Controllers with :Init()/:Start().
]]

local StarterPlayer = game:GetService("StarterPlayer")

if script.Parent == StarterPlayer.StarterPlayerScripts then
	return
end

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local ModuleLoader = require(ReplicatedStorage.ModuleLoader)

ModuleLoader.Start(script.Parent.Controllers)