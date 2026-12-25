# PhotoChute 1.4: features and design

A full description of the app as it is today, written so that someone who has never seen the code can audit it. Section 11 lists the known limits, section 12 what comes next, section 13 what became of the first audit, and section 14 gives space for feedback. Features have numbers (R1, D4 …) so feedback can point at them.

| | |
|---|---|
| **What it is** | An iPhone app for cleaning up the photo library by swiping |
| **Version** | 1.4.0 (build 6) |
| **Runs on** | iPhone, upright (the full-screen viewer also turns sideways), iOS 16 or later |
| **Built with** | SwiftUI for screens, UIKit for the card, grid and full-screen viewer, Apple PhotoKit for the library |
| **Outside code** | None. No accounts, ads, analytics, tracking or servers |
| **Install** | Unsigned `.ipa` from GitHub Actions, signed and installed with Sideloadly |

---

## 1. The idea

1. You look at one photo or video at a time.
2. **Swipe left** to keep it. **Swipe up** to put it in the *chute*, a waiting list. **Swipe right** to go back.
3. Nothing is deleted until you open the chute and empty it. iOS then asks once for the whole batch.
4. Deleted items go to *Recently Deleted* in the Photos app, where iOS keeps them for about 30 days.

**What is remembered:** the chute, how far you got in each month, and totals of what was deleted. A month still opens at its first item. Continuing is offered, never forced.

---

## 2. Map of the app

```
Welcome (first launch only)
└─ Tabs
   ├─ Review    → Deck (full screen)
   │             → Month grid → Viewer
   ├─ Library   → All (grid) → Viewer
   │             → Albums → Grid → Viewer
   └─ Insights  → Grid or Viewer

From everywhere except the viewer: Chute button (top right) → Chute → Viewer
From the deck:   title → gallery → jump to an item
From the viewer: date  → that month's gallery → jump to an item
```

---

## 3. First launch

| # | Feature | Behaviour |
|---|---|---|
| F1 | Welcome screen | Explains the swipes and that nothing is deleted right away. **Continue** opens the iOS permission question |
| F2 | Full access | Everything works |
| F3 | Limited access | The app shows only the selected photos. A notice on Review opens the iOS picker to select more |
| F4 | No access | A screen explains why access is needed, with a button to Settings |

---

## 4. Review tab (home)

| # | Feature | Behaviour |
|---|---|---|
| R1 | Latest | Large card showing the newest photo. Tap to swipe the latest month from its **newest** item backwards. Going on to older months keeps that order |
| R2 | Quick picks | A sideways row of tiles: **On This Day** (same date in earlier years), **Taken seconds apart**, **Old screenshots**, **Longest videos** (longest first), **Very short videos**, **Random**, **All items**. All but the last two are hidden when empty |
| R3 | Months by year | One row per month: cover, name, count. A month you started says "142 of 310", and a finished one has a green tick. Tap to swipe it |
| R4 | Browse a month | The grid icon on each row opens the month as a grid instead |

A month's cover is chosen automatically: not a screenshot if possible, then a favourite, then a landscape photo.

---

## 5. Deck (swiping)

From top to bottom: close button, title with position, chute button; date line; the card; playback controls if needed; three buttons.

| # | Feature | Behaviour |
|---|---|---|
| D1 | Keep | Swipe left or tap **Keep** |
| D2 | Put in the chute | Swipe up or tap **Chute**. The card shrinks towards the chute button |
| D3 | Look back | Swipe right. Shows the previous item and **changes nothing**: an item in the chute stays there and is marked *In chute*. Swipe up to leave it there, or left to take it out, which a short message confirms. Can be repeated to the beginning |
| D3b | Undo | Tap **Undo**. Takes back your last decision, wherever you are now, and returns to that item. Can be repeated back to where this review started. A message says when the chute changed |
| D4 | Order | A month from the list runs from its first day to its last. *Latest* runs newest first (R1). *All items* and most categories run newest first. *Longest videos* and *Largest files* run biggest first |
| D5 | Always from the start | Opening a month starts at its first item. Items already in the chute are skipped |
| D5b | Continue | If you got further in that month before, a button offers **Continue at 143 of 310**. It disappears once you swipe. Jumping ahead doesn't count as progress, so nothing is skipped unnoticed |
| D6 | Position | "12 of 80" under the title |
| D7 | Jump | Tap the title (for example **December 2026 ⌄**) to see the whole month as a grid, with the current item outlined. Tap any item to go there. You can also select several and send them to the chute from this grid. The **···** menu has **Start Over** (forgets the place reached) and **Reverse Order** (newest first, until you leave) |
| D8 | Date, time and facts | Above the card: "Dec 14, 2026 at 4:20 PM", and below it small labels: file size, and *In chute*, *Burst · 14*, *Screenshot*, *Screen recording* or *Panorama* when that applies |
| D9 | Favourite | A heart on the same line. Sharing is in the viewer, where it can't be hit by mistake |
| D10 | Full screen | Tap the card to open the viewer (section 6). On closing, the deck continues from the last item looked at |
| D11 | Videos | Play automatically without sound, and repeat. Play/pause, position slider, sound button |
| D12 | Live Photos | Show a short glimpse of movement. Hold the photo or tap **Live** to play in full |
| D13 | iCloud | Photos load on their own, with a note while only a preview is there. Photos are requested at screen size, not full size. If one fails, a **Try again** button appears. Videos ask before downloading and show progress |
| D14 | The end | Says how many of these items are in the chute, and offers the next older month |

**How a swipe is judged**

| Value | Setting |
|---|---|
| Distance to keep / to queue | 90 / 95 points |
| Flick | The speed on release counts as extra distance (0.15 seconds' worth) |
| Too short to count | Under 20 points, however fast |
| Diagonals | One direction must be 1.15 times the other. In between, nothing is chosen and the card springs back |
| Change of mind | Moving back towards the middle faster than 100 points per second cancels it. A finger drifting as it lifts doesn't |
| Go back | 30% of the screen width, or a flick |

The card follows the finger in any direction and tilts up to 10°. Moving up, an orange *Chute* badge fills in. Keeping has no badge. The phone taps lightly once letting go would count, and more softly if you move back and it no longer would. The next card can be swiped before the last one has left the screen.

---

## 6. Viewer (one item, full screen)

| # | Feature | Behaviour |
|---|---|---|
| V1 | Page | Swipe sideways through the same set you came from |
| V2 | Zoom | Pinch or double-tap, up to 6×. A sharper image loads when you zoom |
| V3 | Header | Date, time, position and file size |
| V4 | Jump by month | Tap the date to open that item's month as a grid, then tap an item to go to it |
| V5 | Chute | Puts the item in the chute. The button changes to **In chute**, and tapping it again takes the item out |
| V6 | Favourite, share | Share sends the original file, or the edited version if there is one. Live Photos are shared as a photo and a video |
| V7 | Info | Date, time, file name, dimensions, length, size and a map of the place if known |
| V8 | Playback | Same controls as in the deck |
| V9 | Hide controls | Tap once |
| V9b | Sideways | Turn the phone to see wide photos and videos larger. Only this screen turns |
| V11 | Make smaller | Videos only, see section 6b |
| V10 | Close | Back button or drag down. On iOS 18 and later the photo shrinks back into its tile |

### 6b. Making a video smaller

Open it with the two-arrows button in the viewer, or by holding a video in any grid.

| # | Feature | Behaviour |
|---|---|---|
| S1 | Choices | Up to three, each with an estimated size: **High quality** (same resolution), **Balanced** (at most 1080p) and **Smallest** (at most 720p). Only choices that save at least a fifth are offered. A compact video gets none |
| S2 | What stays the same | Date, time and time zone, place, camera details, file name, file type (MOV, MP4 or M4V), length, frame rate, rotation, HDR colours, sound, favourite, and your own albums |
| S3 | What happens | iOS can't replace a video in place. The app saves a second, smaller video and puts the **original in the chute**. Space is only freed once the chute is emptied and Recently Deleted is cleared |
| S4 | Safety | The new file is read back before it is saved. If it is incomplete or not clearly smaller, nothing changes. **Stop** also changes nothing |
| S5 | Not possible | Slow motion, cinematic and spatial videos, because they would lose their effect. The sheet says so |
| S6 | Good to know | Uses HEVC, the format iPhones record in. The app has to stay open. Edits made in Photos become permanent in the smaller video. In Photos it counts as newly added, but sorts by its original date |

---

## 7. Library tab: All and Albums

| # | Feature | Behaviour |
|---|---|---|
| L1 | All | Every item in one grid, newest first, with month headings that stay in view. Months have their own list on Review |
| L2 | Scroll handle | Appears at the right edge while scrolling. Drag it to move through years quickly, with the month shown beside it |
| L3 | Tile size | Pinch for 2, 3, 5 or 7 columns. The choice is remembered |
| L4 | Marks on tiles | Video length, heart, and an orange tray for items in the chute. Hidden at 7 columns, except the tray. *Largest files* and *Large videos* show the size instead of the length |
| L5 | Select | Tap **Select**, then tap or slide across items. Zooming with two fingers never selects. Then share, favourite or send to the chute |
| L6 | Long press | Review from here, Share, Make smaller (videos), Favourite, Send to chute |
| L7 | Review these | Every grid has a button to swipe through exactly those items |
| A1 | Main categories | Cover cards: Favourites, Videos, Screenshots, Live Photos |
| A2 | Media types | Screen recordings, Portraits, Panoramas, Bursts, Selfies, RAW. Empty ones are hidden |
| A3 | My albums | Albums made in the Photos app. The app doesn't create or change albums |

---

## 8. Insights tab

Each card says its main point in words, and most lead to items you can review.

| # | Card | Contents | Opens |
|---|---|---|---|
| I1 | Library | Total items and size, split into videos, photos, Live Photos and screenshots. Two bars compare their share of the **items** with their share of the **space** | Each category |
| I2 | Good places to start | **Taken seconds apart:** photos within 3 seconds of each other. **Screenshots over a year old. Videos under 3 seconds. Screen recordings. Videos over 100 MB.** Count and size of each, hidden when empty | Each set |
| I3 | Largest files | Top five photos and videos, and **See all by size** | Viewer, or a grid sorted by size |
| I4 | Largest months | The five months that take the most space | Each month |
| I5 | Years | Bar chart per year, by number of items or by space. Tap a year | That year |
| I7 | Worth a look | Busiest day, longest video | That day, viewer |
| I8 | Deleted | Total deleted through the app and its approximate size | – |

- "Taken seconds apart" uses only the time. It doesn't compare what is in the pictures.
- Counts appear at once. Sizes are read in the background and then kept, so later visits are faster.

---

## 9. Chute

| # | Feature | Behaviour |
|---|---|---|
| C1 | Always there | The button at the top right shows the count, and turns orange when something is in it |
| C2 | Contents | Grid with the number of items and total size. Tap one to view it |
| C3 | Put back | Arrow on each tile |
| C4 | Favourites warning | Says how many favourites are included |
| C4b | Bursts | A burst is deleted whole, including the frames Photos hides, except frames you picked yourself. The chute says how many extra frames that is |
| C5 | Empty | One red button, then one iOS question for the whole batch |
| C6 | If you refuse, or it fails | Everything stays in the chute |
| C7 | If iOS doesn't answer | After 15 seconds the screen can be closed again |
| C8 | Remembered | The chute survives closing and updating the app |

---

## 10. Design

**Principles:** the photo is the only colourful thing on screen; one meaning per colour; the same item looks and behaves the same everywhere; anything that deletes takes two steps.

### Colour (dark appearance only)

| Colour | Hex | Used for |
|---|---|---|
| Canvas | `#0D0D0D` | Background |
| Surface | `#1C1C1E` | Cards, rows, buttons |
| White | `#FFFFFF` | Text, main button on a screen |
| Subdued | `#A6A6A6` | Secondary text |
| Orange | `#FF9230` | In the chute. Can be undone. Text on it is dark, for contrast |
| Green | `#30D158` | Keep, finished |
| Red | `#C81E23` | Only the final delete button |
| Pink | iOS pink | A favourite's heart |

Charts use shades of white, so that no colour competes with the orange.

### Type, shape and symbols

- The iPhone's own font (San Francisco) and text styles. Most text follows the text size set in iOS.
- Numbers that change use equal-width digits, so they don't jump.
- Rounded corners: 28 points for the swipe card and the main cover, 24 for insight cards, 18 to 22 for rows and buttons, 12 for anything inside those. Grid tiles are square, edge to edge, with 2-point gaps.
- Apple's own symbols throughout. The tray is always the chute.
- The space around a photo on the card is filled with a soft blur of the photo itself.

### Motion and touch

- Cards move with springs, keep the finger's speed and ask for 120 frames per second on iPhones that have it. The card area never changes size while swiping. Buttons dip slightly when pressed.
- Light taps when a swipe would count, when going back and when changing tile size.
- With *Reduce Motion* on, cards fade instead of flying, and Live Photos don't start on their own.

### Accessibility

- The card has VoiceOver actions for Keep, Put in the chute, Go back and Undo, and is read out with type, date and time.
- Buttons without text have spoken names. Main controls are at least 44 points high.

---

## 11. Data, privacy and known limits

**Stored on the phone**

| What | Why |
|---|---|
| Chute list, the date reached in each month, and deleted totals | To survive a restart. If the file can't be read it is set aside, not overwritten |
| File sizes | To avoid reading them again. iOS may clear this |
| Tile size | Your last choice |

The app sends nothing to any server of its own. iOS itself may fetch originals from iCloud, and map images from Apple in the info sheet.

**Known limits**

1. **File sizes are approximate.** They are read in a way Apple may not officially support on every iOS version, so an update could stop it. The app then shows no size. A size includes the video part of a Live Photo and any edited version.
2. **Space isn't freed at once.** Deleted items stay in Recently Deleted for about 30 days.
3. **iCloud:** with *Optimise iPhone Storage* on, a size is that of the original, not of what the phone holds.
4. **Shared albums and hidden photos** aren't included.
5. **The place in a month is a date.** A photo added later with an older date counts as already seen.
6. **English only**, with dates and numbers in your region's style. Dark only, iPhone only.
7. **Free Apple ID:** the app has to be refreshed with Sideloadly every 7 days.

**Testing**

- Automatic tests run on every change to the code: 31 checks of the logic (including a damaged save file, 50,000 made-up items, and two videos whose details must survive), and 8 walks through the real app covering swiping, looking back, undo, continuing, jumping, turning, zooming, making a video smaller, viewer, albums, video, Live Photos, sharing, insights and real deletion.
- They use an iPhone simulator on iOS 26 with 17 items.
- **Not tested automatically:** iOS 16 to 18, very large libraries, iCloud-only items, battery use bursts, and how a swipe feels in the hand.

---

## 12. What comes next

From research into similar apps in December 2026 and the first audit. The research rests mostly on App Store descriptions written by the developers, so it shows what they offer, not what users value.

| # | Idea | Why | Risk |
|---|---|---|---|
| N1 | **Similar photos side by side**, keep the best | The most common feature in competing apps ([Snapsift](https://apps.apple.com/app/snapsift/id6759221222), [Photo Neat](https://apps.apple.com/app/id6836390267)). As the audit suggests: only compare photos taken within a minute of each other, and mark the sharpest | Wrong matches. Needs tuning on real photos |
| N2 | **Strip of small photos** in the viewer, hidden with the other controls | Quick moves between nearby shots and inside a burst | Less room for the photo |

**Later, if wanted:** add to album (inside the viewer), light appearance, iPad.
**Dropped after the audit:** camera and lens statistics.

**Left out on purpose:** daily goals, streaks, scores and automatic "delete all" suggestions. They push people to delete faster rather than better.

---

## 13. What became of the first audit

| Audit point | Result |
|---|---|
| Remember progress, offer to resume | Done, as an offer. A month still opens at the start, as asked for in 1.1 |
| Separate looking back from undo | Done (D3, D3b), the audit's option A |
| Rename Delete to Chute | Done. "Delete" is only on the red button |
| Three tabs | Done |
| Share out of the deck, shorter date, burst count | Done |
| Viewer turns sideways | Done |
| Swipes: diagonals, calmer flicks, tap when cancelled | Done. The reversal limit it asked for was already there, at 100 points per second |
| Chute follows changes made in the Photos app | Was already there |
| File size can't crash the app | Was already guarded. Interrupted scans now also keep their progress |
| One video player at a time, blur made from a tiny image | Was already there. Swiping always uses one player, and the blur is made once from a 60-pixel image |
| Photos without a date kept out of "seconds apart" | Was already there, and the comparison is a single pass |
| Late answer from iOS after 15 seconds | Was already safe: only the submitted items are removed |
| Dark text on orange and green | Was already there |
| Insights: two bars, more targets, tappable years, no habits | Done |
| Scroll handle | Done |
| Test with 50,000 items, damaged file | Done. The damaged file test existed |
| Raise the minimum to iOS 18, or test iOS 16 and 17 | Open. Depends on which iOS your phone has |
| Choose frames inside a burst | Open, planned with N2 |
| Sideloading without a computer | Not part of the app. SideStore is an option |

---

## 14. Questions for the next audit

0. Are the swipes smooth now? If not: is it the drag itself, the moment you let go, or the next photo appearing?
1. Is **Continue** clear, or does it get in the way?
2. Does looking back feel right now that it changes nothing?
3. Do diagonal swipes spring back when you meant them?
4. Is anything slow or wrong with your full library, above all the scroll handle and Insights?
5. Which of N1 and N2 would you use more?

| Feature no. | What you noticed | What you expected | How important (1–3) |
|---|---|---|---|
| | | | |
