# Crossbar — in-client verification

Everything the devcontainer cannot prove. `busted`, `luacheck` and `stylua` are
green, and none of them exercise Windower's `require`, the real `texts`/`images`
libraries, the prim layer, the keyboard/mouse hooks, the DAT reader, or FFXI
itself. This is the list that has to be walked in a live Windower/FFXI client
before the component can be called done.

Gathered from the milestone acceptance lines and the per-milestone open items in
[crossbar.md](crossbar.md); organised by what a player would do in one sitting,
not by milestone.

**The behavioural half of this list now lives in
[crossbar-testplan.md](crossbar-testplan.md)**, as tick-boxes ordered so the
sections build on each other. Every BLOCK check below has a row there, and
its section O carries the readings that settle the open questions. This
file stays as the reasoning: what each answer would mean, and what the code
does in the meantime.

Items marked **BLOCK** are blocking: if one of them fails the addon is unusable and
nothing further on the list is worth running. Everything else is a confirmation —
a failure is a defect to fix, not a stop-the-world.

---

## 1. Load and smoke test

| # | Do | Correct looks like | If it fails |
| --- | --- | --- | --- |
| 1.1 **BLOCK** | `//lua load xivhud`, then `//hud` | The command list prints. `<addon>/load.log` records every load step, `addon_path`, and each `create_dir` result | The main chunk died part way and no handler after it registered. Read `load.log`; drop an empty `safe_mode` file beside it to load the framework and commands without components or the render loop, and bisect from there |
| 1.2 **BLOCK** | Watch the load for the asset check | No `missing texture` lines. The crossbar samples ~35 of its ~1,300 icons | A texture path that does not exist fails **silently** — the prim draws nothing. A missing sample means the packaged `assets/` tree is incomplete |
| 1.3 **BLOCK** | `//lua reload xivhud` while the crossbar is up | Bar comes back, keys still blocked, no orphan prims left behind, no keybind lost | CB2's acceptance. A handler that does not survive a reload means every code change costs a client restart |
| 1.4 | `//hud list` | `crossbar` listed with a headline plus one line per anchor (`main`, `wxhb_left`, `wxhb_right`, `indicator`) | The multi-anchor path in `core.describe` is not being taken |
| 1.5 | Log in, check `data/<Character>/crossbar/` | `<MAIN>.lua` written on the first binding; `SHARED.lua` when a shared set is written. `data/<Character>/crossbar.lua` holds the component config | The directory store (touchpoint 5) is not reaching disk. Note `files.new():write()` is **not** what writes here — plain `io.open` is |
| 1.6 | **Prim budget.** Play normally with the crossbar shown, then `//hud hide crossbar`, and compare frame rate | No measurable difference | The resting inventory is 365 prims (244 images + 121 texts), built in the factory at `core.register` time - before login, not at attach - and merely hidden, so the cost is there from load whether or not the bar is shown. Edit mode adds to it: the binder builds its own prims on open and destroys them on close, so measure with the binder shut. Its window grew on 2026-08-22 (920x600 at 18pt, ~20 rows a column) and its three steps SHARE one set of row prims rather than holding one each. If the resting cost is real, the fallback is destroy-when-off, confined to the widget's build/refresh |
| 1.7 | Trigger a cutscene (status 4) and a zone change **while holding a side key** | HUD hides; on the way back nothing is stranded — no side lit, no trigger stuck down, no key still swallowed | The suppression re-enable handshake (`show()` re-reads `hold_state()`) is not firing. A stranded "down" makes the bar unusable until a reload |
| 1.8 | Log out and back in; log in as a second character | Bindings and layout follow the character; nothing renders while logged out | Character scoping is per name only — the component waits for the rest itself |

## 2. Input map

The keys were verified free and takeable in the 2026-08-16 spike. What is
unverified is the **wired component** behaving the same way.

| # | Do | Correct looks like | If it fails |
| --- | --- | --- | --- |
| 2.1 **BLOCK** | Press each of `;` `'` `\` `` ` `` `=` in normal play | Nothing reaches the game — no chat line opens, no game function fires | Blocking is `return true` on an unchorded key; if one leaks, that key cannot be one of ours and the map moves again (two designs already died here) |
| 2.2 **BLOCK** | Press `1`–`8` with nothing held | The number row reaches the game exactly as usual (macro palette, menus) | The slot keys are being latched when they should not be. This makes the game unplayable, not just the addon |
| 2.3 **BLOCK** | Open the chat box and type `;`, `'`, `\`, `` ` ``, `=`, `1`–`8` | Every character lands in the message; no slot fires, no side lights | The `chat_open` guard is not reading. `windower.ffxi.get_info()` is called inside a `pcall` for exactly this reason |
| 2.4 **BLOCK** | Reach every hold state: `;` / `'` / `\`+`;` / `\`+`'` / `;`then`'` / `'`then`;` | Six distinct states; the panel moves to match | The whole input model. Include the **re-press** case: `;`↓ `'`↓ `;`↑ `;`↓ must land on `expanded_rl` — "first" means first of the *currently held* pair |
| 2.5 | Hold `` ` `` and press a slot button | Jumps to that set (1–8). Tap `` ` `` alone cycles instead | Jump asks only that no side is held at the slot key's press edge; cycle dies if a side overlapped the hold at any point |
| 2.6 | Hold a side, then tap `` ` `` | Nothing happens — the switch is inert while a side is held | |
| 2.7 | Hold `\` and tap `` ` `` with no side held | The draw toggle fires (sword on / disengage / dismount) | |
| 2.8 | Alt-tab away mid-hold, come back | No side is lit, nothing is stuck down, the next press behaves | `focus_lost` clears held state and latches; without it the client returns with a phantom hold |
| 2.9 | Enter `//hud layout`, press the five dedicated keys, then `1`–`8` | The five stay blocked (no chat log opening while placing anchors); the number row falls through; nothing fires; CTRL still frees the drag | Pinned 2026-08-16: core keeps *delivering* keyboard events during layout mode and the component is what goes inert |
| 2.10 | `//setkey e down`, `//setkey ctrl down`, `//setkey 1 down` (release each) | The client reacts as if the key were pressed | The **key-name spellings** residue — the docs say "most key names can be easily guessed" and link no mapping. Wrong spellings silently do nothing, which is how the `open` chord entries would fail |
| 2.11 | Fire an `open equipment` slot and watch the chat/console | The equipment window opens and nothing echoes | The injected-key echo residue (open question 1a). An echo is cosmetic but noisy |

## 3. Display and layout

| # | Do | Correct looks like | If it fails |
| --- | --- | --- | --- |
| 3.1 **BLOCK** | Log in with the crossbar visible | The XHB sits on screen, correctly laid out, inactive | CB4's acceptance |
| 3.2 **BLOCK** | Hold a side key | A panel draws behind that side's eight slots; releasing clears it | |
| 3.3 | `//hud crossbar wxhb on` / `off` | On: both bars rest on screen. Off: the WXHB appears only while its gesture is held — and it still appears on the gesture either way | |
| 3.4 | Hold both side keys | Expanded Hold replaces the XHB and WXHB, centred on the XHB's anchor; releasing one drops straight to the side still held | Expanded replaces rather than adds, so a leak here doubles what is on screen |
| 3.5 | `//hud layout`, then drag and wheel-scale each of the four anchors | Each moves and scales independently; right-click toggles the whole widget, not one anchor; everything persists immediately and survives a reload | CB3's acceptance. **Watch for stutter while dragging** - the crossbar is the only widget where a drag is expensive: core's per-move apply pushes scale and position for all four anchors, then the preview flag, then `show()`. The widget lays out only the moved anchor's groups and no-ops every push that changes nothing (an unchanged pos or scale, a preview flag that has not flipped, a `show()` on a widget already visible), and `refresh()` writes visibility only where it changed. That takes one mouse move from 8530 prim calls to 433 - all of it the moved anchor's own slots being laid out - but only a live client can say whether 433 a move is smooth. Also confirm parambar, giltracker, targetbar, equipviewer and the partylist trio still drag exactly as before |
| 3.6 | Put an action with a long recast on a slot and use it | The radial sweep tracks the recast; the number reads down; the slot dims while unusable | The denominator is the largest recast *observed* for that slot, so a bar that loads mid-cooldown starts full rather than guessing |
| 3.7 | Bind an item you have never had on screen before | The icon appears within a frame or two; `<addon>/cache/items/<item_id>.bmp` is written | Extraction is queued one icon per frame and a failure is abandoned for the session. A wrong `game_path` looks exactly like "no icons ever appear" — `//hud crossbar` cannot report it, so check the file |
| 3.8 | Press a bound slot | The press flash draws; the action fires | |
| 3.9 | Look at the whole thing at default scale | Labels, costs and counts are legible; the panel placement is sane | Panel placement is a **draft to tune in-client** (CB8), not a settled number |

## 4. Binding — CLI and binder

| # | Do | Correct looks like | If it fails |
| --- | --- | --- | --- |
| 4.1 **BLOCK** | Bind all eight slots of one side and press each | Each fires the action it shows | CB5's acceptance |
| 4.2 **BLOCK** | Make a binding, change job, change back, `//lua reload xivhud` | The binding is exactly where it was | CB7's acceptance. The whole model is per main job and lives in the directory store |
| 4.3 | `//hud crossbar list` | Every stored layer for the job, with its source tag, the live one marked where more than one exists | |
| 4.4 | `//hud crossbar share 6 on` on a job whose set 6 already holds bindings | The shared copy takes over and the reply says this job's own set 6 is dormant; `share 6 off` brings it back unchanged | Dormancy is by design — nothing is merged and nothing is deleted |
| 4.5 | `//hud crossbar copy <JOB>` | This job's bindings are replaced wholesale, no undo | Destructive by design; confirm it does not touch the shared store |
| 4.6 | Cycle with `` ` `` after `//hud crossbar cycle <set> drawn\|sheathed\|both\|none` | Empty sets are skipped; engaging in game brings up the drawn rotation; a mob dying does **not** drop it; `draw` returns you to sheathed | Weapon state is the component's own state machine with a one-way game trigger |
| 4.7 | Fire `draw` from a slot, from `//hud crossbar draw`, and from the `\`+`` ` `` gesture | Identical behaviour: sword on with no command sent, disengage, dismount when mounted | **The disengage spelling is unverified** — `/attack off` is the expected form (~80%); `/attack` bare may also toggle. Type both by hand first. Whichever proves reliable wins |
| 4.8 **BLOCK** | `//hud crossbar edit`, then build the SCH layout entirely by mouse | Click a slot → one window opens dead centre on `pick a layer`; click a layer row → `pick an action`, and a context row previews that context; click an action → `pick a target` (or a bind outright, for a type that takes none); click a target → bound, echoed, back to `pick a layer` | CB8's acceptance: the binder is the primary authoring surface. Rewritten as one window over three steps 2026-08-22. Used on `2f4540d` (2026-12-13, by the chat echoes): eight hotbar slots bound inside two edit modes, seven to thirty seconds apart, Meditate and Sekkanoki onto `sub:SAM` on a DRK, and a Drain III on the crossbar whose `auto tier` toggle was then clicked (12-13 21:35, and both again on 12-15 20:22) |
| 4.9 **BLOCK** | In the binder, look for **Refresh III** and the other merit spells | They are listed and they bind | The defect that drove Kevin off the reference fork. Merit spells encode their requirement above the level cap; ours admits them on the **main** job |
| 4.10 | Hover a slot and a catalog entry | The window's right-hand **details column** gives name, type, target, MP/TP cost, a spell's base cast and recast times (no cooldown left), SC property; a slot adds its owning layer and what it covers. It re-reads as the cursor moves between them | Resolves from known data only — no game description text exists to show. It was a floating tooltip until 2026-08-22 and is now part of the one window |
| 4.11 | The two surviving drag gestures: slot→slot, slot→empty screen | Whole-stack swap, and clear-the-cursor's-layer-only. A drop on the window cancels quietly. With no layer selected, slot→empty does nothing. A catalog entry dragged onto a slot does **nothing** - drag-to-bind went with the wizard | The asymmetry is deliberate: moving a button takes everything, deleting touches one plane. Used on `2f4540d` (2026-12-13): 16 crossbar swaps and eight hotbar swaps a second or two apart inside edit modes, between sets as well as within one (`swapped set 2 left slot 6 with set 5 right slot 5`). None from one bar to the other |
| 4.11a | Drag the window by its title strip, push it at each screen edge, then reload and reopen | It moves, stays fully on screen, and opens where you left it | Stored per character in the component's own config as `binder_pos`; clamped both when dragged and when read, since a position saved at another resolution would strand it |
| 4.11b | With the binder open, tap `` ` `` and then hold it over a number | The set cycles and jumps - edit mode lets the switch through - and an open window is put away as the set changes | The window remembers the address it was opened on, so it must not survive a set change |
| 4.12 | While the binder is up, hold a side key and press slot keys | Nothing happens — no side lights, no slot fires, the bar holds still under the window. The set switch is the one exception (4.11b) | The machine keeps tracking keys; only the widget's reaction is suppressed |
| 4.13 | Enter `//hud layout` with the binder open | Edit mode closes and layout mode takes the mouse; `//hud crossbar edit` is refused while layout mode is on | The two must never contend for the mouse |
| 4.14 | Gain Light Arts, then Addendum: White | The overridden slots swap as each context activates, and swap back when it drops | CB7's acceptance, the scenario the layer stack exists for |
| 4.14a | On SCH, bind one slot in `klimaform`, `firestorm` and `dark-arts`. Cast Klimaform, then Firestorm, then Dark Arts; then swap Firestorm for Firestorm II | Klimaform's binding, then Firestorm's over it, then Dark Arts' over both; Firestorm II keeps the `firestorm` layer live. `context list` shows all nine storm-family entries on SCH main or sub, none on any other job | The Storm II ids (589-596) come from the spells resource's `status` field, not from a client. A storm cast on you by a party SCH while you are not SCH switches on no layer: the family is scoped to SCH main or sub |
| 4.14b | On WAR/SAM holding a great axe, `//hud crossbar edit`, click a slot. Open `subjob >` -> `WHM`, bind a white magic spell; open `weapon >` -> `Sword`, bind Savage Blade; open `job specific >` -> `SCH` -> `Storms >` -> `firestorm`, bind something. Then sub WHM, equip a sword, change to SCH. Repeat the edit window at a 720-line and a 2160-line UI | The window fits the screen at every size, always 25 rows; the first step reads base, subjob >, weapon >, job specific >; the WHM layer offers the WHM spells you know and WHM's abilities (Divine Seal) up to your master-level subjob cap, and none of SAM's (no Hasso); the Sword layer offers every sword weaponskill (Savage Blade among them) though a great axe is in hand, and no other layer offers a Weapon Skills category at all; `//hud crossbar bind 1L1 ws "Savage Blade"` binds on the Sword layer whatever is in hand; each pick previews the bar as if that subjob were worn, that class held or that storm up, and the header names it; each bind lands only when that subjob, class or job is really in use. `//hud crossbar context list` on WAR/SAM still lists no SCH context | `context=sub:whm` / `context=wpn:sword`, the preview, the 0x061 master level (and its cache across a `//lua reload`), the job ability table's ids and levels and the scaled window are unverified in a client |
| 4.14c | Log in or `//lua reload` without zoning, then open the exp bar and the binder's `subjob >` menu | The exp bar shows your numbers at once and the subjob cap matches your master level, both read from the 0x061 cached under `cache/packets/<Character>/` the last time you played that job | The cache file is hex text; whether the client's own last 0x061 survives a reload, and so whether the cache is even needed there, is unverified |
| 4.14d | On COR with a sword and a gun, `edit`, click a slot: `weapon >` -> `Marksmanship`, bind Leaden Salute; `weapon >` -> `Sword`, bind Savage Blade on another slot and something on the same slot. Then swap the gun for a bow, then back | The Marksmanship layer lists the marksmanship weaponskills; Leaden Salute shows while the gun is on and goes with it, and comes back with it; on the slot both layers bind the sword's shows | The ranged slot's class and its 0x050 (slot 2) are unverified in a client |
| 4.14e | On RDM/SCH, `//hud crossbar edit`, click a slot: look at `base`, `weapon >` -> `Sword` and `job specific >` -> `SCH` -> `light-arts`; then `//hud crossbar bind 1L2 ja Penury` and `//hud crossbar list` | Base and the Sword layer offer no SCH ability (no Penury, no Stratagems); light-arts and `subjob >` -> `SCH` do; the subjob and weapon rows read `SCH`, `Sword` (no `sub:` / `wpn:`), while the header still says `SUB:SCH`; the bind replies `bound 1L2 context=sub:sch to ja Penury` and the slot fires as /SCH | The job ability table matching the client's names; Penury firing from the sub layer |

## 5. Skillchains

| # | Do | Correct looks like | If it fails |
| --- | --- | --- | --- |
| 5.1 | Open a real skillchain window on a mob | The indicator tracks it — waiting colour, then open colour, then gone | CB6's acceptance. Fed by parsed `0x028` packets on the existing chunk dispatch; the deprecated `action` event is deliberately not used |
| 5.2 | With a window open, look at a bound weaponskill | Its icon becomes the property it *would* form right now; a WS you cannot pay for shows it dimmed with the TP cost still up | |
| 5.3 | Same for a bound job ability and a bound pet ability (blood pact) | Same behaviour | The fork addresses these by recast id and its JA slots can never light; ours keys by ability id |
| 5.4 | Let the window close without using it | The indicator clears itself | Every bar carries a duration+grace expiry, so a finish the stream never delivers still clears |

## 6. Warp, roulette, counters and openers

| # | Do | Correct looks like | If it fails |
| --- | --- | --- | --- |
| 6.1 | `//hud crossbar warp` with a Warp Ring in inventory | The press names the item and says it is equipping first; the ring goes on (re-sent about once a second if something else swaps it off first - `gs disable` cannot stop a swap already in flight); once the extdata gives a real reading it says the wait's length, counts only the last five seconds, and the ring fires; the GearSwap slot is re-enabled | Test **all four exits**: success, the 30-second give-up, `/heal` mid-wait (now cancels the warm-up too and releases the slot - it never used to), and a zone or logout mid-wait (a logout now says `warp dropped - <item>` rather than going silent). A leaked `gs disable` silently breaks the player's gear swaps. On `2f4540d` over 2026-12-13 to 12-17: 19 presses, 17 of them `warp with Warp Ring - equipping it first.` and `ready in 8 seconds`, 15 trips zoned 24 to 29s after their first press, and two more presses were made while one of those was being used. **Two were lost to a lock** (12-13 19:35:21 and 12-16 21:16:19): the use went as the warm-up ended, 1.80s after a spell of GearSwap's finished and 1.56s after one was interrupted, the game said "Unable to use item.", the addon said nothing more, and a second press warped. The use is sent without asking the queue (queue plan, section of 2026-12-13 to 12-18). **Since 2026-12-18** a use that comes due while the action queue is busy waits for it to be free, with nothing said, and goes ahead of what the queue holds; never free by the wait's deadline, it is given up as `warp abandoned - <item> never found the bar free` (queue plan row 66). Unverified in a live client |
| 6.2 | `//hud crossbar warp` as BLM with MP, and with nothing at all | Casts Warp / Warp II; with nothing available it says what is missing rather than failing silently | |
| 6.3 | `//hud crossbar warp all` on two characters running XIVHud | Both warp; the receiver does not re-broadcast | The IPC message is namespaced so a real MyHome neither triggers nor is triggered by us |
| 6.4 | `//hud crossbar mr`, twice | Mounts a mount you actually own, then dismounts | |
| 6.5 | Main SCH and RDM/SCH | The stratagem count draws on the sixteen stratagem abilities and reads correctly, including the job-point sixth charge on main SCH only | The fork read SCH level from the main job only, so /SCH never drew |
| 6.6 | Main NIN and a job with /NIN, with and without master tools | Counts read; green above fifty of the plain tool, yellow when the master tools get you there, red otherwise; a zero count crosses the slot out. On /NIN the master tools are **not** counted | |
| 6.7 | COR with cards and Trump Cards | Same behaviour on the Quick Draw shots | See open question B below before trusting the /COR case |
| 6.8 | Bind and fire every `open` target: `map`, `equipment`, `inventory`, `case`, `sack`, `satchel`, `wardrobe`…`wardrobe8`, `quests`, `linkshell`, `flist` | Each opens its screen | Two are key-event entries (`equipment` = Ctrl+E, `inventory` = Ctrl+I) and assume the client's default keyboard bindings; Kevin has only gotten *some* game UI to open this way. The slash entries (`/map`, `/quest`, `/sea all linkshell`, `/flist`) fail **silently** if the command word is wrong |
| 6.9 | `//hud crossbar mr`, then (separately) `warp`, resting with `/heal` before each fires | Each says `... in 5 seconds. /heal to cancel.` then `4...` down to `1...`, fires on the fifth second, and resting instead cancels it with `<action> cancelled.` and fires nothing | The resting cancel keys off the **player status number**, which is question G below. If `/heal` does not cancel, that number is wrong - nothing else in the feature depends on it |
| 6.10 | The same countdown against a zone, a death, a job change and a cutscene, and a second press mid-count | Every one of them cancels and says so; a second press replaces the first, and only the newer action goes | A countdown that survives any of these fires into a moment that has gone - the defect the whole feature exists to prevent |
| 6.11 | `//hud crossbar warp` with a ready Warp Ring, then again as BLM with MP | The ring goes straight to the equip-and-wait with **no countdown** (its own enchantment is the wait) - narrated by the poll instead: which item at the press, its length once the extdata gives a positive reading, then the last five seconds; the spell counts down first, and names only the trip (`Warp in 5 seconds...` - the spell rung carries no name of its own, so it never says `Warp II` even when that is the one cast) | The skip is decided from the ladder's rung, so a ring that suddenly counts down means the rung is being misread. A GearSwap set landing on the ring's slot in the same breath as the press (`gs equip sets.engaged; hud crossbar warp`) used to leave the ring un-equipped forever while the wait read a bagged ring's stale extdata; the poll now checks the item is actually EQUIPPED before reading anything off it and re-sends the equip about once a second until the give-up deadline |

## 7. The action service, the hotbar and the skillchain component (2026-09-06)

| # | Do | Correct looks like | If it fails |
| --- | --- | --- | --- |
| 7.1 | `//hud warp`, `//hud mr`, `//hud sneak`, `//hud invisible`, `//hud draw` from the console | Each does what `//hud crossbar <verb>` did; `//hud crossbar warp` answers the crossbar's unknown-verb hint | The verbs are core's now (`lib/actionbar/service`); a hint from the crossbar means the passthrough won |
| 7.2 | `//hud draw` from the console, then engage a mob, then `//hud draw` again | The crossbar's sword and BOTH bars' rotations follow one state: drawn lights the sword and lands each bar on its first drawn set; the second `draw` sends `/attack off` | Weapon state is the service's; a bar reads it back each tick (`bar.sync_weapon`) |
| 7.3 | `//hud delay 2`, then `//hud copy` this character onto another and read them there | It reports and writes `data/<Character>/core.lua` at once; `//hud slot` does NOT switch them; the copy carries it | It lives in core.lua beside `snap` and `hideCutscene`, outside every slot |
| 7.4 | `//hud warp all` between two clients on THIS build | Both warp; the receiver does not re-broadcast | The IPC string is `xivhud warp` now; an alt on the older build hears nothing |
| 7.5 | Hold `;` and press `1` with the hotbar on; release; press bare `1`; press CTRL+`1` | The crossbar fires alone on the chord; the bare key fires nothing and reaches the game (2026-10-09: the bare row is nobody's); CTRL+`1` fires row 1 AND the game's macro (expected - keep those macros inert) | Core hands a later component the block an earlier one took; the crossbar is registered first |
| 7.6 | ALT+`1`, SHIFT+`1`, CTRL+ALT+`1` | Row 2, row 3, and nothing at all (CTRL+ALT is assigned to no row) | Whether ALT chords reach the addon is unobserved - the crossbar never used ALT |
| 7.7 | CTRL+`1` with the chat box open, in layout mode, in edit mode, and with `//hud hide hotbar` | Every key reaches the game; nothing fires | Guards in `components/hotbar/input.lua` |
| 7.7b | `//hud hide hotbar bar1`, then CTRL+`1`; `//hud show hotbar bar1`, then CTRL+`1` again | Hidden, nothing fires and the chord reaches the game (the game's macro, if any); shown, row 1 fires again. The same with `bar2` under ALT | `row_hidden` in `components/hotbar/input.lua`, over the per-anchor switch (2026-10-09) |
| 7.8 | `//hud show hotbar bar2` ... `bar8`; `//hud hotbar bar3 rows 2`, `rows 5`, `rows 10` | Rows appear where the defaults stack them; a reshape re-lays the same row in place; `//hud list` shows the new footprint next time it is asked; a row reshaped at the screen edge can hang off it until dragged (the statusbar's limitation) | ~90 prims per row, 720 with all eight on; whether that is felt is the resting-cost question |
| 7.9 | `//hud hotbar bind 3:7 ma Cure <t>`, `//hud hotbar list 3`, `//hud hotbar bar2 bind 3:8 ...` | The bind lands in `hotbar/<JOB>.lua` under `sets[3].row[7]`; the listing prints `3:7`; the row word in front of `bind` is refused | The hotbar's files are its own; a crossbar set and a hotbar set are different things |
| 7.10 | Open a skillchain window with the crossbar hidden | The `skillchain` component's bar tracks it on its own anchor; `//hud hide skillchain` takes it down; `//hud list` shows five crossbar anchors and one `skillchain` placement | The crossbar's `layout.lua` may still carry a `skillchain_indicator` entry - dead weight, expected |
| 7.11 | `//hud spd` and `//hud sc` | speedcheck and the skillchain component respectively | Aliases moved 2026-09-06 |
| 7.12 | `//hud layout` with the hotbar on, then leave it | Entering builds the seven hidden rows in ONE frame (about 640 prims); leaving tears them down on the next tick; watch for a hitch on the way in | The lazy build keeps the resting cost down; the burst is the price of force-showing every anchor for the drag |
| 7.13 | CTRL+Up, CTRL+Down with the hotbar on | Row 1 moves to the next / previous set of the rotation; the game's macro set changes too (expected); a bare arrow still turns the camera; `//hud hotbar cycle back` does the same from the console | The chord cannot be kept from the game; the number row's own caveat |
| 7.14 | `//hud hotbar bar1 rows 10` and `rows 5` | The set number sits clear above slot 1 (a 14pt digit is reserved 20px, an estimate); if it still touches, `LABEL_HEIGHT` in components/hotbar/render.lua is the knob | Reported over slot 1 at 18px on 2026-09-06 |

## 8. The edit binder's parent-menu families (2026-09-07)

The picker offered a MENU entry (`Stratagems`, `Waltzes`, `Blood Pact: Rage`)
and could not reach what is behind it. Sixteen families now open a submenu.
Row 8.2 is the one that matters most: the whole design turns on whether the
client enumerates a family's children or only its parent, and nothing here can
answer it.

| # | Do this | Expect | Notes |
| --- | --- | --- | --- |
| 8.1 | On SCH, `//hud crossbar edit`, click a slot, a layer, then `Job Abilities` | `Stratagems` opens the STRATAGEMS, it does not go to the target step; `Accession` is in the list and binds | The defect this section exists for (Kevin, 2026-09-07): the menu used to bind `/ja "Stratagems"`, which the game refuses |
| 8.2 | Count what that submenu holds on a level-99 SCH, then on a low-level one | SIXTEEN either way if the client reports only the parent 223; exactly what the character has learned if it reports the children | **The one unverified premise of the change.** The rule is correct on both answers, but the observable behaviour differs sharply. Whichever it is, record it - it also settles the SMN and BST cases below |
| 8.3 | Same on COR (`Phantom Roll`, `Quick Draw`) and RUN (`Rune Enchantment`, `Ward`, `Effusion`) | Each opens its own children | Upstream reads rolls and shots off the client but stratagems off a static table, so these two families may well answer differently from 8.2 |
| 8.4 | Same on DNC (`Waltzes`, `Sambas`, `Jigs`, `Steps`, `Flourishes I/II/III`) | Seven menus, each opening its own children; none of the seven binds | Missed on the first pass - the resource names them in the PLURAL. Confirm the client actually lists these parent ids |
| 8.5 | Same on SMN and BST (`Blood Pact: Rage`/`Ward`, `Ready`) | Each opens its children, bound as `/pet` and firing | The long-list case: 91 pacts and 120 ready moves if the client reports only the parents. Kevin accepted that 2026-09-07 - this is where to say whether it is actually usable |
| 8.6 | On a job with a pet, look for `Pet commands` in `Job Abilities` | It is NOT listed; Fight, Heel, Sic, Deploy and the maneuvers are | 55 is a menu with no submenu of its own |
| 8.6a | Bind a maneuver on PUP (or Fight on BST) from the picker and press it | It fires | **A behaviour change outside this feature's purpose.** These thirty `PetCommand` abilities bound as `/ja` before and bind as `/pet` now - the resource's `prefix` and upstream both say `/pet`, but whether `/ja` was broken is unverified and the game may accept both. If `/pet` fails here, restrict the prefix derivation to family CHILDREN and leave the flat list on `ja` |
| 8.6c | On SMN, bind a blood pact and watch the slot's recast arc, then press one while the 1-hour is down | The arc follows the PACT's recast | `render.lua` records that pacts share recast id **0** with the level-1 SP abilities. If that holds, a pact slot dims on the SP timer while the 1-hour is down. Raised in review, ~50%: nobody has read `ability_recasts[0]` for a pact in a client |
| 8.7 | Open a submenu, then change job or SUBJOB without closing the binder | The window drops back out of the submenu, and the listing behind it is the new pair's | Three review rounds found strands here. The catalog is scoped to the job PAIR, so the rebuild compares both halves now (2026-09-07); comparing the main job alone left a departed subjob's spells and abilities in the picker - a pre-existing bug the submenu inherited |

## 9. The reraise ladder (2026-10-09)

`//hud reraise` (and a slot bound `reraise`): spell, then Wh. Rarab Cap +1,
then consumable, then the rest of the gear (cap added 2026-12-05: its exact
resource name, its warm-up, and whether a never-spent piece decodes with
charges left are all unread). Everything else below was read off Windower's resource data; none of it has
been watched in a client. Rows 9.3 and 9.5-9.7 assume no Wh. Rarab Cap +1 is ready
(none owned, or on recast), or the cap goes first.

| # | Do this | Expect | Notes |
| --- | --- | --- | --- |
| 9.1 | WHM99 with Reraise IV learned: `//hud reraise` | `/magic "Reraise IV" <me>` | Reraise IV is a job-point gift (`levels = {[3]=100}`); whether `get_spells` lists a gift as known is unverified. If it never casts IV, that is why |
| 9.2 | The same WHM level-synced below 99 | Reraise III (or the highest tier the synced level reaches), never IV | Assumes `main_job_level` reports the synced level and gifts are off below 99 |
| 9.3 | SCH with Reraise III known: Light Arts only, then Addendum: White, then Enlightenment | An item (or `no way to reraise right now`), then Reraise III, then Reraise III | The gate is `requirements` bit 4 on the spell resource, read as "SCH needs an Addendum" |
| 9.4 | SCH/WHM with no Addendum up | Reraise (I), through the WHM sub | A WHM main or sub needs no Addendum |
| 9.5 | WHM silenced (or muted) with a Hi-Reraiser in the inventory | `/item "Hi-Reraiser" <me>` | Every ladder now passes spells by under silence/mute - sneak and invisible too (expect the jig or the oil) |
| 9.6 | No spell, no consumable, a Reraise Earring in a wardrobe | `gs disable ear1`, the earring goes on, about 30s later `/item "Reraise Earring" <me>`, then `gs enable ear1` | The 30s warm-up is the resource's `cast_delay`; the give-up bound is 40s, the Tavnazian Ring's. If it says it took too long, the warm-up is longer than that |
| 9.7 | Own a Reraise Ring with its 20h recast clear AND an earring | The ring goes first | Kevin's order: the ring recharges, the others spend a charge |
| 9.8 | THF (not on the Reraise Gorget's job list) whose only reraise is the gorget | `no way to reraise right now`, the neck slot untouched | Reads the item's `jobs` as a bitfield or a set; if the gorget is equipped anyway, the shape is neither |
| 9.9 | Press `//hud reraise` again once Reraise is on | `Reraise is already active`, nothing sent | Buff 113, one id for every tier |
| 9.10 | Own a Wh. Rarab Cap +1, enchantment ready, plus a Hi-Reraiser; no spell: `//hud reraise` | The cap goes on, its warm-up is waited out, then `/item "Wh. Rarab Cap +1" <me>`; the Hi-Reraiser is untouched | Added 2026-12-05, all unread: the exact resource name (a miss skips the rung SILENTLY - expect the Hi-Reraiser then), the warm-up against the 40s bound (`needs more than 40 sec` means it is longer), and whether a never-spent piece decodes with charges left. Seen on `2f4540d` (2026-12-13 00:21:32, DRK/SAM in Sheol: Gaol, by the chat log): `enchanted item with Wh. Rarab Cap +1 - equipping it first.`, `Wh. Rarab Cap +1 ready in 30 seconds. /heal to cancel.`, the countdown from 00:21:57, the use at 00:22:04 and Reraise on at 00:22:12, the Hi-Reraiser untouched. So the name resolves, the warm-up is 30s and inside the bound, and a cap with its enchantment ready reads as ready. The next two presses, at 00:37:28 on RDM and 00:53:38 on BLU, used a Hi-Reraiser and then a Reraiser: the cap passed by, most likely as spent, though nothing says why. Seen again on 2026-12-18 20:24:01 (DRK): `ready in 30 seconds`, the use left 31s after the press, five of GearSwap's Trust casts having gone by in the warm-up without restarting it, and Reraise was on at 20:24:41 |
| 9.11 | Silent Oil only in the satchel, inventory with room, no sneak spell, jig or tool: `//hud sneak` | One oil moves to the inventory and `/item "Silent Oil" <me>` follows within a second, nothing said in chat | Added 2026-12-12, all unread: `windower.ffxi.get_item(bag, slot, 1)` moving ONE, the bags' `res.bags` names (`Satchel`, `Sack`, `Case` - a miss passes the rung by silently), and how long the move takes against the 5s give-up (`Silent Oil never arrived`). First run on the build (`2f4540d`, 2026-12-12): 14 Silent Oils, 14 Prism Powders, a Hi-Reraiser and a Reraiser used, and no `never arrived` or `inventory full` line in chat. A pull writes nothing unless it fails, so the logs cannot say whether any of them came out of a bag. The day after (2026-12-13): eight more Silent Oils and eight more Prism Powders, and again no failure line. **Confirmed by count** (2026-12-12 to 12-18): his own bag searches (findAll) at 12-12 22:02, 12-14 19:44 and 12-18 20:16 each found every Silent Oil and Prism Powder in the satchel and none in the inventory - 108 and 72, then 35 and none, then 54 and 65 - and the logs show 73 oils and 72 powders used between the first two and 42 and 31 between the last two, across purchases of 61 and 96 (12-14 19:45): every one accounted for, so all 218 came out of the satchel. The press made with no powder left anywhere said `no way to invisible right now` (12-14 19:43:45). No `never arrived` and no `inventory full` line. Not seen: the sack, the case, a ninja tool, and how long a move takes |
| 9.12 | As 9.11 with the inventory full | `Silent Oil is in your satchel - inventory full`, nothing moved | Whether `get_items(0)` carries `max` and `count`; without `max` the pull is tried and gives up |
| 9.13 | NIN with Sanjaku-Tenugui only in the sack: `//hud sneak`; then with only Shikanofuda there | One tool moves, then `/ninjutsu "Monomi: Ichi" <me>` | The cast going straight after the move lands |
| 9.14 | Queue on, oil and powder both only in the satchel: sneak, then invisible as soon as the oil is used | The powder's use waits out the oil's lock and is accepted | From bar slots: the use is pressed into the queue when the item lands, and a ladder pressed while the first pull is still out answers `item already in progress`. Typed, `//hud invisible` is never held. In the first run on `2f4540d` (2026-12-12) Prism Powder was pressed inside the oil's lock four times, held (`hold Prism Powder`), released 1.00s after the oil's finish and accepted each time - out of the inventory or a bag, the log does not say. A fifth time the day after (2026-12-13 13:19:04). With row 9.11 confirmed those were pulls out of the satchel. Over 2026-12-13 to 12-18: 19 more powders and 12 oils held in a lock and released at its end, each accepted. Once the held oil was replaced by the powder pressed behind it (`dropped Silent Oil: replaced by Prism Powder`, 12-13 19:26:48), so an oil was pulled and not used |

## 10. Typed screen openers (2026-12-06)

An opener with a slash command (the wardrobes, `case`, `sack`, `satchel`,
`quests`, both linkshell lists, `flist`, `map`) is typed into the chat line and
sent with an Enter key, `type /wardrobe3;wait 0.1;setkey enter down;wait
0.1;setkey enter up`, and never handed to `input`. Sent with `input` the client
crashed eight times (2026-11-24 to 12-06): seven on a bag's item list and once
on `/map`, the pad's Back. The two dumps kept (12-05 `/wardrobe3`, 12-06 `/map`)
each show the command running on a thread started from Windower's Hook.dll
while the game's main thread faulted in the same structure.

Kevin's, 2026-12-06: "Lets do this for all openers. Set the first wait to be
0.1 instead of 0.3. I don't want this to accidentally get sent in game chat....
add a silent refusal if the the chat input is already open." Carried from his
answers of 2026-12-05, when the same change was built on `type <command>\n` and
pulled because that line is not sent: "Every text opener", "Never refuse it"
(the typed verb), "Type them too" (a `ct` line that is a screen's command).

**Only the chat line is checked (Kevin, 2026-12-07: "No, only chat open").**
Asked whether a typed opener should also be refused while a game menu is open.
So a press under a game menu, a targeting arrow or another text field is typed
all the same, and `chat_open` answers for none of them. His "Game refuses it"
of 2026-12-05 was given for `type <command>\n`, which pressed no key; the line
now ends in a real Enter, which goes to whatever has the keyboard if the text
never reached a chat line. Rows 10.4, 10.11 and 10.12 say what that does in a
client; `get_info().menu_open` is what a refusal would ask (unverified here,
and it would also make a press under any menu a silent dead one).

**The typed verb is refused too (Kevin, 2026-12-09: "Refuse at once",
"Silent").** "Never refuse it" rested on the verb having come from the chat
line, which has just been sent. Run from anywhere else while a message is being
written it was added to the message: "enter `hud crossbar open map` into the
console with a draft in chat mode sent the draft with /map appended to the end
of it" (Kevin, 2026-12-09). So the verb now asks `chat_open` as a press does,
at once, and a refusal sends nothing and says nothing, the debug log keeping
the press's own line. Offered beside it and passed over: asking again about
0.2s on, so that a verb typed INTO the chat line could not be caught by the
line that carried it. If `chat_open` still reads true while that line is
handled, the verb does nothing from chat, and row 10.5 would show it.

**Open, his too: a modifier held under the typed line.** From a hotbar chord
the Shift, Ctrl or Alt is still down when the keys arrive. If `type` is read
through the keyboard's state, a held Shift could turn `/wardrobe3` into
`?WARDROBE#`, which the Enter would then say in chat (row 10.8). And a refused
press still flashes its slot, the flash coming before the plan is known.

Not covered, as written: an `ex` line is sent as its author wrote it, so `ex
input /wardrobe3` still goes through `input`, and so does a `ct` line that
opens a window without being exactly an opener's command (`ct sea all`).

Two specs that predate this branch changed with it, on his word of 2026-12-05
for the same change, pulled before commit and rebuilt here: the `actions_spec`
lines pinning `input /...` for the openers (his "Every text opener", to a
question that said "Either choice also changes the existing spec lines that pin
`input /...`"), and `entry_point_spec`'s "the service asks nothing of the chat
line", from #69 ("Change it").

| # | Do this | Expect | Notes |
| --- | --- | --- | --- |
| 10.1 | `//type /wardrobe3;wait 0.3;setkey enter down;wait 0.1;setkey enter up` in chat | The Wardrobe 3 window opens | **Seen 2026-12-06**, at a first wait of 0.3. The bar sends 0.1 |
| 10.2 | Press each command opener's slot once, chat line closed: a wardrobe, `case`, `sack`, `satchel`, `quests`, `linkshell`, `linkshell2`, `flist`, `map` | Each screen opens, about a quarter second after the press | If the line is left sitting in the chat line, the Enter came before the text. `linkshell` types a line with spaces in it. **Seen 2026-12-08** on `6f1e473`, at the 0.1 first wait (Kevin, 2026-12-09: "Yes, all worked"): the openers he used all opened, `linkshell` and `linkshell2` among them, each clicked on the hotbar ("they both work"), so a line with spaces in it is typed whole. Which others he pressed is not recorded |
| 10.3 | Open the chat line, type a few letters, then CLICK a bag opener's slot, and press Back on the pad | Nothing is typed, nothing is said, and the letters are still there | The read is `chat_open`, asked raw at the press. Another text field (the macro editor, a search comment) may not read as `chat_open`, and the line would be typed into it. **Seen 2026-12-08** on `6f1e473` for Back on the pad: two presses with the chat line open, his test of the refusal (Kevin, 2026-12-09: "I was also testing chat open"), each swallowed (row 10.14). On 2026-12-09: "trying to open wardrobe from a hotbar bind with a draft chat did nothing" (Kevin). By a click that is this refusal; by its key it is the hotbar's own guard, which fires nothing under an open chat line and writes no line. The debug log of that evening says which: `swallowed open wardrobe2, the chat line is open` seven times at 20:00:06 to 20:00:08, so they were clicks |
| 10.4 | Open the Equipment menu, then press a bag opener | The bag's list opens over it, or the game says "You must close the currently open window to use that command." | Nothing here checks for a menu. If the typed text never reaches a chat line, the Enter goes to the menu: say what it did. **Seen** (Kevin, 2026-12-09) with the magic list open: "Press with magic skills window open still sends the command to the game, and it refuses it". The Equipment menu was not the one tried |
| 10.5 | `//hud crossbar open satchel`, typed in chat, with `//hud queue debug` on | The satchel opens | The verb is refused while the chat line reads open (2026-12-09). If nothing opens and `debug.log` has `swallowed open satchel, the chat line is open`, the chat line still read as open while the line that carried the command was handled, and the refusal has to ask a moment later instead. If nothing opens and there is no such line, the keys arrived while that line was still open |
| 10.6 | Bind a slot `ct satchel` and press it | The satchel opens, exactly as an `open satchel` slot | A `ct` line that is a screen's command, in any case and with no target |
| 10.7 | With a crossbar side held, press a `wardrobe3` slot | Wardrobe 3 opens and no slot 3 fires | If slot 3 fires, or Wardrobe 1 opens (the crossbar kept the `3` and the line arrived as `/wardrobe`), the keyboard map hears typed keys |
| 10.8 | Fire an opener's hotbar slot on its chord: Ctrl+n, then Alt+n and Shift+n on rows 2 and 3 | The screen opens each time | The modifier is still down when the typed keys and the Enter arrive. Failure signs: `?WARDROBE#` said in chat (Shift), nothing at all, the game's own macro firing (Ctrl, Alt), or Alt+Enter doing something of its own |
| 10.9 | Hold A on the pad (Enter, held through `setkey`) and press Back | The map opens | The line's own `setkey enter down` makes no new edge while A holds Enter, so `/map` may be left sitting in the chat line |
| 10.10 | Play a week of ordinary opener use from the bar and the pad | No crash on a bag's list or the map | What this is for. A dump with a thread started at `Hook.dll+0xb7f2c` inside FFXiMain would say the typed route is no better. First evening on `6f1e473` (2026-12-08): 4h39m on one load, ended at a logout, and no new dump in the drop. The debug log has no line for an opener that goes, so how many were used is not known. Second evening (2026-12-09, `6f1e473` and then `1b93391` from 21:30): three sessions, each ended with a `/shutdown`, and no new dump. Third (2026-12-10, `1b93391`): one load of four and a half hours, ended with a `/shutdown`, and no new dump. Fourth (2026-12-11, `queue.lua 83541 bytes` and no SHA line): one load from 18:09, still in play when the log was copied at 23:00, and no new dump. Fifth (2026-12-12, `da21bbb`): one load from 00:24, in Apollyon until 04:44 and still up when the log ends at 13:49, and no new dump. Sixth (2026-12-12, `2f4540d`): one load from 22:09, in play to 01:07, the client still up at 11:35 the next morning, and no new dump; it ran on under the same load through 2026-12-13, in play from 11:36 to 14:26, and still no new dump. Five more loads of `2f4540d`, one an evening from 2026-12-14 to 12-18, the first four ending in a zone to town and the fifth still in play when the log was copied at 21:30, and no new dump |
| 10.11 | Press Back to open the map, then Back again with the map still open | Say what the second press does | The likeliest way the shipped binding meets an open menu. If `/map` is not typed into a chat line, the Enter is pressed on the map |
| 10.12 | Raise a targeting arrow from a `<stnpc>` slot, then press Back | Say what happens: the map, nothing, or the spell cast | Enter is the arrow's OK. If the arrow takes the keys, the press casts what the arrow was raised for. **Answered** (Kevin, 2026-12-09): "press with a subtarget arrow up causes it to be sent to the game, but the game refuses the command due to the sub target". The line is typed and sent and the game refuses it, so nothing opens; no cast was reported |
| 10.13 | Where a stray line reaches nobody (`/chatmode party`, alone or with Trusts only): open the chat line, type `zzz` and press Escape, not Enter. Open the chat line again. If `zzz` is gone, the game keeps no draft and this row is done. If it is still there, press Escape once more, then press Back (or click an opener) | The map opens and nothing is said in chat. The failure is `zzz/map` said in party chat and no map | `chat_open` reads false here. If the game kept the letters, the command is added to them and the Enter sends both: whether to guard against that is Kevin's call. The steps were spelled out on 2026-12-09, Kevin not knowing how to test the row as first written; whether the game keeps a draft at all was not known then. **Answered** the same day (Kevin): "when I press escape once it clears the draft. Pressing it a second time closes chat mode". A line closed with Escape is empty, so there is no draft for the command to join and the last step never comes up; no other way of closing a line with text in it has been tried |
| 10.14 | With `//hud queue debug` on, repeat 10.3 | `swallowed open <name>, the chat line is open` in `debug.log`, once for each press | The refusal's only trace. Not asked for when it was added: every other press the bar swallows says so there. On 2026-12-09 he chose the same line for the typed verb's refusal (row 10.15). The line written on `6f1e473` (2026-12-08): `swallowed open map, the chat line is open` twice, 0.42s apart at 19:17:40, the first two lines of the session. The chat line was open for both: they were his test of the refusal (Kevin, 2026-12-09). Twelve more on `6f1e473` the next evening, his tests with a draft: `open linkshell` twice at 19:51:36, then `open wardrobe2` seven times and `open linkshell` three from 20:00:06 to 20:00:09 |
| 10.15 | Open the chat line, type a few letters, then enter `hud crossbar open map` in the Windower console; and again from a key bound to that line | Nothing is typed and nothing is said, the letters still there; `swallowed open map, the chat line is open` in `debug.log` for each | The verb's refusal (2026-12-09). Before it, the console line sent the draft with `/map` on its end (Kevin, the same day): `asd a/map` said in party chat at 19:58:25 on `6f1e473`. No trace of a try in the first run on `1b93391` (2026-12-09, 21:30 to 23:01, a Sortie): no `swallowed open` line after the reload, and no chat line with a command on its end. A verb that opened its screen would have left neither, so the logs cannot say the verb was not used. The same over the evening of 2026-12-10 on `1b93391`: no `swallowed open` line in 13,601. And over 2026-12-11: none in 11,268, and no command on the end of a chat line. The same on `da21bbb` (2026-12-12): none in 20,709. And on `2f4540d` (2026-12-12): none in 11,758, nor in the 4,463 lines of the day after, nor in the 94,628 of 2026-12-13 to 12-18 |

---

## Open questions — answers, not checks

These are not pass/fail runs; they are facts the code is currently guessing at,
and the answer changes what ships.

**A. Does FFXI accept a bare player name as a target, and does `<Name>` work?**
The CLI refuses a trailing unrecognised word and names the two readings that
work - a target token, or `alias="<word>"` (quoting the whole name stopped
being advice there on 2026-08-30: it binds a name the refusal has just
established is not an action); the wiki says a player's name is not a target. If
`<Name>` does work in a macro line, the parser can stop refusing it, the hint
can teach it, and the wiki gains a row. Test by hand first: `/ma "Cure" <Kevin>`
typed straight into the client, then the same as a bound slot.

**B. Can /COR burn master cards?** `counters.tool_display` counts Trump Cards
only on **main** COR, under the unified main-job rule that master tools follow
for NIN. The reference fork's COR branch predates its own master-tool gate, so
it is no evidence either way. If a /COR *can* spend a Trump Card, the rule needs
a per-family exception rather than the one main-job test.

**F. What does a targetless spell command actually do?** (a CB8 question.) Type `/ma "Cure IV"` with a mob selected,
then with nothing selected, and note each outcome: does it use the current
target, open a prompt, or fail outright?

**Half answered, 2026-08-22.** This item existed because the binder wrote its
records **without a target word** (`catalog.lua:162`, `{ type = "ma", action =
<name> }`), so a mouse-bound slot handed the game a bare command.

The binder's third step now asks for a target, so a mouse binding can carry one
and every surface produces the same record. **The question still stands for the
default**: `(no target)` is the first row and is what a player who clicks
straight past it gets, which is the old behaviour exactly. Knowing what a bare
`/ma "Cure IV"` does decides whether that default is right.

**G. What number is the Resting player status?** (gates CB10's cancel.) Sit
down with `/heal` and read `windower.ffxi.get_player().status`, then stand and
read it again. The travel countdown cancels on resting, and it resolves that
number out of `res.statuses` by english name rather than trusting one from
memory - but nobody here has seen either the resource row or the live status,
so two things are worth a look at once:

1. Does `res.statuses` actually carry an entry whose `en` is `Resting`? If it
   does, the resolution is doing the work and the constant never runs.
2. Is that entry's id the number the client reports while resting? If the two
   disagree, the resource table is not the right source and the trigger needs
   another one.

`travel.lua`'s `RESTING_STATUS = 33` is the fallback, and it is **unconfirmed**
- written from the number GearSwap users cite, not from an observation.
Note that it is the live value in **two** cases, not one: resources that did
not load at all, and a `res.statuses` that carries no row named exactly
`Resting` (if the client's own word for it is something else - `Healing` is the
obvious candidate - the name match finds nothing and the constant stands). So
answer (1) by looking rather than assuming: read the row's spelling and its id
off the table itself. Correcting either the name or the number is an edit to
those few lines. Item 6.9 is the behavioural half of this: if `/heal` does not
cancel a countdown, this is why.

**H. Does the trainer's whistle key item really lack the music-note prefix?**
(gates the mount roulette exclusion.) Look at the key item list in game, or
read `res.key_items` for the whistle's entry, and check whether its name
starts with the note character the mount key items carry.

The whole exclusion now rests on this. Upstream excluded the whistle by name;
we removed that test on 2026-08-19 because the prefix match already rejects
it - but "already rejects it" is an assumption about the real resource that
only our fixture has ever confirmed. If the whistle DOES carry the prefix, it
prefix-matches a mount and becomes a rideable entry in the roulette, and the
name test goes back in with a comment saying why it is not redundant.

**I. Does `res.items[].slots` exist, and what shape is it?** (gates the whole
`enchanteditem` bind type.) Read one enchanted ring's entry out of
`windower.res.items` in a live client - a Vocation Ring, a Warp Ring, whatever
is to hand - and note whether it carries a `slots` field and whether that field
is a set (slot id -> true) or a list of ids.

Everything about the new bind type hangs off this field, twice over: it is how
the equip slot is chosen, and how the binder decides what belongs in its
Enchanted group. No other component in this repo has ever read it, so it is an
assumption rather than a fact. Three shapes are accepted - a set, a list of ids
and a bitfield - and a shape outside those degrades to "cannot tell which
slot X goes in", which both callers walk past. The bitfield reading is
restricted to numbers ABOVE 15, because a bare slot id is 0..15 and so is a
bitfield naming nothing above ammo: down there the two are the same number
and the code refuses rather than guess. What that costs, if `slots` really
is a bitfield, is any piece confined to main/sub/range/ammo - a weapon
bound as an `enchanteditem` would answer "cannot tell which slot". What it
avoids is equipping a ring into the main hand.

The one thing NO shape handling covers is a wrong field NAME: every bind
refuses and the binder's Enchanted group never appears at all.

**J. Do the sixteen GearSwap slot names match, and does the binder open without
a hitch?** Two cheap observations while the binder is up:

1. `GS_SLOT_NAMES` maps Windower's slot ids to the words `gs disable` takes.
   The IDS are already attested in this repo - `equipviewer/logic.lua`
   carries all sixteen as the client's own equipment-table keys - so what is
   unverified is only GearSwap's vocabulary for four of them:
   `ear1`/`ear2`/`ring1`/`ring2` where the client says
   `left_ear`/`right_ear`/`left_ring`/`right_ring`. A wrong word is silent:
   GearSwap goes on swapping the piece off mid-warmup and the wait dies at
   its deadline with "took too long".
2. Opening `//hud crossbar edit` decodes the extdata of every wearable item in
   every equippable bag, in one frame. A full set of wardrobes is several
   hundred decodes. Watch for a stutter on the frame the binder opens; if it
   is visible, the pass needs spreading over frames the way icon extraction
   already is.

**K. Does `/item` take a bare numeric target id?** (gates the enchanted
item's target pin.) The deferred `/item` is sent when the enchantment goes
live, so a `<t>` written into the binding is pinned at the press and re-sent
as the mob id. The since-removed cast retry (2026-09) showed `/ma` accepts
a bare numeric target; nothing vouches for the `/item` form. Only reachable when a binding names
`t` or `bt`, which is rare for enchanted gear (most of it is self-targeting),
so a failure here is narrow: the deferred use is refused and nothing else
misbehaves.

**L. Is `res.items[].category` a safer gate for the binder's Enchanted group
than `slots`?** The group currently appears only for items whose `slots`
field reads as a set, a list or a bitfield. `category` is a field this repo
already relies on (the Items group tests `category == "Usable"`), so
`"Armor"` / `"Weapon"` would be a gate with existing evidence behind it,
leaving `slots` used only where an actual slot id is needed. Worth reading
one piece of gear's resource entry and comparing the two fields while
answering question I.

**M. What is the Temporary bag actually called in `res.bags`?** A slot bound
to a temporary item counts out of that bag, found by a name match rather
than by a bag id nobody here has confirmed. (Note the item is NOT Instant
Warp, which question O settles as an ordinary inventory item.) The match is a `contains "temporary"`
so a spelling like `Temporary Items` still lands, but the string itself has
never been read. A miss is NOT harmless: the slot reads 0, crosses
itself out and dims, over a press that works. That is worse than what these
slots had before counts existed, which was a blank corner - `render.cost`
answers nothing for an item meta, so an `item` binding drew no number and no
X at all. Read `res.bags` and note the exact `en`.

**N. What does extdata's `usable` flag actually mean?** `enchanted.step`
short-circuits on it before any other test, so it outranks the `worn`
argument that exists precisely because the client's extdata lags a
`set_equip`. That reasoning was applied to `activation_time` and not to
`usable`. If the flag means "worn and warm" the current code is right; if it
means "charged and off recast" then on the equip path it can be true one
frame after `set_equip`, and the `/item` goes out before the ring is on.
Pre-existing on the warp path and apparently fine in a live client, which is
the only evidence either way - so this is a thing to watch while testing
question I rather than a defect claim.

**O. ANSWERED (Kevin, 2026-08-21): Instant Warp is an ordinary inventory
item, not a temporary one.** The suspected defect is therefore not one - the
warp ladder walks equippable bags, which reaches the inventory, so it has
always been able to see the scroll.

The temporary-bag tally stays: an item held there IS one `/item` can use,
and a slot can be bound to one from the CLI. What it loses is only its
motivating example. Note the fixture no longer uses Instant Warp as its
stand-in for a temporary item, since that would have written the wrong
classification into the tests.

---

## Not on this list, and why

- **Everything with a spec.** Over two thousand passing tests (2,059 as this was written, and the number moves with every commit) cover the pure modules: the
  input state machine, the layer stack, the command parser, the binder's state
  machine, the skillchain resolution, the warp ladder, the counters. A failure
  in-client that a spec already covers means the *spec's assumption* about the
  client is wrong — fix the assumption, not just the code.
- **The keys themselves.** Which keys are free and takeable was settled in the
  2026-08-16 spike; section 2 re-checks that the wired component behaves the way
  the spike did, not that the choice was right.
