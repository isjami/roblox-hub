return function(ctx)
	local Window = ctx.Window
	local player = ctx.player
	local RunService = game:GetService("RunService")
	
	-- Configuration
	local CONFIG = {
		COOLDOWN = 0.5,
		OFFSET_Y = 4,
		HOTKEY = Enum.KeyCode.RightShift
	}
	
	-- State
	local isEnabled = false
	local lastTeleportTime = 0
	local heartbeatConn = nil
	
	local Tab = Window:Tab({ Title = "Autofarm", Icon = "repeat" })
	
	-- Use the Hub's optimized finish detection instead of GetDescendants spam
	local function getNextTarget()
		return ctx.getFinishTarget()
	end
	
	local function doTeleport()
		local now = tick()
		if now - lastTeleportTime < CONFIG.COOLDOWN then return end
		
		local target = getNextTarget()
		local char = player.Character
		if not target or not char then return end
		
		local cf = target:IsA("BasePart") and target.CFrame 
			or (target:IsA("Model") and target:GetPivot())
			
		if cf then
			char:PivotTo(cf + Vector3.new(0, CONFIG.OFFSET_Y, 0))
			lastTeleportTime = now
		end
	end
	
	-- Toggle Logic
	local function setEnabled(state)
		isEnabled = state
		if isEnabled and not heartbeatConn then
			heartbeatConn = RunService.Heartbeat:Connect(doTeleport)
		elseif not isEnabled and heartbeatConn then
			heartbeatConn:Disconnect()
			heartbeatConn = nil
		end
	end
	
	-- UI Elements
	Tab:Toggle({
		Title = "Auto Teleport",
		Desc = "Automatically move to next finish point",
		Value = false,
		Callback = setEnabled
	})
	
	Tab:Keybind({
		Title = "Toggle Hotkey",
		Default = CONFIG.HOTKEY,
		Callback = function(key)
			CONFIG.HOTKEY = key
		end,
		OnPressed = function()
			setEnabled(not isEnabled)
		end
	})
	
	Tab:Button({
		Title = "Teleport Once",
		Desc = "Single teleport to current finish",
		Callback = doTeleport
	})
	
	-- Cleanup on unload
	ctx.Cleanup = function()
		if heartbeatConn then heartbeatConn:Disconnect() end
	end
end
