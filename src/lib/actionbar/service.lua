--[[
Copyright © 2026, Azureblood2
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

    * Redistributions of source code must retain the above copyright
      notice, this list of conditions and the following disclaimer.
    * Redistributions in binary form must reproduce the above copyright
      notice, this list of conditions and the following disclaimer in the
      documentation and/or other materials provided with the distribution.
    * Neither the name of XIVHud nor the
      names of its contributors may be used to endorse or promote products
      derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL Azureblood2 BE LIABLE FOR ANY
DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
]]

--[[ The action service: the ONE place a press is executed, shared by every
     bar and by the framework's own
     `//hud warp|mr|sneak|invisible|reraise|draw|assist`.

     It exists because the crossbar's execution glue held process-wide
     invariants - "only one wait of any kind is in flight", the GearSwap hold
     over a ring being warmed up, the player's weapon state - and a second
     bar with a scheduler of its own could issue a second `gs disable` over
     the same ring. So the scheduler, the travel countdown, the skillchain
     engine, mount roulette and the warp, stealth and reraise ladders all
     live here, built once in the entry point (lib/player's shape) and handed
     to each bar as `ctx.actions`.

     A BAR keeps what is its own: its bindings, its job scoping and its
     prims. It hands a resolved record to `fire`, and reads
     `weapon_state()` back to mirror into its own rotation.

     Lines said here carry no bar's name: the entry point prefixes every line
     with the addon's, and a warp is nobody's bar's in particular. ]]

local new_actions = require("lib/actionbar/actions")
local new_assist = require("lib/actionbar/assist")
local new_queue = require("lib/actionbar/queue")
local new_wsgate = require("lib/actionbar/wsgate")
local new_spell_tier = require("lib/actionbar/spell_tier")
local new_travel = require("lib/actionbar/travel")
local new_enchanteditem = require("lib/actionbar/enchanteditem")
local enchanted = require("lib/actionbar/enchanted")
local counters = require("lib/actionbar/counters")
local learnable = require("lib/actionbar/learnable")
local new_warp = require("lib/warp")
local new_roulette = require("lib/roulette")
local new_skillchain = require("lib/skillchain")
local new_stealth = require("lib/stealth")

-- `warp all`'s broadcast. It named the crossbar until 2026-09-06; an alt on
-- the older build no longer hears this one (accepted, pre-release).
local IPC_WARP_MESSAGE = "xivhud warp"

--[[ Windower equipment slot id -> the name GearSwap knows it by, for the
     `gs disable` held over a slot while an enchanted item warms up. The
     warp ladder only ever needed main and ring1; an enchanteditem binding
     can name any worn piece, so the whole map is here.

     The IDS are attested in this repo - equipviewer/logic.lua carries all
     sixteen as the client's own equipment-table keys. The NAMES are not:
     the client calls id 13 `left_ring` where GearSwap wants `ring1`, and
     the same for the other ear and ring slots. ]]
local GS_SLOT_NAMES = {
  [0] = "main",
  [1] = "sub",
  [2] = "range",
  [3] = "ammo",
  [4] = "head",
  [5] = "body",
  [6] = "hands",
  [7] = "legs",
  [8] = "feet",
  [9] = "neck",
  [10] = "waist",
  [11] = "ear1",
  [12] = "ear2",
  [13] = "ring1",
  [14] = "ring2",
  [15] = "back",
}
local EQUIPPED = enchanted.EQUIPPED
--[[ How far past its own give-up bound a pending wait may run before the
     wall clock ends it. enchanted.step abandons any wait whose REMAINING
     delay exceeds that bound, so a wait it accepts must finish inside it;
     the margin covers equip latency and a set_equip that silently no-opped
     (Windower drops mismatched args), which would otherwise freeze
     activation_time and answer "wait" forever. Added to the PLAN's bound
     rather than a fixed 45: a rung that waits longer needs a ceiling that
     waits longer too. ]]
local PENDING_DEADLINE_MARGIN = 15
-- enchanted.step's own default, read from the module so the deadline and
-- the abandon message cannot drift from the bound `step` actually applies.
local DEFAULT_GIVE_UP_SECONDS = enchanted.give_up_default()
-- The last seconds of a warm-up are counted aloud one at a time, from here.
local PENDING_COUNT_FROM = 5
-- How much later than the wait already said a reading may put the use
-- before it is said again: a remaining time is rounded up to the second.
local PENDING_LATE_TOLERANCE = 1
--[[ The same allowance for the first reading after a wait said at the
     PRESS, which started counting before the piece was on: a second for the
     equip to land, and a second for the game's warm-up stamps being whole
     seconds. A first reading inside it quietly becomes the promise. ]]
local PENDING_PRESS_SLOP = 2
-- Where a ladder looks for an item the inventory does not hold (Kevin,
-- 2026-12-12): the three bags that open anywhere, by `res.bags` name.
local STORAGE_BAGS = { satchel = true, sack = true, case = true }
-- The bind types that walk a ladder, and so can pull.
local LADDER_KINDS = { sneak = true, invisible = true, reraise = true }
-- How often a pulled item is looked for in the inventory, and for how long.
local PULL_POLL_SECONDS = 0.25
local PULL_GIVE_UP_SECONDS = 5
-- The buff the client raises while mounted; the draw built-in dismounts on it.
local MOUNTED_BUFF = 252
local ACTION_CHUNK = 0x028
local MESSAGE_CHUNK = 0x029
local ZONE_OUT_CHUNK = 0x0B
local CHARACTER_UPDATE_CHUNK = 0x063
local SYSTEM_MESSAGE_CHUNK = 0x053
-- The server setting your target, for the queue's debug log alone.
local TARGET_CHUNK = 0x058
local SC_CHUNKS = { [MESSAGE_CHUNK] = true, [CHARACTER_UPDATE_CHUNK] = true, [ZONE_OUT_CHUNK] = true }
local DEAD_STATUSES = { [2] = true, [3] = true }

--[[ A deferred use's target pinning. A command's target is resolved by the
     GAME when the command is sent, so one sent late would otherwise land
     wherever the token points THEN. PINNED tokens are resolved to a mob id
     at the press, which the command is aimed by when it goes (see
     aimed_command); FIXED ones (yourself, your pet) need no pin; anything
     else cannot be pinned and the press is refused. ]]
local FIXED_TARGETS = { me = true, pet = true }
local PINNED_TARGETS = { t = true, bt = true }
--[[ The game's own words a pinned mob can go under where the one it was
     typed with has moved on, in the order they are asked: the steadiest
     first. <bt> and <ht> are not among them: Windower's reading of each is
     "not guaranteed to return the same mob" as the game's (the wiki's FFXI
     Functions page), so only a slot typed with <bt> ever goes under it.
     <lastst> takes a cursor's pick whose line the queue kept from the game,
     by the frame after its OK (seen in a live client with GearSwap on,
     2026-11-25; UNVERIFIED with it off). ]]
local NAMING_TARGETS = {
  "me",
  "lastst",
  "t",
  "pet",
  "p1",
  "p2",
  "p3",
  "p4",
  "p5",
  "a10",
  "a11",
  "a12",
  "a13",
  "a14",
  "a15",
  "a20",
  "a21",
  "a22",
  "a23",
  "a24",
  "a25",
}

--[[ The ability recasts a family with charges shares: stratagems, Quick Draw
     and the two of Ready. The timer running there says a charge was spent, not
     that none is left. The same four Selindrile's check_recast skips; spells
     number their recasts apart, so these say nothing about one. ]]
local CHARGED_ABILITY_RECASTS = { [102] = true, [195] = true, [231] = true, [255] = true }

-- The resource each kind of action the queue sees going out is named from.
local KIND_BOOKS = { spell = "spells", weaponskill = "weapon_skills", ability = "job_abilities" }
local CAST_BOOKS = { spell = "spells", item = "items" }

local function new(deps)
  local self = { ipc_warp_message = IPC_WARP_MESSAGE }

  local function say(line)
    if deps.say ~= nil and line ~= nil then
      deps.say(line)
    end
  end

  local function send_command(command)
    if deps.send_command ~= nil then
      deps.send_command(command)
    end
  end

  -- Wall clock for the extdata maths (their timestamps are os.time-based);
  -- deps.now is the monotonic frame clock and would misread every enchant.
  local function time_now()
    if deps.time ~= nil then
      return deps.time()
    end
    return 0
  end

  local function frame_now()
    if deps.now ~= nil then
      return deps.now()
    end
    return 0
  end

  local function get_player()
    if deps.get_player ~= nil then
      return deps.get_player()
    end
    return nil
  end

  local resources = deps.resources

  --[[ Resource name lookups, indexed lazily by lowercased English name; the
       items table alone is tens of thousands of entries, so nothing walks it
       until something actually needs it. An entry no player can use is never
       indexed (lib/actionbar/learnable). Where a name still belongs to more
       than one entry the lower id wins, so pairs order decides nothing. The
       bars resolve names through this, so a slot's recast and art and the
       queue's hold read one entry. ]]
  local function outranks(entry, held)
    if not learnable.usable(entry) then
      return false
    end
    return held == nil or (tonumber(entry.id) or math.huge) < (tonumber(held.id) or math.huge)
  end
  local name_indexes = {}
  function self.find_resource(table_name, name)
    if resources == nil or type(name) ~= "string" then
      return nil
    end
    local index = name_indexes[table_name]
    if index == nil then
      index = {}
      for _, entry in pairs(resources[table_name] or {}) do
        if type(entry) == "table" and type(entry.en) == "string" then
          local key = entry.en:lower()
          if outranks(entry, index[key]) then
            index[key] = entry
          end
        end
      end
      name_indexes[table_name] = index
    end
    return index[name:lower()]
  end

  --[[ Execution collaborators. Mount roulette needs the resource tables, so
       without them it degrades to a no-op ride; warp degrades rung by rung
       (an empty bag table walks to "you don't have it"). ]]
  local roulette = nil
  if resources ~= nil then
    roulette = new_roulette({
      mounts = resources.mounts or {},
      key_items = resources.key_items or {},
      get_key_items = function()
        if deps.get_key_items ~= nil then
          return deps.get_key_items()
        end
        return {}
      end,
      get_buffs = function()
        local player = get_player()
        return player and player.buffs or {}
      end,
      -- The recast's clock, read by the module itself: both the drawing and
      -- the press refusal must agree about how far along it is.
      now = frame_now,
      random = deps.random or math.random,
    })
  end
  self.roulette = roulette

  local equip_bags = {}
  if resources ~= nil then
    for id, bag in pairs(resources.bags or {}) do
      if type(bag) == "table" then
        equip_bags[id] = { name = bag.name or bag.en or tostring(id), equippable = bag.equippable and true or false }
      end
    end
  end

  local function read_bag(bag)
    if deps.get_items ~= nil then
      return deps.get_items(bag)
    end
    return nil
  end

  local function read_ext(item)
    return deps.decode_extdata ~= nil and deps.decode_extdata(item) or nil
  end

  --[[ The warp ladder's own reading of a decode it did not get: "not
       usable, not enchanted", so the rung is noted and the walk carries on
       to the next one rather than crashing. enchanteditem deliberately does
       NOT get this substitute: it has one item and no next rung, so "I could
       not read it" is a different answer from "it is a plain item". ]]
  local function decode_ext(item)
    return read_ext(item) or { type = "unavailable" }
  end

  local function get_spells()
    if deps.get_spells ~= nil then
      return deps.get_spells()
    end
    return {}
  end

  local function find_item(name)
    return self.find_resource("items", name)
  end

  local warp = new_warp({
    bags = equip_bags,
    get_player = get_player,
    get_spells = get_spells,
    get_items = read_bag,
    extdata_decode = decode_ext,
    now = time_now,
    find_item = find_item,
  })

  local enchanteditem = new_enchanteditem({
    bags = equip_bags,
    get_player = get_player,
    get_items = read_bag,
    extdata_decode = read_ext,
    now = time_now,
    find_item = find_item,
  })

  --[[ A PRESS-TIME bag read, bag 0 alone: a ninja tool or a Silent Oil in a
       wardrobe is not one the game will let you use. A press happens
       seconds apart, so reading the bag then is both cheap and current. ]]
  local function tally_inventory(matches)
    local counts = {}
    local bag = read_bag(0)
    if type(bag) ~= "table" or bag.enabled == false then
      return nil
    end
    for _, item in ipairs(bag) do
      if type(item) == "table" and type(item.id) == "number" and item.id ~= 0 and matches(item.id) then
        counts[item.id] = (counts[item.id] or 0) + (item.count or 0)
      end
    end
    return counts
  end

  --[[ The bags an item can be taken out of anywhere, found by name as the
       temporary bag is. Without the resources library, or without a way to
       ask the client for the move, nothing is stored anywhere and the
       ladders pull nothing. ]]
  local storage_bags = {}
  if resources ~= nil and deps.get_item ~= nil then
    for id, bag in pairs(resources.bags or {}) do
      local name = type(bag) == "table" and type(bag.en) == "string" and bag.en:lower() or nil
      if STORAGE_BAGS[name] then
        storage_bags[#storage_bags + 1] = { id = id, name = name }
      end
    end
    table.sort(storage_bags, function(a, b)
      return a.id < b.id
    end)
  end

  local function stored_item(id)
    for _, bag in ipairs(storage_bags) do
      local contents = read_bag(bag.id)
      if type(contents) == "table" and contents.enabled ~= false then
        for _, item in ipairs(contents) do
          if type(item) == "table" and item.id == id and (item.count or 0) > 0 then
            local entry = resources.items ~= nil and resources.items[id] or nil
            return {
              id = id,
              name = type(entry) == "table" and entry.en or nil,
              bag = bag.id,
              slot = item.slot,
              bag_name = bag.name,
            }
          end
        end
      end
    end
    return nil
  end

  -- nil where the client does not say how large the inventory is: a pull
  -- that may not fit is then tried, and the wait gives up on it.
  local function inventory_full()
    local bag = read_bag(0)
    if type(bag) ~= "table" or type(bag.max) ~= "number" then
      return nil
    end
    local count = bag.count
    if type(count) ~= "number" then
      count = 0
      for _, item in ipairs(bag) do
        if type(item) == "table" and type(item.id) == "number" and item.id ~= 0 then
          count = count + 1
        end
      end
    end
    return count >= bag.max
  end

  local stealth = new_stealth({
    stored_item = stored_item,
    inventory_full = inventory_full,
    get_player = get_player,
    get_spells = get_spells,
    get_abilities = deps.get_abilities,
    resources = resources,
    tool_counts = function()
      return tally_inventory(counters.tracked_item) or {}
    end,
    --[[ nil, never 0, when the item cannot be resolved or the bag cannot be
         read: the ladder reads a real 0 as "you have none" and skips the
         rung, and refusing a press that might have worked is worse than
         letting the game answer for itself. ]]
    item_count = function(name)
      local entry = find_item(name)
      local id = type(entry) == "table" and entry.id or nil
      if type(id) ~= "number" then
        return nil
      end
      local counts = tally_inventory(function(candidate)
        return candidate == id
      end)
      return counts ~= nil and (counts[id] or 0) or nil
    end,
    get_target = function()
      return deps.get_mob_by_target ~= nil and deps.get_mob_by_target("t") or nil
    end,
    find_item = find_item,
    gear_plan = function(name)
      return enchanteditem.plan(name)
    end,
  })

  -- What an `assist` press sends: the command `//hud assist <target>` last
  -- left here, with the target itself, which a press made while engaged
  -- reads the client for. The session's, so both are nil again once the
  -- addon reloads.
  local assist_command, assist_target = nil, nil

  local actions = new_actions({
    roulette = roulette or {
      ride = function()
        return nil
      end,
    },
    warp = warp,
    enchanteditem = enchanteditem,
    stealth = stealth,
    assist = function()
      return assist_command
    end,
  })
  self.actions = actions

  --[[ The chain-state engine: pure, always built - it needs no resources,
       only the clock and the target. The target dep is memoized PER TICK:
       the engine asks for it from window() and again from every bound
       slot's result(), which during an open window would be a client read
       per slot per frame. One read per tick is the contract, and the memo
       lives in the dep so the engine's API is untouched. ]]
  local sc_target = nil
  local sc_target_read = false

  local skillchain = new_skillchain({
    now = frame_now,
    get_mob_by_target = function()
      if not sc_target_read then
        sc_target_read = true
        sc_target = nil
        if deps.get_mob_by_target ~= nil then
          sc_target = deps.get_mob_by_target("t", "bt")
        end
      end
      return sc_target
    end,
    get_player = get_player,
  })
  self.skillchain = skillchain

  local function config()
    local live = deps.config ~= nil and deps.config() or nil
    return type(live) == "table" and live or {}
  end

  local travel = new_travel({
    now = frame_now,
    config = config,
    statuses = resources ~= nil and resources.statuses or nil,
  })
  self.travel = travel

  --[[ Weapon state: the PLAYER's, never the client's status. `draw` toggles
       it, engaging in game enters drawn, and a mob dying does not leave it -
       so a bar's cycle rotation cannot lurch back mid-pull. One state for
       every bar, which is why it lives here and not in a bar's bindings. ]]
  local weapon = "sheathed"

  function self.weapon_state()
    return weapon
  end

  function self.set_weapon_state(state)
    if state == "drawn" or state == "sheathed" then
      weapon = state
    end
  end

  --[[ The config modes: `//hud layout`, the settings window and a bar's
       binder are for arranging the HUD, not for playing in. A bar reports
       its binder here, so a trip refuses to arm under any of them and one
       already counting down is called off. Layout mode is asked first
       because entering it closes the other two, so it is the one that is
       open when more than one looks it. ]]
  local editing = {}

  --[[ The bars, in the order they registered, each as what another bar's
       binder needs of it: `slot_at(x, y)` over the slots it has on screen,
       `covers(x, y)` over its whole footprint, `bindings()` for its model,
       `repaint()`, and for the edit mode they share `open_edit()`,
       `close_edit()`, `window()` and `stand_down()`. A slot dragged off one
       bar can be dropped on another, and this is the only place the two
       meet - a component never requires a sibling. ]]
  local bars = {}

  function self.register_bar(name, hooks)
    for index, bar in ipairs(bars) do
      if bar.name == name then
        bars[index] = { name = name, hooks = hooks }
        return
      end
    end
    bars[#bars + 1] = { name = name, hooks = hooks }
  end

  --[[ Where two bars' slots share a point, the bar registered LATER has it:
       it is the one built later and so drawn on top, and what is on top is
       what the player is pointing at - core's own rule for overlapping
       anchors, and render.slot_at's for overlapping slots. Every binder
       hears every mouse event, so without ONE owner per point a single
       click opens two windows and a single drag does two swaps.

       Answers the bar drawn over the asker's slot at a point, or nil.
       `editing_only` counts just the bars whose binder is open: a press is
       only worth yielding to a binder that can take it. ]]
  function self.slot_above(asker, x, y, editing_only)
    for index = #bars, 1, -1 do
      local bar = bars[index]
      if bar.name == asker then
        return nil
      end
      if (not editing_only or editing[bar.name]) and bar.hooks.slot_at(x, y) ~= nil then
        return bar.name
      end
    end
    return nil
  end

  --- The slot some OTHER bar draws under a point, with that bar's name,
  --- model and repaint, or nil - the topmost, where several do. The asker's
  --- own slots are never answered: its binder hit-tests those itself.
  function self.drop_target_at(asker, x, y)
    for index = #bars, 1, -1 do
      local bar = bars[index]
      if bar.name ~= asker then
        local rect = bar.hooks.slot_at(x, y)
        if rect ~= nil then
          return {
            bar = bar.name,
            set = rect.set,
            side = rect.side,
            slot = rect.slot,
            rect = rect,
            bindings = bar.hooks.bindings(),
            repaint = bar.hooks.repaint,
          }
        end
      end
    end
    return nil
  end

  --- The bar a point falls on, the asker's own as much as another's, or
  --- nil. A drop there that found no slot is a near miss and not the empty
  --- space that clears a layer, whichever bar it missed.
  function self.bar_at(x, y)
    for _, bar in ipairs(bars) do
      if bar.hooks.covers ~= nil and bar.hooks.covers(x, y) then
        return bar.name
      end
    end
    return nil
  end

  --[[ ONE edit mode over every bar (Kevin, 2026-09-28): whichever bar's
       `edit` is typed, the others' binders open beside it, so a slot can be
       picked up off any of them. It was one binder at a time, the rest drop
       targets only, which made a drag a one-way street. A bar that cannot
       open - hidden, or with no job scoped - is left out rather than
       holding the rest up. Answers the names that did come up. ]]
  function self.open_edit_with(asker)
    local opened = {}
    for _, bar in ipairs(bars) do
      if bar.name ~= asker and bar.hooks.open_edit ~= nil and bar.hooks.open_edit() then
        opened[#opened + 1] = bar.name
      end
    end
    return opened
  end

  function self.close_edit_all()
    for _, bar in ipairs(bars) do
      if bar.hooks.close_edit ~= nil then
        bar.hooks.close_edit()
      end
    end
  end

  --[[ A binder has opened its window on a slot, so every other binder
       stands down: its window is put away and whatever press it had armed
       is dropped. ONE window, by construction, where it would otherwise
       only follow from each point having one owner: two windows on one
       spot answer every click twice, and a bind then goes into both bars'
       files. The one path round the owner rule that review found - a drag
       whose release never arrived - is closed in the binder itself, so
       this is the belt to that pair of braces. ]]
  function self.window_opened(owner)
    for _, bar in ipairs(bars) do
      if bar.name ~= owner and bar.hooks.stand_down ~= nil then
        bar.hooks.stand_down()
      end
    end
  end

  --- The OTHER bar whose binder window is over a point, or nil. Core hands
  --- every bar every mouse event and each binder hit-tests its own window
  --- alone, so without this a click on one bar's window is also the other
  --- bar's click on the slot beneath it.
  function self.window_at(asker, x, y)
    for _, bar in ipairs(bars) do
      local rect = bar.name ~= asker and bar.hooks.window ~= nil and bar.hooks.window() or nil
      if rect and x >= rect.x and x < rect.x + rect.width and y >= rect.y and y < rect.y + rect.height then
        return bar.name
      end
    end
    return nil
  end

  function self.set_edit_mode(owner, open)
    editing[owner] = open and true or nil
    -- Every other bar dresses as a drop target while a binder is open, and
    -- nothing else tells it one has opened or closed.
    for _, bar in ipairs(bars) do
      if bar.name ~= owner then
        bar.hooks.repaint()
      end
    end
  end

  local function layout_active()
    return deps.layout_active ~= nil and deps.layout_active() == true
  end

  -- Asked raw at each press. With nothing to ask, the chat line reads as
  -- closed: a wiring slip must not turn every screen's opener into a refusal.
  local function chat_open()
    return deps.chat_open ~= nil and deps.chat_open() == true
  end

  --[[ Whether `//hud config`'s window is open. Asked rather than told, as
       layout mode is: the window is core's, and a flag kept here would be a
       second opinion of whether it is open. Not an `editing` owner either -
       every bar dresses as a drop target for one of those. A bar asks this
       too: the window owns the mouse, so a binder opened under it could
       never be clicked. ]]
  function self.settings_open()
    return deps.settings_open ~= nil and deps.settings_open() == true
  end

  local function config_mode()
    if layout_active() then
      return "//hud layout"
    end
    if self.settings_open() then
      return "//hud config"
    end
    if next(editing) ~= nil then
      return "edit mode"
    end
    return nil
  end
  self.mode = config_mode

  --[[ The id under a target word, or nil. A read that throws names nothing:
       this is asked under the frame tick's guard and the text handler's,
       where five errors switch the handler off, and of words no live client
       has been asked for yet (<lastst>, the party's and the alliance's). ]]
  local function selected_id(token)
    if deps.get_mob_by_target == nil then
      return nil
    end
    local read, mob = pcall(deps.get_mob_by_target, token)
    return read and type(mob) == "table" and mob.id or nil
  end

  -- Whether a command ends in that `<token>`, matched literally over a tail
  -- of the command's own length.
  local function ends_in(command, target)
    local suffix = " <" .. target .. ">"
    return command:sub(-#suffix):lower() == suffix
  end

  --[[ Whether a command can be sent later than its press, and the id it is
       pinned to: what a token that moves stood for at the press. A fixed one
       pins nothing and goes as written. Refused - false - for a token that
       cannot be pinned, one with nothing under it, and a command that does
       not end in the expected `<token>`: an aim this cannot prove correct is
       worse than no press. ]]
  local function pin_target(command, target)
    if type(command) ~= "string" then
      return false
    end
    target = type(target) == "string" and target:lower() or target
    if FIXED_TARGETS[target] then
      return true
    end
    if not PINNED_TARGETS[target] or not ends_in(command, target) then
      return false
    end
    local id = selected_id(target)
    return id ~= nil, id
  end
  self.pin_target = pin_target

  --[[ What a pinned command is SENT as: itself, while the token it was typed
       with still names the mob it was pinned to, and otherwise with that
       token replaced by another of the game's own words that names the mob
       now. The word goes beside it. Nil where none does, which is a press
       with nowhere to go.

       Never the id: only GearSwap reads one, sending the packet itself, and
       where it does not the game answers the line "A command error occurred"
       - four held weaponskills of four on a job whose GearSwap file had not
       loaded (Kevin, 2026-11-25). A word is read by the game and by GearSwap
       alike, as a macro's is. ]]
  local function aimed_command(command, id)
    if type(command) ~= "string" or id == nil then
      return nil
    end
    local head, typed = command:match("^(.*) <([^<>]*)>$")
    if head == nil then
      return nil
    end
    typed = typed:lower()
    if PINNED_TARGETS[typed] and selected_id(typed) == id then
      return command, typed
    end
    for _, word in ipairs(NAMING_TARGETS) do
      if selected_id(word) == id then
        return head .. " <" .. word .. ">", word
      end
    end
    return nil
  end
  self.aimed_command = aimed_command

  -- What the action's own recast has left, in seconds: a spell's comes in
  -- sixtieths, as render reads it, and an ability's as it is. Anything
  -- the tables cannot answer reads as no recast: the game has the last word.
  local function recast_left(record)
    local per_second = 1
    local entry, recasts
    if record.type == "ma" then
      entry = self.find_resource("spells", record.action)
      recasts = deps.get_spell_recasts ~= nil and deps.get_spell_recasts() or nil
      per_second = 60
    elseif record.type == "ja" or record.type == "pet" then
      entry = self.find_resource("job_abilities", record.action)
      recasts = deps.get_ability_recasts ~= nil and deps.get_ability_recasts() or nil
      if entry ~= nil and CHARGED_ABILITY_RECASTS[entry.recast_id] then
        return 0
      end
    end
    if entry == nil or recasts == nil then
      return 0
    end
    return (recasts[entry.recast_id] or 0) / per_second
  end

  --[[ AutoSpellTier (lib/actionbar/spell_tier): a spell whose binding says
       `tier = "auto"` gives way, where it cannot go, to a lower tier that
       can. It is walked wherever a spell's command is settled - at a press,
       here, and by the queue at a cursor's OK and at a held press's release
       - and what the queue would refuse a tier's recast on is the queue's
       to say, so each is built over the other. ]]
  local queue
  local tiers = new_spell_tier({
    find_spell = function(name)
      return self.find_resource("spells", name)
    end,
    get_spells = deps.get_spells,
    get_player = get_player,
    far_off = function(record)
      return queue.far_off(record)
    end,
    refused = function(record)
      return queue.refused_on_recast(record)
    end,
    recast_left = recast_left,
    doing = function()
      return queue.doing()
    end,
    note = function(line)
      queue.note(line)
    end,
  })
  self.spell_tier = tiers

  --- The record and command to settle on in place of these: themselves,
  --- unless a lower tier stands in. `pinned` is the id the command is to be
  --- aimed at, where it is pinned to one, and a lower tier whose own command
  --- could not be aimed the same way does not stand in. `where` is the moment
  --- it is asked, for the walk's debug line.
  local function lower_tier(record, command, pinned, where)
    local lowered = tiers.lower(record, where)
    if lowered == record then
      return record, command
    end
    local plan = actions.resolve(lowered)
    if plan == nil or plan.kind ~= "command" then
      return record, command
    end
    if pinned ~= nil and not ends_in(plan.command, tostring(lowered.target):lower()) then
      return record, command
    end
    return lowered, plan.command
  end

  --[[ The weaponskill range gate (lib/actionbar/wsgate): a melee weaponskill
       aimed at a target further off than core.lua's `wsgate` goes nowhere,
       and chat says why. The queue asks it with the id a press was pinned
       to, and it reads <t> itself for a weaponskill bound with no target.
       The mob table is read here for a distance and a name and for nothing
       else: a death is still the game's message's to say. It is told of
       every action packet (on_chunk), for the melee round that ends a mash
       it has cancelled. ]]
  self.wsgate = new_wsgate({
    config = config,
    now = frame_now,
    get_player = get_player,
    get_mob_by_id = deps.get_mob_by_id,
    current_target = function()
      return selected_id("t")
    end,
    weaponskill = function(action)
      return self.find_resource("weapon_skills", action)
    end,
    say = say,
  })

  queue = new_queue({
    no_packets = deps.no_packets,
    now = frame_now,
    config = config,
    get_player = get_player,
    log = function(line)
      if deps.debug_log ~= nil then
        deps.debug_log(line)
      end
    end,
    recast_left = recast_left,
    lower = lower_tier,
    pin = pin_target,
    aim = aimed_command,
    blocked = function()
      if deps.suppressed ~= nil and deps.suppressed() then
        return "suppressed"
      end
      return config_mode()
    end,
    name_of = function(kind, id)
      local book = resources ~= nil and resources[KIND_BOOKS[kind]] or nil
      local entry = book ~= nil and book[id] or nil
      return entry ~= nil and entry.en or nil
    end,
    cast_seconds = function(kind, id)
      local book = resources ~= nil and resources[CAST_BOOKS[kind]] or nil
      local entry = book ~= nil and book[id] or nil
      return type(entry) == "table" and entry.cast_time or nil
    end,
    is_gear = function(id)
      local book = resources ~= nil and resources.items or nil
      return enchanted.is_gear(book ~= nil and book[id] or nil)
    end,
    -- `<st>` answers only while a cursor is up: the subtarget bar reads the same
    -- and disappears without one (Kevin, 2026-10-31).
    arrow_up = function()
      return selected_id("st") ~= nil
    end,
    target_id = selected_id,
    too_far = self.wsgate.refuse,
    distance = self.wsgate.distance,
  })
  self.queue = queue

  -- An assist press made while engaged, which the game ignores: the mob the
  -- assisted player is on is read and attacked from here instead.
  local assist = new_assist({
    get_player = deps.get_player,
    get_mob_by_target = deps.get_mob_by_target,
    get_mob_by_name = deps.get_mob_by_name,
    get_mob_by_index = deps.get_mob_by_index,
    get_party = deps.get_party,
    target_packet = deps.target_packet,
    inject_incoming = deps.inject_incoming,
    send_command = send_command,
    now = frame_now,
    note = queue.note,
  })

  function self.draw_state()
    local player = get_player()
    local mounted = false
    for _, buff in ipairs(player and player.buffs or {}) do
      if buff == MOUNTED_BUFF then
        mounted = true
        break
      end
    end
    return { mounted = mounted, weapon_drawn = weapon == "drawn" }
  end

  --[[ The pending machine: equip -> wait -> use, for a ring being warmed up,
       or move -> wait -> use, for a ladder item pulled out of another bag.
       One at a time, whatever armed it - there is one pair of hands. ]]
  local pending_item = nil

  local function dropped_line()
    if pending_item == nil then
      return nil
    end
    return pending_item.noun .. " dropped - " .. tostring(pending_item.name)
  end

  local function abort_pending(message)
    if pending_item == nil then
      return
    end
    if message ~= nil then
      say(message)
    end
    -- Every exit path re-enables every slot it held; harmless without
    -- GearSwap, and leaving one disabled would quietly break the player's
    -- gear swapping until they reloaded.
    for _, name in ipairs(pending_item.gs_slots or {}) do
      send_command("gs enable " .. name)
    end
    pending_item = nil
  end

  local function abandon(reason)
    if pending_item == nil then
      return
    end
    local message = pending_item.noun .. " abandoned"
    if reason ~= nil then
      message = message .. " - " .. tostring(pending_item.name) .. " " .. reason
    end
    abort_pending(message)
  end

  local function ready_line(name, seconds)
    return tostring(name)
      .. " ready in "
      .. seconds
      .. (seconds == 1 and " second" or " seconds")
      .. ". /heal to cancel."
  end

  --[[ The equip delay the items resource names (`cast_delay`: the Warp
       Cudgel's 3, the Warp Ring's 8), or nil where it names none. A piece
       being equipped starts that warm-up from the top. Read off the
       resource data on 2026-09-13 rather than confirmed field by field in a
       client, but it agrees with both figures that have been: the Tavnazian
       Ring's 30, and the cudgel's three-second window. ]]
  local function equip_delay(item_id)
    local items = resources ~= nil and resources.items or nil
    local item = type(items) == "table" and items[item_id] or nil
    local delay = type(item) == "table" and item.cast_delay or nil
    return type(delay) == "number" and delay or nil
  end

  --[[ Runs one of warp.lua's or enchanteditem.lua's plans - the same three
       shapes, so one scheduler serves both. `broadcast`, when given, is
       `warp all`'s IPC send, and it fires where the LOCAL warp commits and
       nowhere else: with the command for a spell or a charged item, with
       the deferred use for a ring being warmed up, at once when the ladder
       found nothing at all. `hold`, when given, is the fewest seconds after
       the press a warm-up may fire - see below. ]]
  local function run_item_plan(plan, broadcast, noun, hold)
    noun = noun or "warp"
    if pending_item ~= nil then
      say(pending_item.noun .. " already in progress - " .. tostring(pending_item.name))
      return
    end
    -- The notes explain the rungs walked past: the whole answer when nothing
    -- goes, and noise when a lower rung does (Kevin, 2026-09-13).
    if plan.type == "none" then
      for _, note in ipairs(plan.notes or {}) do
        say(note)
      end
    end
    if plan.type == "spell" or plan.type == "use" then
      send_command(plan.command)
    elseif plan.type == "pull" then
      --[[ A ladder's item or tool in the satchel, sack or case: one is
           moved into the inventory, and `command` goes when the inventory
           holds it. Silent unless it never arrives (Kevin, 2026-12-12). ]]
      deps.get_item(plan.bag, plan.bag_slot, 1)
      pending_item = {
        pull = true,
        noun = "item",
        name = plan.name,
        command = plan.command,
        held_as = plan.held_as,
        item_id = plan.id,
        next_poll = frame_now() + PULL_POLL_SECONDS,
        pull_until = frame_now() + PULL_GIVE_UP_SECONDS,
      }
      return
    elseif plan.type == "equip" then
      --[[ The target is resolved HERE, at the press, or the press does not
           happen: the command goes when the enchantment comes up, as much
           as a minute later, and a token carried that far would land on
           whatever had been tabbed to since. So the use is aimed by the id
           pinned here (tick_pending). Refused before anything is held, so a
           press that will not happen leaves no GearSwap slot disabled
           behind it. ]]
      local pinned = nil
      if plan.target ~= nil then
        local sendable
        sendable, pinned = pin_target(plan.command, plan.target)
        if not sendable then
          local token = type(plan.target) == "string" and plan.target:lower() or plan.target
          if PINNED_TARGETS[token] then
            say(noun .. " pressed with nothing targeted - " .. tostring(plan.name))
          else
            say("cannot pin <" .. tostring(token) .. "> at the press - bind <me> or <t>")
          end
          return
        end
      end
      -- A running GearSwap would otherwise swap the ring straight back off
      -- before it fires. The plan names which slots to hold.
      local gs_slots = {}
      for _, slot_id in ipairs(plan.hold_slots or { plan.equip_slot }) do
        local name = GS_SLOT_NAMES[slot_id]
        if name ~= nil then
          gs_slots[#gs_slots + 1] = name
          send_command("gs disable " .. name)
        end
      end
      -- `equipped` says the piece is already on and only the enchantment is
      -- still warming: re-equipping it would risk restarting that warmup.
      if deps.set_equip ~= nil and not plan.equipped then
        deps.set_equip(plan.bag_slot, plan.equip_slot, plan.bag)
      end
      -- Said at the press: the wait that follows can be half a minute.
      local doing = plan.equipped and " - waiting for it to charge." or " - equipping it first."
      say(noun .. " with " .. tostring(plan.name) .. doing)
      --[[ A warp skips the travel countdown because its warm-up is the
           window - but a short warm-up made that window three seconds
           (Kevin, live client, 2026-09-13), so a PRESSED warp passes the
           travel delay as its floor, counted from the press on the
           countdown's own clock. An enchanted item is not a trip, and an alt
           sent home by `warp all` has nobody to call it off. ]]
      hold = hold or 0
      local give_up = plan.give_up or DEFAULT_GIVE_UP_SECONDS
      pending_item = {
        broadcast = broadcast,
        noun = noun,
        equipped = plan.equipped == true,
        name = plan.name,
        command = plan.command,
        target = pinned,
        item_id = plan.id,
        bag = plan.bag,
        bag_slot = plan.bag_slot,
        equip_slot = plan.equip_slot,
        gs_slots = gs_slots,
        give_up = plan.give_up,
        not_before = frame_now() + hold,
        deadline = time_now() + math.max(give_up, hold) + PENDING_DEADLINE_MARGIN,
      }
      --[[ How long, said the moment the item is picked wherever the
           resource names the equip delay: the count started a second late
           otherwise, waiting on the extdata of a piece not yet on (Kevin,
           live client, 2026-09-13). A piece already on reads its own clock
           on the next frame's poll instead, and one the resource names no
           delay for still waits for a reading tick_pending can believe. ]]
      local delay = not plan.equipped and equip_delay(plan.id) or nil
      if delay ~= nil then
        local wait = math.ceil(math.max(delay, hold))
        if wait > 0 then
          pending_item.said = wait
          pending_item.ready_at = frame_now() + wait
          pending_item.promised_at_press = true
          say(ready_line(plan.name, wait))
        end
      end
      return
    end
    if broadcast ~= nil then
      broadcast()
    end
  end

  --[[ One poll of a pull: is the item in the inventory yet? The inventory
       held none at the press, so any there now is the one that was moved.
       The use then goes as a press of the action it amounts to, so one
       landing inside a cast or its lock is held by the queue rather than
       sent to be refused. ]]
  local function tick_pull(now)
    if now >= pending_item.pull_until then
      abort_pending(tostring(pending_item.name) .. " never arrived")
      return
    end
    if now < pending_item.next_poll then
      return
    end
    pending_item.next_poll = now + PULL_POLL_SECONDS
    for _, entry in ipairs(read_bag(0) or {}) do
      if type(entry) == "table" and entry.id == pending_item.item_id and (entry.count or 0) > 0 then
        local command, held_as = pending_item.command, pending_item.held_as
        abort_pending(nil)
        local taken, instead = false, nil
        if held_as ~= nil then
          taken, instead = queue.press(held_as, command)
        end
        if instead ~= nil then
          send_command(instead)
        end
        if not taken then
          send_command(command)
        end
        return
      end
    end
  end

  --- Sends a warmed-up piece's use and lets go of the piece. The queue is
  --- told, so that what it holds waits behind this and the packet reads as
  --- the bar's own. `waiting_since` is when the use began to wait for the
  --- queue, where it did.
  local function use_pending(now, waiting_since)
    local command = pending_item.command
    if pending_item.target ~= nil then
      command = aimed_command(command, pending_item.target)
      if command == nil then
        abandon("lost its target")
        return
      end
    end
    if waiting_since ~= nil then
      queue.note(("%s's use goes after %.2fs"):format(tostring(pending_item.name), now - waiting_since))
    end
    local broadcast = pending_item.broadcast
    queue.own_send()
    send_command(command)
    abort_pending(nil)
    if broadcast ~= nil then
      broadcast()
    end
  end

  --[[ One poll of the equip -> wait -> use machine, from the tick: no
       coroutine sleeps, and every exit re-enables GearSwap. The poll runs
       once a second, never a whole-bag read per frame; the suppression and
       deadline aborts check every frame, ahead of the poll gate. A pull
       keeps its own, shorter, clock.

       A use that has come due waits for the queue to be free (Kevin,
       2026-12-18): sent as the warm-up ended whatever was busy, a Warp
       Ring's went into the lock after a spell GearSwap had cast in the
       warm-up twice in a week, and the game refused it. The piece stays on
       and held from GearSwap meanwhile, the poll keeps reading it, and the
       use goes on the frame the queue frees - ahead of whatever the queue
       holds - or is given up at the deadline. Silent outside the debug log.
       With the queue off nothing reads as busy and it goes as it always
       did. ]]
  local function tick_pending()
    if pending_item == nil then
      return
    end
    if deps.suppressed ~= nil and deps.suppressed() then
      abandon()
      return
    end
    if pending_item.pull then
      tick_pull(frame_now())
      return
    end
    local now = frame_now()
    --[[ The piece is polled on the frame the queue frees, whatever the poll's
         clock says and whether or not a poll had found its use due: the last
         reading can be a second old, and a lock that clears between two polls
         would let the queue's release in ahead of the use. Ahead of the
         deadline too, so that a use freed on that very frame goes. The
         queue ends its waits in its step, later in the frame, so it is
         asked to end those that are over first. ]]
    queue.expire()
    local busy = queue.busy()
    local freed = not busy and (pending_item.due or pending_item.was_busy)
    pending_item.was_busy = busy
    local scheduled = pending_item.next_poll == nil or now >= pending_item.next_poll
    if not freed then
      if time_now() >= pending_item.deadline then
        abandon(pending_item.due and "never found the bar free" or "took too long")
        return
      end
      if not scheduled then
        return
      end
    end
    -- A poll made only because the queue freed leaves the poll's clock alone,
    -- or a use due at the next scheduled poll would go late.
    if scheduled then
      pending_item.next_poll = now + 1
    end
    -- Due is read afresh by every poll: the piece may have come off.
    local waiting_since = pending_item.waiting_since
    pending_item.due, pending_item.waiting_since = nil, nil
    local bag = read_bag(pending_item.bag)
    -- Matched by id AND slot: the remembered slot is not trusted to still
    -- hold the ring (a sort, a trade, GearSwap itself can move it).
    local item = nil
    for _, entry in ipairs(bag or {}) do
      if type(entry) == "table" and entry.slot == pending_item.bag_slot and entry.id == pending_item.item_id then
        item = entry
        break
      end
    end
    if item == nil then
      abandon("went missing")
      return
    end
    --[[ Is it actually ON? `gs disable` stops FUTURE GearSwap swaps and
         does not cancel one already in flight, so a set equipped in the
         same breath as the press lands on top of ours. Put it back, once a
         second until the deadline gives up, and read NOTHING off it until
         it is on: the extdata of a ring in the bag belongs to some earlier
         equip. Only on the equip path - a piece already worn at the press
         is left alone, since re-equipping would restart the warmup. ]]
    if not pending_item.equipped and item.status ~= EQUIPPED then
      if deps.set_equip ~= nil and pending_item.equip_slot ~= nil then
        deps.set_equip(pending_item.bag_slot, pending_item.equip_slot, pending_item.bag)
      end
      return
    end
    local ext = read_ext(item)
    --[[ BOTH conditions: the press-time flag, because only a wait armed over
         a piece that was ALREADY on may trust activation_time at all; and
         the live status, because the piece can come OFF mid-wait. ]]
    local worn = pending_item.equipped and item.status == EQUIPPED
    local step = ext ~= nil and enchanted.step(ext, time_now(), worn, pending_item.give_up) or nil
    if step == nil then
      abandon("cannot be read")
      return
    end
    local hold = math.max(pending_item.not_before - now, 0)
    local warm = step == "wait" and enchanted.warmup_remaining(ext, time_now()) or 0
    --[[ Spoken only once the warm-up is KNOWN - read positive, or over. On
         the equip path the first polls read zero while the ring is
         genuinely warming, and "ready in 0 seconds" then latched the counter
         so no later reading ever spoke; counting the hold alone there would
         promise a few seconds and then fall silent for a thirty-second
         warm-up. ]]
    local known = warm > 0 or step == "use"
    if known then
      local remaining = math.ceil(math.max(warm, hold))
      if remaining > 0 then
        --[[ A reading that puts the use later than the wait already said -
             a warm-up that RESTARTED (the re-equip loop above wins a slot
             back), or a ring landing later than the press-time figure
             allowed - is said again, so the opening line is never a
             promise the count quietly breaks. Measured as a time rather
             than against the number, which the seconds spent getting the
             piece on would otherwise hide. ]]
        if pending_item.promised_at_press then
          pending_item.promised_at_press = nil
          if now + remaining <= pending_item.ready_at + PENDING_PRESS_SLOP then
            pending_item.ready_at = now + remaining
          end
        end
        if pending_item.ready_at ~= nil and now + remaining > pending_item.ready_at + PENDING_LATE_TOLERANCE then
          pending_item.said = nil
        end
        if pending_item.said == nil then
          pending_item.said = remaining
          pending_item.ready_at = now + remaining
          say(ready_line(pending_item.name, remaining))
        end
        if remaining < pending_item.said then
          pending_item.said = remaining
          if remaining <= PENDING_COUNT_FROM then
            -- Bare, like the travel countdown's own counts: they read as a
            -- continuation of the line that named them.
            say(remaining .. "...")
          end
        end
      end
    end
    if step == "use" and hold <= 0 then
      if not busy then
        use_pending(now, waiting_since)
        return
      end
      pending_item.due = true
      pending_item.waiting_since = waiting_since or now
      if waiting_since == nil then
        queue.note(("%s's use waits: %s"):format(tostring(pending_item.name), queue.doing()))
      end
    elseif step == "abandon" then
      -- The REMAINING delay exceeds the bound, so waiting is pointless.
      abandon("needs more than " .. (pending_item.give_up or DEFAULT_GIVE_UP_SECONDS) .. " sec")
    end
  end

  --[[ A ladder pressed again while its pull is out is answered here, before
       it is walked: once the item has landed and before the poll has seen
       it, the walk would find one in hand and use it, and the poll would
       then use it again - or, the first use having spent it, wait five
       seconds for an item that already came. Any other press goes. ]]
  local function pull_in_flight(kind)
    kind = type(kind) == "string" and kind:lower() or kind
    if pending_item == nil or not pending_item.pull or not LADDER_KINDS[kind] then
      return false
    end
    say(pending_item.noun .. " already in progress - " .. tostring(pending_item.name))
    return true
  end

  -- Runs a resolved plan. Console strings are composed in actions.lua,
  -- where they are pure; this stays a plain send_command.
  local function execute(plan, hint)
    if plan == nil then
      say(hint)
      return
    end
    if plan.weapon_state ~= nil then
      self.set_weapon_state(plan.weapon_state)
    end
    if plan.kind == "command" then
      -- The mount recast is ours to track: nothing in the client's recast
      -- tables names it, so the clock starts where the summon goes out -
      -- after the travel wait, not at the press that armed it.
      if plan.mount_summon and roulette ~= nil then
        roulette.summoned()
      end
      send_command(plan.command)
    elseif plan.kind == "message" then
      say(plan.message)
    elseif plan.kind == "warp" then
      run_item_plan(plan.plan, nil, nil, travel.delay())
    elseif plan.kind == "enchanted" then
      -- Outside the travel gate: the warmup already is the wait, and an
      -- enchanted item is not a trip you press by mistake and want back.
      run_item_plan(plan.plan, nil, "enchanted item")
    end
  end

  --[[ The travel gate: mount, mount roulette and warp arm a countdown
       instead of firing. Answers whether the press was held - false means
       fire it now. `fire` closes over the plan computed AT THE PRESS: the
       opening line names the rung, and a line promising one item while
       another goes is the worse trade. ]]
  local function delay_travel(record, plan, fire)
    local label = travel.label(record, plan)
    if label == nil then
      -- A trip that goes at once is still a newer trip, so it ends whatever
      -- was counting down; an ordinary press leaves the countdown alone.
      if travel.travels(record) then
        say(travel.cancel())
      end
      return false
    end
    local mode = config_mode()
    if mode ~= nil then
      say(label .. " - not while " .. mode .. " is open")
      return true
    end
    local message = travel.arm({
      label = label,
      fire = fire or function()
        execute(plan)
      end,
    })
    if message == nil then
      return false
    end
    say(message)
    return true
  end

  --[[ Debug's alone: an assist press, and what it came from where the caller
       said. The queue sees an assist only as the targeting packet the game
       sends for it, and a press with no target to go at sends none. ]]
  local function note_assist(record, from)
    if record.type == "assist" then
      queue.note("assist pressed" .. (from ~= nil and (", " .. from) or ""))
    end
  end

  --[[ A line typed into the chat line is added to whatever is already
       there, and its Enter would send the lot as chat. So a typed plan made
       with the chat line open sends nothing and says nothing (Kevin,
       2026-12-06 for a press; 2026-12-09 for the typed verb, which run from
       the console sent his draft with /map on its end). The debug log alone
       keeps it, as it keeps every press the bar swallows. Answers whether
       the plan was swallowed. ]]
  local function swallowed_by_chat(plan, record)
    if plan == nil or not plan.typed or not chat_open() then
      return false
    end
    queue.note(("swallowed %s %s, the chat line is open"):format(record.type, record.action))
    return true
  end

  --[[ An assist press made while engaged, whose /assist the game ignores: the
       switch is made from here (lib/actionbar/assist). Answers whether the
       press was dealt with, where the /assist is not sent. ]]
  local function switched_by_assist(record, plan)
    return plan ~= nil and record.type == "assist" and assist.press(assist_target)
  end

  --[[ A bar's press, whatever pointed at it - a key or a click. `record` is
       the bar's resolved binding (nil for an empty slot, which is silent);
       `opts.flash` is called before the send, and `opts.from` names what
       pressed it, for the debug log.

       Everything after the resolve - the flash and the travel countdown -
       is the same for every way in, deliberately. ]]
  function self.fire(record, opts)
    opts = opts or {}
    if record == nil then
      return
    end
    if opts.flash ~= nil then
      opts.flash()
    end
    note_assist(record, opts.from)
    if pull_in_flight(record.type) then
      return
    end
    local plan, hint = actions.resolve(record, self.draw_state())
    -- Before the queue hears of it: a press that sent nothing is no send of
    -- the bar's.
    if swallowed_by_chat(plan, record) then
      return
    end
    if plan ~= nil and plan.kind == "command" then
      local pressed, command = plan.held_as or record, plan.command
      -- A cursor the queue opens is walked at OK, where its recast is known.
      if not queue.judged_at_ok(pressed) then
        pressed, command = lower_tier(pressed, command, nil, "at the press")
      end
      local taken, instead = queue.press(pressed, command)
      if instead ~= nil then
        send_command(instead)
      end
      if taken then
        return
      end
      plan.command = command
    end
    if not switched_by_assist(record, plan) and not delay_travel(record, plan) then
      execute(plan, hint)
    end
  end

  -- A built-in by name from the console (`draw`, `mr`, `sneak`, `invisible`,
  -- `reraise`, `assist`, `open <name>`). Answers a hint for a name or argument it
  -- cannot run, nil when the press went - or was refused in words already
  -- said, or in none: a typed `open` is swallowed under an open chat line as
  -- a press is.
  function self.builtin(name, arg)
    local record = { type = type(name) == "string" and name:lower() or name, action = arg }
    -- Before the plan: a press with no target to go at is a press all the same.
    note_assist(record, "//hud assist")
    if pull_in_flight(name) then
      return nil
    end
    local plan, hint = actions.resolve_builtin(name, arg, self.draw_state())
    if plan == nil then
      return hint
    end
    if swallowed_by_chat(plan, record) then
      return nil
    end
    -- Typed commands are never held by the queue, and a pull's use is no
    -- exception: only a bar's press carries `held_as` to the landing.
    if plan.kind == "enchanted" and type(plan.plan) == "table" and plan.plan.type == "pull" then
      plan.plan.held_as = nil
    end
    if not switched_by_assist(record, plan) and not delay_travel(record, plan) then
      execute(plan, hint)
    end
    return nil
  end

  --- `//hud assist <target>`: whom an `assist` press assists from here on.
  --- Nothing is sent until one is pressed. Answers the line to say - whom, or
  --- the form a target takes. The debug log keeps the target, which no later
  --- press names.
  function self.assist(target)
    local command, form = actions.assist_command(target)
    if command == nil then
      return form
    end
    assist_command, assist_target = command, target
    queue.note("assist target set: /assist " .. target)
    return "assist: " .. target
  end

  -- The sword's click, one way in each direction and no state read -
  -- mounted, the `draw` toggle would dismount instead, which is not what a
  -- click on a sword means.
  function self.sheathe()
    execute(actions.sheathe())
  end

  function self.draw()
    execute(actions.draw())
  end

  --[[ The warp verb. Walked ONCE, and the rung it picks is the rung that
       fires: the opening line names it. `all` broadcasts to the alts where
       the local warp commits - run_item_plan knows where that is. ]]
  function self.warp(all)
    local broadcast = nil
    if all and deps.send_ipc ~= nil then
      broadcast = function()
        deps.send_ipc(IPC_WARP_MESSAGE)
      end
    end
    local ladder = warp.plan()
    local function go()
      run_item_plan(ladder, broadcast, nil, travel.delay())
    end
    if not delay_travel({ type = "warp" }, { kind = "warp", plan = ladder }, go) then
      go()
    end
  end

  --[[ A transition that ends whatever trip was in flight - a countdown AND
       a warm-up. One helper, so the endings cannot drift apart. ]]
  function self.end_trip(reason)
    say(travel.cancel())
    if pending_item ~= nil then
      abort_pending(pending_item.noun .. " " .. reason .. " - " .. tostring(pending_item.name))
    end
  end

  --[[ A trip dropped by a bar's re-attach or detach: the countdown goes
       silently (a reset is not a cancellation the player needs told about),
       a warm-up says so, because a ring left on your finger with nothing
       coming is not something to work out from silence. ]]
  function self.drop_trip()
    travel.clear()
    abort_pending(dropped_line())
    queue.drop("re-attach")
  end

  --[[ A bar going off screen. A trip counting down is the player's, not a
       bar's, and goes only when the moment has gone: suppression (a
       cutscene, zoning), which hides every bar at once. A user switching one
       bar off is not a change of mind about a warp. ]]
  function self.bar_hidden()
    if deps.suppressed ~= nil and deps.suppressed() then
      say(travel.cancel())
    end
  end

  --- A bar whose binder is open, or nil for none: what a bar asks to know
  --- whether ANY binder is up, which is when its keys and clicks go inert
  --- and it dresses as a drop target.
  function self.edit_owner()
    return (next(editing))
  end

  --[[ Once per frame, from core, BEFORE any bar's tick: the target memo is
       re-armed here, the config-mode gate runs ahead of the poll (or the
       poll fires the very trip the gate is there to call off), the warp
       poll keeps its own 1s cadence whether or not any bar is on screen,
       then the countdown. ]]
  function self.tick()
    sc_target_read = false
    if (travel.armed() or pending_item ~= nil) and config_mode() ~= nil then
      self.end_trip("cancelled")
    end
    assist.tick()
    tick_pending()
    local travelling, count = travel.step()
    say(count)
    if travelling ~= nil then
      travelling.fire()
    end
    local release = queue.step()
    if release ~= nil then
      send_command(release)
    end
  end

  --[[ Events, forwarded by the entry point - never by a bar, or two bars
       would feed one engine twice. ]]
  function self.on_chunk(id, data, parsed, injected)
    if roulette ~= nil then
      roulette.on_chunk(id)
    end
    if id == ZONE_OUT_CHUNK then
      -- A zone ends the moment a trip belonged to - the warm-up included,
      -- since the ring is coming with you and the enchantment is not.
      self.end_trip("cancelled")
      queue.clear("zone")
    end
    if id == ACTION_CHUNK then
      if parsed ~= nil then
        skillchain.on_action(parsed)
        queue.on_action(parsed)
        assist.on_action(parsed)
        self.wsgate.on_action(parsed)
      end
    elseif SC_CHUNKS[id] then
      skillchain.on_chunk(id, data, parsed)
    end
    if id == MESSAGE_CHUNK then
      queue.on_message(data)
      assist.on_message(data)
    elseif id == CHARACTER_UPDATE_CHUNK then
      queue.on_update(parsed)
    elseif id == SYSTEM_MESSAGE_CHUNK then
      queue.on_system_message(data)
    elseif id == TARGET_CHUNK then
      queue.on_target(data, injected)
    end
  end

  function self.on_outgoing(id, data)
    queue.on_outgoing(id, data)
    assist.on_outgoing(id, data)
  end

  --- Answers true for a line that must not reach the game.
  function self.on_text(text)
    local taken, send = queue.on_text(text)
    if send ~= nil then
      send_command(send)
    end
    return taken
  end

  function self.on_status(status)
    queue.on_status(status)
    assist.on_status(status)
    if DEAD_STATUSES[status] then
      self.end_trip("cancelled")
      queue.clear("death")
    end
    -- Resting calls a countdown off, which is the way out the opening line
    -- names; and a warm-up, which offers the same way out.
    say(travel.on_status(status))
    if travel.resting(status) and pending_item ~= nil then
      abort_pending(pending_item.noun .. " cancelled - " .. tostring(pending_item.name))
    end
    -- The one-way game trigger: engaging by any means enters drawn; a
    -- disengage the game forced changes nothing.
    if status == 1 or status == 3 then
      weapon = "drawn"
    end
  end

  function self.on_job_change()
    -- A trip belongs to the job that pressed it - the warm-up included.
    self.end_trip("cancelled")
    queue.clear("job change")
    -- Loading a job sheathes you without a transition; the bars' bindings
    -- reset the same way on set_job, and the two must agree or the mirror
    -- would put the drawn rotation straight back.
    weapon = "sheathed"
  end

  function self.on_ipc(message)
    if message == IPC_WARP_MESSAGE then
      -- The receiving half of `warp all`: warp locally, never re-broadcast.
      run_item_plan(warp.plan())
    end
  end

  function self.on_logout()
    self.drop_trip()
    queue.clear("logout")
    skillchain.reset()
    weapon = "sheathed"
    editing = {}
  end

  -- The addon going away: every GearSwap slot it held is released, in
  -- silence - nobody is left to read a line about it.
  function self.on_unload()
    travel.clear()
    abort_pending(nil)
    queue.clear("unload")
  end

  -- What core seeds its own config with, so the tuning has a home and a
  -- name before anyone types a verb.
  function self.config_defaults()
    return {
      delay = travel.defaults().delay,
      queue = queue.defaults().queue,
    }
  end

  return self
end

return new
