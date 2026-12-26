return function(ctx)
	local WindUI = ctx.WindUI
	local Window = ctx.Window
	local player = ctx.player
	local HttpService = ctx.HttpService

	local ReplicatedStorage = game:GetService("ReplicatedStorage")

	-- Coloured status and history. Set to false if you see raw <font> tags
	local RICH_TEXT = true

	-- 1. Game Modules
	local EggGame = ReplicatedStorage:WaitForChild("EggGame", 15)
	local Remotes = EggGame and EggGame:WaitForChild("Remotes", 15)
	local Market = Remotes and Remotes:WaitForChild("Market", 15)
	local configModule = EggGame and EggGame:WaitForChild("Config", 15)
	if not Market or not configModule then error("Market remote or Config not found") end

	local Config = require(configModule)
	local okShared, Shared = pcall(function()
		return require(ReplicatedStorage:WaitForChild("Shared", 10):WaitForChild("Config", 10))
	end)
	local MarketCfg = okShared and type(Shared) == "table" and Shared.Market or {}
	local CURRENCY = MarketCfg.CashOff and "Points" or "Cash"
	local MIN_PRICE = tonumber(MarketCfg.MinPrice) or 1
	local MAX_LISTINGS = tonumber(MarketCfg.MaxListings) or 10
	local PAGE_SIZE = tonumber(MarketCfg.PageSize) or 20
	local DURATION = tonumber(MarketCfg.Duration) or 259200 -- how long a listing lasts
	local LIST_FEE = tonumber(MarketCfg.ListFee) or 0
	local TAX = tonumber(MarketCfg.Tax) or 0
	local KEEP = 1 - LIST_FEE - TAX -- share of a sale you keep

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

	-- 2. Categories and Settings (edit the defaults here, they reset on every run)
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

	local function kindSettings(on, maxPrice, cats)
		return { on = on, maxPrice = maxPrice, minIncome = 0, mutatedOnly = false, cats = cats, muts = {} }
	end

	local settings = {
		on = false,
		kinds = {
			Pet = kindSettings(true, 36, { Celestial = true, Supreme = true, Secret = true }),
			Egg = kindSettings(false, 50, {}),
			Fruit = kindSettings(false, 50, {}),
		},
		smart = true,
		minProfit = 15, -- % left after fees
		minGain = 8, -- least profit per item, in Points
		minDemand = 2, -- recent sales needed, unless the listings are fresh (0 = ignore demand)
		maxHold = 2, -- most unsold copies of the same item
		maxWaiting = 3, -- stop buying when this many are waiting for a slot
		reserve = 0, -- never spend below this balance
		keepIncome = 1e18, -- keep pets earning this much or more (1Qi, 0 = off)
		keepMax = 36, -- most you'd pay for a pet to keep
		autoSell = false,
		smartSell = true, -- list at the going price instead of the markup
		dropStuck = true, -- lower prices that don't sell while others wait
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

	-- 1e18 -> "1Qi", in a form parseNumber can read back
	local function shortNumber(n)
		for i = #SUFFIXES, 1, -1 do
			local size = 10 ^ (3 * i)
			if n >= size then return ("%g%s"):format(n / size, SUFFIXES[i]) end
		end
		return ("%g"):format(n)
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

	-- A pet's income never changes, so each one is only worked out once
	local incomeCache = {}
	local function income(e)
		local key = ("%s|%s|%s|%s"):format(
			tostring(e.Tier), tostring(e.Name), tostring(e.Mutation or "Normal"), tostring(tonumber(e.Giant) or 0)
		)
		local cached = incomeCache[key]
		if cached then return cached end
		local ok, v = pcall(function()
			return Config.petIncome(e.Tier, e.Mutation or "Normal", tonumber(e.Giant) or 0, e.Name)
		end)
		v = ok and tonumber(v)
		if v then incomeCache[key] = v end
		return v or 0
	end

	-- Pets good enough to keep instead of sell
	local function isKeeper(kind, e)
		return kind == "Pet" and settings.keepIncome > 0 and income(e) >= settings.keepIncome
	end

	local function ask(...)
		local ok, r = pcall(Market.InvokeServer, Market, ...)
		return ok and type(r) == "table" and r or nil
	end

	local WHY = {
		Gone = "taken", PriceUp = "price up", Later = "busy", Poor = "no " .. CURRENCY, Busy = "busy",
		Refunded = "refunded", Bad = "gone", Full = MAX_LISTINGS .. " listings max", Pending = "busy",
		Saving = "game is saving",
	}
	local BUSY = { Later = true, Pending = true, Busy = true, Saving = true } -- "wait", not "no"
	local function why(r) return r and (WHY[r.code] or tostring(r.code)) or "no answer" end
	local function isBusy(r) return r ~= nil and BUSY[r.code] == true end

	-- "Shiny+Wet+Gold Qilin" -> "Qilin +3"
	local function itemName(name, mutation)
		local n = (mutation and mutation ~= "Normal") and #string.split(mutation, "+") or 0
		return tostring(name) .. (n > 0 and (" +" .. n) or "")
	end

	-- "Wet+Shiny" and "Shiny+Wet" count as the same
	local function mutationKey(mutation)
		local parts = string.split(mutation or "Normal", "+")
		table.sort(parts)
		return table.concat(parts, "+")
	end

	-- Identical items share a key
	local function itemKey(kind, e)
		return table.concat({
			tostring(kind), kind == "Pet" and tostring(e.Tier) or "", tostring(e.Name),
			mutationKey(e.Mutation), tostring(tonumber(e.Giant) or 0),
		}, "|")
	end

	-- Same species, any mutation or size
	local function speciesKey(kind, e)
		return table.concat({ "*", tostring(kind), kind == "Pet" and tostring(e.Tier) or "", tostring(e.Name) }, "|")
	end

	-- 4. UI Helpers
	local GREY, GREEN, AMBER, RED = "#7a7a8c", "#5fd68a", "#f0b450", "#e06c6c"

	local function colored(str, hex)
		return RICH_TEXT and ('<font color="%s">%s</font>'):format(hex, str) or str
	end

	local function invalid(title)
		WindUI:Notify({ Title = "Invalid number", Content = title .. " was not changed.", Duration = 3 })
	end

	local function numberInput(tab, title, desc, value, minimum, onChange)
		return tab:Input({
			Title = title,
			Desc = desc,
			Value = tostring(value),
			Placeholder = "e.g. 50, 2.5K, 1M",
			Callback = function(raw)
				local n = parseNumber(raw)
				if n and n >= minimum then onChange(n) else invalid(title) end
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

	-- A number plus a suffix picked from a list. Typing the suffix (2.5M) works too
	local function suffixInput(tab, title, desc, onChange)
		local raw, multiplier = "0", 1
		local function apply()
			local n = parseNumber(raw)
			if not n then return false end
			onChange(raw:find("%a") and n or n * multiplier)
			return true
		end

		tab:Input({
			Title = title,
			Desc = desc,
			Value = "0",
			Placeholder = "e.g. 2.5",
			Callback = function(text)
				local previous = raw
				raw = tostring(text)
				if not apply() then
					raw = previous
					invalid(title)
				end
			end,
		})

		local values = { "None" }
		for _, sfx in SUFFIXES do table.insert(values, sfx) end
		tab:Dropdown({
			Title = title .. " Suffix",
			Desc = "Multiplies the number above (ignored if you typed a suffix)",
			Values = values,
			Value = "None",
			SearchBarEnabled = true,
			Callback = function(option)
				local name = optionName(option)
				multiplier = name and SUFFIX[name:lower()] or 1
				apply()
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

	-- Dot: green while watching, amber when busy or short on points, grey when off
	local setStatusText = statusSetter(SniperTab:Paragraph({ Title = "Status", Desc = "Off" }), "Off")
	local function setStatus(str)
		local dot = GREY
		if str:find("^Watching") then
			dot = GREEN
		elseif str:find("busy") or str:find("Not enough") or str:find("Nothing") or str:find("Paused") then
			dot = AMBER
		end
		setStatusText(colored("●", dot) .. " " .. str)
	end
	setStatus("Off")

	SniperTab:Toggle({
		Title = "Auto Buy",
		Desc = "Scans the market and buys what matches your filters",
		Value = settings.on,
		Callback = function(on) settings.on = on end,
	})

	SniperTab:Toggle({
		Title = "Smart Deals",
		Desc = "Only buys underpriced items that are actually selling",
		Value = settings.smart,
		Callback = function(on) settings.smart = on end,
	})

	numberInput(SniperTab, "Min Profit %", "Smart Deals: profit left after fees", settings.minProfit, 0, function(n)
		settings.minProfit = n
	end)

	numberInput(SniperTab, "Min Profit Points", "Smart Deals: least " .. CURRENCY .. " to make per item", settings.minGain, 0, function(n)
		settings.minGain = n
	end)

	numberInput(SniperTab, "Min Demand", "Smart Deals: sales in 24h, skipped if listings are fresh (0 = ignore)", settings.minDemand, 0, function(n)
		settings.minDemand = n
	end)

	numberInput(SniperTab, "Max Unsold Copies", "Smart Deals: stop buying an item once you hold this many", settings.maxHold, 1, function(n)
		settings.maxHold = n
	end)

	numberInput(SniperTab, "Max Waiting To Sell", "Stops buying when this many items have no slot", settings.maxWaiting, 1, function(n)
		settings.maxWaiting = n
	end)

	numberInput(SniperTab, "Keep Balance", CURRENCY .. " the sniper will never spend", settings.reserve, 0, function(n)
		settings.reserve = n
	end)

	-- Which kinds are being bought, and how much is ticked in each
	local setBuying = statusSetter(SniperTab:Paragraph({ Title = "Buying", Desc = "Nothing" }), "Nothing")
	local function count(set)
		local n = 0
		for _ in set do n += 1 end
		return n
	end
	local function refreshBuying()
		local parts = {}
		for _, kind in KINDS do
			local k = settings.kinds[kind]
			if k.on then
				local muts = count(k.muts)
				table.insert(parts, ("%s (%d ticked%s)"):format(
					KIND_INFO[kind].Title, count(k.cats), muts > 0 and (", " .. muts .. " mutations") or ""
				))
			end
		end
		setBuying(#parts > 0 and table.concat(parts, ", ") or "Nothing")
	end
	refreshBuying()

	local setInsight = statusSetter(
		SniperTab:Paragraph({ Title = "Selling Fast (24h)", Desc = "Still learning" }), "Still learning"
	)

	-- Every buy try and every sell, newest on top
	local setHistory = statusSetter(SniperTab:Paragraph({ Title = "History", Desc = "Nothing yet" }), "Nothing yet")
	local historyLines = {}
	local HISTORY_MAX = 50
	local WORD_COLOR = {
		Bought = GREEN, Kept = AMBER, Listed = "#8b70ff", Relisted = "#8b70ff", Missed = GREY, Failed = RED,
	}
	local function history(word, name, price, note)
		local line = ("%s   %s   %s"):format(
			colored(os.date("%H:%M"), "#73737d"), colored(word, WORD_COLOR[word] or "#ebebf0"), name
		)
		local extra = (price and amount(price) or "") .. (note and ("   " .. note) or "")
		if extra ~= "" then line ..= "   " .. colored(extra, "#73737d") end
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
			Callback = function(on)
				k.on = on
				refreshBuying()
			end,
		})

		Tab:Toggle({
			Title = "Only Mutated",
			Desc = "Skip items without a mutation",
			Value = k.mutatedOnly,
			Callback = function(on) k.mutatedOnly = on end,
		})

		numberInput(Tab, "Max Price", "Most you pay for one, in " .. CURRENCY, k.maxPrice, 0, function(n)
			k.maxPrice = n
		end)

		if kind == "Pet" then
			numberInput(Tab, "Keep If Earns", "Never auto sells pets making this much $/s, e.g. 1Qi (0 = off)", shortNumber(settings.keepIncome), 0, function(n)
				settings.keepIncome = n
			end)

			numberInput(Tab, "Keep Max Price", "Most you'd pay for a pet to keep", settings.keepMax, 0, function(n)
				settings.keepMax = n
			end)

			suffixInput(Tab, "Min Income", "Least $/s a pet must make", function(n) k.minIncome = n end)
		end

		multiDropdown(Tab, info.List, "What to watch", CATS[kind], k.cats, function(set)
			k.cats = set
			refreshBuying()
		end)

		multiDropdown(Tab, "Mutations", "Needs at least one of these (none = any)", MUTATIONS, k.muts, function(set)
			k.muts = set
			refreshBuying()
		end)
	end

	-- 7. Selling Tab
	local SellTab = Window:Tab({ Title = "Selling", Icon = "tag" })

	local setProfit = statusSetter(SellTab:Paragraph({ Title = "Profit", Desc = "Loading..." }), "Loading...")
	local setHoldings = statusSetter(SellTab:Paragraph({ Title = "Holdings", Desc = "Loading..." }), "Loading...")
	local setSell = statusSetter(SellTab:Paragraph({ Title = "Sell Queue", Desc = "Off" }), "Off")

	SellTab:Toggle({
		Title = "Auto Sell Bought",
		Desc = "Lists what the sniper bought, never below break-even",
		Value = settings.autoSell,
		Callback = function(on) settings.autoSell = on end,
	})

	SellTab:Toggle({
		Title = "Smart Price",
		Desc = "Matches the going price, otherwise uses your markup",
		Value = settings.smartSell,
		Callback = function(on) settings.smartSell = on end,
	})

	SellTab:Toggle({
		Title = "Drop Stuck Prices",
		Desc = "Lowers a price 8% every 3 minutes while others wait, never below break-even",
		Value = settings.dropStuck,
		Callback = function(on) settings.dropStuck = on end,
	})

	do
		local MARKUP = {
			pct = { Title = "Markup %", Desc = "Percent added on top of what you paid", Key = "markupPct" },
			add = { Title = "Markup Amount", Desc = CURRENCY .. " added on top of what you paid", Key = "markupAdd" },
		}
		local MarkupInput

		SellTab:Dropdown({
			Title = "Markup Type",
			Values = { "Percent", "Flat Amount" },
			Value = settings.markupMode == "add" and "Flat Amount" or "Percent",
			Callback = function(option)
				settings.markupMode = optionName(option) == "Flat Amount" and "add" or "pct"
				if not MarkupInput then return end
				local info = MARKUP[settings.markupMode]
				pcall(function()
					MarkupInput:SetTitle(info.Title)
					MarkupInput:SetDesc(info.Desc)
					MarkupInput:Set(tostring(settings[info.Key]))
				end)
			end,
		})

		local startMarkup = MARKUP[settings.markupMode]
		MarkupInput = SellTab:Input({
			Title = startMarkup.Title,
			Desc = startMarkup.Desc,
			Value = tostring(settings[startMarkup.Key]),
			Placeholder = "e.g. 20, 2.5K",
			Callback = function(raw)
				local info = MARKUP[settings.markupMode]
				local n = parseNumber(raw)
				if n and n >= 0 then settings[info.Key] = n else invalid(info.Title) end
			end,
		})
	end

	SellTab:Paragraph({
		Title = "Market Fees",
		Desc = ("Game takes %g%% + %g%%. Mark up at least %d%% to break even."):format(
			LIST_FEE * 100, TAX * 100, math.ceil((1 / KEEP - 1) * 100)
		),
	})

	SellTab:Toggle({
		Title = "Auto Relist",
		Desc = "Cancels your listings and puts them back at the same price",
		Value = settings.autoRelist,
		Callback = function(on) settings.autoRelist = on end,
	})

	numberInput(SellTab, "Relist Every", "Minutes between rounds (minimum 1)", settings.relistEvery, 1, function(n)
		settings.relistEvery = n
	end)

	-- 8. Inventory
	local function clampPrice(price)
		local max = MarketCfg.MaxPrice
		if type(max) == "table" then max = max[CURRENCY] end
		return math.clamp(math.floor(price), MIN_PRICE, tonumber(max) or math.huge)
	end

	local function sellPrice(paid)
		return clampPrice(settings.markupMode == "pct"
			and paid * (1 + settings.markupPct / 100)
			or paid + settings.markupAdd)
	end

	local function breakEven(paid)
		return math.max(MIN_PRICE, math.ceil(paid / KEEP - 1e-9))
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

	-- strict also compares mutation and giant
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
			ok = mutationKey(mutation) == mutationKey(item.Mutation)
				and (tonumber(giant) or 0) == (tonumber(item.Giant) or 0)
		end
		return ok
	end

	-- 9. Market Memory (what sold, for how much, in the last 24 hours)
	local canSave = writefile ~= nil and readfile ~= nil and isfile ~= nil

	local function readJson(file)
		if not canSave then return {} end
		local ok, data = pcall(function()
			return isfile(file) and HttpService:JSONDecode(readfile(file)) or {}
		end)
		return ok and type(data) == "table" and data or {}
	end
	local function writeJson(file, data)
		if not canSave then return end
		local ok, err = pcall(function() writefile(file, HttpService:JSONEncode(data)) end)
		if not ok then warn("[Sniper] Could not save " .. file .. ":", err) end
	end

	local MEMORY_FILE = "JamisMarketMemory.json"
	local MEMORY_TIME = 24 * 60 * 60
	local MEMORY_MAX = 15 -- sales kept per item
	local GONE_WAIT = 30 -- a listing must stay gone this long to count as sold
	local memory = {} -- [key] = { { p = price, at = time, id = listing } }, oldest first
	local memoryDirty = false

	local function pruneMemory()
		local cutoff = os.time() - MEMORY_TIME
		for key, sales in memory do
			while sales[1] and sales[1].at < cutoff do table.remove(sales, 1) end
			if #sales == 0 then memory[key] = nil end
		end
	end

	for key, sales in readJson(MEMORY_FILE) do
		if type(key) == "string" and type(sales) == "table" then
			local list = {}
			for _, sale in sales do
				if type(sale) == "table" and tonumber(sale.p) and tonumber(sale.at) then table.insert(list, sale) end
			end
			memory[key] = list
		end
	end
	pruneMemory()

	local function addSale(key, id, price, at)
		if at < os.time() - MEMORY_TIME then return end
		local sales = memory[key] or {}
		if #sales >= MEMORY_MAX and at <= sales[1].at then return end
		for _, sale in sales do
			if sale.id == id then return end
		end
		table.insert(sales, { p = price, at = at, id = id })
		table.sort(sales, function(a, b) return a.at < b.at end)
		if #sales > MEMORY_MAX then table.remove(sales, 1) end
		memory[key] = sales
		memoryDirty = true
	end

	local function recordSale(kind, e, id, price, at)
		addSale(itemKey(kind, e), id, price, at)
		addSale(speciesKey(kind, e), id, price, at)
	end

	-- The middle recent sale price, only used for the Selling Fast box
	local function typicalSale(key)
		local sales = memory[key]
		if not sales or #sales == 0 then return nil end
		local prices = {}
		for _, sale in sales do table.insert(prices, sale.p) end
		table.sort(prices)
		return prices[math.ceil(#prices / 2)]
	end

	local function demandFor(kind, e)
		local sales = memory[speciesKey(kind, e)]
		return sales and #sales or 0
	end

	local pages = {} -- [kind|category] = { rows = last page seen, at = when }
	local gone, bought = {}, {}

	-- Listing ids start with the seller's user id
	local function sellerOf(id) return tostring(id):match("^(%d+)_") end

	-- Pets compare by income, eggs and fruits by the same mutations
	local function sameOrBetter(other, e, kind)
		if kind == "Pet" then return income(other) >= income(e) end
		return mutationKey(other.Mutation) == mutationKey(e.Mutation)
			and (tonumber(other.Giant) or 0) >= (tonumber(e.Giant) or 0)
	end

	-- Cheapest similar price, ignoring one-off steals. If nothing is as good,
	-- uses the middle price of everything seen
	local function goingPrice(similar, all)
		table.sort(similar)
		table.sort(all)
		local i = 1
		while #similar - i >= 2 and similar[i] < similar[i + 1] * 0.6 do i += 1 end
		return similar[i] or all[math.ceil(#all / 2)]
	end

	-- Adds a page's prices to the two lists goingPrice needs
	local function gatherPrices(e, entries, kind, similar, all)
		for _, other in entries do
			local price = tonumber(other.Price)
			if price and other.Id ~= e.Id and not other.Mine and not bought[other.Id] then
				table.insert(all, price)
				if sameOrBetter(other, e, kind) then table.insert(similar, price) end
			end
		end
	end

	local function floorPrice(e, entries, kind)
		local similar, all = {}, {}
		gatherPrices(e, entries, kind, similar, all)
		return goingPrice(similar, all)
	end

	-- Seconds since a listing went up
	local function ageOf(e) return os.time() - ((tonumber(e.EndsAt) or 0) - DURATION) end

	-- True when the 5 cheapest listings are typically under 10 minutes old
	local function sellsFast(entries)
		local ages = {}
		for i = 1, math.min(5, #entries) do
			if tonumber(entries[i].EndsAt) then table.insert(ages, ageOf(entries[i])) end
		end
		table.sort(ages)
		return #ages > 0 and ages[math.ceil(#ages / 2)] < 600
	end

	-- Going price from the last page the sniper saw, or nil if that's too old
	local function worth(kind, e)
		local page = pages[kind .. "|" .. tostring(kind == "Pet" and e.Tier or e.Name)]
		if not page or os.time() - page.at > 600 then return nil end
		local entries = {}
		for _, row in page.rows do table.insert(entries, row.e) end
		return floorPrice(e, entries, kind)
	end

	-- Compares each page with the last one to spot listings that sold
	local function watchPage(kind, cat, entries)
		if #entries == 0 then return end
		local now = os.time()
		local pageKey = kind .. "|" .. cat
		local previous = pages[pageKey] and pages[pageKey].rows
		local current, highest = {}, 0

		for _, e in entries do
			local price = tonumber(e.Price)
			if type(e.Id) == "string" and price then
				highest = math.max(highest, price)
				gone[e.Id] = nil -- it's back, so it never sold
				local key = itemKey(kind, e)

				-- same item back from the same seller = relisted, not sold
				if previous and not previous[e.Id] then
					for id, g in gone do
						if g.key == key and sellerOf(id) == sellerOf(e.Id) then
							gone[id] = nil
							break
						end
					end
				end
				current[e.Id] = { kind = kind, e = e, key = key, price = price }
			end
		end

		-- on a full page, the priciest rows can drop off without selling
		local full = #entries >= PAGE_SIZE
		for id, old in previous or {} do
			if not current[id] and not old.e.Mine and not bought[id] and not gone[id]
				and (not full or old.price < highest) then
				gone[id] = { kind = old.kind, e = old.e, key = old.key, price = old.price, at = now }
			end
		end
		pages[pageKey] = { rows = current, at = now }

		for id, g in gone do
			if now - g.at >= GONE_WAIT then
				recordSale(g.kind, g.e, id, g.price, g.at)
				gone[id] = nil
			end
		end
	end

	local function refreshInsight()
		local top = {}
		for key, sales in memory do
			if key:sub(1, 1) ~= "*" then table.insert(top, { key = key, n = #sales }) end
		end
		if #top == 0 then return end
		table.sort(top, function(a, b)
			if a.n ~= b.n then return a.n > b.n end
			return a.key < b.key
		end)
		local lines = {}
		for i = 1, math.min(5, #top) do
			local parts = string.split(top[i].key, "|")
			table.insert(lines, ("%s: %d%s sold, about %s"):format(
				itemName(parts[3], parts[4]), top[i].n, top[i].n >= MEMORY_MAX and "+" or "",
				amount(typicalSale(top[i].key))
			))
		end
		setInsight(table.concat(lines, "\n"))
	end

	task.spawn(function()
		while alive() do
			pruneMemory()
			refreshInsight()
			if memoryDirty then
				memoryDirty = false
				writeJson(MEMORY_FILE, memory)
			end
			task.wait(15)
		end
	end)

	-- 10. Profit and Holdings (matches each sale to the oldest buy of the same item)
	local heldCount = {}

	local function tradeSummary(mine)
		local open = {}
		local s = { sold = 0, profit = 0, own = 0, held = {}, heldCost = 0 }
		local log = mine.history or {}
		for i = #log, 1, -1 do -- oldest first
			local t = log[i]
			local paid = tonumber(t.Amount)
			if paid and t.Currency == CURRENCY then
				local key = itemKey(t.Kind, t)
				open[key] = open[key] or {}
				if t.What == "Bought" then
					table.insert(open[key], t)
				elseif t.What == "Sold" then
					local buy = table.remove(open[key], 1)
					if buy then
						s.sold += 1
						s.profit += paid * KEEP - buy.Amount
					else
						s.own += paid * KEEP
					end
				end
			end
		end
		for _, buys in open do
			for _, t in buys do
				table.insert(s.held, t)
				s.heldCost += t.Amount
			end
		end
		table.sort(s.held, function(a, b) return (tonumber(a.At) or 0) > (tonumber(b.At) or 0) end)
		return s
	end

	local function updateProfit(mine)
		if not (mine and type(mine.history) == "table") then return end

		for _, t in mine.history do
			if t.What == "Sold" and t.Currency == CURRENCY and tonumber(t.Amount) and tonumber(t.At) then
				recordSale(t.Kind, t, "own" .. t.At, t.Amount, t.At)
			end
		end

		local s = tradeSummary(mine)
		local value = math.round(s.profit)
		local lines = {
			("%s %s on %d resold, after fees"):format(
				colored((value >= 0 and "+" or "-") .. amount(math.abs(value)), value >= 0 and GREEN or RED),
				CURRENCY, s.sold
			),
			("Bought but not sold: %d, cost %s"):format(#s.held, amount(s.heldCost)),
		}
		if s.own > 0 then
			table.insert(lines, "Other sales: +" .. amount(math.round(s.own)))
		end
		setProfit(table.concat(lines, "\n"))

		heldCount = {}
		local holding = {}
		for i, t in s.held do
			local key = itemKey(t.Kind, t)
			heldCount[key] = (heldCount[key] or 0) + 1
			if i <= 8 then
				local market = worth(t.Kind, t)
				local verdict = colored("no price data yet", GREY)
				if isKeeper(t.Kind, t) then
					verdict = colored("keeping, " .. money(income(t)) .. "/s", AMBER)
				elseif market then
					local result = math.round(market * KEEP - t.Amount)
					verdict = "worth " .. amount(market) .. ", " .. (result >= 0
						and colored("+" .. amount(result), GREEN)
						or colored("overpaid by " .. amount(-result), RED))
				end
				table.insert(holding, ("%s: paid %s, %s"):format(itemName(t.Name, t.Mutation), amount(t.Amount), verdict))
			end
		end
		if #s.held > 8 then table.insert(holding, ("and %d more"):format(#s.held - 8)) end
		setHoldings(#holding > 0 and table.concat(holding, "\n") or "Nothing unsold")
	end

	-- 11. Sell Queue (sniped, recovered and relisted items all wait here)
	local pending = {}
	local claimed = {} -- [handle] = when it was listed, so a slow Tool isn't listed twice
	local WAIT_LIMIT = 30 * 60
	local LOOSE_AFTER = 2 * 60 -- sniped pets: accept a weaker one of the same species by then
	local UNSURE_LIMIT = 3 * 60 -- how long to wait for proof that an unclear buy went through
	local MINE_EVERY = 10 -- seconds between inbox checks while something is missing
	local FULL_WAIT = 5 -- seconds before trying again when all slots are full
	local MAX_FAILS = 5
	local MAX_PAGES = 25 -- most pages checked to price one item
	local priority = 0 -- above 0 = the sniper pauses so selling gets through
	local lastMine, fullUntil = -math.huge, 0
	local SAVE_FILE = "JamisMarketSniper_" .. player.UserId .. ".json"

	local function save()
		if not alive() then return end
		local queue = {}
		for _, p in pending do
			local before = {}
			if p.kind ~= "Fruit" then -- fruit handles are Tools, which can't be saved
				for handle in p.before do table.insert(before, handle) end
			end
			table.insert(queue, {
				kind = p.kind, price = p.price, relist = p.relist, exact = p.exact, unsure = p.unsure,
				recovered = p.recovered, listingId = p.listingId, before = before,
				e = { Name = p.e.Name, Tier = p.e.Tier, Mutation = p.e.Mutation, Giant = p.e.Giant, Price = p.e.Price },
			})
		end
		writeJson(SAVE_FILE, { queue = queue })
	end

	local function enqueue(p)
		p.at = os.time()
		p.fails = 0
		table.insert(pending, p)
		task.spawn(save)
		return p
	end

	-- Bring back whatever the last run hadn't listed yet. The wait starts again,
	-- so nothing expires before your bag has loaded
	do
		local savedQueue = readJson(SAVE_FILE).queue
		for _, p in type(savedQueue) == "table" and savedQueue or {} do
			if type(p) == "table" and CATS[p.kind] and type(p.e) == "table" and tonumber(p.e.Price) and not p.unsure then
				local before = {}
				if p.kind ~= "Fruit" then
					for _, handle in p.before or {} do before[handle] = true end
				elseif not p.recovered then
					before = itemTools("Fruit")
				end
				p.before, p.fails, p.at = before, 0, os.time()
				p.exact = p.exact or p.relist
				table.insert(pending, p)
			end
		end
	end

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

	-- Learns prices from how fast things sell, separately for each rarity.
	-- Never goes above the going price: a fast sale is worth more than a full slot
	local FAST_SALE, SLOW_SALE = 60, 300 -- seconds
	local boost, listedAt, seenSales = {}, {}, {}
	local function boostKey(kind, e) return kind .. "|" .. tostring(kind == "Pet" and e.Tier or e.Name) end
	local function nudge(key, factor)
		boost[key] = math.clamp((boost[key] or 1) * factor, 0.85, 1)
	end

	local function rememberListing(p, price)
		if p.relist then return end
		local key = itemKey(p.kind, p.e)
		listedAt[key] = listedAt[key] or {}
		table.insert(listedAt[key], { at = os.time(), group = boostKey(p.kind, p.e), price = price, paid = p.e.Price })
	end

	local function learnFromSales(mine)
		for _, t in mine and mine.history or {} do
			local key = itemKey(t.Kind, t)
			local id = key .. tostring(t.At)
			if t.What == "Sold" and not seenSales[id] then
				seenSales[id] = true
				local listing = listedAt[key] and table.remove(listedAt[key], 1)
				-- only raise prices when nothing is waiting for a slot
				if listing and not listing.dropped and #pending == 0 and t.At - listing.at < FAST_SALE then
					nudge(listing.group, 1.05)
				end
			end
		end
		for _, list in listedAt do
			for _, listing in list do
				if not listing.slow and os.time() - listing.at > SLOW_SALE then
					listing.slow = true
					nudge(listing.group, 0.95)
				end
			end
		end
	end

	local function refreshMine()
		lastMine = os.clock()
		local mine = askFirst("mine", true)
		updateProfit(mine)
		learnFromSales(mine)
		return mine
	end

	local function findItem(p, tools)
		local function usable(h)
			return not p.before[h] and not (claimed[h] and os.clock() - claimed[h] < 20)
		end
		for h, tool in tools do
			if usable(h) and sameItem(p.kind, tool, p.e, true) then return h end
		end
		-- never settle for a better pet: that could be one you hatched
		if p.kind == "Pet" and not p.exact and os.time() - p.at > LOOSE_AFTER then
			for h, tool in tools do
				if usable(h) and sameItem(p.kind, tool, p.e, false) then
					local earns = income({
						Tier = p.e.Tier, Name = p.e.Name,
						Mutation = tool:GetAttribute("PetMutation"), Giant = tool:GetAttribute("PetGiant"),
					})
					if earns <= income(p.e) then return h end
				end
			end
		end
		return nil
	end

	-- Goes through the pages, cheapest first, until it finds items as good or better
	local function deepWorth(kind, e)
		local cat = kind == "Pet" and e.Tier or e.Name
		local similar, all = {}, {}
		local page, last = 1, 1
		while page <= last and page <= MAX_PAGES do
			if not alive() then return nil end
			local r = askFirst("list", kind, CURRENCY, cat, page)
			if not (r and r.ok and type(r.entries) == "table") then return nil end
			last = tonumber(r.pages) or 1
			gatherPrices(e, r.entries, kind, similar, all)
			if #similar >= 3 then break end
			page += 1
			task.wait(0.25)
		end
		return goingPrice(similar, all)
	end

	local function listPrice(p)
		if p.price then return p.price end -- relists already have their price
		if settings.smartSell and (not p.market or os.clock() - p.marketAt > 300) then
			p.market = deepWorth(p.kind, p.e) or worth(p.kind, p.e)
			p.marketAt = os.clock()
		end
		local price = settings.smartSell and p.market
			and clampPrice(p.market * (boost[boostKey(p.kind, p.e)] or 1)) or sellPrice(p.e.Price)
		return math.max(price, breakEven(p.e.Price))
	end

	-- A buy with no clear answer only counts once the market's own history shows it
	local function confirmUnsure(mine)
		if not (mine and type(mine.history) == "table") then return end
		for _, p in pending do
			if p.unsure then
				local key = itemKey(p.kind, p.e)
				for _, t in mine.history do
					if t.What == "Bought" and t.Amount == p.e.Price and (tonumber(t.At) or 0) >= p.at - 30
						and itemKey(t.Kind, t) == key then
						p.unsure = nil
						history("Bought", itemName(p.e.Name, p.e.Mutation), p.e.Price, "confirmed late")
						break
					end
				end
			end
		end
	end

	-- Relists and unclear buys are always followed up, even if Auto Sell is off
	local function active(p) return p.relist or p.unsure or settings.autoSell end

	local function sellPending()
		-- take out anything you'd rather keep
		for i = #pending, 1, -1 do
			local p = pending[i]
			if not p.relist and not p.unsure and isKeeper(p.kind, p.e) then
				p.done = true
				table.remove(pending, i)
				history("Kept", itemName(p.e.Name, p.e.Mutation), p.e.Price, money(income(p.e)) .. "/s")
				save()
			end
		end

		local waiting = 0
		for _, p in pending do
			if active(p) then waiting += 1 end
		end
		if waiting == 0 then
			if settings.autoSell then
				setSell("Nothing waiting to be listed")
			else
				setSell(#pending > 0 and ("Off, " .. #pending .. " waiting") or "Off")
			end
			return
		end

		-- the loop below runs from the end, so the most profitable go last
		for _, p in pending do
			local value = p.market or worth(p.kind, p.e) or p.e.Price * 1.2
			p.rank = p.relist and math.huge or value * KEEP - p.e.Price
		end
		table.sort(pending, function(a, b) return a.rank < b.rank end)

		local note = "waiting for items to arrive"
		local tools = {}
		local missing = false
		for i = #pending, 1, -1 do
			if not alive() then return end
			local p = pending[i]
			if not active(p) then continue end

			local name = itemName(p.e.Name, p.e.Mutation)
			local finished = false

			if p.unsure then
				missing = true
				finished = os.time() - p.at > UNSURE_LIMIT -- it never went through
			elseif os.clock() < fullUntil then
				note = "listing slots are full, will retry"
				p.note = note
				continue
			elseif p.retryAt and os.clock() < p.retryAt then
				note = p.note or note
				continue
			else
				tools[p.kind] = tools[p.kind] or itemTools(p.kind)
				local handle = findItem(p, tools[p.kind])
				if handle then
					if settings.smartSell and not p.price then setSell("Checking the going price for " .. name) end
					local price = listPrice(p)
					if not active(p) then continue end -- Auto Sell was turned off while pricing

					local r = askFirst("sell", handle, p.kind, CURRENCY, price)
					if r and r.ok then
						claimed[handle] = os.clock()
						rememberListing(p, price)
						finished = true
						history(p.relist and "Relisted" or "Listed", name, price, not p.relist and ("paid " .. amount(p.e.Price)) or nil)
					elseif r and r.code == "Full" then
						fullUntil = os.clock() + FULL_WAIT
						note = "listing slots are full, will retry"
						p.note = note
					elseif r == nil or isBusy(r) then
						p.retryAt = os.clock() + 3
						p.note = why(r) .. ", will retry"
						note = p.note
					else
						p.fails += 1
						p.retryAt = os.clock() + 5
						p.note = name .. " refused (" .. why(r) .. "), will retry"
						note = p.note
						if p.fails >= MAX_FAILS then
							finished = true
							history("Failed", name, price, "sell: " .. why(r))
						end
					end
				else
					missing = true
					p.note = "not found in your bag yet"
					if os.time() - p.at > WAIT_LIMIT then
						finished = true
						history("Failed", name, nil, "not found in your bag")
					end
				end
			end

			if finished then
				p.done = true
				table.remove(pending, i)
				waiting -= 1
				save()
			end
		end

		-- only ask the market when something hasn't turned up
		if missing and os.clock() - lastMine >= MINE_EVERY then
			local mine = refreshMine()
			confirmUnsure(mine)
			for _, item in mine and mine.inbox or {} do askFirst("collect", item.Index) end
		end
		setSell(waiting > 0 and (waiting .. " in queue, " .. note) or "Everything is listed")
	end

	task.spawn(function()
		while alive() do
			local ok, err = pcall(sellPending)
			if not ok then
				warn("[Sniper] Sell queue error:", err)
				setSell("Error: " .. tostring(err))
			end
			task.wait(1)
		end
	end)

	-- Keep the profit and holdings boxes fresh
	task.spawn(function()
		while alive() do
			local ok, err = pcall(refreshMine)
			if not ok then warn("[Sniper] Profit error:", err) end
			task.wait(30)
		end
	end)

	-- 12. Recover and Relist (in its own function: Roblox allows 200 locals per function)
	task.spawn(function()
		-- Queues items you bought but never sold, using the price in the market's own history
		local function recoverUnsold()
			local mine = askFirst("mine", true)
			if not (mine and type(mine.history) == "table") then return nil end

			local accounted = {} -- already listed or already queued
			local function add(kind, e)
				local key = itemKey(kind, e)
				accounted[key] = (accounted[key] or 0) + 1
			end
			for _, listing in mine.listings or {} do
				if listing.Item then add(listing.Item.Kind, listing.Item) end
			end
			for _, p in pending do add(p.kind, p.e) end

			local added = 0
			for _, t in tradeSummary(mine).held do
				local key = itemKey(t.Kind, t)
				if (accounted[key] or 0) > 0 then
					accounted[key] -= 1
				elseif (t.Kind == "Pet" or t.Kind == "Fruit") and not isKeeper(t.Kind, t) then -- eggs can't be told apart safely
					enqueue({
						kind = t.Kind, before = {}, exact = true, recovered = true,
						e = { Name = t.Name, Tier = t.Tier, Mutation = t.Mutation, Giant = t.Giant, Price = t.Amount },
					})
					added += 1
				end
			end
			return added
		end

		local recovering = false
		SellTab:Button({
			Title = "Recover Unsold Buys",
			Desc = "Queues pets and fruits you bought but never sold, at the price you paid",
			Callback = function()
				if recovering then return end
				recovering = true
				task.spawn(function()
					local ok, added = pcall(recoverUnsold)
					recovering = false
					local message
					if not ok then
						warn("[Sniper] Recover error:", added)
						message = "Something went wrong, see F9."
					elseif not added then
						message = "Market is busy, try again."
					elseif added == 0 then
						message = "Nothing to recover."
					else
						message = ("Queued %d.%s"):format(added, settings.autoSell and "" or " Turn on Auto Sell Bought to list them.")
					end
					WindUI:Notify({ Title = "Recover Unsold Buys", Content = message, Duration = 5 })
				end)
			end,
		})

		-- Cancels a listing, then the sell queue puts it back
		local function relist(listing, newPrice)
			for _, p in pending do
				if p.listingId == listing.Id then return end -- already waiting
			end

			local item = listing.Item
			local before = itemTools(item.Kind)
			local c = askFirst("cancel", listing.Id)
			if c and c.code == "Sold" then return end
			if c and c.code ~= "Pending" and isBusy(c) then return end -- not cancelled, next round tries again

			if c and c.code ~= "Returned" and c.code ~= "Pending" then
				history("Failed", itemName(item.Name, item.Mutation), listing.Price, "relist: " .. why(c))
				return
			end

			-- no answer also lands here, in case the cancel did go through
			local p = enqueue({
				kind = item.Kind, before = before, relist = true, exact = true, listingId = listing.Id,
				price = newPrice or listing.Price,
				e = { Name = item.Name, Tier = item.Tier, Mutation = item.Mutation, Giant = item.Giant, Price = listing.Price },
			})
			local started = os.clock()
			while alive() and not p.done and os.clock() - started < 60 do task.wait(0.5) end
		end

		-- Auto Relist: same price, on a timer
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
						local sameCurrency = listing.Currency == nil or listing.Currency == CURRENCY
						if listing.Step == "Open" and listing.Item and CATS[listing.Item.Kind] and sameCurrency then
							local ok, err = pcall(relist, listing)
							if not ok then warn("[Sniper] Relist error:", err) end
							task.wait(1.5)
						end
					end
				end
				task.wait(2)
			end
		end)

		-- Drop Stuck Prices: lowers one slow listing at a time while others wait for a slot
		local DROP_AFTER, DROP_TO = 180, 0.92
		local function dropOneStuck()
			local mine = askFirst("mine", true)
			if not (mine and mine.listings and mine.history) then return end
			local cost = {}
			for _, t in tradeSummary(mine).held do cost[itemKey(t.Kind, t)] = t.Amount end

			for _, l in mine.listings do
				local sameCurrency = l.Currency == nil or l.Currency == CURRENCY
				if l.Step ~= "Open" or not l.Item or not CATS[l.Item.Kind] or not sameCurrency then continue end
				local key = itemKey(l.Item.Kind, l.Item)
				listedAt[key] = listedAt[key] or {}
				local entry
				for _, x in listedAt[key] do
					if x.price == l.Price then entry = x break end
				end
				if not entry and cost[key] then -- listed before this run
					entry = { at = os.time(), group = boostKey(l.Item.Kind, l.Item), price = l.Price, paid = cost[key] }
					table.insert(listedAt[key], entry)
				end
				if entry and os.time() - entry.at > DROP_AFTER then
					local lower = math.max(breakEven(entry.paid), math.floor(l.Price * DROP_TO))
					if lower < l.Price then
						entry.price, entry.at, entry.dropped = lower, os.time(), true
						relist(l, lower)
						return
					end
				end
			end
		end

		while alive() do
			task.wait(15)
			if settings.dropStuck and settings.autoSell and #pending > 0 then
				local ok, err = pcall(dropOneStuck)
				if not ok then warn("[Sniper] Price drop error:", err) end
			end
		end
	end)

	-- 13. Auto Buy (fast)
	local MIN_GAP = 0.2 -- 5 scans/s, leaves room for buys under the 6/s limit
	local MAX_GAP = 1.5 -- slowest, when the market keeps saying busy
	local MAX_IN_FLIGHT = 3 -- scans waiting for a reply at once
	local BUY_TRIES = 6 -- quick retries when the market is busy
	local BUSY_TRIES = 3 -- fewer when this one listing is busy

	local tried = {}
	local gap = MIN_GAP -- adjusts itself
	local inFlight = 0
	local lastBackoff, lastStatus = 0, 0
	local buying, buyStart = 0, 0
	local committed = 0 -- money in buys that haven't finished
	local buyingKey = {} -- [item] = copies being bought right now

	-- True when bought items are piling up without a slot to sell them in
	local function queueFull()
		return settings.autoSell and #pending >= settings.maxWaiting
	end

	local function wanted(e, kind)
		local k = settings.kinds[kind]
		if e.Mine or type(e.Id) ~= "string" or tried[e.Id] then return false end
		local limit = isKeeper(kind, e) and math.max(k.maxPrice, settings.keepMax) or k.maxPrice
		if (tonumber(e.Price) or math.huge) > limit then return false end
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

	local function holdingTooMany(key)
		return (heldCount[key] or 0) + (buyingKey[key] or 0) >= settings.maxHold
	end

	-- Smart Deals: compares the price with what similar items go for right now
	local function judge(e, entries, kind)
		local demand = demandFor(kind, e)
		if isKeeper(kind, e) then return 100, demand end -- resale profit doesn't matter
		if demand < settings.minDemand and not sellsFast(entries) then return nil end
		if holdingTooMany(itemKey(kind, e)) then return nil end

		local value = floorPrice(e, entries, kind)
		if not value then return nil end
		local gain = value * KEEP - e.Price
		if gain < settings.minGain then return nil end
		local profit = gain / e.Price * 100
		if profit < settings.minProfit then return nil end
		return profit, demand
	end

	-- Learns how often we win, by how old the listing is
	local AGE_NAMES = { "0-3s", "4-8s", "9-15s", "16-30s", "over 30s" }
	local luck, decided = {}, {}
	for i in AGE_NAMES do luck[i] = { wins = 0, tries = 0 } end
	local function luckFor(age)
		return luck[age <= 3 and 1 or age <= 8 and 2 or age <= 15 and 3 or age <= 30 and 4 or 5]
	end
	local function winRate(e)
		local l = luckFor(ageOf(e))
		return (l.wins + 1) / (l.tries + 5)
	end
	-- skips ages we almost never win, but still tests 1 in 10
	local function worthTrying(e)
		if decided[e.Id] == nil then
			local l = luckFor(ageOf(e))
			decided[e.Id] = l.tries < 20 or l.wins / l.tries >= 0.03 or math.random() < 0.1
		end
		return decided[e.Id]
	end

	local function pickDeals(entries, kind)
		local picks = {}
		for _, e in entries do
			if wanted(e, kind) then
				if settings.smart then
					local profit, demand = judge(e, entries, kind)
					if profit and (isKeeper(kind, e) or worthTrying(e)) then
						local score = profit / 100 * e.Price * winRate(e) -- Points we can expect
						table.insert(picks, { e = e, profit = profit, demand = demand, score = score })
					end
				else
					table.insert(picks, { e = e })
				end
			end
		end
		if settings.smart then
			table.sort(picks, function(a, b) return (a.score or 0) > (b.score or 0) end)
		end
		return picks
	end

	-- Returns the name of an item it couldn't afford, if any
	local function buyFrom(picks, kind)
		local tooPoor
		for _, pick in picks do
			local e = pick.e
			local key = itemKey(kind, e)
			local keeper = isKeeper(kind, e)
			if not (alive() and settings.on and settings.kinds[kind].on) or queueFull() then return tooPoor end
			if not wanted(e, kind) then continue end
			if settings.smart and not keeper and holdingTooMany(key) then continue end
			if balance() - committed - settings.reserve < e.Price then
				tooPoor = tostring(e.Name)
				continue
			end

			tried[e.Id] = true
			committed += e.Price
			buyingKey[key] = (buyingKey[key] or 0) + 1
			local before = itemTools(kind)
			local age = ageOf(e)
			local r
			for try = 1, BUY_TRIES do
				r = ask("buy", e.Id, CURRENCY, e.Price)
				if not isBusy(r) or not (alive() and settings.on) then break end
				if r.code == "Busy" and try >= BUSY_TRIES then break end
				task.wait(0.2)
			end
			buyingKey[key] -= 1

			local success = r and r.ok and not isBusy(r) and r.code ~= "Refunded"
			if success then
				task.delay(1, function() committed -= e.Price end) -- until your balance updates
			else
				committed -= e.Price
			end
			if success or (r and (r.code == "Gone" or r.code == "Refunded" or r.code == "Busy")) then
				local l = luckFor(age)
				l.tries += 1
				if success then l.wins += 1 end
			end

			local name = itemName(e.Name, e.Mutation)
			if success then
				bought[e.Id] = true
				heldCount[key] = (heldCount[key] or 0) + 1
				-- queued even with Auto Sell off, so turning it on later still sells it
				if not keeper then enqueue({ e = e, kind = kind, before = before }) end
				local note = kind == "Pet" and (money(income(e)) .. "/s") or kind
				if keeper then
					note ..= "   KEEPING"
				elseif pick.profit then
					note ..= ("   est. +%d%%, %d recent sales"):format(math.floor(pick.profit), pick.demand)
				end
				history("Bought", name, e.Price, note .. "   " .. age .. "s old")
			elseif r and (r.code == "Later" or r.code == "Saving") then
				tried[e.Id] = nil -- never got through: try again on a later scan
				return tooPoor
			elseif r == nil or r.code == "Pending" then
				-- it may still have gone through, so check the market's history before giving up
				enqueue({ e = e, kind = kind, before = before, exact = true, unsure = true })
			else
				-- someone else got it first, which means people want it
				if r.code == "Gone" or r.code == "Refunded" then
					recordSale(kind, e, e.Id, e.Price, os.time())
				end
				history("Missed", name, e.Price, why(r) .. ", " .. age .. "s old")
			end
		end
		return tooPoor
	end

	local function backOff()
		if os.clock() - lastBackoff < 0.5 then return end -- one slowdown per burst
		lastBackoff = os.clock()
		gap = math.min(MAX_GAP, gap * 1.5)
	end

	-- How often each page is worth checking, learned from how often it changes
	local FASTEST, SLOWEST, FAR_TOO_DEAR = 0.2, 3, 10 -- seconds
	local schedule = {}
	local function scheduleFor(kind, cat)
		local key = kind .. "|" .. cat
		schedule[key] = schedule[key] or { every = FASTEST, last = 0, page = "" }
		return schedule[key]
	end

	local function tune(kind, cat, entries)
		local s = scheduleFor(kind, cat)
		local cheapest, ids = math.huge, {}
		for _, e in entries do
			cheapest = math.min(cheapest, tonumber(e.Price) or math.huge)
			table.insert(ids, tostring(e.Id))
		end
		table.sort(ids)
		local page = table.concat(ids, ",")
		local changed = page ~= s.page
		s.page = page

		-- only pages far above Max Price are ignored: a steal can show up on any other
		if cheapest > settings.kinds[kind].maxPrice * 3 then
			s.every = FAR_TOO_DEAR
		elseif changed then
			s.every = s.every >= FAR_TOO_DEAR and FASTEST or math.max(FASTEST, s.every * 0.6)
		else
			s.every = math.min(SLOWEST, s.every * 1.2)
		end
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

		if not (list and list.ok and type(list.entries) == "table") then
			backOff()
			if isBusy(list) then setStatus("Market is busy, slowing down...") end
			return
		end

		-- buy first, everything else can wait
		gap = math.max(MIN_GAP, gap * 0.97)
		local picks, tooPoor = {}, nil
		local ok, err = pcall(function() picks = pickDeals(list.entries, kind) end)
		if ok and #picks > 0 then
			buying += 1
			buyStart = os.clock()
			ok, err = pcall(function() tooPoor = buyFrom(picks, kind) end)
			buying -= 1
		end
		if not ok then warn("[Sniper] Buy error:", err) end

		local learned, learnErr = pcall(function()
			tune(kind, cat, list.entries)
			watchPage(kind, cat, list.entries)
		end)
		if not learned then warn("[Sniper] Memory error:", learnErr) end

		if not settings.on or queueFull() then return end
		if tooPoor then
			lastStatus = os.clock() + 1 -- keep this message up for a moment
			setStatus("Not enough " .. CURRENCY .. " for " .. tooPoor)
		elseif os.clock() - lastStatus >= 0.5 then
			lastStatus = os.clock()
			setStatus(("Watching | %s %s | %s: %d fit your filters | every %.1fs"):format(
				amount(balance()), CURRENCY, cat, #picks, math.max(gap, scheduleFor(kind, cat).every)
			))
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
		while alive() do
			if not settings.on then
				setStatus("Off")
				task.wait(0.25)
				continue
			end

			if queueFull() then
				setStatus("Paused: " .. #pending .. " waiting to sell")
				task.wait(0.5)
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
			if inFlight >= MAX_IN_FLIGHT or buyActive or priority > 0 then
				task.wait()
				continue
			end

			-- check whichever page is most overdue
			local best, bestDue
			for _, target in targets do
				local s = scheduleFor(target.kind, target.cat)
				local due = (os.clock() - s.last) / s.every
				if not bestDue or due > bestDue then best, bestDue = target, due end
			end
			if bestDue < 1 then
				task.wait(0.05)
				continue
			end

			scheduleFor(best.kind, best.cat).last = os.clock()
			task.spawn(scan, best.kind, best.cat)
			task.wait(gap)
		end
	end)

	-- 14. Upgrades Tab
	task.spawn(function()
		local UpgradesTab = Window:Tab({ Title = "Upgrades", Icon = "trending-up" })
		local TrainUpgrade = Remotes:FindFirstChild("TrainUpgrade")
		local UpgradeIncubator = Remotes:FindFirstChild("UpgradeIncubator")
		local maxIncubators = type(Config.IncubatorPrices) == "table" and #Config.IncubatorPrices or 0
		if maxIncubators == 0 then maxIncubators = 4 end
		local upgrades = { train = false, incubators = false }

		UpgradesTab:Toggle({
			Title = "Auto Upgrade Train",
			Desc = TrainUpgrade and "Tries to upgrade the train every second" or "TrainUpgrade remote not found",
			Value = false,
			Callback = function(on) upgrades.train = on end,
		})

		UpgradesTab:Toggle({
			Title = "Auto Upgrade Incubators",
			Desc = UpgradeIncubator and ("Upgrades incubators 1 to " .. maxIncubators) or "UpgradeIncubator remote not found",
			Value = false,
			Callback = function(on) upgrades.incubators = on end,
		})

		while alive() do
			if upgrades.train and TrainUpgrade then
				TrainUpgrade:FireServer()
			end
			if upgrades.incubators and UpgradeIncubator then
				for i = 1, maxIncubators do
					if not (alive() and upgrades.incubators) then break end
					UpgradeIncubator:FireServer(i)
					task.wait(0.25)
				end
			end
			task.wait(1)
		end
	end)

	-- 15. Training Tab
	task.spawn(function()
		local TrainingTab = Window:Tab({ Title = "Training", Icon = "dumbbell" })
		local canClick = getconnections ~= nil
		local autoPop = false
		local pops, popAdded -- the TrainPops gui being watched, and its connection

		local function clickPop(pop)
			if not autoPop or pop.Name ~= "Pop" then return end
			local btn = pop:WaitForChild("Button", 1)
			if not (btn and autoPop and alive()) then return end
			local ok, err = pcall(function()
				for _, sig in { btn.MouseButton1Click, btn.Activated } do
					for _, c in getconnections(sig) do c:Fire() end
				end
			end)
			if not ok then warn("[Sniper] Training pop error:", err) end
		end

		-- Pops already on screen when it's turned on
		local function clickExisting()
			for _, pop in pops and pops:GetChildren() or {} do task.spawn(clickPop, pop) end
		end

		TrainingTab:Button({
			Title = "Teleport to Training Spot",
			Desc = "Moves you to the training spot on your own plot",
			Callback = function()
				local ok, err = pcall(function()
					local character = assert(player.Character, "no character yet")
					local plotId = assert(player:GetAttribute("PlotId"), "you don't have a plot yet")
					local plot = workspace.Plots["Plot" .. plotId]
					character:PivotTo(plot.Base.Training.TrainingSpot.CFrame * CFrame.new(0, 3, -6))
				end)
				if not ok then
					warn("[Sniper] Teleport error:", err)
					WindUI:Notify({ Title = "Teleport failed", Content = tostring(err), Duration = 5 })
				end
			end,
		})

		TrainingTab:Toggle({
			Title = "Auto Training Pop",
			Desc = canClick and "Clicks training pops as soon as they appear" or "Your executor doesn't support getconnections",
			Value = false,
			Callback = function(on)
				autoPop = on and canClick
				if autoPop then clickExisting() end
			end,
		})

		-- Reconnects if the game replaces TrainPops, for example when you respawn
		while alive() do
			local gui = player:FindFirstChild("PlayerGui")
			local current = gui and gui:FindFirstChild("TrainPops")
			if current ~= pops then
				if popAdded then popAdded:Disconnect() end
				pops = current
				popAdded = current and current.ChildAdded:Connect(clickPop)
				clickExisting()
			end
			task.wait(1)
		end
		if popAdded then popAdded:Disconnect() end
	end)

	-- 16. Reports Tab (copies everything needed to check how the script is doing)
	task.spawn(function()
		local ReportsTab = Window:Tab({ Title = "Reports", Icon = "clipboard-copy" })
		local working = false

		local function runReport(title, build)
			if working then
				WindUI:Notify({ Title = title, Content = "Still working on the last one.", Duration = 3 })
				return
			end
			working = true
			WindUI:Notify({ Title = title, Content = "Collecting...", Duration = 3 })
			task.spawn(function()
				local ok, result = pcall(build)
				working = false
				local text = ok and result or "Report error: " .. tostring(result)
				print(text)
				local copied = setclipboard ~= nil and pcall(setclipboard, text)
				WindUI:Notify({
					Title = title,
					Content = copied and "Copied. Paste it in the chat." or "Couldn't copy, take it from F9.",
					Duration = 5,
				})
			end)
		end

		local function buildReport()
			local mine = refreshMine()
			local out = {
				"== SNIPER REPORT " .. os.date("%H:%M") .. " ==",
				("Balance %s | scan gap %.2f | in queue %d"):format(amount(balance()), gap, #pending),
				"Settings: " .. HttpService:JSONEncode(settings),
			}
			local function section(title) table.insert(out, "\n== " .. title .. " ==") end

			section("WIN RATE BY LISTING AGE")
			for i, name in AGE_NAMES do
				table.insert(out, ("%s: won %d of %d"):format(name, luck[i].wins, luck[i].tries))
			end

			section("LEARNED PRICES")
			for key, factor in boost do table.insert(out, ("%s x%.2f"):format(key, factor)) end

			section("HISTORY BOX")
			for _, line in historyLines do table.insert(out, (line:gsub("<[^>]->", ""))) end

			section("SELL QUEUE")
			for _, p in pending do
				table.insert(out, ("%s | paid %s | waiting %ds | %s"):format(
					itemName(p.e.Name, p.e.Mutation), tostring(p.e.Price), os.time() - p.at,
					p.unsure and "unsure" or p.note or "not tried yet"
				))
			end

			if mine and type(mine.history) == "table" then
				local s = tradeSummary(mine)
				section("PROFIT")
				table.insert(out, ("%.1f on %d resold | unsold %d, cost %d"):format(s.profit, s.sold, #s.held, s.heldCost))

				section("MY LISTINGS")
				for _, l in mine.listings or {} do
					local item = l.Item or {}
					table.insert(out, ("%s [%s] giant %s | %s | %s"):format(
						tostring(item.Name), tostring(item.Mutation), tostring(item.Giant), tostring(l.Price), tostring(l.Step)))
				end

				section("MARKET HISTORY, NEWEST FIRST")
				for _, t in mine.history do
					table.insert(out, ("%s | %s | %s %s [%s] giant %s | %s"):format(
						os.date("%H:%M:%S", t.At), tostring(t.What), tostring(t.Tier), tostring(t.Name),
						tostring(t.Mutation), tostring(t.Giant), tostring(t.Amount or "-")))
				end
			else
				table.insert(out, "\nMarket history: no answer, try again")
			end

			section("SCAN SPEED")
			for key, s in schedule do table.insert(out, ("%s every %.1fs"):format(key, s.every)) end

			section("ERRORS")
			for _, log in game:GetService("LogService"):GetLogHistory() do
				if log.message:find("^%[Sniper%]") or log.message:find("^%[Hub%]") then
					table.insert(out, log.message)
				end
			end
			return table.concat(out, "\n")
		end

		local function middle(rows, field)
			local values = {}
			for _, row in rows do table.insert(values, row[field]) end
			table.sort(values)
			return values[math.ceil(#values / 2)]
		end

		-- Do stronger pets really cost more?
		local function buildPriceCheck()
			local out = {}
			for _, tier in CATS.Pet do
				if not settings.kinds.Pet.cats[tier] then continue end
				local rows, page, last = {}, 1, 1
				while alive() and page <= last and page <= MAX_PAGES do
					local r = askFirst("list", "Pet", CURRENCY, tier, page)
					if not (r and r.ok and type(r.entries) == "table") then break end
					last = tonumber(r.pages) or 1
					for _, e in r.entries do
						table.insert(rows, {
							earn = income(e), price = e.Price, age = ageOf(e) / 60,
							name = ("%s [%s] giant %s"):format(e.Name, tostring(e.Mutation), tostring(e.Giant)),
						})
					end
					page += 1
					task.wait(0.25)
				end

				table.sort(rows, function(a, b) return a.earn < b.earn end)
				table.insert(out, ("\n== %s: %d listings, %d of %d pages =="):format(tier, #rows, page - 1, last))
				local size = math.max(1, math.ceil(#rows / 10))
				for start = 1, #rows, size do
					local group = table.move(rows, start, math.min(start + size - 1, #rows), 1, {})
					local cheapest = math.huge
					for _, row in group do cheapest = math.min(cheapest, row.price) end
					table.insert(out, ("earns %.2e to %.2e | cheapest %d | middle price %d | middle age %.1f min"):format(
						group[1].earn, group[#group].earn, cheapest, middle(group, "price"), middle(group, "age")))
				end
				table.insert(out, "Top earners:")
				for i = #rows, math.max(1, #rows - 9), -1 do
					local row = rows[i]
					table.insert(out, ("%d | %.2e/s | %.1f min | %s"):format(row.price, row.earn, row.age, row.name))
				end
			end
			return #out > 0 and table.concat(out, "\n") or "No pet rarities are ticked"
		end

		ReportsTab:Button({
			Title = "Copy Report",
			Desc = "Settings, win rates, history, profit, listings, queue and errors",
			Callback = function() runReport("Report", buildReport) end,
		})

		ReportsTab:Button({
			Title = "Copy Price Check",
			Desc = "Checks every page of your ticked pet rarities, can take a minute",
			Callback = function() runReport("Price Check", buildPriceCheck) end,
		})
	end)

	-- 17. Self-checks: number reading, sell price and going price
	task.spawn(function()
		assert(parseNumber("2.5k") == 2500 and parseNumber("1T") == 1e12 and parseNumber("1Qi") == 1e18
			and math.abs(parseNumber("2Tg") / 2e93 - 1) < 1e-9 and parseNumber("abc") == nil, "parseNumber broken")
		assert(goingPrice({ 45, 12, 46 }, { 12, 45, 46 }) == 45, "goingPrice broken") -- the 12 is a steal, not the price
		-- 100 paid: +20% = 120, +5 = 105
		local mode, pct, add = settings.markupMode, settings.markupPct, settings.markupAdd
		settings.markupPct, settings.markupAdd = 20, 5
		settings.markupMode = "pct"
		assert(sellPrice(100) == 120, "sellPrice % broken")
		settings.markupMode = "add"
		assert(sellPrice(100) == 105, "sellPrice + broken")
		settings.markupMode, settings.markupPct, settings.markupAdd = mode, pct, add
	end)
end
