return function(ctx)
    local Window = ctx.Window
    local player = ctx.player
    local RunService = game:GetService("RunService")
    
    -- Config
    local COOLDOWN = 0.3 -- Seconds between teleports
    local OFFSET = Vector3.new(0, 4, 0)
    
    -- State
    local isEnabled = false
    local lastTpTime = 0
    local loopConnection = nil
    
    -- Create Tab
    local Tab = Window:Tab({ Title = "Autofarm", Icon = "repeat" })
    
    -- Logic Function
    local function doTeleport()
        local now = tick()
        if now - lastTpTime < COOLDOWN then return end
        
        local target = ctx.getFinishTarget()
        local char = player.Character
        if not target or not char then return end
        
        local root = char:FindFirstChild("HumanoidRootPart")
        if not root then return end
        
        -- Get CFrame safely
        local cf = nil
        if target:IsA("BasePart") then
            cf = target.CFrame
        elseif target:IsA("Model") then
            cf = target:GetPivot()
        end
        
        if cf then
            -- Use PivotTo for better compatibility than CFrame =
            char:PivotTo(cf + OFFSET)
            lastTpTime = now
        end
    end
    
    local function toggleFarm(state)
        isEnabled = state
        if isEnabled then
            if not loopConnection then
                loopConnection = RunService.Heartbeat:Connect(doTeleport)
            end
        else
            if loopConnection then
                loopConnection:Disconnect()
                loopConnection = nil
            end
        end
    end
    
    -- UI Elements (Ordered logically)
    
    -- 1. Main Toggle
    Tab:Toggle({
        Title = "Auto Teleport",
        Desc = "Automatically loops to the next stage",
        Value = false,
        Callback = function(val)
            toggleFarm(val)
        end
    })
    
    -- 2. Manual Action
    Tab:Button({
        Title = "Teleport Once",
        Desc = "Skip current stage immediately",
        Callback = function()
            doTeleport()
        end
    })
    
    -- 3. Info / Spacer
    Tab:Paragraph({
        Title = "Note",
        Desc = "Use the 'Settings' tab to change the UI Toggle key."
    })

    -- Cleanup if script reloads
    ctx.Cleanup = function()
        if loopConnection then loopConnection:Disconnect() end
    end
end
