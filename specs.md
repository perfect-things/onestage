
# OneWindow
A macOS window manager app.

## 1. General overview
- this is a macOS app, written in Swift (or similar technology, that would make it fast & performant. Can be also Rust if it proves to be a better fit)
- it is a window manager app, similar to apple's Stage Manager
- it's designed to be as performant as possible, using minimal resources (RAM, CPU), ideally 0% CPU at rest.

## 2. How it works
![](wm.png)
- the layout is divided into 2 parts: a scrollable sidebar on the left, and the main content on the right
    - layout should be configurable: sidebar could be moved to the left, right, top, bottom, or hidden
    - main content size should be configurable too e.g.
        - to span from the sidebar to the right edge
        - gap between the sidebar and the main content should be configurable
        - margins around the main content should be configurable (so that I can set e.g. 100px right margin, so that I can see & click the icons on my desktop)
- sidebar is a window strip:
    - it contains a list of all open windows (for now - all windows from all spaces. in the future windows may be grouped by space or something else)
    - the active window is highlighted
    - user can click on any window to make it active (or use a keyboard shortcut to do that)
    - user can drag & drop windows to reorder them (the order should be configurable: Recent, Alphabetical, Manual)
    - sidebar width (or if it's top/bottom - height) should be configurable and windows in the sidebar should adjust to the available space and be aligned nicely to the center, with some sensible spacing between them.
    - app windows/tiles should display notification badges, like the dock icons do (configurable option).
    - app windows/tiles should also display icons that the window belongs to (configurable option).
- main content
    - displays the active window 1 at a time. (in the future there may be window groups, e.g. 2 windows side-by-side)
    - when another window is activated, the previous window slides to the sidebar to its position, and the new active window slides to the main content. (animations should be configurable: normal, slow, fast, off)
    - the window should be stretched to fill the whole available main content area (unless it's a tool window, that is not resizable - then it should be centred).
    - padding around the window should be configurable (separately for each edge, from 0 to some sensible max value).

## 3. constraints
- The app itself should not have a window (except the settings window of course).
- Settings UI should be modern (macOS 27) glass UI and controls and design language that would make the app look like it's part of the system.
- the areas (sidebar and main content) should just be configurable, and the app should just position the windows in those areas.
    - not sure if the sidebar needs a window, so that it can scroll the list - if so - maybe a simple glassy panel would be enough.
- app will probably need some permissions, like Accessibility, or screen recording, so that it can capture the open windows.
    - requesting permissions should be smooth and bullet-proof, especially with the macOS 27.3, where the old Accessibility permission is now called "System & App Protection Override", and some apps don't handle that well (so check the latest apple docs).

## 4. Spikes & Proof of Concepts
- is swift & swiftUI the best choice? can e.g. Rust give better performance, while still making it easy to develop and allowing to use the most modern apple design & controls (liquid glass, animations, etc.)?
- can the windows' thumbnails be live without overloading the CPU?
    - e.g. if there's a window with a video playing, can the thumbnail show that?
    - apple's native stage manager does that, but other 3rd party apps only refresh the thumbnails on mouse enter
    - can we user apple's APIs for that in some way?
    - how costly would that be?
- how can we handle Spaces & Screens?
    - if one of the windows would be fullscreen on another space or screen, can we handle that somehow?
    - if not - maybe we can e.g. un-fullscreen it and just move it to the current space and display it like any other window?

## Anything else?
