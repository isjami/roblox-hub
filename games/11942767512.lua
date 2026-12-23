return function(ctx)
	local Window = ctx.Window
	local player = ctx.player

	local Tab = Window:Tab({ Title = "Shrink Obby", Icon = "zap" })

	Tab:Button({
		Title = "Teleport to Finish",
		Desc = "Uses NextFinishHighlight.Adornee or Finishes.0",
		Callback = function()
			local target = ctx.getFinishTarget()
			local char = player.Character
			if not target or not char then return end

			local cf = target:IsA("BasePart") and target.CFrame or (target:IsA("Model") and target:GetPivot())
			if cf then
				char:PivotTo(cf + Vector3.new(0, 4, 0))
			end
		end,
	})
end
