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

--[[ The framework itself: everything XIVHud.lua would otherwise have to do.

     Core owns the registry, the per-component config service, the auto-hide
     resolver and layout mode, and it is the single place that decides whether a
     component is on screen. It touches no Windower globals — the entry point
     hands it a plain deps table — so the whole framework is exercised by specs
     with fake file I/O and a scripted mouse.

     Responsibilities that deliberately live here rather than in a component:

     - Visibility. Components expose show/hide; only core calls them, folding
       together the suppression set, the active layout slot and layout mode.
     - Persistence. A component never writes its own file; core saves through
       the handle it owns on its behalf.
     - Character scoping. Configs do not exist until login, so components are
       attached on login and detached on logout. ]]

local new_behaviors = require("lib/behaviors")
local new_buffs = require("lib/buffs")
local new_commands = require("lib/commands")
local new_config_window = require("lib/config_window")
local new_gamepad_commands = require("lib/gamepad_commands")
local new_keyboard = require("lib/keyboard")
local new_keyboard_commands = require("lib/keyboard_commands")
local new_layout = require("lib/layout")
local new_layout_mode = require("lib/layout_mode")
local new_overlay = require("lib/overlay")
local new_registry = require("lib/registry")
local new_settings = require("lib/settings")
local new_visibility = require("lib/visibility")

-- How often on_prerender may ask the client for a character before one is
-- known. Only relevant in the gap between the login event and get_player().
local CHARACTER_RETRY_SECONDS = 1
-- Once the client says we are logged in, the only thing still missing is the
-- player data, which arrives within a moment: this is the visible delay before
-- the HUD comes up, so it is checked far more often than character select is.
local LOADING_RETRY_SECONDS = 0.05

local CORE_NAMESPACE = "core"
-- Windower's mouse type for a move, as layout_mode names it.
local MOUSE_MOVE = 0
-- What the client puts in an unused buff slot.
local EMPTY_BUFF = 255
local CORE_DEFAULTS = {
  -- Grid the drag in layout mode snaps to; CTRL frees it.
  snap = 10,
  -- Active layout slot. Named slots are already in the schema; the commands
  -- that manage them are still to come.
  slot = "default",
  -- Named after XIVParty's hideCutscene: hide the HUD during the NPC
  -- conversations and cutscenes that put the player in status 4.
  hideCutscene = true,
}

local HELP = {
  "XIVHud commands:",
  "  //hud help                 this list",
  "  //hud layout               toggle layout mode: drag to move, wheel to scale,",
  "                            right-click to toggle, SHIFT + right-click for one",
  "                            piece of a component, CTRL to ignore the grid",
  "  //hud list                 components with their state",
  "  //hud show|hide <name>     turn a component on or off, or name one of the",
  "                            anchors //hud list prints to turn just that one",
  "  //hud reset <name|all>     restore configuration defaults",
  "  //hud slot <name>          switch layout slot",
  "  //hud slot list            layout slots, active one marked",
  "  //hud slot create <name>   new slot, copied from the active one",
  "  //hud slot delete <name>   remove a slot",
  "  //hud copy <from> <to>     replace one character's config with another's",
  "  //hud buffs active         your buffs right now, every one of them",
  "  //hud buffs <name> [<anchor>] [...]",
  "                            a component's buff order and filter verbs:",
  "                            list, find, top, up, down, rank, reset, filter",
  "  //hud warp [all]           go home, by the best rung you have; all takes",
  "                            every instance with you",
  "  //hud mr                   mount roulette, or dismount",
  "  //hud sneak                the sneak ladder, the same on every job",
  "  //hud invisible            the invisible ladder, likewise",
  "  //hud reraise              the best reraise you have: spell, cap, item, then gear",
  "  //hud draw                 toggle the weapon state every bar follows",
  "  //hud assist [<target>]    /assist whoever it was last given, or with a",
  "                            target, say whom until the addon unloads",
  "  //hud delay [<seconds>]    the countdown before a mount or a warp goes",
  "  //hud wsgate [<yalms>]     cancel a weaponskill aimed further off than this,",
  "                            and say so in chat; zero switches it off",
  "  //hud hidecutscene [on|off]",
  "                            hide the HUD during cutscenes",
  "  //hud queue [on|debug|off]",
  "                            hold a bar press made during a cast or the lock",
  "                            after it, and send it when the lock clears; debug",
  "                            writes each step to debug.log",
  "  //hud queue lock [<kind> <seconds>]",
  "                            how long the queue waits after an action: spell,",
  "                            weaponskill, ability, item, ranged or interrupted",
  "  //hud gamepad [on|off]     whether an XInput pad's gestures drive their",
  "                            behaviors, which pad is read, and the map's problems",
  "  //hud gamepad list | bind <gesture> ... | unbind <gesture>",
  "                            the pad's map: bind takes a slot's words, a",
  "                            behavior or key <name>; a gesture is like lt+y",
  "  //hud keyboard [on|off]    whether the keyboard map hands keys to their",
  "                            behaviors - the crossbar's and the hotbar's, as",
  "                            it ships; off, no key reaches either bar",
  "  //hud keyboard list        every key the map binds and what it does",
  "  //hud config [<name>]      the settings window: the options above and the",
  "                            components' own, changed with a click; name a",
  "                            component, or global, to open on its panel",
  "  //hud <name> ...           pass a command to a component",
  "  //hud <alias> ...          a component answers to its short name too,",
  "                            which //hud list prints beside it",
}

local function new(deps)
  local self = {}
  local registry
  local core_handle
  -- `//hud config`'s window. Built once the tuners it reaches exist, far
  -- below; everything above that closes or hides it reads this.
  local config_window
  local next_character_check = nil
  local awaiting_login = false
  -- Asked of the client once, at load - an addon (re)loaded in a background
  -- client must not read the pad - and told by the focus events after. One
  -- that cannot be asked is taken as focused, as it was before the asking.
  local focused = true
  if deps.has_focus ~= nil then
    local asked, answer = pcall(deps.has_focus)
    focused = not asked or answer ~= false
  end
  -- Hands a list of the pad's edges to the behaviours; defined beside the
  -- keyboard dispatch, far below, and used by the unload above it.
  local deliver_pad
  -- `//hud gamepad` (lib/gamepad_commands), built with the behaviours below.
  local gamepad_commands = nil
  -- The keyboard map (lib/keyboard), its file and `//hud keyboard`, likewise.
  local keyboard, keyboard_handle, keyboard_commands = nil, nil, nil

  -- Lets go of everything the pad holds, game keys and components' behaviours
  -- alike, on the paths that must finish whatever a component or the
  -- injection does: a lost focus has the bars still to tell, and an unload a
  -- teardown still to run.
  local function release_pad()
    if deps.gamepad ~= nil then
      pcall(function()
        deliver_pad(deps.gamepad.release())
      end)
    end
  end

  -- The keys the keyboard map holds, on the same paths and a switch-off.
  local function release_keys()
    if keyboard ~= nil then
      pcall(keyboard.release)
    end
  end

  local function say(message)
    deps.chat(message)
  end

  local commands = new_commands({
    components = function()
      return registry and registry.names() or {}
    end,
    aliases = function()
      return registry and registry.alias_map() or {}
    end,
  })

  local settings = new_settings({
    read_file = deps.read_file,
    write_file = deps.write_file,
    -- So reset can clear a component's directory store, not just its file.
    list_dir = deps.list_dir,
    delete_file = deps.delete_file,
    notify = say,
  })

  registry = new_registry({ reserved = commands.reserved, notify = say })

  local function core_config()
    return core_handle and core_handle.get() or nil
  end
  self.config = core_config

  --[[ The gamepad bridge's settings belong to the machine, not a character
       (Kevin, 2026-10-20): one file, data/gamepad.lua, read before any login
       so the pad works at the character screen, and the same for everyone
       who logs in. ]]
  local gamepad_handle = deps.gamepad ~= nil and settings.register_global("gamepad", deps.gamepad.config_defaults())
    or nil

  function self.gamepad_config()
    return gamepad_handle and gamepad_handle.get() or nil
  end

  -- Every behaviour a registered component declares, as `<component>.<name>`.
  local function component_behaviors()
    local names = {}
    for _, component in ipairs(registry.all()) do
      local declared = type(component.behaviors) == "function" and component.behaviors() or nil
      if type(declared) == "table" then
        for _, name in ipairs(declared) do
          names[#names + 1] = component.name .. "." .. name
        end
      end
    end
    return names
  end

  -- Answers whether the component took the key behind a press.
  local function deliver_behavior(qualified, down, cancelled)
    local name, behavior = qualified:match("^([^.]+)%.(.+)$")
    local component = name ~= nil and registry.get(name) or nil
    if component ~= nil and type(component.on_behavior) == "function" then
      return component.on_behavior(behavior, down, cancelled) == true
    end
    return false
  end

  --[[ The behaviours (lib/behaviors), only where a bridge or the keyboard map
       drives them, and each one's verbs. An action needs a character: logged
       out, it does nothing. `behavior_actions` is the action service's typed
       half - bind's parser and labeller, its types and its validate - absent
       where the service did not load. ]]
  local behavior_actions = deps.behavior_actions or {}
  local behaviors = nil
  if deps.gamepad ~= nil or deps.keyboard_map == true then
    behaviors = new_behaviors({
      send_key = deps.send_key,
      validate = behavior_actions.validate,
      -- Where a slot's press would not go, neither does a behaviour's action.
      fire_action = function(record)
        if deps.actions == nil or settings.character() == nil then
          return
        end
        if self.suppressed() or self.layout_active() or self.config_active() then
          return
        end
        if deps.actions.edit_owner ~= nil and deps.actions.edit_owner() ~= nil then
          return
        end
        -- `from` is for the service's debug log: no slot was pressed.
        deps.actions.fire(record, { from = "a gesture or a key" })
      end,
      components = component_behaviors,
      deliver = deliver_behavior,
    })
  end
  if deps.gamepad ~= nil then
    gamepad_commands = new_gamepad_commands({
      gamepad = deps.gamepad,
      behaviors = behaviors,
      parse_action = behavior_actions.parse,
      is_action_type = behavior_actions.is_type,
      describe_action = behavior_actions.describe,
      reload = function()
        return gamepad_handle.load()
      end,
      save = function()
        gamepad_handle.save()
      end,
      focused = function()
        return focused
      end,
    })
  end
  --[[ The keyboard map (2026-11-09): keys as behaviours, the crossbar's own
       as it ships, in one machine-wide file as the pad's map is. Not in safe
       mode, where the entry point leaves `keyboard_map` out. ]]
  if deps.keyboard_map == true then
    keyboard = new_keyboard({
      config = function()
        return keyboard_handle and keyboard_handle.get() or nil
      end,
      deliver = function(behavior, down, cancelled)
        return behaviors.edge(behavior, down, cancelled)
      end,
      is_component = behaviors.is_component,
      check = behaviors.check,
      chat_open = deps.chat_open,
    })
    keyboard_handle = settings.register_global("keyboard", keyboard.config_defaults())
    keyboard_commands = new_keyboard_commands({
      keyboard = keyboard,
      reload = function()
        return keyboard_handle.load()
      end,
      save = function()
        keyboard_handle.save()
      end,
      release = release_keys,
      describe_action = behavior_actions.describe,
    })
  end

  --- Whether a gesture's behaviour can work: true, or nil and why. The
  --- bridge asks, to name the map's dead entries.
  function self.behavior_check(value)
    if behaviors == nil then
      return nil, "the gamepad bridge did not load"
    end
    return behaviors.check(value)
  end

  --- Whether a gesture's behaviour is a component's own. The bridge asks,
  --- to keep only the rest back for a tap.
  function self.behavior_is_component(value)
    return behaviors ~= nil and behaviors.is_component(value)
  end

  --[[ The action service's tuning lives in core.lua beside snap and
       hideCutscene: the travel delay was never meant to vary by slot, and a
       slot-scoped home would have meant a settings handle for something
       that is not a component (Kevin, 2026-09-06). The service names its
       own defaults; without the service core.lua carries none of them. ]]
  local function core_defaults()
    local defaults = {}
    for key, value in pairs(CORE_DEFAULTS) do
      defaults[key] = value
    end
    if deps.actions ~= nil and deps.actions.config_defaults ~= nil then
      for key, value in pairs(deps.actions.config_defaults()) do
        defaults[key] = value
      end
    end
    return defaults
  end

  local layout = new_layout({
    screen = deps.screen,
    snap_size = function()
      local config = core_config()
      return config and config.snap or CORE_DEFAULTS.snap
    end,
  })

  local visibility = new_visibility({ now = deps.now })

  -- The layout-mode highlight and name label per component. Purely feedback:
  -- layout mode force-shows every widget, so without it the right-click enable
  -- toggle would change nothing the user can see.
  local overlay = new_overlay({
    new_image = deps.new_image,
    new_text = deps.new_text,
    texture = deps.overlay_texture,
  })

  -- Config handles, keyed by component name. A component only ever reaches its
  -- own, which is what keeps the per-component isolation honest.
  local handles = {}

  local function active_slot()
    local config = core_config()
    local slot = config and config.slot
    -- The name becomes a path segment, and this one arrives from a file: core.lua
    -- is hand-editable and `//hud copy` imports another character's. Everything
    -- else that takes a slot name checks it (the parser, the directory listing,
    -- the store); this is the one that would otherwise compose `..` into a path
    -- that `//hud reset` deletes inside.
    if type(slot) == "string" and slot:match("^[%w_]+$") then
      return slot
    end
    return CORE_DEFAULTS.slot
  end

  -- The placement a component ships with, seeding its layout.lua and repairing
  -- whatever a hand edit left unusable in it.
  local function layout_defaults_of(component)
    local defaults = component.defaults or {}
    return defaults.layout
  end

  -- The anchor names of a multi-anchor component (touchpoint 2), or nil for
  -- the single-anchor majority - the pinned detection: an optional `anchors()`
  -- member, never an implicit convention.
  local function anchor_names(component)
    local names = component.anchors and component.anchors()
    -- A non-table answer reads as no anchors, matching layout_mode.
    if type(names) ~= "table" then
      return nil
    end
    return names
  end

  -- The component's layout state in the active slot, or nil while logged out.
  local function state_of(component)
    local handle = handles[component.name]
    local state = handle and handle.layout()
    if not state then
      return nil
    end
    layout.repair(state, layout_defaults_of(component))
    -- Repair in place rather than only on the way to the prims, so `//hud list`
    -- and the next wheel step work from the same number that is on screen.
    local names = anchor_names(component)
    if names then
      for _, name in ipairs(names) do
        local anchor = state.anchors and state.anchors[name]
        if anchor then
          anchor.scale = layout.clamp_scale(anchor.scale)
        end
      end
    else
      state.scale = layout.clamp_scale(state.scale)
    end
    return state
  end

  --[[ Whether one anchor is switched on. ABSENT means shown, unlike the
       widget's own `visible`, which must be `true` exactly: an anchor gains
       the key only when the user switches it off, so a layout file carries
       nothing for the anchors nobody has touched, and a component that wants
       one off by default says so in its own layout defaults. ]]
  local function anchor_shown(anchor)
    return anchor ~= nil and anchor.visible ~= false
  end

  -- One anchor's pos/scale-bearing state, or the whole slot state when
  -- `anchor` is nil. nil for an anchor the component lists but its defaults
  -- never seeded - a component authoring bug the callers skip over.
  local function placement_of(component, anchor)
    local state = state_of(component)
    if state and anchor then
      return state.anchors and state.anchors[anchor] or nil
    end
    return state
  end

  -- Layout is core's file, so this is the only thing that writes it.
  local function persist(component)
    local handle = handles[component.name]
    if handle then
      handle.save_layout()
    end
  end

  -- Handed to a component on attach so it can write its *own* config after a
  -- change of its own (a `//hud <name> ...` command). It reaches config.lua
  -- alone: layout.lua is core's, and a component never reaches another
  -- component's handle at all.
  local function saver_for(component)
    return function()
      local handle = handles[component.name]
      if handle then
        handle.save_config()
      end
    end
  end

  --[[ The directory store, for a component declaring `wants_store = true`:
       the files it adds beside the config.lua and layout.lua core writes into
       `data/<Character>/<slot>/<component>/`, the shape per-job configuration
       needs. The closures re-read the handle on every call
       rather than capturing its state, so one accessor stays valid across
       re-attaches and reloads. Everyone else keeps the two-argument attach
       they always had. ]]
  local function store_for(component)
    if not component.wants_store then
      return nil
    end
    local handle = handles[component.name]
    return {
      load = function(name)
        return handle.store_load(name)
      end,
      save = function(name, value)
        return handle.store_save(name, value)
      end,
    }
  end

  local function attach(component)
    local handle = handles[component.name]
    component.attach(handle.get(), saver_for(component), store_for(component))
  end

  -- Bounds are read after the position and scale have been pushed, so the
  -- highlight tracks the widget through a drag or a wheel-scale. A
  -- multi-anchor component gets one highlight per anchor, under a per-anchor
  -- key that doubles as the label naming the anchor.
  local function overlay_key(component, anchor)
    return anchor and (component.name .. ":" .. anchor) or component.name
  end

  local function apply_anchor_overlay(component, state, anchor)
    local key = overlay_key(component, anchor)
    if not self.layout_active() or visibility.suppressed() then
      overlay.hide(key)
      return
    end

    local x, y, width, height = component.get_bounds(anchor)
    if not x then
      overlay.hide(key)
      return
    end
    -- Both switches light the box: an anchor of a widget the user has switched
    -- off reads as hidden, which is what it is.
    local lit = state.visible == true
    if anchor then
      lit = lit and anchor_shown(state.anchors and state.anchors[anchor])
    end
    overlay.show(key, x, y, width, height, lit)
  end

  local function apply_overlay(component, state)
    local names = anchor_names(component)
    if names then
      for _, name in ipairs(names) do
        apply_anchor_overlay(component, state, name)
      end
    else
      apply_anchor_overlay(component, state, nil)
    end
  end

  -- Pushes one placement - an anchor's, or the whole widget's when `anchor`
  -- is nil - and repairs it back on screen. A position can arrive off screen
  -- from a hand-edited file, a resolution change or `//hud copy`; left alone,
  -- layout mode's hit test could never reach the widget again. Bounds are
  -- only known once the position and scale are on the component, hence the
  -- second set_pos.
  local function apply_placement(component, placement, anchor)
    -- Anchored defaults on a widget with no anchors() member: layout.repair
    -- keys off the defaults and strips the top-level pos, while detection here
    -- keys off the member - skip the mismatch rather than crash the apply.
    if type(placement.pos) ~= "table" then
      return
    end
    component.set_scale(placement.scale, anchor)
    component.set_pos(placement.pos.x, placement.pos.y, anchor)

    local bounds_x, bounds_y, width, height = component.get_bounds(anchor)
    if bounds_x then
      local x, y = layout.clamp(bounds_x, bounds_y, width, height)
      if x ~= placement.pos.x or y ~= placement.pos.y then
        placement.pos.x, placement.pos.y = x, y
        component.set_pos(x, y, anchor)
      end
    end
  end

  -- The one decision about whether a component is on screen. Layout mode
  -- force-shows everything (including components the user has switched off, so
  -- they can be re-enabled), but a suppression reason still outranks it.
  local function apply(component)
    local state = state_of(component)
    if not state then
      component.hide()
      return
    end

    local names = anchor_names(component)
    if names then
      for _, name in ipairs(names) do
        local anchor = state.anchors and state.anchors[name]
        if anchor then
          apply_placement(component, anchor, name)
        end
      end
    else
      apply_placement(component, state, nil)
    end
    if component.set_preview then
      component.set_preview(self.layout_active())
    end

    if visibility.suppressed() then
      component.hide()
    elseif self.layout_active() then
      -- Force-shows every anchor, the hidden ones included: a hidden anchor
      -- that stayed hidden here could never be dragged or switched back on.
      component.show()
    elseif state.visible ~= true then
      component.hide()
    else
      --[[ The widget's own switch FIRST, always: a widget hears that it is on
           screen through the bare show whether or not it has anchors, so one
           written to the single-anchor contract cannot be left blank by a
           framework that only ever addressed its anchors. It means the widget
           is on with every anchor on - which is the whole of what layout mode
           sends, and how a hidden anchor comes back up there to be dragged -
           and the pass below then states each anchor explicitly rather than
           leaving the widget to infer the ones it did not hear about. An
           anchor with no state entry was never placed either, so it is left
           alone rather than addressed. ]]
      component.show()
      if names and state.anchors then
        for _, name in ipairs(names) do
          local anchor = state.anchors[name]
          if anchor then
            if anchor_shown(anchor) then
              component.show(name)
            else
              component.hide(name)
            end
          end
        end
      end
    end

    apply_overlay(component, state)
  end

  local function apply_all()
    for _, component in ipairs(registry.all()) do
      apply(component)
    end
    -- Suppression outranks the settings window as it does layout mode.
    config_window.set_hidden(visibility.suppressed())
  end

  local layout_mode = new_layout_mode({
    layout = layout,
    components = function()
      return registry.all()
    end,
    state = placement_of,
    apply = apply,
    persist = persist,
  })

  function self.layout_active()
    return layout_mode.active()
  end

  -- For an input-consuming component's guards: whether the auto-hide resolver
  -- is currently hiding the HUD (cutscene, zoning, logged out).
  function self.suppressed()
    return visibility.suppressed()
  end

  -- The other half of suppressed() for the same guards: the USER's visible
  -- flag for one component. Suppression and a user hide both reach a widget
  -- as hide(), and only core can say which is which - the flag is what
  -- `//hud show|hide` and layout mode's right-click write, untouched by
  -- suppression, so a guard ranking disabled above suppressed reads it.
  function self.component_visible(name)
    local component = registry.get(name)
    if component == nil then
      return false
    end
    local state = state_of(component)
    return state ~= nil and state.visible == true
  end

  function self.character()
    return settings.character()
  end

  function self.names()
    return registry.names()
  end

  -- Registers a constructed component: claims its config namespace and, when a
  -- character is already logged in, attaches it straight away.
  function self.register(component)
    registry.register(component)
    handles[component.name] = settings.register(component.name, component.defaults)
    if settings.character() then
      attach(component)
    end
    apply(component)
    return component
  end

  local function set_layout_mode(on)
    if on then
      -- Layout mode owns the mouse outright, so the settings window gives
      -- way to it exactly as a binder does.
      config_window.close()
      layout_mode.enter()
    else
      layout_mode.exit()
    end
    deps.set_input_capture(on)
  end

  -- Pushes freshly loaded configuration into the framework and the components.
  -- Shared by login and by `//hud copy`, which replaces the files underneath us.
  local function apply_settings(name)
    local config = core_config()
    visibility.set_logged_in(name ~= nil)
    visibility.set_hide_event(not config or config.hideCutscene ~= false)
    -- Reloading mid-cutscene must not flash the HUD back on: take the status
    -- the player is already in, rather than waiting for the next transition.
    local player = name and deps.get_player() or nil
    visibility.set_status(player and player.status or nil)

    for _, component in ipairs(registry.all()) do
      if name then
        attach(component)
      else
        component.detach()
      end
    end

    apply_all()
  end

  -- Login, logout and character switch all land here. Returns true when the
  -- character actually changed, so callers can avoid needless re-attaching.
  local function set_character(name)
    if not settings.set_character(name) then
      return false
    end
    -- What it was showing was the outgoing character's.
    config_window.close()

    if not core_handle then
      -- Character-scoped, not slot-scoped: core holds the active slot, so its
      -- own file cannot live inside one.
      core_handle = settings.register_character(CORE_NAMESPACE, core_defaults())
    end

    -- Nothing else ever writes core's file, so create it on the first login for
    -- a character: an option the user cannot see is an option they do not have.
    if name and not deps.read_file(core_handle.path()) then
      core_handle.save()
    end

    -- Every component's directory hangs off the active slot, which is core's
    -- to know, so announce it before anything reads a config. A logout needs
    -- no announcement: set_character has already un-scoped every component.
    if name then
      settings.set_slot(active_slot())
    end

    --[[ Who is being played has changed, and core is the only thing that knows
         it: the `login` event fires before the client can name anybody, and a
         switch can resolve here without one at all (see the prerender search).
         Anything holding client state for a whole character - the player
         service does - has to be told, and told BEFORE the attach below, or the
         incoming character's first tick reads the outgoing one. Optional: a
         deps table that does not carry it simply is not told. ]]
    if deps.on_scope_change then
      deps.on_scope_change(name)
    end

    apply_settings(name)
    return true
  end

  -- The character to scope configuration to, or nil while the client cannot say
  -- yet. Deliberately asks for nothing but the name: a component that needs the
  -- player's data waits for it itself, because the client fills that in field by
  -- field and there is no one signal that says it is all there. parambar does
  -- exactly that.
  local function character_to_scope()
    if deps.logged_in and not deps.logged_in() then
      return nil
    end
    local player = deps.get_player()
    local name = player and player.name
    -- The name is briefly an empty string around zone-in; scoping configs to
    -- `data//<slot>/<component>/` on the strength of that would be worse than
    -- waiting a frame.
    if type(name) ~= "string" or name == "" then
      return nil
    end
    return name
  end

  -- A login the client cannot resolve yet leaves the character already scoped
  -- alone - dropping one is on_logout's job - and leaves `awaiting_login` set,
  -- because the login event is a one-shot and on_prerender otherwise only looks
  -- when there is no character at all.
  local function catch_up()
    local name = character_to_scope()
    if name then
      awaiting_login = false
      set_character(name)
    end
  end

  local function login_event()
    awaiting_login = true
    -- Whatever slot the retry booked while nobody was logged in is a second the
    -- player would now spend watching a blank HUD.
    next_character_check = nil
    catch_up()
  end

  function self.on_load()
    login_event()
  end

  function self.on_login()
    login_event()
  end

  function self.on_logout()
    if layout_mode.active() then
      set_layout_mode(false)
    end
    set_character(nil)
    if deps.actions ~= nil then
      deps.actions.on_logout()
    end
  end

  function self.on_unload()
    if layout_mode.active() then
      set_layout_mode(false)
    end
    config_window.close()
    -- A game key held through `setkey` would stay down after the addon goes.
    release_pad()
    release_keys()
    overlay.destroy_all()
    registry.destroy_all()
    handles = {}
  end

  function self.on_status_change(new_status, old_status)
    if visibility.set_status(new_status) then
      apply_all()
    end
    self.dispatch("status", new_status, old_status)
  end

  function self.on_zone_change()
    if visibility.zone_changed() then
      apply_all()
    end
  end

  -- Components are fed every frame rather than on a core-owned throttle: the
  -- bars ease their width per frame, and a component that only polls can time
  -- its own refresh. Components keep receiving updates while suppressed so
  -- their data is current the moment they come back.
  function self.on_prerender()
    -- The `login` event can fire before get_player() has a name, so keep looking
    -- until it does. Throttled, at two speeds: a login already
    -- under way is the player watching a blank HUD, while an empty character
    -- select is worth no more than a poll a second.
    if awaiting_login or not settings.character() then
      local now = deps.now()
      if not next_character_check or now >= next_character_check then
        local live = deps.logged_in and deps.logged_in() or false
        next_character_check = now + (live and LOADING_RETRY_SECONDS or CHARACTER_RETRY_SECONDS)
        if live then
          catch_up()
        end
      end
    end

    if visibility.tick() then
      apply_all()
    end
    -- The action service ticks BEFORE any bar: its per-frame target memo is
    -- re-armed there, and a warp poll or a countdown is a press already
    -- made, answered whether or not any bar is on screen or a character is
    -- scoped (the logout already dropped whatever belonged to one).
    if deps.actions ~= nil then
      deps.actions.tick()
    end
    if not settings.character() then
      return
    end
    for _, component in ipairs(registry.all()) do
      if component.update then
        component.update()
      end
    end
  end

  -- Forwards a game event (hp change, status change, …) to every component.
  function self.dispatch(event, ...)
    if not settings.character() then
      return
    end
    for _, component in ipairs(registry.all()) do
      if component.update then
        component.update(event, ...)
      end
    end
  end

  --[[ An event a prior addon already took is answered here and never reaches
       a component, so the component signature carries no `blocked`: it would
       be false on every call the dispatch can make. ]]
  function self.on_mouse(mouse_type, x, y, delta, blocked)
    -- Suppression outranks layout mode, so nothing is on screen to grab.
    if blocked or visibility.suppressed() then
      return false
    end
    -- Layout mode owns the mouse outright while it is on; entering it exits a
    -- component's edit mode, so the two never contend (touchpoint 3).
    if layout_mode.active() then
      return layout_mode.mouse(mouse_type, x, y, delta)
    end
    -- So does the settings window: a click that misses it is the game's,
    -- never a component's, for as long as it is open.
    if config_window.active() then
      return config_window.mouse(mouse_type, x, y, delta)
    end
    local block = false
    for _, component in ipairs(registry.all()) do
      if component.on_mouse then
        block = component.on_mouse(mouse_type, x, y, delta) == true or block
      end
    end
    return block
  end

  function self.wants_mouse()
    for _, component in ipairs(registry.all()) do
      if component.on_mouse then
        return true
      end
    end
    return false
  end

  --[[ Keyboard events flow whenever the handler is registered: to layout mode
       for its CTRL tracking, and to every component that declares an
       `on_keyboard` member. A component's `true` propagates out to Windower as
       the block. Deliberately NOT gated on layout mode, suppression or login
       (pinned 2026-08-16): a consumer's dedicated keys must stay blocked and
       its key state must keep tracking through all three - the inertness lives
       in the component's own input module, not in dispatch going quiet. The
       full signature is forwarded; `blocked` in particular feeds the
       inbound-blocked guard. ]]
  local function deliver_key(key, down, flags, blocked)
    layout_mode.key(key, down)
    --[[ The block ACCUMULATES through the walk (2026-09-06): a later
         component sees a key an earlier one took as already blocked, exactly
         as it sees one a prior addon took. Delivery is unchanged; only the
         flag carries more. ]]
    local block = false
    for _, component in ipairs(registry.all()) do
      if component.on_keyboard then
        local took = component.on_keyboard(key, down, flags, blocked or block) == true
        block = block or took
      end
    end
    return block
  end

  -- The keyboard's events. The keyboard map is offered each key first, and
  -- a key it takes reaches the components as taken.
  function self.on_keyboard(key, down, flags, blocked)
    local taken = keyboard ~= nil and keyboard.on_key(key, down, blocked == true) or false
    local block = deliver_key(key, down, flags, blocked or taken)
    return taken or block
  end

  --[[ Every edge is delivered even when a component throws on one - a lost
       let-go would leave a side held - and the first error is raised after,
       for the entry point's own guard to report: the pad has a handler of
       its own, so a failure here never counts against the frame tick. ]]
  deliver_pad = function(edges)
    local failure = nil
    for _, edge in ipairs(edges) do
      local ok, err = pcall(behaviors.edge, edge.behavior, edge.down, edge.cancelled)
      if not ok and failure == nil then
        failure = err
      end
    end
    if failure ~= nil then
      error(failure, 0)
    end
  end

  --- One poll of the pad, its edges handed to the behaviours - logged in or
  --- not, as keyboard delivery runs, but never out of focus: XInput reads the
  --- pad whichever window has it. The first with the bridge on says what is
  --- wrong with the map, once.
  function self.pump_gamepad()
    if deps.gamepad == nil or not focused then
      return
    end
    if deps.gamepad.enabled() then
      for _, line in ipairs(gamepad_commands.unsaid_problems()) do
        say(line)
      end
    end
    deliver_pad(deps.gamepad.poll())
  end

  --- Lets go of everything the pad holds, for the entry point: its guard has
  --- switched the pump off, and nothing will poll the pad again.
  function self.release_gamepad()
    release_pad()
  end

  --- Lets go of everything the keyboard map holds, for the entry point: its
  --- guard has switched the keyboard handler off, and no key's up will be
  --- heard again.
  function self.release_keyboard()
    release_keys()
  end

  --- A lost focus strands everything held: the pad and the keyboard map let
  --- go of their own, and the keyboard's ups never come - the components
  --- forget those themselves.
  function self.on_focus(gained)
    focused = gained
    if not gained then
      release_pad()
      release_keys()
    end
  end

  -- Whether the keyboard handler is worth registering at all: the entry point
  -- keeps it always-on when some component consumes keys, or the keyboard
  -- map does, and layout-mode-only otherwise.
  function self.wants_keyboard()
    if keyboard ~= nil then
      return true
    end
    for _, component in ipairs(registry.all()) do
      if component.on_keyboard then
        return true
      end
    end
    return false
  end

  local function require_character()
    if settings.character() then
      return true
    end
    say("log in first - XIVHud configuration is per character")
    return false
  end

  --[[ The buff verbs live behind one framework word so the same grammar
       reaches every component that draws buffs. `active` is core's own: the
       player's buffs as the client reports them, in the SHIPPED order rather
       than any component's - the priority overrides are each component's and
       core holds none. Everything else goes to the component's `handle_buffs`,
       an opt-in member exactly like `anchors()`. ]]
  local buff_names = new_buffs({ name = "hud", resources = deps.resources })

  local function say_lines(reply)
    if type(reply) == "table" then
      for _, line in ipairs(reply) do
        say(line)
      end
    elseif reply then
      say(reply)
    end
  end

  local function say_active_buffs()
    local player = deps.get_player()
    local ids = {}
    for _, id in ipairs(player and player.buffs or {}) do
      if id ~= EMPTY_BUFF then
        ids[#ids + 1] = id
      end
    end
    if #ids == 0 then
      say("you have no buffs")
      return
    end
    local ranks = buff_names.order({})
    buff_names.sort(ids, ranks)
    say(("you have %d buff(s):"):format(#ids))
    for _, id in ipairs(ids) do
      say(("  %d  %s"):format(id, buff_names.name(id)))
    end
  end

  local function run_buffs(action)
    if action.op == "active" then
      say_active_buffs()
      return
    end
    local component = registry.get(action.component)
    if not component.handle_buffs then
      say(component.name .. " draws no buffs")
      return
    end
    say_lines(component.handle_buffs(action.args))
  end

  --[[ A component cannot reach a sibling, so a buff order one of them
       changed reaches the others through here: every OTHER component
       declaring `adopt_buff_order`, an opt-in member detected as
       `handle_buffs` is, is handed it - the status bar's `partyorder`, read
       by the party list. Nothing is attached while logged out, so nothing
       is handed then. It runs inside the sender's own handlers - a drop is
       the mouse handler, where five errors switch the mouse off for every
       component - so a receiver's error is said rather than thrown, and the
       rest are still handed the order. Answers how many took it (a receiver
       answering true), so the sender cannot claim a replacement nobody
       made. ]]
  function self.buff_order_changed(from, priority)
    local took = 0
    if not settings.character() then
      return took
    end
    for _, component in ipairs(registry.all()) do
      if component.name ~= from and component.adopt_buff_order then
        local ok, answer = pcall(component.adopt_buff_order, priority)
        if not ok then
          say(("%s could not take the buff order: %s"):format(component.name, tostring(answer)))
        elseif answer == true then
          took = took + 1
        end
      end
    end
    return took
  end

  -- One line for a single-anchor component; a headline plus one indented line
  -- per anchor otherwise, since four placements do not fit one chat line.
  local function describe(component)
    local state = state_of(component)
    -- The alias rides the listing rather than the help text: it is a property
    -- of the component, and help cannot name components it does not know.
    local title = component.alias and (component.name .. " (" .. component.alias:lower() .. ")") or component.name
    if not state then
      return { "  " .. title .. " - not loaded" }
    end
    local shown = state.visible == true and "shown" or "hidden"
    local names = anchor_names(component)
    -- A placement apply skipped (anchored defaults, no anchors() member) has
    -- no pos to format; the headline still names the component and its state.
    if not names and type(state.pos) ~= "table" then
      return { string.format("  %s - %s", title, shown) }
    end
    if not names then
      return {
        string.format("  %s - %s, pos %d,%d, scale %.2f", title, shown, state.pos.x, state.pos.y, state.scale),
      }
    end
    local lines = { string.format("  %s - %s", title, shown) }
    for _, name in ipairs(names) do
      local anchor = state.anchors and state.anchors[name]
      if anchor then
        -- The same word as the headline: it is the same framework switch, one
        -- scope narrower, and an anchor of a hidden widget reads as on so the
        -- two lines say what would come back.
        lines[#lines + 1] = string.format(
          "    %s - %s, pos %d,%d, scale %.2f",
          name,
          anchor_shown(anchor) and "shown" or "hidden",
          anchor.pos.x,
          anchor.pos.y,
          anchor.scale
        )
      end
    end
    return lines
  end

  --[[ `//hud show|hide <component> [<anchor>]`. Naming an anchor moves that
       anchor's own switch and leaves the widget's alone; the two are
       independent, so hiding every anchor still reports the widget as shown.
       An unusable name is REFUSED rather than stored: it would become a key
       nothing ever reads, and the component would go on drawing. ]]
  local function set_visible(component, visible, anchor)
    local state = state_of(component)
    if anchor == nil then
      state.visible = visible
    else
      local names = anchor_names(component)
      if not names then
        local verb = visible and "show" or "hide"
        say(("%s has no anchors - use '//hud %s %s'"):format(component.name, verb, component.name))
        return
      end
      local entry = state.anchors and state.anchors[anchor:lower()]
      if not entry then
        say(("%s has no anchor '%s' - it has %s"):format(component.name, anchor, table.concat(names, ", ")))
        return
      end
      -- Written both ways round, not cleared: a file that says an anchor is on
      -- reads the same as one that never mentioned it, and it is the answer to
      -- a command the user just gave.
      entry.visible = visible
      -- The two switches are independent, so switching an anchor on under a
      -- widget the user has switched off is not an error - but it draws
      -- nothing, and a command that produces no output and no widget cannot be
      -- told from one that failed.
      if visible and state.visible ~= true then
        say(("%s itself is hidden - '//hud show %s' to bring it back"):format(component.name, component.name))
      end
    end
    persist(component)
    apply(component)
  end

  local function reset(component)
    handles[component.name].reset()
    attach(component)
    apply(component)
  end

  --[[ Config trees ------------------------------------------------------- ]]

  local function character_dir(name)
    return "data/" .. name
  end

  -- Empties a config tree. Deleting the files is what makes a copy a
  -- replacement; a directory left behind because it cannot be removed is
  -- harmless, so its failure is not worth reporting.
  local function delete_tree(path)
    local removed = 0
    for _, entry in ipairs(deps.list_dir(path) or {}) do
      if entry ~= "." and entry ~= ".." then
        local child = path .. "/" .. entry
        if deps.is_dir(child) then
          removed = removed + delete_tree(child)
        elseif deps.delete_file and deps.delete_file(child) then
          removed = removed + 1
        end
      end
    end
    if deps.delete_file then
      deps.delete_file(path)
    end
    return removed
  end

  -- Copies a config tree file by file, recursing into the directories under it.
  -- Returns how many files were written and how many failed. Callers empty the
  -- destination with delete_tree first, so what this leaves behind is the
  -- source and nothing else.
  local function copy_tree(from, to)
    local copied, failed = 0, 0
    for _, entry in ipairs(deps.list_dir(from) or {}) do
      -- Recursing into "." would never terminate.
      if entry ~= "." and entry ~= ".." then
        local source, target = from .. "/" .. entry, to .. "/" .. entry
        if deps.is_dir(source) then
          local ok, bad = copy_tree(source, target)
          copied, failed = copied + ok, failed + bad
        else
          local contents = deps.read_file(source)
          if type(contents) == "string" and deps.write_file(target, contents) ~= false then
            copied = copied + 1
          else
            failed = failed + 1
          end
        end
      end
    end
    return copied, failed
  end

  --[[ Layout slots ------------------------------------------------------- ]]

  --[[ Whether a directory is a slot, which is not the same question as whether
       it exists. A slot holds one directory per component, and the files are a
       level below that; both halves are load-bearing:

       - `os.remove` refuses a directory outright on Windows, so deleting a slot
         empties its tree and leaves every directory in it standing. Asking
         `dir_exists` alone would go on offering a slot the player deleted, and
         refuse to let them re-create it.
       - A directory of loose files is not an empty slot, it is something else -
         `data/<Character>/<component>/` as a pre-slot install wrote it. ]]
  local function is_slot_dir(dir)
    for _, entry in ipairs(deps.list_dir(dir) or {}) do
      local component = dir .. "/" .. entry
      if entry ~= "." and entry ~= ".." and deps.is_dir(component) then
        for _, file in ipairs(deps.list_dir(component) or {}) do
          if file ~= "." and file ~= ".." and not deps.is_dir(component .. "/" .. file) then
            return true
          end
        end
      end
    end
    return false
  end

  -- Slot names are compared case-insensitively throughout: the name in core.lua
  -- and the directory on disk are two different sources, and a hand edit can
  -- have them disagree. The path segment works either way on Windows.
  local function same_slot(one, other)
    return type(one) == "string" and type(other) == "string" and one:lower() == other:lower()
  end

  -- A slot is a directory under the character's own. `default` and the active
  -- slot always count, whether or not either has been written to disk yet - and
  -- the directory is added first, so its casing is the one that survives.
  local function slot_names()
    local seen, names = {}, {}
    local function add(name)
      if type(name) == "string" and name ~= "" and not seen[name:lower()] then
        seen[name:lower()] = true
        names[#names + 1] = name
      end
    end

    local character = settings.character()
    if character and deps.list_dir then
      local root = character_dir(character)
      for _, entry in ipairs(deps.list_dir(root) or {}) do
        -- core.lua sits beside the slots, and a slot name has to be typeable as
        -- a command word: a directory that is neither is not a slot.
        local child = root .. "/" .. entry
        if entry:match("^[%w_]+$") and deps.is_dir(child) and is_slot_dir(child) then
          add(entry)
        end
      end
    end
    add("default")
    add(active_slot())

    table.sort(names)
    for index, name in ipairs(names) do
      if name:lower() == "default" and index > 1 then
        table.remove(names, index)
        table.insert(names, 1, "default")
        break
      end
    end
    return names
  end

  -- Directory names are hand-editable, so a stored slot may not be lowercase
  -- even though the parser lowercases what the user types. Returns the stored
  -- name, which is the path segment.
  local function resolve_slot(name)
    for _, known in ipairs(slot_names()) do
      if known:lower() == name:lower() then
        return known
      end
    end
    return nil
  end

  local function say_slots()
    say("XIVHud layout slots:")
    for _, name in ipairs(slot_names()) do
      say("  " .. name .. (same_slot(name, active_slot()) and "  (active)" or ""))
    end
  end

  local function slot_switch(name)
    local slot = resolve_slot(name)
    if not slot then
      say("no layout slot named '" .. name .. "'")
      say_slots()
      return
    end

    if same_slot(slot, active_slot()) then
      -- Still written down, and only then: `active_slot` answers `default` for a
      -- stored value it rejected, so returning here without writing would leave
      -- that value in core.lua with no way to correct it from in-game.
      if core_config().slot ~= slot then
        core_config().slot = slot
        core_handle.save()
      end
      say("'" .. slot .. "' is already the active layout slot")
      return
    end

    core_config().slot = slot
    core_handle.save()
    settings.set_slot(slot)
    -- A slot holds every component's configuration, not just its placement, so
    -- the switch is a re-attach rather than a re-index: what each component was
    -- handed on login belongs to the slot being left.
    for _, component in ipairs(registry.all()) do
      attach(component)
    end
    apply_all()
    say("layout slot '" .. slot .. "' is now active")
  end

  local function slot_create(name)
    local existing = resolve_slot(name)
    if existing then
      say("layout slot '" .. existing .. "' already exists")
      return
    end
    if #registry.all() == 0 then
      say("no components are registered, so there is nothing to put in a slot")
      return
    end

    local source = active_slot()
    -- The copy is of files, so the active slot has to be on disk first: a
    -- component that has never been written would be missing from the new slot
    -- rather than copied into it, and a slot with no files in it does not
    -- survive the listing. Every component is still attempted before giving up,
    -- so one unwritable file does not decide the rest.
    local saved = true
    for _, component in ipairs(registry.all()) do
      saved = handles[component.name].save() and saved
    end
    if not saved then
      say(("could not write the '%s' slot, so there was nothing to copy"):format(source))
      return
    end

    local character = settings.character()
    local copied, failed = copy_tree(character_dir(character) .. "/" .. source, character_dir(character) .. "/" .. name)
    if failed > 0 then
      say(("%d file(s) could not be copied into '%s'; %d were"):format(failed, name, copied))
      say(("  '//hud slot delete %s' to start over"):format(name))
      return
    end
    -- The saves above succeeded, so an empty copy means the source could not be
    -- read. Claiming success would name a slot that never appears in the list.
    if copied == 0 then
      say(("nothing was copied into '%s' - the '%s' slot could not be read"):format(name, source))
      return
    end
    say(("layout slot '%s' created from '%s' - '//hud slot %s' to switch to it"):format(name, source, name))
  end

  local function slot_delete(name)
    local slot = resolve_slot(name)
    if not slot then
      say("no layout slot named '" .. name .. "'")
      return
    end
    if slot:lower() == "default" then
      say("the 'default' layout slot cannot be deleted")
      return
    end
    if same_slot(slot, active_slot()) then
      say("'" .. slot .. "' is the active layout slot - switch to another one first")
      return
    end

    delete_tree(character_dir(settings.character()) .. "/" .. slot)
    say("layout slot '" .. slot .. "' deleted")
  end

  local function run_slot(action)
    if action.op == "list" then
      say_slots()
    elseif action.op == "create" then
      slot_create(action.name)
    elseif action.op == "delete" then
      slot_delete(action.name)
    else
      slot_switch(action.name)
    end
  end

  --[[ Copying another character's configuration ---------------------------- ]]

  -- Every character with saved configuration. Both ends of a copy are named
  -- explicitly, so the character being played is no longer a special case.
  local function character_dirs()
    local names = {}
    for _, entry in ipairs((deps.list_dir and deps.list_dir("data")) or {}) do
      if entry ~= "." and entry ~= ".." and deps.is_dir(character_dir(entry)) then
        names[#names + 1] = entry
      end
    end
    table.sort(names)
    return names
  end

  local function resolve_character(name, known)
    for _, entry in ipairs(known) do
      if entry:lower() == name:lower() then
        return entry
      end
    end
    return nil
  end

  -- `//hud copy <source> <destination>` replaces the destination outright: its
  -- tree is emptied before the copy, so what remains is the source's
  -- configuration and nothing else. There is no undo.
  local function run_copy(action)
    -- Defence in depth. The parser already rejects these, but this deletes a
    -- directory tree, and "the caller validated it" is not a good enough reason
    -- to hand an unchecked string to delete_tree.
    for _, name in ipairs({ action.source, action.destination }) do
      if type(name) ~= "string" or not name:match("^[%w_]+$") then
        say("'" .. tostring(name) .. "' is not a character name")
        return
      end
    end

    local known = character_dirs()

    local source = resolve_character(action.source, known)
    if not source then
      say("no saved configuration for '" .. action.source .. "'")
      say(#known == 0 and "  no character has saved configuration yet" or ("  known: " .. table.concat(known, ", ")))
      return
    end

    -- The destination need not exist yet; that is half the point.
    local destination = resolve_character(action.destination, known) or action.destination
    if source:lower() == destination:lower() then
      say("'" .. source .. "' is the same character at both ends")
      return
    end

    local removed = delete_tree(character_dir(destination))
    local copied, failed = copy_tree(character_dir(source), character_dir(destination))

    -- Only the character being played has anything loaded to refresh.
    local character = settings.character()
    if character and destination:lower() == character:lower() then
      settings.reload()
      -- The copied core.lua can name a different slot, and the components were
      -- just re-read under the old one; announcing it puts them in the right
      -- directory.
      settings.set_slot(active_slot())
      apply_settings(character)
    end

    if failed > 0 then
      say(("%d file(s) could not be copied from %s to %s; %d were"):format(failed, source, destination, copied))
      say(("  %s's configuration is now incomplete - '//hud reset all' starts over"):format(destination))
      return
    end

    say(("copied %d file(s) from %s to %s, replacing %d"):format(copied, source, destination, removed))
  end

  --[[ The action service's verbs -------------------------------------------

       `//hud warp|mr|sneak|invisible|draw` are the framework's since the
       service took execution off the crossbar (2026-09-06): a warp is nobody's
       bar's in particular, and the weapon state is the player's. `reraise`
       joined them on 2026-10-09, and `assist` on 2026-11-24. ]]

  local function require_service()
    if deps.actions ~= nil then
      return true
    end
    say("the action service did not load - nothing can be fired from here")
    return false
  end

  local function run_action(action)
    -- Saying whom to assist is no press, and the target is the session's
    -- rather than a character's, so it needs none scoped.
    if action.verb == "assist" and action.target ~= nil then
      if require_service() then
        say(deps.actions.assist(action.target))
      end
      return
    end
    if not require_character() or not require_service() then
      return
    end
    if action.verb == "warp" then
      deps.actions.warp(action.all)
      return
    end
    -- A hint only where the press was refused: a built-in that went answers
    -- nil, and the chat sink concatenates what it is given.
    local hint = deps.actions.builtin(action.verb)
    if hint ~= nil then
      say(hint)
    end
  end

  local function parse_switch(word)
    word = type(word) == "string" and word:lower() or nil
    if word == "on" then
      return true
    elseif word == "off" then
      return false
    end
    return nil
  end

  --[[ Each tuner ANSWERS its line rather than saying it: `//hud` says the
       answer in chat and the settings window writes it on its status line,
       so a click and a typed command are one behaviour through two doors. ]]
  local function tune_delay(words)
    if words[1] == nil then
      local span = deps.actions.travel.delay()
      return "travel delay: " .. tostring(span) .. (span == 1 and " second" or " seconds") .. " - zero switches it off"
    end
    local seconds = tonumber(words[1])
    if #words > 1 or seconds == nil or seconds ~= seconds or seconds == math.huge or seconds < 0 then
      return "delay <seconds> - zero or more; zero switches the countdown off"
    end
    core_config().delay = seconds
    core_handle.save()
    return "travel delay: " .. tostring(seconds) .. (seconds == 1 and " second" or " seconds")
  end

  --[[ The weaponskill range gate's range (lib/actionbar/wsgate). Written only
       when set, so a gate nobody has touched follows the shipped range. ]]
  local function tune_wsgate(words)
    -- The queue is what asks the gate: with the queue off nothing is
    -- cancelled, whatever the range says, and the reply says so.
    local function idle()
      local queue = deps.actions.queue
      return queue ~= nil and queue.mode() == "off"
    end
    local function said(range, hint)
      if range == 0 then
        return "weaponskill gate: off"
      end
      local line = "weaponskill gate: " .. tostring(range) .. (range == 1 and " yalm" or " yalms")
      if idle() then
        return line .. " - idle while the action queue is off"
      end
      return line .. (hint or "")
    end
    if words[1] == nil then
      return said(deps.actions.wsgate.range(), " - zero switches it off")
    end
    local yalms = tonumber(words[1])
    if #words > 1 or yalms == nil or yalms ~= yalms or yalms == math.huge or yalms < 0 then
      return "wsgate <yalms> - zero or more; zero switches the gate off"
    end
    core_config().wsgate = yalms
    core_handle.save()
    return said(yalms)
  end

  --[[ `hideCutscene` is read into the resolver at login, so a switch has to
       be pushed there itself: one that waited for the next login would read
       as broken to someone standing in the cutscene they typed it in. ]]
  local function tune_hidecutscene(words)
    if #words > 1 then
      return "hidecutscene [on|off]"
    end
    if words[1] == nil then
      return "hide in cutscenes: " .. (core_config().hideCutscene ~= false and "on" or "off")
    end
    local on = parse_switch(words[1])
    if on == nil then
      return "hidecutscene [on|off]"
    end
    core_config().hideCutscene = on
    core_handle.save()
    if visibility.set_hide_event(on) then
      apply_all()
    end
    return "hide in cutscenes: " .. (on and "on" or "off")
  end

  -- lib/gamepad_commands' own: the switch, the map and the keys it names.
  local function tune_gamepad(words)
    return gamepad_commands.handle(words)
  end

  local function require_gamepad()
    if deps.gamepad ~= nil then
      return true
    end
    say("the gamepad bridge did not load")
    return false
  end

  -- lib/keyboard_commands' own: the switch and the map.
  local function tune_keyboard(words)
    return keyboard_commands.handle(words)
  end

  local function require_keyboard()
    if keyboard ~= nil then
      return true
    end
    say("the keyboard map did not load")
    return false
  end

  --[[ Written only when set, so a lock nobody has touched follows the shipped
       length, and in tenths, which is what the settings window steps in. ]]
  local function tune_queue_lock(words)
    local queue = deps.actions.queue
    local range = queue.lock_range
    local usage = ("queue lock [<kind> <seconds>] - %s, %g to %g seconds"):format(
      table.concat(queue.lock_kinds, ", "),
      range.min,
      range.max
    )
    local function said(kind, seconds)
      return kind .. " lock: " .. tostring(seconds) .. (seconds == 1 and " second" or " seconds")
    end
    if words[1] == nil then
      local locks = {}
      for _, kind in ipairs(queue.lock_kinds) do
        locks[#locks + 1] = kind .. " " .. tostring(queue.lock(kind))
      end
      return "queue locks: " .. table.concat(locks, ", ")
    end
    local wanted = words[1]:lower()
    local known = false
    for _, kind in ipairs(queue.lock_kinds) do
      known = known or kind == wanted
    end
    if not known or #words > 2 then
      return usage
    end
    if words[2] == nil then
      return said(wanted, queue.lock(wanted))
    end
    local seconds = tonumber(words[2])
    if seconds == nil or not (seconds >= range.min and seconds <= range.max) then
      return usage
    end
    local tenths = 1 / range.step
    seconds = math.floor(seconds * tenths + 0.5) / tenths
    if type(core_config().queue_locks) ~= "table" then
      core_config().queue_locks = {}
    end
    core_config().queue_locks[wanted] = seconds
    core_handle.save()
    return said(wanted, seconds)
  end

  local function tune_queue(words)
    if words[1] ~= nil and words[1]:lower() == "lock" then
      return tune_queue_lock({ unpack(words, 2) })
    end
    local usage = "queue [on|debug|off]"
    if #words > 1 then
      return usage
    end
    if words[1] == nil then
      return "action queue: " .. deps.actions.queue.mode()
    end
    local wanted = words[1]:lower()
    for _, mode in ipairs(deps.actions.queue.modes) do
      if mode == wanted then
        core_config().queue = mode
        core_handle.save()
        return "action queue: " .. deps.actions.queue.mode()
      end
    end
    return usage
  end

  local TUNERS = {
    delay = tune_delay,
    wsgate = tune_wsgate,
    hidecutscene = tune_hidecutscene,
    queue = tune_queue,
    gamepad = tune_gamepad,
    keyboard = tune_keyboard,
  }
  -- The ones that are the action service's own tuning, and need it loaded.
  local SERVICE_TUNERS = { delay = true, queue = true, wsgate = true }

  local function run_tune(action)
    -- The bridge's file and the keyboard map's are no character's, so they
    -- need none scoped.
    if action.verb == "gamepad" then
      if require_gamepad() then
        say_lines(tune_gamepad(action.words))
      end
      return
    end
    if action.verb == "keyboard" then
      if require_keyboard() then
        say_lines(tune_keyboard(action.words))
      end
      return
    end
    if not require_character() then
      return
    end
    if SERVICE_TUNERS[action.verb] and not require_service() then
      return
    end
    say(TUNERS[action.verb](action.words))
  end

  --[[ The settings window ---------------------------------------------------
       Core's third config mode, beside layout mode and the bars' binders.
       It lists `global` - the framework's own options - and every
       component declaring `config_panel()`, an opt-in member detected
       exactly as `handle_buffs` is, and every click goes back out through
       the handler the same words reach when they are typed. ]]
  local GLOBAL_PANEL = "global"

  local function config_entries()
    local names = { GLOBAL_PANEL }
    for _, component in ipairs(registry.all()) do
      if component.config_panel then
        names[#names + 1] = component.name
      end
    end
    return names
  end

  -- The service's tuning only where the service loaded: without it those
  -- verbs answer nothing, and a row that could not be changed is worse than
  -- no row.
  local function global_panel()
    local rows = {}
    if deps.actions ~= nil then
      rows = {
        {
          label = "Travel delay (seconds)",
          kind = "stepper",
          value = deps.actions.travel.delay(),
          min = 0,
          step = 1,
          command = { "delay" },
        },
      }
      if deps.actions.wsgate ~= nil then
        rows[#rows + 1] = {
          label = "Weaponskill gate (yalms)",
          kind = "stepper",
          value = deps.actions.wsgate.range(),
          min = 0,
          step = 1,
          command = { "wsgate" },
        }
      end
      if deps.actions.queue ~= nil then
        rows[#rows + 1] = {
          label = "Action queue",
          kind = "choice",
          value = deps.actions.queue.mode(),
          options = deps.actions.queue.modes,
          command = { "queue" },
        }
        local range = deps.actions.queue.lock_range
        for _, lock in ipairs(deps.actions.queue.lock_kinds) do
          rows[#rows + 1] = {
            label = lock:sub(1, 1):upper() .. lock:sub(2) .. " lock (seconds)",
            kind = "stepper",
            value = deps.actions.queue.lock(lock),
            min = range.min,
            max = range.max,
            step = range.step,
            command = { "queue", "lock", lock },
          }
        end
      end
    end
    rows[#rows + 1] = {
      label = "Hide in cutscenes",
      kind = "toggle",
      value = core_config().hideCutscene ~= false,
      command = { "hidecutscene" },
    }
    if deps.gamepad ~= nil and deps.gamepad.available() then
      rows[#rows + 1] = {
        label = "Gamepad",
        kind = "toggle",
        value = deps.gamepad.enabled(),
        command = { "gamepad" },
      }
    end
    if keyboard ~= nil then
      rows[#rows + 1] = {
        label = "Keyboard map",
        kind = "toggle",
        value = keyboard.enabled(),
        command = { "keyboard" },
      }
    end
    return { rows = rows }
  end

  local function config_panel(name)
    if name == GLOBAL_PANEL then
      return global_panel()
    end
    local component = registry.get(name)
    return component ~= nil and component.config_panel ~= nil and component.config_panel() or nil
  end

  --- One change, as the words a player would have typed after `//hud` (for
  --- `global`) or after the component's name. Answers the handler's reply.
  local function config_apply(name, words, route)
    local reply
    if name == GLOBAL_PANEL then
      local tuner = TUNERS[words[1]]
      if
        tuner == nil
        or (SERVICE_TUNERS[words[1]] and deps.actions == nil)
        or (words[1] == "gamepad" and deps.gamepad == nil)
        or (words[1] == "keyboard" and keyboard == nil)
      then
        return nil
      end
      local rest = {}
      for index = 2, #words do
        rest[index - 1] = words[index]
      end
      reply = tuner(rest)
    else
      --[[ A panel naming a handler its widget does not carry: said, as the
           CLI says it, not thrown - this runs inside the mouse handler. The
           two routes are kept apart rather than falling back on one
           another: buff words handed to a command parser would be read as
           something else. ]]
      local component = registry.get(name) or {}
      if route == "buffs" then
        if not component.handle_buffs then
          return name .. " draws no buffs"
        end
        reply = component.handle_buffs(words)
      else
        if not component.handle_command then
          return name .. " takes no commands"
        end
        reply = component.handle_command(words)
      end
    end
    -- The window has one status line, and a command's second line is where
    -- it puts a warning: what the window cannot hold is said in chat, as the
    -- CLI would have said all of it.
    if type(reply) == "table" then
      for index = 2, #reply do
        say(reply[index])
      end
    end
    return reply
  end

  config_window = new_config_window({
    new_image = deps.new_image,
    new_text = deps.new_text,
    asset = deps.asset,
    screen = deps.screen,
    entries = config_entries,
    panel = config_panel,
    apply = config_apply,
    window_pos = function()
      local config = core_config()
      return config and config.config_pos or nil
    end,
    save_window_pos = function(x, y)
      core_config().config_pos = { x = x, y = y }
      core_handle.save()
    end,
    on_close = function()
      deps.set_input_capture(false)
    end,
  })

  function self.config_active()
    return config_window.active()
  end

  local function run_config(action)
    if layout_mode.active() then
      say("settings window - not while //hud layout is on; //hud layout again first")
      return
    end
    local panel = action.panel
    if panel ~= nil and panel ~= GLOBAL_PANEL and not registry.get(panel).config_panel then
      say(panel .. " has no settings in the window")
      return
    end
    if config_window.active() then
      -- Naming a panel moves an open window to it; the bare verb toggles.
      if panel ~= nil then
        config_window.select(panel)
        return
      end
      config_window.close()
      say("settings window closed")
      return
    end
    -- One config mode at a time: the binders close, as they do for layout
    -- mode.
    if deps.actions ~= nil and deps.actions.close_edit_all ~= nil then
      deps.actions.close_edit_all()
    end
    -- No component hears the mouse again until the window closes, so each
    -- is told the cursor has gone: one that was mid-hover would otherwise
    -- keep its hover up - the status bar's tooltip - for all that time.
    for _, component in ipairs(registry.all()) do
      if component.on_mouse then
        component.on_mouse(MOUSE_MOVE, -1, -1, 0)
      end
    end
    deps.set_input_capture(true)
    config_window.set_hidden(visibility.suppressed())
    config_window.open(panel)
    say("settings window open - //hud config again, or its X, to close it")
  end

  local function run(action)
    if action.action == "help" then
      for _, line in ipairs(HELP) do
        say(line)
      end
    elseif action.action == "error" then
      say(action.message)
    elseif action.action == "layout" then
      if require_character() then
        set_layout_mode(not layout_mode.active())
        say(layout_mode.active() and "layout mode on - //hud layout again when you are done" or "layout mode off")
      end
    elseif action.action == "list" then
      local components = registry.all()
      if #components == 0 then
        say("no components registered")
        return
      end
      say("XIVHud components:")
      for _, component in ipairs(components) do
        for _, line in ipairs(describe(component)) do
          say(line)
        end
      end
    elseif action.action == "show" or action.action == "hide" then
      if require_character() then
        set_visible(registry.get(action.component), action.action == "show", action.anchor)
      end
    elseif action.action == "reset" then
      if require_character() then
        if action.component == "all" then
          for _, component in ipairs(registry.all()) do
            reset(component)
          end
          say("all components reset to defaults")
        else
          reset(registry.get(action.component))
          say(action.component .. " reset to defaults")
        end
      end
    elseif action.action == "slot" then
      if require_character() then
        run_slot(action)
      end
    elseif action.action == "copy" then
      run_copy(action)
    elseif action.action == "buffs" then
      if require_character() then
        run_buffs(action)
      end
    elseif action.action == "action" then
      run_action(action)
    elseif action.action == "tune" then
      run_tune(action)
    elseif action.action == "config" then
      if require_character() then
        run_config(action)
      end
    elseif action.action == "component" then
      if not require_character() then
        return
      end
      local component = registry.get(action.component)
      if not component.handle_command then
        say(component.name .. " takes no commands")
        return
      end
      -- A list, because a component whose answer is an ordering or a search
      -- result has nowhere to put it in one line, and FFXI's chat ignores \n.
      say_lines(component.handle_command(action.args))
    end
  end

  function self.on_command(args)
    run(commands.parse(args))
    -- Any command can move what an open settings window is showing.
    config_window.refresh()
  end

  return self
end

return new
