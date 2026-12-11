# iPhone test notes

First pass on a real iPhone 17, build `b9a64e8` (2026-12-04). Preston's first impressions, to work through later.
Nothing here is decided or built yet.

## Chat

- [x] **Library button isn't obvious.** It's not clear that it turns the emergency guide search on and off.
      Done: replaced by a "Sources" switch above the ask box, on the right, that says On or Off (all platforms). Answers made
      with it off are labeled "Sources off".
- [x] **Freezer example question wraps to two lines** and the bubble looks odd. Keep the question, it's a good example;
      fix how it looks. Done: the new chat page is now just the logo and "What do you need to know?" (no intro text, no
      example questions).
- [x] **Phone layout.** A tab bar at the bottom (Chat · Map · Sources) replaces those three in the menu, which now
      holds just New chat and saved chats. Round floating top buttons, a taller ask box with the mic inside. The
      tab bar hides while the keyboard is up.
- [x] **New chat and menu buttons should be a little bigger.** Done: on touch screens the top-bar buttons are
      44pt tap targets (Apple's size, up from 34) with larger icons. Same for the close buttons on sources.

- [x] **Tapping an Army guide citation shows only the title page.** It should open on the page the answer came from,
      and the rest of the guide should be scrollable too.
      Done: on the phone, PDFs open in iOS's own viewer at the cited page, every page scrollable (WebKit can only
      show a PDF's first page inside the app's page). Also fixed: Sources categories didn't open on the phone.
      The cited passage is marked with a yellow bar in the margin when it can be found (780 of 785 Army passages in a test; the misses
      are figure-only pages). Done in the viewer goes straight back to the chat.
- [x] **Web page and guide sources open as plain text, unformatted, with no highlight.** Done: they now open as a
      formatted page (headings, bullet lists, the food charts as tables, a "saved offline copy of …" line with the
      original link) with the same yellow bar beside the cited passage, scrolled to it. Mac and Windows get it too.

## Voice

- [ ] **Mic stops on any pause.** Want: tap, talk as long as you like, tap again to finish and send. No auto-stop on
      silence.
- [ ] **Don't read the answer aloud automatically** when the question was spoken.
- [ ] **Make Read aloud easier to find.** It's small and hidden right now.

## Map downloads

- [x] **Picking Utah to download made it jump out of place;** had to scroll to the top to find it. Idea: leave it where
      it is and show the progress bar there, then show it at the top once it's downloaded.
      Done: a downloading state stays in its alphabetical spot with its progress bar, then moves to the top when done.

## Map and compass

- [x] **The heading cone on My location doesn't seem to point the right way.** Checked: it matches Google Maps, and
      the Simulator confirms it's drawn correctly. Fixed a related bug: held sideways it could be 90° off, because the
      app never asked iOS for rotation updates.
- [ ] *Maybe later:* widen the cone when the compass is unsure (indoors, near magnets), as Apple Maps does.
- [x] **"Hospitals near me" + Search jumps to the closest one only.** Want to still see all the dots from the results
      list after pressing Search. Done: a "near me" search shows every result as a red dot and Search fits them all
      on screen with My location. Tap a dot to open it. Picking a row from the list still flies to that one place.
- [ ] **"See all" at the top of the map search suggestions** while typing, to show every result on the map in one tap.
      Keep Search (return) doing the same thing too.
- [x] **Drop the direction arrows from map search results.** Done: gone from the results list and the place card; the card now shows the distance once. Pins list arrows kept.
- [x] **Scale bar and the info button at the bottom of the map are cut off.** Done: the map's bottom controls now
      sit above the iPhone's home bar.
- [ ] **Drag and drop to move pins** on the map.

## Pin sharing

- [ ] **Phone to Mac through the GPX file was clunky.** (Phone to phone not tried yet.) Idea: share inside the app:
      tap Share, see nearby devices, pick one, and they Accept or Decline the pins.
