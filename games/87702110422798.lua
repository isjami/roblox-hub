return function(ctx)
	local Window = ctx.Window
	local player = ctx.player
	local ReplicatedStorage = game:GetService("ReplicatedStorage")
	local RunService = game:GetService("RunService")
	local Workspace = game:GetService("Workspace")
	
	-- Remote Setup
	local NetworkEvents = ReplicatedStorage:WaitForChild("NetworkEvents")
	local Remote = NetworkEvents:WaitForChild("RemoteEvent")
	
	-- Helper to fire remotes safely
	local function Fire(...)
		task.spawn(function()
			pcall(function()
				Remote:FireServer(...)
			end)
		end)
	end
	
	-- ==========================================
	-- HELPER FUNCTIONS
	-- ==========================================
	
	-- 1. Get all Pet UUIDs from PlayerGui
	local function getPetUUIDs()
		local uuids = {}
		local path = player:FindFirstChild("PlayerGui")
			and player.PlayerGui:FindFirstChild("Main")
			and player.PlayerGui.Main:FindFirstChild("PetsTracker")
			and player.PlayerGui.Main.PetsTracker:FindFirstChild("Holder")
		
		if path then
			for _, frame in ipairs(path:GetChildren()) do
				if frame:IsA("Frame") or frame:IsA("TextButton") then
					-- The frame name is the UUID
					table.insert(uuids, frame.Name)
				end
			end
		end
		return uuids
	end
	
	-- 2. Find the player's owned plot baseplate
	local function getMyPlotBaseplate()
		local plots = Workspace:FindFirstChild("Plots")
		if not plots then return nil end
		
		for _, plot in ipairs(plots:GetChildren()) do
			if plot:IsA("Model") then
				local data = plot:FindFirstChild("Data")
				local owner = data and data:FindFirstChild("Owner")
				if owner and owner:IsA("StringValue") and owner.Value == player.Name then
					-- Found our plot, look for Baseplate
					return plot:FindFirstChild("Baseplate")
				end
			end
		end
		return nil
	end
	
	-- ==========================================
	-- TABS
	-- ==========================================
	
	local MainTab = Window:Tab({ Title = "Main", Icon = "sparkles" })
	local PetsTab = Window:Tab({ Title = "Pets", Icon = "heart" })
	local UpgradesTab = Window:Tab({ Title = "Upgrades", Icon = "trending-up" })
	
	-- ==========================================
	-- MAIN TAB (Rolling & Buying)
	-- ==========================================
	
	local autoRoll = false
	local autoBuy = false
	
	MainTab:Toggle({
		Title = "Auto Roll",
		Desc = "Spams BabyButtonPress",
		Default = false,
		Callback = function(val)
			autoRoll = val
			if val then
				task.spawn(function()
					while autoRoll and task.wait(0.1) do
						Fire("BabyButtonPress")
					end
				end)
			end
		end
	})
	
	MainTab:Toggle({
		Title = "Auto Buy",
		Desc = "Automatically buys the rolled baby",
		Default = false,
		Callback = function(val)
			autoBuy = val
			if val then
				task.spawn(function()
					while autoBuy and task.wait(0.5) do
						Fire("BuyBaby")
					end
				end)
			end
		end
	})
	
	MainTab:Button({
		Title = "Claim Speed Bolt",
		Callback = function() Fire("ClaimSpeedBolt") end
	})

	-- ==========================================
	-- PETS TAB (Feed, Evolve, Place)
	-- ==========================================
	
	PetsTab:Button({
		Title = "Feed All Pets",
		Desc = "Feeds every pet in your tracker",
		Callback = function()
			local ids = getPetUUIDs()
			if #ids == 0 then return end
			for _, id in ipairs(ids) do 
				Fire("FeedPet", id) 
			end
		end
	})
	
	PetsTab:Button({
		Title = "Evolve All Pets",
		Desc = "Evolves every pet in your tracker",
		Callback = function()
			local ids = getPetUUIDs()
			if #ids == 0 then return end
			for _, id in ipairs(ids) do 
				Fire("EvolvePet", id) 
			end
		end
	})
	
	PetsTab:Button({
		Title = "Place All Pets",
		Desc = "Places all pets on your plot baseplate",
		Callback = function()
			local ids = getPetUUIDs()
			if #ids == 0 then return end
			
			-- Try to find your plot, otherwise use the hardcoded baseplate CFrame
			local baseplate = getMyPlotBaseplate()
			local targetPos
			
			if baseplate then
				targetPos = baseplate.CFrame.Position
			else
				-- Fallback from your provided info
				targetPos = Vector3.new(98.4209747, 36837.0703, 157.003021)
			end
			
			-- Add a small random offset so they don't stack perfectly inside each other
			for i, id in ipairs(ids) do
				local offset = Vector3.new(math.random(-5, 5), 3, math.random(-5, 5))
				Fire("PlacePet", id, targetPos + offset)
				task.wait(0.1) -- Small delay to prevent spam kick
			end
		end
	})
	
	-- Auto Features for Pets
	local autoFeed = false
	local autoEvolve = false
	
	PetsTab:Toggle({
		Title = "Auto Feed",
		Desc = "Feeds all pets every 2 seconds",
		Default = false,
		Callback = function(val)
			autoFeed = val
			if val then
				task.spawn(function()
					while autoFeed and task.wait(2) do
						local ids = getPetUUIDs()
						for _, id in ipairs(ids) do Fire("FeedPet", id) end
					end
				end)
			end
		end
	})
	
	PetsTab:Toggle({
		Title = "Auto Evolve",
		Desc = "Evolves all pets every 2 seconds",
		Default = false,
		Callback = function(val)
			autoEvolve = val
			if val then
				task.spawn(function()
					while autoEvolve and task.wait(2) do
						local ids = getPetUUIDs()
						for _, id in ipairs(ids) do Fire("EvolvePet", id) end
					end
				end)
			end
		end
	})

	-- ==========================================
	-- UPGRADES TAB
	-- ==========================================
	
	local autoTreadmill = false
	local autoLuck = false
	
	UpgradesTab:Toggle({
		Title = "Auto Upgrade Treadmill",
		Default = false,
		Callback = function(val)
			autoTreadmill = val
			if val then
				task.spawn(function()
					while autoTreadmill and task.wait(1) do
						Fire("UpgradeTreadmill")
					end
				end)
			end
		end
	})
	
	UpgradesTab:Toggle({
		Title = "Auto Upgrade Luck",
		Default = false,
		Callback = function(val)
			autoLuck = val
			if val then
				task.spawn(function()
					while autoLuck and task.wait(1) do
						Fire("LuckUpgrade")
					end
				end)
			end
		end
	})
	
	UpgradesTab:Button({
		Title = "Jump Off Treadmill",
		Callback = function() Fire("TreadmillJump") end
	})

end
