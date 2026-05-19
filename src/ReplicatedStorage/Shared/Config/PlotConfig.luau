local PlotConfig = {}

PlotConfig.MaxStandsPerPlot = 20
PlotConfig.DropZoneWidth = 200
PlotConfig.DropZoneDepth = 200
PlotConfig.StageCount = 10
PlotConfig.StartZ = 472.138
PlotConfig.StageStepZ = 200
PlotConfig.SpawnXY = Vector3.new(16.022, 29, 0)

function PlotConfig.GetStageCenter(stage)
	return Vector3.new(
		PlotConfig.SpawnXY.X,
		PlotConfig.SpawnXY.Y,
		PlotConfig.StartZ + (stage - 1) * PlotConfig.StageStepZ
	)
end

return PlotConfig
