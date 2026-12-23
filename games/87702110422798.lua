return function(ctx)
	local Window = ctx.Window
	local player = ctx.player
	local ReplicatedStorage = game:GetService("ReplicatedStorage")
	local Workspace = game:GetService("Workspace")
	
	local Remote = ReplicatedStorage:WaitForChild("NetworkEvents"):WaitForChild("RemoteEvent")
	
	local function Fire(...)
		task.spawn(function() pcall(function() Remote:FireServer(...) end) end)
	end
	
	local function getPetUUIDs()
		local uuids = {}
		local path = player:FindFirstChild("PlayerGui")
			and player.PlayerGui:FindFirstChild("Main")
			and player.PlayerGui.Main:FindFirstChild("PetsTracker")
			and player.PlayerGui.Main.PetsTracker:FindFirstChild("Holder")
		
		if path then
			for _, frame in ipairs(path:GetChildren()) do
				if frame:IsA("Frame") or frame:IsA("TextButton") then
					table.insert(uuids, frame.Name)
				end
			end
		end
		return uuids
	end
	
	local function getMyPlotBaseplate()
		local plots = Workspace:FindFirstChild("Plots")
		if not plots then return nil end
		for _, plot in ipairs(plots:GetChildren()) do
			if plot:IsA("Model") then
				local data = plot:FindFirstChild("Data")
				local owner = data and data:FindFirstChild("Owner")
				if owner and owner:IsA("StringValue") and owner.Value == player.Name then
					return plot:FindFirstChild("Baseplate")
				end
			end
		end
		return nil
	end
	
	local MainTab = Window:Tab({ Title = "Main", Icon = "sparkles" })
	local PetsTab = Window:Tab({ Title = "Pets", Icon = "heart" })
	local UpgradesTab = Window:Tab({ Title = "Upgrades", Icon = "trending-up" })
	
	-- MAIN
	local autoRoll, autoBuy = false, false
	
	MainTab:Toggle({ Title = "Auto Roll", Default = false, Callback = function(v) autoRoll = v if v then task.spawn(function() while autoRoll and task.wait(0.1) do Fire("BabyButtonPress") end end) end end })
	MainTab:Toggle({ Title = "Auto Buy", Default = false, Callback = function(v) autoBuy = v if v then task.spawn(function() while autoBuy and task.wait(0.5) do Fire("BuyBaby") end end) end end })
	MainTab:Button({ Title = "Claim Speed Bolt", Callback = function() Fire("ClaimSpeedBolt") end })

	-- PETS
	PetsTab:Button({ Title = "Feed All", Callback = function() for _, id in ipairs(getPetUUIDs()) do Fire("FeedPet", id) end end })
	PetsTab:Button({ Title = "Evolve All", Callback = function() for _, id in ipairs(getPetUUIDs()) do Fire("EvolvePet", id) end end })
	PetsTab:Button({ 
		Title = "Place All", 
		Callback = function() 
			local ids = getPetUUIDs()
			local bp = getMyPlotBaseplate()
			local pos = bp and bp.CFrame.Position or Vector3.new(98.42, 36837.07, 157.00)
			for _, id in ipairs(ids) do Fire("PlacePet", id, pos + Vector3.new(math.random(-5,5), 3, math.random(-5,5))) task.wait(0.1) end
		end 
	})
	
	local autoFeed, autoEvolve = false, false
	PetsTab:Toggle({ Title = "Auto Feed", Default = false, Callback = function(v) autoFeed = v if v then task.spawn(function() while autoFeed and task.wait(2) do for _, id in ipairs(getPetUUIDs()) do Fire("FeedPet", id) end end end) end end })
	PetsTab:Toggle({ Title = "Auto Evolve", Default = false, Callback = function(v) autoEvolve = v if v then task.spawn(function() while autoEvolve and task.wait(2) do for _, id in ipairs(getPetUUIDs()) do Fire("EvolvePet", id) end end end) end end })

	-- UPGRADES
	local autoTread, autoLuck = false, false
	UpgradesTab:Toggle({ Title = "Auto Treadmill", Default = false, Callback = function(v) autoTread = v if v then task.spawn(function() while autoTread and task.wait(1) do Fire("UpgradeTreadmill") end end) end end })
	UpgradesTab:Toggle({ Title = "Auto Luck", Default = false, Callback = function(v) autoLuck = v if v then task.spawn(function() while autoLuck and task.wait(1) do Fire("LuckUpgrade") end end) end end })
	UpgradesTab:Button({ Title = "Jump Off Treadmill", Callback = function() Fire("TreadmillJump") end })
end
