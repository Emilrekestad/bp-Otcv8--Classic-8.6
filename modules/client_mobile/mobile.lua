-- The game screen for phones and tablets (the browser client, and Android).
-- The desktop windows stay what they are: this module puts them in other places
-- and adds big controls on top. Nothing here runs on a computer.
--
-- Everything is laid out from the size of the screen in layout(): walk pad left, action
-- keys right with the attack key in the corner, and between them chat, fight mode and
-- bag, where a thumb reaches them. The map always fills the screen, and what lies on it
-- is small. What is shown, and how big, is the player's choice (OPTIONS, "My screen" in
-- the menu). The bag and the equipment are in bag.lua.

local SCALE = webUiScale and webUiScale() or 2 -- screen pixels for each interface pixel
local SIZES = { "Small", "Normal", "Big" }
local PADS = { 116, 144, 172 }
local SLOT_SIZES = { 40, 48, 56 }
local MAPS = { 0, 84, 128 }
local SQUARES = { 54, 46, 38 } -- the least a square of the map measures, near to far
local OPACITY = { 1, 0.85, 0.6 }
local PAD = PADS[2] -- set in layout()
local SLOT = SLOT_SIZES[2]
local SIDE_KEY = 44
local SLOT_GAP = 5
local SLOTS = 9
local TARGETS = 4
local TARGET_WIDTH = 108
local LINES = 3
local LINE_TIME = 8000
local WALK_EVENT = 30
local SCREEN_EVENT = 250
local NOTICE = 266 -- how wide the sign of a ready Order Roll is
local LIGHT_FPS = 30

overlay = nil
local walkEvent, screenEvent = nil
local walkTicks = 0
local trading = nil -- when a trade began, see openTrade
local open = nil -- "chat", "menu", "map", "screen", "panel" (the side panels of a computer) or nil
local stances = false -- the row of fight modes next to its key
local currentScale = 1
local usedPanels = 0
local targetRows = TARGETS
local windowPlaces = {}
local targetPlaces = nil
local menuX = nil
local start = nil -- the widgets of the start screen
local idle = 0
local lines = {}
local targets = {}
local oldFunctions = {}
local held = nil -- the picture of an item that is being dragged
local aimed = nil -- the thing that waits for a tap on its target
local aimedType = nil -- and its subtype

-- Light Mode: the page (web/shell.html) decides and remembers it, and draws fewer
-- pixels. Here: plain sprites (a third less memory, no work to sharpen each new
-- one), half as many pictures, and a home screen that stands still.
light = false

function applyLight()
	if not webCall then
		return
	end

	local on = webCall("light", -1) == 1
	local options = modules.client_options
	local changed = on ~= light

	light = on

	if changed or on then
		-- again and again: the options set their own values when they load
		g_sprites.setScaleFactor((on or not options.getOption("hdmodeBox")) and 1 or 2)
		g_app.setMaxFps(on and LIGHT_FPS or options.getOption("backgroundFrameRate"))
	end

	if changed then
		SCALE = webUiScale()

		local background = modules.client_background and modules.client_background.getBackground()

		if background and background:getChildById("meadowLayer") then
			background.meadowLayer:setVisible(not on)
		end

		overlay.sheet.tiles:destroyChildren()
		overlay.sheet.me = nil

		if g_game.isOnline() then
			layout()
		end
	end

	if webCall("lightNews", 0) == 1 then
		modules.game_textmessage.displayGameMessage(tr("The game was slow on this phone, so Light Mode is on now. You can turn it off in the menu."))
	end

	if g_game.isOnline() then
		webCall("ping", g_game.getPing())
	end
end

if webCall then
	function toggleLight()
		webCall("light", light and 0 or 1)
	end

	function toggleSpeed()
		webCall("speed", 0)
	end
end

-- What a player can change, kept in the settings of this phone. The first value is 1.
local OPTIONS = {
	{ "phoneMap", "Minimap", { "Off", "Small", "Big" }, 2 },
	{ "phoneTargets", "Monster list", { "Off", "On" }, 2 },
	{ "phoneLines", "Chat on screen", { "Off", "On" }, 2 },
	{ "phoneStatus", "Health and mana", { "Small", "Big" }, 1 },
	{ "phonePadSize", "Walk pad", SIZES, 2 },
	{ "phoneSlotSize", "Hotkeys", SIZES, 2 },
	{ "phoneAttack", "Attack key", { "Normal", "Big" }, 1 },
	{ "phoneEmpty", "Empty hotkeys", { "Hide", "One", "All" }, 2 },
	{ "phoneOpacity", "See-through", { "Off", "Some", "Much" }, 2 },
	{ "phoneZoom", "View", { "Near", "Normal", "Far" }, 3 },
	{ "phoneBagSize", "Bag squares", SIZES, 2 },
	{ "phoneBagWide", "Bag width", { "4", "5", "6" }, 2 },
	{ "phoneBagOpacity", "Bag see-through", { "Off", "Some", "Much" }, 2 },
	{ "phoneGear", "Equipment", { "Off", "With bag" }, 2 }
}

function choice(name)
	for _, option in ipairs(OPTIONS) do
		if option[1] == name then
			return math.max(1, math.min(#option[3], g_settings.getNumber(name, option[4])))
		end
	end
end

function keep(name, value)
	g_settings.set(name, value)
	g_settings.save()

	if webCall then
		webCall("save", 0)
	end
end

local function inset(side)
	return webInset and math.floor(webInset(side) / currentScale) or 0
end

-- for zoom.lua
function phoneInset(side)
	return inset(side)
end

function zoomScale()
	return currentScale
end

local function interface()
	return modules.game_interface
end

-- ------------------------------------------------------------------ start, stop

-- On a computer: letters go to the chat line at once, without a click on it first.
local function focusChat()
	scheduleEvent(function ()
		local field = g_ui.getRootWidget():recursiveGetChildById("consoleTextEdit")

		if g_game.isOnline() and field and field:isVisible() then
			field:recursiveFocus(ActiveFocusReason)
		end
	end, 700)
end

-- ------------------------------------------------------------------ the login

-- Somebody who is logged in on backpackot.com goes straight to their characters: the
-- page (web/shell.html) has a ticket from the website that the server takes in place of
-- the password. It must not end up in the settings, where the login window keeps the
-- player's own account and password.
local LOGIN_EVENT = 250
local loginEvent = nil
local wentBack = false
local endTicketLogin = nil -- puts the login window back as it was

local function pageText(name)
	local letters = {}

	for at = 0, 63 do
		local letter = webCall(name, at)

		if letter == 0 then
			break
		end

		letters[#letters + 1] = string.char(letter)
	end

	return table.concat(letters)
end

-- The page was refreshed or thrown away by the phone in the middle of the game: go
-- straight back in with the same character, once. It may stand in a fight.
local function goBackIn()
	local name = not wentBack and pageText("goBack") or ""
	wentBack = true

	if #name == 0 then
		return
	end

	local tries = 0
	local event = nil

	CharacterList.preselect = { name = name }
	event = cycleEvent(function ()
		tries = tries + 1

		if CharacterList.isVisible() then
			removeEvent(event)

			local window = g_ui.getRootWidget():getChildById("charactersWindow")
			local focused = window and window:getChildById("characters"):getFocusedChild()

			if focused and focused.characterName == name then
				CharacterList.doLogin()
			end
		elseif tries > 100 then
			removeEvent(event)
		end
	end, 100)
end

local function ticketLogin()
	local window = g_ui.getRootWidget():getChildById("enterGame")
	local remember = window and window:getChildById("rememberPasswordBox")

	if not remember or g_game.isOnline() or g_game.isLogging() then
		return
	end

	if endTicketLogin then
		endTicketLogin()
	end

	local clear = EnterGame.clearAccountFields
	local checked, account, password = remember:isChecked(), g_settings.get("account"), g_settings.get("password")

	local function putBack()
		for name, value in pairs({ account = account, password = password }) do
			g_settings.remove(name)

			if #value > 0 then
				g_settings.set(name, value)
			end
		end

		g_settings.save()
	end

	function endTicketLogin()
		EnterGame.clearAccountFields = clear
		endTicketLogin = nil

		remember:setChecked(checked)
		putBack()
	end

	-- With the box off, the login window forgets the account when the list opens or
	-- the login fails. That is the moment to put everything back.
	remember:setChecked(false)

	EnterGame.clearAccountFields = endTicketLogin

	EnterGame.doLogin(pageText("loginAccount"), pageText("loginTicket"))
	putBack()
	goBackIn()
end

function watchLogin()
	if webCall("fullEnded", 0) == 1 and modules.client_options.getOption("fullscreen") then
		modules.client_options.setOption("fullscreen", false)
	end

	if webCall("loginGo", 0) == 1 then
		ticketLogin()
	end

	-- the page got a new ticket for a game that has been open for hours
	if webCall("loginNews", 0) == 1 and G.account == pageText("loginAccount") then
		G.password = pageText("loginTicket")
	end
end

-- The page wants to know who is in the world: it warns before a refresh, and brings the
-- same character back after one.
local function tellPage()
	webCall("playing", 0)

	if g_game.isOnline() and not G.castWatch then
		for letter in g_game.getCharacterName():gmatch(".") do
			webCall("playing", letter:byte())
		end
	end
end

-- The normal client writes the options and more when it closes, and action bars and the
-- map when you log out. A page never closes in that way, so everything a player changed
-- was gone after a refresh. The page asks for it when it goes away, and it is
-- done now and then, the large map rarely.
local ASK_EVENT = 50
local SAVE_EVENT = 30000
local MAP_EVENT = 600000
local askEvent, saveEvent, mapEvent = nil

local function saveGame(withMap)
	if g_game.isOnline() and not G.castWatch then
		for _, name in ipairs({ "game_actionbar", "game_topbar", "game_interface", "game_console", "game_viplist" }) do
			local module = modules[name]
			local save = module and (module.saveVipInfo or module.save)

			if save then
				pcall(save)
			end
		end

		if withMap and modules.game_minimap then
			pcall(modules.game_minimap.saveMap)
		end
	end

	g_settings.save()
end

local function saveNow()
	saveGame(true)
end

function init()
	if webCall then
		connect(g_game, { onGameStart = tellPage, onGameEnd = tellPage })

		askEvent = cycleEvent(function ()
			if webCall("saveAsked", 0) == 1 then
				saveNow()
			end
		end, ASK_EVENT)
		saveEvent = cycleEvent(function () saveGame(false) end, SAVE_EVENT)
		mapEvent = cycleEvent(saveNow, MAP_EVENT)
	end

	-- without a seed the random numbers are the same at every start (Randomise in the outfit window)
	math.randomseed(os.time())

	if not g_app.isMobile() then
		connect(g_game, { onGameStart = focusChat })

		if webCall then
			loginEvent = cycleEvent(watchLogin, LOGIN_EVENT)
		end

		return
	end

	overlay = g_ui.displayUI("mobile")

	overlay.chat.icon:setImageSource("/images/game/mobile/phone_chat")
	overlay.menu.icon:setImageSource("/images/game/mobile/phone_menu")

	overlay.attack.onClick = function () attackNext() end
	overlay.menu.onClick = function () toggle("menu") end
	overlay.bag.onClick = function () toggleBag() end
	overlay.stance.onClick = function ()
		stances = not stances

		updateStances()
	end
	overlay.chat.onMousePress = function () return openChat() end
	overlay.chat.onClick = function () closeChat() end
	overlay.status.health.fill:setBackgroundColor("#c03a3a")
	overlay.status.mana.fill:setBackgroundColor("#3f5fd0")
	overlay.status.experience.fill:setBackgroundColor("#d0a040")
	overlay.map.onMouseRelease = function ()
		toggle("map")

		return true
	end
	overlay.mapIn.icon:setImageSource("/images/game/mobile/phone_plus")
	overlay.mapIn.onClick = function () zoomFullMap(1) end
	overlay.mapOut.icon:setImageSource("/images/game/mobile/phone_minus")
	overlay.mapOut.onClick = function () zoomFullMap(-1) end
	overlay.onGeometryChange = function () addEvent(layout) end

	connect(g_game, {
		onGameStart = online,
		onGameEnd = offline,
		onTalk = onTalk,
		onTextMessage = onTextMessage,
		onOpenNpcTrade = openTrade,
		onOwnTrade = openTrade,
		onCounterTrade = openTrade,
		onAttackingCreatureChange = updateTargets,
		onFightModeChange = updateStances,
		onChaseModeChange = updateStances,
		onSafeFightChange = updateStances
	})
	connect(LocalPlayer, {
		onHealthChange = updateStatus,
		onManaChange = updateStatus,
		onLevelChange = updateStatus,
		onPositionChange = updateMap
	})

	bagInit()
	lootInit()

	screenEvent = cycleEvent(watchScreen, SCREEN_EVENT)

	-- when the other modules of the start screen have loaded
	addEvent(function ()
		addEvent(startScreen)
	end)

	if g_game.isOnline() then
		online()
	end
end

function terminate()
	if webCall then
		disconnect(g_game, { onGameStart = tellPage, onGameEnd = tellPage })
		removeEvent(askEvent)
		removeEvent(saveEvent)
		removeEvent(mapEvent)
	end

	if not g_app.isMobile() then
		disconnect(g_game, { onGameStart = focusChat })
		removeEvent(loginEvent)

		return
	end

	offline()
	bagTerminate()
	lootTerminate()
	zoomTerminate()
	removeEvent(screenEvent)
	disconnect(g_game, {
		onGameStart = online,
		onGameEnd = offline,
		onTalk = onTalk,
		onTextMessage = onTextMessage,
		onOpenNpcTrade = openTrade,
		onOwnTrade = openTrade,
		onCounterTrade = openTrade,
		onAttackingCreatureChange = updateTargets,
		onFightModeChange = updateStances,
		onChaseModeChange = updateStances,
		onSafeFightChange = updateStances
	})
	disconnect(LocalPlayer, {
		onHealthChange = updateStatus,
		onManaChange = updateStatus,
		onLevelChange = updateStatus,
		onPositionChange = updateMap
	})
	overlay:destroy()

	overlay = nil
end

function online()
	replaceFunctions()

	for index = 1, 9 do
		g_settings.set("actionbar" .. index, false)
	end

	modules.client_options.setOption("showFps", false)
	modules.client_options.setOption("showPing", false)
	addEvent(function ()
		-- after the interface has built itself for this character
		scheduleEvent(function ()
			if not g_game.isOnline() then
				return
			end

			lootOnline()
			bagOnline()
			layout()
			updateStatus()
			updateMap(g_game.getLocalPlayer())
		end, 50)
	end)
	removeEvent(walkEvent)
	walkEvent = cycleEvent(walk, WALK_EVENT)
end

function offline()
	removeEvent(walkEvent)
	walkEvent = nil
	stopEditing(false)
	stopAssigning()
	showFullMap(false)
	open = nil
	trading = nil
	fillPanel()
	stances = false
	lines = {}

	if webSetPad then
		webSetPad(0, 0, 0)
	end

	if overlay then
		overlay:hide()
		overlay.sheet:hide()
		overlay.screen:hide()
		overlay.loot:hide()
		overlay.lines:destroyChildren()
		overlay.targets:destroyChildren()
	end

	targets = {}

	bagOffline()
end

-- ------------------------------------------------------------------ before the game

local function big(button, width, height)
	button:setSize({ width = width, height = height })
	button:setFont("Verdana Bold-11px")
end

-- The login window is always there until the player is in: no menu to go through
-- first. Same fields and code as on a computer, made for fingers.
local START_BUTTONS = {
	["Watch Live"] = "Watch Live",
	["Access Account"] = "My Account",
	["Go to Site"] = "Website",
	["Options"] = "Options"
}

function startScreen()
	local root = g_ui.getRootWidget()
	local login = root:getChildById("enterGame")
	local background = modules.client_background and modules.client_background.getBackground()

	if not login or not background then
		return
	end

	local children = login:getChildren()
	local label1, account, label2, password, panel, remember, line = unpack(children)
	local ok = children[#children]

	login:setSize({ width = 300, height = 226 })
	label1:setMarginTop(11)
	label1:setText(tr("Email or account:"))
	label2:setMarginTop(24)

	for _, field in ipairs({ account, password }) do
		field:setHeight(34)
		field:setMarginTop(-10)
		field:setFont("Verdana Bold-11px")
		field:setPaddingTop(9)
		field:setPaddingLeft(6)
	end

	-- typing blind on a small keyboard goes wrong too often
	account:setTextHidden(false)
	panel:setHeight(30)
	panel:setMarginTop(8)
	remember:setMarginTop(9)
	line:setMarginTop(14)

	-- Cancel, and the links to the website that stand before it
	for index = 8, #children - 1 do
		children[index]:hide()
	end

	ok:breakAnchors()
	ok:addAnchor(AnchorLeft, "parent", AnchorLeft)
	ok:addAnchor(AnchorRight, "parent", AnchorRight)
	ok:addAnchor(AnchorBottom, "parent", AnchorBottom)
	ok:setMarginRight(0)
	ok:setText(tr("Enter Game"))
	big(ok, 100, 36)

	-- the rest of the old menu, in a row
	local bar = background.menu

	bar:setImageSource("")

	-- the home screen moves its logo by itself on a computer
	background.onGeometryChange = nil
	background:setMarginTop(0)

	local shown = 0

	for _, button in ipairs(bar:getChildren()) do
		local text = button:getText()

		-- the login window is always open, and a page cannot close itself
		if not START_BUTTONS[text] then
			button:hide()
		else
			button:breakAnchors()
			button:addAnchor(AnchorTop, "parent", AnchorTop)
			button:addAnchor(AnchorLeft, "parent", AnchorLeft)
			button:setMarginTop(0)
			button:setMarginLeft(shown * 106)
			big(button, 100, 34)

			button:setText(tr(START_BUTTONS[text]))

			shown = shown + 1
		end
	end

	bar:setSize({ width = shown * 106 - 6, height = 34 })

	start = { login = login, background = background, bar = bar }

	-- in the browser the page has the login (web/shell.html), in the same place
	if webCall then
		login:hide()

		function EnterGame.show()
		end
	end

	placeStart()
end

-- data/images/general/biglogo.png
local LOGO_WIDTH, LOGO_HEIGHT = 556, 209

function placeStart()
	if not start or g_game.isOnline() then
		return
	end

	local root = g_ui.getRootWidget()
	local width, height = root:getWidth(), root:getHeight()
	local key = width .. "x" .. height

	if start.key == key then
		return
	end

	start.key = key

	local logo = start.background.bigLogo
	local shape = LOGO_HEIGHT / LOGO_WIDTH
	local upright = height > width

	logo:breakAnchors()
	start.bar:breakAnchors()

	if upright then
		local logoWidth = math.min(300, width - 40)

		logo:setSize({ width = logoWidth, height = math.floor(logoWidth * shape) })
		logo:addAnchor(AnchorTop, "parent", AnchorTop)
		logo:addAnchor(AnchorHorizontalCenter, "parent", AnchorHorizontalCenter)
		logo:setMarginTop(math.max(inset(1) + 8, math.floor(height / 2 - 113 - logoWidth * shape - 24)))
		logo:setMarginLeft(0)
		start.login:setMarginLeft(0)
		start.bar:addAnchor(AnchorHorizontalCenter, "parent", AnchorHorizontalCenter)
		start.bar:addAnchor(AnchorTop, "parent", AnchorTop)
		start.bar:setMarginLeft(0)
		start.bar:setMarginTop(math.floor(height / 2) + 113 + 14)
	else
		-- logo and the row on the left, login on the right
		local left = inset(0)
		local half = math.floor((width - left - inset(2)) / 2)
		local logoWidth = math.min(330, half - 30)
		local logoHeight = math.floor(logoWidth * shape)
		local top = math.floor((height - logoHeight - 48) / 2)

		logo:setSize({ width = logoWidth, height = logoHeight })
		logo:addAnchor(AnchorTop, "parent", AnchorTop)
		logo:addAnchor(AnchorLeft, "parent", AnchorLeft)
		logo:setMarginTop(top)
		logo:setMarginLeft(left + math.floor((half - logoWidth) / 2))
		start.bar:addAnchor(AnchorTop, "parent", AnchorTop)
		start.bar:addAnchor(AnchorLeft, "parent", AnchorLeft)
		start.bar:setMarginTop(top + logoHeight + 10)
		start.bar:setMarginLeft(left + math.floor((half - start.bar:getWidth()) / 2))
		start.login:setMarginLeft(math.floor(width / 4))
	end
end

-- Bigger rows, and one tap on a character starts the game.
function improveCharacterList(window)
	local root = g_ui.getRootWidget()
	local height = math.min(400, root:getHeight() - 10)
	local list = window.characters

	if window:getHeight() ~= height then
		window:setHeight(height)
		list:setHeight(height - 118)
	end

	if window.phone then
		return
	end

	window.phone = true

	big(window.buttonOk, 90, 32)
	window.buttonOk:setText(tr("Play"))
	big(window.buttonCancel, 90, 32)
	window.autoReconnect:setMarginBottom(8)

	for _, row in ipairs(list:getChildren()) do
		if row.characterName then
			function row.onClick()
				list:focusChild(row, MouseFocusReason)
				CharacterList.doLogin()
			end
		end
	end
end

-- ------------------------------------------------------------------ the screen

-- A window larger than the phone makes the whole interface smaller until it is
-- closed. So every window of the game can be used, also those without a phone
-- version of their own.
local WINDOWS = { UIWindow = true, UIMessageBox = true }
-- These take the size of the screen by themselves and are always a little smaller
-- than it. A smaller interface would only make them larger again, step by step.
local FOLLOWS_SCREEN = { storeWindow = true, bazaarWindow = true, characterBazaarWindow = true }

function watchScreen()
	applyLight()

	-- the backpack can close or change in the middle of a drag
	if held and not g_ui.getDraggingWidget() and not isResting() then
		dropHeld()
	end

	local root = g_ui.getRootWidget()
	-- not root size * scale: just after a change of scale the root still has its old size
	local width = g_window.getWidth()
	local height = g_window.getHeight()
	local wanted = SCALE

	local windowOpen = false
	local largest = nil
	local bossSign = false
	local characterList = root:getChildById("charactersWindow")

	if characterList and characterList:isVisible() then
		improveCharacterList(characterList)
	end

	for _, child in ipairs(root:getChildren()) do
		if child:isVisible() and WINDOWS[child:getClassName()] and child:getId() ~= "minimapMainBig" then
			local fit = math.min(width / (child:getWidth() + 8), height / (child:getHeight() + 8))

			windowOpen = true

			if fit < wanted and not FOLLOWS_SCREEN[child:getId()] then
				wanted, largest = fit, child
			end
		elseif child:getStyleName() == "BossToast" then
			bossSign = true
		end
	end

	wanted = watchZoom(largest, math.max(0.4, math.floor(wanted * 20) / 20), SCALE)

	if math.abs(wanted - currentScale) > 0.01 then
		currentScale = wanted

		g_app.scale(wanted)
	end

	if start and not g_game.isOnline() then
		placeStart()

		-- nothing to do on the screen: back to the login
		idle = (windowOpen or g_game.isLogging()) and 0 or idle + 1

		if idle > 1 then
			-- a login that is cut off halfway leaves the forest hidden
			start.background:show()
			EnterGame.show()
		end
	end

	if webCall then
		local x = width > height and width * 0.75 or width / 2

		webCall("loginForm", start and idle > 1 and not g_game.isOnline() and math.floor(x) * 10000 + math.floor(height / 2) or -1)
		watchLogin()
	end

	if g_game.isOnline() then
		if overlay:isVisible() == windowOpen then
			-- the buttons would lie on top of the window
			overlay:setVisible(not windowOpen)
			showOpen()
		end

		local panels = interface().getRootPanel():getChildById("gameRightPanels")
		local count = 0

		for index = 1, panels:getChildCount() - 1 do
			count = count + (panels:getChildByIndex(index):getChildCount() > 0 and 1 or 0)
		end

		if count ~= usedPanels then
			usedPanels = count

			layout()
		end

		watchTrade()

		if open then
			placeWindows()
		end

		placeCursedTag()
		placeDecorations()
		placeNotice()
		updateTargets()
		updateLines()

		-- upright, the sign after a boss kill needs the place of the targets
		overlay.targets:setOpacity(bossSign and width < height and 0 or OPACITY[choice("phoneOpacity")])
	end
end

local function place(widget, x, y, width, height)
	widget:breakAnchors()
	widget:setPosition({ x = math.floor(x), y = math.floor(y) })

	if width then
		widget:setSize({ width = math.floor(width), height = math.floor(height) })
	end
end

local function blockTap()
	return true
end

local function hide(widget)
	if widget then
		widget:hide()
	end
end

function layout()
	if not overlay or not g_game.isOnline() then
		return
	end

	local root = interface().getRootPanel()
	local width, height = root:getWidth(), root:getHeight()
	local left, top = inset(0), inset(1)
	local right, bottom = width - inset(2), height - inset(3)
	local upright = height > width
	local side = left > 0 and 0 or 8 -- the camera already keeps a distance
	local mapPanel = interface().getMapPanel()

	for _, id in ipairs({ "gameLeftActions", "gameLeftPanels", "gameRightMinimapBar", "gameTopBar", "gameLeftActionPanel", "gameRightActionPanel", "bottomSplitter" }) do
		hide(root:getChildById(id))
	end

	left, right, top = left + side, right - side, top + 6

	-- what the player moved or resized (edit.lua) comes before what is worked out here
	setArea(left, top, right, bottom - 6, upright)

	-- the map, with squares a finger can hit; the server shows at most 23x17 of them
	local square = SQUARES[choice("phoneZoom")]
	local rows = math.min(17, math.floor((upright and height or math.max(height, 414)) / square))

	mapPanel:breakAnchors()
	mapPanel:setMarginTop(0)
	place(mapPanel, 0, 0, width, height)
	mapPanel:setKeepAspectRatio(false)
	mapPanel:setZoom(math.max(7, math.min(rows, math.floor(21 * height / width))))

	-- top right: the minimap, and the menu next to it
	local mapSize = math.floor(MAPS[choice("phoneMap")] * sizeOf("map"))
	local x, y = placeOf("map", right - mapSize, top, mapSize, mapSize)

	place(overlay.map, x, y, mapSize, mapSize)

	if mapSize == 0 then
		forget("map")
	end

	menuX = right - SIDE_KEY - (mapSize > 0 and not isMoved("map") and mapSize + 6 or 0)

	-- where the bars and the bag have to stop
	local menuLeft = isMoved("menu") and right or menuX - 6

	menuX, y = placeOf("menu", menuX, top, SIDE_KEY, SIDE_KEY)

	place(overlay.menu, menuX, y, SIDE_KEY, SIDE_KEY)

	if isMoved("map") then
		mapSize = 0
	end

	-- top left: level, health, mana, experience
	local big = choice("phoneStatus") == 2
	local statusSize = sizeOf("status")
	local bar = math.max(12, math.floor((big and 20 or 15) * statusSize))
	local status = overlay.status
	local statusWidth = math.min((big and 250 or 204) * statusSize, isMoved("status") and right - left or menuLeft - left)

	x, y = placeOf("status", left, top, statusWidth, bar * 2 + 6)

	place(status, x, y, statusWidth, bar * 2 + 6)
	status.level:setWidth(bar * 2 + 6)
	status.health:setHeight(bar)
	status.mana:setHeight(bar)

	-- bottom right: the sizes the player chose, or the largest that fit on this screen
	local columns = 3
	local slotRows = choice("phoneAttack") == 2 and 4 or 3
	local actions = g_ui.getRootWidget():recursiveGetChildById("actionbar.1")
	local last = actions and actions.tabBar:getChildByIndex(SLOTS)

	if last and last.callback or choice("phoneEmpty") == 3 then
		slotRows = slotRows + 1
	end

	PAD = math.floor(PADS[choice("phonePadSize")] * sizeOf("pad"))
	SLOT = math.floor(SLOT_SIZES[choice("phoneSlotSize")] * sizeOf("keys"))
	SLOT = math.min(SLOT, math.floor((bottom - 6 - top - math.max(mapSize, SIDE_KEY) - 6) / slotRows) - SLOT_GAP)

	while not (isMoved("pad") or isMoved("keys")) and PAD + (SLOT + SLOT_GAP) * columns + SIDE_KEY + 12 > right - left do
		PAD = PAD - 4
		SLOT = SLOT - 1
	end

	local step = SLOT + SLOT_GAP
	local floor = bottom - (upright and 22 or 6)
	local keysX = right - columns * step + SLOT_GAP

	local keysWidth, keysHeight = columns * step - SLOT_GAP, slotRows * step - SLOT_GAP

	x, y = placeOf("keys", keysX, floor - keysHeight, keysWidth, keysHeight)

	place(overlay.slots, x, y, keysWidth, keysHeight)

	local attack = choice("phoneAttack") == 2 and step + SLOT or SLOT

	place(overlay.attack, x + keysWidth - attack, y + keysHeight - attack, attack, attack)
	placeSlots()

	-- bottom left: the walk pad
	local padX, padY = placeOf("pad", left + (upright and 0 or 6), floor - PAD, PAD, PAD)

	place(overlay.pad, padX, padY, PAD, PAD)
	overlay.pad.stick:setSize({ width = math.floor(PAD * 0.39), height = math.floor(PAD * 0.39) })

	-- between them, in reach of the right thumb: chat, fight mode, bag
	local sideHeight = 3 * (SIDE_KEY + SLOT_GAP) - SLOT_GAP
	local sideX, sideY = placeOf("side", math.max(left, keysX - SIDE_KEY - 8), floor - sideHeight, SIDE_KEY, sideHeight)

	for index, id in ipairs({ "bag", "stance", "chat" }) do
		place(overlay[id], sideX, sideY + (index - 1) * (SIDE_KEY + SLOT_GAP), SIDE_KEY, SIDE_KEY)
	end

	-- the fight modes come out next to their key, upright above everything there
	local stancesWidth = 5 * (SIDE_KEY + SLOT_GAP)

	if isMoved("side") then
		-- on the side with the most room
		local x = sideX - left > right - sideX - SIDE_KEY and sideX - stancesWidth or sideX + SIDE_KEY + SLOT_GAP

		place(overlay.stances, math.max(left, math.min(x, right - stancesWidth)), overlay.stance:getY() - (upright and SIDE_KEY + SLOT_GAP or 0), stancesWidth, SIDE_KEY)
	elseif upright then
		place(overlay.stances, math.max(left, sideX + SIDE_KEY + SLOT_GAP - stancesWidth), math.min(overlay.bag:getY(), overlay.slots:getY(), padY) - SIDE_KEY - SLOT_GAP, stancesWidth, SIDE_KEY)
	else
		place(overlay.stances, sideX - stancesWidth, overlay.stance:getY(), stancesWidth, SIDE_KEY)
	end

	local opacity = OPACITY[choice("phoneOpacity")]

	for _, id in ipairs({ "status", "chat", "stance", "bag", "menu", "map", "pad", "lines" }) do
		overlay[id]:setOpacity(opacity)
	end

	-- the bag under the bars and the equipment under the minimap, both above the
	-- character and the pad
	local under = top + (isMoved("status") and 0 or status:getHeight() + 6)
	local gearY = upright and top + math.max(mapSize, SIDE_KEY, under - top - 6) + 6 or top
	local lowest = upright and math.floor(height / 2) - 50 or padY - 4

	-- what lies in a body: under the character, upright next to the monster list,
	-- sideways between the pad and the keys
	local lootPlace = {
		x = left + TARGET_WIDTH + 6,
		y = math.floor(height / 2) + 32,
		right = right,
		bottom = math.min(padY, overlay.slots:getY(), sideY) - 6
	}

	if not upright then
		lootPlace = {
			x = left + 6 + PAD + 8,
			y = math.floor(height / 2) + 28,
			right = keysX - SIDE_KEY - 14,
			bottom = bottom - 6,
			middle = true
		}
	end

	placeBag({
		x = left,
		y = upright and gearY or under,
		right = upright and right or menuLeft,
		gearY = gearY,
		bottom = lowest,
		gearBottom = upright and lowest or math.floor(height / 2) - 8,
		upright = upright,
		top = top,
		floor = bottom - 6,
		left = left,
		edge = right,
		loot = lootPlace
	})

	-- the nearest monsters, where the bag leaves room
	targetPlaces = { x = left, y = under, padY = padY, upright = upright, top = top }

	-- last chat lines
	if upright then
		x, y = placeOf("lines", 8, math.min(floor - PAD, floor - keysHeight) - 60, width - 16, 54)

		place(overlay.lines, x, y, width - 16, 54)
	else
		-- between the pad and the keys, where these stand by themselves
		local from = left + 6 + PAD + 8
		local wide = math.max(200, keysX - SIDE_KEY - 16 - from)

		x, y = placeOf("lines", from, bottom - 58, wide, 54)

		place(overlay.lines, x, y, wide, 54)
	end

	-- windows that open on top
	local panels = root:getChildById("gameRightPanels")
	local panelWidth = 200
	local panelCount = 0

	-- an empty panel would only hide the map
	for index, panel in ipairs(panels:getChildren()) do
		local used = index == panels:getChildCount() or panel:getChildCount() > 0

		panel:setVisible(used)

		panelCount = panelCount + (used and 1 or 0)
	end

	local panelsWidth = panelWidth * panelCount
	local panelsTop = upright and math.floor(height / 2) + 36 or 0

	windowPlaces.panels = { right + side - panelsWidth, panelsTop, panelsWidth, bottom - panelsTop }

	for _, panel in ipairs(panels:getChildren()) do
		panel:setWidth(panelWidth)
		panel:setImageColor("white")

		-- a tap between the windows is not a tap on the map behind them
		panel.onMousePress = blockTap
		panel.onMouseRelease = blockTap
	end

	-- the menu and the bars at the top left replace these
	hide(panels:recursiveGetChildById("sideButtonsWindow"))
	hide(panels:recursiveGetChildById("healthInfoWindow"))

	-- the phone's keyboard takes the lower half: chat stays on top, low enough to
	-- leave the character in sight
	local chatWidth = math.min(right - left, 560)
	local chatY = upright and gearY or under

	windowPlaces.console = { left, chatY, chatWidth, math.min(230, math.floor(height / 2) - 50 - chatY) }

	-- sideways the keyboard leaves a strip: chat to the left, the character and
	-- what happens around it to the right
	if not upright and height < 600 then
		windowPlaces.console = { left, chatY, math.floor(width / 2) - 46 - left, math.min(184, bottom - chatY - 6) }
	end

	-- three in a row on the smallest phones too, or the tiles get too low for their pictures
	local tileWidth = right - left < 320 and 88 or 96

	-- sideways seven in a row, so a fifth row does not cover the key that closes the menu
	if not upright then
		local seventh = math.floor((right - left - 14) / 7) - 6

		tileWidth = seventh >= 84 and math.min(96, seventh) or tileWidth
	end

	placeSheet(overlay.sheet, #menuEntries(), tileWidth, 58, left, right, top, bottom)
	placeSheet(overlay.screen, #OPTIONS + 3, 158, 38, left, right, top, bottom)
	placeLootBags(left, top, right, bottom - 6)
	showOpen()
end

-- as many tiles next to each other as fit
function placeSheet(sheet, count, tileWidth, tileHeight, left, right, top, bottom)
	local columns = math.max(1, math.floor((math.min(right - left, 740) - 14) / (tileWidth + 6)))

	-- a low screen gets lower tiles instead of losing the last row
	local rows = math.ceil(count / columns)
	local tile = math.min(tileHeight, math.floor((bottom - top - 24) / rows) - 6)
	local sheetWidth, sheetHeight = columns * (tileWidth + 6) + 14, rows * (tile + 6) + 14

	sheet:getChildByIndex(1):getLayout():setCellSize({ width = tileWidth, height = tile })
	place(sheet, (left + right - sheetWidth) / 2, math.max(top, (top + bottom - sheetHeight) / 2), sheetWidth, sheetHeight)
end

function placeTargets(bagRect)
	local at = targetPlaces

	if not at then
		return
	end

	local x, y, lowest = at.x, at.y, at.padY

	if bagRect then
		if at.upright then
			y = bagRect.y + bagRect.height + 4
		else
			x, y = bagRect.x + bagRect.width + 6, at.y
		end
	end

	if isMoved("targets") then
		x, y = placeOf("targets", x, y, TARGET_WIDTH, 28)
		lowest = overlay:getHeight()
	end

	placeOf("targets", x, y, TARGET_WIDTH, 28)
	place(overlay.targets, x, y)

	targetRows = math.max(1, math.min(TARGETS, math.floor((lowest - y) / 28)))
end

-- the free part at the top, between the bars and the menu key: from, to, and
-- where the screen is free under them
local function topRoom()
	local right = interface().getRootPanel():getWidth() - inset(2) - 8
	local low = targetPlaces.top
	local from, to = targetPlaces.x, right

	for _, id in ipairs({ "status", "menu", "map" }) do
		local widget = overlay[id]

		if widget:isVisible() and widget:getHeight() > 0 and widget:getY() < targetPlaces.top + 60 then
			low = math.max(low, widget:getY() + widget:getHeight() + 6)

			if widget:getX() + widget:getWidth() / 2 < right / 2 then
				from = math.max(from, widget:getX() + widget:getWidth() + 8)
			else
				to = math.min(to, widget:getX() - 8)
			end
		end
	end

	return from, to, low, right
end

-- Cursed Tag's clock (game_cursedtag) hangs at the top of the map, where our bars
-- are. Between them if it fits, else (upright) under the list of monsters.
function placeCursedTag()
	local panel = interface().getMapPanel():getChildById("cursedTagPanel")

	if not panel or not targetPlaces then
		return
	end

	local from, to, _, right = topRoom()
	local wanted = panel.low and 276 or 340
	local width = math.min(wanted, to - from)
	local x, y = math.floor((from + to - width) / 2), targetPlaces.top - 4

	if width < 240 then
		local height = interface().getRootPanel():getHeight()

		width = math.min(wanted, right - targetPlaces.x)
		x = math.floor((targetPlaces.x + right - width) / 2)
		y = math.min(overlay.targets:getY() + TARGETS * 28 + 4, math.floor(height / 2) - 130)
	end

	if panel:getX() ~= x or panel:getY() ~= y or panel:getWidth() ~= width then
		place(panel, x, y, width, panel:getHeight())
	end
end

-- "Order Roll ready" (game_orderdie) comes in the middle at the top, under our bars.
-- Sideways it fits between the bars and the menu key, upright under the minimap.
function placeNotice()
	local notice = interface().getRootPanel():getChildById("orderRollNotice")

	if not notice or not notice:isVisible() or not targetPlaces then
		return
	end

	local width = NOTICE
	local from, to, low, right = topRoom()

	-- under the minimap the list of monsters begins to its left
	local targetsRight = overlay.targets:getX() + overlay.targets:getWidth() + 6

	if targetsRight < right / 2 then
		width = math.max(230, math.min(width, right - targetsRight))
	end

	local x, y = right - width, low

	if to - from >= width then
		x, y = math.floor((from + to - width) / 2), targetPlaces.top
	end

	-- never over the clock of Cursed Tag
	local clock = interface().getMapPanel():getChildById("cursedTagPanel")

	if clock and x < clock:getX() + clock:getWidth() and clock:getX() < x + width and y < clock:getY() + clock:getHeight() and clock:getY() < y + notice:getHeight() then
		y = clock:getY() + clock:getHeight() + 6
	end

	if notice:getX() ~= x or notice:getY() ~= y or notice:getWidth() ~= width then
		place(notice, x, y, width, notice:getHeight())

		local tight = width < NOTICE

		notice.noticeBadge:setMarginLeft(tight and 4 or 10)
		notice.noticeTitle:setMarginLeft(tight and 4 or 10)
		notice.noticeOpen:setWidth(tight and 54 or 66)
	end
end

-- The Decoration Box opens in the middle, right over the character and the square
-- where a thing lands. It goes to the top of an upright phone and to the left of a lying one.
function placeDecorations()
	local root = g_ui.getRootWidget()
	local window = root:getChildById("decorationWindow")

	if not window then
		return
	end

	local way = window:isVisible() and (root:getHeight() > root:getWidth() and "upright" or "lying") or nil

	if window.phoneWay == way then
		return
	end

	window.phoneWay = way

	if way then
		local width, height = root:getWidth() - window:getWidth(), root:getHeight() - window:getHeight()

		window:breakAnchors()
		window:setPosition(way == "upright" and { x = math.floor(width / 2), y = 6 } or { x = 6, y = math.floor(height / 2) })
	end
end

-- These two get their old place back from the style file when their state changes,
-- for example on focus. onStyleApply puts them right before the next tap lands;
-- this also runs now and then for everything else that moves them.
function placeWindows()
	if not windowPlaces.console then
		return
	end

	for widget, at in pairs({ [interface().getBottomPanel()] = windowPlaces.console, [interface().getRootPanel():getChildById("gameRightPanels")] = windowPlaces.panels }) do
		widget.onStyleApply = function () place(widget, at[1], at[2], at[3], at[4]) end

		if widget:getX() ~= math.floor(at[1]) or widget:getY() ~= math.floor(at[2]) or widget:getWidth() ~= math.floor(at[3]) or widget:getHeight() ~= math.floor(at[4]) then
			place(widget, at[1], at[2], at[3], at[4])
		end
	end
end

-- The computer's own large map with its marks, over the whole screen. The side panel
-- it lies in is hidden on a phone, so it never learned where the player is: it opened
-- with an error, all black. Here it starts where the player stands, each time.
local FULL_MAP_ZOOM = 1

function zoomFullMap(step)
	local map = modules.game_minimap.minimapWidget

	map:setZoom(map:getZoom() + step)
end

function showFullMap(show)
	local minimap = modules.game_minimap

	for _, id in ipairs({ "mapIn", "mapOut", "mapHint" }) do
		overlay[id]:setVisible(show)
	end

	if show == (minimap.fullmapView or false) then
		return
	end

	local player = g_game.getLocalPlayer()

	if show then
		minimap.minimapWidget:setCameraPosition(player:getPosition())
	end

	minimap.toggleFullMap()

	if not show then
		return
	end

	local root = interface().getRootPanel()
	local bottom = root:getHeight() - inset(3) - 14
	local right = root:getWidth() - inset(2) - 14

	minimap.minimapWidget:setZoom(FULL_MAP_ZOOM)
	minimap.minimapWidget:setCameraPosition(player:getPosition())
	minimap.minimapWidget:setCrossPosition(player:getPosition())
	place(overlay.mapIn, right - SIDE_KEY, bottom - 2 * SIDE_KEY - 6, SIDE_KEY, SIDE_KEY)
	place(overlay.mapOut, right - SIDE_KEY, bottom - SIDE_KEY, SIDE_KEY, SIDE_KEY)
	place(overlay.mapHint, inset(0) + 14, bottom - 34, right - SIDE_KEY - 20 - inset(0) - 14, 34)
end

-- What is open decides what is shown. The bag leaves everything else where it is.
function showOpen()
	local panels = interface().getRootPanel():getChildById("gameRightPanels")
	local console = interface().getBottomPanel()
	local panel, chat, sheet = open == "panel", open == "chat", open == "menu" or open == "screen" or open == "loot" or open == "map"
	local playing = not panel and not sheet

	panels:setVisible(panel)
	console:setVisible(chat)
	overlay.sheet:setVisible(open == "menu")
	overlay.screen:setVisible(open == "screen")
	overlay.loot:setVisible(open == "loot")
	showFullMap(open == "map")
	-- sideways the side panels take the place of the minimap and the menu key
	local covered = panel and windowPlaces.panels and windowPlaces.panels[2] == 0

	overlay.map:setVisible(choice("phoneMap") > 1 and not covered and open ~= "map")

	if menuX then
		overlay.menu:setX(math.floor(covered and not isMoved("menu") and windowPlaces.panels[1] - SIDE_KEY - 6 or menuX))
	end

	overlay.pad:setVisible(not sheet)

	for _, id in ipairs({ "slots", "attack", "chat", "stance", "bag" }) do
		overlay[id]:setVisible(playing)
	end

	local bagRect = showBag(playing and not chat and overlay:isVisible())

	overlay.targets:setVisible(playing and not chat and choice("phoneTargets") == 2)

	-- the chat lines make room for what lies in a body
	local lootRect = showLoot(playing and not chat and overlay:isVisible())
	local covered = lootRect and lootRect.y + lootRect.height > overlay.lines:getY() and lootRect.y < overlay.lines:getY() + overlay.lines:getHeight()

	overlay.lines:setVisible(playing and not chat and choice("phoneLines") == 2 and not (covered and not isEditing()))
	placeTargets(bagRect)

	overlay.menu.icon:setImageSource("/images/game/mobile/phone_" .. ((sheet or panel) and "close" or "menu"))
	overlay.menu:setOn(sheet or panel)
	showHints()
	overlay.chat.icon:setImageSource("/images/game/mobile/phone_" .. (chat and "close" or "chat"))
	overlay.chat:setOn(chat)
	updateStances()
	placeWindows()

	if webSetPad then
		local pad = overlay.pad

		-- in Edit Layout the pad is something to move, not to walk with
		if pad:isVisible() and not isEditing() then
			webSetPad(pad:getX() + PAD / 2, pad:getY() + PAD / 2, PAD / 2 + 12)
		else
			webSetPad(0, 0, 0)
		end
	end

	if panel then
		panels:raise()
	end

	if chat then
		console:raise()
	end

	if overlay.slots:isVisible() then
		placeSlots()
	end

	if open == "menu" then
		fillMenu()
	elseif open == "loot" then
		fillLootBags()
	end

	overlay:raise()
	editChanged()
end

function toggle(what)
	open = not open and what or nil

	showOpen()
end

-- The chat opens when the finger lands and the phone's keyboard comes when it is
-- lifted, so one tap is enough to write. (An iPhone only gives its keyboard at the
-- end of a tap; web/shell.html, "type".)
function openChat()
	if open == "chat" then
		return false
	end

	open = "chat"
	stances = false

	showOpen()

	overlay.chat.opened = true

	-- Enter on the phone's keyboard sends the line
	local field = g_ui.getRootWidget():recursiveGetChildById("consoleTextEdit")

	if field then
		field:setVisible(true)
		field:mergeStyle({ ["auto-submit"] = true })
		field:recursiveFocus(ActiveFocusReason)

		if webCall then
			webCall("type", math.floor(field:getY() * currentScale) * 10000 + math.floor((field:getY() + field:getHeight()) * currentScale))
		end
	end

	return false
end

-- the finger is lifted: from the tap that opened the chat, or from the next one
function closeChat()
	if overlay.chat.opened then
		overlay.chat.opened = nil
	elseif open == "chat" then
		close()
	end
end

-- ------------------------------------------------------------------ trade

-- The trade windows live in the side panels of a computer, which are hidden here: a
-- trade brings the panels out, and they go away again when it is over. The equipment
-- and everything else in the panel makes room, or the list of goods has none.
local aside = {}

local function clearPanel()
	local panel = interface().getRightPanel()

	for _, window in ipairs(panel:getChildren()) do
		if window:isExplicitlyVisible() and window ~= modules.game_npctrade.npcWindow and window ~= modules.game_playertrade.tradeWindow then
			window:hide()
			table.insert(aside, window)
		end
	end
end

function fillPanel()
	for _, window in ipairs(aside) do
		if not window:isDestroyed() then
			window:show()
		end
	end

	aside = {}
end

local function tradeWindows()
	local npc = modules.game_npctrade and modules.game_npctrade.npcWindow
	local player = modules.game_playertrade and modules.game_playertrade.tradeWindow

	return npc and npc:isExplicitlyVisible(), player and not player:isDestroyed() and player:isExplicitlyVisible()
end

function openTrade()
	if open == "chat" then
		close()
	end

	open = "panel"
	trading = g_clock.millis()

	showOpen()
	clearPanel()
end

function watchTrade()
	local npc, player = tradeWindows()

	-- the window itself comes a moment after the server's word
	if not trading or g_clock.millis() - trading < 500 then
		return
	elseif open ~= "panel" then
		-- closed with the menu key. A trade with another player goes on: the bag is
		-- needed to answer an offer.
		trading = nil

		fillPanel()

		if npc then
			modules.game_npctrade.closeNpcTrade()
		end
	elseif not npc and not player then
		trading = nil

		fillPanel()
		close()
	end
end

-- ------------------------------------------------------------------ fight modes

local STANCES = {
	{ "fightoffensive", function () return g_game.getFightMode() == FightOffensive end, function () g_game.setFightMode(FightOffensive) end },
	{ "fightbalanced", function () return g_game.getFightMode() == FightBalanced end, function () g_game.setFightMode(FightBalanced) end },
	{ "fightdefensive", function () return g_game.getFightMode() == FightDefensive end, function () g_game.setFightMode(FightDefensive) end },
	{ "chasemode", function () return g_game.getChaseMode() == ChaseOpponent end, function () g_game.setChaseMode(g_game.getChaseMode() == ChaseOpponent and DontChase or ChaseOpponent) end },
	{ "safefight", function () return not g_game.isSafeFight() end, function () g_game.setSafeFight(not g_game.isSafeFight()) end }
}

local function stancePicture(key, name, on)
	key.icon:setImageSource("/images/game/combatmodes/" .. name)
	key.icon:setImageClip({ x = 0, y = on and 20 or 0, width = 20, height = 20 })
end

-- the key shows the mode you fight in; a tap lays the others out next to it
function updateStances()
	if not overlay or not g_game.isOnline() then
		return
	end

	local row = overlay.stances

	if row:getChildCount() == 0 then
		for _, stance in ipairs(STANCES) do
			local key = g_ui.createWidget("PhoneStance", row)

			key.onClick = function ()
				stance[3]()

				-- the first three exclude each other: the choice is made
				if stance == STANCES[1] or stance == STANCES[2] or stance == STANCES[3] then
					stances = false
				end

				addEvent(updateStances)
			end
		end
	end

	for index, stance in ipairs(STANCES) do
		local on = stance[2]()

		row:getChildByIndex(index):setOn(on)
		stancePicture(row:getChildByIndex(index), stance[1], on)

		if index <= 3 and on then
			stancePicture(overlay.stance, stance[1], true)
		end
	end

	overlay.stance:setOn(stances)
	row:setVisible(stances and overlay.stance:isVisible())
end

function close()
	open = nil
	stances = false

	if g_game.isOnline() then
		showOpen()
	end
end

-- ------------------------------------------------------------------ action buttons

-- the actions of the action bar that have a picture on a phone
local ACTIONS = {
	attacknext = { "attack", function () attackNext() end },
	attackprevious = { "attack", function () attackNext(true) end },
	cancelattack = { "close", function () g_game.cancelAttack() end }
}

-- where the keys stand, counted from the corner under the thumb: column, row. The
-- attack key has the corner itself, one square or four.
local CELLS = {
	{ { 1, 0 }, { 0, 1 }, { 1, 1 }, { 2, 0 }, { 2, 1 }, { 0, 2 }, { 1, 2 }, { 2, 2 }, { 0, 3 } },
	{ { 2, 0 }, { 2, 1 }, { 0, 2 }, { 1, 2 }, { 2, 2 }, { 0, 3 }, { 1, 3 }, { 2, 3 }, { 0, 4 } }
}

-- The slots are the first nine of action bar 1, so spells, runes, cooldowns and
-- "hold to change" all work as on a computer and are saved in the same file.
function placeSlots()
	local bar = overlay and g_ui.getRootWidget():recursiveGetChildById("actionbar.1")

	if not bar then
		return
	end

	if bar:getParent() ~= overlay.slots then
		bar:setParent(overlay.slots)
		bar:breakAnchors()
		bar:setMarginTop(0)
		bar:setImageSource("")
		bar.prevPanel:hide()
		bar.nextPanel:hide()
		bar.actionScroll:hide()
		bar:setPhantom(true)
		bar.tabBar:setPhantom(true)
		bar.tabBar:breakAnchors()
		bar.tabBar:setPadding(0)
		bar.tabBar:setMargin(0)

		bar.tabBar:setLayout(UIAnchorLayout.create(bar.tabBar))
	end

	bar:setOn(true)
	bar:show()

	-- the bar only has buttons if it was visible when it was made
	if bar.tabBar:getChildCount() == 0 and bar:isVisible() then
		modules.game_actionbar.setupActionBar(1)
	end

	local area = overlay.slots
	local cells = CELLS[choice("phoneAttack")]
	local empties = held and held.forSlot and SLOTS or ({ 0, 1, SLOTS })[choice("phoneEmpty")]

	place(bar, area:getX(), area:getY(), area:getWidth(), area:getHeight())
	place(bar.tabBar, area:getX(), area:getY(), area:getWidth(), area:getHeight())
	bar:setOpacity(OPACITY[choice("phoneOpacity")])

	for index, slot in ipairs(bar.tabBar:getChildren()) do
		local empty = not slot.callback
		local shown = index <= SLOTS and (not empty or empties > 0)

		if shown and empty then
			empties = empties - 1
		end

		slot:setVisible(shown)
		slot:setMargin(0)

		if shown then
			local cell = cells[index]

			place(slot, area:getX() + area:getWidth() - SLOT - cell[1] * (SLOT + SLOT_GAP), area:getY() + area:getHeight() - SLOT - cell[2] * (SLOT + SLOT_GAP), SLOT, SLOT)
		end

		if not slot.plus then
			slot.plus = g_ui.createWidget("PhonePlus", slot)
		end

		slot.plus:setVisible(empty)
		slot.plus:setOn(isAssigning(slot))

		if empty then
			slot.item:setImageSource("")
		end

		slot:setBackgroundColor("alpha")
		slot:setBorderWidth(0)
		slot.item:setPadding(4)
		slot.hotkeyLabel:hide()

		-- a picture instead of a sentence
		local action = ACTIONS[tostring(slot.specialAction):lower()]

		if action then
			slot.text:setText("")
			slot.text:setImageSource("/images/game/mobile/phone_" .. action[1])
			slot.text:setImageClip({ x = 0, y = 0, width = 48, height = 48 })

			slot.callback = action[2]
		end

		if not slot.phone then
			slot.phone = true

			-- a finger on it brings the picture of the style file back
			function slot.item.onStyleApply(self)
				if not slot.callback then
					self:setImageSource("")
				end
			end

			local release = slot.onMouseRelease

			-- an empty slot: a tap opens the same menu as holding it
			function slot.onMouseRelease(widget, position, button)
				if button == MouseLeftButton and not widget.callback then
					button = MouseRightButton
				end

				return release(widget, position, button)
			end
		end
	end
end

-- ------------------------------------------------------------------ walking

local PAD_DIRECTIONS = {
	[0] = "East", "SouthEast", "South", "SouthWest", "West", "NorthWest", "North", "NorthEast"
}

local function padDirection()
	local offset = webPadOffset()

	if offset.x * offset.x + offset.y * offset.y < (PAD / 10) ^ 2 then
		return nil, offset
	end

	-- a diagonal step takes three times as long in Tibia, so its share of the
	-- pad is small: 26 degrees, against 64 for a straight step
	local angle = math.deg(math.atan2(offset.y, offset.x)) % 360
	local quarter = math.floor(angle / 90)
	local rest = angle - quarter * 90
	local index = quarter * 2

	if rest > 58 then
		index = index + 2
	elseif rest >= 32 then
		index = index + 1
	end

	return Directions[PAD_DIRECTIONS[index % 8]], offset
end

function walk()
	if not webPadPressed or not webPadPressed() then
		if walkTicks > 0 then
			walkTicks = 0

			overlay.pad.stick:setMarginLeft(0)
			overlay.pad.stick:setMarginTop(0)
		end

		return
	end

	local direction, offset = padDirection()
	local length = math.max(1, math.sqrt(offset.x * offset.x + offset.y * offset.y))
	local reach = math.min(length, PAD * 0.32) / length

	overlay.pad.stick:setMarginLeft(math.floor(offset.x * reach))
	overlay.pad.stick:setMarginTop(math.floor(offset.y * reach))

	if direction then
		modules.game_walking.walk(direction, walkTicks)
	end

	walkTicks = 100
end

-- ------------------------------------------------------------------ tapping things

-- Runes on a hotkey are for phones and tablets only, and always aimed by hand
-- (Emil 2026-12-23). A computer drags them from the backpack. The page knows what it
-- runs on, the bridge checks it again, and the server believes only the bridge.
local AIM_OPCODE = 178
local USE_CROSS = 5 -- ACTION.USE_CROSS in game_actionbar
local RUNES = { { 3147, 3203 }, { 17112, 17113 }, { 17511, 17512 }, { 21351, 21352 } } -- as in gamelib/items.lua

local function isRune(itemId)
	for _, range in ipairs(RUNES) do
		if itemId >= range[1] and itemId <= range[2] then
			return true
		end
	end

	return false
end

local function runeOnSlot(itemId)
	return overlay ~= nil and webCall ~= nil and webCall("runeKeys", 0) == 1 and isRune(tonumber(itemId) or 0)
end

-- A thing from a slot has no place in a bag. The server refuses such a rune unless
-- it hears right before the use that a finger aimed it.
local function sayAimed(thing)
	local protocol = g_game.getProtocolGame()

	if protocol and thing and thing:isItem() and runeOnSlot(thing:getId()) and not thing:getPosition() then
		protocol:sendExtendedOpcode(AIM_OPCODE, tostring(thing:getId()))
	end
end

-- The crosshair is gone after this tap. A key does what it always does, so the same
-- rune key again only takes the crosshair out again; the pad keeps it.
function tapWhileAiming(control, thing)
	while control and control ~= overlay do
		local widget = control

		if widget == overlay.pad or widget == overlay.stance or widget == overlay.stances then
			addEvent(function ()
				modules.game_interface.startUseWith(thing, aimedType)
			end)

			return
		end

		local act = widget.phone and widget.callback or widget.onClick

		if act then
			addEvent(function ()
				if overlay and not widget:isDestroyed() then
					act(widget)
				end
			end)

			return
		end

		control = widget:getParent()
	end
end

-- the picture of the item follows the finger, above it so the thumb does not hide it
local HELD = 56
local ABOVE = 22

local function follow(mousePos)
	if held then
		held:setPosition({ x = mousePos.x - HELD / 2, y = mousePos.y - HELD - ABOVE })
		held:raise()
		lightKey(mousePos)
	end
end

local function hold(itemId, mousePos, count)
	dropHeld()

	held = g_ui.createWidget("PhoneHeld", g_ui.getRootWidget())
	held.picture:setItemId(itemId)

	if count and count > 1 then
		held.picture:setItemCount(count)
	end

	held:setSize({ width = HELD, height = HELD })
	follow(mousePos)
end

-- for loot.lua: a thing that is dragged after a rest
followFinger = follow

function holdThing(thing, mousePos)
	hold(thing:getId(), mousePos, thing:getCount())

	return held
end

-- From a slot onto the map: the same as tapping the slot and then the target.
local function dragFromSlot(slot)
	local item = slot.item
	local oldEnter = item.onDragEnter

	function item.onDragEnter(self, mousePos)
		local thing = self:getItem()

		if not overlay or slot.action ~= USE_CROSS or not thing or not thing:isMultiUse() then
			return oldEnter(self, mousePos)
		end

		self.fromSlot = true
		self.currentDragThing = Item.create(thing:getId())

		hold(thing:getId(), mousePos)

		return true
	end

	function item.onDragMove(self, mousePos)
		follow(mousePos)

		return true
	end

	function item.onDragLeave(self)
		self.fromSlot = nil
		self.currentDragThing = nil

		dropHeld()

		return true
	end
end

-- From the bag onto a slot. A rune is put there at once, anything else opens the
-- window where the player says what the slot does with it.
local function dropOnSlot(slot)
	function slot.item.onDrop(self, dragged)
		local thing = dragged and dragged.currentDragThing

		if not overlay or not thing or dragged.fromSlot or not thing:isItem() then
			return false
		end

		local itemId = thing:getId()

		-- after the drag has ended: this makes the slot anew
		addEvent(function ()
			if not overlay or slot:isDestroyed() then
				return
			end

			self:setItemId(itemId)

			local window = runeOnSlot(itemId) and g_ui.getRootWidget():getChildById("assignItemWindow")

			if window then
				window.buttonOk.onClick()
			end

			modules.game_actionbar.save()
			webCall("save", 0)
		end)

		return true
	end
end

-- A tap on a monster attacks it, a tap on a bag or a door uses it, a tap on the
-- ground walks there. Holding a finger on something opens the full menu.
function replaceFunctions()
	local game = interface()

	if oldFunctions.processMouseAction then
		return
	end

	oldFunctions.processMouseAction = game.processMouseAction

	function game.processMouseAction(menuPosition, button, autoWalkPos, lookThing, useThing, creatureThing, attackCreature, marking)
		-- a finger that rests on a thing: it may drag it after all
		if button == MouseRightButton and not marking then
			local thing = useThing or lookThing

			if autoWalkPos then
				local tile = g_map.getTile(autoWalkPos)

				thing = tile and tile:getTopMoveThing()
			end

			restOn(thing and thing:isItem() and thing:getPosition() and not isAssigning() and (not autoWalkPos or not thing:isNotMoveable()) and thing or nil, menuPosition)
		end

		if button == MouseLeftButton and not marking then
			local player = g_game.getLocalPlayer()
			local creature = attackCreature or creatureThing

			if stances then
				stances = false

				updateStances()
			end

			if open and open ~= "panel" then
				close()

				return true
			end

			local at = creature and creature:getPosition()

			if autoWalkPos and at and creature ~= player and at.z == autoWalkPos.z then
				if creature:isMonster() then
					g_game.attack(creature)
				elseif creature:isNpc() then
					greet(creature)
				else
					game.createThingMenu(menuPosition, lookThing, useThing, creatureThing)
				end

				return true
			end

			-- a corpse or a chest next to you opens; one further away is walked to
			if autoWalkPos and useThing and useThing:isContainer() and player then
				local from = player:getPosition()

				if from.z == autoWalkPos.z and math.max(math.abs(from.x - autoWalkPos.x), math.abs(from.y - autoWalkPos.y)) <= 1 then
					openOnGround(useThing, autoWalkPos)

					return true
				end
			end

			if isAssigning() then
				if not autoWalkPos and useThing and useThing:isItem() then
					assignThing(useThing)
				end

				return true
			end

			if not autoWalkPos and useThing and useThing:isItem() and not useThing:isContainer() and isLoot(useThing) then
				takeLoot(useThing)

				return true
			end

			if not autoWalkPos and useThing and useThing:isContainer() then
				if useThing:getParentContainer() then
					g_game.open(useThing, useThing:getParentContainer())
				else
					g_game.open(useThing)
				end

				return true
			elseif not autoWalkPos and useThing and useThing:isMultiUse() then
				-- a potion, a rune, a rope: the next tap says on what
				game.startUseWith(useThing)

				return true
			end
		end

		return oldFunctions.processMouseAction(menuPosition, button, autoWalkPos, lookThing, useThing, creatureThing, attackCreature, marking)
	end

	oldFunctions.moveStackableItem = game.moveStackableItem

	function game.moveStackableItem(item, position)
		if overlay and takesAll(item, position) then
			g_game.move(item, position, item:getCount())

			return
		end

		oldFunctions.moveStackableItem(item, position)
	end

	-- the pointer of a computer shows that a rune is chosen, a finger does not
	oldFunctions.startUseWith = game.startUseWith

	function game.startUseWith(thing, subType)
		oldFunctions.startUseWith(thing, subType)

		aimed = thing
		aimedType = subType

		if thing then
			modules.game_textmessage.displayGameMessage(tr("Tap where you want to use it."))
		end
	end

	oldFunctions.onUseWith = game.onUseWith

	function game.onUseWith(clickedWidget, mousePosition)
		local thing = aimed

		aimed = nil

		-- A tap on a key, the pad or a button is not a target. Without this it went
		-- to the ground behind it, and tapping a rune key again and again used runes.
		local control = overlay and overlay:recursiveGetChildByPos(mousePosition, false)

		if control then
			tapWhileAiming(control, thing)

			return
		end

		sayAimed(thing)

		return oldFunctions.onUseWith(clickedWidget, mousePosition)
	end

	oldFunctions.isPotionOrRune = ItemsDatabase.isPotionOrRune

	function ItemsDatabase.isPotionOrRune(itemId)
		return not runeOnSlot(itemId) and oldFunctions.isPotionOrRune(itemId)
	end

	-- bags open under the equipment, and next to it when that is full
	oldFunctions.getContainerPanel = game.getContainerPanel

	function game.getContainerPanel()
		local panels = game.getRootPanel():getChildById("gameRightPanels")
		local panel = panels:getChildByIndex(-1)
		local used = 0

		for _, child in ipairs(panel:getChildren()) do
			used = used + (child:isExplicitlyVisible() and child:getHeight() or 0)
		end

		return used + 110 <= panels:getHeight() and panel or panels:getChildByIndex(1)
	end

	local bars = modules.game_actionbar

	oldFunctions.setupActionBar = bars.setupActionBar

	function bars.setupActionBar(n)
		oldFunctions.setupActionBar(n)

		if n == 1 then
			addEvent(placeSlots)
		end
	end

	replaceAssign(bars)

	oldFunctions.setupButton = bars.setupButton

	function bars.setupButton(widget)
		oldFunctions.setupButton(widget)

		-- never on yourself or the target by itself, whatever was chosen in the window
		if runeOnSlot(widget.item:getItemId()) then
			widget.action = USE_CROSS
		end

		dragFromSlot(widget)
		dropOnSlot(widget)
		widget.item:removeTooltip() -- a finger does not hover

		-- a slot was filled or emptied
		if widget.phone then
			widget.phone = nil

			addEvent(placeSlots)
		end
	end

	oldFunctions.refreshViewMode = game.refreshViewMode

	function game.refreshViewMode()
		oldFunctions.refreshViewMode()
		addEvent(layout)
	end

	-- a rune, a potion or a rope that is let go on a creature is
	-- used on it, the same way as tapping it and then the creature. It comes from
	-- the open backpack, so the server counts it as cast by hand (rune_hand.lua).
	-- Let go anywhere else it is moved, as before.
	local map = game.getMapPanel()

	oldFunctions.mapDrop = map.onDrop

	function map:onDrop(widget, mousePos)
		local thing = widget and widget.currentDragThing

		local fromSlot = widget and widget.fromSlot

		if overlay and thing and thing:isItem() and thing:isMultiUse() and (fromSlot or thing:getPosition().x == 65535) then
			local tile = self:getTile(mousePos)
			local player = g_game.getLocalPlayer()
			local creature = nil

			for _, one in ipairs(tile and tile:getCreatures() or {}) do
				creature = one == player and one or creature or one
			end

			-- a wall or a bomb goes on an empty square
			local target = creature or fromSlot and tile and tile:getTopUseThing()

			if target then
				sayAimed(thing)
				g_game.useWith(thing, target)

				return true
			end
		end

		return fromSlot or oldFunctions.mapDrop(self, widget, mousePos)
	end

	oldFunctions.itemDragEnter = UIItem.onDragEnter
	oldFunctions.itemDragMove = UIItem.onDragMove
	oldFunctions.itemDragLeave = UIItem.onDragLeave

	function UIItem:onDragEnter(mousePos)
		local started = oldFunctions.itemDragEnter(self, mousePos)

		if started and overlay then
			local thing = self:getItem()

			hold(thing:getId(), mousePos, thing:getCount())

			held.forSlot = open == nil and thing:getPosition().x == 65535 and not ItemsDatabase.isPotionOrRune(thing:getId())

			if held.forSlot then
				showOpen()
			end
		end

		return started
	end

	function UIItem:onDragMove(mousePos, mouseMoved)
		follow(mousePos)

		return oldFunctions.itemDragMove and oldFunctions.itemDragMove(self, mousePos, mouseMoved)
	end

	function UIItem:onDragLeave(droppedWidget, mousePos)
		dropHeld()

		return oldFunctions.itemDragLeave(self, droppedWidget, mousePos)
	end

	-- a thing on the ground shows itself under the finger too
	oldFunctions.mapDragEnter = map.onDragEnter
	oldFunctions.mapDragMove = map.onDragMove
	oldFunctions.mapDragLeave = map.onDragLeave

	function map:onDragEnter(mousePos)
		local started = oldFunctions.mapDragEnter(self, mousePos)
		local thing = started and overlay and self.currentDragThing

		if thing and thing:isItem() then
			hold(thing:getId(), mousePos, thing:getCount())
		end

		return started
	end

	function map:onDragMove(mousePos, mouseMoved)
		follow(mousePos)

		return oldFunctions.mapDragMove(self, mousePos, mouseMoved)
	end

	function map:onDragLeave(droppedWidget, mousePos)
		dropHeld()

		return oldFunctions.mapDragLeave(self, droppedWidget, mousePos)
	end

	-- the bag key takes things too: into the backpack on the back
	function overlay.bag:onDrop(dragged)
		local thing = dragged and dragged.currentDragThing

		if not thing or dragged.fromSlot or not thing:isItem() then
			return false
		end

		return dropOn(thing, { x = 65535, y = InventorySlotBack, z = 0 })
	end
end

function dropHeld()
	lightKey(nil)

	if held then
		local forSlot = held.forSlot

		held:destroy()

		held = nil

		-- the slots leave the bag again
		if forSlot and overlay then
			showOpen()
		end
	end
end

function greet(npc)
	local player = g_game.getLocalPlayer()
	local from, to = player:getPosition(), npc:getPosition()

	if not from or not to then
		return
	end

	if math.max(math.abs(from.x - to.x), math.abs(from.y - to.y)) > 3 then
		player:autoWalk({ x = to.x + (from.x > to.x and 1 or from.x < to.x and -1 or 0), y = to.y + (from.y > to.y and 1 or from.y < to.y and -1 or 0), z = to.z })

		return
	end

	g_game.talk("hi")
end

-- ------------------------------------------------------------------ targets

local function healthColor(percent)
	return percent > 60 and "#30b030" or percent > 30 and "#d0b030" or "#d03030"
end

function showHealth(track, percent)
	track.health:setWidth(math.max(1, math.floor((track:getWidth() - 2) * percent / 100)))
	track.health:setBackgroundColor(healthColor(percent))
end

-- a new picture only when it is another creature
function showCreature(box, creature)
	local id = creature and creature:getId()

	if box.id ~= id then
		box.id = id

		if creature then
			box:setOutfit(creature:getOutfit())
		end
	end

	box:setVisible(creature ~= nil)
end

local function nearestMonsters()
	local player = g_game.getLocalPlayer()
	local position = player and player:getPosition()

	if not position then
		return {}
	end

	local found = {}

	for _, creature in ipairs(g_map.getSpectators(position, false)) do
		if creature:isMonster() and creature:getHealthPercent() > 0 and creature:canBeSeen() then
			local at = creature:getPosition()
			-- one that just left the map can still be in the list, without a position
			local distance = at and math.max(math.abs(at.x - position.x), math.abs(at.y - position.y))

			if distance and distance <= 9 then
				table.insert(found, { creature = creature, distance = distance, id = creature:getId() })
			end
		end
	end

	table.sort(found, function (a, b)
		return a.distance < b.distance or a.distance == b.distance and a.id < b.id
	end)

	return found
end

function updateTargets()
	if not overlay or not overlay:isVisible() then
		return
	end

	local target = g_game.getAttackingCreature()
	local found = nearestMonsters()

	overlay.attack:setOn(target ~= nil)
	overlay.attack:setOpacity(target and 1 or OPACITY[choice("phoneOpacity")] * (#found > 0 and 1 or 0.7))

	-- the key shows who is under attack, or who a tap would attack
	local next = target or found[1] and found[1].creature
	local attack = overlay.attack

	showCreature(attack.creature, next)
	attack.track:setVisible(next ~= nil)
	attack.icon:setOn(next ~= nil)
	attack.icon:setMarginTop(next and 3 or math.floor((attack:getHeight() - 30) / 2))
	attack.icon:setMarginRight(next and 3 or math.floor((attack:getWidth() - 30) / 2))

	if next then
		showHealth(attack.track, next:getHealthPercent())
	end

	if not overlay.targets:isVisible() then
		return
	end

	-- the creature under attack always has a place
	for index = targetRows + 1, #found do
		if found[index].creature == target then
			found[targetRows] = found[index]
		end
	end

	for index = 1, TARGETS do
		local row = targets[index]

		if not row then
			row = g_ui.createWidget("PhoneTarget", overlay.targets)
			targets[index] = row

			row:setMarginTop(index == 1 and 0 or 2)

			function row.onClick()
				if row.creature == g_game.getAttackingCreature() then
					g_game.cancelAttack()
				elseif row.creature then
					g_game.attack(row.creature)
				end
			end
		end

		local entry = index <= targetRows and found[index] or nil

		row:setVisible(entry ~= nil)

		row.creature = entry and entry.creature

		if entry then
			local percent = entry.creature:getHealthPercent()

			row.name:setText(entry.creature:getName())
			showCreature(row.creatureBox, entry.creature)
			showHealth(row.track, percent)
			row:setOn(entry.creature == target)
		end
	end
end

-- Each tap goes on to the nearest monster that did not have its turn yet. Monsters
-- walk, so "the next one in the list" would jump between the same two.
local turns = {}

function attackNext(previous)
	local found = nearestMonsters()
	local target = g_game.getAttackingCreature()

	if target then
		table.removevalue(turns, target:getId())
		table.insert(turns, target:getId())
	end

	if previous then
		-- back to the one before
		for index = #turns - (target and 1 or 0), 1, -1 do
			for _, entry in ipairs(found) do
				if entry.id == turns[index] and entry.creature ~= target then
					table.remove(turns)
					g_game.attack(entry.creature)

					return
				end
			end
		end
	end

	local oldest = nil

	for _, entry in ipairs(found) do
		if entry.creature ~= target then
			local turn = table.find(turns, entry.id) or 0

			if not oldest or turn < oldest.turn then
				oldest = { creature = entry.creature, turn = turn }
			end
		end
	end

	if oldest then
		g_game.attack(oldest.creature)
	end

	while #turns > 30 do
		table.remove(turns, 1)
	end
end

-- ------------------------------------------------------------------ health, map, chat lines

local function setBar(bar, value, maximum, text)
	local part = maximum > 0 and math.min(1, value / maximum) or 0

	bar.fill:setWidth(math.floor((bar:getWidth() - 2) * part))
	bar.value:setText(text)
end

function updateStatus()
	local player = g_game.getLocalPlayer()

	if not overlay or not player then
		return
	end

	local status = overlay.status

	status.level:setText(player:getLevel())
	setBar(status.health, player:getHealth(), player:getMaxHealth(), player:getHealth() .. " / " .. player:getMaxHealth())
	setBar(status.mana, player:getMana(), player:getMaxMana(), player:getMana() .. " / " .. player:getMaxMana())
	setBar(status.experience, player:getLevelPercent(), 100, "")
end

function updateMap(player)
	local position = player and player:getPosition()

	if overlay and position and player:isLocalPlayer() then
		overlay.map:setCameraPosition(position)
		overlay.map:setCrossPosition(position)
	end
end

local function addLine(text, color)
	table.insert(lines, { text = text, color = color, time = g_clock.millis() })

	while #lines > LINES do
		table.remove(lines, 1)
	end

	lines.changed = true
end

function onTalk(name, level, mode, message)
	if mode == MessageModes.MonsterSay or mode == MessageModes.MonsterYell then
		return
	end

	message = message:gsub("%[/?color[^%]]*%]", "") -- the console draws these colours

	addLine((name ~= "" and name .. ": " or "") .. message, (mode == MessageModes.NpcFrom or mode == MessageModes.NpcFromStartBlock) and "#5ff7f7" or "#ffff60")
end

function onTextMessage(mode, text)
	if mode == MessageModes.Loot then
		addLine(text, "#ffffff")
	end
end

function updateLines()
	while lines[1] and lines[1].time + LINE_TIME < g_clock.millis() do
		table.remove(lines, 1)

		lines.changed = true
	end

	if not lines.changed then
		return
	end

	lines.changed = false

	overlay.lines:destroyChildren()

	local below = nil

	for index = #lines, 1, -1 do
		local label = g_ui.createWidget("PhoneChatLine", overlay.lines)

		label:addAnchor(AnchorLeft, "parent", AnchorLeft)
		label:addAnchor(AnchorRight, "parent", AnchorRight)

		if below then
			label:addAnchor(AnchorBottom, below, AnchorTop)
		else
			label:addAnchor(AnchorBottom, "parent", AnchorBottom)
			label:setMarginBottom(18) -- above the white status line
		end

		label:setId("line" .. index)
		label:setColor(lines[index].color)
		label:setText(lines[index].text)

		below = "line" .. index
	end
end

-- ------------------------------------------------------------------ menu

-- name, module, function, picture. A module that is not in the client is left out.
local MENU = {
	{ "Outfit", "client_mobile", "openOutfit", me = true },
	{ "My Screen", "client_mobile", "openScreen", "/images/topbuttons/options" },
	{ "Loot Bags", "client_mobile", "openLootBags", "/images/game/mobile/phone_bag", whole = true },
	{ "Skills", "game_skills", "toggle", "/modules/game_sidebuttons/buttons/skills", panel = true },
	{ "Battle", "game_battle", "toggle", "/modules/game_sidebuttons/buttons/battle", panel = true },
	{ "Friends", "game_viplist", "toggle", "/modules/game_sidebuttons/buttons/vip_list", panel = true },
	{ "Hunt Stats", "game_huntanalyzer", "toggle", "/modules/game_sidebuttons/buttons/analyzers", panel = true },
	{ "Quests", "game_questlog", "toggle", "/modules/game_sidebuttons/buttons/questlog" },
	{ "Spells", "game_spelllist", "toggle", "/images/topbuttons/spelllist" },
	{ "Bestiary", "game_ciclopedia", "toggle", "/modules/game_sidebuttons/buttons/ciclopedia" },
	{ "Master Bao", "game_bao", "toggle", "/modules/game_sidebuttons/buttons/bao_grey" },
	{ "Proficiency", "game_proficiency", "toggle", "/modules/game_sidebuttons/buttons/proficiency" },
	{ "Achievements", "game_achievements", "toggle", "/modules/game_sidebuttons/buttons/achievements" },
	{ "Order", "game_orderdie", "toggle", "/modules/game_sidebuttons/buttons/loyalty" },
	{ "Guild", "game_guild", "toggle", "/modules/game_sidebuttons/buttons/guild" },
	{ "Houses", "game_houses", "toggle", "/modules/game_sidebuttons/buttons/house" },
	{ "Live", "game_cast", "toggle", "/modules/game_sidebuttons/buttons/live" },
	{ "Store", "game_store", "toggle", "/images/store/icon-tibiastore", whole = true },
	{ "Item Bazaar", "game_bazaar", "toggle", "/images/store/icon-itembazaar", whole = true },
	{ "Char Bazaar", "game_characterbazaar", "toggle", "/images/store/icon-characterbazaar", whole = true },
	{ "Report a Bug", "game_bugreport", "toggle", "/modules/game_sidebuttons/buttons/bug" },
	{ "Light Mode", "client_mobile", "toggleLight", "/images/topbuttons/particles", state = function () return light and "On" end },
	{ "Speed", "client_mobile", "toggleSpeed", "/images/topbuttons/analyzers" },
	{ "Options", "client_options", "toggle", "/images/topbuttons/options" },
	{ "Log Out", "game_interface", "tryLogout", "/images/topbuttons/logout" }
}

-- The lights of the computer's side buttons (game_sidebuttons.setHint), here on the menu's
-- tiles, and on the Menu key while the menu is closed.
local HINTS = { game_bao = "baoButton", game_orderdie = "loyaltyButton" }

local function lamp(widget, lit)
	local light = widget:getChildById("hint")

	if lit and not light then
		light = g_ui.createWidget("PhoneLight", widget)

		light:setId("hint")
	end

	if light then
		light:setVisible(lit)
	end
end

function showHints()
	local side = modules.game_sidebuttons

	if not overlay or not side or not side.hasHint then
		return
	end

	local any = false

	for _, id in pairs(HINTS) do
		any = any or side.hasHint(id)
	end

	lamp(overlay.menu, any and not overlay.menu:isOn())

	for _, tile in ipairs(overlay.sheet.tiles:getChildren()) do
		lamp(tile, HINTS[tile.module] ~= nil and side.hasHint(HINTS[tile.module]))
	end
end

function menuEntries()
	local entries = {}

	for _, entry in ipairs(MENU) do
		local module = modules[entry[2]]

		if module and module[entry[3]] then
			table.insert(entries, entry)
		end
	end

	return entries
end

function fillMenu()
	local tiles = overlay.sheet.tiles

	if tiles:getChildCount() > 0 then
		dressTile()

		return
	end

	for _, entry in ipairs(menuEntries()) do
		local tile = g_ui.createWidget("PhoneTile", tiles)

		local state = entry.state and entry.state()

		tile.name:setText(entry[1] .. (state and ": " .. state or ""))

		if entry.me then
			overlay.sheet.me = g_ui.createWidget("PhoneTileCreature", tile)
		else
			tile.icon:setImageSource(entry[4])
		end

		if not entry.whole and not entry.me then
			tile.icon:setImageClip({ x = 0, y = 0, width = 20, height = 20 })
		end

		tile.module = entry[2]

		function tile.onClick()
			-- these live in the side panels of a computer
			open = entry.panel and "panel" or nil

			showOpen()
			modules[entry[2]][entry[3]]()

			if entry[2] == "game_skills" then
				stretchSkills()
			end
		end
	end

	dressTile()
end

-- A finger can't scroll the Skills window, so it takes the room that is left below it.
-- At its usual height the Food row is hidden.
function stretchSkills()
	local window = modules.game_skills.skillsWindow

	if not window:isVisible() then
		return
	end

	local panel = window:getParent()
	local room = panel:getHeight() - panel:getPaddingTop() - panel:getPaddingBottom()

	for _, other in ipairs(panel:getChildren()) do
		if other ~= window and other:isVisible() then
			room = room - other:getHeight()
		end
	end

	local height = math.min(room, window:getMaximumHeight())

	if height > window:getHeight() then
		window:setHeight(height)
	end
end

-- the server answers with the outfit window (game_outfit)
function openOutfit()
	g_game.requestOutfit()
end

-- the Outfit tile shows what you wear now
function dressTile()
	local player = g_game.getLocalPlayer()

	if player and overlay.sheet.me then
		local look = player:getOutfit()

		look.mount = 0

		overlay.sheet.me:setOutfit(look)
	end

	showHints()
end

-- ------------------------------------------------------------------ my screen

function showSheet(name)
	open = name

	showOpen()
end

function openScreen()
	open = "screen"

	fillScreen()
	showOpen()
end

local function row(name, value, onClick)
	local line = g_ui.createWidget("PhoneOption", overlay.screen.rows)

	line.name:setText(tr(name))
	line.value:setText(tr(value))

	line.onClick = onClick
end

-- a tap goes to the next value, and the screen behind changes at once
function fillScreen()
	overlay.screen.rows:destroyChildren()

	row("Move and resize", "Edit", startEditing)
	row("Loot bags", "Choose", function () addEvent(openLootBags) end)

	for _, option in ipairs(OPTIONS) do
		local name = option[1]

		row(option[2], option[3][choice(name)], function ()
			keep(name, choice(name) % #option[3] + 1)
			addEvent(function ()
				fillScreen()
				layout()
			end)
		end)
	end

	row("Everything", "Reset", function ()
		for _, option in ipairs(OPTIONS) do
			g_settings.set(option[1], option[4])
		end

		resetPlaces()
		keep("phoneGear", 2)
		addEvent(function ()
			fillScreen()
			layout()
		end)
	end)
end
