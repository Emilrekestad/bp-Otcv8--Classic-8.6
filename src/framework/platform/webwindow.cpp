#if defined(__EMSCRIPTEN__)

#include "webwindow.h"

#include <framework/core/clock.h>
#include <framework/core/eventdispatcher.h>
#include <framework/graphics/glutil.h>
#include <framework/graphics/image.h>

#include <emscripten.h>
#include <emscripten/html5.h>

extern WebWindow window;

WebWindow::WebWindow()
{
    m_minimumSize = Size(320, 240);
    m_size = Size(800, 600);

    static const std::pair<const char*, Fw::Key> keys[] = {
        {"Escape", Fw::KeyEscape}, {"Tab", Fw::KeyTab}, {"Backspace", Fw::KeyBackspace},
        {"Enter", Fw::KeyEnter}, {"NumpadEnter", Fw::KeyEnter}, {"Insert", Fw::KeyInsert},
        {"Delete", Fw::KeyDelete}, {"Pause", Fw::KeyPause}, {"PrintScreen", Fw::KeyPrintScreen},
        {"Home", Fw::KeyHome}, {"End", Fw::KeyEnd}, {"PageUp", Fw::KeyPageUp}, {"PageDown", Fw::KeyPageDown},
        {"ArrowUp", Fw::KeyUp}, {"ArrowDown", Fw::KeyDown}, {"ArrowLeft", Fw::KeyLeft}, {"ArrowRight", Fw::KeyRight},
        {"NumLock", Fw::KeyNumLock}, {"ScrollLock", Fw::KeyScrollLock}, {"CapsLock", Fw::KeyCapsLock},
        {"ControlLeft", Fw::KeyCtrl}, {"ControlRight", Fw::KeyCtrl},
        {"MetaLeft", Fw::KeyCtrl}, {"MetaRight", Fw::KeyCtrl}, // Cmd on a Mac is the client's Ctrl
        {"ShiftLeft", Fw::KeyShift}, {"ShiftRight", Fw::KeyShift}, {"AltLeft", Fw::KeyAlt}, {"AltRight", Fw::KeyAlt},
        {"Space", Fw::KeySpace}, {"Quote", Fw::KeyApostrophe}, {"Comma", Fw::KeyComma}, {"Minus", Fw::KeyMinus},
        {"Period", Fw::KeyPeriod}, {"Slash", Fw::KeySlash}, {"Semicolon", Fw::KeySemicolon}, {"Equal", Fw::KeyEqual},
        {"BracketLeft", Fw::KeyLeftBracket}, {"Backslash", Fw::KeyBackslash}, {"BracketRight", Fw::KeyRightBracket},
        {"Backquote", Fw::KeyGrave},
        {"NumpadAdd", Fw::KeyPlus}, {"NumpadSubtract", Fw::KeyMinus}, {"NumpadMultiply", Fw::KeyAsterisk},
        {"NumpadDivide", Fw::KeySlash}, {"NumpadDecimal", Fw::KeyPeriod},
    };
    for (const auto& key : keys)
        m_codeMap[key.first] = key.second;
    for (int i = 0; i < 26; ++i)
        m_codeMap[std::string("Key") + char('A' + i)] = (Fw::Key)(Fw::KeyA + i);
    for (int i = 0; i < 10; ++i) {
        m_codeMap["Digit" + std::to_string(i)] = (Fw::Key)(Fw::Key0 + i);
        m_codeMap["Numpad" + std::to_string(i)] = (Fw::Key)(Fw::KeyNumpad0 + i);
    }
    for (int i = 0; i < 12; ++i)
        m_codeMap["F" + std::to_string(i + 1)] = (Fw::Key)(i < 5 ? Fw::KeyF1 + i : Fw::KeyF6 + i - 5); // no key 133: F6 is 134
}

void WebWindow::init()
{
    EmscriptenWebGLContextAttributes attributes;
    emscripten_webgl_init_context_attributes(&attributes);
    attributes.alpha = false;
    attributes.depth = false;
    attributes.stencil = false;
    attributes.antialias = false;
    attributes.premultipliedAlpha = false;
    attributes.majorVersion = 2; // WebGL 2: repeating textures of any size
    attributes.minorVersion = 0;
    attributes.powerPreference = EM_WEBGL_POWER_PREFERENCE_HIGH_PERFORMANCE;

    EMSCRIPTEN_WEBGL_CONTEXT_HANDLE context = emscripten_webgl_create_context("#canvas", &attributes);
    if (context <= 0)
        g_logger.fatal("This browser does not support WebGL 2. Please update the browser and try again.");
    emscripten_webgl_make_context_current(context);

    m_created = true;
    m_focused = true;
    updateSize();
}

void WebWindow::terminate()
{
    m_visible = false;
}

void WebWindow::poll()
{
    updateSize();
    fireKeysPress();
    checkHold();
}

void WebWindow::updateSize()
{
    double cssWidth = 0, cssHeight = 0;
    emscripten_get_element_css_size("#canvas", &cssWidth, &cssHeight);
    const double scale = EM_ASM_DOUBLE({ return Module.renderScale || 1; });
    const Size size(std::max(1, (int)std::lround(cssWidth * scale)), std::max(1, (int)std::lround(cssHeight * scale)));
    if (size == m_size && m_visible)
        return;

    emscripten_set_canvas_element_size("#canvas", size.width(), size.height());
    if (size == m_size)
        return;
    m_size = size;
    updateUnmaximizedCoords();
    if (m_onResize)
        m_onResize(m_size);
}

void WebWindow::showMouse()
{
    restoreMouseCursor();
}

void WebWindow::hideMouse()
{
    EM_ASM({ Module.canvas.style.cursor = 'none'; });
}

int WebWindow::internalLoadMouseCursor(const ImagePtr& image, const Point& hotSpot)
{
    std::vector<uint8> pixels(image->getPixelData(), image->getPixelData() + image->getPixelCount() * 4);
    char* css = (char*)EM_ASM_PTR({
        const c = document.createElement('canvas');
        c.width = $1;
        c.height = $2;
        c.getContext('2d').putImageData(new ImageData(new Uint8ClampedArray(HEAPU8.slice($0, $0 + $1 * $2 * 4)), $1, $2), 0, 0);
        return stringToNewUTF8('url(' + c.toDataURL() + ') ' + $3 + ' ' + $4 + ', auto');
    }, pixels.data(), image->getWidth(), image->getHeight(), hotSpot.x, hotSpot.y);
    m_cursors.emplace_back(css);
    free(css);
    return (int)m_cursors.size() - 1;
}

void WebWindow::setMouseCursor(int cursorId)
{
    if (cursorId < 0 || cursorId >= (int)m_cursors.size())
        return;
    EM_ASM({ Module.canvas.style.cursor = UTF8ToString($0); }, m_cursors[cursorId].c_str());
}

void WebWindow::restoreMouseCursor()
{
    EM_ASM({ Module.canvas.style.cursor = 'default'; });
}

void WebWindow::setTitle(const std::string& title)
{
    emscripten_set_window_title(title.c_str());
}

void WebWindow::setFullscreen(bool fullscreen)
{
    if (m_fullscreen == fullscreen)
        return;
    m_fullscreen = fullscreen;
    // refused by the browser unless it follows a click or a key, which is fine
    EM_ASM({
        const p = $0 ? (document.documentElement.requestFullscreen && document.documentElement.requestFullscreen())
                     : (document.fullscreenElement && document.exitFullscreen());
        if (p && p.catch) p.catch(function() {});
    }, fullscreen);
}

void WebWindow::setClipboardText(const std::string& text)
{
    m_clipboard = text;
    EM_ASM({
        if (navigator.clipboard) navigator.clipboard.writeText(UTF8ToString($0)).catch(function() {});
    }, text.c_str());
}

void WebWindow::displayFatalError(const std::string& message)
{
    EM_ASM({ Module.onFatalError && Module.onFatalError(UTF8ToString($0)); }, message.c_str());
}

// The page has a text field nobody sees. It opens the phone's keyboard and sends
// its text here, so the player types in the game's own field at 'rect'.
void WebWindow::editText(const std::string& text, int flags, const Rect& rect)
{
    EM_ASM({
        Module.editText && Module.editText($0, $1, $2, $3);
    }, text.c_str(), flags, (int)(rect.top() * m_scaling), (int)(rect.bottom() * m_scaling));
}

void WebWindow::applyModifiers(int modifiers)
{
    m_inputEvent.keyboardModifiers = modifiers;
}

void WebWindow::onMouse(int type, int button, const Point& pos, int modifiers)
{
    if (!m_onInputEvent)
        return;
    applyModifiers(modifiers);

    if (type == 0) {
        m_inputEvent.reset(Fw::MouseMoveInputEvent);
        m_inputEvent.mouseMoved = pos - m_inputEvent.mousePos;
        m_inputEvent.mousePos = pos;
        m_onInputEvent(m_inputEvent);
        return;
    }

    static const Fw::MouseButton buttons[] = { Fw::MouseLeftButton, Fw::MouseMidButton, Fw::MouseRightButton };
    if (button < 0 || button > 2)
        return;
    m_inputEvent.mousePos = pos;
    m_inputEvent.reset(type == 1 ? Fw::MousePressInputEvent : Fw::MouseReleaseInputEvent);
    m_inputEvent.mouseButton = buttons[button];
    m_mouseButtonStates[buttons[button]] = type == 1;
    m_onInputEvent(m_inputEvent);
}

void WebWindow::onWheel(bool up, const Point& pos, int modifiers)
{
    if (!m_onInputEvent)
        return;
    applyModifiers(modifiers);
    m_inputEvent.reset(Fw::MouseWheelInputEvent);
    m_inputEvent.mousePos = pos;
    m_inputEvent.mouseButton = Fw::MouseMidButton;
    m_inputEvent.wheelDirection = up ? Fw::MouseWheelUp : Fw::MouseWheelDown;
    m_onInputEvent(m_inputEvent);
}

// The finger on the walk pad belongs to the pad. The first other finger is the
// mouse, with the rules of AndroidWindow::handleInput: a tap is a left click, a
// hold of half a second is a right click, a finger that moves drags with the left
// button. A finger that comes while that one is down only taps.
// type: 0 move, 1 down, 2 up.
void WebWindow::onTouch(int type, int finger, const Point& pos)
{
    if (!m_onInputEvent || finger < 0 || finger >= MAX_FINGERS)
        return;

    if (type == 1) {
        const Point offset = pos - m_pad;
        m_fingerStart[finger] = pos;
        if (m_padRadius > 0 && m_padFinger < 0 && offset.x * offset.x + offset.y * offset.y <= m_padRadius * m_padRadius) {
            m_padFinger = finger;
            m_padOffset = offset;
            return;
        }
        if (m_mainFinger < 0)
            m_mainFinger = finger;
    }

    if (finger == m_padFinger) {
        m_padOffset = pos - m_pad;
        if (type == 2)
            m_padFinger = -1;
        return;
    }

    const Point startPos = m_fingerStart[finger];
    const bool moved = std::max(std::abs(startPos.x - pos.x), std::abs(startPos.y - pos.y)) > 8;
    if (finger != m_mainFinger) {
        if (type == 2 && !moved && !m_dragging)
            quickTap(pos);
        return;
    }

    auto button = [&](Fw::InputEventType eventType, Fw::MouseButton mouseButton) {
        m_inputEvent.reset(eventType);
        m_inputEvent.mouseButton = mouseButton;
        m_mouseButtonStates[mouseButton] = eventType == Fw::MousePressInputEvent;
        m_onInputEvent(m_inputEvent);
    };
    auto move = [&](const Point& to) {
        m_inputEvent.reset(Fw::MouseMoveInputEvent);
        m_inputEvent.mouseMoved = to - m_inputEvent.mousePos;
        m_inputEvent.mousePos = to;
        m_onInputEvent(m_inputEvent);
    };

    if (type == 0 && !m_dragging && !m_held && moved) {
        m_dragging = true;
        move(startPos);
        button(Fw::MousePressInputEvent, Fw::MouseLeftButton);
    }
    move(pos);

    if (type == 1) {
        m_pressTime = stdext::millis();
        m_held = false;
        m_dragging = false;
        button(Fw::MousePressInputEvent, Fw::MouseTouch);
    } else if (type == 2) {
        m_mainFinger = -1;
        button(Fw::MouseReleaseInputEvent, Fw::MouseTouch);
        if (m_dragging) {
            m_dragging = false;
            button(Fw::MouseReleaseInputEvent, Fw::MouseLeftButton);
        } else if (!m_held) {
            button(Fw::MousePressInputEvent, Fw::MouseLeftButton);
            button(Fw::MouseReleaseInputEvent, Fw::MouseLeftButton);
        }
        // no finger, no pointer: nothing stays highlighted
        move(Point(-1, -1));
    }
}

// A finger that stays in one place is the right mouse button.
void WebWindow::checkHold()
{
    if (m_mainFinger < 0 || m_held || m_dragging || !m_onInputEvent || stdext::millis() < m_pressTime + 450)
        return;

    m_held = true;
    for (Fw::InputEventType eventType : { Fw::MousePressInputEvent, Fw::MouseReleaseInputEvent }) {
        m_inputEvent.reset(eventType);
        m_inputEvent.mouseButton = Fw::MouseRightButton;
        m_mouseButtonStates[Fw::MouseRightButton] = eventType == Fw::MousePressInputEvent;
        m_onInputEvent(m_inputEvent);
    }
}

void WebWindow::quickTap(const Point& pos)
{
    const Point before = m_inputEvent.mousePos;
    auto send = [&](Fw::InputEventType type, const Point& to) {
        m_inputEvent.reset(type);
        m_inputEvent.mouseMoved = to - m_inputEvent.mousePos;
        m_inputEvent.mousePos = to;
        m_inputEvent.mouseButton = Fw::MouseLeftButton;
        if (type != Fw::MouseMoveInputEvent)
            m_mouseButtonStates[Fw::MouseLeftButton] = type == Fw::MousePressInputEvent;
        m_onInputEvent(m_inputEvent);
    };
    send(Fw::MouseMoveInputEvent, pos);
    send(Fw::MousePressInputEvent, pos);
    send(Fw::MouseReleaseInputEvent, pos);
    send(Fw::MouseMoveInputEvent, before);
}

void WebWindow::onKey(bool down, const std::string& code, int modifiers)
{
    auto it = m_codeMap.find(code);
    if (it == m_codeMap.end())
        return;
    applyModifiers(modifiers);
    if (down)
        processKeyDown(it->second);
    else
        processKeyUp(it->second);
}

void WebWindow::onFocus(bool focused)
{
    m_focused = focused;
    releaseAllKeys(); // a key let go in another tab sends no event here
}

void WebWindow::handleTextInput(std::string text)
{
    if (!m_onInputEvent || text.empty())
        return;
    m_inputEvent.reset(Fw::KeyTextInputEvent);
    m_inputEvent.keyText = text;
    m_onInputEvent(m_inputEvent);
}

WebWindow& WebWindow::instance() { return window; }

// The page's own listeners call these (web/shell.html).
extern "C" {
EMSCRIPTEN_KEEPALIVE void web_mouse(int type, int button, int x, int y, int modifiers) { window.onMouse(type, button, window.fromPage(x, y), modifiers); }
EMSCRIPTEN_KEEPALIVE void web_wheel(int up, int x, int y, int modifiers) { window.onWheel(up != 0, window.fromPage(x, y), modifiers); }
EMSCRIPTEN_KEEPALIVE void web_touch(int type, int pointer, int x, int y) { window.onTouch(type, pointer, window.fromPage(x, y)); }
EMSCRIPTEN_KEEPALIVE void web_key(int down, const char* code, int modifiers) { window.onKey(down != 0, code, modifiers); }
EMSCRIPTEN_KEEPALIVE void web_focus(int focused) { window.onFocus(focused != 0); }
EMSCRIPTEN_KEEPALIVE void web_text(const char* text) { window.handleTextInput(text); }
EMSCRIPTEN_KEEPALIVE void web_clipboard(const char* text) { window.setClipboardFromPage(text); }
}

#endif
