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

--[[ Pure action resolution: a bound action record (or a built-in's command
     form) in, an executable plan out. Plans:

       { kind = "command", command }            -- one line for send_command;
                                                -- `typed` too where that line
                                                -- types into the chat line
       { kind = "keys", sequence }              -- setkey down/up edges, in order
       { kind = "message", message }            -- a chat hint, nothing fired
       { kind = "warp", plan }                  -- the warp ladder's own plan
       { kind = "enchanted", plan }             -- one named enchanted item's,
                                                -- the same three plan shapes
       { kind = "none" }                        -- a legitimate no-op
       nil, hint                                -- rejected input

     For the game types the type word IS the FFXI command word. The quote
     around the action name always closes -- upstream leaves it open when
     there is no target (its defect 9) -- and the target suffix appears only
     when a target exists.

     Built-in actions are dual-frontend: a slot of that type and the
     `//hud crossbar <name>` command both land in resolve(), so behaviour and
     appearance cannot diverge; resolve_builtin() is the command frontend's
     name -> record step. Adding a built-in is one BUILTINS entry both pick
     up. An opener fires at once, and from any hold state. A typed one
     (typed_command, below) is refused with the chat line open, as a press
     and as the typed verb alike, which the action service asks. Where a
     modifier is still down when an opener's keys arrive - a hotbar chord's
     Ctrl, Alt or Shift, or a crossbar slot reached under Ctrl and Alt - no
     live client has been asked what an injected chord, or a typed line and
     its Enter, make of it. ]]

local jobchange = require("lib/actionbar/jobchange")
local openers = require("lib/actionbar/openers")

-- Types whose word is the FFXI command word, fired as /<type> "<name>".
local GAME_TYPES = { ma = true, ja = true, ws = true, item = true, pet = true, mount = true }

--[[ Built-in actions: the execution lives in resolve(); an entry carries the
     command frontend's name(s) and the icon a bound slot shows. draw's icon
     follows its state; open's comes from the opener entry.

     ADDING AN ENTRY IS TWO EDITS, not one. The two FRONTENDS stay in step
     by construction - this one table feeds the slot form and the
     `//hud crossbar <name>` form together - but the spec keeps its own
     literal roster, deliberately: a spec that reads its expectation out of
     the code under test cannot catch an entry added by accident, which is
     why the export that let it do so was removed. `crossbar_actions_spec`
     asserts the two rosters are EQUAL, reading this table out of the
     source the way sources_spec.lua reads every file in src/, so an entry
     added here and nowhere else fails the build. Extend the spec's list
     too - that is the second edit.

     The BINDER's picker is a third place, and deliberately not automatic:
     `catalog.lua` keeps its own `BUILTIN_ENTRIES`, a curated ordering with
     its own labels ("Attack" for `draw`) and its own membership - it
     carries `ra`, which is not a built-in at all, and leaves out `open`,
     whose entries come from the opener table one by one. A new built-in
     therefore reaches the slot and command frontends for free, and the
     picker only if someone decides it belongs there. ]]
local BUILTINS = {
  draw = {},
  mr = { icon = "mounts/mount-roulette" },
  warp = { icon = "spells/00261" },
  -- The White Magic art for both, whichever rung the ladder actually fires
  -- (Kevin, 2026-08-29): the slot means "become sneaky", and a face that
  -- changed with your subjob would be a worse label than a fixed one.
  sneak = { icon = "spells/00137" },
  invisible = { icon = "spells/00136" },
  -- The first tier's art, on the same rule: whichever rung fires.
  reraise = { icon = "spells/00135" },
  open = {},
  assist = { icon = "switchtarget" },
}
-- Derived, sorted: the name walk can never drift from the table, so the two
-- frontends need no edit of their own (the spec's roster still does).
local BUILTIN_NAMES = {}
for name in pairs(BUILTINS) do
  BUILTIN_NAMES[#BUILTIN_NAMES + 1] = name
end
table.sort(BUILTIN_NAMES)

-- Built-in names allowed to shadow an authoring verb: `open` is both the
-- action prefix (`open <name>`) and, bare, the list verb. (The plan's other
-- dual-use verb, `cycle`, is an authoring verb only -- it never appears in
-- BUILTINS, so it needs no exception here; its bare-vs-args overload is the
-- command parser's concern.)
local COLLISION_EXCEPTIONS = { open = true }

--[[ An `assist` slot holds no target of its own: whom it assists is what
     `//hud assist <target>` last said, which the action service keeps while
     the addon is loaded and answers through `deps.assist`, as the command
     the press sends. No Windower alias stands between (Kevin, 2026-11-25).
     The target goes into a console command, where a `;` would start
     another, so it is one name or one target token. ]]
local ASSIST_NAME = "^%w+$"
local ASSIST_TOKEN = "^<%w+>$"
local ASSIST_FORM = "assist <target> - one name, or one target like <p1>"
local ASSIST_UNSET = "assist has no target yet - //hud assist <target>"

local function target_suffix(target)
  if target == nil then
    return ""
  end
  return " <" .. target .. ">"
end

-- The action name (or ct line / ex command) a record must carry to fire.
local function valid_name(value)
  return type(value) == "string" and value ~= ""
end

local function command_plan(command)
  return { kind = "command", command = command }
end

--[[ How long a chord is held down, in seconds. FFXI samples the keyboard
     once a frame, so the four edges sent back to back inside a single frame
     were never observed as a press at all - the menu did not open, and
     nothing reported it. A quarter second is what opened the equipment
     window in a live client (Kevin, 2026-08-29); the key names were right
     all along. ]]
local CHORD_HOLD = 0.25

--[[ The edges are chained into ONE console command around a `wait`, rather
     than scheduled for release on a later frame, because that is the form
     verified working and because a release owed to a future frame is one a
     zone, a logout or a detach can swallow - which would leave the modifier
     stuck down with no way back. ]]
local function chord_command(chord)
  local parts = {}
  for index = 1, #chord do
    parts[#parts + 1] = "setkey " .. chord[index] .. " down"
  end
  parts[#parts + 1] = "wait " .. tostring(CHORD_HOLD)
  for index = #chord, 1, -1 do
    parts[#parts + 1] = "setkey " .. chord[index] .. " up"
  end
  return table.concat(parts, ";")
end

--[[ Seconds left on the mount recast. The recast used to only DRAW - a
     press during it still counted five seconds down and sent a summon the
     game was always going to refuse (Kevin, live client, 2026-08-29). A
     cooling press is refused HERE, at resolve, so it is a true no-op: the
     travel countdown, the command and the recast stamp all sit downstream
     and none of them ever start.

     Guarded rather than called outright: without the resources library the
     widget hands actions a stub roulette that can ride and nothing else. ]]
local function mount_cooling(deps)
  local roulette = deps.roulette
  if roulette == nil or type(roulette.cooldown) ~= "function" then
    return 0
  end
  local left = roulette.cooldown()
  return type(left) == "number" and left or 0
end

--- The reason a summon cannot go out now, or nil when one can.
local function summon_refusal(deps)
  local left = mount_cooling(deps)
  if left > 0 then
    return ("mount is not ready - %ds"):format(math.ceil(left))
  end
  return nil
end

--[[ A screen's slash command is TYPED into the chat line and sent with
     Enter, never handed to `input` (Kevin, 2026-12-06: "Lets do this for all
     openers"). Sent with `input` the client crashed eight times between
     2026-11-24 and 12-06: seven on a bag's "Move an item to your <bag>" list
     and one on the map. The two dumps kept (`/wardrobe3` on 12-05, `/map` on
     12-06) each show the command's handler running on a thread started from
     Windower's Hook.dll while the game's main thread faulted in the same
     structure. Typed, the line is the game's own to read and run, as one
     entered by hand is - the reading this rests on, which no dump has yet
     been asked to confirm.

     The line is the one Kevin tried in a live client, where it opened
     Wardrobe 3; its first wait was 0.3 there and is 0.1 at his word. `type`
     alone leaves the text sitting in the chat line - a `\n` on its end is no
     Enter the game acts on (Kevin, 2026-12-05) - so the Enter is a key, held
     as a chord is for the client to sample it.

     Typed keys are added to whatever an open chat line already holds, and
     the Enter would send the lot as chat, so the plan is marked `typed` and
     the action service sends nothing for one made with that line open, a
     press or the typed verb. ]]
local TYPE_SETTLE = 0.1
local ENTER_HOLD = 0.1

local function typed_command(command)
  return table.concat({
    "type " .. command,
    "wait " .. tostring(TYPE_SETTLE),
    "setkey enter down",
    "wait " .. tostring(ENTER_HOLD),
    "setkey enter up",
  }, ";")
end

--[[ A chat line that is exactly a screen's command is that screen's opener
     ("Type them too", Kevin, 2026-12-05): sent with `input` it ran the same
     command the same way. Keyed in lower case and single spaced, so a line
     written in any case, or spaced by a hand edit, is typed as the opener
     spells it. ]]
local SCREEN_OF = {}
for name, entry in pairs(openers) do
  if entry.command ~= nil then
    SCREEN_OF[entry.command:lower()] = name
  end
end

local function screen_of(line)
  local key = line:lower():gsub("%s+", " "):match("^ ?(.-) ?$")
  return SCREEN_OF["/" .. key]
end

local function open_plan(name)
  local entry = openers[name]
  if entry == nil then
    return nil, "unknown open target: " .. tostring(name)
  end
  if entry.command then
    local plan = command_plan(typed_command(entry.command))
    plan.typed = true
    return plan
  end
  return command_plan(chord_command(entry.chord))
end

--[[ Leaving the drawn state, on its own: the draw toggle's own way out, and
     what a click on the bar's sword resolves to directly while it wears the
     drawn art. It reads no state because it answers none. ]]
local function sheathe_plan()
  local plan = command_plan("input /attack off")
  plan.weapon_state = "sheathed"
  return plan
end

--[[ Entering drawn sends NOTHING (Kevin, 2026-08-22). The component's
     weapon state is its own: it picks which set rotation is live and
     lights the bar's sword. Wanting the combat rotation is not wanting to
     swing at something, and the player engages and picks targets himself.

     It used to `/attack <t>` with a target and refuse outright without
     one. Both are gone, which is why nothing here asks whether anything
     is targeted at all. The other one-way plan: what a click on the sword
     resolves to while it wears the sheathed art. ]]
local function draw_plan_one_way()
  return { kind = "none", weapon_state = "drawn" }
end

-- Mounted outranks everything: you cannot engage while mounted, and the same
-- gesture should dismount, which is the one draw press that does NOT touch
-- the weapon state.
local function draw_plan(state)
  state = state or {}
  if state.mounted then
    return command_plan("input /dismount")
  end
  --[[ Leaving drawn still sends `/attack off`, and deliberately: an
       explicit `draw` while drawn means "I am done fighting", which is the
       rule the whole one-way state machine is built on. ]]
  if state.weapon_drawn then
    return sheathe_plan()
  end
  return draw_plan_one_way()
end

local function new(deps)
  local self = {}

  function self.resolve(record, state)
    -- An unbound slot is the commonest input: bindings.resolve answers nil
    -- for empty, which is normal -- plain nil back, no hint.
    if record == nil then
      return nil
    end
    local kind = record.type
    -- The data files are hand-editable and bindings stores what it is given,
    -- so a malformed record answers nil + hint, never a crash or a nil command.
    if record.target ~= nil and type(record.target) ~= "string" then
      return nil, "target must be a string when present"
    end
    --[[ A named mount pressed while mounted DISMOUNTS, exactly as `mr`
         does. It used to send its summon, after the five-second countdown
         a summon earns - so the same press was instant on an `mr` slot and
         a countdown on the one beside it, for no reason the player could
         see (Kevin, live client, 2026-08-22). Getting out of something is
         never held, and the flag is what says so rather than anything
         downstream reading the command string back.

         No state at all reads as not mounted: a slot that refused to
         summon because the caller told it nothing would be worse than one
         that sends a summon the game ignores. ]]
    if kind == "mount" and state ~= nil and state.mounted then
      local plan = command_plan("input /dismount")
      plan.dismount = true
      return plan
    end
    if GAME_TYPES[kind] then
      if not valid_name(record.action) then
        return nil, "missing action name for /" .. kind
      end
      -- The mount recast starts on a SUMMON. The dismount case returned
      -- above, so anything reaching here with `mount` is one: it is refused
      -- outright while the recast runs, and otherwise carries the flag
      -- that tells the widget to start the clock - the same way `dismount`
      -- already travels, rather than the command string being read back.
      if kind == "mount" then
        local refusal = summon_refusal(deps)
        if refusal ~= nil then
          return nil, refusal
        end
      end
      local plan = command_plan("input /" .. kind .. ' "' .. record.action .. '"' .. target_suffix(record.target))
      if kind == "mount" then
        plan.mount_summon = true
      end
      return plan
    end
    if kind == "ra" then
      return command_plan("input /ra" .. target_suffix(record.target))
    end
    if kind == "ct" then
      if not valid_name(record.action) then
        return nil, "missing chat line for ct"
      end
      local screen = record.target == nil and screen_of(record.action) or nil
      if screen ~= nil then
        return open_plan(screen)
      end
      return command_plan("input /" .. record.action .. target_suffix(record.target))
    end
    if kind == "ex" then
      if not valid_name(record.action) then
        return nil, "missing console command for ex"
      end
      return command_plan(record.action)
    end
    if kind == "open" then
      return open_plan(record.action)
    end
    if kind == "jc" then
      local main, sub = jobchange.parse(record.action)
      if main == nil then
        return nil, sub
      end
      return command_plan("jc " .. main:lower() .. "/" .. sub:lower())
    end
    if kind == "draw" then
      return draw_plan(state)
    end
    if kind == "assist" then
      local command = deps.assist ~= nil and deps.assist() or nil
      if command == nil then
        return nil, ASSIST_UNSET
      end
      return command_plan(command)
    end
    if kind == "mr" then
      -- Mounted, the press dismounts, and getting out is never held up by
      -- the recast that says when you could mount again.
      local mounted = deps.roulette.mounted ~= nil and deps.roulette.mounted() == true
      if not mounted then
        local refusal = summon_refusal(deps)
        if refusal ~= nil then
          return nil, refusal
        end
      end
      local command = deps.roulette.ride()
      if command == nil then
        return { kind = "none" }
      end
      local plan = command_plan(command)
      -- Which of the two rides this is, from the roulette's own buff read.
      -- The travel delay holds a summon and lets a dismount go at once, and
      -- a flag is how it knows without reading the command string back.
      if mounted then
        plan.dismount = true
      else
        plan.mount_summon = true
      end
      return plan
    end
    if kind == "warp" then
      return { kind = "warp", plan = deps.warp.plan() }
    end
    --[[ One ladder per effect, walked at the press: which rung is available
         depends on the job pair, the bag and the target, none of which hold
         still. A ladder that finds nothing answers its own hint rather than
         a bare nil, so the player is told why the press did nothing. What it
         picks is `held_as` the action it amounts to, so the action queue holds
         and drops it exactly as a slot bound to that action. ]]
    if kind == "sneak" or kind == "invisible" or kind == "reraise" then
      local command, hint, action = deps.stealth.plan(kind)
      if command == nil then
        return nil, hint
      end
      -- A reraise gear rung answers enchanteditem's own plan, which runs
      -- exactly as an `enchanteditem` slot's does; a rung whose item is in
      -- another bag answers a pull plan for the same scheduler.
      if type(command) == "table" then
        return { kind = "enchanted", plan = command }
      end
      local plan = command_plan(command)
      plan.held_as = action
      return plan
    end
    -- The named-item sibling of warp: the same plan shapes, so the widget's
    -- equip -> wait -> use scheduler runs either without knowing which asked.
    if kind == "enchanteditem" then
      if not valid_name(record.action) then
        return nil, "missing item name for enchanteditem"
      end
      return { kind = "enchanted", plan = deps.enchanteditem.plan(record.action, record.target) }
    end
    return nil, "unknown action type: " .. tostring(kind)
  end

  -- The sword's click (crossbar.lua's on_mouse), one way in each direction
  -- and taking no state: see sheathe_plan and draw_plan_one_way.
  function self.sheathe()
    return sheathe_plan()
  end

  function self.draw()
    return draw_plan_one_way()
  end

  --- The console command an `assist` press sends for that target, the game's
  --- own /assist of it, or nil and the form a target takes.
  function self.assist_command(target)
    if type(target) ~= "string" or not (target:match(ASSIST_NAME) or target:match(ASSIST_TOKEN)) then
      return nil, ASSIST_FORM
    end
    return "input /assist " .. target
  end

  -- The command frontend: `//hud crossbar <name> [<arg>]` -> the same record
  -- shape a slot binds, resolved through the same path.
  function self.resolve_builtin(name, arg, state)
    -- Verbs match case-insensitively everywhere in the framework.
    name = type(name) == "string" and name:lower() or name
    if BUILTINS[name] then
      return self.resolve({ type = name, action = arg }, state)
    end
    return nil, "unknown built-in action: " .. tostring(name)
  end

  -- The icon a slot shows for a built-in; nil where the render fallback (or,
  -- later, the catalog) chooses instead.
  function self.icon_for(record, state)
    if record == nil then
      return nil
    end
    if record.type == "draw" then
      state = state or {}
      if state.mounted then
        return "dismount"
      end
      if state.weapon_drawn then
        return "disengage"
      end
      return "attack"
    end
    if record.type == "open" then
      local entry = openers[record.action]
      return entry and entry.icon
    end
    if record.type == "jc" then
      local main = jobchange.parse(record.action)
      return main and jobchange.icon(main)
    end
    local entry = BUILTINS[record.type]
    return entry and entry.icon
  end

  --- Whether `bind` has a type of that name. Validate asks it first, so a
  --- type it does not know can never be one validate passes.
  function self.is_type(kind)
    return GAME_TYPES[kind] == true
      or kind == "ct"
      or kind == "ex"
      or kind == "enchanteditem"
      or kind == "jc"
      or kind == "ra"
      or (kind ~= nil and BUILTINS[kind] ~= nil)
  end

  --- Bind-time validation: is this record something resolve() could fire?
  --- Answers true, or nil + a hint naming what is wrong. Nothing is executed
  --- -- `mr` and `warp` resolve through their collaborators, and validating
  --- a binding must not ride a mount or equip a ring.
  function self.validate(record)
    if type(record) ~= "table" then
      return nil, "a binding needs a type"
    end
    local kind = record.type
    if record.target ~= nil and type(record.target) ~= "string" then
      return nil, "target must be a string when present"
    end
    if not self.is_type(kind) then
      return nil, "unknown action type: " .. tostring(kind)
    end
    if GAME_TYPES[kind] then
      if not valid_name(record.action) then
        return nil, "/" .. kind .. " needs an action name"
      end
      return true
    end
    if kind == "ct" or kind == "ex" then
      if not valid_name(record.action) then
        return nil, kind == "ct" and "ct needs a chat line" or "ex needs a console command"
      end
      return true
    end
    if kind == "enchanteditem" then
      -- Name only. Whether the item exists, is carried, is enchanted or is
      -- charged is a question about right now, and binding is not now.
      if not valid_name(record.action) then
        return nil, "enchanteditem needs an item name"
      end
      return true
    end
    if kind == "jc" then
      if record.target ~= nil then
        return nil, "jc takes no target"
      end
      local main, complaint = jobchange.parse(record.action)
      if main == nil then
        return nil, complaint
      end
      return true
    end
    if kind == "open" then
      if openers[record.action] == nil then
        return nil, "unknown open target: " .. tostring(record.action)
      end
      return true
    end
    if kind == "ra" or BUILTINS[kind] then
      -- `open` was answered above; the rest carry no action name at all, so
      -- one silently ignored would be a binding that does not do what it says.
      if record.action ~= nil then
        return nil, kind .. " takes no action name"
      end
      return true
    end
    return nil, "unknown action type: " .. tostring(kind)
  end

  -- Built-in names must not shadow the authoring verbs (validated at load,
  -- like registry names against reserved command words), bar the documented
  -- exceptions. Answers the colliding names, in table order.
  function self.check_collisions(reserved_verbs)
    local reserved = {}
    for _, verb in ipairs(reserved_verbs) do
      reserved[verb] = true
    end
    local collisions = {}
    for _, name in ipairs(BUILTIN_NAMES) do
      if reserved[name] and not COLLISION_EXCEPTIONS[name] then
        collisions[#collisions + 1] = name
      end
    end
    return collisions
  end

  return self
end

return new
