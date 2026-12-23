-- games/87702110422798.lua | Game module for Jami's Hub

return function(ctx)
	local WindUI = ctx.WindUI
	local Window = ctx.Window
	local player = ctx.player

	local ReplicatedStorage = game:GetService("ReplicatedStorage")
	local Workspace = game:GetService("Workspace")

	local events = ReplicatedStorage:WaitForChild("NetworkEvents", 15)
	local Remote = events and events:WaitForChild("RemoteEvent", 15)
	assert(Remote, "NetworkEvents.RemoteEvent not found")

	-- Clean up a previous run
	if type(_G.JamiHubCleanup) == "function" then
		pcall(_G.JamiHubCleanup)
	end

	local alive = true

	local function Fire(...)
		local ok, err = pcall(Remote.FireServer, Remote, ...)
		if not ok then
			warn("[Fire Error]", err)
		end
	end

	local function notify(text)
		print("[JamiHub]", text)
		pcall(function()
			WindUI:Notify({ Title = "Jami's Hub", Content = text, Duration = 4 })
		end)
	end

	-- ==========================================
	-- PERMISSIONS
	-- ==========================================

	-- Game modules can lower this script's permissions, which breaks WindUI.
	-- Run them in their own thread, then restore the original level.
	local getIdentity = getthreadidentity or getidentity or getthreadcontext
	local setIdentity = setthreadidentity or setidentity or setthreadcontext
	local originalIdentity = 8
	if getIdentity then
		local ok, identity = pcall(getIdentity)
		if ok and type(identity) == "number" then
			originalIdentity = identity
		end
	end

	local function runIsolated(callback)
		local done, ok, result = false, false, nil
		task.spawn(function()
			ok, result = pcall(callback)
			done = true
		end)
		while not done do
			task.wait()
		end
		if setIdentity then
			pcall(setIdentity, originalIdentity)
		end
		return ok, result
	end

	-- ==========================================
	-- NUMBERS
	-- ==========================================

	-- 12510 -> "12,510"
	local function formatNumber(number)
		local text = string.format("%.0f", number)
		local formatted = text:reverse():gsub("(%d%d%d)", "%1,"):reverse()
		return (formatted:gsub("^,", ""))
	end

	-- "12,500", "12.5k", "1m" or "2b" -> number, or nil if invalid
	local suffixes = { k = 1e3, m = 1e6, b = 1e9, t = 1e12 }

	local function parseNumber(text)
		local clean = tostring(text):lower():gsub("[%s,%$]", "")
		if clean == "" then return 0 end
		local digits, suffix = clean:match("^([%d%.]+)([kmbt]?)$")
		local number = digits and tonumber(digits)
		return number and number * (suffixes[suffix] or 1)
	end

	-- ==========================================
	-- INVENTORY
	-- ==========================================

	-- Tools that have the given attribute, e.g. PetKey or EggName
	local function getTools(attribute)
		local found = {}
		for _, container in ipairs({ player:FindFirstChild("Backpack") or false, player.Character or false }) do
			if container then
				for _, item in ipairs(container:GetChildren()) do
					if item:IsA("Tool") then
						local value = item:GetAttribute(attribute)
						if value ~= nil and value ~= "" then
							table.insert(found, { tool = item, value = value })
						end
					end
				end
			end
		end
		return found
	end

	local function inInventory(tool)
		local backpack = player:FindFirstChild("Backpack")
		local character = player.Character
		return (backpack ~= nil and tool:IsDescendantOf(backpack))
			or (character ~= nil and tool:IsDescendantOf(character))
	end

	-- Placed pets plus inventory pets
	local function getAllPetKeys()
		local keys, seen = {}, {}
		local function add(key)
			local id = tostring(key)
			if not seen[id] then
				seen[id] = true
				table.insert(keys, key)
			end
		end

		local gui = player:FindFirstChild("PlayerGui")
		local main = gui and gui:FindFirstChild("Main")
		local tracker = main and main:FindFirstChild("PetsTracker")
		local holder = tracker and tracker:FindFirstChild("Holder")
		for _, frame in ipairs(holder and holder:GetChildren() or {}) do
			if frame:IsA("GuiObject") and frame.Name:find("^%x+%-%x+%-%x+%-") then
				add(frame.Name)
			end
		end
		for _, pet in ipairs(getTools("PetKey")) do
			add(pet.value)
		end
		return keys, seen
	end

	-- ==========================================
	-- PLACE BEST
	-- ==========================================

	local lastPlaceBest = -math.huge

	local function placeBest()
		lastPlaceBest = os.clock()
		Fire("PlaceBest")
	end

	-- Pets briefly change places after PlaceBest
	local function petsAreMoving()
		return os.clock() - lastPlaceBest < 2
	end

	-- ==========================================
	-- GAME DATA
	-- ==========================================

	local function loadModule(folderName, moduleName)
		local ok, result = runIsolated(function()
			return require(ReplicatedStorage:WaitForChild(folderName, 10):WaitForChild(moduleName, 10))
		end)
		if ok and type(result) == "table" then return result end
		warn("[JamiHub] Could not load " .. folderName .. "." .. moduleName .. ":", result)
		return nil
	end

	local PetData = loadModule("GameData", "Pets")
	local General = loadModule("GameData", "General")
	local BabyRoll = loadModule("GameServices", "BabyRoll")

	local rarityRanking = General and General.RarityRanking or {}

	local function getRank(rarity)
		return tonumber(rarityRanking[rarity]) or 0
	end

	-- Every pet in the game, tagged if it isn't a normal roll
	local function getTags(name, info)
		local tags = ""
		if info.Limited then
			tags ..= " [LIMITED]"
		end
		if info.Category then
			tags ..= " [" .. string.upper(tostring(info.Category)) .. "]"
		end
		if info.ReleaseAt and BabyRoll then
			local ok, released = runIsolated(function() return BabyRoll.IsReleased(name) end)
			if ok and released == false then
				tags ..= " [UNRELEASED]"
			end
		end
		return tags
	end

	local allPets = {}
	for name, info in pairs(PetData or {}) do
		table.insert(allPets, {
			Name = name,
			Rarity = info.Rarity,
			Income = tonumber(info.Income) or 0,
			Tags = getTags(name, info),
		})
	end

	-- Rarest first, then highest income
	table.sort(allPets, function(a, b)
		local rankA, rankB = getRank(a.Rarity), getRank(b.Rarity)
		if rankA ~= rankB then return rankA > rankB end
		if a.Income ~= b.Income then return a.Income > b.Income end
		return a.Name < b.Name
	end)

	local rarityList, raritySeen = {}, {}
	local petLabels, labelToPet = {}, {}
	for _, pet in ipairs(allPets) do
		if pet.Rarity and not raritySeen[pet.Rarity] then
			raritySeen[pet.Rarity] = true
			table.insert(rarityList, pet.Rarity)
		end
		local label = string.format("%s [%s]%s", pet.Name, tostring(pet.Rarity), pet.Tags)
		table.insert(petLabels, label)
		labelToPet[label] = pet.Name
	end

	-- Lowest to highest
	table.sort(rarityList, function(a, b)
		local rankA, rankB = getRank(a), getRank(b)
		if rankA ~= rankB then return rankA < rankB end
		return a < b
	end)

	-- ==========================================
	-- FILTER
	-- ==========================================

	local minIncome = 0
	local defaultRarities = {}
	local wantedRarities, wantedPets = {}, {}
	for _, rarity in ipairs({ "Secret", "Eternal", "Divine", "Primordial" }) do
		if raritySeen[rarity] then
			table.insert(defaultRarities, rarity)
			wantedRarities[rarity] = true
		end
	end

	-- Turns a multi-dropdown result into a lookup table
	local function toSet(selected, map)
		local set = {}
		if type(selected) ~= "table" then selected = { selected } end
		for key, value in pairs(selected) do
			local name = value
			if type(value) == "table" then
				name = value.Title
			elseif value == true then
				name = key
			end
			if map then name = map[name] end
			if name then set[name] = true end
		end
		return set
	end

	local function hasSelection()
		return next(wantedRarities) ~= nil or next(wantedPets) ~= nil
	end

	local function hasFilter()
		return hasSelection() or minIncome > 0
	end

	-- Money/sec = base income x multiplier
	local function getIncome(petName, multiplier)
		local info = PetData and PetData[petName]
		return (info and tonumber(info.Income) or 0) * multiplier
	end

	local function isWanted(petName, multiplier)
		local info = petName and PetData and PetData[petName]
		if not info then return false end

		-- With no rarity or pet selected, only the minimum matters
		local selected = not hasSelection()
			or wantedPets[petName] == true
			or wantedRarities[info.Rarity] == true

		return selected and getIncome(petName, multiplier) >= minIncome
	end

	-- ==========================================
	-- PLOT + BABYRESULT
	-- ==========================================

	local function isMine(value)
		return value == player
			or value == player.Name
			or value == player.UserId
			or value == tostring(player.UserId)
	end

	local function ownsData(data)
		local owner = data and data:FindFirstChild("Owner")
		return owner ~= nil and owner:IsA("ValueBase") and isMine(owner.Value)
	end

	local cachedData = nil

	local function getMyData()
		if cachedData and cachedData:IsDescendantOf(Workspace) and ownsData(cachedData) then
			return cachedData
		end
		cachedData = nil

		local plots = Workspace:FindFirstChild("Plots")
		for _, plot in ipairs(plots and plots:GetChildren() or {}) do
			local data = plot:FindFirstChild("Data")
			if ownsData(data) then
				cachedData = data
				return data
			end
		end
		return nil
	end

	-- "1679|Cerberus|1.39" -> full value, "Cerberus", 1.39
	local function getResult()
		local data = getMyData()
		local result = data and data:FindFirstChild("BabyResult")
		if not result or not result:IsA("ValueBase") then return nil, nil, 1 end

		local value = tostring(result.Value)
		local parts = string.split(value, "|")
		return value, parts[2], tonumber(parts[3]) or 1
	end

	-- ==========================================
	-- HOLDING A GOOD PET
	-- ==========================================

	local heldValue, heldKeys = nil, nil
	local handledValue = nil -- bought or skipped

	-- True while a wanted pet is waiting to be bought
	local function isHolding()
		local value, petName, multiplier = getResult()
		if not value or value == handledValue or not isWanted(petName, multiplier) then
			return false
		end

		-- The pet list can't be trusted while pets are moving
		if petsAreMoving() then return true end

		local _, currentKeys = getAllPetKeys()
		if heldValue ~= value then
			heldValue, heldKeys = value, currentKeys
			notify(string.format("Found %s [%s] x%s, $%s/s! Auto Roll paused.",
				petName,
				tostring(PetData[petName].Rarity),
				tostring(multiplier),
				formatNumber(getIncome(petName, multiplier))))
			return true
		end

		-- A new pet key means it was bought
		for key in pairs(currentKeys) do
			if not heldKeys[key] then
				handledValue = value
				notify("Got " .. petName .. "!")
				return false
			end
		end
		return true
	end

	-- ==========================================
	-- AUTO PLACE EGGS
	-- ==========================================

	local eggRetryAt = 0

	local function getBaseplate()
		local data = getMyData()
		local baseplate = data and data.Parent:FindFirstChild("Baseplate")
		return baseplate and baseplate:IsA("BasePart") and baseplate or nil
	end

	local function isOnPlot(baseplate)
		local character = player.Character
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if not baseplate or not root then return false end
		local point = baseplate.CFrame:PointToObjectSpace(root.Position)
		return math.abs(point.X) <= baseplate.Size.X / 2
			and math.abs(point.Z) <= baseplate.Size.Z / 2
	end

	local function getPlacePosition(baseplate)
		local size = baseplate.Size
		local x = (math.random() * 2 - 1) * size.X * 0.35
		local z = (math.random() * 2 - 1) * size.Z * 0.35
		return baseplate.CFrame:PointToWorldSpace(Vector3.new(x, size.Y / 2, z))
	end

	local function countPlotEggs()
		local data = getMyData()
		local eggs = data and data.Parent:FindFirstChild("Eggs")
		return eggs and #eggs:GetChildren() or 0
	end

	local function placeEgg(egg, humanoid, baseplate)
		if not inInventory(egg.tool) then return false end
		humanoid:EquipTool(egg.tool)
		task.wait(0.15)

		local eggsBefore = countPlotEggs()
		Fire("PlaceEgg", egg.value, getPlacePosition(baseplate))

		local deadline = os.clock() + 1.5
		while os.clock() < deadline do
			if not inInventory(egg.tool) or countPlotEggs() > eggsBefore then return true end
			task.wait(0.05)
		end
		return false
	end

	local function placeEggs(shouldContinue)
		if os.clock() < eggRetryAt then return end

		local baseplate = getBaseplate()
		local character = player.Character
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		local eggs = getTools("EggName")
		if #eggs == 0 or not humanoid or not isOnPlot(baseplate) then return end

		local placed = 0
		for _, egg in ipairs(eggs) do
			if not alive or not shouldContinue() then break end
			if not placeEgg(egg, humanoid, baseplate) then
				eggRetryAt = os.clock() + 30
				print("[AutoPlaceEggs] Couldn't place an egg. Trying again in 30s.")
				break
			end
			placed += 1
		end

		humanoid:UnequipTools()
		if placed > 0 then
			notify(string.format("Placed %d eggs.", placed))
		end
	end

	-- ==========================================
	-- MAIN TAB
	-- ==========================================

	local toggles, loopIds = {}, {}
	local MainTab = Window:Tab({ Title = "Main", Icon = "zap" })

	local function addAutoToggle(title, desc, key, interval, action)
		toggles[key] = false
		loopIds[key] = 0

		MainTab:Toggle({
			Title = title,
			Desc = desc,
			Default = false,
			Callback = function(state)
				toggles[key] = state
				loopIds[key] += 1 -- ends any older loop
				if not state then return end

				local id = loopIds[key]
				task.spawn(function()
					while alive and toggles[key] and loopIds[key] == id do
						local ok, err = pcall(action)
						if not ok then warn("[" .. key .. "]", err) end
						task.wait(interval)
					end
				end)
			end,
		})
	end

	local warnedNoResult = false

	addAutoToggle("Auto Roll Baby", "Rolls until it finds a pet on your filter", "AutoRoll", 0.35, function()
		if not hasFilter() then
			Fire("BabyButtonPress")
			return
		end

		local before = getResult()
		if not PetData or not before then
			if not warnedNoResult then
				warnedNoResult = true
				notify(PetData and "Can't find BabyResult on your plot. Not rolling."
					or "Can't load GameData.Pets. Not rolling.")
			end
			return
		end
		warnedNoResult = false

		if isHolding() then return end

		Fire("BabyButtonPress")

		-- Wait for the new result so a good pet isn't rolled over
		local deadline = os.clock() + 2
		while alive and toggles.AutoRoll and os.clock() < deadline do
			local current = getResult()
			if current ~= before then break end
			task.wait(0.05)
		end
	end)

	addAutoToggle("Auto Buy Baby", "Buys only pets on your filter", "AutoBuy", 0.5, function()
		if not hasFilter() then
			Fire("BuyBaby")
		elseif not petsAreMoving() and isHolding() then
			Fire("BuyBaby")
		end
	end)

	addAutoToggle("Auto Place Best", "Places your best pets every 15 seconds", "AutoPlaceBest", 15, function()
		-- Nothing to swap in if every pet is already placed
		if #getTools("PetKey") > 0 then
			placeBest()
		end
	end)

	addAutoToggle("Auto Place Eggs", "Places eggs while you're on your plot", "AutoPlaceEggs", 3, function()
		placeEggs(function() return toggles.AutoPlaceEggs end)
	end)

	addAutoToggle("Auto Feed Pets", "Feeds all pets", "AutoFeed", 1.5, function()
		for _, key in ipairs((getAllPetKeys())) do Fire("FeedPet", key) end
	end)

	addAutoToggle("Auto Evolve Pets", "Evolves all pets", "AutoEvolve", 1.5, function()
		for _, key in ipairs((getAllPetKeys())) do Fire("EvolvePet", key) end
	end)

	addAutoToggle("Auto Claim Speed Bolt", "Claims speed bolts", "AutoSpeedBolt", 1, function()
		Fire("ClaimSpeedBolt")
	end)

	addAutoToggle("Auto Claim Index", "Claims all index rewards", "AutoClaimIndex", 10, function()
		Fire("IndexClaimAll")
	end)

	addAutoToggle("Auto Upgrade Treadmill", "Upgrades treadmill", "AutoTreadmill", 2, function()
		Fire("UpgradeTreadmill")
	end)

	addAutoToggle("Auto Upgrade Luck", "Upgrades luck", "AutoLuck", 2, function()
		Fire("LuckUpgrade")
	end)

	addAutoToggle("Auto Buy Pet Slot", "Buys the next pet slot when you can afford it", "AutoPetSlot", 5, function()
		Fire("BuyPetSlot")
	end)

	-- ==========================================
	-- FILTER TAB
	-- ==========================================

	local FilterTab = Window:Tab({ Title = "Filter", Icon = "filter" })

	FilterTab:Dropdown({
		Title = "Rarities",
		Desc = "Stop on any pet of these rarities",
		Values = rarityList,
		Value = defaultRarities,
		Multi = true,
		AllowNone = true,
		Callback = function(selected)
			wantedRarities = toSet(selected)
		end,
	})

	FilterTab:Dropdown({
		Title = "Specific Pets",
		Desc = "Also stop on these pets, whatever their rarity",
		Values = petLabels,
		Value = {},
		Multi = true,
		AllowNone = true,
		SearchBarEnabled = true,
		Callback = function(selected)
			wantedPets = toSet(selected, labelToPet)
		end,
	})

	FilterTab:Input({
		Title = "Minimum Money/sec",
		Desc = "0 = off. Accepts 12500, 12.5k, 1m",
		Value = "0",
		Placeholder = "e.g. 12.5k",
		Callback = function(text)
			local number = parseNumber(text)
			if number then
				minIncome = number
			else
				notify("Invalid number. Minimum is still $" .. formatNumber(minIncome) .. "/s.")
			end
		end,
	})

	FilterTab:Button({
		Title = "Skip Current Pet",
		Desc = "Ignore the pet it stopped on and keep rolling",
		Callback = function()
			local value, petName = getResult()
			if value then
				handledValue = value
				notify("Skipped " .. tostring(petName))
			else
				notify("No current pet found.")
			end
		end,
	})

	-- Stops the loops and closes the old window if the hub is run again
	_G.JamiHubCleanup = function()
		alive = false
		pcall(function() Window:Destroy() end)
	end
end
