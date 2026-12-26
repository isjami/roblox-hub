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
		smart = false,
		minProfit = 15, -- % left after fees
		reserve = 0, -- never spend below this balance
	}

	-- Saved settings and sell queue, one file per account
	local SAVE_FILE = "JamisMarketSniper_" .. player.UserId .. ".json"
	local canSave = writefile ~= nil and readfile ~= nil and isfile ~= nil
	local saved = {}
	if canSave then
		local ok, data = pcall(function()
			return isfile(SAVE_FILE) and HttpService:JSONDecode(readfile(SAVE_FILE)) or {}
		end)
		if ok and type(data) == "table" then saved = data end
	end

	local function restore(target, source)
		for key, value in target do
			local old = source[key]
			if type(old) == type(value) then
				if type(value) == "table" and key ~= "cats" and key ~= "muts" then
					restore(value, old)
				else
					target[key] = old
				end
			end
		end
	end
	if type(saved.settings) == "table" then restore(settings, saved.settings) end
	settings.on = false -- Auto Buy always starts off, so an update never spends by itself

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

	-- 2500000 -> "2.5M", in a form parseNumber can read back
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
	local GREY, GREEN, AMBER = "#7a7a8c", "#5fd68a", "#f0b450"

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
	local function suffixInput(tab, title, desc, value, onChange)
		local raw, multiplier = shortNumber(value), 1
		local function apply()
			local n = parseNumber(raw)
			if not n then return false end
			onChange(raw:find("%a") and n or n * multiplier)
			return true
		end

		tab:Input({
			Title = title,
			Desc = desc,
			Value = raw,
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
		elseif str:find("busy") or str:find("Not enough") or str:find("Nothing") then
			dot = AMBER
		end
		setStatusText(colored("●", dot) .. " " .. str)
	end
	setStatus("Off")

	SniperTab:Toggle({
		Title = "Auto Buy",
		Desc = "Buys listings that match your Pets, Eggs and Fruits filters",
		Value = settings.on,
		Callback = function(on) settings.on = on end,
	})

	SniperTab:Toggle({
		Title = "Smart Deals",
		Desc = "Only buys items priced well below similar listings",
		Value = settings.smart,
		Callback = function(on) settings.smart = on end,
	})

	numberInput(SniperTab, "Min Profit %", "Smart Deals only: profit left after fees", settings.minProfit, 0, function(n)
		settings.minProfit = n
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

	-- Every buy try and every sell, newest on top
	local setHistory = statusSetter(SniperTab:Paragraph({ Title = "History", Desc = "Nothing yet" }), "Nothing yet")
	local historyLines = {}
	local HISTORY_MAX = 50
	local WORD_COLOR = {
		Bought = GREEN, Listed = "#8b70ff", Relisted = "#8b70ff", Missed = GREY, Failed = "#e06c6c",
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
			suffixInput(Tab, "Min Income", "Least $/s a pet must make", k.minIncome, function(n) k.minIncome = n end)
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

	local setSell = statusSetter(SellTab:Paragraph({ Title = "Sell Queue", Desc = "Off" }), "Off")

	SellTab:Toggle({
		Title = "Auto Sell Bought",
		Desc = "Lists everything the sniper bought with your markup",
		Value = settings.autoSell,
		Callback = function(on) settings.autoSell = on end,
	})

	local MARKUP = {
		pct = { Title = "Markup %", Desc = "Percent added on top of what you paid", Key = "markupPct" },
		add = { Title = "Markup Amount", Desc = CURRENCY .. " added on top of what you paid", Key = "markupAdd" },
	}
	if not MARKUP[settings.markupMode] then settings.markupMode = "pct" end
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

	local listFee = tonumber(MarketCfg.ListFee) or 0
	local tax = tonumber(MarketCfg.Tax) or 0
	SellTab:Paragraph({
		Title = "Market Fees",
		Desc = ("Game takes %g%% + %g%%. Mark up at least %d%% to break even."):format(
			listFee * 100,
			tax * 100,
			math.ceil((1 / (1 - listFee - tax) - 1) * 100)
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

	-- "Wet+Shiny" and "Shiny+Wet" count as the same
	local function mutationKey(mutation)
		local parts = string.split(mutation or "Normal", "+")
		table.sort(parts)
		return table.concat(parts, "+")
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

	-- 9. Sell Queue (sniped items and relisted items both wait here)
	local pending = {}
	local claimed = {} -- [handle] = when it was listed, so a slow Tool isn't listed twice
	local WAIT_LIMIT = 30 * 60
	local LOOSE_AFTER = 2 * 60 -- sniped items: ignore mutations if no exact match by then
	local MAX_FAILS = 5
	local priority = 0 -- above 0 = the sniper pauses so selling gets through

	local lastSave = ""
	local function save()
		if not canSave or not alive() then return end
		local queue = {}
		for _, p in pending do
			local before = {}
			if p.kind ~= "Fruit" then -- fruit handles are Tools, which can't be saved
				for handle in p.before do table.insert(before, handle) end
			end
			table.insert(queue, {
				kind = p.kind, at = p.at, price = p.price, relist = p.relist, listingId = p.listingId, before = before,
				e = { Name = p.e.Name, Tier = p.e.Tier, Mutation = p.e.Mutation, Giant = p.e.Giant, Price = p.e.Price },
			})
		end
		pcall(function()
			local data = HttpService:JSONEncode({ settings = settings, queue = queue })
			if data == lastSave then return end
			writefile(SAVE_FILE, data)
			lastSave = data
		end)
	end

	local function enqueue(p)
		p.at = os.time()
		p.fails = 0
		table.insert(pending, p)
		task.spawn(save)
		return p
	end

	-- Bring back whatever the last run hadn't listed yet
	for _, p in type(saved.queue) == "table" and saved.queue or {} do
		if type(p) == "table" and CATS[p.kind] and type(p.e) == "table" and tonumber(p.e.Price) then
			local before = {}
			if p.kind == "Fruit" then
				before = itemTools("Fruit")
			else
				for _, handle in p.before or {} do before[handle] = true end
			end
			p.before, p.fails, p.at = before, 0, tonumber(p.at) or os.time()
			table.insert(pending, p)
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

	local function findItem(p, tools)
		local function search(strict)
			for h, tool in tools do
				local recent = claimed[h] and os.clock() - claimed[h] < 20
				if not p.before[h] and not recent and sameItem(p.kind, tool, p.e, strict) then return h end
			end
			return nil
		end
		local handle = search(true)
		if not handle and not p.relist and os.time() - p.at > LOOSE_AFTER then handle = search(false) end
		return handle
	end

	-- Relists always finish, even if Auto Sell is off
	local function active(p) return p.relist or settings.autoSell end

	local function sellPending()
		local waiting = 0
		for _, p in pending do
			if active(p) then waiting += 1 end
		end
		if waiting == 0 then
			setSell(settings.autoSell and "Nothing waiting to be listed" or "Off")
			return
		end

		local mine = askFirst("mine", true)
		for _, item in mine and mine.inbox or {} do askFirst("collect", item.Index) end

		local note = "waiting for items to arrive"
		for i = #pending, 1, -1 do
			if not alive() then return end
			local p = pending[i]
			if not active(p) then continue end

			local name = itemName(p.e.Name, p.e.Mutation)
			local handle = findItem(p, itemTools(p.kind))
			local finished = false

			if handle then
				local price = p.price or sellPrice(p.e.Price)
				local r = askFirst("sell", handle, p.kind, CURRENCY, price)
				if r and r.ok then
					claimed[handle] = os.clock()
					finished = true
					history(p.relist and "Relisted" or "Listed", name, price)
				elseif r and r.code == "Full" then
					note = "listing slots are full, will retry"
					break
				elseif r == nil or isBusy(r) then
					note = "market busy, will retry"
				else
					p.fails += 1
					note = name .. " refused (" .. why(r) .. "), will retry"
					if p.fails >= MAX_FAILS then
						finished = true
						history("Failed", name, price, "sell: " .. why(r))
					end
				end
				task.wait(0.5)
			elseif os.time() - p.at > WAIT_LIMIT then
				finished = true
				history("Failed", name, nil, "never arrived in your bag")
			end

			if finished then
				p.done = true
				table.remove(pending, i)
				waiting -= 1
				save()
			end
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
			task.wait(3)
		end
	end)

	task.spawn(function()
		while alive() do
			save()
			task.wait(2)
		end
	end)

	-- 10. Auto Relist (cancels a listing, then the sell queue puts it back)
	local function relist(listing)
		for _, p in pending do
			if p.listingId == listing.Id then return end -- already waiting
		end

		local item = listing.Item
		local before = itemTools(item.Kind)
		local c = askFirst("cancel", listing.Id)
		if c and c.code == "Sold" then return end
		if c and c.code == "Later" then return end -- not cancelled, next round tries again

		if c and c.code ~= "Returned" and c.code ~= "Pending" then
			history("Failed", itemName(item.Name, item.Mutation), listing.Price, "relist: " .. why(c))
			return
		end

		-- no answer also lands here, in case the cancel did go through
		local p = enqueue({
			kind = item.Kind, before = before, relist = true, listingId = listing.Id, price = listing.Price,
			e = { Name = item.Name, Tier = item.Tier, Mutation = item.Mutation, Giant = item.Giant, Price = listing.Price },
		})
		local started = os.clock()
		while alive() and not p.done and os.clock() - started < 60 do task.wait(0.5) end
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

	-- Pets compare by income, eggs and fruits by the same mutations
	local function sameOrBetter(other, e, kind)
		if kind == "Pet" then return income(other) >= income(e) end
		return mutationKey(other.Mutation) == mutationKey(e.Mutation)
			and (tonumber(other.Giant) or 0) >= (tonumber(e.Giant) or 0)
	end

	-- Cheapest listing that's as good or better. If none is on this page,
	-- the page's highest price is used as a safe low guess
	local function fairPrice(e, entries, kind)
		local fair, highest
		for _, other in entries do
			local price = tonumber(other.Price)
			if price and other.Id ~= e.Id and not tried[other.Id] then
				highest = math.max(highest or 0, price)
				if sameOrBetter(other, e, kind) then fair = math.min(fair or math.huge, price) end
			end
		end
		return fair or highest
	end

	local function pickDeals(entries, kind)
		local picks = {}
		for _, e in entries do
			if wanted(e, kind) then
				local profit
				if settings.smart then
					local fair = fairPrice(e, entries, kind)
					profit = fair and (fair * (1 - listFee - tax) - e.Price) / e.Price * 100
				end
				if not settings.smart or (profit and profit >= settings.minProfit) then
					table.insert(picks, { e = e, profit = profit })
				end
			end
		end
		if settings.smart then
			table.sort(picks, function(a, b) return (a.profit or 0) > (b.profit or 0) end)
		end
		return picks
	end

	local function buyFrom(entries, kind)
		for _, pick in
