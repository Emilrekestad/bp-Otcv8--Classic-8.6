-- A window that is much larger than the phone is shown whole, but its text gets
-- very small. A key in the corner makes it as large as the rest of the game; then
-- a finger moves the window about. The page (web/shell.html) keeps such a finger
-- from the game: a tap still is a tap, and after a short hold a drag is a drag.
local SMALL = 0.75 -- of the normal size: below this the key comes
local KEY = 44
local EDGE = 6

local key, event, window = nil
local zoomed = false

local function between(value, low, high)
	return math.max(low, math.min(value, high))
end

local function follow()
	if not zoomed or not window or window:isDestroyed() then
		return
	end

	local root = g_ui.getRootWidget()
	local scale = zoomScale()
	local x = window:getX() + webCall("panX", 0) / scale
	local y = window:getY() + webCall("panY", 0) / scale

	-- room at the bottom, so that the key never stays on the window's own keys
	local width, height = root:getWidth() - window:getWidth(), root:getHeight() - window:getHeight()

	x = width > 0 and width / 2 or between(x, width - EDGE, EDGE)
	y = height > 0 and height / 2 or between(y, height - KEY - 2 * EDGE, EDGE)
	x, y = math.floor(x), math.floor(y)

	if x ~= window:getX() or y ~= window:getY() then
		window:breakAnchors()
		window:setPosition({ x = x, y = y })
	end
end

local function setZoom(on)
	if zoomed == on then
		return
	end

	zoomed = on

	webCall("zoom", on and 1 or 0)
	removeEvent(event)

	event = on and cycleEvent(follow, 16) or nil

	if not on and window and not window:isDestroyed() then
		window:centerIn("parent")
	end
end

-- Called all the time. `largest` is the open window that needs the most room, `fit`
-- the size at which it fits and `normal` the size of everything else.
function watchZoom(largest, fit, normal)
	if not webCall then
		return fit
	end

	if largest ~= window then
		setZoom(false)

		window = largest
	end

	if not zoomed and fit >= normal * SMALL then
		if key then
			key:hide()
		end

		return fit
	end

	if not key then
		key = g_ui.createWidget("PhoneButton", g_ui.getRootWidget())
		key.onClick = function ()
			setZoom(not zoomed)
			watchScreen()
		end
	end

	-- as large under the finger as always
	local size = math.floor(KEY * (zoomed and 1 or normal / fit))

	key.icon:setImageSource("/images/topbuttons/" .. (zoomed and "zoomout" or "zoomin"))
	key.icon:setSize({ width = math.floor(size * 0.55), height = math.floor(size * 0.55) })
	key:setSize({ width = size, height = size })
	key:breakAnchors()
	key:setPosition({ x = phoneInset(0) + EDGE, y = g_ui.getRootWidget():getHeight() - phoneInset(3) - size - EDGE })
	key:show()
	key:raise()

	return zoomed and normal or fit
end

function zoomTerminate()
	setZoom(false)

	if key then
		key:destroy()
	end

	key, window = nil
end
