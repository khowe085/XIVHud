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

--[[ XIVHud entry point. See CLAUDE.md > Modular design & testing.

     This is the ONLY file allowed to touch Windower globals. It builds a plain
     `deps` table from the live API, hands it to lib/core (the framework), wires
     the components, and registers the Windower events. Everything worth testing
     lives in lib/ and components/, which is why this file holds no logic of its
     own beyond adapting one API shape to another.

     Prims are the main adapter: Windower's texts/images objects use method
     syntax (`t:pos(x, y)`), while components are handed plain tables of
     functions so specs can pass recorders instead. ]]

_addon.name = "XIVHud"
_addon.author = "Azureblood2"
_addon.version = "0.1.0"
-- Redundant, and knowingly so. Both were set while chasing an addon that
-- answered no commands; the cause proved to be elsewhere, so which field
-- Windower honours here was never established. The convention is
-- `_addon.commands` alone (all but one addon in the repository picks one field
-- or the other), and dropping `_addon.command` needs a live client to confirm
-- `//hud` still routes -- which is the only reason it is still here.
_addon.command = "hud"
_addon.commands = { "hud", "xivhud" }

local CHAT_COLOR = 207
-- Plain white square, tinted and stretched for the layout-mode highlight.
local OVERLAY_TEXTURE = "assets/own/overlay.png"

local core

local function chat(message)
  windower.add_to_chat(CHAT_COLOR, "[XIVHud] " .. message)
end

-- Component-initiated chat, one line or a list, with the standard prefix.
-- Command replies already ride core's reply path; this is for the messages no
-- command is in flight for - a keypress hint, a binder echo.
local function say(lines)
  if type(lines) == "table" then
    for _, line in ipairs(lines) do
      chat(line)
    end
  else
    chat(lines)
  end
end

local function dated(message)
  return os.date("%Y-%m-%d %H:%M:%S ") .. message .. "\n"
end

-- One dated line, straight to a file beside the addon with raw io. pcall'd
-- because its callers run where a throw would cost more than the line.
local function log_line(file_name, message, mode)
  pcall(function()
    local file = io.open(windower.addon_path .. file_name, mode or "a")
    if not file then
      return
    end
    file:write(dated(message))
    file:close()
  end)
end

--[[ Load trace, written straight to <addon>/load.log.

     Chat is not a reliable diagnostic channel here: if the main chunk dies
     before its handlers register, the addon is silent no matter what it wanted
     to say, and a client that then crashes takes the console with it. This uses
     nothing but `io`, so it works before any library has loaded and survives
     the process going down. The last line in the file is the last thing that
     ran. ]]
local function trace(message, mode)
  log_line("load.log", message, mode)
end

trace("---- chunk started, version " .. _addon.version, "w")
-- Where the addon thinks it lives decides where data/ is written.
trace("addon_path    = " .. tostring(windower.addon_path))
trace("windower_path = " .. tostring(windower.windower_path))

-- Safe mode: drop an empty file named `safe_mode` beside this one and the addon
-- loads the framework and its commands but registers no component and no render
-- loop. It is the one bisect available without working commands — if the client
-- still dies in safe mode the fault is not in the drawing code.
local safe_mode = false
pcall(function()
  local file = io.open(windower.addon_path .. "safe_mode", "r")
  if file then
    file:close()
    safe_mode = true
  end
end)

if safe_mode then
  trace("SAFE MODE: no component, no render loop")
end

-- Loading is done in isolated steps. An addon whose main chunk dies part way
-- registers none of its events, so it answers no commands and cannot be
-- diagnosed from inside the game -- the worst possible failure. Instead each
-- step records why it failed, and the command handler below reports it.
local load_error = nil

local function step(description, fn)
  if load_error then
    trace("skipped " .. description .. " (already failed)")
    return nil
  end

  trace("begin " .. description)
  local ok, result = pcall(fn)
  if ok then
    trace("  ok   " .. description)
    return result
  end

  load_error = description .. ": " .. tostring(result)
  trace("  FAIL " .. load_error)
  return nil
end

-- Windower's own libraries, stored in the globals they are conventionally
-- assigned to.
-- `files` is deliberately absent: config I/O uses raw io (see below).
step("loading the Windower libraries", function()
  texts = require("texts")
  images = require("images")
end)

--[[ The resource and packet libraries are the party list's alone, and this is
     deliberately not a `step`: a step failure sets load_error, which skips the
     framework, parambar and every handler after it. A broken resources install
     should cost the user the party list, not the whole addon -- so this records
     its own failure and the party list is simply not registered. ]]
local libraries_error = nil
do
  local ok, err = pcall(function()
    res = require("resources")
    packets = require("packets")
  end)
  if not ok then
    libraries_error = tostring(err)
    trace("resources/packets unavailable: " .. libraries_error)
  end
end

-- The enchanted-item decoder, for the crossbar's auto-warp (CB5). Optional for
-- the same reason as above: without it the warp ladder loses its item rungs,
-- not the addon. Kept local - nothing else reads it, so no global convention.
local extdata = nil
do
  local ok, lib = pcall(require, "extdata")
  if ok then
    extdata = lib
  else
    trace("extdata unavailable: " .. tostring(lib))
  end
end

local new_guard = step("loading lib/guard", function()
  return require("lib/guard")
end)
local new_core = step("loading lib/core", function()
  return require("lib/core")
end)
local new_player_service = step("loading lib/player", function()
  return require("lib/player")
end)
local new_action_service = step("loading lib/actionbar/service", function()
  return require("lib/actionbar/service")
end)
local new_char_stats = step("loading lib/char_stats", function()
  return require("lib/char_stats")
end)
local new_parambar = step("loading the parambar component", function()
  return require("components/parambar/parambar")
end)
local new_partylist = step("loading the partylist component", function()
  return require("components/partylist/partylist")
end)
-- The ids `incoming chunk` below pre-parses once for the party list. Loaded as
-- its own step because a missing file here would otherwise take the whole
-- chunk down.
local partylist_packets = step("loading the partylist packet parsers", function()
  return require("components/partylist/packets")
end)

local new_statusbar = step("loading the statusbar component", function()
  return require("components/statusbar/statusbar")
end)
local new_giltracker = step("loading the giltracker component", function()
  return require("components/giltracker/giltracker")
end)
local new_equipviewer = step("loading the equipviewer component", function()
  return require("components/equipviewer/equipviewer")
end)
local new_targetbar = step("loading the targetbar component", function()
  return require("components/targetbar/targetbar")
end)
local new_crossbar = step("loading the crossbar component", function()
  return require("components/crossbar/crossbar")
end)
local new_hotbar = step("loading the hotbar component", function()
  return require("components/hotbar/hotbar")
end)
local new_skillchain = step("loading the skillchain component", function()
  return require("components/skillchain/skillchain")
end)
local new_speedcheck = step("loading the speedcheck component", function()
  return require("components/speedcheck/speedcheck")
end)
local new_expbar = step("loading the expbar component", function()
  return require("components/expbar/expbar")
end)
local new_invtracker = step("loading the invtracker component", function()
  return require("components/invtracker/invtracker")
end)

-- Every Windower handler goes through this, so a bug degrades to a message and
-- a dead handler rather than an unexplained freeze.
local guard = new_guard and new_guard({ notify = chat }) or nil

--[[ Mouse and keyboard handlers. Historically these existed only while layout
     mode was on; a component that consumes input (the crossbar) needs its
     handler for as long as the addon runs, so each is registered on demand
     and marked permanent when a component asked for it - layout mode then
     registers whatever is not already there and releases only that. Both fall
     back to false: a handler that dies must never keep swallowing the
     player's mouse and keyboard, which is indistinguishable from a hang. ]]
local mouse_event_id, keyboard_event_id
local mouse_permanent, keyboard_permanent = false, false

local function register_mouse()
  if not mouse_event_id then
    mouse_event_id = windower.register_event(
      "mouse",
      guard.wrap("mouse", function(mouse_type, x, y, delta, blocked)
        return core.on_mouse(mouse_type, x, y, delta, blocked)
      end, false)
    )
  end
end

-- Switched off, the keyboard handler hears no key's up again, so what the
-- keyboard map held is let go there.
local function release_keyboard()
  core.release_keyboard()
end

local function register_keyboard()
  if not keyboard_event_id then
    -- The full signature. `flags` and the inbound `blocked` used to be
    -- dropped here, and a component's inbound-blocked guard needs them.
    keyboard_event_id = windower.register_event(
      "keyboard",
      guard.wrap("keyboard", function(key, down, flags, blocked)
        return core.on_keyboard(key, down, flags, blocked)
      end, false, release_keyboard)
    )
  end
end

local function release_input(everything)
  if mouse_event_id and (everything or not mouse_permanent) then
    windower.unregister_event(mouse_event_id)
    mouse_event_id = nil
  end
  if keyboard_event_id and (everything or not keyboard_permanent) then
    windower.unregister_event(keyboard_event_id)
    keyboard_event_id = nil
  end
end

local function set_input_capture(on)
  if on then
    register_mouse()
    register_keyboard()
  else
    release_input(false)
  end
end

--[[ Config I/O deliberately does not use the `files` library.

     `files.write` on a missing file calls `create()`, which calls
     `create_path()` and then **ignores its error**, so a directory that could
     not be created is reported as "New file: ..." and then dies indexing a nil
     handle. That is exactly what happened here: load.log, which sits directly
     in the addon folder and is written with raw io, appeared every time, while
     a component's config -- directories deep under data/ -- never did.

     So the directories are built explicitly, the result of every step is
     checked, and the file is written with plain io. ]]

local function read_file(path)
  local file = io.open(windower.addon_path .. path, "r")
  if not file then
    return nil
  end
  local contents = file:read("*a")
  file:close()
  return contents
end

-- Builds `data`, then `data/Character`, ... reporting the first one that fails
-- rather than pressing on to a write that cannot succeed.
local function ensure_dir(relative_dir)
  local built = windower.addon_path
  for segment in relative_dir:gmatch("[^/\\]+") do
    built = built .. segment .. "/"
    if not windower.dir_exists(built) then
      local created, err = windower.create_dir(built)
      trace(("create_dir %s -> %s%s"):format(built, tostring(created), err and (" (" .. tostring(err) .. ")") or ""))
      if not created then
        return false, "could not create " .. built .. (err and (": " .. err) or "")
      end
      -- create_dir can report success without the directory being usable.
      if not windower.dir_exists(built) then
        trace("create_dir claimed success but " .. built .. " still does not exist")
        return false, built .. " could not be created (reported success, but is not there)"
      end
    end
  end
  return true
end

local function write_file(path, contents)
  local directory = path:match("^(.*)[/\\][^/\\]*$")
  if directory then
    local ok, err = ensure_dir(directory)
    if not ok then
      trace("write failed: " .. tostring(err))
      return false, err
    end
  end

  local file, err = io.open(windower.addon_path .. path, "w")
  if not file then
    trace("write failed: could not open " .. path .. ": " .. tostring(err))
    return false, err
  end

  file:write(contents)
  file:close()
  return true
end

--[[ The same write for a file that is not text. The mode matters: "w" is a
     text stream, and on Windows every 0x0A byte in it becomes 0x0D 0x0A - which
     would corrupt roughly one byte in sixty of an extracted icon and leave the
     prim layer with a bitmap it cannot parse. Nothing else differs, so the
     directory handling above is reused. ]]
local function write_binary(path, contents)
  local directory = path:match("^(.*)[/\\][^/\\]*$")
  if directory then
    local ok, err = ensure_dir(directory)
    if not ok then
      trace("binary write failed: " .. tostring(err))
      return false, err
    end
  end

  local file, err = io.open(windower.addon_path .. path, "wb")
  if not file then
    trace("binary write failed: could not open " .. path .. ": " .. tostring(err))
    return false, err
  end

  file:write(contents)
  file:close()
  return true
end

--[[ Whether a path is a readable file. Unlike the helpers above, the path is
     absolute rather than addon-relative: the icon cache is composed by the
     component through `asset`, and the DAT reads below are outside the addon
     directory entirely.

     `windower.file_exists` would say the
     same, but nothing in this addon has ever called it, and CLAUDE.md's rule
     is that raw io against a path is the one file operation proven to work
     here. The cost of being wrong is not small: this is called from the
     component's attach, and core attaches every component in one unprotected
     loop, so a throw would leave the party lists and the target bar
     unattached too. ]]
local function file_exists(path)
  local file = io.open(path, "r")
  if not file then
    return false
  end
  file:close()
  return true
end

--[[ A slice of a file outside the addon directory: the client's own item DATs,
     which equipviewer reads icons out of.

     Behind a pcall because the path comes from a setting or from Windower's
     idea of where the game is installed, and neither is something this addon
     controls. A read that throws here would reach the per-frame handler that
     drives the extraction queue. ]]
local function read_dat(path, offset, length)
  local ok, contents = pcall(function()
    local file = assert(io.open(path, "rb"))
    file:seek("set", offset)
    local slice = file:read(length)
    file:close()
    return slice
  end)
  return ok and contents or nil
end

-- Directory enumeration for `//hud copy`, which walks another character's
-- data/ tree. get_dir returns files and directories alike, so entries are
-- classified with dir_exists. lib/core expects bare entry names; the trailing
-- match strips a leading path in case get_dir hands back full ones.
local function list_dir(path)
  local entries = windower.get_dir(windower.addon_path .. path)
  if not entries then
    return nil
  end

  local names = {}
  for index, entry in ipairs(entries) do
    names[index] = entry:match("([^/\\]+)[/\\]?$") or entry
  end
  return names
end

local function is_dir(path)
  return windower.dir_exists(windower.addon_path .. path)
end

-- Used by `//hud copy` to empty the destination first. os.remove deletes files;
-- on a directory it simply fails, which is fine -- an empty directory left
-- behind changes nothing.
local function delete_file(path)
  return os.remove(windower.addon_path .. path) and true or false
end

local function wrap_image()
  local image = images.new({ draggable = false })
  return {
    pos = function(x, y)
      image:pos(x, y)
    end,
    size = function(width, height)
      image:size(width, height)
    end,
    path = function(texture)
      image:path(texture)
    end,
    fit = function(on)
      image:fit(on)
    end,
    repeat_xy = function(x, y)
      image:repeat_xy(x, y)
    end,
    draggable = function(on)
      image:draggable(on)
    end,
    color = function(red, green, blue)
      image:color(red, green, blue)
    end,
    alpha = function(alpha)
      image:alpha(alpha)
    end,
    show = function()
      image:show()
    end,
    hide = function()
      image:hide()
    end,
    destroy = function()
      image:destroy()
    end,
  }
end

local function wrap_text()
  local text = texts.new({ flags = { draggable = false } })
  return {
    pos = function(x, y)
      text:pos(x, y)
    end,
    size = function(font_size)
      text:size(font_size)
    end,
    text = function(value)
      text:text(value)
    end,
    font = function(name)
      text:font(name)
    end,
    color = function(red, green, blue)
      text:color(red, green, blue)
    end,
    alpha = function(alpha)
      text:alpha(alpha)
    end,
    stroke_width = function(width)
      text:stroke_width(width)
    end,
    stroke_color = function(red, green, blue)
      text:stroke_color(red, green, blue)
    end,
    -- stroke_alpha, not stroke_transparency: the library reads transparency as
    -- 0..1 and would turn an alpha of 150 into a wildly negative value.
    stroke_alpha = function(alpha)
      text:stroke_alpha(alpha)
    end,
    bg_visible = function(on)
      text:bg_visible(on)
    end,
    bg_color = function(red, green, blue)
      text:bg_color(red, green, blue)
    end,
    bg_alpha = function(alpha)
      text:bg_alpha(alpha)
    end,
    -- The argument is required: texts.right_justified() with none is a getter.
    right_justified = function(on)
      text:right_justified(on)
    end,
    italic = function(on)
      text:italic(on)
    end,
    bold = function(on)
      text:bold(on)
    end,
    draggable = function(on)
      text:draggable(on)
    end,
    show = function()
      text:show()
    end,
    hide = function()
      text:hide()
    end,
    destroy = function()
      text:destroy()
    end,
  }
end

local function screen()
  local settings = windower.get_windower_settings()
  return settings.ui_x_res, settings.ui_y_res
end

local function get_player()
  return windower.ffxi.get_player()
end

-- A dep of the player service below, which is what every component gets handed
-- instead: nothing here reaches a component directly any more.
-- Argument-agnostic: the skillchain engine reads the fallback pair
-- ('t', 'bt'), the other consumers a single kind - a wrapper must not
-- narrow the API's arity.
local function get_mob_by_target(...)
  return windower.ffxi.get_mob_by_target(...)
end

local function get_mob_by_id(id)
  return windower.ffxi.get_mob_by_id(id)
end

local function get_party()
  return windower.ffxi.get_party()
end

local function get_info()
  return windower.ffxi.get_info()
end

--[[ One read of the client per interval, shared by every component, and the one
     place the two vitals streams are reconciled -- see lib/player. The five
     accessors above are its deps, and no COMPONENT gets them: what each ctx
     below gets is the service's getters, so a component cannot reach past it.
     Core is the exception, and takes the raw `get_player` for the reason given
     where its deps are built.

     `player_service` is nil only when its own load step failed, in which case
     `load_error` is set and nothing below this point builds a ctx, registers a
     handler or draws. ]]
local player_service = step("building the player service", function()
  -- No nil check on new_player_service: if its own load step failed, load_error
  -- is set and step() never calls this at all. Were it somehow nil, the call
  -- below would throw inside the step and become a reported load failure, which
  -- is the outcome a check would have to produce anyway.
  return new_player_service({
    now = os.clock,
    get_player = get_player,
    get_party = get_party,
    get_info = get_info,
    get_mob_by_target = get_mob_by_target,
    get_mob_by_id = get_mob_by_id,
  })
end)

-- All nil together, and only when the service's own load step failed - which
-- sets `load_error`, and nothing past that point builds a ctx or registers a
-- handler. A raw fallback here would read as safety it does not provide.
local read_player = player_service and player_service.get_player
local read_party = player_service and player_service.get_party
local read_info = player_service and player_service.get_info
local read_mob_by_target = player_service and player_service.get_mob_by_target
local read_mob_by_id = player_service and player_service.get_mob_by_id
local read_generation = player_service and player_service.generation

local function asset(relative_path)
  return windower.addon_path .. relative_path
end

-- get_items() pushes every item the character owns, so this is called only when
-- a packet says gil may have moved -- never on a timer. It comes back empty
-- before the inventory has loaded.
--
-- The documented signature takes an integer bag id; the reference addon passes
-- the string 'gil' instead, which evidently works but is undocumented, and
-- whether it skips materialising the whole table is not something this
-- container can answer. The documented form is used until a live client says
-- the other is worth it.
local function get_gil()
  local items = windower.ffxi.get_items()
  return items and items.gil
end

-- Which bag and index each equipment slot is wearing - not the items
-- themselves, which take a read apiece. Read once per refresh; the reference
-- addon called this once per slot.
--[[ The reference equipviewer's own call, verbatim: the equipment bag asked
     for by NAME, answering `<slot>` and `<slot>_bag` per slot. This took the
     whole inventory and its `.equipment` field until 2026-09-27; the wiki calls
     the two the same table, and nobody ever confirmed that in a client, while
     this is the call the reference is known to work with. get_gil below keeps
     the documented integer form for a string one; this does the opposite for
     a reason that does not apply there - the equipment is a pseudo-bag with no
     integer id to fall back to, and the string form is the reference's own. ]]
local function get_equipment()
  return windower.ffxi.get_items("equipment")
end

local function get_item(bag, index)
  return windower.ffxi.get_items(bag, index)
end

--[[ The same expensive push as get_gil above, kept whole: the inventory grid
     draws every bag at once, and the capacities it sizes each block from ride
     this one read rather than a second call that could disagree with it.
     get_bag_info would answer those capacities more cheaply, but not the items
     filling them, so it would be a second read either way. ]]
local function get_all_items()
  return windower.ffxi.get_items()
end

--[[ The icon-layout tripwire's voice (lib/icon_cache's `on_mismatch`): said at
     most ONCE per load, whichever of the three caches trips it first - the
     equip viewer's or one of the bars'. A record naming some other item means
     the game's item data has moved under the fixed mapping, as the September
     2026 update did silently for weeks; Kevin asked to hear the moment it
     happens (2026-09-27), and the cache cannot be busted to find out. ]]
local icon_layout_reported = false
local function report_icon_layout(asked, found)
  if icon_layout_reported then
    return
  end
  icon_layout_reported = true
  chat(
    ("item icons are not being read: the game's item data has changed (item %d found %d)"):format(asked, found)
      .. " - XIVHud needs an update"
  )
end

--[[ Where the client is installed, for the DAT reads above: `ffxi_path` and
     nothing else - the reference equipviewer's default (`game_path_default =
     windower.ffxi_path`), without the `//ev gamepath` override it layers over
     it. Undocumented - the wiki names `pol_path` - but it is what the
     reference uses.
     A `game_path` config key sat over it and a `pol_path` fallback under it
     until 2026-09-27, when both went on Kevin's call: a player should never
     have to say where the game is, and the PlayOnline folder has no ROM
     directory to fall back to. ]]
local function game_path()
  return windower.ffxi_path
end

-- Behind a pcall because this runs on inbound packets: a throw here would
-- propagate into the shared `incoming chunk` handler, and guard disables that
-- after five failures for the rest of the session -- after which gil would
-- silently stop updating. A component already has to treat a nil packet as a
-- real case, so failing to nil costs nothing.
local function parse_packet(data)
  -- The index happens INSIDE the closure: `packets` is the global assigned
  -- only when the library loaded, and pcall(packets.parse, ...) would index
  -- nil before the protected call - which a component holding this without
  -- the library (the status bar's seed at attach) would then throw from.
  local ok, packet = pcall(function()
    return packets.parse("incoming", data)
  end)
  return ok and packet or nil
end

-- Windower's own parser for the 0x028 action packet - core API, not a
-- library, so it is available even when resources/packets failed to load.
-- Same pcall reasoning as parse_packet: this too runs on inbound packets.
-- The index happens INSIDE the closure: pcall(windower.packets.parse_action,
-- data) evaluates the index before the protected call, so a missing
-- windower.packets would throw straight into the shared chunk handler.
local function parse_action(data)
  local ok, act = pcall(function()
    return windower.packets.parse_action(data)
  end)
  return ok and act or nil
end

--[[ The last packet the client sent with this id, for the exp bar: it is
     attached on login and on every slot switch, and neither 0x061 nor 0x063 is
     re-sent on request. Core API, like parse_action, and indexed INSIDE the
     closure for the same reason - `pcall(windower.packets.last_incoming, id)`
     would evaluate the index before the protected call. Only the data is
     passed on; the timestamp beside it is the client's, not the addon's. ]]
local function last_incoming(id)
  local ok, data = pcall(function()
    return windower.packets.last_incoming(id)
  end)
  return ok and data or nil
end

--[[ The last 0x061 per character and main job, kept beside the client's own
     (Kevin, 2026-10-12): the client re-sends it on a zone and never on
     request, so after a login or a reload its readers had nothing until the
     player zoned. Fed by every live one, in the chunk handler below. ]]
local CHAR_STATS_CHUNK = 0x061
local char_stats = step("building the 0x061 cache", function()
  -- Logged in at load, the client's own last 0x061 is that character's; at the
  -- character screen it may be whoever played last.
  local ok, info = pcall(function()
    return windower.ffxi.get_info()
  end)
  return new_char_stats({
    read = read_file,
    write = write_file,
    trust_leftover = ok and type(info) == "table" and info.logged_in == true,
  })
end)

--- last_incoming with the cache standing in for 0x061: the packet filed for
--- the character and job on, the client's own only where the cache trusts it.
local function cached_last_incoming(id)
  local live = last_incoming(id)
  if id ~= CHAR_STATS_CHUNK or char_stats == nil or read_player == nil then
    return live
  end
  local player = read_player()
  if type(player) ~= "table" or type(player.name) ~= "string" or type(player.main_job) ~= "string" then
    return live
  end
  return char_stats.current(player.name, player.main_job, live)
end

--- The master level off that packet, for the binder's subjob cap; nil
--- until there is one to read.
local function master_level()
  local bytes = cached_last_incoming(CHAR_STATS_CHUNK)
  local packet = bytes ~= nil and parse_packet(bytes) or nil
  return type(packet) == "table" and tonumber(packet["Master Level"]) or nil
end

-- Whether the chat box has focus: for the keys' chat guard, and for the
-- action service, which types no opener's command into an open chat line.
-- Runs on every key event inside a guarded handler, so it must be
-- nil-tolerant by construction - an input spike once died on exactly this
-- call unguarded.
--[[ Deliberately NOT through the player service: this is asked on every key
     event to decide whether a key belongs to the game's chat box or to the
     crossbar, and a verdict up to an interval old would swallow the first
     keystrokes after a chat line opens or closes.

     Not the only raw get_info caller: core's `logged_in` below is another, and
     for its own reason - core's login scoping polls it while nothing is scoped
     yet, which is the visible delay before the HUD comes up. ]]
local function chat_open()
  local ok, info = pcall(function()
    return windower.ffxi.get_info()
  end)
  return ok and info ~= nil and info.chat_open == true
end

--[[ The client accessors the action service and the crossbar share. Each is
     one closure handed to both, so the entry point spec can pin that the two
     read the client the same way. ]]

local function send_command(command)
  windower.send_command(command)
end

local function get_spells()
  return windower.ffxi.get_spells()
end

-- The client's own lists of job abilities and weaponskills, which is what
-- "known" means for those.
local function get_abilities()
  return windower.ffxi.get_abilities()
end

-- Argument-agnostic: whole bags and (bag, index) reads both go through here,
-- and a wrapper must not narrow the API's arity.
local function get_items(...)
  return windower.ffxi.get_items(...)
end

-- The recast tables, for a slot's sweep.
local function get_spell_recasts()
  return windower.ffxi.get_spell_recasts()
end

local function get_ability_recasts()
  return windower.ffxi.get_ability_recasts()
end

-- Behind a pcall because this runs on the prerender warp poll and the
-- keyboard press path: extdata.decode raises (a nil item, an unknown id, a
-- non-24-byte extdata field), and a throw there would hand guard a repeating
-- failure until it disables the shared handler - the same posture as
-- parse_packet and parse_action above.
local function decode_extdata(item)
  if extdata == nil then
    return nil
  end
  local ok, ext = pcall(extdata.decode, item)
  return ok and ext or nil
end

-- Everything from here on can fail on a broken install, so each part is a step
-- and the command handler is registered regardless of how they go.
local command_handler = nil

--[[ The action service (lib/actionbar/service): the one place a press is
     executed, built BEFORE core - which takes it as a dep for `//hud warp`
     and its kin, ticks it each frame and seeds core.lua with its tuning - and
     handed to every bar as `ctx.actions`. It is fed its events from the
     handlers below, never by a bar, or two bars would feed one engine twice.
     Its reads of core (suppression, layout mode, the config) close over the
     `core` local, which the next step fills in. ]]
local action_service = step("building the action service", function()
  -- Safe mode loads the framework and the commands and nothing that acts:
  -- a service with no render loop to tick it would hold a GearSwap slot
  -- for the session on the first warp.
  if safe_mode then
    return nil
  end
  -- `random` feeds mount roulette; unseeded, Lua's generator would deal the
  -- same mount sequence every client start.
  math.randomseed(os.time())
  --[[ Which build writes debug.log, said ahead of a line wherever the file is
       not as this load's last line left it - before its first, and in a file
       started, emptied or written to by another client since - so a log can
       be matched to its commit (Kevin, 2026-11-28: "Yes, per file"). Taken
       now, since the files on disk can change under a client that has not
       reloaded. Read as text, so on Windows the size should be the one git
       stores. ]]
  local ok, source = pcall(read_file, "lib/actionbar/queue.lua")
  local build = ("queue %.2f: loaded XIVHud %s at %s, queue.lua %s"):format(
    os.clock(),
    _addon.version,
    os.date("%Y-%m-%d %H:%M:%S"),
    ok and type(source) == "string" and #source .. " bytes" or "unreadable"
  )
  local left_at = nil
  return new_action_service({
    -- The queue's packets come through handlers the libraries gate, below.
    no_packets = libraries_error ~= nil,
    say = say,
    -- `//hud queue debug`'s lines, for a client nobody is sitting at. Only that
    -- mode writes here, an edge at a time, and it is never truncated.
    debug_log = function(line)
      pcall(function()
        local file = io.open(windower.addon_path .. "debug.log", "a")
        if not file then
          return
        end
        if file:seek("end") ~= left_at then
          file:write(dated(build))
        end
        file:write(dated(line))
        left_at = file:seek("end")
        file:close()
      end)
    end,
    send_command = send_command,
    send_ipc = function(message)
      windower.send_ipc_message(message)
    end,
    now = os.clock,
    -- Wall clock for the warp machine: extdata timestamps are os.time
    -- offsets, which the monotonic os.clock cannot answer.
    time = os.time,
    get_player = read_player,
    get_mob_by_target = read_mob_by_target,
    -- For the weaponskill range gate's distance (lib/actionbar/wsgate) and
    -- nothing else: a death is still the game's message's to say.
    get_mob_by_id = read_mob_by_id,
    --[[ An assist press made while engaged (lib/actionbar/assist): who the
         assisted player is on, read raw - at such a press, and that mob
         again before each cursor packet sent again, never per frame -
         and the packet that puts the cursor there, the library's to build and
         the service's to check before it is injected. Injected as INCOMING:
         the client is told, and nothing is sent to the server. The party is
         read for whose claim that mob is. ]]
    get_mob_by_name = function(name)
      return windower.ffxi.get_mob_by_name(name)
    end,
    get_mob_by_index = function(index)
      return windower.ffxi.get_mob_by_index(index)
    end,
    get_party = read_party,
    target_packet = libraries_error == nil and function(player, target, index)
      local fields = { Player = player, Target = target, ["Player Index"] = index }
      return packets.build(packets.new("incoming", 0x058, fields))
    end or nil,
    inject_incoming = function(id, payload)
      windower.packets.inject_incoming(id, payload)
    end,
    get_items = get_items,
    get_spells = get_spells,
    get_abilities = get_abilities,
    get_key_items = function()
      return windower.ffxi.get_key_items()
    end,
    get_spell_recasts = get_spell_recasts,
    get_ability_recasts = get_ability_recasts,
    -- Argument-agnostic on purpose: set_equip's exact arity is an in-client
    -- question, and a wrapper must not encode a guess.
    set_equip = function(...)
      return windower.ffxi.set_equip(...)
    end,
    -- Bag, slot, count: one item out of a bag into the inventory. Unverified
    -- in a client and reached from the input handlers, where an error counts
    -- against lib/guard: absent, nothing is pulled; thrown, the pull's own
    -- wait reports it as never arriving.
    get_item = type(windower.ffxi.get_item) == "function" and function(...)
      pcall(windower.ffxi.get_item, ...)
    end or nil,
    decode_extdata = decode_extdata,
    random = math.random,
    -- nil when the resource library failed to load: mount roulette then sits
    -- out and the ladders degrade rung by rung.
    resources = libraries_error == nil and res or nil,
    suppressed = function()
      return core.suppressed()
    end,
    layout_active = function()
      return core.layout_active()
    end,
    -- `//hud config`'s window, the third config mode a trip is called off under.
    settings_open = function()
      return core.config_active()
    end,
    -- Raw, as core's is: a screen's opener is typed into the chat line, and
    -- a verdict an interval old would type into a line that had just opened.
    chat_open = chat_open,
    config = function()
      return core and core.config() or nil
    end,
  })
end)

--[[ The gamepad bridge (lib/gamepad): an XInput pad read through
     _LuaXInput, the native module in native/xinput, each gesture handed to
     core as a behaviour by `core.pump_gamepad` (driven from prerender under
     a guard of its own, below), which lib/behaviors makes a game key sent
     with `setkey`, an action, or a bar's own. Optional, like the libraries
     above - a failure here costs the pad, not the addon - and built even
     when the module or the XInput DLL is missing, so `//hud gamepad` can say
     which. Not in safe mode, which has no render loop to poll it. Its reads
     of core close over the `core` local, which the next step fills in. ]]
local gamepad = nil
-- A gesture's or a key's action: bind's own parser and labeller, and the
-- action service's types and validate, the service's three absent without it.
local behavior_actions = nil
if not safe_mode then
  local ok, err = pcall(function()
    -- XIPivot's route to a native module, Windower 4 having no ffi: the
    -- addon's own bin/ on the cpath, in forward slashes as XIPivot writes
    -- it, and FIRST, so another addon's copy earlier on the path cannot
    -- stand in for this one.
    package.cpath = windower.addon_path:gsub("\\", "/") .. "bin/?.dll;" .. package.cpath
    -- Before the require: a native load that crashes the client is not
    -- something pcall can catch, and this is the line load.log ends on.
    trace("loading _LuaXInput")
    local loaded, module = pcall(require, "_LuaXInput")
    local reader, unavailable = require("lib/xinput")(loaded and module or nil)
    if reader then
      trace("gamepad: " .. reader.library)
    else
      -- The require's own error is the one clue a DLL that will not load leaves.
      trace("gamepad unavailable: " .. tostring(unavailable) .. (loaded and "" or " - " .. tostring(module)))
    end
    gamepad = require("lib/gamepad")({
      read = reader and reader.read or nil,
      unavailable = unavailable,
      now = os.clock,
      -- Asked only to name the map's dead entries, so the components are
      -- registered by the time it is.
      check = function(behavior)
        if core == nil then
          return true
        end
        return core.behavior_check(behavior)
      end,
      -- Until core is built every behaviour reads as a component's, so
      -- nothing waits for a tap.
      is_component = function(behavior)
        return core == nil or core.behavior_is_component(behavior)
      end,
      config = function()
        return core and core.gamepad_config() or nil
      end,
    })
  end)
  if not ok then
    trace("gamepad bridge unavailable: " .. tostring(err))
  end
  -- Apart from the bridge's: the keyboard map's actions are these too, and a
  -- bridge that would not load must not take them with it.
  local built, why = pcall(function()
    local service_actions = action_service ~= nil and action_service.actions or nil
    local tiers = action_service ~= nil and action_service.spell_tier or nil
    local parser = require("lib/actionbar/commands")({
      validate = service_actions and service_actions.validate,
      -- What a gesture's tier=auto is judged by: the tier walk's own answer.
      tiered = tiers and tiers.has_lower,
    })
    behavior_actions = { describe = parser.describe_action }
    if service_actions ~= nil then
      behavior_actions.parse = parser.parse_action
      behavior_actions.is_type = service_actions.is_type
      behavior_actions.validate = service_actions.validate
    end
  end)
  if not built then
    trace("behaviour actions unavailable: " .. tostring(why))
  end
end

step("building the framework", function()
  core = new_core({
    read_file = read_file,
    write_file = write_file,
    list_dir = list_dir,
    is_dir = is_dir,
    delete_file = delete_file,
    --[[ Core scopes a character from its own prerender search, not from the
         `login` event, so the event's invalidation is not enough on its own:
         between the two, the outgoing character's components are still attached
         and still reading, and they refill the cache. This drops it at the
         moment the scope actually moves. ]]
    on_scope_change = function(name)
      player_service.invalidate()
      -- Whose a 0x061 is comes from when it arrived, so the cache hears every
      -- change of character, a logout's nil included.
      if char_stats ~= nil then
        pcall(char_stats.scope, name)
      end
    end,
    --[[ The raw read, deliberately not the service's. Core re-reads the player
         every 0.05s while a login is under way, and that retry is the visible
         delay before the HUD comes up; a 200ms cache in front of it would
         answer three of every four attempts from the same stale nil. Once a
         character is scoped it makes no calls at all, so there is nothing to
         save here either. ]]
    get_player = get_player,
    logged_in = function()
      return windower.ffxi.get_info().logged_in
    end,
    -- For `//hud buffs active` to name a buff; nil without the library, and
    -- the answer then says `buff 33`.
    resources = libraries_error == nil and res or nil,
    -- `//hud warp` and its kin, and the tuning core.lua carries for them.
    actions = action_service,
    gamepad = gamepad,
    -- The keyboard map, and the raw chat line it leaves typed keys to.
    keyboard_map = not safe_mode,
    chat_open = chat_open,
    -- A behaviour's game key: down while it is held, up when it lets go.
    send_key = function(name, down)
      send_command("setkey " .. name .. (down and " down" or " up"))
    end,
    behavior_actions = behavior_actions,
    has_focus = function()
      return windower.has_focus()
    end,
    screen = screen,
    now = os.clock,
    chat = chat,
    set_input_capture = set_input_capture,
    new_image = wrap_image,
    new_text = wrap_text,
    overlay_texture = function()
      return windower.addon_path .. OVERLAY_TEXTURE
    end,
    -- For the settings window's backdrop.
    asset = asset,
  })
end)

-- Components are wired explicitly — no directory scanning — so the set of
-- registered components is always readable from here.
step("building the parambar component", function()
  if safe_mode then
    return
  end
  core.register(new_parambar({
    new_text = wrap_text,
    new_image = wrap_image,
    screen = screen,
    get_player = read_player,
    -- The accuracy row's rolling window ages against this, never a wall
    -- clock: os.clock is monotonic, which is what a rolling window needs.
    now = os.clock,
    asset = asset,
  }))
end)

step("building the giltracker component", function()
  -- parse_packet calls packets.parse; without the library loaded there is
  -- nothing useful this component could do with a chunk anyway.
  if safe_mode or libraries_error then
    return
  end
  core.register(new_giltracker({
    new_text = wrap_text,
    new_image = wrap_image,
    screen = screen,
    get_gil = get_gil,
    parse_packet = parse_packet,
    asset = asset,
  }))
end)

--[[ Gated on safe_mode alone, like parambar: the movement speed is one field
     of the mob table, so nothing here needs the resource or packet
     libraries. ]]
step("building the speedcheck component", function()
  if safe_mode then
    return
  end
  core.register(new_speedcheck({
    new_text = wrap_text,
    new_image = wrap_image,
    screen = screen,
    get_mob_by_target = read_mob_by_target,
    generation = read_generation,
    asset = asset,
  }))
end)

step("building the equipviewer component", function()
  -- Same gate as giltracker: everything this component learns arrives through
  -- parse_packet, and without the packets library there is nothing it could
  -- find out about what is equipped.
  if safe_mode or libraries_error then
    return
  end
  core.register(new_equipviewer({
    new_text = wrap_text,
    new_image = wrap_image,
    screen = screen,
    asset = asset,
    get_equipment = get_equipment,
    get_item = get_item,
    parse_packet = parse_packet,
    file_exists = file_exists,
    read_dat = read_dat,
    write_binary = write_binary,
    game_path = game_path,
    report_icon_layout = report_icon_layout,
  }))
end)

--[[ Gated on safe_mode alone, like parambar and unlike the two components
     that also take libraries_error.

     The party list and the gil tracker are useless without the resource and
     packet libraries, so a failure there skips them wholesale. The target bar
     is not: its health bar, name and distance read the mob table directly and
     need no library at all. ]]
step("building the targetbar component", function()
  if safe_mode then
    return
  end
  core.register(new_targetbar({
    new_text = wrap_text,
    new_image = wrap_image,
    screen = screen,
    asset = asset,
    now = os.clock,
    get_player = read_player,
    get_mob_by_target = read_mob_by_target,
    -- The focus bar's mob, read every frame and memoized with the tokens.
    get_mob_by_id = read_mob_by_id,
    -- Raw: walked once per `focus <name>` command, never per frame, and the
    -- answer has to be the client's now rather than an interval old.
    get_mob_array = function()
      return windower.ffxi.get_mob_array()
    end,
    get_party = read_party,
    generation = read_generation,
    -- nil when the resource library failed to load: the cast bar then never
    -- shows, and the health bar, name and distance carry on without it.
    resources = libraries_error == nil and res or nil,
  }))
end)

-- One component over three lists: the main party and the two alliance parties,
-- each placed independently through an anchor of its own (`main`, `alliance1`,
-- `alliance2`), sharing one config file and one `visible` flag.
step("building the party list component", function()
  if safe_mode or libraries_error then
    return
  end
  core.register(new_partylist({
    name = "partylist",
    new_text = wrap_text,
    new_image = wrap_image,
    screen = screen,
    asset = asset,
    resources = res,
    get_player = read_player,
    get_party = read_party,
    generation = read_generation,
    get_mob_by_target = read_mob_by_target,
    get_info = read_info,
  }))
end)

--[[ The status bar: the player's own buffs and debuffs on three anchored bars
     (`bar1`, `bar2`, `bar3`). Presence comes off the player service; the
     expiries ride the 0x063 chunk, which the chunk handler below pre-parses
     once for its four readers. The wall clock is what the packet's
     timestamps count in.

     Gated on safe_mode alone, targetbar's rule: the icons draw by id and the
     packet arrives parsed, so the resources only ever name a buff in a
     command's answer - without them it says `buff 33` instead. What a
     libraries failure DOES cost it is the timers: the `incoming chunk`
     handler below is registered only with the libraries up - and this one
     is not too wide a gate for it, the pre-parse being packets.parse - so
     the bar then draws icons with no time under them. ]]
step("building the statusbar component", function()
  if safe_mode then
    return
  end
  core.register(new_statusbar({
    name = "statusbar",
    new_text = wrap_text,
    new_image = wrap_image,
    screen = screen,
    asset = asset,
    resources = libraries_error == nil and res or nil,
    get_player = read_player,
    time = os.time,
    -- The seed at attach: the last 0x063 the client sent, parsed the same
    -- way the chunk handler parses it - timers after a reload.
    last_incoming = cached_last_incoming,
    parse_packet = parse_packet,
    -- A right-click on an icon asks the cancel addon to drop the buff.
    send_command = function(command)
      windower.send_command(command)
    end,
    -- `partyorder`: the party list follows this bar's order, through core.
    buff_order_changed = function(priority)
      return core.buff_order_changed("statusbar", priority)
    end,
  }))
end)

--[[ The crossbar, live since CB5: all three bars drawn, slot presses
     executing their bound actions through the ctx below (recasts, key
     items, extdata, IPC...). Every windower call here is wrapped in a
     closure, so an API this container cannot verify is not touched until
     the component actually asks. ]]
step("building the crossbar component", function()
  if safe_mode then
    return
  end
  core.register(new_crossbar({
    -- Execution: the shared action service, never a scheduler of its own.
    actions = action_service,
    master_level = master_level,
    new_text = wrap_text,
    new_image = wrap_image,
    screen = screen,
    asset = asset,
    now = os.clock,
    -- Wall clock for the warp machine: extdata timestamps are os.time
    -- offsets, which the monotonic os.clock cannot answer.
    time = os.time,
    say = say,
    chat_open = chat_open,
    suppressed = function()
      return core.suppressed()
    end,
    -- The user's own show/hide flag, which suppression never touches: the
    -- input guards rank disabled (user-hidden) above suppressed.
    component_visible = function()
      return core.component_visible("crossbar")
    end,
    layout_active = function()
      return core.layout_active()
    end,
    get_player = read_player,
    get_mob_by_target = read_mob_by_target,
    generation = read_generation,
    get_spell_recasts = get_spell_recasts,
    get_ability_recasts = get_ability_recasts,
    -- The binder's catalog: what the client says is known.
    get_spells = get_spells,
    get_abilities = get_abilities,
    -- The slot counters' bag reads.
    get_items = get_items,
    -- What is in the main hand, for the weapon binding layer. The SAME
    -- accessor equipviewer takes, so the addon has one reading of the
    -- equipment table rather than two that could disagree about what an
    -- empty slot looks like.
    get_equipment = get_equipment,
    --[[ And the same decode equipviewer reads that packet with, so the
         crossbar can ask WHICH slot an Equip packet moved by field name
         rather than by an offset of its own. Not among the ids the dispatch
         pre-parses: only this component wants it, so parsing it once here
         would be a decode every other component pays for. ]]
    parse_packet = parse_packet,
    -- The enchanted-gear counts in a slot's corner read the same decode the
    -- service's warp machine does.
    decode_extdata = decode_extdata,
    file_exists = file_exists,
    read_dat = read_dat,
    write_binary = write_binary,
    game_path = game_path,
    report_icon_layout = report_icon_layout,
    -- nil when the resource library failed to load: the catalog and the
    -- weapon layer then sit out, the bar itself carries on.
    resources = libraries_error == nil and res or nil,
  }))
end)

--[[ The hotbar: the crossbar's engine with a different face, so it reads the
     same client as the crossbar does, member for member, and the same
     action service. Registered AFTER the crossbar on purpose: where a slot
     of each lies on one point in edit mode, the bar registered later owns
     it (`service.slot_above`), as the one drawn on top. Their keys are the
     keyboard map's to arbitrate (lib/keyboard), not this order's. ]]
step("building the hotbar component", function()
  if safe_mode then
    return
  end
  core.register(new_hotbar({
    actions = action_service,
    master_level = master_level,
    new_text = wrap_text,
    new_image = wrap_image,
    screen = screen,
    asset = asset,
    now = os.clock,
    time = os.time,
    say = say,
    chat_open = chat_open,
    suppressed = function()
      return core.suppressed()
    end,
    component_visible = function()
      return core.component_visible("hotbar")
    end,
    layout_active = function()
      return core.layout_active()
    end,
    get_player = read_player,
    get_mob_by_target = read_mob_by_target,
    generation = read_generation,
    get_spell_recasts = get_spell_recasts,
    get_ability_recasts = get_ability_recasts,
    get_spells = get_spells,
    get_abilities = get_abilities,
    get_items = get_items,
    get_equipment = get_equipment,
    parse_packet = parse_packet,
    decode_extdata = decode_extdata,
    file_exists = file_exists,
    read_dat = read_dat,
    write_binary = write_binary,
    game_path = game_path,
    report_icon_layout = report_icon_layout,
    resources = libraries_error == nil and res or nil,
  }))
end)

--[[ The skillchain window indicator: reads the action service's engine once a
     frame and draws it. It receives no packets of its own - the engine is fed
     above - so it needs no library gate. ]]
step("building the skillchain component", function()
  if safe_mode then
    return
  end
  core.register(new_skillchain({
    actions = action_service,
    new_image = wrap_image,
    screen = screen,
    asset = asset,
  }))
end)

--[[ Gated on libraries_error as well as safe_mode, like giltracker and the
     equip viewer: `get_player()` carries no experience and no master level, so
     everything this component draws arrives through parse_packet and there is
     nothing useful it could do without the packets library. ]]
step("building the expbar component", function()
  if safe_mode or libraries_error then
    return
  end
  core.register(new_expbar({
    new_text = wrap_text,
    new_image = wrap_image,
    screen = screen,
    asset = asset,
    now = os.clock,
    get_player = read_player,
    parse_packet = parse_packet,
    last_incoming = cached_last_incoming,
  }))
end)

--[[ Gated on the libraries too, like giltracker and the equip viewer, though
     for a different reason: this component parses nothing (the one field it
     reads, 0x01D's Flag, is a byte of the raw chunk) and the resources library
     costs it only the colour that marks a full stack. What it cannot do
     without is the CHUNK DISPATCH, which is registered behind the same gate,
     along with the item movement events - every signal that something moved
     arrives through one of the two. Registered without them it would read once
     at attach and then draw a frozen grid of stale slots for the rest of the
     session, which is worse than sitting the session out. ]]
step("building the invtracker component", function()
  if safe_mode or libraries_error then
    return
  end
  core.register(new_invtracker({
    new_text = wrap_text,
    new_image = wrap_image,
    screen = screen,
    asset = asset,
    get_items = get_all_items,
    resources = res,
  }))
end)

-- A component that consumes input needs its handler for as long as it is
-- registered, not just during layout mode. Decided from the registry rather
-- than hardcoded, so a component dropping out (safe mode, a failed step)
-- releases the keyboard with it.
step("registering component input handlers", function()
  keyboard_permanent = core.wants_keyboard()
  mouse_permanent = core.wants_mouse()
  if keyboard_permanent then
    register_keyboard()
  end
  if mouse_permanent then
    register_mouse()
  end
end)

-- Textures fail silently: a prim with a bad path simply draws nothing, so an
-- incomplete install looks like a broken addon. Say so at load instead.
local function check_assets()
  local missing = {}
  local expected = { OVERLAY_TEXTURE }
  for _, texture in ipairs({ "bar_bg.png", "bar_compact.png", "hp_fg.png", "mp_fg.png", "tp_fg.png" }) do
    expected[#expected + 1] = "assets/ffxiv/" .. texture
  end
  -- The party list ships some 680 textures; checking every one at load would
  -- cost 680 file opens to learn what a handful already tells us.
  for _, texture in ipairs({
    "assets/xiv/BgTopWide.png",
    "assets/xiv/BarBG.png",
    "assets/xiv/Cursor.png",
    "assets/xiv/AllyBarBG.png",
    "assets/xiv/jobIcons/frame.png",
    "assets/xiv/jobIcons/whm.png",
    "assets/xiv/buffIcons/33.png",
  }) do
    expected[#expected + 1] = texture
  end
  expected[#expected + 1] = "assets/gil/gil.png"
  -- speedcheck names one buff icon outright, so the directory sample above
  -- does not speak for it.
  expected[#expected + 1] = "assets/xiv/buffIcons/330.png"
  expected[#expected + 1] = "assets/barfiller/bar_bg.png"
  expected[#expected + 1] = "assets/barfiller/bar_fg.png"
  expected[#expected + 1] = "assets/encumbrance/encumbrance.png"
  expected[#expected + 1] = "assets/own/panel.png"
  for _, texture in ipairs({ "BarBG.png", "Bar.png", "BarFG.png", "CastBG.png", "CastBar.png", "CastFG.png" }) do
    expected[#expected + 1] = "assets/xiv/wide/" .. texture
  end
  -- The crossbar ships ~1,300 icons; same sampling rule as the party list -
  -- a few from each imported category, plus every icon a CB1 table
  -- (openers.lua, contexts.lua, actions.lua's built-ins) names outright.
  for _, texture in ipairs({
    -- Every entry here is root-relative, chrome and icons alike, because
    -- the two live under different folders and a shared prefix can only
    -- be right for one of them.
    "own/slot.png",
    "own/frame.png",
    "own/bar_bg_compact.png",
    "own/feedback.png",
    "own/red-x.png",
    "own/black-square.png",
    "own/frame_step1.png",
    "own/frame_step8.png",
    "own/indicator.png",
    "cooldown/frame_01.png",
    "cooldown/frame_16.png",
    "cooldown/frame_32.png",
    "icons/spells/00001.png",
    "icons/abilities/00005.png",
    "icons/weaponskills/sword/expiacion.png",
    "icons/weapons/sword.png",
    "icons/skillchain/light.png",
    -- elements/ is the one capitalised directory in the import.
    "icons/elements/Fire.png",
    "icons/mounts/crab.png",
    "icons/trust/kupipi.png",
    "icons/ninjutsu/utsusemi-ichi.png",
    "icons/blue-magic/cocoon.png",
    "icons/usable-item.png",
    -- The generic opener glyph and ra's art, both resolved by render.lua.
    "icons/check.png",
    "icons/ranged.png",
    -- openers.lua: every icon its entries carry (usable-item is above).
    "icons/item.png",
    "icons/assist.png",
    "icons/map.png",
    "icons/party-member.png",
    -- contexts.lua: the icons the roster entries name - the arts/addendum
    -- books, the job icons for unbridled and composure (the shipped
    -- ability sheet is keyed by recast id, which nothing here can look up,
    -- so an entry with no book art borrows its job's), and the spell-sheet
    -- art for klimaform and the storms. Load-checked with the rest though
    -- no surface draws a roster icon yet: the field is what the roster
    -- carries, and art that is missing should say so at load rather than
    -- the day something starts drawing it.
    "icons/abilities/book_white.png",
    "icons/abilities/book_black.png",
    "icons/jobs/blu.png",
    "icons/jobs/rdm.png",
    "icons/spells/00287.png",
    "icons/spells/00099.png",
    "icons/spells/00113.png",
    "icons/spells/00114.png",
    "icons/spells/00115.png",
    "icons/spells/00116.png",
    "icons/spells/00117.png",
    "icons/spells/00118.png",
    "icons/spells/00119.png",
    -- catalog.lua: the parent-menu families' art. Stratagems has the grimoire
    -- above; every other family falls back to its job's glyph, and the five
    -- distinct ones are named here for the same reason the roster's are.
    "icons/jobs/cor.png",
    "icons/jobs/run.png",
    "icons/jobs/smn.png",
    "icons/jobs/bst.png",
    "icons/jobs/dnc.png",
    -- actions.lua built-ins: mr, warp, sneak, invisible, assist, and draw's
    -- three states.
    "icons/mounts/mount-roulette.png",
    "icons/spells/00261.png",
    "icons/spells/00137.png",
    "icons/spells/00136.png",
    "icons/switchtarget.png",
    -- The first two are also the sword beside the crossbar's set label,
    -- which drew a bare square when its path went wrong and said nothing
    -- about it.
    "icons/attack.png",
    "icons/disengage.png",
    "icons/dismount.png",
    -- The pre-rendered job icons, XivParty art rather than the pack -
    -- their own generation step, so their own sample.
    "icons/jobs/whm.png",
  }) do
    -- The asset ROOT: these are icons, and `own/` is the chrome beside
    -- them. Prefixing the folder here sent every one of them to
    -- `assets/own/icons/...`, which exists nowhere, so the load check
    -- reported the addon folder incomplete (Kevin, live client).
    expected[#expected + 1] = "assets/" .. texture
  end

  for _, relative_path in ipairs(expected) do
    if not read_file(relative_path) then
      missing[#missing + 1] = relative_path
    end
  end

  if #missing > 0 then
    chat(("%d texture(s) are missing from this install:"):format(#missing))
    for _, relative_path in ipairs(missing) do
      chat("  " .. relative_path)
    end
    chat("  the addon folder is incomplete - re-copy every file and folder from src/")
  end

  if libraries_error then
    chat("the party list is off: Windower's resource or packet library did not load")
    chat("  " .. libraries_error)
  end
end

-- Registered before anything else could have gone wrong. An addon that answers
-- no commands cannot be diagnosed from inside the game, so //hud always replies:
-- with the failure if there was one, and normally otherwise.
windower.register_event("addon command", function(...)
  if load_error then
    chat("did not load - " .. load_error)
    return
  end
  return command_handler(...)
end)
trace("command handler registered")

if load_error then
  windower.register_event("load", function()
    trace("load event: reporting the failure")
    chat("did not load - " .. load_error)
    chat("  nothing will be drawn. Type //hud to see this again.")
  end)
  trace("---- stopped: " .. load_error)
  return
end

command_handler = guard.wrap("command", function(...)
  core.on_command({ ... })
end)

windower.register_event(
  "load",
  guard.wrap("load", function()
    trace("load event")
    check_assets()
    core.on_load()
    trace("load event done, character = " .. tostring(core.character()))
  end)
)

windower.register_event(
  "unload",
  guard.wrap("unload", function()
    -- Every GearSwap slot the service holds is released before the bars go.
    if action_service ~= nil then
      action_service.on_unload()
    end
    core.on_unload()
    -- The permanent handlers too: nothing may stay hooked on the way out.
    release_input(true)
  end)
)

windower.register_event(
  "login",
  guard.wrap("login", function()
    -- Whoever was cached is not who is logging in.
    player_service.invalidate()
    core.on_login()
  end)
)

windower.register_event(
  "logout",
  guard.wrap("logout", function()
    -- Nothing draws once core detaches, so this is tidiness rather than a
    -- visible fix: it keeps the invalidation set complete, so the service can
    -- never hand the next reader the character who just left.
    player_service.invalidate()
    core.on_logout()
  end)
)

if not safe_mode then
  -- Either guard below switched off leaves the pad never polled again, so
  -- what it held is let go there.
  local function release_gamepad()
    core.release_gamepad()
  end
  -- The pad has a guard of its own: a component throwing on one of its keys
  -- is reported and counted under `gamepad`, and the frame tick carries on.
  local pump_gamepad = guard.wrap("gamepad", function()
    core.pump_gamepad()
  end, nil, release_gamepad)
  windower.register_event(
    "prerender",
    guard.wrap("prerender", function()
      -- Before core touches a component: the mob memo is good for one frame,
      -- and a component reading a target must not see the previous frame's.
      player_service.begin_frame()
      pump_gamepad()
      core.on_prerender()
    end, nil, release_gamepad)
  )
end

windower.register_event(
  "status change",
  guard.wrap("status change", function(new_status, old_status)
    --[[ Keyed, like the buff events and for the same reason: a death, a
         cutscene or resting moves the PLAYER and neither the party nor the zone
         nor any mob, so dropping the whole interval would re-read those too and
         move the counter, putting the party list through a full roster rebuild
         for a fact it does not hold.

         Ordering against core does not matter here: on_status_change reads no
         player of its own, and the one read on a re-attach takes the raw
         accessor. ]]
    player_service.invalidate("player")
    -- The service first: a bar's own handler mirrors the weapon state it
    -- reads back, so the service must have heard the engage already.
    if action_service ~= nil then
      action_service.on_status(new_status)
    end
    core.on_status_change(new_status, old_status)
  end)
)

windower.register_event(
  "zone change",
  guard.wrap("zone change", function()
    player_service.invalidate()
    core.on_zone_change()
  end)
)

--[[ Packets. Every chunk the client receives passes through here, so this
     handler must stay cheap: it forwards the raw bytes and each component
     decides, from the id alone, whether it is worth reading -- giltracker's
     own `logic.wants_chunk` does exactly that for item packets. It must also
     return nothing -- a returned value would be read as a modified or
     blocked packet. guard.wrap falls back to nil with no fallback argument,
     so the error path is safe too.

     The ids with a shared decode are the exception: they are parsed once
     here rather than once per consumer, and the result rides the fourth
     argument.

       - the three party-list ids Windower has a field definition for. The
         party list is one component now, but it is still three lists behind
         one name, each with its own state machine reading the same packet,
         so the decode would otherwise be redone three times over. Doing it
         here also keeps that private to the component. `PARTY_BUFFS` has no
         such definition (see packets.lua) and is decoded by the component
         itself from the raw bytes.
       - the action packet 0x028, wanted by targetbar's cast bar and by the
         crossbar's skillchain engine, which parsed it independently until
         CB6 -- two decodes of the same packet on every action in a fight.
         `windower.packets.parse_action` decodes it, not `packets.parse`:
         it is core API rather than a library, and the only thing that reads
         0x028's shape.

     A component still decides from the id alone whether the packet is worth
     reading; `parsed` is nil for every other id, and nil for these too when
     the parse failed (parse_action is pcall'd above, and a component already
     has to treat a nil packet as a real case).

     Guarded on `libraries_error`, not just `safe_mode`: the party-list
     pre-parse and giltracker's `parse_packet` both call into the `packets`
     library, which failed to load in that case. Components receive the event
     as `update('chunk', id, original, parsed)` and are free to ignore it --
     parambar does.

     That gate is too wide, and knowingly so (issue #14): the cast bar and the
     skillchain engine need no library -- parse_action is core API -- yet a
     missing `packets` takes the whole handler down and leaves both silent.
     Pre-existing, and not this change's to fix. ]]
if not safe_mode and not libraries_error then
  local ACTION_CHUNK = 0x028
  --[[ 0x063, the character update: one id over several orders, and four
       readers - the crossbar's skillchain engine and the action queue (order
       9's buff ids), expbar (order 2's limit points and merits) and the
       status bar (order 9's ids with their expiries). Windower's field
       definition for it switches on the order byte, so one packets.parse
       serves every order and every reader; until 2026-09-04 each of the
       first three decoded it again. ]]
  local CHAR_UPDATE_CHUNK = 0x063
  local structured = partylist_packets
      and {
        [partylist_packets.ALLIANCE] = true,
        [partylist_packets.PARTY_MEMBER] = true,
        [partylist_packets.CHAR] = true,
        [CHAR_UPDATE_CHUNK] = true,
      }
    or { [CHAR_UPDATE_CHUNK] = true }
  windower.register_event(
    "incoming chunk",
    guard.wrap("incoming chunk", function(id, original, _modified, injected)
      local parsed = nil
      if id == ACTION_CHUNK then
        parsed = parse_action(original)
      elseif structured[id] then
        -- pcall'd, like parse_action: a packet the library cannot read is a
        -- nil `parsed` with the bytes still dispatched, never a handler
        -- failure that guard would count towards disabling the whole thing.
        parsed = parse_packet(original)
      end
      if id == CHAR_STATS_CHUNK and char_stats ~= nil and read_player ~= nil then
        -- pcall'd: it writes to disk, and a throw here would count towards
        -- guard disabling this whole handler.
        pcall(function()
          local player = read_player()
          char_stats.arrived(original, type(player) == "table" and player.name or nil)
        end)
      end
      -- The service first, with the same parse: the skillchain engine and
      -- roulette read from here and nowhere else.
      action_service.on_chunk(id, original, parsed, injected == true)
      core.dispatch("chunk", id, original, parsed)
    end)
  )

  --[[ What the client sends, for the action queue: the half of "is anything in
       flight" no incoming packet can answer, and the only sight of a macro's
       action or one GearSwap injected. It sees every packet the client sends,
       so the service asks of the id alone, and like the handler above this
       must return nothing. A packet another addon blocked never left. The
       service's assist module reads the same packets, for the mob an engage
       or a switch of yours names. ]]
  windower.register_event(
    "outgoing chunk",
    guard.wrap("outgoing chunk", function(id, original, _modified, _injected, blocked)
      if not blocked then
        action_service.on_outgoing(id, original)
      end
    end)
  )

  --[[ The OK of a cursor the action queue opened, read off `modified` as GearSwap
       reads it. Only ever a /ta line is taken, which GearSwap has no interest
       in, so this does not care which of the two addons hears the text first. ]]
  windower.register_event(
    "outgoing text",
    guard.wrap("outgoing text", function(_original, modified)
      if action_service.on_text(modified) then
        return true
      end
    end)
  )

  -- Gil entering or leaving a bag is the cheap signal that something moved; the
  -- expensive read waits for the inventory to settle.
  for _, movement in ipairs({ "add item", "remove item" }) do
    windower.register_event(
      movement,
      guard.wrap(movement, function(_bag, _index, id)
        core.dispatch(movement, id)
      end)
    )
  end
end

--[[ FFXI reports vitals as two independent streams, absolute and percent. The
     player service is told only THAT one moved: it marks the player stale and
     the next read answers out of the client, which is the only thing that knows
     all five agree with each other. The event's own value is deliberately
     dropped -- laid over the cached player, as it used to be, a value the
     stream got wrong took turns with the true one every 200ms.

     They are still dispatched as well: a component that wants the event itself
     is not cut off from it. ]]
for _, vital in ipairs({ "hp", "hpp", "mp", "mpp", "tp" }) do
  windower.register_event(
    vital .. " change",
    guard.wrap(vital .. " change", function(new_value, old_value)
      player_service.vital_changed(vital)
      core.dispatch(vital, new_value, old_value)
    end)
  )
end

--[[ Forwarded whole, under the event's own name: focus for the input reset
     (alt-tab mid-hold must not strand an activator), buffs for the context
     layers, `job change` for the per-job binding reload, `ipc message` for
     `warp all`. The crossbar consumes them from CB5; dispatch to components
     that ignore them costs a table walk. ]]
for _, event in ipairs({ "gain focus", "lose focus", "gain buff", "lose buff", "job change", "ipc message" }) do
  windower.register_event(
    event,
    guard.wrap(event, function(...)
      --[[ Three of these are answered out of get_player() the moment they
           arrive, so a cached read taken BEFORE the event would be read as
           "nothing changed". They are all rare, so dropping the interval costs
           nothing:

             job change - the crossbar holds it until get_player() agrees with
             the ids the event announced, retrying per frame, so a stale read
             only makes that wait an interval longer.

             gain buff / lose buff - the crossbar's context layers are a pure
             diff of get_player().buffs done once, from here. A list that does
             not yet contain the buff diffs to no change, and nothing re-syncs
             per frame, so the layer would stay wrong until the next buff
             event - minutes, on a Light Arts flip. ]]
      if event == "job change" or event == "gain buff" or event == "lose buff" then
        --[[ Keyed: none of the three changes the party or the zone, and buff
             events are frequent enough that dropping the whole interval for one
             would undo the deduplication this service exists for.

             Accepted for the job change: the crossbar's rescope retries every
             frame until get_player() agrees with the ids the event announced,
             and it now sees a fresh answer once per interval rather than once
             per frame. Its deadline is ten wall-clock seconds, so it still gets
             about fifty attempts, and the binding reload lands up to ~200ms
             later than it used to on a change that takes a menu to make. ]]
        player_service.invalidate("player")
      end
      -- Focus reaches core whether or not a character is scoped, which
      -- dispatch does not: the keys it strands are not a character's.
      if event == "gain focus" or event == "lose focus" then
        core.on_focus(event == "gain focus")
      end
      -- The service before the bars: a job change ends the trip it was
      -- holding, and `warp all` is answered here rather than by a bar.
      if action_service ~= nil then
        if event == "job change" then
          action_service.on_job_change()
        elseif event == "ipc message" then
          action_service.on_ipc(...)
        end
      end
      core.dispatch(event, ...)
    end)
  )
end

trace("---- chunk finished, every handler registered")
chat("loaded - type //hud for commands")
