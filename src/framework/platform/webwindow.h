#ifndef WEB_WINDOW_H
#define WEB_WINDOW_H

#include "platformwindow.h"

// The browser build's window: one <canvas id="canvas"> on the page. Everything
// runs on the page's main thread, so every handler here may call straight into
// the UI. Coordinates are canvas pixels (CSS pixels * renderScale).
class WebWindow : public PlatformWindow
{
public:
    WebWindow();

    void init() override;
    void terminate() override;
    void move(const Point& pos) override {}
    void resize(const Size& size) override {}
    void show() override { m_visible = true; }
    void hide() override { m_visible = false; }
    void minimize() override {}
    void maximize() override {}
    void poll() override;
    void swapBuffers() override {}
    void showMouse() override;
    void hideMouse() override;

    void setMouseCursor(int cursorId) override;
    void restoreMouseCursor() override;

    void setTitle(const std::string& title) override;
    void setMinimumSize(const Size& minimumSize) override { m_minimumSize = minimumSize; }
    void setFullscreen(bool fullscreen) override;
    void setVerticalSync(bool enable) override {}
    void setIcon(const std::string& iconFile) override {}
    void setClipboardText(const std::string& text) override;

    Size getDisplaySize() override { return m_size; }
    std::string getClipboardText() override { return m_clipboard; }
    std::string getPlatformType() override { return "WEB-WebGL"; }

    void displayFatalError(const std::string& message) override;
    void showTextEditor(const std::string& title, const std::string& description, const std::string& text, int flags) override;
    void handleTextInput(std::string text) override;

    // called by the page (see web/shell.html) and by the DOM event callbacks
    void updateSize();
    Point fromPage(int x, int y) const { return Point(x / m_scaling, y / m_scaling); }
    void onMouse(int type, int button, const Point& pos, int modifiers);
    void onWheel(bool up, const Point& pos, int modifiers);
    void onTouch(int type, int pointer, const Point& pos);
    void onKey(bool down, const std::string& code, int modifiers);
    void onFocus(bool focused);
    // A round pad on the screen that follows its own finger, so a player can walk
    // with one thumb and press buttons with the other. x, y: middle, 0 = no pad.
    void setTouchPad(int x, int y, int radius) { m_pad = Point(x, y); m_padRadius = radius; if (radius <= 0) m_padFinger = -1; }
    bool isTouchPadPressed() const { return m_padFinger >= 0; }
    Point getTouchPadOffset() const { return m_padOffset; }
    static WebWindow& instance();
    void setClipboardFromPage(const std::string& text) { m_clipboard = text; }

protected:
    int internalLoadMouseCursor(const ImagePtr& image, const Point& hotSpot) override;

private:
    void applyModifiers(int modifiers);

    std::unordered_map<std::string, Fw::Key> m_codeMap;
    std::vector<std::string> m_cursors;
    std::string m_clipboard;
    void checkHold();
    void quickTap(const Point& pos);

    static constexpr int MAX_FINGERS = 5;
    Point m_pad, m_padOffset, m_fingerStart[MAX_FINGERS];
    int m_padRadius = 0;
    int m_padFinger = -1;  // the finger that holds the pad
    ticks_t m_pressTime = 0;
    bool m_dragging = false;
    bool m_held = false;
    int m_mainFinger = -1; // the finger that acts as the mouse
};

#endif
