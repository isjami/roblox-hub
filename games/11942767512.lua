return function(ctx)
    local Window = ctx.Window
    local player = ctx.player
    local RunService = game:GetService("RunService")
    
    -- Config
    local COOLDOWN = 0.3 
    local OFFSET = Vector3.new(0, 4, 0)
    
    -- State
    local isEnabled = false
    local lastTpTime = 0
    local loopConnection = nil
    
    -- Create Tab
    local Tab = Window:Tab({ Title = "Shrink Obby", Icon = "zap" })
    
    -- Logic Function
    local function doTeleport()
        local now = tick()
        if now - lastTpTime < COOLDOWN then return end
        
        local target = ctx.getFinishTarget()
        local char = player.Character
        if not target or not char then return end
        
        -- Get CFrame safely
        local cf = nil
        if target:IsA("BasePart") then
            cf = target.CFrame
        elseif target:IsA("Model") then
            cf = target:GetPivot()
        end
        
        if cf then
            char:PivotTo(cf + OFFSET)
            lastTpTime = now
        end
    end
    
    local function toggleFarm(state)
        isEnabled = state
        if isEnabled then
            -- Disconnect old one just in case
            if loopConnection then loopConnection:Disconnect() end
            -- Start new loop
            loopConnection = RunService.Heartbeat:Connect(doTeleport)
        else
            if loopConnection then
                loopConnection:Disconnect()
                loopConnection = nil
            end
        end
    end
    
    -- UI Elements
    
    -- 1. Main Toggle (FIXED)
    Tab:Toggle({
        Title = "Auto Teleport",
        Desc = "Loops to the next stage automatically",
        Default = false, -- Use Default instead of Value for WindUI
        Callback = function(val)
            -- Wrap in task.spawn to prevent UI freeze if logic hangs
            task.spawn(function()
                toggleFarm(val)
            end)
        end
    })
    
    -- 2. Manual Action
    Tab:Button({
        Title = "Teleport Once",
        Desc = "Skip current stage immediately",
        Callback = function()
            task.spawn(doTeleport)
        end
    })

    -- Cleanup
    ctx.Cleanup = function()
        if loopConnection then loopConnection:Disconnect() end
    end
end
