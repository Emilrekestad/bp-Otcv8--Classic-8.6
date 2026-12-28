BUY = 1
SELL = 2
CURRENCY = '$'
CURRENCY_DECIMAL = false
WEIGHT_UNIT = 'oz'
LAST_INVENTORY = 10


npcWindow = nil
itemsPanel = nil
radioTabs = nil
radioItems = nil
searchText = nil
clearSearch = nil
nothingFound = nil
setupPanel = nil
quantity = nil
quantityScroll = nil
priceLabel = nil

currancyIDitem = nil
moneyLabel = nil
tradeButton = nil
buyTab = nil
sellTab = nil
initialized = false

showWeight = true
buyOptions = nil
buyWithBackpack = nil
ignoreEquipped = nil
showAllItems = nil
playerFreeCapacity = 0
playerMoney = 0
tradeItems = {}
playerItems = {}
selectedItem = nil

cancelNextRelease = nil

function init()
  npcWindow = g_ui.loadUI('npctrade', modules.game_interface.getRightPanel())
  npcWindow:setVisible(false)
  npcWindow:setup()
  if npcWindow:isResizeable() and npcWindow:getHeight() < npcWindow:getMinimumHeight() then
    npcWindow:setHeight(npcWindow:getMinimumHeight())
  end

  itemsPanel = npcWindow:recursiveGetChildById('itemsPanel')
  searchText = npcWindow:recursiveGetChildById('searchText')
  searchText.onKeyDown = onSearchKeyDown
  searchText.onKeyPress = onSearchKeyPress
  -- A key held down does not reach the field until its repeat begins, but it reaches the
  -- game, where the repeat for walking is short. The window stops it on the way.
  npcWindow:setAutoRepeatDelay(0)
  npcWindow.onKeyPress = onSearchKeyPress
  clearSearch = npcWindow:recursiveGetChildById('clearSearch')
  nothingFound = npcWindow:recursiveGetChildById('nothingFound')
  setupPanel = npcWindow:recursiveGetChildById('setupPanel')
  quantityScroll = setupPanel:getChildById('quantityScroll')
  priceLabel = setupPanel:getChildById('price')
  moneyLabel = setupPanel:getChildById('money')
  tradeButton = npcWindow:recursiveGetChildById('tradeButton')

  
  currancyIDitem = npcWindow:recursiveGetChildById('currancyIDitem')

  
  buyOptions = npcWindow:recursiveGetChildById('buyOptions')
  buyWithBackpack = npcWindow:recursiveGetChildById('buyWithBackpack')
  ignoreEquipped = npcWindow:recursiveGetChildById('ignoreEquipped')
  showAllItems = npcWindow:recursiveGetChildById('showAllItems')
  buyTab = npcWindow:recursiveGetChildById('buyTab')
  sellTab = npcWindow:recursiveGetChildById('sellTab')

  radioTabs = UIRadioGroup.create()
  radioTabs:addWidget(buyTab)
  radioTabs:addWidget(sellTab)
  radioTabs:selectWidget(sellTab)
  radioTabs.onSelectionChange = onTradeTypeChange

  cancelNextRelease = false

  if g_game.isOnline() then
    playerFreeCapacity = g_game.getLocalPlayer():getFreeCapacity()
  end

  connect(g_game, { onGameEnd = hide,
                    onOpenNpcTrade = onOpenNpcTrade,
                    onCloseNpcTrade = onCloseNpcTrade,
                    onPlayerGoods = onPlayerGoods } )

  connect(LocalPlayer, { onFreeCapacityChange = onFreeCapacityChange,
                         onInventoryChange = onInventoryChange } )

  connect(g_ui, { onMousePress = onAnyMousePress })

  initialized = true
end

function terminate()
  initialized = false
  leaveSearch()
  npcWindow:destroy()

  disconnect(g_ui, { onMousePress = onAnyMousePress })
  disconnect(g_game, {  onGameEnd = hide,
                        onOpenNpcTrade = onOpenNpcTrade,
                        onCloseNpcTrade = onCloseNpcTrade,
                        onPlayerGoods = onPlayerGoods } )

  disconnect(LocalPlayer, { onFreeCapacityChange = onFreeCapacityChange,
                            onInventoryChange = onInventoryChange } )
end



-- The search field and the keyboard. Keys only travel down a chain of focused widgets,
-- and the side panels with everything in them are not focusable, so that the chat keeps
-- the keyboard. A click in the search field therefore opens that chain up to the game's
-- root, and it is closed again by a click anywhere else, Enter, Escape or the end of the
-- trade: the widget that had the keyboard before (the chat) gets it back.
local searchChain = nil
local keysBefore = nil

function enterSearch()
  if searchChain then return end
  local root = modules.game_interface.getRootPanel()
  searchChain = {}
  keysBefore = root:getFocusedChild()
  local widget = searchText
  while widget and widget ~= root do
    if not widget:isFocusable() then
      widget:setFocusable(true)
      table.insert(searchChain, widget)
    end
    widget:focus()
    widget = widget:getParent()
  end
  root:focus()
end

function leaveSearch()
  if not searchChain then return end
  local chain, before = searchChain, keysBefore
  searchChain, keysBefore = nil, nil
  for _, widget in ipairs(chain) do
    if not widget:isDestroyed() then
      widget:setFocusable(false)
    end
  end
  if before and not before:isDestroyed() then
    before:focus()
  end
end

-- Runs before the click reaches the widget under the mouse.
function onAnyMousePress(mousePos)
  if not npcWindow:isExplicitlyVisible() then return end
  local widget = g_ui.getRootWidget():recursiveGetChildByPos(mousePos, false)
  if widget == searchText then
    enterSearch()
  elseif widget ~= clearSearch then
    leaveSearch()
  end
end

-- What a letter does elsewhere in the game (walking with WASD, hotkeys on the numbers)
-- must not happen while a word is being written. F keys and the like still work.
local function writes(keyCode, keyboardModifiers)
  return keyCode >= KeySpace and keyCode <= KeyTilde and
    (keyboardModifiers == KeyboardNoModifier or keyboardModifiers == KeyboardShiftModifier)
end

function onSearchKeyDown(widget, keyCode, keyboardModifiers)
  if keyCode == KeyEscape then
    -- First the word, then the keyboard.
    if searchText:getText() ~= '' then
      searchText:clearText()
    else
      leaveSearch()
    end
    return true
  elseif keyCode == KeyEnter then
    selectFirstFound()
    leaveSearch()
    return true
  end
  return writes(keyCode, keyboardModifiers)
end

function onSearchKeyPress(widget, keyCode, keyboardModifiers)
  return writes(keyCode, keyboardModifiers)
end

function onClearSearch()
  searchText:clearText()
  enterSearch()
end

-- Every word of the search must be in the name, in any order: "sword fire" finds
-- Fire Sword. The words are taken as they are written, also "(" and "-".
local function matches(name, words)
  name = name:lower()
  for _, word in ipairs(words) do
    if not name:find(word, 1, true) then
      return false
    end
  end
  return true
end

-- Enter picks the first item found, unless one is picked already.
function selectFirstFound()
  if selectedItem or searchText:getText() == '' then return end
  for _, itemBox in ipairs(itemsPanel:getChildren()) do
    if itemBox:isExplicitlyVisible() and itemBox:isEnabled() then
      radioItems:selectWidget(itemBox)
      return
    end
  end
end

-- Room for the trade: in a low game window the equipment leaves none, so the trade
-- opens in the side panel with the most room. Where no panel has enough, the windows
-- beside it are folded, last one first, until the goods can be seen. Both are put
-- back when the trade closes.
local ROOM_WANTED = 340
local folded = {}
local home, away

local function roomIn(panel)
  local room = panel:getHeight() - panel:getPaddingTop() - panel:getPaddingBottom()
  for _, child in ipairs(panel:getChildren()) do
    if child ~= npcWindow and child:isExplicitlyVisible() then
      room = room - child:getHeight()
    end
  end
  return room
end

local function canFold(child)
  return child ~= npcWindow and child:isExplicitlyVisible() and child.minimize and not child:isOn()
    and child:isResizeable() and child:getMinimumHeight() > 0
end

-- The room there would be with every window folded to its title.
local TITLE_HEIGHT = 24
local function roomFolded(panel)
  local room = roomIn(panel)
  for _, child in ipairs(panel:getChildren()) do
    if canFold(child) then
      room = room + math.max(0, child:getHeight() - TITLE_HEIGHT)
    end
  end
  return room
end

local function bestPanel(current, measure)
  local best, most = current, measure(current)
  local root = modules.game_interface.getRootPanel()
  for _, id in ipairs({ 'gameRightPanels', 'gameLeftPanels' }) do
    local panels = root:getChildById(id)
    for _, panel in ipairs(panels and panels:isVisible() and panels:getChildren() or {}) do
      if panel:getClassName() == 'UIMiniWindowContainer' and panel:isVisible() and measure(panel) > most then
        best, most = panel, measure(panel)
      end
    end
  end
  return best, most
end

local function makeRoom()
  local parent = npcWindow:getParent()
  if npcWindow:isExplicitlyVisible() or npcWindow:isOn() then return end
  if not parent or parent:getClassName() ~= 'UIMiniWindowContainer' then return end

  if roomIn(parent) < ROOM_WANTED then
    -- A panel with room as it is comes first, then the one that has most when folded.
    local panel, room = bestPanel(parent, roomIn)
    if room < ROOM_WANTED then
      panel = bestPanel(parent, roomFolded)
    end
    if panel ~= parent then
      home, away = parent, panel
      npcWindow:setParent(panel, true)
      parent = panel
    end
  end

  local children = parent:getChildren()
  local room = roomIn(parent)
  for i = #children, 1, -1 do
    if room >= ROOM_WANTED then break end
    local child = children[i]
    if canFold(child) then
      local before = child:getHeight()
      child:minimize(true)
      room = room + before - child:getHeight()
      table.insert(folded, child)
    end
  end

  npcWindow:setHeight(math.max(npcWindow:getMinimumHeight(), math.min(430, room)))
end

local function giveRoomBack()
  local windows = folded
  folded = {}
  for _, window in ipairs(windows) do
    if not window:isDestroyed() and window:isOn() then
      window:maximize(true)
    end
  end

  -- Only when the player has not moved the trade somewhere else in the meantime.
  if home and not home:isDestroyed() and home:getParent() and npcWindow:getParent() == away then
    npcWindow:setParent(home, true)
  end
  home, away = nil, nil
end

function show()
  if g_game.isOnline() then
    makeRoom()

    if #tradeItems[BUY] > 0 then
      radioTabs:selectWidget(buyTab)
    else
      radioTabs:selectWidget(sellTab)
    end

    npcWindow:show()
    npcWindow:raise()
    npcWindow:focus()
  end
end

function hide()

  leaveSearch()
  npcWindow:hide()
  giveRoomBack()

  local layout = itemsPanel:getLayout()
  layout:disableUpdates()

  clearSelectedItem()

  searchText:clearText()
  setupPanel:disable()
  itemsPanel:destroyChildren()

  if radioItems then
    radioItems:destroy()
    radioItems = nil
  end

  layout:enableUpdates()
  layout:update()  
end



function onItemBoxChecked(widget)
  if widget:isChecked() then
    local item = widget.item
    selectedItem = item
    refreshItem(item)
    tradeButton:enable()

    -- Selling starts at one; the player drags to the amount to sell.
    if getCurrentTradeType() == SELL then
      quantityScroll:setValue(1)
    end
  end
end

function onQuantityValueChange(quantity)
  if selectedItem then
    priceLabel:setText(formatCurrency(getItemPrice(selectedItem)))
  end
end

function onTradeTypeChange(radioTabs, selected, deselected)
  tradeButton:setText(selected:getText())
  selected:setOn(true)
  deselected:setOn(false)

  local currentTradeType = getCurrentTradeType()
  buyWithBackpack:setVisible(currentTradeType == BUY)
  ignoreEquipped:setVisible(currentTradeType == SELL)
  showAllItems:setVisible(currentTradeType == SELL)
  -- Buying has one option, selling has two: size the box to what it holds.
  buyOptions:setHeight(currentTradeType == BUY and 20 or 35)
  
  refreshTradeItems()
  refreshPlayerGoods()
end

function onTradeClick()
  if getCurrentTradeType() == BUY then
    g_game.buyItem(selectedItem.ptr, quantityScroll:getValue(), false, buyWithBackpack:isChecked())
  else
    local amount = quantityScroll:getValue()
    -- Worn items are only sold when the bags do not hold enough.
    local keepWorn = ignoreEquipped:isChecked() or amount <= getCarriedQuantity(selectedItem.ptr)
    g_game.sellItem(selectedItem.ptr, amount, keepWorn)
    -- Back to one, so a second click does not sell the same amount again.
    quantityScroll:setValue(1)
  end
end

function onSearchTextChange()
  if not initialized then return end
  refreshPlayerGoods()
  -- What was found is at the top, wherever the list stood.
  npcWindow:recursiveGetChildById('itemsPanelListScrollBar'):setValue(0)
end

function itemPopup(self, mousePosition, mouseButton)
  if cancelNextRelease then
    cancelNextRelease = false
    return false
  end

  if mouseButton == MouseRightButton then
    local menu = g_ui.createWidget('PopupMenu')
    menu:setGameMenu(true)
    menu:addOption(tr('Look'), function() return g_game.inspectNpcTrade(self:getItem()) end)
    menu:display(mousePosition)
    return true
  elseif ((g_mouse.isPressed(MouseLeftButton) and mouseButton == MouseRightButton)
    or (g_mouse.isPressed(MouseRightButton) and mouseButton == MouseLeftButton)) then
    cancelNextRelease = true
    g_game.inspectNpcTrade(self:getItem())
    return true
  end
  return false
end

function onBuyWithBackpackChange()
  if selectedItem then
    refreshItem(selectedItem)
  end
end

function onIgnoreEquippedChange()
  refreshPlayerGoods()
end

function onShowAllItemsChange()
  refreshPlayerGoods()
end

function setCurrency(currency, decimal)
  CURRENCY = currency
  CURRENCY_DECIMAL = decimal
end

function setShowWeight(state)
  showWeight = state
end

function ItemShowCoin()
  currancyIDitem:setItemId(3031)
  currancyIDitem:setItemCount(100)
  
end

function clearSelectedItem()
  -- First: the amount goes to 0 below, and that writes a price for what is selected.
  local wasSelected = selectedItem
  selectedItem = nil
  if wasSelected and radioItems then
    radioItems:selectWidget(nil)
  end
  priceLabel:clearText()
  tradeButton:disable()
  quantityScroll:setMinimum(0)
  quantityScroll:setMaximum(0)
  setupPanel:disable()
end

function getCurrentTradeType()
  if tradeButton:getText() == tr('Buy') then
    return BUY
  else
    return SELL
  end
end

function getItemPrice(item, single)
  local amount = 1
  local single = single or false
  if not single then
    amount = quantityScroll:getValue()
  end
  if getCurrentTradeType() == BUY then
    if buyWithBackpack:isChecked() then
      if item.ptr:isStackable() then
          return item.price*amount + 20
      else
        return item.price*amount + math.ceil(amount/20)*20
      end
    end
  end
  return item.price*amount
end

-- How many the player holds in containers, not counting what is worn.
function getCarriedQuantity(item)
  if not item or not playerItems[item:getId()] then return 0 end
  local worn = 0
  local localPlayer = g_game.getLocalPlayer()
  for i=1,LAST_INVENTORY do
    local inventoryItem = localPlayer:getInventoryItem(i)
    if inventoryItem and inventoryItem:getId() == item:getId() then
      worn = worn + inventoryItem:getCount()
    end
  end
  return playerItems[item:getId()] - worn
end

function getSellQuantity(item)
  if not item or not playerItems[item:getId()] then return 0 end
  if ignoreEquipped:isChecked() then
    return getCarriedQuantity(item)
  end
  return playerItems[item:getId()]
end

function canTradeItem(item)
  if getCurrentTradeType() == BUY then
    return playerFreeCapacity >= item.weight and playerMoney >= getItemPrice(item, true)
  else
    return getSellQuantity(item.ptr) > 0
  end
end

function refreshItem(item)
  priceLabel:setText(formatCurrency(getItemPrice(item)))

  if getCurrentTradeType() == BUY then
    local capacityMaxCount = math.floor(playerFreeCapacity / item.weight)
    local priceMaxCount = math.floor(playerMoney / getItemPrice(item, true))
    local finalCount = math.max(0, math.min(getMaxAmount(), math.min(priceMaxCount, capacityMaxCount)))
    quantityScroll:setMinimum(1)
    quantityScroll:setMaximum(finalCount)
  else
    quantityScroll:setMinimum(1)
    quantityScroll:setMaximum(math.max(0, math.min(getMaxAmount(), getSellQuantity(item.ptr))))
  end

  setupPanel:enable()
end

-- A name too long for the list ends with "...", the tooltip carries the full one.
local function shortName(itemBox, name)
  local room = itemsPanel:getWidth() - itemBox:getTextOffset().x - 2
  itemBox:setText(name)
  if room <= 0 then return name end
  local text = name
  while #text > 1 and itemBox:getTextSize().width > room do
    text = text:sub(1, -2)
    itemBox:setText(text:trim() .. '...')
  end
  return itemBox:getText()
end

function refreshTradeItems()
  local layout = itemsPanel:getLayout()
  layout:disableUpdates()
  ItemShowCoin()
  clearSelectedItem()

  setupPanel:disable()
  itemsPanel:destroyChildren()

  if radioItems then
    radioItems:destroy()
  end
  radioItems = UIRadioGroup.create()

  local currentTradeItems = tradeItems[getCurrentTradeType()]
  for key,item in pairs(currentTradeItems) do
    local itemBox = g_ui.createWidget('NPCItemBox', itemsPanel)
    itemBox.item = item

    local text = ''
    local price = formatCurrency(item.price)
    local name = item.name
    text = text .. shortName(itemBox, name)
    if showWeight then
      local weight = string.format('%.2f', item.weight) .. ' ' .. WEIGHT_UNIT
      text = text .. '\n' .. price .. ', '.. weight
    end
    itemBox:setText(text)
    itemBox:setTooltip(name)
    local itemWidget = itemBox:getChildById('item')
    itemWidget:setItem(item.ptr)
    ItemsDatabase.setTier(itemWidget, item.ptr)
    -- The whole row answers a right click, not only the picture.
    itemBox.onMouseRelease = function(_, mousePosition, mouseButton)
      return itemPopup(itemWidget, mousePosition, mouseButton)
    end
    radioItems:addWidget(itemBox)
  end

  layout:enableUpdates()
  layout:update()
end



function refreshPlayerGoods()
  if not initialized then return end

  moneyLabel:setText(formatCurrency(playerMoney))

  local currentTradeType = getCurrentTradeType()
  local words = {}
  for word in searchText:getText():lower():gmatch('%S+') do table.insert(words, word) end
  local found = 0
  local foundSelectedItem = false

  local items = itemsPanel:getChildCount()
  for i=1,items do
    local itemWidget = itemsPanel:getChildByIndex(i)
    local item = itemWidget.item

    local canTrade = canTradeItem(item)
    itemWidget:setOn(canTrade)
    itemWidget:setEnabled(canTrade)
    local icon = itemWidget:getChildById('item')
    if icon then icon:setOpacity(canTrade and 1 or 0.35) end

    local showAllItemsCondition = (currentTradeType == BUY) or (not showAllItems:isChecked()) or canTrade
    local visible = matches(item.name, words) and showAllItemsCondition
    itemWidget:setVisible(visible)
    if visible then found = found + 1 end

    if selectedItem == item and itemWidget:isEnabled() and itemWidget:isVisible() then
      foundSelectedItem = true
    end
  end

  clearSearch:setVisible(searchText:getText() ~= '')
  nothingFound:setText(found > 0 and '' or items > 0 and tr('Nothing found.') or
    currentTradeType == BUY and tr('Nothing for sale here.') or tr('Nothing to sell here.'))

  if not foundSelectedItem then
    clearSelectedItem()
  end

  if selectedItem then
    refreshItem(selectedItem)
  end
end

function onOpenNpcTrade(items)
  tradeItems[BUY] = {}
  tradeItems[SELL] = {}
  for key,item in pairs(items) do
    if item[4] > 0 then
      local newItem = {}
      newItem.ptr = item[1]
      newItem.name = item[2]
      newItem.weight = item[3] / 100
      newItem.price = item[4]
      table.insert(tradeItems[BUY], newItem)
    end
    
    if item[5] > 0 then
      local newItem = {}
      newItem.ptr = item[1]
      newItem.name = item[2]
      newItem.weight = item[3] / 100
      newItem.price = item[5]
      table.insert(tradeItems[SELL], newItem)
    end
  end

  searchText:clearText()
  refreshTradeItems()
  addEvent(show) -- player goods has not been parsed yet
end

function closeNpcTrade()
  g_game.closeNpcTrade()
  addEvent(hide)
end

function onCloseNpcTrade()
  addEvent(hide)
end

-- The window's X button. Without this the window hid but the server still
-- thought the trade was open.
function onMiniWindowClose()
  closeNpcTrade()
end

function onPlayerGoods(money, items)
  playerMoney = money

  playerItems = {}
  for key,item in pairs(items) do
    local id = item[1]:getId()
    if not playerItems[id] then
      playerItems[id] = item[2]
    else
      playerItems[id] = playerItems[id] + item[2]
    end
  end

  refreshPlayerGoods()
end

function onFreeCapacityChange(localPlayer, freeCapacity, oldFreeCapacity)
  playerFreeCapacity = freeCapacity

  if npcWindow:isVisible() then
    refreshPlayerGoods()
  end
end

function onInventoryChange(inventory, item, oldItem)
  refreshPlayerGoods()
end

function getTradeItemData(id, type)
  if table.empty(tradeItems[type]) then
    return false
  end

  if type then
    for key,item in pairs(tradeItems[type]) do
      if item.ptr and item.ptr:getId() == id then
        return item
      end
    end
  else
    for _,items in pairs(tradeItems) do
      for key,item in pairs(items) do
        if item.ptr and item.ptr:getId() == id then
          return item
        end
      end
    end
  end
  return false
end

function formatCurrency(amount)
  if CURRENCY_DECIMAL then
    return comma_value(string.format("%.02f", amount/100.0))
  else
    return comma_value(amount)
  end
end

function getMaxAmount()
  if getCurrentTradeType() == SELL and g_game.getFeature(GameDoubleShopSellAmount) then
    return 10000
  end
  return 100
end
