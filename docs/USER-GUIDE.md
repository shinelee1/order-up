# Order Up — macOS prototype 0.9.2

A native, local-first restaurant-themed desk app: server pad, thermal printer, and ticket spike. Version 0.9.2 refines the rail and timer and retains the three independent borderless transparent desktop objects: an ivory thermal printer, a paper guest-check pad and a steel receipt spindle. The printer and spike have original transparent photoreal image assets; the paper itself is drawn and interactive. Requires macOS 14 Sonoma or newer. No subscription, API key, login to the app or server required.

## Build and launch
1. Unzip this folder on your Mac. Keep all the files together, including Assets. If upgrading, quit the old app before running the new build. The local ledger and bundle identifier are unchanged.
2. Install Apple's free Command Line Tools if you don't have them: open Terminal and run `xcode-select --install`. Complete Apple's installation.
3. In Terminal, type `cd ` (with a trailing space), drag the extracted OrderUp folder onto the Terminal window, and press Return.
4. Run `bash build.command`. After compilation, the app will launch.
5. You can move the resulting **Order Up.app** to Applications. Quit it before rebuilding.

The source is supplied for inspection and editing. This is a locally compiled, ad-hoc-signed prototype, not a notarized or App Store app. No paid Apple Developer account is necessary for building it locally.

## Order rail and named tickets
- Click the rail’s **+** or the pad’s new-check icon to start a fresh page on the server pad, without moving your existing daily orders. Type its name directly into the heading and press Return. Add checklist items using the usual order lines. The tag button opens optional tags, due date, notes and detailed checklist editing. You can also name the current daily guest check to group its visible orders together.
- When ready, grab the folded bottom-left corner of the check and peel the sheet toward the order rail. The lower-left corner curls diagonally as you pull; the top stays attached until the peel reaches its release threshold. The freed sheet follows your cursor and settles beneath the metal bar on release. The **RAIL** return arrow on a named check does the same transfer automatically. Dropping elsewhere puts the sheet back.
- The rail displays ruled guest checks, not printed thermal receipts. Their proportions, tilt and overlap vary. Double-click or drag a hanging check onto the pad to resume it, edit its heading, or check off items. The list button is an alternative to dragging; arrows browse five tickets at a time. Switching checks preserves their existing orders and progress. Return a different active printed receipt before switching.
- An already printed receipt can still be dropped near the rail to park its existing orders as a check.
- Print the named ticket, finish the checklist and drag it to the spike. Its name and recorded focus time carry into the receipt archive. Undo restores that named ticket.
- In **CALENDAR**, choose the calendar sources you want. The separate rail settings send events for selected planning sources (e.g. Homework) for today and the next six days to the rail, while other calendars still send today's events directly to the daily pad. Existing imports are retained when rail import is turned off; dismiss individual unwanted tickets using the list or context menu. This is a read-only import, not Google Tasks synchronization.

## Kitchen timer
- The tomato is the only timer style. Its cream calibration band reads 0, 5, 10, 15 from left to right. Drag clockwise around the cap or slide the belt left to increase the setting, 1–60 minutes. Click the stem or small countdown on its lower body to start or pause. Drag the lower body to move the object. No separate control rectangle is drawn. Right-click the tomato for reset, Focus/Break, presets and ticket association; start/pause, reset and phase selection are also available in the Order Up menu bar.
- Use the tomato’s right-click menu to choose a phase and presets, or wind the dial to any whole minute. When a session completes the opposite phase is ready but not started automatically. Reset records elapsed focus time for the associated project but only completed focus intervals count as full sessions.
- Drag a rail ticket or the working check's folded corner onto the timer, or use the timer's menu/pad timer button to associate it. If no explicit selection exists, a newly started session uses the current working ticket. Association is locked during a running or paused session so time can't be credited to the wrong project. Filing the associated ticket settles any partial focus time.
- The timer remembers its deadline across app restarts. This is a wall-clock timer, not an attention detector. The focus time, selected name, and session counts are recorded locally. No audio is added in this build.
- The menu bar has independent show/hide controls for the rail and timer. The rest of the stations are unchanged.

## Paper fonts
Order Up defaults to Arial Rounded when available (otherwise the system rounded typeface). Choose **Order Up > Paper font > Futura** in the menu bar if it is installed, or use **Other Font Book fonts** to select an installed family by its initial letter. The choice is remembered locally. New settings replace the older handwriting default. Dates, counts and operational labels remain in compact printed typography.

You can create a font of your own handwriting, export it as .ttf or .otf, install it with Font Book, then quit and relaunch Order Up. It will be listed by its family name in Other Font Book fonts. No external font files are bundled or downloaded by the app.

## Google Calendar
1. On the Mac, open Apple Calendar > Calendar > Add Account, choose Google, and follow Apple's account setup. Enable Calendars for that account.
2. Check that your Google events are visible in Apple Calendar.
3. In Order Up's Server Pad, choose **CALENDAR** then **Connect / refresh calendars**.
4. Allow macOS calendar access. macOS asks for full event access because EventKit requires it for reading; Order Up only reads events. In Calendar sources, check only the calendars you want (for example, your main calendar and Homework). You can select multiple sources from the same or different accounts. The app refreshes when EventKit reports changes and approximately every five minutes while running.
5. Today's events are imported into your pad, except planning sources selected for the rail. Checkoffs and receipts are local, not changes to Google Calendar.

Events come from macOS's Calendar database, so external Google updates depend on when Apple Calendar syncs. Imported items are retained until filed. In this prototype moving an event to a different time or a changed EventKit identifier may produce a second order; events removed from Google are not automatically removed from the local pad. Right-click a calendar order (when it is not on an active receipt) and choose Dismiss local calendar order to hide it without affecting Google Calendar. By default, new setups exclude holiday and birthday calendars; older single-calendar choices are preserved and can be expanded. Hide holidays unchecks recognized holiday/birthday calendars without changing other choices. Disabled sources are hidden, including items imported before you turned them off; manual tasks, printed receipts and filed history are preserved. Checking a calendar again restores its previously unfiled local items. A separately colored Google Calendar named Homework is supported. Native Google Tasks lists are not exposed as EventKit calendar events and are not included in this version.

## Workflow
- Add a task with the optional note, or import calendar events.
- Press the printer's actual green feed button or PRINT on the guest check. A full-size curved receipt advances through the printer slot in short feed intervals, with a very faint contact shadow at the lip. The sheet remains attached to the printer; moving the printer's shell carries the attached sheet, but grabbing the paper itself pulls it free.
- Click the order checkboxes before or after tearing. Grab the receipt header, DONE line, barcode or bottom tear strip. Drag straight from the printer onto the spike in one gesture, or click the tear strip to detach the receipt first. The printer and the paper keep their size and position through detachment. The tip highlights when a completed sheet overlaps the target. Release to file; the paper banks toward the point, briefly tents as the tip holds its center, punctures and slides down with a soft ripple and a little rebound. The receipt keeps subtle creases on the stack, with low-contrast directional facets and a matte paper finish. An incomplete sheet stays loose and displays FINISH ALL ITEMS. Clicking the bottom strip of a completed loose receipt or the spike base, or choosing File on spike in the receipt context menu, also files it.
- Click the base of the spike to open the receipt archive. Right-click the spike for archive access or undo the most recent filing when the printer is empty. Right-click a live receipt to return its orders to the pad.
- Unfiled tasks remain on the pad when the date changes; new orders added after printing go on the next receipt. Returning a receipt to the pad keeps the checkoffs.
- Drag the pad's dark binding, printer's upper shell, or spike's metal pin to move the objects independently. The menu bar item can show/hide all stations, toggle always-on-top and refresh calendars. Positions are saved when the app quits.
- The data are stored locally at `~/Library/Application Support/OrderUp/ledger.json`. Quit before manually backing up or restoring the file.

## Scope / verification
This prototype was authored in a Linux environment. Version 0.3 was exercised by the user on macOS; the revised 0.9.2 build and interaction have not been compiled or exercised on macOS. The build script will surface compiler errors if any remain. No direct Google OAuth or Google Tasks two-way sync is implemented; no automatic background printing or fully simulated paper physics yet. Realistic printer and spike sprites are provided; paper animation uses a diagonal projected flexible triangle mesh for check peeling and staged attachment, plus the separate projected mesh for puncture/contact/settling rather than full real-time cloth simulation. The tomato cap uses a projected rotation and curved moving belt rather than a 3D model. Transparency, window dragging, proximity drops and filing animation require validation on macOS. Calendar events are imported only when the app is running and permission is granted. 

## Version 0.9.2 smoke test on your Mac
1. Create two manual orders. Print; verify the paper advances from the slot at full-size, with a subtle curl and contact shadow. It should remain attached to the printer.
2. Drag the paper by its header or bottom tear strip without first clicking. Verify that the paper flexes slightly before detaching in one gesture, retains its size, and the printer stays completely still.
3. Grab the paper's header, DONE line, barcode or footer, drag it in any direction and release away from the spike. It should stay where released; checkboxes should still work.
4. Drag an incomplete receipt over the spike. It should not archive; the paper should stay where released and display a finish-orders hint.
5. Check every item, drag the paper over the shaft/base until the tip highlights, and release. Watch the paper catch at the tip, bow at the edges, reveal the metal through the hole, slide and settle with creases, then check the archive.
6. Print and file another receipt; the second paper should rest above the first. Quit and reopen; verify both archived tickets and completed orders persist.
7. Right-click the spike and undo the last filing. The receipt should return as a draggable loose object.

8. Open CALENDAR; select your main and Homework calendars, leave holiday calendars unchecked, and refresh. Verify that existing imported items from excluded sources disappear from the unprinted pad, manual orders persist, and turning a source back on restores its eligible unfiled tasks. Empty selection should show only manual work and any active receipt.

9. Click the rail +, name the check on the pad, add two orders, then peel its corner and drop it at the rail. Create a second check, park it using the RAIL arrow, then drag the first onto the pad, rename it, check one item, park it, reopen it, and verify the name and checkoff are retained. Print and file it; verify its name in the archive.
10. Wind the kitchen timer to 1 minute, associate the named ticket and start; pause/resume. Verify focus time appears on the ticket, then on its archived receipt. Verify the dial reads 0, 5, 10, 15 in increasing order and the cream band follows horizontal dragging. Right-click for settings, and hide/show the optional stations.
11. Quit and reopen, confirming the rail, working ticket, focus timer and old receipt history are retained.
