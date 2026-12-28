-- The outfit window: one large preview with everything you wear, and four pages
-- of choices beside it: outfit, mount, guild banner and arrival.
--
-- The server sends outfits and mounts when the window opens. The guild's banners
-- come from game_guild (guild_banner.lua) and the arrivals from game_store
-- (arrivals.lua): both only tell us what you have and take your choice.
-- Nothing is sent before Ok.
--
-- A phone gets the same parts in other places and larger: fitPhone() lays them out
-- from the size of the screen, and the colours have a page of their own.

ignoreNextOutfitWindow = 0

local PAGES = { "Outfit", "Mount", "Banner", "Arrival" }
local PHONE_PAGES = { "Outfit", "Colours", "Mount", "Banner", "Arrival" }
local PARTS = { "head", "body", "legs", "feet" }
local PART_NAMES = { "Head", "Primary", "Secondary", "Detail" }
local DIRECTIONS = { North, East, South, West }

local ZOOM = 2
local TILE = 32 * ZOOM
local CELL_GAP = 2
local BANNER_CELL = { width = 68, height = 104 }
local COLOR_COLUMNS, COLOR_ROWS = 19, 7
local KEY, GAP = 42, 6 -- phone: the height of what a finger presses, and the room between
local RANDOM_ARRIVAL = 255
local ARRIVAL_WAIT, ARRIVAL_STAND = 450, 2600 -- ms before an arrival, and after it
-- How far the hands move when the player sits on a mount; the same numbers as in
-- Creature::drawBanner.
local SEAT = { [North] = { -8, -5 }, [East] = { -17, -5 }, [South] = { -5, -17 }, [West] = { -5, -8 } }

local window
local lists = {}   -- page name -> { { name = , locked = , ... } }
local picked = {}  -- page name -> index in its list
local sent = {}    -- page name -> the banner or arrival the server knows
local touched = {} -- page name -> true, the player chose here
local cells = {}
local page = "Outfit"
local outfit = {}
local part = 1
local direction = South
local colorGroup
local syncing = false -- the window marks something itself, nobody clicked
local phone = false
local fitEvent
local placePage -- phone, see fitPhone
local cellSize, columns = { width = 56, height = 56 }, 6
local arrivalLoop, arrivalStart

local function get(id)
	return window:recursiveGetChildById(id)
end

local function current(name)
	return lists[name] and lists[name][picked[name]]
end

local function mountId()
	local mount = current("Mount")

	return mount and mount.id or 0
end

local function stopArrival()
	removeEvent(arrivalLoop)

	arrivalLoop, arrivalStart = nil, nil
end

-- ===========================================================================
-- The preview
-- ===========================================================================

-- The character's square, a little low and right: banners and mounts need the sky.
-- On a small phone the feet stay inside.
local function square()
	local box = get("preview")

	return math.floor(box:getWidth() / 2) - 9, math.min(math.floor(box:getHeight() / 2) + 15, box:getHeight() - TILE - 3)
end

local function put(widget, x, y)
	widget:setMarginLeft(x)
	widget:setMarginTop(y)
end

local function drawBanner(mount)
	local back, front = get("bannerBack"), get("bannerFront")
	local banner = current("Banner")
	local shown = banner and banner.outfit and get("showBanner").check:isChecked() and get("hero"):isVisible()
	-- The pole is behind a player who faces south or east.
	local behind = direction == South or direction == East

	back:setVisible(shown and behind or false)
	front:setVisible(shown and not behind or false)

	if not shown then
		return
	end

	local x, y = square()
	local dx, dy = 0, 0

	if mount > 0 then
		local pole = g_things.getThingType(banner.outfit.type, ThingCategoryCreature)
		local seat = g_things.getThingType(mount, ThingCategoryCreature)

		if pole and seat then
			dx = SEAT[direction][1] + pole:getDisplacementX() - seat:getDisplacementX()
			dy = SEAT[direction][2] + pole:getDisplacementY() - seat:getDisplacementY()
		end
	end

	local widget = behind and back or front

	widget:setOutfit(banner.outfit)
	widget:setDirection(direction)
	put(widget, x - TILE + dx * ZOOM, y - TILE + dy * ZOOM)
end

local function drawPreview()
	local x, y = square()
	local hero = get("hero")
	-- You log in on foot, so an arrival is shown without the mount.
	local mount = page ~= "Arrival" and get("showMount").check:isChecked() and mountId() or 0
	local look = table.copy(outfit)

	look.mount = mount

	hero:setOutfit(look)
	hero:setDirection(direction)
	hero:setAnimate(get("showWalk").check:isChecked())
	put(hero, x - TILE, y - TILE)
	drawBanner(mount)
	get("floor"):setVisible(get("showFloor").check:isChecked())
end

local function turn(step)
	for index, value in ipairs(DIRECTIONS) do
		if value == direction then
			direction = DIRECTIONS[(index - 1 + step) % 4 + 1]

			break
		end
	end

	drawPreview()
end

local function layFloor()
	local floor = get("floor")
	local x, y = square()

	floor:destroyChildren()

	-- The character stands in the middle of a tile.
	for top = y % TILE - TILE, floor:getHeight(), TILE do
		for left = x % TILE - TILE, floor:getWidth(), TILE do
			put(g_ui.createWidget("OutfitFloor", floor), left - 1, top - 1)
		end
	end
end

-- ===========================================================================
-- Arrivals in the preview
-- ===========================================================================

local function showHero(visible)
	local hero = get("hero")

	if hero:isVisible() == visible then
		return
	end

	hero:setVisible(visible)
	drawBanner(0)
end

local function arrivalStep()
	arrivalLoop = nil

	if not window or not arrivalStart then
		return
	end

	local show = current("Arrival").show
	local length = show.frames * show.ms
	local time = g_clock.millis() - arrivalStart - ARRIVAL_WAIT

	if time > length + ARRIVAL_STAND then
		arrivalStart = g_clock.millis()
		time = -ARRIVAL_WAIT
	end

	local effect = get("effect")
	local playing = time >= 0 and time < length

	effect:setVisible(playing)

	if playing then
		local frame = math.floor(time / show.ms)

		effect:setImageClip({ x = frame % 8 * 128, y = math.floor(frame / 8) * 128, width = 128, height = 128 })
	end

	showHero(time >= show.show)

	arrivalLoop = scheduleEvent(arrivalStep, 20)
end

local function playArrival()
	stopArrival()
	get("effect"):hide()

	local arrival = page == "Arrival" and current("Arrival")

	if not arrival or not arrival.show then
		get("hero"):show()
		drawPreview()

		return
	end

	local x, y = square()

	get("effect"):setImageSource("/modules/game_store/img/arrival_" .. arrival.show.key)
	put(get("effect"), x - 2 * TILE, y - 2 * TILE)
	drawPreview()

	arrivalStart = g_clock.millis()

	arrivalStep()
end

-- ===========================================================================
-- The choices
-- ===========================================================================

local function dressCell(cell)
	local entry = cell.entry

	if page == "Arrival" then
		if entry.show and not cell.dressed then
			-- The older effects are small in the middle of their picture.
			local size = entry.show.frames == 24 and 56 or 110

			cell.picture:setImageSource("/images/store/arrivals/" .. entry.show.key)
			cell.picture:setSize({ width = size, height = size })
		end
	elseif page == "Banner" then
		if entry.outfit then
			cell.creature:setOutfit(entry.outfit)
			put(cell.creature, 28, 48)
		end
	elseif entry.id > 0 then
		local look = { type = entry.id }

		if page == "Outfit" then
			for _, key in ipairs(PARTS) do
				look[key] = outfit[key]
			end
		end

		cell.creature:setOutfit(look)
		-- the figure stands in the lower right of its 64 x 64 box
		put(cell.creature, math.floor(cellSize.width / 2) - 38, cellSize.height - 66)
	end

	cell.dressed = true
end

-- Only the pictures you can see are loaded: a player can own hundreds.
local function dressCells(again)
	local list = get("list")
	local top = list:getVirtualOffset().y
	local first = math.floor(top / (cellSize.height + CELL_GAP)) * columns + 1
	local last = first + (math.ceil(list:getHeight() / (cellSize.height + CELL_GAP)) + 1) * columns - 1

	if page == "Banner" then
		first, last = 1, #cells
	end

	for index, cell in ipairs(cells) do
		if index >= first and index <= last then
			if again or not cell.dressed then
				dressCell(cell)
			end
		elseif again then
			cell.dressed = false
		end
	end
end

-- A phone has room for one or two lines.
local function shortWords()
	local entry = current(page)

	if page == "Banner" then
		local wardrobe = modules.game_guild and modules.game_guild.GuildBanners.wardrobe()

		if not wardrobe or not wardrobe.guild then
			return tr("Guild members can carry a banner. You are not in a guild.")
		elseif not wardrobe.any then
			return tr("Your guild has no banner yet. The Leader buys one.")
		elseif wardrobe.war then
			return tr("Your guild is at war now, so you always carry a banner.")
		end

		return entry.locked and tr("Your guild does not have this one yet.") or tr("In a guild war you always carry a banner.")
	elseif page == "Arrival" then
		return entry.locked and tr("You do not own this one. You can try it here.") or
			tr("Plays when you log in, and when you wake up in the temple.")
	end
end

local function updateWords()
	local words, action = "", nil
	local entry = current(page)

	if page == "Mount" then
		words = #lists.Mount > 1 and "" or tr("You have no mounts yet.")
	elseif page == "Banner" then
		local wardrobe = modules.game_guild and modules.game_guild.GuildBanners.wardrobe()

		if not wardrobe or not wardrobe.guild then
			words = tr("A guild can buy banners that its members carry. You are not in a guild.")
		elseif not wardrobe.any then
			words = tr("Your guild has no banner yet. The Leader buys one with gold from the guild bank.")
		else
			words = entry.locked and tr("Your guild does not have this one yet, so it is not used.") or
				tr("Leave the guild and you lose its banners. The Leader picks the emblem and the colours.")
			words = words .. "\n\n" .. (wardrobe.war and tr("Your guild is at war now, so you always carry a banner.") or
				tr("In a guild war you always carry a banner."))
		end

		action = tr("Open Guild window")
	elseif page == "Arrival" then
		words = tr("Plays when you log in, and when you wake up in the temple. Everybody near you sees it.")

		if entry.locked then
			words = words .. "\n\n" .. tr("You do not own this one. You can try it here, but it is not used before you buy it.")
			action = tr("See it in the Store")
		elseif entry.show then
			action = tr("Play again")
		end
	end

	get("words"):setText(phone and shortWords() or words)
	get("action"):setVisible(action ~= nil)
	get("action"):setText(action or "")
end

local function markCell(index)
	for number, cell in ipairs(cells) do
		cell:setOn(number == index)
	end

	if cells[index] then
		get("list"):ensureChildVisible(cells[index])
	end
end

-- A finger drags the list; the wheel and the scroll bar work by themselves.
local function letFingerScroll(cell)
	cell:setDraggable(true)

	function cell.onDragEnter()
		cell.dragged = true

		return true
	end

	function cell.onDragMove(_, _, moved)
		local bar = get("bar")

		bar:setValue(bar:getValue() - moved.y)

		return true
	end

	function cell.onDragLeave()
		addEvent(function()
			cell.dragged = false
		end)

		return true
	end
end

local function updateAddons()
	local entry = current("Outfit")
	local allowed = entry and entry.addons or 0

	syncing = true

	for number = 1, 2 do
		local check = get("addon" .. number).check

		check:setEnabled(allowed == number or allowed == 3)
		check:setChecked(outfit.addons == number or outfit.addons == 3)
	end

	syncing = false
end

local function pick(index)
	local entry = lists[page][index]

	if not entry then
		return
	end

	picked[page] = index
	touched[page] = true

	if page == "Outfit" then
		outfit.type = entry.id
		outfit.addons = entry.addons

		updateAddons()
	end

	markCell(index)
	get("name"):setText(entry.name)
	updateWords()
	playArrival()
end

local function cycle(step)
	local count = #lists[page]

	if count > 0 then
		pick((picked[page] - 1 + step) % count + 1)
	end
end

local function sizeList()
	local list = get("list")
	local wide = page == "Banner"
	local cell = wide and BANNER_CELL or cellSize
	local rows = math.ceil(#lists[page] / (wide and #lists[page] or columns))
	local full = rows * (cell.height + CELL_GAP) - CELL_GAP

	if phone then
		-- fitPhone made the list as high as its page allows
		if wide then
			local width = math.floor((list:getWidth() + CELL_GAP) / #lists.Banner) - CELL_GAP

			cell = { width = math.min(BANNER_CELL.width, width), height = math.min(BANNER_CELL.height, list:getHeight()) }
		end

		list:getLayout():setCellSize(cell)
		get("bar"):setVisible(not wide and full > list:getHeight())

		return
	end

	list:getLayout():setCellSize(cell)

	local height = page == "Outfit" and 174 or page == "Mount" and 290 or full + CELL_GAP

	if page == "Mount" and #lists.Mount == 1 then
		height = cell.height + CELL_GAP
	end

	list:setHeight(height)
	get("bar"):setVisible(not wide and full > height)
end

local function showPage(name)
	page = name

	if phone then
		placePage()
	end

	for _, key in ipairs(phone and PHONE_PAGES or PAGES) do
		get("tab" .. key):setOn(key == name)
	end

	get("dress"):setVisible(name == "Outfit" or name == "Colours")
	get("info"):setVisible(name ~= "Outfit" and name ~= "Colours")

	local list = get("list")

	list:destroyChildren()

	cells = {}

	if name == "Colours" then
		get("bar"):hide()
		playArrival()

		return
	end

	sizeList()

	for index, entry in ipairs(lists[name]) do
		local cell = g_ui.createWidget("OutfitCell", list)

		cell.entry = entry
		cell.creature = cell:getChildById("creature")
		cell.picture = cell:getChildById("picture")

		cell:setTooltip(entry.name)
		cell:getChildById("label"):setText(entry.short or "")
		cell.creature:setOpacity(entry.locked and 0.45 or 1)
		cell.picture:setOpacity(entry.locked and 0.45 or 1)

		cell.onClick = function()
			if not cell.dragged then
				pick(index)
			end
		end

		if phone then
			letFingerScroll(cell)
		end

		cells[index] = cell
	end

	get("bar"):setValue(0)

	local entry = current(name)

	get("name"):setText(entry and entry.name or tr("No Outfit"))

	if entry then
		updateWords()
	end

	-- The grid has its places after the next layout.
	addEvent(function()
		if window and page == name then
			markCell(picked[name])
			dressCells()
		end
	end)
	playArrival()
end

-- ===========================================================================
-- Colours
-- ===========================================================================

-- Phone: a frame around the chosen colour, wider than the square itself.
local function markColor()
	local palette, mark = get("palette"), get("mark")
	local color = outfit[PARTS[part]]

	-- the page with the colours was not open yet
	if not palette.cell then
		return
	end

	local wide, high = palette.cell.width, palette.cell.height

	mark:setSize({ width = wide + 6, height = high + 6 })
	put(mark, color % COLOR_COLUMNS * wide - 3, math.floor(color / COLOR_COLUMNS) * high - 3)
end

local showPartColor

-- Phone: the finger may slide over the colours, and the character follows at once.
local function touchColor(finger, pos)
	local cell = get("palette").cell
	local column = math.max(0, math.min(COLOR_COLUMNS - 1, math.floor((pos.x - finger:getX()) / cell.width)))
	local row = math.max(0, math.min(COLOR_ROWS - 1, math.floor((pos.y - finger:getY()) / cell.height)))
	local color = row * COLOR_COLUMNS + column

	if color ~= outfit[PARTS[part]] then
		outfit[PARTS[part]] = color

		showPartColor()
		drawPreview()
	end
end

function showPartColor()
	for number = 1, #PARTS do
		get("part" .. number):setOn(number == part)
	end

	local box = get("palette"):getChildByIndex(outfit[PARTS[part]] + 1)

	if phone then
		for number, key in ipairs(PARTS) do
			get("part" .. number).color:setBackgroundColor(getOutfitColor(outfit[key]))
		end

		markColor()
	end

	if box then
		syncing = true

		colorGroup:selectWidget(box)

		syncing = false
	end
end

local function onColor(_, box)
	if syncing or not box then
		return
	end

	outfit[PARTS[part]] = box.colorId

	if phone then
		showPartColor()
	end

	drawPreview()
	dressCells(true)
end

function randomize()
	for _, key in ipairs(PARTS) do
		outfit[key] = math.random(0, 132)
	end

	showPartColor()
	drawPreview()
	dressCells(true)
end

local function onAddon()
	if syncing then
		return
	end

	outfit.addons = (get("addon1").check:isChecked() and 1 or 0) + (get("addon2").check:isChecked() and 2 or 0)

	drawPreview()
end

-- ===========================================================================
-- What the guild and the Store tell us
-- ===========================================================================

local function readBanners()
	local wardrobe = modules.game_guild and modules.game_guild.GuildBanners.wardrobe()
	local list = { { name = tr("No Banner"), short = tr("None") } }

	for kind, banner in ipairs(wardrobe and wardrobe.kinds or {}) do
		list[kind + 1] = { name = banner.name, outfit = banner.outfit, locked = not banner.owned }
	end

	lists.Banner = list
	sent.Banner = wardrobe and wardrobe.carried or 0

	if not touched.Banner or not list[picked.Banner] then
		picked.Banner = sent.Banner + 1
	end
end

local function arrivalIndex(active)
	return active == RANDOM_ARRIVAL and 2 or active == 0 and 1 or active + 2
end

local function readArrivals(active, owned)
	local count = 0
	local list = {
		{ name = tr("No Arrival"), short = tr("None"), choice = 0 },
		{ name = tr("A new one each time"), short = tr("Random"), choice = RANDOM_ARRIVAL }
	}

	for index, show in ipairs(modules.game_store.getArrivalShows()) do
		count = count + (owned[index] and 1 or 0)
		list[index + 2] = { name = show.name, show = show, choice = index, locked = not owned[index] }
	end

	-- The server takes "random" from two arrivals and up.
	if count < 2 then
		table.remove(list, 2)
	end

	lists.Arrival = list
	sent.Arrival = active

	if not touched.Arrival or not list[picked.Arrival] then
		picked.Arrival = 1

		for index, entry in ipairs(list) do
			if entry.choice == active then
				picked.Arrival = index
			end
		end
	end
end

local function onGuildBanner()
	if not window then
		return
	end

	readBanners()

	if page == "Banner" then
		showPage(page)
	else
		drawPreview()
	end
end

local function onArrivals(active, owned)
	if not window then
		return
	end

	readArrivals(active, owned)

	if page == "Arrival" then
		showPage(page)
	end
end

local function askForMore()
	if modules.game_guild and modules.game_guild.GuildBanners then
		modules.game_guild.GuildBanners.ask()
	end

	-- 254 is no arrival: the server changes nothing and answers with what you have.
	modules.game_store.requestArrival(254)
end

local function pressAction()
	if page == "Banner" then
		destroy()
		modules.game_guild.showGuildPage("banner")
	elseif current("Arrival").locked then
		local index = current("Arrival").choice

		destroy()
		modules.game_store.openArrival(index)
	else
		playArrival()
	end
end

-- ===========================================================================
-- The window
-- ===========================================================================

-- In a narrow browser window on a computer the preview stands on top of the choices.
local function fitWindow()
	if rootWidget:getWidth() >= window:getWidth() or rootWidget:getHeight() <= rootWidget:getWidth() then
		return
	end

	window:setPaddingLeft(5)
	window:setPaddingRight(5)
	window:setSize({ width = 394, height = 746 })
	get("preview"):setSize({ width = 384, height = 210 })
	get("previewTitle"):hide()
	get("showMount"):addAnchor(AnchorTop, "preview", AnchorBottom)

	for _, id in ipairs({ "showMount", "showBanner", "showFloor", "showWalk" }) do
		get(id):setWidth(189)
	end

	local tabs = get("tabs")

	tabs:breakAnchors()
	tabs:addAnchor(AnchorTop, "showFloor", AnchorBottom)
	tabs:addAnchor(AnchorLeft, "parent", AnchorLeft)
	tabs:addAnchor(AnchorRight, "parent", AnchorRight)
	tabs:setMarginLeft(0)
	tabs:setMarginTop(8)
end

-- Everything on a phone gets its place here, counted from the corner of its parent.
local function place(id, x, y, width, height)
	local widget = type(id) == "string" and get(id) or id

	widget:breakAnchors()
	widget:addAnchor(AnchorTop, "parent", AnchorTop)
	widget:addAnchor(AnchorLeft, "parent", AnchorLeft)
	widget:setMarginRight(0)
	widget:setMarginBottom(0)
	put(widget, math.floor(x), math.floor(y))
	widget:setSize({ width = math.floor(width), height = math.floor(height) })
end

-- next to each other over the whole width
local function placeRow(ids, x, y, width, height, gap)
	local each = (width + gap) / #ids

	for index, id in ipairs(ids) do
		local from = math.floor((index - 1) * each)

		place(id, x + from, y, math.floor(index * each) - gap - from, height)
	end
end

-- What lies on the page that is open: the list with the addons or the words under it,
-- or the colours.
function placePage()
	local width, height = get("page"):getWidth() - 2 * GAP, get("page"):getHeight() - 2 * GAP

	if page == "Colours" then
		local cell = { width = math.floor(width / COLOR_COLUMNS), height = math.min(44, math.floor((height - 2 * KEY - 2 * GAP) / COLOR_ROWS)) }
		local wide, high = cell.width * COLOR_COLUMNS, cell.height * COLOR_ROWS
		local left = math.floor((width - wide) / 2)

		get("palette").cell = cell

		place("dress", GAP, GAP, width, height)
		place("parts", 0, 0, width, KEY)
		placeRow({ "part1", "part2", "part3", "part4" }, 0, 0, width, KEY, 2)
		place("palette", left, KEY + GAP, wide, high)
		place("finger", left, KEY + GAP, wide, high)
		get("palette"):getLayout():setCellSize(cell)
		place("random", 0, KEY + high + 2 * GAP, width, KEY)
		markColor()
	else
		local under = page == "Outfit" and KEY or page == "Mount" and 0 or KEY + 4
		local top = 24
		local listHeight = height - top - (under > 0 and under + GAP or 0)
		local listWidth = width - 20

		-- as many as fit, and the row is always full
		columns = math.max(3, math.floor((listWidth + CELL_GAP) / (62 + CELL_GAP)))
		cellSize = { width = math.floor((listWidth + CELL_GAP) / columns) - CELL_GAP, height = 60 }

		place("name", GAP, GAP, width, 20)
		place("list", GAP, GAP + top, page == "Banner" and width or listWidth, listHeight)
		place("bar", GAP + width - 14, GAP + top, 14, listHeight)
		place("dress", GAP, GAP + height - under, width, under)
		place("info", GAP, GAP + height - under, width, under)
		placeRow({ "addon1", "addon2" }, 0, 0, width, KEY, GAP)
		place("action", width - 122, 2, 122, KEY)
		place("words", 0, 2, width - 122 - GAP, KEY)
	end

	for _, id in ipairs({ "name", "list" }) do
		get(id):setVisible(page ~= "Colours")
	end

	for _, id in ipairs({ "addon1", "addon2" }) do
		get(id):setVisible(page == "Outfit")
	end

	for _, id in ipairs({ "parts", "palette", "finger", "random" }) do
		get(id):setVisible(page == "Colours")
	end
end

-- Upright the preview stands on top of the choices, sideways beside them.
local function fitPhone()
	local mobile = modules.client_mobile
	local function edge(side)
		return mobile and mobile.phoneInset and mobile.phoneInset(side) or 0
	end

	-- 8: a window closer to the edge makes the whole interface smaller (watchScreen)
	local across = rootWidget:getWidth() - 2 * math.max(edge(0), edge(2), 4)
	local down = rootWidget:getHeight() - 2 * math.max(edge(1), edge(3), 4)
	local upright = down > across
	local width = math.min(across, upright and 560 or 860)
	local height = math.min(down, upright and 800 or 560)

	window:setSize({ width = width, height = height })

	width = width - window:getPaddingLeft() - window:getPaddingRight()
	height = height - window:getPaddingTop() - window:getPaddingBottom()

	local pageTop = KEY - 2

	if upright then
		local preview = math.max(100, math.min(260, math.floor(height * 0.27)))
		local top = preview + KEY + 2 * GAP
		local bottom = height - KEY

		place("preview", 0, 0, width, preview)
		placeRow({ "showMount", "showBanner" }, 0, preview + GAP, width, KEY, GAP)
		place("tabs", 0, top, width, KEY)
		place("page", 0, top + pageTop, width, bottom - GAP - top - pageTop)
		placeRow({ "cancel", "ok" }, 0, bottom, width, KEY, GAP)
	else
		local left = math.max(176, math.min(300, math.floor(width * 0.36)))
		local bottom = height - KEY
		local right = left + GAP + 2

		place("preview", 0, 0, left, bottom - KEY - 2 * GAP)
		placeRow({ "showMount", "showBanner" }, 0, bottom - KEY - GAP, left, KEY, GAP)
		placeRow({ "cancel", "ok" }, 0, bottom, left, KEY, GAP)
		place("tabs", right, 0, width - right, KEY)
		place("page", right, pageTop, width - right, height - pageTop)
	end

	local short = get("showMount"):getWidth() < 110

	get("showMount").check:setText(short and tr("Mount") or tr("Show Mount"))
	get("showBanner").check:setText(short and tr("Banner") or tr("Show Banner"))

	local tabs = {}

	for index, name in ipairs(PHONE_PAGES) do
		tabs[index] = "tab" .. name
	end

	placeRow(tabs, 0, 0, get("tabs"):getWidth(), KEY, 2)
end

-- What a phone does not need, and what only a phone has.
local function buildPhone()
	window:setDraggable(false)
	window:setPaddingLeft(6)
	window:setPaddingRight(6)
	window:setPaddingBottom(7)
	window:setPaddingTop(26)

	for _, id in ipairs({ "previewTitle", "showFloor", "showWalk", "before", "after", "line" }) do
		get(id):hide()
	end

	for _, id in ipairs({ "turnLeft", "turnRight" }) do
		get(id):setSize({ width = 40, height = 40 })
		get(id):setImageSmooth(false)
	end

	for _, id in ipairs({ "showMount", "showBanner", "addon1", "addon2" }) do
		local panel = get(id)

		-- the whole plate is the check box, not only the small square
		panel.check:setPhantom(true)
		panel:setPhantom(false)

		function panel.onClick()
			if panel.check:isEnabled() then
				panel.check:setChecked(not panel.check:isChecked())
			end
		end
	end

	for _, id in ipairs({ "cancel", "ok", "random", "action", "tabOutfit", "tabColours", "tabMount", "tabBanner", "tabArrival" }) do
		get(id):setFont("verdana-11px-rounded")
	end

	for number = 1, #PARTS do
		local tab = get("part" .. number)

		tab:setFont("verdana-11px-rounded")
		g_ui.createWidget("OutfitPartColor", tab):setId("color")
		tab:setTextOffset({ x = 0, y = -4 })
	end

	local palette = get("palette")

	palette:setImageSource("")
	palette:setPadding(0)
	palette:getLayout():setCellSpacing(0)

	for _, box in ipairs(palette:getChildren()) do
		box:setIcon("")
		box:setPhantom(true)
	end

	local finger = g_ui.createWidget("OutfitFinger", get("dress"))

	finger:setId("finger")

	function finger.onMousePress(self, pos)
		touchColor(self, pos)

		return true
	end

	function finger.onMouseMove(self, pos)
		if self:isPressed() then
			touchColor(self, pos)
		end

		return true
	end
end

-- A phone can be turned at any time.
local function onScreenChange()
	if fitEvent then
		return
	end

	fitEvent = addEvent(function()
		fitEvent = nil

		if window then
			fitPhone()
			layFloor()
			showPage(page)
		end
	end)
end

local function readOutfits(now, outfitList, mountList)
	outfit = { mount = 0, type = now.type or 0, addons = now.addons or 0 }

	for _, key in ipairs(PARTS) do
		outfit[key] = now[key] or 0
	end

	lists.Outfit, picked.Outfit = {}, nil

	for index, row in ipairs(outfitList) do
		lists.Outfit[index] = { id = row[1], name = row[2], addons = row[3] or 0 }

		if row[1] == outfit.type and not picked.Outfit then
			picked.Outfit = index
		end
	end

	if not picked.Outfit then
		local first = lists.Outfit[1]

		picked.Outfit = 1
		outfit.type = first and first.id or 0
		outfit.addons = first and first.addons or 0
	end

	lists.Mount, picked.Mount = { { id = 0, name = tr("No Mount"), short = tr("None") } }, 1

	for index, row in ipairs(mountList) do
		lists.Mount[index + 1] = { id = row[1], name = row[2] }

		if row[1] == now.mount then
			picked.Mount = index + 1
		end
	end
end

local function build()
	for index, name in ipairs(phone and PHONE_PAGES or PAGES) do
		local tab = g_ui.createWidget("OutfitTab", get("tabs"))

		tab:setId("tab" .. name)
		tab:setText(tr(name))
		tab:setMarginLeft((index - 1) * 93)

		tab.onClick = function()
			showPage(name)
		end
	end

	for number, name in ipairs(PART_NAMES) do
		local tab = g_ui.createWidget("OutfitPart", get("parts"))

		tab:setId("part" .. number)
		tab:setText(tr(name))
		tab:setMarginLeft((number - 1) * 71)

		tab.onClick = function()
			part = number

			showPartColor()
		end
	end

	-- The tabs stand in front of the edge of the plate below them.
	get("tabs"):raise()
	get("parts"):raise()

	colorGroup = UIRadioGroup.create()

	for color = 0, 132 do
		local box = g_ui.createWidget("ColorBox", get("palette"))

		box.colorId = color

		box:setBackgroundColor(getOutfitColor(color))
		colorGroup:addWidget(box)
	end

	colorGroup.onSelectionChange = onColor

	for _, id in ipairs({ "showMount", "showBanner", "showFloor", "showWalk" }) do
		get(id).check:setChecked(id ~= "showWalk")

		get(id).check.onCheckChange = function()
			drawPreview()
		end
	end

	get("addon1").check.onCheckChange = onAddon
	get("addon2").check.onCheckChange = onAddon

	get("before").onClick = function() cycle(-1) end
	get("after").onClick = function() cycle(1) end
	get("turnLeft").onClick = function() turn(-1) end
	get("turnRight").onClick = function() turn(1) end
	get("action").onClick = pressAction

	get("list").onScrollChange = function() dressCells() end
	get("bannerBack"):setAnimate(true)
	get("bannerFront"):setAnimate(true)
end

function init()
	phone = g_app.isMobile()

	if phone then
		connect(rootWidget, { onGeometryChange = onScreenChange })
	end

	connect(g_game, {
		onOpenOutfitWindow = onOpenOutfitWindow,
		onGuildBanner = onGuildBanner,
		onArrivals = onArrivals,
		onGameEnd = destroy
	})
end

function terminate()
	if phone then
		disconnect(rootWidget, { onGeometryChange = onScreenChange })
	end

	disconnect(g_game, {
		onOpenOutfitWindow = onOpenOutfitWindow,
		onGuildBanner = onGuildBanner,
		onArrivals = onArrivals,
		onGameEnd = destroy
	})
	destroy()
end

function onOpenOutfitWindow(currentOutfit, outfitList, mountList)
	if ignoreNextOutfitWindow and g_clock.millis() < ignoreNextOutfitWindow + 1000 then
		return
	end

	destroy()

	window = g_ui.displayUI("/modules/game_outfit/outfitwindow")

	if not window then
		return
	end

	page, part, direction, touched = "Outfit", 1, South, {}

	readOutfits(currentOutfit, outfitList or {}, mountList or {})
	readBanners()
	readArrivals(0, {})
	build()

	if phone then
		buildPhone()
		fitPhone()
	else
		fitWindow()
	end

	updateAddons()
	showPartColor()
	layFloor()
	showPage("Outfit")
	askForMore()
end

function destroy()
	stopArrival()
	removeEvent(fitEvent)

	fitEvent = nil

	if colorGroup then
		colorGroup:destroy()

		colorGroup = nil
	end

	if window then
		window:destroy()

		window = nil
	end

	cells, lists, picked = {}, {}, {}
end

function accept()
	if not window then
		return
	end

	outfit.mount = mountId()

	g_game.changeOutfit(outfit)

	local banner, arrival = picked.Banner - 1, current("Arrival")

	if touched.Banner and banner ~= sent.Banner and not current("Banner").locked then
		modules.game_guild.GuildBanners.wear(banner)
	end

	if touched.Arrival and arrival.choice ~= sent.Arrival and not arrival.locked then
		modules.game_store.requestArrival(arrival.choice)
	end

	destroy()
end
