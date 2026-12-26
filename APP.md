# PhotoChute 1.6: features and design

A full description of the app as it is today, written so that someone who has never seen the code can audit it. Section 11 lists the known limits, section 12 what comes next, section 13 what became of the second audit, and section 14 gives space for feedback. Features have numbers (R1, D4 …) so feedback can point at them.

| | |
|---|---|
| **What it is** | An iPhone app for cleaning up the photo library by swiping |
| **Version** | 1.6.0 (build 8) |
| **Runs on** | iPhone, upright (the large view also turns sideways), iOS 18 or later |
| **Built with** | SwiftUI for screens, UIKit for the card, grid and large view, Apple PhotoKit for the library, Apple Vision to compare photos (on the phone) |
| **Outside code** | None. No accounts, ads, analytics, tracking or servers |
| **Install** | Unsigned `.ipa` from GitHub Actions, signed and installed with Sideloadly |

---

## 1. The idea

1. You look at one photo or video at a time.
2. **Swipe left** to keep it. **Swipe up** to put it in the *trash*, a waiting list. **Swipe right** to go back.
3. Nothing is deleted until you open the trash and empty it. iOS then asks once for the whole batch.
4. Deleted items go to *Recently Deleted* in the Photos app, where iOS keeps them for about 30 days.

**What is remembered:** the trash, every item you kept, photos you marked as not similar, unfinished compression, and totals of what was deleted and saved. A month still opens at its first item. Continuing is offered, never forced.

---

## 2. Map of the app

```
Welcome (first launch only)
└─ Tabs
   ├─ Review    → Item view
   │             → Similar photos → Compare
   │             → hold a month → Grid → Item view
   ├─ Photos    → Item view
   ├─ Albums    → Grid → Item view
   └─ Insights  → Grid → Item view

From everywhere:     Trash button (top right) → Trash → Large view
While making things smaller: ring beside it → list → compare with the original
From the item view:  title → gallery → jump to an item
                     tap the photo → Large view
                     burst → Compare its frames
```

There is **one** view for an item. It looks and works the same whether you came from a month, a grid, an album or Insights.

---

## 3. First launch

| # | Feature | Behaviour |
|---|---|---|
| F1 | Welcome screen | Shows the three gestures and says that nothing is deleted right away. **Continue** opens the iOS permission question |
| F2 | Full access | Everything works |
| F3 | Limited access | The app shows only the selected photos. A notice on Review opens the iOS picker to select more |
| F4 | No access | A screen explains why access is needed, with a button to Settings |

---

## 4. Review tab (home)

| # | Feature | Behaviour |
|---|---|---|
| R2 | Coloured tiles | A sideways row: **On This Day** (same date in earlier years), **Screenshots**, **Longest videos**, **Similar photos**, **Short videos**, **Random**, **All items**. With counts where they are known. Hidden when empty |
| R1 | Recents | Large card with the newest photo. Opens the last week of photos, newest first. If nothing is from this week, it is the last week that has something |
| R1b | Continue | A second large card for the month you started last and haven't finished: "Continue June 2025, 40 of 310 reviewed". Goes to its first item that is still open. Not there if no month is half done |
| R3 | Months | Small covers, four in a row, January to December under each year, with name and count. A bar shows how many of its items you have reviewed, in any order and from any screen, and a green tick means all of them. Tap to start at the first day |
| R4 | Browse a month | Hold a month for **Browse as Grid** and **Newest First** |

A month's cover is chosen automatically: not a screenshot if possible, then a favourite, then a landscape photo.

---

## 5. Item view (swiping)

From top to bottom: close button, title with position, trash button; date line with heart, add to album and **···**; the card; playback controls if needed; three buttons. A line explains the gestures until you have swiped ten times.

| # | Feature | Behaviour |
|---|---|---|
| D1 | Keep | Swipe left or tap **Keep** |
| D2 | Put in the trash | Swipe up or tap **Trash**. The card shrinks towards the trash button |
| D3 | Look back | Swipe right. Shows the previous item and **changes nothing**: an item in the trash stays there and is marked *In trash*. Swipe up to leave it there, or left to take it out, which a short message confirms. Can be repeated to the beginning |
| D3b | Undo | Tap **Undo**. Takes back your last decision, wherever you are now, and returns to that item. Can be repeated back to where this review started. A message says when the trash changed |
| D4 | Order | A month from the list runs from its first day to its last. *Recents*, *All items* and most categories run newest first. *Longest videos* and *Largest files* run biggest first |
| D5 | Always from the start | Opening a month starts at its first item. Items already in the trash are skipped |
| D5b | Continue | If the first open item is further on, a button offers **Continue at 143 of 310**. It disappears once you swipe, and doesn't show if you picked an item yourself. Also in **···**. Progress belongs to each item, so new photos with old dates are open, and jumping ahead skips nothing |
| D5c | Skip kept items | A switch in **···**. When on, items you already kept are passed over everywhere, except when you pick the starting point yourself |
| D6 | Position | "12 of 80" under the title. |
| D7 | Jump | Tap the title to see the whole set as a grid, with the current item outlined. Tap any item to go there. You can also select several there |
| D8 | Date, time and facts | Above the card: "Dec 14, 2026 at 4:20 PM", and below it small labels: file size, and *In trash*, *Burst · 14*, *Screenshot*, *Screen recording* or *Panorama* when that applies |
| D9 | Favourite, album | On the date line. The album button adds the item to your own albums, takes it out again, or makes a new album. Albums used last come first |
| D9a | ··· menu | **Share**, **Info**, and where they apply **Make Smaller** (videos), **Keep Only the Photo** (Live Photos) and **Choose Frames** (bursts). Below that, for the whole set: Continue, Show the month, Reverse Order, Skip Kept Items, Start Over (forgets what was kept in this set) |
| D9b | From a grid | Tapping an item in any grid opens it here, in the order of that grid. After closing, the grid shows the place you ended on |
| D10 | Full screen | Tap the card for the large view (section 6). On closing, the deck continues from the last item looked at. Items you paged past count as reviewed |
| D11 | Videos | Play automatically without sound, and repeat. The next video is prepared ahead, so it starts at once. If autoplay is switched off in iOS, a tap starts them. Play/pause, position slider, sound button |
| D12 | Live Photos | Show a short glimpse of movement. Hold the photo or tap **Live** to play in full |
| D13 | iCloud | Photos load on their own, with a note while only a preview is there. Photos are requested at screen size, not full size. If one fails, a **Try again** button appears. Videos load on their own too, also over mobile data if Photos allows that, and start before all of it has arrived. In Low Data Mode a video in iCloud waits for a tap |
| D14 | The end | "June 2025 is done". Offers the next older month, the trash if something of this set is in it, and Done. Only Undo stays below, since nothing is left to decide |

**How a swipe is judged**

| Value | Setting |
|---|---|
| Distance to keep / to queue | 90 / 95 points |
| Flick | The speed on release counts as extra distance (0.15 seconds' worth) |
| Too short to count | Under 20 points, however fast |
| A busy moment | If the phone stutters and iOS reports a whole swipe at once, it still counts |
| Diagonals | One direction must be 1.15 times the other. In between, nothing is chosen and the card springs back |
| Change of mind | Moving back towards the middle faster than 100 points per second cancels it. A finger drifting as it lifts doesn't |
| Go back | 30% of the screen width, or a flick |

The card follows the finger in any direction and tilts up to 10°. Moving up, a red *Trash* badge fills in. Keeping has no badge. Once letting go would count, the matching button below lights up. The phone taps lightly once letting go would count, and more softly if you move back and it no longer would. The next card can be swiped before the last one has left the screen.

**Smoothness.** A thrown card leaves at the speed of the finger. Pictures are decoded away from the main thread, saving and counting wait until the card has left, and only cards that can be seen are drawn. Hold the version number at the bottom of Insights to see how many frames came late, separately for dragging and for after letting go.

---

## 6. Large view

Only for a closer look. Opens from the item view and from the trash.

| # | Feature | Behaviour |
|---|---|---|
| V1 | Page | Swipe sideways through the same set |
| V2 | Zoom | Pinch or double-tap, up to 6×. A sharper image loads when you zoom |
| V3 | Header | Date, time and position |
| V5 | Trash, heart | At the top right. Tap again to take the item out |
| V8 | Playback | Same controls as in the item view |
| V9 | Hide controls | Tap once |
| V9b | Sideways | Turn the phone to see wide photos and videos larger. Only this screen turns |
| V10 | Close | Button or drag down |

### 6b. Making things smaller

Open it from **···** or the size label in the item view, by holding a video in any grid, or for several videos at once with **Select**.

| # | Feature | Behaviour |
|---|---|---|
| S1 | Choices | Up to three, each with an estimated size: **High quality** (same resolution), **Balanced** (at most 1080p) and **Smallest** (at most 720p). Only choices that save at least a fifth are offered. A compact video gets none |
| S1b | Several at once | The same choices with the total size before and after. Each video goes only as far as asked, and those that are compact already are left alone. Says so if the free space may not be enough |
| S1c | Live Photos | **Keep Only the Photo** copies the photo as it is, without its movement and sound |
| S2 | What stays the same | Date, time and time zone, place, camera details, file name, file type (MOV, MP4 or M4V), length, frame rate, rotation, HDR colours, sound, favourite, and your own albums |
| S3 | What happens | iOS can't replace a video in place. The app saves a second, smaller video and puts the **original in the trash by itself**. Space is only freed once the trash is emptied and Recently Deleted is cleared |
| S3b | In the background | Choose a size and carry on. A ring beside the trash button shows the progress and turns into a green tick. Tap it for the list, where each one can be stopped, and tap a finished one to compare it with its original. They wait in line, also after the app was closed. If the phone gets hot, the next one waits until it has cooled down |
| S4 | Safety | The new file is read back before it is saved. If it is incomplete or not clearly smaller, nothing changes. Stopping also changes nothing. If the original was edited in the meantime, nothing is saved. A video that is still being made smaller can't be deleted |
| S5 | Not possible | Slow motion, cinematic and spatial videos, because they would lose their effect. The sheet says so |
| S6 | Good to know | Uses HEVC, the format iPhones record in. PhotoChute has to stay open. If you leave it, the current video may start again when you come back. For a video in iCloud the sizes are rough until it has been loaded. Edits made in Photos become permanent in the smaller video, and the sheet warns about that. In Photos it counts as newly added, but sorts by its original date |

### 6c. Similar photos and bursts

| # | Feature | Behaviour |
|---|---|---|
| M1 | Groups | Photos taken within a minute of each other **that also look alike**. Compared on the phone, newest first, and shown as they are found. The result is kept, so later visits are quick |
| M2 | Compare | One large photo at a time, with a strip of all of them. Zoom works. **Keep this one** marks it, and one button then says exactly what will happen: "Keep 1, trash 2". Undo is offered afterwards |
| M3 | Looks best | A star on the one with open eyes, sharp faces and sharp detail, but only where the difference is clear. **Nothing is chosen in advance** |
| M4 | Not similar | Hold a group, or use **···**, and it never comes back |
| M5 | Bursts | The same screen for the frames of a burst. Frames you keep become photos of their own and the rest goes to the trash |

---

## 7. Photos and Albums tabs

| # | Feature | Behaviour |
|---|---|---|
| L1 | Photos | Every item in one grid, newest first, with month headings that stay in view. Months have their own list on Review |
| L2 | Scroll handle | Appears at the right edge while scrolling. Drag it to move through years quickly, with the month shown beside it |
| L3 | Tile size | Pinch for 2, 3, 5 or 7 columns. The choice is remembered |
| L4 | Marks on tiles | Video length, heart, and a red bin for items in the trash. Hidden at 7 columns, except the bin. *Largest files* and *Large videos* show the size instead of the length |
| L5 | Select | Tap **Select**, then tap or slide across items. Zooming with two fingers never selects. **Select All** takes everything shown. Then share, favourite, add to an album, make smaller or send to the trash, with Undo |
| L6 | Long press | Review that month (Photos tab), Share, Add to Album, Make smaller (videos), Favourite, Move to trash |
| L7 | Review these | Every grid has a button to swipe through exactly those items |
| A1 | Main categories | Cover cards: Favourites, Videos, Screenshots, Live Photos |
| A2 | Media types | Screen recordings, Portraits, Panoramas, Bursts, Selfies, RAW. Empty ones are hidden |
| A3 | My albums | Your own albums, also empty ones. Items can be added and taken out (D9) |

---

## 8. Insights tab

Each card says its main point in words, and most lead to items you can review.

| # | Card | Contents | Opens |
|---|---|---|---|
| I0 | Space saved | What making videos and Live Photos smaller has brought: space saved, how many, and the average reduction. Counted once the originals are deleted. What still waits in the trash is named separately | – |
| I1 | Library | Total items and size, split into videos, photos, Live Photos and screenshots. Two bars compare their share of the **items** with their share of the **space** | Each category |
| I2 | Good places to start | **Similar photos. Screenshots over a year old. Videos under 3 seconds. Screen recordings. Videos over 100 MB.** Count and size of each, hidden when empty | Each set |
| I3 | Largest files | Top five photos and videos, and **See all by size** | Item view, or a grid sorted by size |
| I4 | Largest months | The five months that take the most space | Each month |
| I5 | Years | Bar chart per year, by number of items or by space. Tap a year | That year |
| I7 | Worth a look | Busiest day, longest video | That day, item view |
| I8 | Deleted | Total deleted through the app and its approximate size | – |

- Space saved is not counted again under *Deleted*. Videos made smaller in 1.5 aren't included, because the app didn't write that down yet.
- Cards about size appear once every size is known, so their order doesn't change while you look.
- Counts appear at once. Sizes are read in the background and then kept, so later visits are faster.

---

## 9. Trash

| # | Feature | Behaviour |
|---|---|---|
| C1 | Always there | The button at the top right shows the count, and is filled in when something is in it |
| C2 | Contents | Grid with the number of items and total size. Tap one to view it |
| C3 | Put back | Arrow on each tile, or **Put All Back** in **···**, with Undo |
| C4 | Favourites warning | Says how many favourites are included |
| C4b | Bursts | A burst is deleted whole, including the frames Photos hides, except frames you picked yourself. The trash says how many extra frames that is |
| C5 | Empty | One red button, then one iOS question for the whole batch |
| C6 | If you refuse, or it fails | Everything stays in the trash |
| C7 | If iOS doesn't answer | After 15 seconds the screen can be closed again |
| C8 | Remembered | The trash survives closing and updating the app |

---

## 10. Design

**Principles:** the photo is the only colourful thing on screen; one meaning per colour; the same item looks and behaves the same everywhere; anything that deletes takes two steps.

### Colour (dark appearance only)

| Colour | Hex | Used for |
|---|---|---|
| Canvas | `#131313` | Background |
| Surface | `#222222` | Cards, rows, buttons |
| White | `#FFFFFF` | Text, main button on a screen |
| Subdued | `#A6A6A6` | Secondary text |
| Light red | `#FF5C5C` | The trash symbol, and the sign while swiping up |
| Green | `#30D158` | Keep, finished |
| Dark red | `#C81E23` | *In trash* marks, buttons that move to the trash, and the final delete button. White text on it |
| Blue | iOS blue | Selected tiles |
| Soft colours | yellow, mint, sky, lilac, rose, aqua, sand | Tiles on the home screen, with dark text. The same colours stand for videos, photos, Live Photos and screenshots in Insights |
| Pink | iOS pink | A favourite's heart |

### Type, shape and symbols

- The rounded version of the iPhone's own font (San Francisco), and its text styles. Most text follows the text size set in iOS.
- Numbers that change use equal-width digits, so they don't jump.
- Rounded corners: 28 points for the swipe card, 26 for the main covers, 24 for insight cards, 18 to 22 for rows and buttons, 12 for anything inside those. Grid tiles are square, edge to edge, with 2-point gaps.
- Apple's own symbols throughout. The bin is always the trash.
- The space around a photo on the card is filled with a soft blur of the photo itself.

### Motion and touch

- Cards move with springs, keep the finger's speed and ask for 120 frames per second on iPhones that have it. The card area never changes size while swiping. Buttons dip slightly when pressed.
- Light taps when a swipe would count, when going back and when changing tile size.
- With *Reduce Motion* on, cards fade instead of flying, and Live Photos don't start on their own.

### Accessibility

- The card has VoiceOver actions for Keep, Put in the trash, Go back and Undo, and is read out with type, date and time.
- Buttons without text have spoken names, headings are marked as such, and years in the chart can be opened with VoiceOver. Main controls are at least 44 points high.
- Every tab and the item view are checked at a very large text size.

---

## 11. Data, privacy and known limits

**Stored on the phone**

| What | Why |
|---|---|
| Trash list, kept items, photos marked as not similar, unfinished compression, deleted and saved totals | To survive a restart. If the file can't be read it is set aside, not overwritten |
| File sizes, and how alike photos are | To avoid working them out again. iOS may clear this |
| Tile size, skipping kept items, albums used last | Your last choice |

The app sends nothing to any server of its own. iOS itself may fetch originals from iCloud, and map images from Apple in the info sheet.

**Known limits**

1. **File sizes are approximate.** They are read in a way Apple may not officially support on every iOS version, so an update could stop it. The app then shows no size. A size includes the video part of a Live Photo and any edited version.
2. **Space isn't freed at once.** Deleted items stay in Recently Deleted for about 30 days.
3. **iCloud:** with *Optimise iPhone Storage* on, a size is that of the original, not of what the phone holds.
4. **Shared albums and hidden photos** aren't included.
5. **Similar photos** are found by an estimate. Some groups will be wrong, which is why nothing is chosen for you.
6. **English only**, with dates and numbers in your region's style. Dark only, iPhone only.
7. **Free Apple ID:** the app has to be refreshed with Sideloadly every 7 days.

**Testing**

- Automatic tests run on every change to the code: 43 checks of the logic (including a damaged save file, 50,000 made-up items, and videos whose details must survive), and 12 walks through the real app: swiping, looking back, undo, continuing, jumping, turning, zooming, making a video smaller, similar photos, albums, Live Photos, sharing, insights, large text and real deletion.
- They use an iPhone simulator on iOS 26 with 20 items.
- **Not tested automatically:** iOS 18 and 27, very large libraries, iCloud-only items, battery use, heat, bursts, how good the choice of the best photo is on real pictures, and how a swipe feels in the hand.

---

## 12. What comes next

Nothing is planned until you have tried 1.6. **Possible later:** light appearance, iPad.

**Left out on purpose**

| Idea | Why |
|---|---|
| Streaks, goals, scores | They push people to delete faster rather than better |
| "Clean everything" in one tap, chosen for you | The common complaint about cleaner apps is losing something that mattered |
| Animated "scans" and paywalls | They add nothing |
| Widget | Needs a shared storage area that a free Apple ID with Sideloadly doesn't get |
| Making ordinary photos smaller | Saves little and costs quality every time |
| Merging exact duplicates | Photos already does this well, in its own Duplicates album |
| A list of all blurry photos | Too many false alarms, such as portraits and motion |

---

## 13. What became of the second audit

| Audit point | Result |
|---|---|
| Swipes: work on the main thread, throw speed, hidden cards | Done, with a way to measure it (section 5) |
| Videos: load the next one ahead, two players | Done (D11) |
| Progress as a date loses items | Done. Every item is remembered by itself (D5b) |
| A swipe that can't be carried out still flew away | Fixed. It is checked before the card leaves |
| Large view and item view got out of step | Fixed (D10) |
| Compression could hang, or never stronger than asked | Fixed, both with tests |
| Compression: heat, free space, edited videos, restart | Done (S1b, S3b, S4, S6) |
| Several videos at once | Done (S1b) |
| Similar photos, bursts, add to album | Done (6c, D9) |
| Undo after bulk actions, Select All, Put All Back | Done |
| End screen, first-use hint, large text, VoiceOver | Done |
| Raise the minimum to iOS 18 | Done |
| Idle timer, background time, 10-bit video, original file name, album order after compression, cleaning up temporary files | Were already there in 1.5 |
| Orange for the trash, a Keep badge, fewer coloured tiles, other tabs | Not followed, because you asked for the opposite |
| Closing the item view by swiping down | Not done. It would sit right beside the most important swipe |

---

## 14. Questions for the next audit

1. Are the swipes smooth now? If not, is it the drag, the moment you let go, or the next photo appearing? Swipe about fifty times, then hold the version number in Insights and send what it says.
2. Are the similar groups right for your photos? Too many, too few? Does the star agree with you?
3. Is **Continue** clear, or does it get in the way?
4. Do the albums button and the **···** menu have what you use most?
5. Is anything slow or wrong with your full library?

| Feature no. | What you noticed | What you expected | How important (1–3) |
|---|---|---|---|
| | | | |
