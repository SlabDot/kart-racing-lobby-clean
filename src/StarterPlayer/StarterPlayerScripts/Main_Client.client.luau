-- Services
local Players = game:GetService("Players")

-- StarterPlayerScripts
local StarterPlayerScripts = script.Parent

-- Shop Handlers
local NameTag_Shop_Handler = require(StarterPlayerScripts.Shop_Handlers.NameTag_Shop_Handler)
local NameTagModels_Handler = require(StarterPlayerScripts.Shop_Handlers.NameTagModels_Handler)
local ChairEquipModels_Handler = require(StarterPlayerScripts.Shop_Handlers.ChairEquipModels_Handler)
local ChairShopModel_Handler = require(StarterPlayerScripts.Shop_Handlers.ChairShopModel_Handler)
local ChairShopRotation_Handler = require(StarterPlayerScripts.Shop_Handlers.ChairShopRotation_Handler)

-- Gui Handlers
local OverheadGui_Handler = require(StarterPlayerScripts.Gui_Handlers.OverheadGui_Handler)
local StatsDisplayGui_Handler = require(StarterPlayerScripts.Gui_Handlers.StatsDisplayGui_Handler)
local ServerMessageGui_Handler = require(StarterPlayerScripts.Gui_Handlers.ServerMessageGui_Handler)
local GuideArrows_Handler = require(StarterPlayerScripts.Gui_Handlers.GuideArrows_Handler)
local BounceCheckGui_Handler = require(StarterPlayerScripts.Gui_Handlers.BounceCheckGui_Handler)
local StarterQuestGui_Handler = require(StarterPlayerScripts.Gui_Handlers.StarterQuestGui_Handler)
local ServerDeveloperProductsGui_Handler = require(StarterPlayerScripts.Gui_Handlers.ServerDeveloperProductsGui_Handler)
local DailyQuestGui_Handler = require(StarterPlayerScripts.Gui_Handlers.DailyQuestGui_Handler)
local CollectionNotificationGui_Handler = require(StarterPlayerScripts.Gui_Handlers.CollectionNotificationGui_Handler)
local IndexGui_Handler = require(StarterPlayerScripts.Gui_Handlers.IndexGui_Handler)
local LeftHudGui = require(StarterPlayerScripts.Gui_Handlers.LeftHudGui_Handler)
local GlobalButtonTweens_Handler = require(StarterPlayerScripts.Gui_Handlers.GlobalButtonTweens_Handler)

-- Handlers
local JoinGroupReward_Handler = require(StarterPlayerScripts.Handlers.JoinGroupReward_Handler)
local FavoriteReward_Handler = require(StarterPlayerScripts.Handlers.FavoriteReward_Handler)
local CommunicationServerSign_Handler = require(StarterPlayerScripts.Handlers.CommunicationServerSign_Handler)
local FollowEventReward_Handler = require(StarterPlayerScripts.Handlers.FollowEventReward_Handler)
local GoldGameTable_Wall_Handler = require(StarterPlayerScripts.Handlers.GoldGameTable_Wall_Handler)
local QuickPlay_Handler = require(StarterPlayerScripts.Handlers.QuickPlay_Handler)
local DailyQuestCountDownSign_Handler = require(StarterPlayerScripts.Handlers.DailyQuestCountDownSign_Handler)
local ChairShopRotationCountDownSign_Handler = require(StarterPlayerScripts.Handlers.ChairShopRotationCountDownSign_Handler)

-- Event Handlers
local EventCountDownSign_Handler = require(StarterPlayerScripts.Event_Handlers.EventCountDownSign_Handler)
local EventSpinnerGui_Handler = require(StarterPlayerScripts.Event_Handlers.EventSpinnerGui_Handler)
local Event_Handler = require(StarterPlayerScripts.Event_Handlers.Event_Handler)
local EventSpinnerWheel_Handler = require(StarterPlayerScripts.Event_Handlers.EventSpinnerWheel_Handler)
local EventServerJackpotRewardSign_Handler = require(StarterPlayerScripts.Event_Handlers.EventServerJackpotRewardSign_Handler)

-- Game
local GameTablesManager_Client = require(StarterPlayerScripts.GameTablesManager_Client)
local PlayerStateManager = require(StarterPlayerScripts.PlayerStateManager)
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Shop Handlers
-- NameTag_Shop_Handler.Initialize()
NameTagModels_Handler.Initialize()
ChairEquipModels_Handler.Initialize()
ChairShopModel_Handler.Initialize()
ChairShopRotation_Handler.Initialize()

-- Gui Handlers
OverheadGui_Handler.Initialize()
StatsDisplayGui_Handler.Initialize()
ServerMessageGui_Handler.Initialize()
GuideArrows_Handler.Initialize()
BounceCheckGui_Handler.Initialize()
StarterQuestGui_Handler.Initialize()
ServerDeveloperProductsGui_Handler.Initialize()
DailyQuestGui_Handler.Initialize()
CollectionNotificationGui_Handler.Initialize()
IndexGui_Handler.Initialize()
LeftHudGui.Initialize()
GlobalButtonTweens_Handler.Initialize()

-- Handlers
JoinGroupReward_Handler.Initialize()
FavoriteReward_Handler.Initialize()
CommunicationServerSign_Handler.Initialize()
FollowEventReward_Handler.Initialize()
GoldGameTable_Wall_Handler.Initialize()
QuickPlay_Handler.Initialize()
DailyQuestCountDownSign_Handler.Initialize()
ChairShopRotationCountDownSign_Handler.Initialize()

-- Event Handlers
EventCountDownSign_Handler.Initialize()
EventSpinnerGui_Handler.Initialize()
Event_Handler.Initialize()
EventSpinnerWheel_Handler.Initialize()
EventServerJackpotRewardSign_Handler.Initialize()

-- Game Handlers
GameTablesManager_Client:Initialize()
local LocalPlayerStateManager = PlayerStateManager.new()
