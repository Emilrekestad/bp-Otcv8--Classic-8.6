-- The Market window. Server: tfs-source/data/scripts/network/market/
-- market_window.lua, JSON over extended opcode 179. The server owns every rule
-- and price; this file only shows what it sends and asks for things.
--
-- From the server (long messages come in parts: "#2/7#<text>"):
--   cat   {v, items = {{id, name, category, craftable, level, vocations, byNumber}}}
--   info  {open, gold, coins, coin, offers, max, days, level, voc,
--          own = {{id, tier, stash, depot}}, sellsRare, rare = {{id, tier, key, {bonus}}}, stars, sum}
--   sum   {i, rows = {{id, tier, sale, best price, amount}}}
--   item  {i, sells, buys, facts = {{kind, text}}, shop, recent = {{price, amount, tier, time, ago}}}
--          an offer: {id, tier, amount, price, name, seconds left, mine, {bonus}}
--   mine  {offers = {offer + item id, sale}, history = {{id, tier, sale, amount, price, state, ago}}}
--   done  {ok, text}
--   close
-- To the server: hello, open, close, item, create, accept, cancel, stars, mine.

local OPCODE = 179
local LEGACY_OPCODE = 0xDB -- the packets for older clients
local BUY, SELL = 0, 1
local CRAFTABLE = 5
local GREEN, RED, WHITE, GREY, GOLD, BLUE = '#8fd97f', '#ff8f7a', '#f6f1e2', '#a8a8a8', '#f0c674', '#9fd0e8'
local MAX_PRICE = 999999999
local CONFIRM_MS = 4000

local KINDS = {
	[0] = { name = 'Normal', color = '#f6f1e2' },
	{ name = 'Rare', color = '#9fb86a' },
	{ name = 'Superior', color = '#7cc3e4' },
	{ name = 'Exalted', color = '#b98cf0' },
	{ name = 'Prime', color = '#f2554b' },
	{ name = 'Craftable', color = '#e8b964' },
}
local KIND_ORDER = { 0, 5, 1, 2, 3, 4 }

local CATEGORIES = {
	{ 'Backpack Coins', 23 }, { 'Creature Products', 24 }, { 'Gems and Ore', 15 }, { 'Potions', 10 }, { 'Runes', 12 },
	{ 'Food', 6 }, { 'Tools', 14 }, { 'Ammunition', 16 }, { 'Helmets', 7 }, { 'Armors', 1 }, { 'Legs', 8 },
	{ 'Boots', 3 }, { 'Shields', 13 }, { 'Amulets', 2 }, { 'Rings', 11 }, { 'Swords', 20 }, { 'Axes', 17 },
	{ 'Clubs', 18 }, { 'Distance Weapons', 19 }, { 'Wands and Rods', 21 }, { 'Fist Weapons', 25 },
	{ 'Containers', 4 }, { 'Other', 9 },
}

-- The kinds of facts the server sends (MarketItemDescription in gamelib).
local FACTS = {
	[1] = 'Armor', [2] = 'Attack', [3] = 'Holds', [4] = 'Defense', [6] = 'Lasts', [7] = 'Damage', [8] = 'Level',
	[9] = 'Magic level', [10] = 'For', [11] = 'Spell', [12] = '', [13] = 'Charges', [15] = 'Weight', [16] = 'Imbuing',
	[5] = '',
}

local window
local page = 'market'
local catalog, catalogById, catalogVersion = {}, {}, nil
local info = {}
local owned = {} -- item id -> { tier -> { stash, depot }, total = }
local summary = {} -- item id -> rows
local stars = {}
local chosen -- item id
local detail -- the last "item" message for it
local kind -- which kind is shown: nil = all, or a tier
local sellPick, buyPick -- the offers chosen in the two lists
local mode = SELL
local kindOptions = {}
local parts = {}
local lists = {}
local waiting = false
local confirmKey, confirmEvent, helloEvent, wanted, searchEvent, waitEvent
local priceTouched = false
local offerOpen = false
local showOffers, refreshOwnOffer, refreshList, refreshCard, selectItem, refreshDetails
local syncing = false

local function child(id) return window:recursiveGetChildById(id) end

local function send(action, values)
	if not g_game.isOnline() then return end
	local protocol = g_game.getProtocolGame()
	if not protocol then return end
	local data = values or {}
	data.a = action
	protocol:sendExtendedOpcode(OPCODE, json.encode(data))
end

-- A slider and the box beside it always say the same.
local function setSlider(id, maximum)
	local slider = child(id .. 'Slider')
	maximum = math.max(1, maximum or 1)
	syncing = true
	slider:setRange(1, maximum)
	slider:setStep(math.max(1, math.floor(maximum / 100)))
	slider:setEnabled(maximum > 1)
	slider:setValue(math.max(1, math.min(maximum, tonumber(child(id .. 'Amount'):getText()) or 1)))
	syncing = false
end

local function bindSlider(id)
	child(id .. 'Slider').onValueChange = function(_, value)
		if syncing then return end
		syncing = true
		child(id .. 'Amount'):setText(tostring(value))
		syncing = false
	end
end

-- ------------------------------------------------------------ words and numbers

local SMALL = { of = true, the = true, a = true, an = true, ['and'] = true, ['in'] = true, on = true, to = true, with = true, ['for'] = true }

local function title(name)
	local first = true
	return (name:gsub("[%a][%w']*", function(word)
		if not first and SMALL[word] then return word end
		first = false
		return word:sub(1, 1):upper() .. word:sub(2)
	end))
end

local function money(n)
	local text = string.format('%.0f', math.floor(n or 0))
	return (text:reverse():gsub('(%d%d%d)', '%1,'):reverse():gsub('^,', ''))
end

-- 9,250 stays, 15,364 -> 15.3k, 3,000,000 -> 3kk
local function short(n)
	if n < 10000 then return money(n) end
	local value, unit = n / 1000, 'k'
	if n >= 1000000 then value, unit = n / 1000000, 'kk' end
	local text = value >= 100 and string.format('%d', math.floor(value)) or string.format('%.1f', math.floor(value * 10) / 10):gsub('%.0$', '')
	return text .. unit
end

-- "5k", "1.5kk", "12,000" -> a number
local function readNumber(text)
	text = text:lower():gsub('[%s,]', '')
	local digits, unit = text:match('^(%d*%.?%d*)(k*)$')
	local value = tonumber(digits or '')
	if not value then return nil end
	return math.floor(value * 1000 ^ #unit + 0.5)
end

local function timeText(seconds)
	seconds = math.max(0, seconds)
	if seconds < 3600 then return math.max(1, math.floor(seconds / 60)) .. ' min' end
	if seconds < 86400 then return math.floor(seconds / 3600) .. ' h' end
	local days = math.floor(seconds / 86400 + 0.5)
	return days .. (days == 1 and ' day' or ' days')
end

-- Shortens a line so that it ends with "..." and not in the middle of a word.
local function fitText(label, text)
	label:setText(text)
	local width = label:getWidth()
	if width <= 0 or label:getTextSize().width <= width then return end
	while #text > 1 and label:getTextSize().width > width do
		text = text:sub(1, #text - 1)
		label:setText(text .. '...')
	end
end

local function setStatus(text, good)
	local label = child('status')
	label:setColor(good == nil and '#c8c8c8' or good and GREEN or RED)
	fitText(label, text or '')
end

local function entryOf(id) return catalogById[id] end
local function nameOf(id) return catalogById[id] and catalogById[id].title or 'Item ' .. id end

local function countOf(id, tier)
	local row = owned[id] and owned[id][tier]
	return row and row[1] + row[2] or 0
end

-- The best offer of one sort: the cheapest for sale, the highest wanted.
local function bestOffer(id, sale, tier)
	local best, amount = nil, 0
	for _, row in ipairs(summary[id] or {}) do
		if row[3] == sale and (tier == nil or row[2] == tier) then
			amount = amount + row[5]
			if not best or (sale == SELL and row[4] < best) or (sale == BUY and row[4] > best) then best = row[4] end
		end
	end
	return best, amount
end

-- ------------------------------------------------------------ long lists

-- Shows any number of rows with only as many widgets as fit in the panel.
local function drawList(list)
	for i, row in ipairs(list.widgets) do
		local data = list.data[i + list.bar:getValue()]
		row:setVisible(data ~= nil)
		row.data = data
		if data then
			list.fill(row, data)
			row:setBackgroundColor(row:isOn() and '#6a6a6a' or (i + list.bar:getValue()) % 2 == 0 and '#484848' or '#414141')
		end
	end
end

local function setList(id, data, emptyText, height)
	local list = lists[id]
	list.height = height or list.height
	list.data = data
	local fit = math.max(1, math.floor(list.panel:getHeight() / list.height))
	for i = #list.widgets + 1, fit do
		local row = g_ui.createWidget(list.style, list.panel)
		list.widgets[i] = row
		row.onClick = function(widget) if widget.data and list.click then list.click(widget.data) end end
		if list.setup then list.setup(row) end
	end
	for i = #list.widgets, fit + 1, -1 do
		list.widgets[i]:destroy()
		list.widgets[i] = nil
	end
	for i, row in ipairs(list.widgets) do
		row:setHeight(list.height)
		row:setMarginTop((i - 1) * list.height)
	end
	local bar = list.bar
	bar.onValueChange = nil
	bar:setMinimum(0)
	bar:setMaximum(math.max(0, #data - fit))
	bar:setValue(math.min(bar:getValue(), math.max(0, #data - fit)))
	bar.onValueChange = function() drawList(list) end
	list.empty:setText(#data == 0 and emptyText or '')
	drawList(list)
end

local function newList(id, style, height, fill, click, setup)
	local widget = child(id)
	local list = {
		panel = widget:getChildById('rows'), bar = widget:getChildById('bar'), empty = widget:getChildById('empty'),
		style = style, height = height, fill = fill, click = click, setup = setup, widgets = {}, data = {},
	}
	widget.onMouseWheel = function(_, _, direction)
		list.bar:setValue(list.bar:getValue() + (direction == MouseWheelUp and -3 or 3))
		return true
	end
	lists[id] = list
end

local function toTop(id) lists[id].bar:setValue(0) end

-- ------------------------------------------------------------ the left side

local function shownTier()
	return child('onlyCraftable'):isChecked() and CRAFTABLE or nil
end

local function rightVocation(entry)
	if entry.vocations == '' then return true end
	local base = (info.voc or ''):match('(%a+)$') or ''
	return entry.vocations:find(base, 1, true) ~= nil
end

local function interesting(entry)
	return summary[entry.id] ~= nil and #summary[entry.id] > 0 or owned[entry.id] ~= nil
end

-- Every word of the search has to be in the name, in any order: "plate magic" finds
-- Magic Plate Armor too.
local function allWords(name, words)
	for _, word in ipairs(words) do
		if not name:find(word, 1, true) then return nil end
	end
	return 0
end

refreshList = function()
	local text = child('search'):getText():lower():gsub('^%s+', ''):gsub('%s+$', '')
	local option = child('category'):getCurrentOption()
	local category = option and option.data or 0
	local craftable, mine = child('onlyCraftable'):isChecked(), child('onlyMine'):isChecked()
	local level, vocation = child('onlyLevel'):isChecked(), child('onlyVoc'):isChecked()
	local tier = shownTier()

	-- Names that begin with the words come first, then a word in the name, then
	-- the rest. In each: first what somebody sells, wants or owns.
	local groups = { {}, {}, {}, {}, {}, {} }
	local words = {}
	for word in text:gmatch('%S+') do words[#words + 1] = word end
	for _, entry in ipairs(catalog) do
		local at = text == '' and 1 or entry.name:find(text, 1, true) or allWords(entry.name, words)
		if at and (category == 0 or entry.category == category) and (not craftable or entry.craftable) and
				(not level or entry.level <= (info.level or 0)) and (not vocation or rightVocation(entry)) and
				(not mine or (tier and countOf(entry.id, tier) > 0 or not tier and owned[entry.id])) then
			-- "ore" finds Iron Ore before Soul Core.
			local match = at == 1 and 0 or (' ' .. entry.name):find(' ' .. text, 1, true) and 2 or 4
			local group = match + (interesting(entry) and 1 or 2)
			table.insert(groups[group], entry)
		end
	end
	local rows = {}
	for _, group in ipairs(groups) do
		for _, entry in ipairs(group) do rows[#rows + 1] = entry end
	end
	local empty = #catalog == 0 and tr('Loading...') or mine and tr('You have nothing like this to sell. Put it in your depot or your Supply Stash.') or tr('Nothing found.')
	setList('items', rows, empty)
end

local function fillListRow(row, entry)
	local tier = shownTier()
	row.item:setItemId(entry.id)
	row:setOn(entry.id == chosen)
	fitText(row.name, entry.title)
	local price = bestOffer(entry.id, SELL, tier)
	local wish = bestOffer(entry.id, BUY, tier)
	if price then
		row.price:setText(tr('from %s', money(price)))
		row.price:setColor('#c0c0c0')
	elseif wish then
		row.price:setText(tr('wanted for %s', money(wish)))
		row.price:setColor('#c0c0c0')
	else
		row.price:setText('-')
		row.price:setColor('#808080')
	end
	local count = tier and countOf(entry.id, tier) or owned[entry.id] and owned[entry.id].total or 0
	row.owned:setText(count > 0 and tr('x %s', count >= 100000 and short(count) or money(count)) or '')
end

local function isStarred(id) return table.find(stars, id) ~= nil end

local function refreshStars()
	local panel = child('stars')
	for i, id in ipairs(stars) do
		local widget = panel:getChildByIndex(i) or g_ui.createWidget('MkStar', panel)
		widget.item:setItemId(id)
		widget:setOn(id == chosen)
		local price = bestOffer(id, SELL)
		widget:setTooltip(nameOf(id) .. '\n' .. (price and tr('Cheapest now: %s gold', money(price)) or tr('None for sale')))
		widget.onClick = function() selectItem(id) end
	end
	-- Empty places show that there is room for more.
	local places = math.max(6, math.ceil(#stars / 6) * 6)
	for i = #stars + 1, places do
		local widget = panel:getChildByIndex(i) or g_ui.createWidget('MkStar', panel)
		widget.item:setItemId(0)
		widget:setOn(false)
		widget:setTooltip(tr('Pick an item and click its star to keep it here.'))
		widget.onClick = nil
	end
	for i = panel:getChildCount(), places + 1, -1 do panel:getChildByIndex(i):destroy() end
	panel:setHeight(#stars > 6 and window:getHeight() >= 520 and 79 or 36)
end

local function showStar()
	child('star'):setImageSource('/modules/game_market/img/' .. (isStarred(chosen) and 'star_on' or 'star_off'))
end

local function toggleStar()
	if not chosen then return end
	local at = table.find(stars, chosen)
	if at then table.remove(stars, at) else table.insert(stars, chosen) end
	showStar()
	refreshStars()
	send('stars', { list = stars })
	addEvent(function() if window then refreshList() end end)
end

-- ------------------------------------------------------------ the right side

local function clearConfirm()
	removeEvent(confirmEvent)
	confirmEvent, confirmKey = nil, nil
	if window then
		child('buyButton'):setText(tr('Accept'))
		child('sellButton'):setText(tr('Accept'))
		child('create'):setText(tr('Create'))
	end
end

-- Runs `action`, but asks for a second click when `warning` says something.
local function careful(button, key, warning, action)
	if waiting then return end
	if warning and confirmKey ~= key then
		clearConfirm()
		confirmKey = key
		button:setText(tr('Yes, do it'))
		setStatus(warning, false)
		confirmEvent = scheduleEvent(function()
			clearConfirm()
			setStatus('')
		end, CONFIRM_MS)
		return
	end
	clearConfirm()
	waiting = true
	removeEvent(waitEvent)
	waitEvent = scheduleEvent(function() waiting = false end, 5000)
	action()
end

local function usualPrice(tier)
	local sum, count = 0, 0
	for _, trade in ipairs(detail and detail.recent or {}) do
		if tier == nil or trade[3] == tier then sum, count = sum + trade[1] * trade[2], count + trade[2] end
	end
	return count > 0 and math.floor(sum / count + 0.5) or nil
end

local function amountIn(id) return readNumber(child(id):getText()) or 0 end

-- The word on an offer: "Rare", "Craftable", or nothing special.
local function fillOffer(row, offer, picked)
	local entry = entryOf(chosen)
	local word = KINDS[offer[2]] or KINDS[0]
	row.kind:setText((entry and entry.craftable) and word.name or '')
	row.kind:setColor(offer[2] == 0 and '#c0c0c0' or word.color)
	fitText(row.bonus, table.concat(offer[8] or {}, ', '))
	row:setTooltip(#(offer[8] or {}) > 0 and table.concat(offer[8], '\n') or '')
	row.amount:setText(money(offer[3]))
	row.price:setText(money(offer[4]))
	row.total:setText(money(offer[3] * offer[4]))
	fitText(row.who, offer[7] == 1 and tr('You') or offer[5])
	row.who:setColor(offer[7] == 1 and '#ffffff' or '#c0c0c0')
	row.ends:setText(timeText(offer[6]))
	row:setOn(picked ~= nil and picked[1] == offer[1])
end

local pickFirst
pickFirst = function(rows, old, fits)
	for _, offer in ipairs(rows) do
		if old and offer[1] == old[1] then return offer end
	end
	for _, offer in ipairs(rows) do
		if offer[7] ~= 1 and (not fits or fits(offer)) then return offer end
	end
	return fits and pickFirst(rows) or nil
end

local function sellable(tier)
	return countOf(chosen, tier)
end

local function maxBuy(offer)
	return math.max(1, math.min(offer[3], math.floor((info.gold or 0) / math.max(1, offer[4]))))
end

local function refreshBuyLine()
	local offer = buyPick
	local amount = amountIn('buyAmount')
	child('buyButton'):setEnabled(offer ~= nil and amount > 0 and amount <= offer[3])
	setSlider('buy', offer and maxBuy(offer))
	local text = child('buyText')
	if not offer then return text:setText('') end
	local cost = amount * offer[4]
	if amount > offer[3] then
		text:setText(tr('This offer has %s.', money(offer[3])))
		text:setColor(RED)
	elseif cost > (info.gold or 0) then
		text:setText(tr('Total: %s. You have %s.', money(cost), money(info.gold)))
		text:setColor(RED)
		child('buyButton'):setEnabled(false)
	else
		text:setText(tr('Total: %s gold', money(cost)))
		text:setColor('#c8c8c8')
	end
end

local function refreshSellLine()
	local offer = sellPick
	local amount = amountIn('sellAmount')
	local have = offer and sellable(offer[2]) or 0
	child('sellButton'):setEnabled(offer ~= nil and amount > 0 and amount <= math.min(have, offer[3]))
	setSlider('sell', offer and math.min(have, offer[3]))
	local text = child('sellText')
	if not offer then return text:setText('') end
	if have == 0 then
		text:setText(tr('You have none to sell.'))
		text:setColor(GREY)
	elseif amount > math.min(have, offer[3]) then
		text:setText(amount > have and tr('You have %s.', money(have)) or tr('They want %s.', money(offer[3])))
		text:setColor(RED)
	else
		text:setText(tr('Total: %s gold', money(amount * offer[4])))
		text:setColor('#c8c8c8')
	end
end

local function pickBuy(offer, keepAmount)
	if offer and offer[7] == 1 then
		setStatus(tr('This is your own offer. You can take it down in My Offers.'))
		return
	end
	buyPick = offer
	if not offer then child('buyAmount'):setText('')
	elseif not keepAmount then child('buyAmount'):setText('1') end
	drawList(lists.sells)
	refreshBuyLine()
end

local function pickSell(offer, keepAmount)
	if offer and offer[7] == 1 then
		setStatus(tr('This is your own offer. You can take it down in My Offers.'))
		return
	end
	sellPick = offer
	if not offer then
		child('sellAmount'):setText('')
	elseif not keepAmount then
		child('sellAmount'):setText(tostring(math.max(1, math.min(offer[3], sellable(offer[2])))))
	end
	drawList(lists.buys)
	refreshSellLine()
end

-- The list says what exists: All, Normal (3), Craftable (12) ...
local function refreshKinds()
	local panel = child('kinds')
	panel:destroyChildren()
	local entry = entryOf(chosen)
	local show = entry ~= nil and entry.craftable
	for _, id in ipairs({ 'sellsHeads', 'buysHeads' }) do child(id).kind:setText(show and tr('Kind') or '') end
	fitLists()
	if not show then return end
	local counts, all = {}, 0
	for _, list in ipairs({ detail and detail.sells or {}, detail and detail.buys or {} }) do
		for _, offer in ipairs(list) do
			counts[offer[2]] = (counts[offer[2]] or 0) + 1
			all = all + 1
		end
	end
	local x = 0
	-- From the right: Craftable, Normal, All.
	local function chip(name, tier, count)
		local button = g_ui.createWidget('MkButton', panel)
		button:addAnchor(AnchorTop, 'parent', AnchorTop)
		button:addAnchor(AnchorRight, 'parent', AnchorRight)
		button:setText(name .. (count > 0 and ' (' .. count .. ')' or ''))
		local width = button:getTextSize().width + 16
		button:setSize({ width = width, height = 19 })
		button:setMarginRight(x)
		button:setOn(kind == tier)
		if tier == nil and info.sellsRare ~= 1 then button:setTooltip(tr('Rare, Superior, Exalted and Prime gear: trade with other players.')) end
		button.onClick = function()
			kind = tier
			buyPick, sellPick = nil, nil
			kindOptions = {}
			refreshCard()
			refreshKinds()
			showOffers()
			refreshOwnOffer()
		end
		x = x + width + 3
	end
	local order = info.sellsRare == 1 and KIND_ORDER or { 0, CRAFTABLE }
	for i = #order, 1, -1 do chip(KINDS[order[i]].name, order[i], counts[order[i]] or 0) end
	chip(tr('All'), nil, all)
end

local function filtered(rows)
	local out = {}
	for _, offer in ipairs(rows or {}) do
		if kind == nil or offer[2] == kind then out[#out + 1] = offer end
	end
	return out
end

showOffers = function()
	if not chosen or not detail then return end
	local sells, buys = filtered(detail.sells), filtered(detail.buys)
	buyPick, sellPick = pickFirst(sells, buyPick), pickFirst(buys, sellPick, function(offer) return countOf(chosen, offer[2]) > 0 end)
	local height = 18
	for _, offer in ipairs(sells) do
		if #(offer[8] or {}) > 0 then height = 33 end
	end
	local what = kind and tr('a %s one', KINDS[kind].name:lower()) or tr('this')
	setList('sells', sells, tr('Nobody sells %s right now.\nChoose Buy in Create Offer to ask for it.', what), height)
	setList('buys', buys, tr('Nobody asks for %s right now.', what), 18)
	pickBuy(buyPick, amountIn('buyAmount') > 0)
	pickSell(sellPick, amountIn('sellAmount') > 0 and sellPick ~= nil and amountIn('sellAmount') <= sellPick[3])
end

refreshCard = function()
	local entry = entryOf(chosen)
	child('card'):getChildById('slot').item:setItemId(chosen)
	fitText(child('card'):getChildById('name'), entry.title)
	showStar()
	local stash, depot = 0, 0
	for tier, row in pairs(owned[chosen] or {}) do
		if tier ~= 'total' then stash, depot = stash + row[1], depot + row[2] end
	end
	local text, tip
	if chosen == info.coin then
		text = tr('You have %s', money(info.coins))
		if stash < (info.coins or 0) then
			text = tr('You have %s, %s to sell', money(info.coins), money(stash))
			tip = (info.hold or 0) > 0 and tr('New coins can be sold after %d days.', info.hold) or nil
		end
	elseif stash + depot == 0 then
		text = tr('You have none')
	else
		text = tr('You have %s', money(stash + depot))
		local where = {}
		if stash > 0 then where[#where + 1] = tr('Supply Stash: %s', money(stash)) end
		if depot > 0 then where[#where + 1] = tr('Depot and inbox: %s', money(depot)) end
		tip = table.concat(where, '\n')
	end
	fitText(child('have'), text)

	-- A Normal and a Craftable one are not worth the same: no price for "All".
	local usual = detail and (kind or not entry.craftable) and usualPrice(kind or 0)
	local price = usual and tr('Usual price %s', money(usual)) or detail and (detail.shop or 0) > 0 and tr('Shops pay %s', money(detail.shop)) or ''
	fitText(child('prices'), price)
	child('card'):setTooltip(tip or '')
	refreshDetails()
end

-- The Details page: what the item is, and what it was sold for.
refreshDetails = function()
	if page ~= 'details' or not chosen then return end
	local entry = entryOf(chosen)
	child('detailItem'):setItemId(chosen)
	child('detailName'):setText(entry.title .. (kind and kind > 0 and ' (' .. KINDS[kind].name .. ')' or ''))
	local facts, numbers, sold = {}, {}, {}
	for _, fact in ipairs(detail and detail.facts or {}) do
		local word = FACTS[fact[1]]
		if word then facts[#facts + 1] = { word == '' and tr('About') or word, fact[2] } end
	end
	if detail and (detail.shop or 0) > 0 then facts[#facts + 1] = { tr('Shops pay'), tr('%s gold', money(detail.shop)) } end
	local count, sum, high, low = 0, 0, nil, nil
	for _, trade in ipairs(detail and detail.recent or {}) do
		if kind == nil or trade[3] == kind then
			count, sum = count + trade[2], sum + trade[1] * trade[2]
			high, low = math.max(high or 0, trade[1]), math.min(low or trade[1], trade[1])
			sold[#sold + 1] = { tr('%s ago', timeText(trade[5] or 0)), tr('%s x %s gold', money(trade[2]), money(trade[1])) ..
				(trade[3] > 0 and ' (' .. KINDS[trade[3]].name .. ')' or '') }
		end
	end
	local function gold(n) return n and tr('%s gold', money(n)) or '-' end
	numbers[1] = { tr('Sold'), count > 0 and money(count) or '-' }
	numbers[2] = { tr('Highest price'), gold(high) }
	numbers[3] = { tr('Average price'), gold(count > 0 and sum / count or nil) }
	numbers[4] = { tr('Lowest price'), gold(low) }
	numbers[5] = { tr('Cheapest now'), gold(bestOffer(chosen, SELL, kind)) }
	numbers[6] = { tr('Best buyer now'), gold(bestOffer(chosen, BUY, kind)) }
	setList('facts', facts, tr('Nothing special about this item.'))
	setList('numbers', numbers, '')
	setList('sold', sold, tr('Nobody has sold this yet.'))
end

-- ------------------------------------------------------------ your own offer

local function offerKind()
	local option = child('offerKind'):getCurrentOption()
	return option and kindOptions[option.data] or nil
end

-- What people ask now, and a price that would be the first to go.
local function suggestedPrice(tier)
	if mode == SELL then
		return bestOffer(chosen, SELL, tier) or bestOffer(chosen, BUY, tier) or usualPrice(tier) or
			(detail and detail.shop > 0 and tier == 0 and detail.shop * 2) or nil
	end
	return bestOffer(chosen, BUY, tier) or usualPrice(tier) or bestOffer(chosen, SELL, tier)
end

local function fee(total) return math.max(20, math.min(1000, math.ceil(total / 100))) end

local function refreshHelp()
	local option = offerKind()
	local help, button = child('help'), child('create')
	button:setEnabled(false)
	if not chosen or not option then
		fitText(help, mode == SELL and tr('You have none of these. Things in your Supply Stash, depot or inbox can be sold.') or '')
		help:setColor(GREY)
		return
	end
	local amount, price = amountIn('offerAmount'), readNumber(child('offerPrice'):getText()) or 0
	local total = amount * price
	local cost = fee(total)
	local low, high = bestOffer(chosen, SELL, option.tier), bestOffer(chosen, BUY, option.tier)
	local text, color = '', '#c8c8c8'
	if amount < 1 or price < 1 then
		text = low and tr('Cheapest now: %s gold.', money(low)) or high and tr('Someone pays %s gold.', money(high)) or
			tr('Write a price for each.')
	elseif mode == SELL and amount > option.count then
		text, color = tr('You have %s.', money(option.count)), RED
	elseif total > MAX_PRICE then
		text, color = tr('One offer can be worth at most %s gold.', money(MAX_PRICE)), RED
	elseif mode == SELL and cost > (info.gold or 0) then
		text, color = tr('The fee is %s gold. You do not have that much.', money(cost)), RED
	elseif mode == BUY and total + cost > (info.gold or 0) then
		text, color = tr('You need %s gold. You have %s.', money(total + cost), money(info.gold)), RED
	else
		button:setEnabled(true)
		if mode == SELL then
			text = tr('You get %s gold when it sells. Fee now: %s.', money(total), money(cost))
			if high and high >= price then
				text, color = tr('Someone already pays %s gold. Accept their offer above.', money(high)), '#ffffff'
			elseif low and price > low then
				text = text .. ' ' .. tr('Cheapest now: %s.', money(low))
			end
		else
			text = tr('You pay %s gold now, and a fee of %s.', money(total), money(cost))
			if low and low <= price then
				text, color = tr('Someone already sells for %s gold. Accept that offer above.', money(low)), '#ffffff'
			elseif high and price < high then
				text = text .. ' ' .. tr('Others pay %s.', money(high))
			end
		end
	end
	help:setColor(color)
	fitText(help, text)
end

local function offerMax()
	local option = offerKind()
	if not option or not entryOf(chosen) then return 1 end
	local most = entryOf(chosen).byNumber and 64000 or 2000
	if mode == SELL then return math.min(option.count, most) end
	local price = readNumber(child('offerPrice'):getText()) or 0
	return price > 0 and math.max(1, math.min(most, math.floor((info.gold or 0) / price))) or 1
end

-- Selling loot: all of it. Selling gear or coins, or buying: one.
function fillAmount()
	local entry = entryOf(chosen)
	child('offerAmount'):setText(tostring(mode == SELL and entry and not entry.craftable and entry.byNumber and chosen ~= info.coin and offerMax() or 1))
	setSlider('offer', offerMax())
end

local function fillPrice()
	local option = offerKind()
	if priceTouched then return refreshHelp() end
	local price = option and suggestedPrice(option.tier)
	child('offerPrice'):setText(price and tostring(price) or '')
	priceTouched = false
	refreshHelp()
end

refreshOwnOffer = function()
	local combo = child('offerKind')
	local entry = entryOf(chosen)
	local old = offerKind()
	child('modeSell'):setChecked(mode == SELL)
	child('modeBuy'):setChecked(mode == BUY)
	kindOptions = {}
	if entry then
		if mode == BUY then
			kindOptions[1] = { tier = 0, count = 64000, text = entry.craftable and tr('Normal') or entry.title }
			if entry.craftable then kindOptions[2] = { tier = CRAFTABLE, count = 64000, text = tr('Craftable') } end
		else
			for _, tier in ipairs({ 0, CRAFTABLE }) do
				local count = countOf(chosen, tier)
				if count > 0 then
					local name = entry.craftable and KINDS[tier].name or entry.title
					kindOptions[#kindOptions + 1] = { tier = tier, count = count, text = tr('%s (you have %s)', name, money(count)) }
				end
			end
			for _, item in ipairs(info.rare or {}) do
				if item[1] == chosen then
					local text = KINDS[item[2]].name .. ': ' .. table.concat(item[4], ', ')
					if #text > 50 then text = text:sub(1, 47) .. '...' end
					kindOptions[#kindOptions + 1] = { tier = item[2], count = 1, key = item[3], text = text, bonus = table.concat(item[4], '\n') }
				end
			end
		end
	end
	combo.onOptionChange = nil
	combo:clearOptions()
	local pick = 1
	for i, option in ipairs(kindOptions) do
		-- Two items can read the same; the box finds its options by text.
		for j = 1, i - 1 do
			if kindOptions[j].text == option.text then option.text = option.text .. ' #' .. i end
		end
		combo:addOption(option.text, i)
		if old and old.tier == option.tier and old.key == option.key then pick = i
		elseif not old and kind == option.tier then pick = i end
	end
	if #kindOptions == 0 then combo:addOption(tr('Nothing to sell'), 0) end
	combo:setCurrentIndex(pick, true)
	combo:setTooltip(kindOptions[pick] and kindOptions[pick].bonus or '')
	-- One kind only: nothing to choose, so nothing to show.
	combo:setVisible(#kindOptions > 1)
	combo.onOptionChange = function()
		priceTouched = false
		local option = offerKind()
		fillAmount()
		combo:setTooltip(option and option.bonus or '')
		fillPrice()
	end
	fillPrice()
	-- The one item of its kind is gone: do not put its price on the next one.
	local now = offerKind()
	if old and old.key and mode == SELL and now and now.key ~= old.key then
		child('offerPrice'):setText('')
	end
end

local function setMode(value)
	mode = value
	priceTouched = false
	refreshOwnOffer()
	fillAmount()
	refreshHelp()
end

-- ------------------------------------------------------------ choosing an item

selectItem = function(id, tier)
	if not entryOf(id) then return end
	if page ~= 'market' and page ~= 'details' then showPage('market') end
	clearConfirm()
	if id ~= chosen or tier ~= nil then
		detail, buyPick, sellPick = nil, nil, nil
		kindOptions = {}
		chosen = id
		kind = entryOf(id).craftable and (tier or shownTier()) or nil
		priceTouched = false
		mode = (owned[id] and (kind == nil or countOf(id, kind) > 0)) and SELL or BUY
		child('buyAmount'):setText('')
		child('sellAmount'):setText('')
		child('offerAmount'):setText('1')
		setList('sells', {}, tr('Loading...'))
		setList('buys', {}, '')
		refreshBuyLine()
		refreshSellLine()
	end
	local fresh = detail == nil
	refreshCard()
	refreshKinds()
	refreshOwnOffer()
	if fresh then fillAmount() refreshHelp() end
	drawList(lists.items)
	refreshStars()
	send('item', { i = id })
end

local function tierPrice(offer)
	local usual = usualPrice(offer[2])
	return usual, offer[4]
end

local function buy()
	local offer, amount = buyPick, amountIn('buyAmount')
	if not offer or amount < 1 then return end
	local usual, price = tierPrice(offer)
	local warning = usual and price > usual * 3 and tr('This is much more than the usual %s gold. Buy anyway?', money(usual)) or nil
	careful(child('buyButton'), 'buy' .. offer[1] .. ':' .. amount, warning, function() send('accept', { o = offer[1], n = amount }) end)
end

local function sellTo()
	local offer, amount = sellPick, amountIn('sellAmount')
	if not offer or amount < 1 then return end
	local usual, price = tierPrice(offer)
	local warning = usual and price * 3 < usual and tr('This is much less than the usual %s gold. Sell anyway?', money(usual)) or nil
	careful(child('sellButton'), 'sell' .. offer[1] .. ':' .. amount, warning, function() send('accept', { o = offer[1], n = amount }) end)
end

local function create()
	local option = offerKind()
	if not option then return end
	local amount, price = amountIn('offerAmount'), readNumber(child('offerPrice'):getText()) or 0
	local low, high = bestOffer(chosen, SELL, option.tier), bestOffer(chosen, BUY, option.tier)
	local usual = usualPrice(option.tier)
	local warning
	if mode == SELL and high and high > price then
		warning = tr('Someone already pays %s gold each. Offer it for less anyway?', money(high))
	elseif mode == BUY and low and low < price then
		warning = tr('Someone already sells for %s gold each. Offer more anyway?', money(low))
	elseif mode == SELL and usual and price * 3 < usual then
		warning = tr('The usual price is %s gold. Sell for %s?', money(usual), money(price))
	elseif mode == BUY and usual and price > usual * 3 then
		warning = tr('The usual price is %s gold. Pay %s?', money(usual), money(price))
	end
	careful(child('create'), table.concat({ 'new', chosen, option.tier, amount, price, mode }, ':'), warning, function()
		priceTouched = false
		send('create', { s = mode, i = chosen, t = option.tier, n = amount, p = price, k = option.key, h = child('hidden'):isChecked() and 1 or 0 })
	end)
end

-- ------------------------------------------------------------ my offers and history

local WORDS = {
	[1] = { [SELL] = 'Taken down', [BUY] = 'Taken down' },
	[2] = { [SELL] = 'Ran out of time', [BUY] = 'Ran out of time' },
	[3] = { [SELL] = 'Sold', [BUY] = 'Bought' },
	[4] = { [SELL] = 'Sold', [BUY] = 'Bought' },
}

local myRows = { mine = {}, history = {} }

local function kindName(id, tier)
	return (tier > 0 and KINDS[tier] and KINDS[tier].name .. ' ' or '') .. nameOf(id)
end

local function fillMine(row, data)
	row.item:setItemId(data.id)
	fitText(row.name, money(data.amount) .. ' x ' .. kindName(data.id, data.tier))
	row.name:setColor(data.tier > 0 and KINDS[data.tier].color or WHITE)
	fitText(row.note, data.note)
	row.note:setColor(data.color or '#c8c8c8')
	row:setTooltip(data.tip or '')
	row.price:setText(tr('%s gold', money(data.amount * data.price)))
	row.each:setText(data.amount > 1 and tr('%s each', money(data.price)) or '')
	row.when:setText(data.when)
	row.button:setVisible(data.offer ~= nil)
	row.button:setText(confirmKey == 'cancel' .. tostring(data.offer) and tr('Sure?') or tr('Cancel'))
	row.button.onClick = function()
		if waiting then return end
		local key = 'cancel' .. data.offer
		if confirmKey ~= key then
			clearConfirm()
			confirmKey = key
			confirmEvent = scheduleEvent(function() clearConfirm() drawList(lists.mine) end, CONFIRM_MS)
			return drawList(lists.mine)
		end
		clearConfirm()
		waiting = true
		removeEvent(waitEvent)
		waitEvent = scheduleEvent(function() waiting = false end, 5000)
		send('cancel', { o = data.offer })
	end
end

local function refreshMine()
	if page == 'mine' then
		setList('mine', myRows.mine, tr('You have no offers. Pick an item in the Market and make one.'))
	elseif page == 'history' then
		setList('mine', myRows.history, tr('Nothing bought or sold yet.'))
	end
end

local function onMine(data)
	myRows = { mine = {}, history = {} }
	for _, offer in ipairs(data.offers or {}) do
		local bonus = table.concat(offer[8] or {}, ', ')
		table.insert(myRows.mine, {
			id = offer[9], tier = offer[2], amount = offer[3], price = offer[4], offer = offer[1],
			note = (offer[10] == SELL and tr('For sale') or tr('Wanted')) .. (bonus ~= '' and ': ' .. bonus or ''),
			color = offer[10] == SELL and GOLD or GREEN, tip = table.concat(offer[8] or {}, '\n'),
			when = tr('%s left', timeText(offer[6])),
		})
	end
	for _, row in ipairs(data.history or {}) do
		local done = row[6] == 3 or row[6] == 4
		table.insert(myRows.history, {
			id = row[1], tier = row[2], amount = row[4], price = row[5],
			note = tr((WORDS[row[6]] or WORDS[1])[row[3]] or ''), color = done and (row[3] == SELL and GREEN or BLUE) or GREY,
			when = tr('%s ago', timeText(row[7])),
		})
	end
	refreshMine()
end

function showPage(name)
	page = name
	clearConfirm()
	local mine = name == 'mine' or name == 'history'
	child('pageMarket'):setVisible(name == 'market')
	child('pageDetails'):setVisible(name == 'details')
	child('pageMine'):setVisible(mine)
	child('tabMarket'):setOn(name == 'market')
	child('tabDetails'):setOn(name == 'details')
	child('tabMine'):setOn(mine)
	child('subOffers'):setOn(name == 'mine')
	child('subHistory'):setOn(name == 'history')
	fitLists()
	refreshDetails()
	if mine then
		toTop('mine')
		refreshMine()
		send('mine')
	end
end

-- ------------------------------------------------------------ from the server

local function setCatalog(data)
	catalog, catalogById, catalogVersion = {}, {}, data.v
	for _, row in ipairs(data.items) do
		local entry = {
			id = row[1], name = row[2]:lower(), title = title(row[2]), category = row[3], craftable = row[4] == 1,
			level = row[5], vocations = row[6], byNumber = row[7] == 1,
		}
		catalog[#catalog + 1] = entry
		catalogById[entry.id] = entry
	end
	table.sort(catalog, function(a, b) return a.name < b.name or a.name == b.name and a.id < b.id end)
end

local function onInfo(data)
	local oldStars = stars
	info = data
	owned = {}
	for _, row in ipairs(data.own or {}) do
		local item = owned[row[1]] or { total = 0 }
		item[row[2]] = { row[3], row[4] }
		item.total = item.total + row[3] + row[4]
		owned[row[1]] = item
	end
	if data.sum then
		summary = {}
		for _, row in ipairs(data.sum) do
			summary[row[1]] = summary[row[1]] or {}
			table.insert(summary[row[1]], row)
		end
	end
	stars = data.stars or oldStars
	child('gold'):setText(money(data.gold))
	child('coins'):setText(money(data.coins))
	child('coinIcon'):setImageSource('/images/store/coin')
	child('goldIcon'):setImageSource('/images/store/icon-goldcoin')

	if data.open == 1 then
		waiting = false
		setStatus('')
		window:show()
		window:raise()
		window:focus()
		fit()
		if wanted or page ~= 'market' then showPage('market') end
		-- Ready to type at once, over the word from last time. (On a phone the field opens the keyboard when it is touched.)
		if not g_app.isMobile() then
			child('search'):recursiveFocus()
			child('search'):selectAll()
		end
	end
	if not window:isVisible() then return end
	refreshStars()
	refreshList()
	if data.open == 1 then
		local id, tier = nil, nil
		if wanted then id, tier = wanted[1], wanted[2] end
		wanted = nil
		id = id or chosen or stars[1] or data.coin
		chosen = nil
		selectItem(id, tier)
		if tier and countOf(id, tier) > 0 then setMode(SELL) end
	elseif chosen then
		refreshCard()
		refreshOwnOffer()
		refreshBuyLine()
		refreshSellLine()
	end
end

local handlers = {}

function handlers.cat(data) setCatalog(data) end
function handlers.info(data) onInfo(data) end
function handlers.mine(data) onMine(data) end
function handlers.close() hide() end

function handlers.sum(data)
	summary[data.i] = data.rows and #data.rows > 0 and data.rows or nil
	if not window:isVisible() then return end
	drawList(lists.items)
	refreshStars()
	refreshHelp()
end

function handlers.item(data)
	if data.i ~= chosen then return end
	detail = data
	refreshCard()
	refreshKinds()
	showOffers()
	if not priceTouched then fillPrice() else refreshHelp() end
end

function handlers.done(data)
	waiting = false
	setStatus(data.text, data.ok == 1)
	if data.ok == 1 then
		child('buyAmount'):setText(buyPick and '1' or '')
	end
	refreshHelp()
end

local function onOpcode(protocol, opcode, buffer)
	if buffer:sub(1, 1) == '#' then
		local part, count, text = buffer:match('^#(%d+)/(%d+)#(.*)$')
		part, count = tonumber(part), tonumber(count)
		if not part then return end
		if part == 1 then parts = {} end
		parts[part] = text
		if part < count then return end
		if #parts ~= count then parts = {} return end
		buffer = table.concat(parts)
		parts = {}
	end
	local ok, data = pcall(json.decode, buffer)
	if not ok or type(data) ~= 'table' then return end
	if handlers[data.a] then handlers[data.a](data) end
end

-- The server speaks its old packets until our "hello" arrives. Read them to the
-- end so that nothing after them is lost, and ask for this window instead.
local function onLegacy(protocol, msg)
	local kindOfPacket = msg:getU8()
	if kindOfPacket == 0 then
		local text = msg:getString()
		if modules.game_textmessage then modules.game_textmessage.displayFailureMessage(text) end
	elseif kindOfPacket == 1 then
		msg:getU64()
		msg:getU16()
		msg:getU16()
		local last = msg:getU8() == 1
		for _ = 1, msg:getU16() do
			msg:getU16()
			msg:getU8()
			msg:getString()
			msg:getU16()
			msg:getU8()
		end
		if last then send('open', { v = catalogVersion }) end
	elseif kindOfPacket == 2 then
		hide()
	end
end

-- ------------------------------------------------------------ the window

-- The window follows the screen: 880x620 when there is room, smaller on a phone.
function fit()
	if not window then return end
	local width = math.max(640, math.min(880, rootWidget:getWidth() - 8))
	local height = math.max(360, math.min(620, rootWidget:getHeight() - 8))
	if g_app.isMobile() then
		-- A phone shrinks the whole screen until the window fits (client_mobile). So only the shape
		-- of the screen counts here, or the window would grow each time the screen is shrunk.
		local shape = rootWidget:getWidth() / math.max(1, rootWidget:getHeight())
		width = math.max(640, math.min(880, math.floor(368 * shape)))
		height = math.max(360, math.min(620, math.floor(640 / shape)))
	end
	window:setSize({ width = width, height = height })
	local wide = width >= 780
	child('left'):setWidth(wide and 252 or 214)
	for _, id in ipairs({ 'sellsHeads', 'buysHeads' }) do sizeColumns(child(id), wide) end
	for _, id in ipairs({ 'buy', 'sell' }) do child(id .. 'Slider'):setWidth(wide and 170 or 70) end
	child('onlyMine'):setText(wide and tr('My Items') or tr('Mine'))
	child('onlyMine'):setWidth(wide and 68 or 42)
	child('coinsBox'):setVisible(width >= 700)
	child('offerKind'):setWidth(wide and 176 or 100)
	child('hidden'):setVisible(wide)
	child('offerSlider'):setVisible(wide)
	fitLists()
end

-- On a phone there is no room for Ends At.
function sizeColumns(row, wide)
	row.ends:setWidth(wide and 62 or 0)
	row.total:setWidth(wide and 92 or 78)
	row.price:setWidth(wide and 84 or 72)
	row.amount:setWidth(wide and 54 or 46)
	local gear = chosen and entryOf(chosen) and entryOf(chosen).craftable
	row.kind:setWidth(gear and 64 or 0)
end

-- The two tables share what is left above Create Offer.
function fitLists()
	-- On a low screen Create Offer opens over the tables, with a button.
	local low = window:getHeight() < 520
	child('offerToggle'):setVisible(low and page == 'market')
	child('offerToggle'):setOn(offerOpen)
	child('offer'):setVisible(not low or offerOpen)
	if low then child('offer'):raise() end
	for _, id in ipairs({ 'sellsHeads', 'buysHeads' }) do sizeColumns(child(id), window:getWidth() >= 780) end
	-- page height, less titles, heads, the two Accept lines and Create Offer
	local free = window:getHeight() - 45 - 52 - 121 - (low and 0 or 88)
	local sells = math.max(24, math.floor(free * 0.58))
	child('sells'):setHeight(sells)
	child('buys'):setHeight(math.max(24, free - sells))
end

local function refit()
	if not window or not window:isVisible() then return end
	fit()
	addEvent(function()
		if not window or not window:isVisible() then return end
		refreshList()
		refreshStars()
		showOffers()
		refreshDetails()
		refreshMine()
	end)
end

function hide()
	if not window or not window:isVisible() then return end
	clearConfirm()
	window:hide()
	modules.game_interface.getRootPanel():focus()
end

function close()
	hide()
	send('close')
end

-- For other windows: open the Market on one item. The Supply Stash uses it.
function show(itemId, tier)
	wanted = itemId and { itemId, tier } or nil
	send('open', { v = catalogVersion })
end

function toggle()
	if window:isVisible() then close() else show() end
end

local function online()
	removeEvent(helloEvent)
	-- Extended messages work a moment after the character is in the game.
	helloEvent = scheduleEvent(function() send('hello', { v = catalogVersion }) end, 1500)
end

local function offline()
	removeEvent(helloEvent)
	hide()
	info, owned, summary, stars, chosen, detail, wanted = {}, {}, {}, {}, nil, nil, nil
	myRows = { mine = {}, history = {} }
	waiting = false
end

function init()
	g_ui.importStyle('market')
	window = g_ui.createWidget('MarketWindow', rootWidget)
	window:hide()

	local function offerSetup(row) sizeColumns(row, window:getWidth() >= 780) end
	local function fillFact(row, data)
		row.word:setText(data[1])
		fitText(row.text, data[2])
		row:setTooltip(row.text:getText() ~= data[2] and data[2] or '')
	end
	for _, id in ipairs({ 'facts', 'numbers', 'sold' }) do newList(id, 'MkFact', 18, fillFact) end
	for _, id in ipairs({ 'buy', 'sell', 'offer' }) do bindSlider(id) end
	newList('items', 'MkListRow', 36, fillListRow, function(entry) selectItem(entry.id) end)
	newList('sells', 'MkOffer', 18, function(row, offer) offerSetup(row) fillOffer(row, offer, buyPick) end, pickBuy)
	newList('buys', 'MkOffer', 18, function(row, offer) offerSetup(row) fillOffer(row, offer, sellPick) end, pickSell)
	newList('mine', 'MkMine', 38, fillMine)

	local category = child('category')
	category:addOption(tr('All kinds of items'), 0)
	for _, row in ipairs(CATEGORIES) do category:addOption(tr(row[1]), row[2]) end
	category.onOptionChange = function() toTop('items') refreshList() end
	for _, id in ipairs({ 'onlyMine', 'onlyLevel', 'onlyVoc' }) do
		child(id).onCheckChange = function() toTop('items') refreshList() end
	end
	child('onlyCraftable').onCheckChange = function(widget, checked)
		toTop('items')
		refreshList()
		-- The item on the right follows: Craftable ones, or everything again.
		if chosen and entryOf(chosen) and entryOf(chosen).craftable then
			kind = checked and CRAFTABLE or nil
			buyPick, sellPick = nil, nil
			kindOptions = {}
			refreshCard()
			refreshKinds()
			showOffers()
			refreshOwnOffer()
		end
	end
	child('search').onTextChange = function(widget, text)
		child('searchHint'):setVisible(text == '')
		removeEvent(searchEvent)
		searchEvent = scheduleEvent(function() toTop('items') refreshList() end, 120)
	end
	child('clear').onClick = function()
		-- As in Tibia: the word goes, the filters above stay as they are.
		child('search'):setText('')
		child('search'):recursiveFocus()
	end

	child('star').onClick = toggleStar
	child('tabMarket').onClick = function() showPage('market') end
	child('tabMine').onClick = function() showPage('mine') end
	child('tabDetails').onClick = function() showPage('details') end
	child('subOffers').onClick = function() showPage('mine') end
	child('subHistory').onClick = function() showPage('history') end
	child('modeSell').onClick = function() setMode(SELL) end
	child('modeBuy').onClick = function() setMode(BUY) end

	-- A number box is filled in already: a click marks all of it, so that what
	-- you type replaces it.
	for _, id in ipairs({ 'buyAmount', 'sellAmount', 'offerAmount', 'offerPrice' }) do
		connect(child(id), { onFocusChange = function(widget, focused)
			if focused then scheduleEvent(function() if window and widget:isFocused() then widget:selectAll() end end, 50) end
		end, onClick = function(widget)
			-- A box keeps its focus while you use another part of the window, so the click counts too.
			if not widget:hasSelection() then widget:selectAll() end
		end })
	end
	child('buyAmount').onTextChange = refreshBuyLine
	child('sellAmount').onTextChange = refreshSellLine
	child('buyButton').onClick = buy
	child('sellButton').onClick = sellTo
	child('offerAmount').onTextChange = function()
		if not syncing then setSlider('offer', offerMax()) end
		refreshHelp()
	end
	child('offerPrice').onTextChange = function()
		priceTouched = true
		setSlider('offer', offerMax())
		refreshHelp()
	end
	child('create').onClick = create
	child('offerToggle').onClick = function()
		offerOpen = not offerOpen
		fitLists()
	end

	ProtocolGame.registerExtendedOpcode(OPCODE, onOpcode)
	ProtocolGame.registerOpcode(LEGACY_OPCODE, onLegacy)
	connect(g_game, { onGameStart = online, onGameEnd = offline })
	connect(rootWidget, { onGeometryChange = refit })
	showPage('market')
	if g_game.isOnline() then online() end
end

function terminate()
	disconnect(g_game, { onGameStart = online, onGameEnd = offline })
	disconnect(rootWidget, { onGeometryChange = refit })
	ProtocolGame.unregisterExtendedOpcode(OPCODE)
	ProtocolGame.unregisterOpcode(LEGACY_OPCODE)
	for _, event in pairs({ confirmEvent, helloEvent, searchEvent, waitEvent }) do removeEvent(event) end
	if window then window:destroy() window = nil end
end
