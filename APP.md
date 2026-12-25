# PhotoChute 1.1: features and design

A full description of the app as it is today, written so that someone who has never seen the code can audit it. Section 11 lists the known limits, section 12 what research suggests next, and section 13 gives space for feedback. Features have numbers (R1, D4 …) so feedback can point at them.

| | |
|---|---|
| **What it is** | An iPhone app for cleaning up the photo library by swiping |
| **Version** | 1.1.0 (build 4) |
| **Runs on** | iPhone, portrait only, iOS 16 or later |
| **Built with** | SwiftUI for screens, UIKit for the card, grid and full-screen viewer, Apple PhotoKit for the library |
| **Outside code** | None. No accounts, ads, analytics, tracking or servers |
| **Install** | Unsigned `.ipa` from GitHub Actions, signed and installed with Sideloadly |

---

## 1. The idea

1. You look at one photo or video at a time.
2. **Swipe left** to keep it. **Swipe up** to put it in the *chute*, a waiting list. **Swipe right** to go back.
3. Nothing is deleted until you open the chute and empty it. iOS then asks once for the whole batch.
4. Deleted items go to *Recently Deleted* in the Photos app, where iOS keeps them for about 30 days.

**What is remembered:** the chute, and totals of what was deleted. **What is not:** which photos you kept. Every review starts at the beginning.

---

## 2. Map of the app

```
Welcome (first launch only)
└─ Tabs
   ├─ Review    → Deck (full screen)
   ├─ Library   → Month grid → Viewer
   ├─ Albums    → Grid → Viewer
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
| R1 | Latest month | Large cover card with the month and item count. Tap to start swiping |
| R2 | Quick picks | A sideways row of tiles: **On This Day** (same date in earlier years), **Screenshots**, **Longest videos** (longest first), **Taken seconds apart** (I2), **Random**, **All items**. The first four are hidden when empty |
| R3 | Months by year | One row per month: cover, name, count. Tap to swipe it |
| R4 | Browse a month | The grid icon on each row opens the month as a grid instead |

A month's cover is chosen automatically: not a screenshot if possible, then a favourite, then a landscape photo.

---

## 5. Deck (swiping)

From top to bottom: close button, title with position, chute button; date line; the card; playback controls if needed; three buttons.

| # | Feature | Behaviour |
|---|---|---|
| D1 | Keep | Swipe left or tap **Keep** |
| D2 | Put in the chute | Swipe up or tap **Delete**. The card shrinks towards the chute button |
| D3 | Go back | Swipe right or tap **Undo**. Brings back the previous item and takes it out of the chute if it was there. Can be repeated to the beginning |
| D4 | Order | A month runs from its first day to its last. *All items* and most categories run newest first. *Longest videos* and *Largest files* run biggest first |
| D5 | Always from the start | Opening a month starts at its first item. Items already in the chute are skipped |
| D6 | Position | "12 of 80" under the title |
| D7 | Jump | Tap the title (for example **December 2026 ⌄**) to see the whole month as a grid, with the current item outlined. Tap any item to go there. You can also select several and send them to the chute from this grid |
| D8 | Date, time and file size | Above the card, for example "December 14, 2026" and "4:20 PM · 3.2 MB". Also says *Screenshot*, *Screen recording* or *In chute* when that applies |
| D9 | Favourite and share | Buttons on the same line |
| D10 | Full screen | Tap the card to open the viewer (section 6). On closing, the deck continues from the last item looked at |
| D11 | Videos | Play automatically without sound, and repeat. Play/pause, position slider, sound button |
| D12 | Live Photos | Show a short glimpse of movement. Hold the photo or tap **Live** to play in full |
| D13 | iCloud | Photos load on their own, with a note while only a preview is there. Videos ask before downloading and show progress |
| D14 | The end | Says how many of these items are in the chute, and offers the next older month |

**How a swipe is judged**

| Value | Setting |
|---|---|
| Distance to keep / to queue | 90 / 95 points |
| Flick | The speed on release counts as extra distance (0.2 seconds' worth) |
| Too short to count | Under 16 points |
| Change of mind | Moving back towards the middle on release cancels it |
| Go back | 30% of the screen width, or a flick |

The card follows the finger in any direction and tilts up to 10°. A badge (*Keep* in green, *Chute* in orange) fills in and the phone taps lightly once letting go would count. The next card can be swiped before the last one has left the screen.

---

## 6. Viewer (one item, full screen)

| # | Feature | Behaviour |
|---|---|---|
| V1 | Page | Swipe sideways through the same set you came from |
| V2 | Zoom | Pinch or double-tap, up to 6×. A sharper image loads when you zoom |
| V3 | Header | Date, time, position and file size |
| V4 | Jump by month | Tap the date to open that item's month as a grid, then tap an item to go to it |
| V5 | Delete | Puts the item in the chute. The button changes to **In chute**, and tapping it again takes the item out |
| V6 | Favourite, share | Share sends the original file, or the edited version if there is one. Live Photos are shared as a photo and a video |
| V7 | Info | Date, time, file name, dimensions, length, size and a map of the place if known |
| V8 | Playback | Same controls as in the deck |
| V9 | Hide controls | Tap once |
| V10 | Close | Back button or drag down. On iOS 18 and later the photo shrinks back into its tile |

---

## 7. Library and Albums tabs

| # | Feature | Behaviour |
|---|---|---|
| L1 | Months | A large cover card per month, grouped by year |
| L2 | All | Every item in one grid, newest first, with month headings that stay in view |
| L3 | Tile size | Pinch for 2, 3, 5 or 7 columns. The choice is remembered |
| L4 | Marks on tiles | Video length, heart, and an orange tray for items in the chute. Hidden at 7 columns, except the tray. *Largest files* shows the size instead of the length |
| L5 | Select | Tap **Select**, then tap or slide across items. Then share, favourite or send to the chute |
| L6 | Long press | Review from here, Share, Favourite, Send to chute |
| L7 | Review these | Every grid has a button to swipe through exactly those items |
| A1 | Main categories | Cover cards: Favourites, Videos, Screenshots, Live Photos |
| A2 | Media types | Screen recordings, Portraits, Panoramas, Bursts, Selfies, RAW. Empty ones are hidden |
| A3 | My albums | Albums made in the Photos app. The app doesn't create or change albums |

---

## 8. Insights tab

Each card says its main point in words, and most lead to items you can review.

| # | Card | Contents | Opens |
|---|---|---|---|
| I1 | Library | Total items and size, split into videos, photos, Live Photos and screenshots | Each category |
| I2 | Good places to start | **Taken seconds apart:** photos within 3 seconds of each other. **Screenshots over a year old.** Count and size of each | Each set |
| I3 | Largest files | Top five photos and videos, and **See all by size** | Viewer, or a grid sorted by size |
| I4 | Largest months | The five months that take the most space | Each month |
| I5 | Years | Bar chart per year, by number of items or by space | – |
| I6 | Habits | Charts by hour of the day and by weekday | – |
| I7 | In numbers | First photo, busiest day, longest video, length of all videos, average per active month, favourites | Some rows |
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
| Orange | `#FF9230` | In the chute. Can be undone |
| Green | `#30D158` | Keep, finished |
| Red | `#C81E23` | Only the final delete button |
| Pink | iOS pink | A favourite's heart |

Charts use shades of white, so that no colour competes with the orange.

### Type, shape and symbols

- The iPhone's own font (San Francisco) and text styles. Most text follows the text size set in iOS.
- Numbers that change use equal-width digits, so they don't jump.
- Rounded corners: 28 points for the swipe card and the main cover, 24 for insight cards, 18 to 22 for rows and buttons. Grid tiles are square, edge to edge, with 2-point gaps.
- Apple's own symbols throughout. The tray is always the chute.
- The space around a photo on the card is filled with a soft blur of the photo itself.

### Motion and touch

- Cards move with springs and keep the finger's speed. Buttons dip slightly when pressed.
- Light taps when a swipe would count, when going back and when changing tile size.
- With *Reduce Motion* on, cards fade instead of flying, and Live Photos don't start on their own.

### Accessibility

- The card has VoiceOver actions for Keep, Put in the chute and Go back, and is read out with type, date and time.
- Buttons without text have spoken names. Main controls are at least 44 points high.

---

## 11. Data, privacy and known limits

**Stored on the phone**

| What | Why |
|---|---|
| Chute list and deleted totals | To survive a restart. If the file can't be read it is set aside, not overwritten |
| File sizes | To avoid reading them again. iOS may clear this |
| Tile size | Your last choice |

The app sends nothing to any server of its own. iOS itself may fetch originals from iCloud, and map images from Apple in the info sheet.

**Known limits**

1. **File sizes are approximate.** They are read in a way Apple may not officially support on every iOS version, so an update could stop it. The app then shows no size. A size includes the video part of a Live Photo and any edited version.
2. **Space isn't freed at once.** Deleted items stay in Recently Deleted for about 30 days.
3. **iCloud:** with *Optimise iPhone Storage* on, a size is that of the original, not of what the phone holds.
4. **Shared albums and hidden photos** aren't included.
5. **"Undo" also takes a photo out of the chute** when you go back past one you queued earlier.
6. **English only**, with dates and numbers in your region's style. Dark only, iPhone only, portrait only.
7. **Free Apple ID:** the app has to be refreshed with Sideloadly every 7 days.

**Testing**

- Automatic tests run on every change to the code: 20 checks of the logic, and 7 walks through the real app covering swiping, jumping, viewer, albums, video, Live Photos, sharing, insights and real deletion.
- They use an iPhone simulator on iOS 26 with 16 items.
- **Not tested automatically:** iOS 16 to 18, very large libraries, iCloud-only items, battery use and how a swipe feels in the hand.

---

## 12. What could come next

From research into similar apps in December 2026. Most of it rests on App Store descriptions written by the developers, so it shows what they offer, not what users value.

| # | Idea | Why | Effort | Risk |
|---|---|---|---|---|
| N1 | **Similar photos side by side**, keep the best | The most common feature in competing apps ([Snapsift](https://apps.apple.com/app/snapsift/id6759221222), [Photo Neat](https://apps.apple.com/app/id6836390267)). Would build on "Taken seconds apart" | Large | Wrong matches. Apple gives no recommended cut-off, so it needs tuning on real photos |
| N2 | **Strip of small photos** under the viewer | Faster than opening the grid for nearby items | Medium | Less room for the photo |
| N3 | **Add to album** while reviewing | Sorting as well as deleting | Medium | One more button |
| N4 | **Scroll handle with month label** in the full grid | Large libraries take long to scroll | Medium | Low |
| N5 | **Which lens or camera** in Insights | [Camera Stats](https://apps.apple.com/np/app/camera-stats/id6755297700) is built around it | Medium | Slow: each file has to be read |
| N6 | **Make videos smaller** instead of deleting | Offered by [IQCleaner](https://apps.apple.com/app/iqcleaner/id6761080079) | Large | Quality loss, and the original must be replaced safely |
| N7 | **Light appearance and tablet layout** | Wider use | Medium | More to test |

**Suggested order:** N1, N2, N4.

**Left out on purpose:** daily goals, streaks, scores and automatic "delete all" suggestions. They push people to delete faster rather than better.

---

## 13. Questions for the audit

1. Should a month start with its **first day** (as now) or its **newest** item?
2. Is it clear that the **Delete** button only puts an item in the chute?
3. Do Review and Library overlap too much, since both list months?
4. Is the date line above the card the right amount of information?
5. Which insight cards are useful, and which would you remove?
6. Do the swipes feel right: distance, speed, resistance?
7. Anything slow or wrong with your full library?

| Feature no. | What you noticed | What you expected | How important (1–3) |
|---|---|---|---|
| | | | |
