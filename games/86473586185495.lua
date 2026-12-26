return function(ctx)
	local WindUI = ctx.WindUI
	local Window = ctx.Window
	local player = ctx.player

	local ReplicatedStorage = game:GetService("ReplicatedStorage")

	-- 1. Game Modules
	local EggGame = ReplicatedStorage:WaitForChild("EggGame", 15)
	local Remotes = EggGame and EggGame:WaitForChild("Remotes", 15)
	local Market = Remotes and Remotes:WaitForChild("Market", 15)
	local configModule = EggGame and EggGame:WaitForChild("Config", 15)
	if not Market or not configModule then error("Market remote or Config not found") end

	local TrainUpgrade = Remotes:WaitForChild("TrainUpgrade", 5)
	local UpgradeIncubator = Remotes:WaitForChild("UpgradeIncubator", 5)

	local Config = require(configModule)
	local okShared, Shared = pcall(function()
		return require(ReplicatedStorage:WaitForChild("Shared", 10):WaitForChild("Config", 10))
	end)
	local MarketCfg = okShared and type(Shared) == "table" and Shared.Market or {}
	local CURRENCY = MarketCfg.CashOff and "Points" or "Cash"
	local MIN_PRICE = tonumber(MarketCfg.MinPrice) or 1
	local MAX_LISTINGS = tonumber(MarketCfg.MaxListings) or 10

	-- Running the hub again, or closing it, stops this copy's loops
	local env = getgenv and getgenv() or _G
	local session = {}
	env.JamisMarketSniper = session
	local function alive()
		return env.JamisMarketSniper == session
	end
	if Window.OnDestroy then
		Window:OnDestroy(function()
			if alive() then env.JamisMarketSniper = nil end
		end)
	end

	-- 2. Categories and Settings
	local KINDS = { "Pet", "Egg", "Fruit" }
	local KIND_INFO = {
		Pet = { Title = "Pets", Icon = "paw-print", List = "Rarities" },
		Egg = { Title = "Eggs", Icon = "egg", List = "Eggs" },
		Fruit = { Title = "Fruits", Icon = "apple", List = "Fruits" },
	}
	local CATS = { Pet = Config.Tiers or { "Celestial", "Cosmic" }, Egg = {}, Fruit = {} }
	for _, egg in Config.Eggs or {} do table.insert(CATS.Egg, egg.Key) end
	for _, fruit in Config.Fruits or {} do table.insert(CATS.Fruit, fruit.Name) end

	local MUTATIONS = {}
	for _, m in Config.Mutations or {} do
		local name = type(m) == "table" and m.Name or m
		if type(name) == "string" and name ~= "Normal" then table.insert(MUTATIONS, name) end
	end

	local function kindSettings(on, cats)
		return { on = on, maxPrice = 50, minIncome = 0, mutatedOnly = false, cats = cats, muts = {} }
	end

	local settings = {
		on = false,
		kinds = {
			Pet = kindSettings(true, { Celestial = true, Cosmic = true }),
			Egg = kindSettings(false, {}),
			Fruit = kindSettings(false, {}),
		},
		autoSell = false,
		markupMode = "pct", -- "pct" = % on top of price paid, "add" = flat amount
		markupPct = 20,
		markupAdd = 5,
		autoRelist = false,
		relistEvery = 10, -- minutes
	}

	-- 3. Helpers
	local SUFFIXES = {
		"K", "M", "B", "T", "Qa", "Qi", "Sx", "Sp", "Oc", "No", "Dc", "Ud", "Dd", "Td", "Qad", "Qid",
		"Sxd", "Spd", "Ocd", "Nod", "Vg", "UVg", "DVg", "TVg", "QaVg", "QiVg", "SxVg", "SpVg", "OcVg", "NoVg", "Tg",
	}
	local SUFFIX = {}
	for i, sfx in SUFFIXES do SUFFIX[sfx:lower()] = 10 ^ (3 * i) end

	local function parseNumber(value)
		local clean = tostring(value):lower():gsub("[%s,$]", "")
		local digits, suffix = clean:match("^([%d%.]+)(%a*)$")
		local num = tonumber(digits)
		if not num then return nil end
		if suffix == "" then return num end
		return SUFFIX[suffix] and num * SUFFIX[suffix] or nil
	end

	local function format(fn, n)
		local ok, s = pcall(function() return Config[fn](n) end)
		return ok and s or tostring(n)
	end
	local function money(n) return format("formatCash", n) end
	local function amount(n)
		return CURRENCY == "Points" and format("formatNumber", n) or money(n)
	end

	local function balance()
		if CURRENCY == "Points" then return tonumber(player:GetAttribute("TimePoints")) or 0 end
		local wallet = player:FindFirstChild("Wallet")
		local cash = wallet and wallet:FindFirstChild("Cash")
		return cash and cash.Value or 0
	end

	local function income(e)
		local ok, v = pcall(function()
			return Config.petIncome(e.Tier, e.Mutation or "Normal", tonumber(e.Giant) or 0, e.Name)
		end)
		return ok and tonumber(v) or 0
	end

	local function ask(...)
		local ok, r = pcall(Market.InvokeServer, Market, ...)
		return ok and type(r) == "table" and r or nil
	end

	local WHY = {
		Gone = "taken", PriceUp = "price up", Later = "busy", Poor = "no " .. CURRENCY,
		Refunded = "refunded", Bad = "gone", Full = MAX_LISTINGS .. " listings max", Pending = "busy",
	}
	local function why(r) return r and (WHY[r.code] or tostring(r.code)) or "no answer" end
	local function isBusy(r) return r ~= nil and (r.code == "Later" or r.code == "Pending") end

	-- "Shiny+Wet+Gold Qilin" -> "Qilin +3"
	local function itemName(name, mutation)
		local n = (mutation and mutation ~= "Normal") and #string.split(mutation, "+") or 0
		return tostring(name) .. (n > 0 and (" +" .. n) or "")
	end

	-- 4. UI Helpers
	local function numberInput(tab, title, desc, value, minimum, onChange)
		tab:Input({
			Title = title,
			Desc = desc,
			Value = tostring(value),
			Placeholder = "e.g. 50, 2.5K, 1M",
			Callback = function(raw)
				local n = parseNumber(raw)
				if n and n >= minimum then
					onChange(n)
				else
					WindUI:Notify({ Title = "Invalid number", Content = title .. " was not changed.", Duration = 3 })
				end
			end,
		})
	end

	local function optionName(option)
		return type(option) == "table" and option.Title or option
	end

	local function multiDropdown(tab, title, desc, values, selected, onChange)
		local initial = {}
		for _, name in values do
			if selected[name] then table.insert(initial, name) end
		end
		tab:Dropdown({
			Title = title,
			Desc = desc,
			Values = values,
			Value = initial,
			Multi = true,
			AllowNone = true,
			SearchBarEnabled = true,
			Callback = function(options)
				local set = {}
				for _, option in type(options) == "table" and options or { options } do
					local name = optionName(option)
					if name then set[name] = true end
				end
				onChange(set)
			end,
		})
	end

	-- Updates a paragraph only when its text changes
	local function statusSetter(paragraph, current)
		return function(str)
			if str == current then return end
			current = str
			pcall(function() paragraph:SetDesc(str) end)
		end
	end

	-- 5. Sniper Tab
	local SniperTab = Window:Tab({ Title = "Market Sniper", Icon = "crosshair" })

	local setStatus = statusSetter(SniperTab:Paragraph({ Title = "Status", Desc = "Off" }), "Off")

	SniperTab:Toggle({
		Title = "Auto Buy",
		Desc = "Buys listings that match your Pets, Eggs and Fruits filters",
		Value = settings.on,
		Callback = function(on) settings.on = on end,
	})

	local setHistory = statusSetter(SniperTab:Paragraph({ Title = "History", Desc = "Nothing yet" }), "Nothing yet")
	local historyLines = {}
	local HISTORY_MAX = 15
	local function history(word, name, price, note)
		local line = ("%s  %s  %s"):format(os.date("%H:%M"), word, name)
		if price then line ..= "  " .. amount(price) end
		if note then line ..= "  (" .. note .. ")" end
		table.insert(historyLines, 1, line)
		historyLines[HISTORY_MAX + 1] = nil
		setHistory(table.concat(historyLines, "\n"))
	end

	-- 6. Pets / Eggs / Fruits Tabs
	for _, kind in KINDS do
		local k = settings.kinds[kind]
		local info = KIND_INFO[kind]
		local Tab = Window:Tab({ Title = info.Title, Icon = info.Icon })

		Tab:Toggle({
			Title = "Buy " .. info.Title,
			Desc = "Include " .. info.Title:lower() .. " when Auto Buy is on",
			Value = k.on,
			Callback = function(on) k.on = on end,
		})

		numberInput(Tab, "Max Price", "Most you pay for one, in " .. CURRENCY, k.maxPrice, 0, function(n)
			k.maxPrice = n
		end)

		if kind == "Pet" then
			numberInput(Tab, "Min Income", "Least $/s, suffixes work (2.5M, 1Qa)", k.minIncome, 0, function(n)
				k.minIncome = n
			end)
		end

		multiDropdown(Tab, info.List, "What to watch", CATS[kind], k.cats, function(set) k.cats = set end)

		Tab:Toggle({
			Title = "Only Mutated",
			Desc = "Skip items without a mutation",
			Value = k.mutatedOnly,
			Callback = function(on) k.mutatedOnly = on end,
		})

		multiDropdown(Tab, "Mutations", "Needs at least one of these (none = any)", MUTATIONS, k.muts, function(set)
			k.muts = set
		end)
	end

	-- 7. Selling Tab
	local SellTab = Window:Tab({ Title = "Selling", Icon = "tag" })

	local setSell = statusSetter(SellTab:Paragraph({ Title = "Auto Sell Status", Desc = "Off" }), "Off")

	SellTab:Toggle({
		Title = "Auto Sell Bought",
		Desc = "Lists everything the sniper bought with your markup",
		Value = settings.autoSell,
		Callback = function(on) settings.autoSell = on end,
	})

	SellTab:Dropdown({
		Title = "Markup Type",
		Values = { "Percent", "Flat Amount" },
		Value = "Percent",
		Callback = function(option)
			settings.markupMode = optionName(option) == "Flat Amount" and "add" or "pct"
		end,
	})

	numberInput(SellTab, "Markup %", "Used when type is Percent", settings.markupPct, 0, function(n)
		settings.markupPct = n
	end)

	numberInput(SellTab, "Markup Amount", "Used when type is Flat Amount", settings.markupAdd, 0, function(n)
		settings.markupAdd = n
	end)

	SellTab:Toggle({
		Title = "Auto Relist",
		Desc = "Cancels your listings and puts them back at the same price",
		Value = settings.autoRelist,
		Callback = function(on) settings.autoRelist = on end,
	})

	numberInput(SellTab, "Relist Every", "Minutes between rounds (minimum 1)", settings.relistEvery, 1, function(n)
		settings.relistEvery = n
	end)

	SellTab:Paragraph({
		Title = "Market Fees",
		Desc = ("Game takes %g%% + %g%%"):format(
			(tonumber(MarketCfg.ListFee) or 0) * 100,
			(tonumber(MarketCfg.Tax) or 0) * 100
		),
	})

	-- 8. Inventory
	local function sellPrice(paid)
		local price = settings.markupMode == "pct"
			and math.floor(paid * (1 + settings.markupPct / 100))
			or math.floor(paid + settings.markupAdd)
		local max = MarketCfg.MaxPrice
		if type(max) == "table" then max = max[CURRENCY] end
		return math.clamp(price, MIN_PRICE, tonumber(max) or math.huge)
	end

	-- Sell handle: PetId for pets, EggId for eggs, the Tool itself for fruits
	local function handleOf(kind, tool)
		if not tool:IsA("Tool") then return nil end
		if kind == "Pet" then return tool:GetAttribute("PetId") end
		if kind == "Egg" then return tool:GetAttribute("EggId") end
		if tool:GetAttribute("Fruit") and tool:GetAttribute("Secured") == true
			and tool:GetAttribute("GiantEggId") == nil then
			return tool
		end
		return nil
	end

	local function itemTools(kind)
		local found = {}
		local function collect(root)
			if not root then return end
			for _, tool in root:GetChildren() do
				local handle = handleOf(kind, tool)
				if handle then found[handle] = tool end
			end
		end
		collect(player:FindFirstChildOfClass("Backpack"))
		collect(player.Character)
		return found
	end

	-- strict also compares mutation and giant, so relisting finds the exact item
	local function sameItem(kind, tool, item, strict)
		local ok, mutation, giant
		if kind == "Pet" then
			ok = tool:GetAttribute("PetSpecies") == item.Name and tool:GetAttribute("PetTier") == item.Tier
			mutation, giant = tool:GetAttribute("PetMutation"), tool:GetAttribute("PetGiant")
		elseif kind == "Egg" then
			ok = true -- egg Tools don't keep the market name, a new EggId is enough
			mutation, giant = tool:GetAttribute("EggMutation"), tool:GetAttribute("EggGiant")
		else
			ok = tool:GetAttribute("Fruit") == item.Name
			mutation, giant = tool:GetAttribute("Mutation"), tool:GetAttribute("Giant")
		end
		if ok and strict then
			ok = (mutation or "Normal") == (item.Mutation or "Normal")
				and (tonumber(giant) or 0) == (tonumber(item.Giant) or 0)
		end
		return ok
	end

	-- 9. Auto Sell (bought items can arrive over a minute late, so they queue)
	local pending, claimed = {}, {}
	local WAIT_LIMIT = 15 * 60
	local priority = 0 -- above 0 = the sniper pauses so selling gets through

	local function askFirst(...)
		priority += 1
		local r
		for _ = 1, 8 do
			r = ask(...)
			if not isBusy(r) then break end
			task.wait(0.3)
		end
		priority -= 1
		return r
	end

	local function sellPending()
		if #pending == 0 then
			setSell("Nothing to sell: no items bought since the script started")
			return
		end

		local mine = askFirst("mine", true)
		for _, item in mine and mine.inbox or {} do askFirst("collect", item.Index) end

		local note = "waiting for items to arrive"
		local tools = {}
		for i = #pending, 1, -1 do
			if not (alive() and settings.autoSell) then return end
			local p = pending[i]
			local name = itemName(p.e.Name, p.e.Mutation)
			tools[p.kind] = tools[p.kind] or itemTools(p.kind)

			local handle
			for h, tool in tools[p.kind] do
				if not p.before[h] and not claimed[h] and sameItem(p.kind, tool, p.e) then
					handle = h
					break
				end
			end

			if handle then
				local price = sellPrice(p.e.Price)
				local r = askFirst("sell", handle, p.kind, CURRENCY, price)
				if r and r.ok then
					claimed[handle] = true
					table.remove(pending, i)
					history("Listed", name, price)
				elseif r and r.code == "Full" then
					note = "listing slots are full, will retry"
					break
				elseif r == nil or isBusy(r) then
					note = "market busy, will retry"
				else
					table.remove(pending, i)
					history("Failed", name, price, "sell: " .. why(r))
				end
				task.wait(0.5)
			elseif os.clock() - p.at > WAIT_LIMIT then
				table.remove(pending, i)
				history("Failed", name, nil, "never arrived")
			end
		end
		setSell(#pending > 0 and (#pending .. " in queue, " .. note) or "Everything is listed")
	end

	task.spawn(function()
		while alive() do
			if settings.autoSell then
				local ok, err = pcall(sellPending)
				if not ok then
					warn("[Sniper] Auto sell error:", err)
					setSell("Error: " .. tostring(err))
				end
			else
				setSell("Off")
			end
			task.wait(3)
		end
	end)

	-- 10. Auto Relist
	local function relist(listing)
		local item = listing.Item
		local kind = item.Kind
		local name = itemName(item.Name, item.Mutation)
		local before = itemTools(kind)

		local c = askFirst("cancel", listing.Id)
		if not (c and c.code == "Returned") then
			if not (c and c.code == "Sold") then
				history("Failed", name, listing.Price, "relist: " .. why(c))
			end
			return
		end

		local handle
		for _ = 1, 60 do
			for h, tool in itemTools(kind) do
				if not before[h] and sameItem(kind, tool, item, true) then
					handle = h
					break
				end
			end
			if handle or not alive() then break end
			task.wait(2)
		end
		if not handle then
			history("Failed", name, listing.Price, "relist: did not come back")
			return
		end

		claimed[handle] = true
		local r = askFirst("sell", handle, kind, listing.Currency or CURRENCY, listing.Price)
		if r and r.ok then
			history("Relisted", name, listing.Price)
		else
			history("Failed", name, listing.Price, "relist: " .. why(r))
		end
	end

	task.spawn(function()
		local last = -math.huge -- first round runs as soon as it's turned on
		while alive() do
			if not settings.autoRelist then
				last = -math.huge
			elseif os.clock() - last >= settings.relistEvery * 60 then
				last = os.clock()
				local mine = askFirst("mine", true)
				for _, listing in mine and mine.listings or {} do
					if not (alive() and settings.autoRelist) then break end
					if listing.Step == "Open" and listing.Item and CATS[listing.Item.Kind] then
						local ok, err = pcall(relist, listing)
						if not ok then warn("[Sniper] Relist error:", err) end
						task.wait(1.5)
					end
				end
			end
			task.wait(2)
		end
	end)

	-- 11. Auto Buy (fast)
	local MIN_GAP = 0.2 -- 5 scans/s, leaves room for buys under the 6/s limit
	local MAX_GAP = 1.5 -- slowest, when the market keeps saying busy
	local MAX_IN_FLIGHT = 3 -- scans waiting for a reply at once
	local BUY_TRIES = 6 -- quick retries when a buy gets "busy"

	local tried = {}
	local gap = MIN_GAP -- adjusts itself
	local inFlight = 0
	local lastBackoff = 0
	local buying, buyStart = 0, 0

	local function wanted(e, kind)
		local k = settings.kinds[kind]
		if e.Mine or type(e.Id) ~= "string" or tried[e.Id] then return false end
		if (tonumber(e.Price) or math.huge) > k.maxPrice then return false end
		if k.mutatedOnly and (e.Mutation == nil or e.Mutation == "Normal") then return false end
		if next(k.muts) then
			local has = false
			for _, m in string.split(e.Mutation or "", "+") do
				if k.muts[m] then has = true break end
			end
			if not has then return false end
		end
		return kind ~= "Pet" or income(e) >= k.minIncome
	end

	local function buyFrom(entries, kind)
		for _, e in entries do
			if not (alive() and settings.on and settings.kinds[kind].on) then return end
			if wanted(e, kind) then
				if balance() < e.Price then
					setStatus("Not enough " .. CURRENCY .. " for " .. tostring(e.Name))
					return -- sorted by price, the rest costs more
				end

				tried[e.Id] = true
				local before = itemTools(kind)
				local r
				for _ = 1, BUY_TRIES do
					r = ask("buy", e.Id, CURRENCY, e.Price)
					if not isBusy(r) or not (alive() and settings.on) then break end
					task.wait(0.2)
				end
				if isBusy(r) then
					tried[e.Id] = nil -- still busy: try again on a later scan
					return
				end

				local name = itemName(e.Name, e.Mutation)
				if r and r.ok and r.code ~= "Refunded" then
					history("Bought", name, e.Price, kind == "Pet" and (money(income(e)) .. "/s") or kind)
					-- queued even with Auto Sell off, so turning it on later still sells it
					table.insert(pending, { e = e, kind = kind, before = before, at = os.clock() })
				else
					history("Missed", name, e.Price, why(r))
				end
			end
		end
	end

	local function backOff()
		if os.clock() - lastBackoff < 0.5 then return end -- one slowdown per burst
		lastBackoff = os.clock()
		gap = math.min(MAX_GAP, gap * 1.5)
	end

	local function scan(kind, cat)
		inFlight += 1
		local released = false
		local function release()
			if released then return end
			released = true
			inFlight -= 1
		end
		task.delay(5, release) -- a lost reply can't block scanning

		local list = ask("list", kind, CURRENCY, cat, 1) -- page 1 = cheapest
		release()

		if list and list.ok and type(list.entries) == "table" then
			gap = math.max(MIN_GAP, gap * 0.97)
			setStatus(("Watching | %s %s | %s | every %.2fs"):format(amount(balance()), CURRENCY, cat, gap))
			buying += 1
			buyStart = os.clock()
			local ok, err = pcall(buyFrom, list.entries, kind)
			buying -= 1
			if not ok then warn("[Sniper] Buy error:", err) end
		else
			backOff()
			if list and list.code == "Later" then setStatus("Market is busy, slowing down...") end
		end
	end

	local function activeTargets()
		local targets = {}
		for _, kind in KINDS do
			local k = settings.kinds[kind]
			if k.on then
				for _, cat in CATS[kind] do
					if k.cats[cat] then table.insert(targets, { kind = kind, cat = cat }) end
				end
			end
		end
		return targets
	end

	task.spawn(function()
		local index = 0
		while alive() do
			if not settings.on then
				setStatus("Off")
				task.wait(0.25)
				continue
			end

			local targets = activeTargets()
			if #targets == 0 then
				setStatus("Nothing to buy: turn on a kind and pick something in its list")
				task.wait(0.25)
				continue
			end

			-- scanning pauses while a buy or a sell is being sent
			local buyActive = buying > 0 and os.clock() - buyStart < 3
			if inFlight < MAX_IN_FLIGHT and not buyActive and priority == 0 then
				index = index % #targets + 1
				local target = targets[index]
				task.spawn(scan, target.kind, target.cat)
				task.wait(gap)
			else
				task.wait()
			end
		end
	end)

	-- 12. Upgrades Tab
	local MAX_INCUBATORS = type(Config.IncubatorPrices) == "table" and #Config.IncubatorPrices or 0
	if MAX_INCUBATORS == 0 then MAX_INCUBATORS = 4 end
	local upgrades = { train = false, incubators = false }

	local UpgradesTab = Window:Tab({ Title = "Upgrades", Icon = "trending-up" })

	UpgradesTab:Toggle({
		Title = "Auto Upgrade Train",
		Desc = TrainUpgrade and "Tries to upgrade the train every second" or "TrainUpgrade remote not found",
		Value = false,
		Callback = function(on) upgrades.train = on end,
	})

	UpgradesTab:Toggle({
		Title = "Auto Upgrade Incubators",
		Desc = UpgradeIncubator and ("Upgrades incubators 1 to " .. MAX_INCUBATORS) or "UpgradeIncubator remote not found",
		Value = false,
		Callback = function(on) upgrades.incubators = on end,
	})

	task.spawn(function()
		while alive() do
			if upgrades.train and TrainUpgrade then
				TrainUpgrade:FireServer()
			end
			if upgrades.incubators and UpgradeIncubator then
				for i = 1, MAX_INCUBATORS do
					if not (alive() and upgrades.incubators) then break end
					UpgradeIncubator:FireServer(i)
					task.wait(0.25)
				end
			end
			task.wait(1)
		end
	end)
end
