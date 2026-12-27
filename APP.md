# PhotoChute 1.9: features and design

A full description of the app as it is today, written so that someone who has never seen the code can audit it. Section 11 lists the known limits, section 12 what comes next, section 13 what changed since 1.8, and section 14 gives space for feedback. Features have numbers (R1, D4 …) so feedback can point at them.

| | |
|---|---|
| **What it is** | An iPhone app for cleaning up the photo library by swiping |
| **Version** | 1.9.0 (build 11) |
| **Runs on** | iPhone, upright (the large view also turns sideways), iOS 18 or later |
| **Built with** | SwiftUI for screens, UIKit for the card, grid and large view, Apple PhotoKit for the library, Apple Vision to compare photos (on the phone) |
| **Outside code** | None. No accounts, ads, analytics, tracking or servers |
| **Install** | Unsigned `.ipa` from GitHub Actions, signed and installed with Sideloadly |

---

## 1. The idea

1. You look at one photo or video at a time.
2. **Swipe left** to keep it. **Swipe up** to put it in the *trash*, a waiting list. **Swipe right** to look at the one before.
3. Nothing is deleted until you open the trash and empty it. iOS then asks once for the whole batch.
4. Deleted items go to *Recently Deleted* in the Photos app, where iOS keeps them for about 30 days.

**What is remembered:** the trash, every item you kept, photos you marked as not similar, unfinished and failed compression, and totals of what was deleted and saved. A month still opens at its first item. Continuing is offered, never forced.

---

## 2. Map of the app

```
Welcome (first launch only)
└─ Tabs
   ├─ Review    → Item view
   │             → Videos: what they take, and what could be saved
   │             → Similar photos → Compare → the next group
   │             → hold a month → Grid → Item view
   ├─ Photos    → Item view
   ├─ Albums    → Grid → Item view
   └─ Insights  → Grid → Item view

From everywhere:     Trash button (top right) → Trash → Large view
While making things smaller: ring beside it → list → compare with the original
Before making a video smaller: try pieces → compare them → choose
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
| R2 | Coloured tiles | A sideways row: **On This Day** (same date in earlier years), **Screenshots**, **Videos** (section 6b), **Similar photos**, **Random**, **All items**. With counts where they are known. Hidden when empty |
| R1 | Recents | Large card with the newest photo. Opens the last week of photos, newest first. If nothing is from this week, it is the last week that has something |
| R0 | Notice before the end | Only during the last day of a free Apple ID's 7 days: when the app stops opening, and what to do (I10) |
| R1b | Continue | A second large card for the month you started last and haven't finished: "Continue June 2025, 40 of 310 reviewed". Shows only the items that are still open. Not there if no month is half done |
| R3 | Months | Small covers, four in a row, January to December under each year, with name and count. A bar shows how many of its items you have reviewed, in any order and from any screen, and a green tick means all of them. Tap to start at the first day |
| R4 | Browse a month | Hold a month for **Browse as Grid** and **Newest First**, and **Continue** if it is half done |

A month's cover is chosen automatically: not a screenshot if possible, then a favourite, then a landscape photo.

---

## 5. Item view (swiping)

From top to bottom: close button, title with position, trash button; date line with heart, add to album and **···**; the card; playback controls if needed; three buttons. A line explains the gestures until you have swiped ten times.

| # | Feature | Behaviour |
|---|---|---|
| D1 | Keep | Swipe left or tap **Keep** |
| D2 | Put in the trash | Swipe up or tap **Trash**. The card shrinks towards the trash button |
| D3 | Look back | Swipe right. Shows the previous item you kept and changes nothing. **What is in the trash has left the deck**, so swiping passes over it in both directions. Can be repeated to the beginning |
| D3b | Undo | Tap **Undo**. The only way back to something you just put in the trash. Takes back your last decision and returns to that item. Decisions about several items, such as a burst, are taken back in one step. A message says when the trash changed |
| D4 | Order | A month from the list runs from its first day to its last. *Recents*, *All items* and most categories run newest first. *Largest files* runs biggest first, and *Videos* starts with the one that would save the most |
| D5 | Always from the start | Opening a month starts at its first item. Items already in the trash are skipped, unless you tap one in a grid on purpose |
| D5b | Continue | If the first open item is further on, a button offers **Continue, 28 left**. From then on **only those 28 are shown, in both directions**: nothing you decided before comes up when you swipe back. What you keep after that can be looked back at, until the next time you continue. **Show All Again** in **···** brings everything back, and so does picking an item from the grid. The button disappears once you swipe, and doesn't show if you picked an item yourself. Also in **···**. Progress belongs to each item, so new photos with old dates are open, and jumping ahead skips nothing |
| D6 | Title and position | "12 of 80" under the title. In *All items* the title is the month of the item on screen |
| D7 | Jump | Tap the title to see the whole set as a grid, with the current item outlined. Tap any item to go there. You can also select several there, or show only some of them (L8) |
| D8 | Date, time and facts | Above the card: "Dec 14, 2026 at 4:20 PM", and below it small labels: file size, and *In trash*, *Made smaller*, *Has a smaller copy*, *Live*, *Burst · 14*, *Screenshot*, *Screen recording* or *Panorama* when that applies. Four can be tapped: a video's size opens the compression choices, *Live* offers to keep only the photo, *Burst* opens its frames, and *In trash* takes the item out again |
| D9 | Favourite, album | On the date line. The album button adds the item to your own albums, takes it out again, or makes a new album. Albums used last come first |
| D9a | ··· menu | **Share**, **Info**, and where they apply **Make Smaller** (videos), **Original and Copy** (videos that exist in both versions), **Keep Only the Photo** (Live Photos) and **Choose Frames** (bursts). Below that, for the whole set: Continue, Show the month, Reverse Order. Undo still works after those. **Start Over** is red, in a part of its own, and first asks, saying how many items would be forgotten. It can be undone |
| D9c | Info | Date, time, file name, dimensions, size and a map of the place. For videos also length and **frame rate**, such as "60 fps" or "240 fps, slow motion", and whether it was made smaller or could be. On iOS 27 also caption, keywords and stars, if there are any |
| D9b | From a grid | Tapping an item in any grid opens it here, in the order of that grid. After closing, the grid shows the place you ended on |
| D10 | Full screen | Tap the card for the large view (section 6). A video carries on where it was, with the same sound setting. On closing, the deck continues from the last item looked at. **Paging past something there doesn't count as reviewed** |
| D11 | Videos | Play automatically without sound, and repeat. The next video is prepared ahead, so it starts at once. If autoplay is switched off in iOS, a tap starts them. Play/pause, position slider, sound button |
| D12 | Live Photos | Show a short glimpse of movement. Hold the photo or tap **Live** to play in full |
| D13 | iCloud | Photos load on their own, with a note while only a preview is there. **If iOS only ever sends the preview, it is asked again, and then the card says so**, because a blurry preview could make you trash a sharp photo. Photos are requested at screen size, not full size. If one fails, a **Try again** button appears. Videos load on their own too, also over mobile data if Photos allows that, and start before all of it has arrived. In Low Data Mode a video in iCloud waits for a tap |
| D14 | The end | "June 2025 is done", with how many were kept, how many are in the trash and how much space those would free. Offers the next older month that isn't finished, or the newest one if there is no older one, the trash if something of this set is in it, and Done. Only Undo stays below. If you jumped ahead, it says how many are not decided yet, and **Go to what's left** shows only those. After a part of a month, such as its videos, it offers the rest |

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
| V1 | Page | Swipe sideways through the same set. Opened from the item view, it passes over what is in the trash. Opened from the trash, it shows all of it |
| V2 | Zoom | Pinch or double-tap, up to 6×. A sharper image loads when you zoom. A note says when the full photo is still coming from iCloud, and **Try again** appears if it fails |
| V2b | Film strip | A row of small pictures at the bottom. Tap one to go there. Disappears with the other controls, and when the phone is held sideways |
| V3 | Header | Date, time and position |
| V5 | Trash, heart | At the top right. Tap again to take the item out |
| V7 | Compression | For a video, a line says whether it was made smaller, how much could be saved, or that it is compact already. Tap it for the choices |
| V8 | Playback | Same controls as in the item view |
| V9 | Hide controls | Tap once |
| V9b | Sideways | Turn the phone to see wide photos and videos larger. Only this screen turns |
| V10 | Close | Button or drag down |

### 6b. Making things smaller

Open it from **···** or the size label in the item view, by holding a video in any grid, on the Videos page, or for several videos at once with **Select**.

**One video**

| # | Feature | Behaviour |
|---|---|---|
| S1 | It looks first | Three to six short pieces from all over the video are made smaller and compared with the original. A few seconds, longer for 4K. A video in iCloud first shows estimates, and **Load it and look first** loads it for that |
| S1a | Choices that promise quality | **Best quality:** as small as possible while it looks the same. **Smaller** (suggested): the same resolution, and may be slightly softer. **1080p:** only for larger videos, with an honest word for how it looks: *Looks the same*, *Slightly softer* or *Clearly softer*. Each with its size. There is no 720p any more |
| S1d | Leave it alone | If even the gentlest way would show, or would save less than a fifth, it says **Already compact** and offers nothing |
| S1e | See it before you decide | **Compare them with the original** plays the tried pieces. The original is on the left of a line and the copy on the right. Drag the line, zoom in, pause, and switch between the choices |
| S1f | After trimming | An edited video keeps its uncut version in the library. If what you see is much smaller than that, **Only what you see** keeps just that part, without any loss |
| S1g | Warnings | ProRes, subtitles and chapters, cinematic focus, edits that become permanent, and videos that were made smaller before |

**Several at once**

| # | Feature | Behaviour |
|---|---|---|
| S1b | One choice, judged one by one | You choose *Best quality* or *Smaller* once. **Every video is tried and gets its own setting.** Those that would suffer are left as they are, and the list says which and why. Before you start, it shows the estimated total, how many have to be loaded from iCloud and how much that is, and whether there is enough free space. ProRes videos and those with subtitles are left out, because that needs a decision of its own |
| S1c | Live Photos | **Keep Only the Photo** copies the photo as it is, without its movement and sound. It says how many have edits, which become permanent in the copy |

**What happens then**

| # | Feature | Behaviour |
|---|---|---|
| S2 | What stays the same | Date, time and time zone, place, camera details, file name, file type (MOV, MP4 or M4V), length, frame rate, rotation, HDR colours, sound, favourite, and your own albums. Spatial sound keeps its second track, the link between the two, and the notes that Photos needs for Audio Mix. On iOS 27 also caption, keywords and stars, as far as iOS lets apps write them |
| S3 | The original | iOS can't replace a video in place. The app saves a second, smaller video and puts the **original in the trash by itself**. Space is only freed once the trash is emptied and Recently Deleted is cleared |
| S3b | In the background | Carry on using the app. A ring beside the trash button shows the progress and turns into a green tick, or a sign if something didn't work. Tap it for the list: what each one is doing, how much was saved, the time left, and **Stop all**. One message at the end says what was saved in total. They wait in line, also after the app was closed |
| S3c | Compare | Tap a finished one to switch between **Smaller** and **Original**. Zoom and the moment in the video stay the same. Always in full quality |
| S3d | After leaving the app | **On trial, iOS 26 and later.** The work goes on after you leave, and iOS shows its progress on the Lock Screen. iOS may stop it at any time, and then the current video starts again when you come back. Can be switched off in the list. Hold the version number in Insights to read what iOS did |
| S4 | The check at the end | The finished video has to have the full length, all of its tracks and a picture everywhere. Then **pictures from up to twelve places in it are compared with the original.** If it looks worse than promised, it is made once more with more room. If that doesn't help, or less than 15% would be saved, the copy is thrown away and the original stays |
| S4b | When something goes wrong | Nothing changes, and a plain sentence says why. Failed ones stay in the list, also after a restart, until you tap **Try again** or remove them. If iOS doesn't hand over a video, it is asked once more, and then the next one goes on. No wait lasts longer than two minutes without a sign of life from iOS |
| S4c | Full or hot iPhone | With a full iPhone the work waits: "Empty the trash to go on". It carries on by itself after that. If the phone is hot, the next one waits until it has cooled down |
| S4d | Closed or changed in between | If the app is closed at the moment of saving, it recognises the copy next time instead of making a second one. If you edited the original in the meantime, nothing is saved. A video that is still being worked on can't be deleted |
| S5 | Cinematic videos | Possible. The library keeps two versions of them, and the finished one, with the blur in it, is made smaller. **The focus can't be changed any more in the smaller one**, only in the original while you have it |
| S5b | Not possible | Slow motion and spatial (3D) videos, because they would lose their effect, and Log videos, which are made for editing. The page says so |
| S6 | Good to know | Uses HEVC, the format iPhones record in. On iOS 18, PhotoChute has to stay open. Edits made in Photos become permanent in the smaller video. In Photos it counts as newly added, but sorts by its original date |

**Changing your mind**

| # | Feature | Behaviour |
|---|---|---|
| S8 | Original and Copy | In **···** of either one, while both exist: their sizes, **Compare**, and **Use the original again**, which brings the original back and puts the copy in the trash |
| S8b | Putting an original back | If its smaller copy is still there, the trash asks: **Only the Original**, or **Both** |
| S8c | Copies from the old 720p choice | The Videos page lists them once. If the original still exists, **Make Better** makes a new copy that keeps more detail, and the old one goes to the trash |

**The Videos page** (tile on Review, or Albums → Videos)

| # | Feature | Behaviour |
|---|---|---|
| S7 | On top | How many videos there are, what they take, about how much could be saved, and one button that selects all with lots to save |
| S7a | Labels | **Lots to save** (half or more), **Some to save**, **Already compact**, **Made smaller**, and why a video isn't possible. A "~" means that it is an estimate from length, resolution and frame rate. It turns into a measured value once the video was looked at. The same labels are in *Largest files* and in the large view |
| S7b | Order | Most to save first. It stays still while labels are worked out |
| S7c | Show only | Buttons for each label. Copies whose original was deleted before 1.8 can't be recognised, and count by their size alone |

**How it judges what you would see.** Both pictures are reduced to the same size and compared by how much of the detail is still there, and how much of it is in the right place.

This was set with 24 real videos (4K and 1080p: sports, everyday scenes, how-to), hundreds of copies from Apple's encoder on a Mac, and VMAF, a well-known measure made from the opinions of many people (100 = no difference):

| Choice | Worked for | Saved, in the middle | Average VMAF | Lowest | Lowest at phone distance |
|---|---|---|---|---|---|
| Best quality | 13 of 24 | 33% | 95 | 89 | 99.6 |
| Smaller | 20 of 24 | 58% | 90 | 84 | 97 |
| 1080p, only from 4K | 9 of 11 | 81% | 84 | 78 | 99 |

- Those videos were first made as large as an iPhone would record them. What yours save can differ.
- The short pieces told the truth: 42 of 43 finished videos looked as good as promised, and their size was within 3% of the promised one. The other one looked worse, was noticed by the check at the end (S4), and was thrown away.
- Trying a video took 3 to 14 seconds on that Mac. How long your iPhone needs isn't measured yet.
- No measure is perfect, which is why you can compare the pieces yourself before you decide (S1e).

### 6c. Similar photos and bursts

| # | Feature | Behaviour |
|---|---|---|
| M1 | Groups | Photos taken within a minute of each other **that also look alike**. Compared on the phone, newest first, and shown as they are found. The result is kept, so later visits are quick. Photos that couldn't be read, mostly because they are only in iCloud, are counted below the list and tried again after a day, or when you tap **Try now** |
| M2 | Compare | One large photo at a time, with a strip of all of them. **Zoom in once and every photo shows the same spot.** **Keep this one** marks it, and one button then says exactly what will happen: "Keep 1, trash 2". The next group follows by itself, with Undo, which also brings back what you had ticked. The title says how many groups are left |
| M3 | Looks best | A star on the one with open eyes and sharp detail, but only where the difference is clear. If most of them show the same people, the sharpness of the faces counts, not of the background, and a photo where a face can't be made out doesn't win. People far behind don't count. **Nothing is chosen in advance** |
| M4 | Not similar | Hold a group, or use **···**, and it never comes back |
| M5 | Bursts | The same screen for the frames of a burst. If you keep one or more frames, those become photos of their own and the other frames go to the trash. Undo takes all of it back at once |

---

## 7. Photos and Albums tabs

| # | Feature | Behaviour |
|---|---|---|
| L1 | Photos | Every item in one grid, newest first, with month headings that stay in view. Months have their own list on Review |
| L2 | Scroll handle | Appears at the right edge while scrolling. Drag it to move through years quickly, with the month shown beside it |
| L3 | Tile size | Pinch for 2, 3, 5 or 7 columns. The choice is remembered |
| L4 | Marks on tiles | Video length, heart, and a red bin for items in the trash. Hidden at 7 columns, except the bin. *Largest files* shows the size instead of the length |
| L5 | Select | Tap **Select**, then tap or slide across items. Zooming with two fingers never selects. **Select All** takes everything shown. Then share, favourite, add to an album, make smaller or send to the trash, with Undo |
| L6 | Long press | Review that month (Photos tab), Share, Add to Album, Make smaller (videos), Favourite, Move to trash |
| L7 | Review these | Every grid has a button to swipe through exactly those items, without what is in the trash already |
| L8 | Show only some | Buttons above a month, year, day, album or category: **Not decided, Videos, Photos, Live Photos, Screenshots**. Only those that tell some of its items apart. Reviewing then goes through just these, and the title says so: "July 2024, videos" |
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
| I2 | Good places to start | **Similar photos. Screenshots over a year old. Videos under 3 seconds. Screen recordings.** And **Make videos smaller**, which opens the Videos page. Count and size of each, hidden when empty | Each set |
| I3 | Largest files | Top five photos and videos, and **See all by size** | Item view, or a grid sorted by size |
| I4 | Largest months | The five months that take the most space | Each month |
| I5 | Years | Bar chart per year, by number of items or by space, and the busiest day. Tap either | That year or day |
| I8 | Deleted | Total deleted through the app and its approximate size, and the free space on the iPhone now | – |
| I9 | Backup | **Save backup** writes what you kept, the trash and the totals to a small file, wherever you like. **Restore** adds a file to what the app knows: decisions made since then stay. On another iPhone, items are recognised by their exact time, size and length. Those that can't be told apart are left out, and it says how many. If the file can't be opened, it says that too | Files |
| I10 | Stops opening in … | Only if the app was installed with a free Apple ID, whose signature lasts 7 days: when that ends, and a switch for a reminder a day and six hours before. Below it stands when the next one comes, or why there is none | – |

- Space saved is not counted again under *Deleted*. Videos made smaller in 1.5 aren't included, because the app didn't write that down yet.
- Until every size is known, grey outlines keep the place of the cards about size, so nothing jumps.
- *Largest files* leaves out what is in the trash already.
- Counts appear at once. Sizes are read in the background and then kept, so later visits are faster.

---

## 9. Trash

| # | Feature | Behaviour |
|---|---|---|
| C1 | Always there | The button at the top right shows the count, and is filled in when something is in it |
| C2 | Contents | Grid with the number of items and total size, **the latest first**. **···** changes that to *Largest*, which also shows sizes, or *Date Taken*. Tap one to view it |
| C2b | Several at once | **Select**, tap some or all, and **Put back 3**, with Undo |
| C2c | Free space | How much is free on the iPhone now |
| C3 | Put back | Arrow on each tile, or **Put All Back** in **···**, with Undo. An original whose smaller copy still exists brings up a question (S8b) |
| C4 | Favourites warning | Says how many favourites are included |
| C4a | Albums warning | Says how many items are in your own albums, since they disappear there too |
| C4b | Bursts | A burst is deleted whole, including the frames Photos hides, except frames you picked yourself. The trash says how many extra frames that is |
| C4c | The last version | If the smaller copy of a video is gone, its original is the only one left. Emptying then asks whether to keep it |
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
- Every tab and the item view are checked at a very large text size. At the largest sizes, months are shown two in a row instead of four.

---

## 11. Data, privacy and known limits

**Stored on the phone**

| What | Why |
|---|---|
| Trash list, kept items, photos marked as not similar, unfinished compression, which videos are smaller copies, deleted and saved totals | To survive a restart. If the file can't be read it is set aside, not overwritten |
| File sizes, frame rates, what trying a video has shown, and how alike photos are | To avoid working them out again. iOS may clear this |
| Tile size, order of the trash, albums used last, the reminder | Your last choice |
| The last eight notes about work after leaving the app | To find out whether that works. Only on the phone |

The app sends nothing to any server of its own. iOS itself may fetch originals from iCloud, and map images from Apple in the info sheet.

**Known limits**

1. **File sizes are approximate.** They are read in a way Apple may not officially support on every iOS version, so an update could stop it. The app then shows no size. A size includes the video part of a Live Photo and any edited version.
2. **Space isn't freed at once.** Deleted items stay in Recently Deleted for about 30 days.
3. **iCloud:** with *Optimise iPhone Storage* on, a size is that of the original, not of what the phone holds.
4. **Shared albums and hidden photos** aren't included. If you hide an item in Photos, what you decided about it is kept.
5. **Similar photos** are found by an estimate. Some groups will be wrong, which is why nothing is chosen for you.
6. **English only**, with dates and numbers in your region's style. Dark only, iPhone only.
7. **Free Apple ID:** the app has to be installed again with Sideloadly every 7 days. The progress stays, as long as the app isn't deleted in between.
8. **Free space** is what iOS reports, including what it would clear by itself. It can differ from the number in Settings.

**Testing**

- Automatic tests run on every change to the code. There are 87 for the logic and for real compression with Apple's encoder on a Mac, and 21 walks through the app on a simulator, by touch.
- **Trouble is played through on purpose:** iOS that never hands over a video, iOS that only sends a small preview of a photo, a full iPhone, a damaged copy, a copy that turns out too bad, a list of 200 videos, stopping at any time, and closing the app again and again, also right after a copy was saved.
- They use an iPhone simulator on iOS 27 with 21 items. The large view, compression and similar photos also run on iOS 26, and swiping, albums, media and the Videos page on iOS 18, the oldest version supported.
- **Not tested automatically:** real cinematic videos, **Make Better** for old 720p copies (S8c), compressing with the app closed, the reminder arriving on a real iPhone, very large libraries, iCloud-only items, battery use, heat, bursts, real spatial sound, how good the choice of the best photo is on real pictures, and how a swipe feels in the hand.

---

## 12. What comes next

| Idea | What it would do |
|---|---|
| Decide on compression with the app closed | On trial since 1.8 (S3d). What your iPhone reports decides whether it stays, gets better or goes. The hidden report behind the version number goes with it |
| Backup by itself | Save the file regularly without asking. A free Apple ID can't use iCloud directly, so this needs a folder you choose once |
| Your ideas | From using 1.9 |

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

## 13. What changed in 1.9

**Compression**

| Point | Result |
|---|---|
| 720p looked too bad | Gone. The suggested choice keeps 4K |
| One fixed setting for every video | Gone. Each video is tried first (S1), and you can look at the result before you decide (S1e) |
| The finished copy was only checked for length, tracks and size | Its pictures are compared with the original too (S4) |
| *Not made smaller* said nothing about whether it is worth it | New labels: lots to save, some to save, already compact (S7a) |
| **Found while testing:** with a fixed size to aim for, Apple's encoder wasted a lot of space on some videos | It now gets a quality to keep instead of a size to fill, so hard scenes get more room and easy ones less. The size is then measured on the pieces, not guessed |
| One silent answer from iOS could block all compression | Time limits everywhere, one more try, and the next one goes on (S4b) |
| Copies that saved only 5% were accepted | At least 15%, or nothing changes |
| Failed ones disappeared with the list | They stay until you deal with them (S4b) |
| A full iPhone made a long list fail one by one | It waits and carries on by itself (S4c) |
| Technical error texts | Every one is a plain sentence |
| 100 videos, 100 messages. No Stop all, no time left | One message, both added (S3b) |
| Putting an original back left both versions | It asks (S8b) |
| ProRes, subtitles and chapters were lost without a word | Warnings (S1g) |
| A trimmed video still takes its full space | **Only what you see** (S1f) |
| A copy made smaller twice said the size of the first copy | It remembers the first original |

**The rest of the app**

| Point | Result |
|---|---|
| A photo could stay on its blurry preview without a word | It asks again, and then says so (D13) |
| Sharing could wait forever | Time limit, and Cancel really stops it |
| The question about the last version might not appear while a page was closing | It waits until it can be seen. Nothing is deleted without an answer |
| A backup file that can't be opened did nothing | A message (I9) |
| This description promised that a copy is read back, and a two-minute limit, where that wasn't quite true | Both are true now (S4, S4b) |

**Taken out:** *Smallest (720p)*, the tiles *Longest videos* and *Short videos*, *Videos over 100 MB*, the switch *Skip Kept Items*, and the card *Worth a look*. Their useful parts are on the Videos page and in the card with the years.

---

## 14. Questions for the next audit

1. Make a 4K video of your own smaller with **Smaller**. Can you see a difference on your iPhone if you don't zoom in?
2. Does it take too long to try a video before the choices appear? About how long, and how long is the video?
3. Is anything called *Already compact* where you would have wanted to save space, or the other way round?
4. Hold the version number in Insights and send what it says. It tells what iOS allowed after leaving the app, how smooth the swipes are, and whether your iPhone's encoder takes the better setting.
5. Make a cinematic video smaller. Does the copy look right, with the blur in it?
6. After making a video with spatial sound smaller, does **Audio Mix** still appear in Photos?
7. Did the reminder before the 7 days end arrive?

| Feature no. | What you noticed | What you expected | How important (1–3) |
|---|---|---|---|
| | | | |
