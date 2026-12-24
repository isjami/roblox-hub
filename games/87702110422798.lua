-- games/87702110422798.lua | Game module for Jami's Hub

return function(ctx)
	local WindUI = ctx.WindUI
	local Window = ctx.Window
	local player = ctx.player

	local ReplicatedStorage = game:GetService("ReplicatedStorage")
	local Workspace = game:GetService("Workspace")
	local PathfindingService = game:GetService("PathfindingService")
	local ContextActionService = game:GetService("ContextActionService")

	local events = ReplicatedStorage:WaitForChild("NetworkEvents", 15)
	local Remote = events and events:WaitForChild("RemoteEvent", 15)
	assert(Remote, "NetworkEvents.RemoteEvent not found")

	-- Clean up a previous run
	if type(_G.JamiHubCleanup) == "function" then
		pcall(_G.JamiHubCleanup)
	end

	local alive = true
	local carryingFruit = false -- pauses egg placing while the fruit farm holds a fruit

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
		if os.clock() < eggRetryAt or not shouldContinue() then return end

		local baseplate = getBaseplate()
		local character = player.Character
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		local eggs = getTools("EggName")
		if #eggs == 0 or not humanoid or not isOnPlot(baseplate) then return end

		local placed = 0
		for _, egg in ipairs(eggs) do
			-- The fruit farm may have walked off the plot
			if not alive or not shouldContinue() or not isOnPlot(baseplate) then break end
			if not placeEgg(egg, humanoid, baseplate) then
				eggRetryAt = os.clock() + 30
				print("[AutoPlaceEggs] Couldn't place an egg. Trying again in 30s.")
				break
			end
			placed += 1
		end

		if not carryingFruit then
			humanoid:UnequipTools()
		end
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
		placeEggs(function() return toggles.AutoPlaceEggs and not carryingFruit end)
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

	local FilterTab = Window:Tab({ Title = "Filter", Icon = "funnel" })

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

	-- ==========================================
	-- FRUIT FARM
	-- ==========================================

	-- Builds the tab and returns a function that shuts the farm down
	local function setupFruitFarm()
		local LOCK_ACTION = "JamiHubMovementLock"
		local ALL_ZONES = "All Zones"
		local ARRIVAL_TOLERANCE = 5.5
		local WAYPOINT_SKIP_DIST = 9
		local STUCK_TIMEOUT = 1.6
		local HOLD_BUFFER = 0.12
		local PICKUP_GRACE = 1
		local SAFE_ZONE_OFFSET = 3
		local DELIVERY_TIMEOUT = 12
		local DELIVERY_SETTLE = 0.15 -- Raise if fruit doesn't register in the safe zone
		local RETRY_COOLDOWN = 2
		local EMPTY_SCAN_DELAY = 0.5
		local MONSTER_WAIT_MAX = 10 -- Try another fruit if the way back stays blocked this long

		local active, loopRunning = false, false
		local speedGate = true
		local selectedZone = nil -- nil = every zone
		local monsterDistance = 30
		local deliveredSignals, deliveredTotal = 0, 0
		local rig = {}
		local retryAfter = setmetatable({}, { __mode = "k" })
		local connections = {}

		-- ---------- Game data ----------

		local FruitData = loadModule("GameData", "Fruits") or {}
		local SpeedService = loadModule("GameServices", "Speed")
		if SpeedService and type(SpeedService.GetSpeed) ~= "function" then
			SpeedService = nil
		end

		local function findZonesModule()
			local tried = {}
			local function search(root)
				for _, obj in ipairs(root and root:GetDescendants() or {}) do
					if obj:IsA("ModuleScript") and not tried[obj] then
						tried[obj] = true
						local ok, mod = runIsolated(function() return require(obj) end)
						if ok and type(mod) == "table"
							and type(rawget(mod, "Zones")) == "table"
							and rawget(mod, "EscapeShare") ~= nil
						then
							return mod
						end
					end
				end
				return nil
			end
			return search(ReplicatedStorage:FindFirstChild("GameData"))
				or search(ReplicatedStorage:FindFirstChild("GameServices"))
				or search(ReplicatedStorage)
		end

		local ZonesModule = findZonesModule()
		if not ZonesModule then
			warn("[FruitFarm] Zones module not found. Using default safe zone and no speed gate.")
		end

		local deliveredEvent = ReplicatedStorage:FindFirstChild("FruitDelivered", true)
		if deliveredEvent and deliveredEvent:IsA("RemoteEvent") then
			table.insert(connections, deliveredEvent.OnClientEvent:Connect(function()
				deliveredSignals += 1
			end))
		end

		local monsterVisuals, monsterData = nil, {}

		local function discoverMonsters()
			monsterVisuals = Workspace:FindFirstChild("MonsterVisuals", true)
				or ReplicatedStorage:FindFirstChild("MonsterVisuals", true)
			monsterData = {}
			for _, root in ipairs({ Workspace, ReplicatedStorage }) do
				for _, obj in ipairs(root:GetDescendants()) do
					if obj:GetAttribute("Home") ~= nil and obj:GetAttribute("Sleeping") ~= nil then
						table.insert(monsterData, obj)
					end
				end
			end
			if #monsterData == 0 then
				warn("[FruitFarm] No monster data found. It won't wait for monsters.")
			end
		end

		discoverMonsters()

		-- ---------- Zones and speed ----------

		local function getSafeMinX()
			return ZonesModule and tonumber(rawget(ZonesModule, "SafeMinX")) or 60
		end

		local function isPositionSafe(position)
			if ZonesModule and type(rawget(ZonesModule, "IsSafe")) == "function" then
				local ok, result = runIsolated(function() return ZonesModule.IsSafe(position) end)
				if ok and type(result) == "boolean" then return result end
			end
			return position.X >= getSafeMinX()
		end

		local function getPlayerSpeed()
			if not SpeedService then return math.huge end
			local ok, speed = runIsolated(function() return SpeedService.GetSpeed(player) end)
			return ok and tonumber(speed) or 0
		end

		local function getZoneData(zoneName)
			for _, zone in ipairs(ZonesModule and ZonesModule.Zones or {}) do
				if zone.Name == zoneName then return zone end
			end
			return nil
		end

		-- nil when the zone has no speed requirement
		local function getRequiredSpeed(zoneName)
			local zone = getZoneData(zoneName)
			local required = zone and tonumber(zone.RequiredSpeed)
			if not required or required <= 0 then return nil end
			return math.ceil(required * (tonumber(ZonesModule.EscapeShare) or 0.9))
		end

		-- ---------- Forced movement ----------

		local controls = nil

		local function setMovementLocked(locked)
			if not controls then
				local playerScripts = player:FindFirstChild("PlayerScripts")
				local module = playerScripts and playerScripts:FindFirstChild("PlayerModule")
				if module then
					local ok, result = runIsolated(function() return require(module):GetControls() end)
					if ok then controls = result end
				end
			end
			if controls then
				runIsolated(function()
					if locked then controls:Disable() else controls:Enable() end
				end)
			end

			-- Backup for keyboard input if the control module can't be reached
			ContextActionService:UnbindAction(LOCK_ACTION)
			if locked then
				ContextActionService:BindActionAtPriority(LOCK_ACTION, function()
					return Enum.ContextActionResult.Sink
				end, false, Enum.ContextActionPriority.High.Value, table.unpack(Enum.PlayerActions:GetEnumItems()))
			end
		end

		table.insert(connections, player.CharacterAdded:Connect(function()
			task.wait(0.2)
			if active then setMovementLocked(true) end
		end))

		-- Waits for a living character, so respawns are handled
		local function getRig()
			while true do
				local character = player.Character
				if character and character.Parent then
					if character ~= rig.character or not rig.humanoid or not rig.root then
						rig = {
							character = character,
							humanoid = character:FindFirstChildOfClass("Humanoid"),
							root = character:FindFirstChild("HumanoidRootPart"),
						}
					end
					if rig.humanoid and rig.root and rig.root.Parent and rig.humanoid.Health > 0 then
						return rig.humanoid, rig.root
					end
				end
				task.wait(0.1)
			end
		end

		local function flatDistance(a, b)
			local dx, dz = a.X - b.X, a.Z - b.Z
			return math.sqrt(dx * dx + dz * dz)
		end

		-- ---------- Fruit ----------

		local function isOwnedByOther(fruit)
			local owner = fruit:GetAttribute("OwnerUserId")
			return owner ~= nil and owner ~= player.UserId
		end

		local function getFruitPosition(fruit)
			if not fruit.Parent then return nil end
			return fruit:IsA("BasePart") and fruit.Position or fruit:GetPivot().Position
		end

		local function findPrompt(fruit)
			if not fruit.Parent then return nil end
			local direct = fruit:FindFirstChild("StealPrompt")
			if direct and direct:IsA("ProximityPrompt") then return direct end
			return fruit:FindFirstChildWhichIsA("ProximityPrompt", true)
		end

		local function getFruitZone(fruit)
			local zone = fruit:GetAttribute("Zone")
			if type(zone) == "string" and zone ~= "" then return zone end

			local claimKey = fruit:GetAttribute("ClaimKey")
			if type(claimKey) == "string" then
				local part = string.split(claimKey, "|")[2]
				if part and part ~= "" then return part end
			end

			local info = FruitData[fruit.Name]
			return type(info) == "table" and type(info.Zone) == "string" and info.Zone or nil
		end

		local function getFruitLabel(fruit)
			return tostring(fruit:GetAttribute("FruitName") or fruit.Name)
		end

		local function isFruitValid(fruit)
			if not fruit.Parent or isOwnedByOther(fruit) then return false end
			local prompt = findPrompt(fruit)
			return prompt ~= nil and prompt.Enabled
		end

		local function countFruitTools()
			local count = 0
			for _, obj in ipairs(player.Character and player.Character:GetChildren() or {}) do
				if obj:IsA("Tool")
					and (obj:GetAttribute("FruitName") or obj:GetAttribute("Weight") or obj:GetAttribute("ClaimKey"))
				then
					count += 1
				end
			end
			return count
		end

		local function findDeliveryTarget(root)
			for _, beam in ipairs(player.Character and player.Character:GetDescendants() or {}) do
				if beam:IsA("Beam") and beam.Attachment1 and beam.Attachment1.Parent then
					local position = beam.Attachment1.WorldPosition
					if isPositionSafe(position) then return position end
				end
			end
			return Vector3.new(getSafeMinX() + SAFE_ZONE_OFFSET, root.Position.Y, root.Position.Z)
		end

		-- ---------- Monsters ----------

		local function getMonsterPosition(data)
			local id = data.Name:match("%d+")
			local visual = monsterVisuals
				and (monsterVisuals:FindFirstChild(data.Name) or (id and monsterVisuals:FindFirstChild(id)))
			visual = visual or data

			if visual:IsA("BasePart") then return visual.Position end
			-- Prefer a real part, since WorldPivot can be out of date
			local part = (visual:IsA("Model") and visual.PrimaryPart)
				or visual:FindFirstChildWhichIsA("BasePart", true)
			if part then return part.Position end
			return visual:IsA("Model") and visual:GetPivot().Position or nil
		end

		local function flat(v)
			return Vector2.new(v.X, v.Z)
		end

		local function pointToSegment(p, a, b)
			local ab = b - a
			local lengthSq = ab:Dot(ab)
			local t = lengthSq > 0 and math.clamp((p - a):Dot(ab) / lengthSq, 0, 1) or 0
			return (p - (a + ab * t)).Magnitude
		end

		local function segmentDistance(a, b, c, d)
			local ab, cd = b - a, d - c
			local denom = ab:Cross(cd)
			if math.abs(denom) > 1e-6 then
				local t = (c - a):Cross(cd) / denom
				local u = (c - a):Cross(ab) / denom
				if t >= 0 and t <= 1 and u >= 0 and u <= 1 then return 0 end
			end
			return math.min(
				pointToSegment(a, c, d),
				pointToSegment(b, c, d),
				pointToSegment(c, a, b),
				pointToSegment(d, a, b)
			)
		end

		-- True if an awake monster, or its route home, is too close to our route
		local function isRouteBlocked(from, to)
			for _, data in ipairs(monsterData) do
				if data.Parent and (data:GetAttribute("Sleeping") ~= true or data:GetAttribute("Moving") == true) then
					local home = data:GetAttribute("Home")
					if typeof(home) == "CFrame" then
						home = home.Position
					elseif typeof(home) ~= "Vector3" then
						home = nil
					end
					local position = getMonsterPosition(data) or home
					if position
						and segmentDistance(flat(from), flat(to), flat(position), flat(home or position)) < monsterDistance
					then
						return true
					end
				end
			end
			return false
		end

		-- ---------- Status ----------

		local FruitTab = Window:Tab({ Title = "Fruit Farm", Icon = "apple" })
		local statusParagraph = FruitTab:Paragraph({ Title = "Status", Desc = "Idle" })
		local lastStatus = nil

		local function setStatus(text)
			local full = string.format("%s\nDelivered: %d", text, deliveredTotal)
			if full == lastStatus then return end
			lastStatus = full
			pcall(function() statusParagraph:SetDesc(full) end)
		end

		-- ---------- Movement ----------

		local path = PathfindingService:CreatePath({
			AgentRadius = 2.2,
			AgentHeight = 5.5,
			AgentCanJump = true,
			WaypointSpacing = 6,
		})

		local function followWaypoints(waypoints, stopRadius, validator)
			local humanoid, root = getRig()
			local finalPosition = waypoints[#waypoints].Position
			local i = 1

			local function canContinue()
				return humanoid.Health > 0 and root.Parent ~= nil and validator()
			end

			while i <= #waypoints and active do
				if not canContinue() then return false end

				while i < #waypoints and flatDistance(root.Position, waypoints[i].Position) < WAYPOINT_SKIP_DIST do
					i += 1
				end
				local waypoint = waypoints[i]

				if flatDistance(root.Position, finalPosition) <= stopRadius then return true end

				if waypoint.Action == Enum.PathWaypointAction.Jump
					and humanoid.FloorMaterial ~= Enum.Material.Air
				then
					humanoid.Jump = true
				end
				humanoid:MoveTo(waypoint.Position)

				local lastPosition, lastMoveTime = root.Position, os.clock()
				local startedAt = os.clock()

				while active and os.clock() - startedAt < 5 do
					if not canContinue() then return false end
					if flatDistance(root.Position, waypoint.Position) <= ARRIVAL_TOLERANCE then break end

					if (root.Position - lastPosition).Magnitude > 0.75 then
						lastPosition, lastMoveTime = root.Position, os.clock()
					elseif os.clock() - lastMoveTime > STUCK_TIMEOUT then
						if humanoid.FloorMaterial ~= Enum.Material.Air then
							humanoid.Jump = true
						end
						humanoid:MoveTo(waypoint.Position)
						lastMoveTime = os.clock()
					end
					task.wait()
				end
				i += 1
			end

			return active and flatDistance(root.Position, finalPosition) <= stopRadius + 3
		end

		local function moveToPosition(target, stopRadius, validator)
			local humanoid, root = getRig()
			if flatDistance(root.Position, target) <= stopRadius then return true end

			-- Start walking now instead of standing still while the path computes
			humanoid:MoveTo(target)
			local ok = pcall(function() path:ComputeAsync(root.Position, target) end)

			if ok and path.Status == Enum.PathStatus.Success then
				local waypoints = path:GetWaypoints()
				if #waypoints > 1 then
					-- Skip points we already passed while computing
					local nearest, nearestDistance = 1, math.huge
					for i = 1, math.min(#waypoints - 1, 10) do
						local distance = flatDistance(root.Position, waypoints[i].Position)
						if distance < nearestDistance then
							nearest, nearestDistance = i, distance
						end
					end
					local remaining = table.move(waypoints, nearest + 1, #waypoints, 1, {})
					return followWaypoints(remaining, stopRadius, validator)
				end
			end

			return followWaypoints(
				{ { Position = target, Action = Enum.PathWaypointAction.Walk } },
				stopRadius,
				validator
			)
		end

		-- ---------- Claim and deliver ----------

		local function claimFruit(prompt, fruit)
			local holdTime = math.max(prompt.HoldDuration, 0)
			local ownedBefore = fruit:GetAttribute("OwnerUserId") == player.UserId
			local toolsBefore = countFruitTools()
			local useFire = type(fireproximityprompt) == "function"
			local claimed = false

			setStatus("Claiming " .. getFruitLabel(fruit) .. "...")

			local connection = prompt.Triggered:Connect(function(who)
				if who == player then claimed = true end
			end)

			local deadline = os.clock() + holdTime + HOLD_BUFFER + PICKUP_GRACE
			if useFire then
				fireproximityprompt(prompt)
			else
				prompt:InputHoldBegin()
			end

			-- Leave on the first sign of a successful claim
			while active and not claimed and os.clock() < deadline do
				if not fruit.Parent or not prompt.Parent or not prompt.Enabled then
					claimed = not isOwnedByOther(fruit)
					break
				end
				local character = player.Character
				local ownedNow = fruit:GetAttribute("OwnerUserId") == player.UserId
				if (ownedNow and not ownedBefore)
					or countFruitTools() > toolsBefore
					or (character and fruit:IsDescendantOf(character))
				then
					claimed = true
					break
				end
				task.wait()
			end

			if not useFire then
				pcall(function() prompt:InputHoldEnd() end)
			end
			connection:Disconnect()
			return claimed
		end

		local function deliverFruit(label)
			local humanoid, root = getRig()
			local signalsBefore = deliveredSignals
			local deadline = os.clock() + DELIVERY_TIMEOUT

			local function gotSignal()
				return deliveredSignals > signalsBefore
			end

			while active and humanoid.Health > 0 do
				local target = findDeliveryTarget(root)

				if gotSignal() or isPositionSafe(root.Position) then
					-- Keep walking inward briefly so the server sees us in the zone
					humanoid:MoveTo(target)
					local settle = os.clock() + DELIVERY_SETTLE
					while active and not gotSignal() and os.clock() < settle do
						task.wait()
					end
					deliveredTotal += 1
					if active then setStatus("Delivered " .. label) end
					return true
				end

				if os.clock() > deadline then break end

				setStatus("Carrying " .. label .. " to the safe zone")
				humanoid:MoveTo(target)
				moveToPosition(target, ARRIVAL_TOLERANCE, function()
					return not gotSignal() and not isPositionSafe(root.Position)
				end)
				task.wait()
			end

			if active then setStatus("Delivery failed, rescanning...") end
			return false
		end

		local function collectFruit(fruit)
			local prompt = findPrompt(fruit)
			local position = getFruitPosition(fruit)
			if not prompt or not prompt.Enabled or not position then return false end

			local range = prompt.MaxActivationDistance
			local stopRadius = math.min(range - 2, 10)
			if stopRadius < 4 then stopRadius = math.max(range - 1, 2) end

			-- No fruit in hand, so monsters are ignored on the way there
			local arrived = moveToPosition(position, stopRadius, function()
				return isFruitValid(fruit)
			end)

			if not active then return false end
			if not isFruitValid(fruit) then
				setStatus("Fruit was taken, rerouting...")
				return false
			end
			if not arrived then
				setStatus("Couldn't reach fruit, rescanning...")
				return false
			end

			local humanoid, root = getRig()
			humanoid:MoveTo(root.Position)

			-- Wait beside the fruit until the way back is clear
			local label = getFruitLabel(fruit)
			local giveUpAt = os.clock() + MONSTER_WAIT_MAX
			while isRouteBlocked(root.Position, findDeliveryTarget(root)) do
				if not active or humanoid.Health <= 0 then return false end
				if not isFruitValid(fruit) then
					setStatus("Fruit was taken, rerouting...")
					return false
				end
				if os.clock() > giveUpAt then
					setStatus("Way back still blocked, trying another fruit...")
					return false
				end
				setStatus("At " .. label .. ", waiting for monster...")
				task.wait(0.05)
			end

			carryingFruit = true
			local success = false
			if claimFruit(prompt, fruit) then
				success = deliverFruit(label)
			elseif active then
				setStatus("Claim failed, rescanning...")
			end
			carryingFruit = false
			return success
		end

		-- Priority: zone order, then weight, then rarity, then distance
		local function findBestFruit(fruits, origin)
			local best, bestZone, bestScore = nil, nil, -math.huge
			local skipped = 0
			local zoneInfo = {}
			local speed = getPlayerSpeed()
			local now = os.clock()

			for _, fruit in ipairs(fruits:GetChildren()) do
				if not (fruit:IsA("Model") or fruit:IsA("BasePart")) then continue end
				if (retryAfter[fruit] or 0) > now or isOwnedByOther(fruit) then continue end

				local zone = getFruitZone(fruit)
				if selectedZone and zone ~= selectedZone then continue end

				local info = zoneInfo[zone or ""]
				if not info then
					local data = getZoneData(zone)
					local required = getRequiredSpeed(zone)
					info = {
						order = data and tonumber(data.Order) or 0,
						allowed = not required or speed >= required,
					}
					zoneInfo[zone or ""] = info
				end

				if speedGate and not info.allowed and fruit:GetAttribute("BabyId") == nil then
					skipped += 1
					continue
				end

				local position = getFruitPosition(fruit)
				if not position then continue end

				local score = info.order * 1e12
					+ (tonumber(fruit:GetAttribute("Weight")) or 0) * 1e6
					+ getRank(tostring(fruit:GetAttribute("Rarity") or "")) * 1e3
					- math.min(flatDistance(origin, position), 999)

				if score > bestScore then
					local prompt = findPrompt(fruit)
					if prompt and prompt.Enabled then
						best, bestZone, bestScore = fruit, zone, score
					end
				end
			end
			return best, bestZone, skipped
		end

		-- ---------- Start and stop ----------

		local function runLoop()
			while alive and active do
				local fruits = Workspace:FindFirstChild("Fruits")
				if not fruits then
					setStatus("Can't find workspace.Fruits")
					task.wait(1)
					continue
				end

				local _, root = getRig()
				local fruit, zone, skipped = findBestFruit(fruits, root.Position)
				if fruit then
					setStatus(string.format("Going to %s [%s | %.2f KG | %s]",
						getFruitLabel(fruit),
						tostring(zone or "?"),
						tonumber(fruit:GetAttribute("Weight")) or 0,
						tostring(fruit:GetAttribute("Rarity") or "?")))
					if not collectFruit(fruit) then
						retryAfter[fruit] = os.clock() + RETRY_COOLDOWN
					end
					task.wait()
				else
					setStatus(string.format("No claimable fruit (%d need more speed)", skipped))
					task.wait(EMPTY_SCAN_DELAY)
				end
			end
		end

		local function stop(reason)
			if not active then return end
			active = false
			carryingFruit = false
			setMovementLocked(false)
			setStatus(reason or "Idle")
			if rig.humanoid and rig.root and rig.root.Parent then
				rig.humanoid:MoveTo(rig.root.Position)
			end
		end

		local farmToggle

		local function start()
			if active then return end
			active = true
			setStatus("Starting...")
			setMovementLocked(true)
			if loopRunning then return end

			loopRunning = true
			task.spawn(function()
				local ok, err = pcall(runLoop)
				loopRunning = false
				if not ok then
					-- Always give movement back if something breaks
					warn("[FruitFarm]", err)
					stop("Error. Check the console (F9).")
					pcall(function() farmToggle:Set(false) end)
				end
			end)
		end

		-- ---------- Tab ----------

		farmToggle = FruitTab:Toggle({
			Title = "Auto Farm Fruit",
			Desc = "Collects and delivers fruit. You can't move while this is on.",
			Default = false,
			Callback = function(state)
				if state then start() else stop("Idle") end
			end,
		})

		local zoneNames, zoneSeen = {}, {}
		local function addZone(name)
			if type(name) == "string" and not zoneSeen[name] then
				zoneSeen[name] = true
				table.insert(zoneNames, name)
			end
		end
		for _, zone in ipairs(ZonesModule and ZonesModule.Zones or {}) do
			addZone(zone.Name)
		end
		for name in pairs(General and General.ZoneColors or {}) do
			addZone(name)
		end
		table.sort(zoneNames, function(a, b)
			local zoneA, zoneB = getZoneData(a), getZoneData(b)
			local orderA = zoneA and tonumber(zoneA.Order) or 0
			local orderB = zoneB and tonumber(zoneB.Order) or 0
			if orderA ~= orderB then return orderA < orderB end
			return a < b
		end)

		local zoneLabels, labelToZone = { ALL_ZONES }, {}
		for _, name in ipairs(zoneNames) do
			local required = getRequiredSpeed(name)
			local label = required and string.format("%s (speed %s)", name, formatNumber(required)) or name
			table.insert(zoneLabels, label)
			labelToZone[label] = name
		end

		FruitTab:Dropdown({
			Title = "Zone",
			Desc = "Only collect fruit from this zone",
			Values = zoneLabels,
			Value = ALL_ZONES,
			Callback = function(selected)
				local label = type(selected) == "table" and (selected.Title or selected[1]) or selected
				selectedZone = labelToZone[label]
			end,
		})

		FruitTab:Toggle({
			Title = "Speed Gate",
			Desc = "Skips fruit in zones you're too slow for",
			Value = true,
			Callback = function(state)
				speedGate = state
			end,
		})

		FruitTab:Input({
			Title = "Monster Distance",
			Desc = "Raise if you get caught, lower if it waits too long",
			Value = tostring(monsterDistance),
			Placeholder = "30",
			Callback = function(text)
				local number = tonumber(text)
				if number and number >= 0 then
					monsterDistance = number
				else
					notify("Invalid number. Monster Distance is still " .. monsterDistance .. ".")
				end
			end,
		})

		FruitTab:Button({
			Title = "Rescan Monsters",
			Desc = "Use this if it isn't waiting for monsters",
			Callback = function()
				discoverMonsters()
				notify("Found " .. #monsterData .. " monsters.")
			end,
		})

		return function()
			stop("Closed")
			for _, connection in ipairs(connections) do
				connection:Disconnect()
			end
		end
	end

	-- If the farm fails to load, the rest of the hub still works
	local stopFruitFarm = nil
	local farmOk, farmResult = pcall(setupFruitFarm)
	if farmOk then
		stopFruitFarm = farmResult
	else
		warn("[FruitFarm] Failed to load:", farmResult)
		notify("Fruit Farm failed to load. Check the console (F9).")
	end

	-- ==========================================
	-- CLEANUP
	-- ==========================================

	local function shutdown()
		alive = false
		if stopFruitFarm then
			pcall(stopFruitFarm)
			stopFruitFarm = nil
		end
	end

	-- Unlocks movement if the window is closed for good
	pcall(function() Window:OnDestroy(shutdown) end)

	-- Stops the loops and closes the old window if the hub is run again
	_G.JamiHubCleanup = function()
		shutdown()
		pcall(function() Window:Destroy() end)
	end
end
