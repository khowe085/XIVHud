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

--[[ An `assist` press made while ENGAGED. The game ignores /assist there: a
     mash of 16 presses in three seconds, engaged and with a target set, left
     no packet and drew no line of chat (Kevin's log of 2026-12-15, 23:46:35),
     where an idle press leaves a packet about every 1.2s. One occasion, and
     what he reports of play. So engaged, the press does the switch itself
     (Kevin, 2026-12-19: "Read their target, inject it"):

     - The mob the assisted player is on is read off the client: that
       player's own entry in its mob table, whose `target_index` the server
       sends with each PC update, and the mob at that index.
     - The cursor is put on that mob with the packet the server answers an
       /assist with, 0x058, injected as INCOMING: the client is told, and
       nothing is sent to the server.
     - Once the cursor reads as that mob, `/attack <t>` goes, the game's own
       command, which switches the fight.

     Only a live monster your own party or alliance has claimed is switched
     to (Kevin: "Only my party's mob"). The assisted player's cursor may be
     on a mob nobody is fighting, a tank looking at the next one, and
     attacking it would start that pull, where the game's /assist only ever
     targets.

     `/attack <t>` is not sent at the mob known to be the one fought: what
     the game does with it there is untested. The cursor says nothing of which mob
     that is - it may rest on a party member being cured - so the mob is kept
     from your own packets and the game's word: the one a melee round of
     yours last landed on, that you last asked to engage or switch to, or
     that the game moved the fight to after a kill or called too far or out
     of sight, until the fight ends. While nothing has named it, as after a
     reload, a press takes the fight to be elsewhere.

     So with the cursor elsewhere and the fight on their mob, the press only
     brings the cursor back. With the cursor on their mob already, the press
     sends `/attack <t>` where the fight is known to be on another mob - a
     switch the game refused for range - and nothing where it is on that mob
     or not known (Kevin: "Send nothing", and then, once the fight could be
     told: "Yes, finish it").

     With no mob to switch to, the press is left to the game's own /assist,
     as it always was (Kevin: "Leave it silent"), and so is every press made
     while not engaged.

     Pure: the client reads, the packet builder and the injection arrive as
     deps, with `note` for the queue's debug log.

     SEEN TWICE in a live client (Kevin's logs of 2026-12-21 and 12-22): the
     packet moved the cursor, `/attack <t>` sent the game's own switch packet
     and the fight moved, each time after a second packet, and a target
     nobody had claimed was left alone. UNVERIFIED: that `target_index` is
     the player's cursor beyond those two, why a packet does not take, and
     everything those runs did not come to. ]]

local ENGAGED = 1
-- A mob's `spawn_type` for a monster, as Kevin's GearSwap reads it.
local MONSTER = 16
-- An id from here up is a monster's, an NPC's or a pet's, never a player's.
local FIRST_NPC_ID = 0x01000000
local TARGET_PACKET = 0x058
-- Where a 0x058 holds whose target it sets and the target (0x04 and 0x08),
-- as the library defines it and the queue reads the server's own.
local PLAYER_OFFSET, TARGET_OFFSET = 5, 9
--[[ How long the cursor is given to read as the mob it was set to. It has
     come 0.17 and 0.12s after a packet (Kevin's logs of 2026-12-21 and
     12-22). The figure is the author's: a cursor that came later would get
     no attack. ]]
local CURSOR_SECONDS = 1
--[[ How often the packet is injected again while the cursor has not come
     (Kevin, 2026-12-22: "Yes, retry"), timed from the first so that a
     frame's slip does not add up. No first packet has been seen to move the
     cursor: in the switch's first live use it moved nothing in a second and
     the cursor came 0.17s after one injected 1.17s later, and in its second
     the cursor came 0.37s after the first, 0.12s after the one sent again.
     Why is not known. The first use's packet came in the last 0.11s of a
     weaponskill's lock and its cursor in the frame his next melee round
     landed; in the second nothing was locked and no round landed within
     three seconds, so the cursor can move with no round behind it. ]]
local RESEND_SECONDS = 0.25
-- None is sent in the wait's last fifth of a second: the cursor has come 0.12
-- and 0.17s after the packet it followed, and a later one could move it after
-- the wait is given up, with no attack to follow it.
local TAKE_SECONDS = 0.2
-- The least time between two attacks at one mob, however the press is
-- mashed. The author's figure.
local ATTACK_SECONDS = 1
local ATTACK = "input /attack <t>"
local MELEE_ROUND = 1
-- An outgoing 0x01A holds its target at 0x04 and its category at 0x0A. Two
-- categories say which mob you mean to fight, as Windower's packets library
-- names them: an engage, and a switch of target.
local ACTION_OUT = 0x01A
local OUT_TARGET_OFFSET, OUT_CATEGORY_OFFSET = 5, 11
local FIGHTS = { [2] = true, [15] = true }
--[[ A raw 0x029 holds its actor at 0x04, whom it is about at 0x08 and its
     message at 0x18. Three say which mob the game has you fighting: 234,
     its pick of your next target after a kill, and 4 and 5, its answer to a
     melee round whose mob is too far or out of sight. Each named the mob
     Kevin was on in a live client (2026-11-22 and 11-24). ]]
local MESSAGE_ACTOR_OFFSET, MESSAGE_ABOUT_OFFSET, MESSAGE_OFFSET = 5, 9, 25
local FIGHT_MESSAGES = { [4] = true, [5] = true, [234] = true }

-- The three parties get_party() answers: your own, and the alliance's two.
local PARTY_KEYS = {}
for slot = 0, 5 do
  PARTY_KEYS[#PARTY_KEYS + 1] = ("p%d"):format(slot)
  PARTY_KEYS[#PARTY_KEYS + 1] = ("a1%d"):format(slot)
  PARTY_KEYS[#PARTY_KEYS + 1] = ("a2%d"):format(slot)
end

local function u32(data, offset)
  local a, b, c, d = data:byte(offset, offset + 3)
  return a + b * 256 + c * 65536 + d * 16777216
end

--[[ A client read, which answers a table or nothing. One that throws names
     nothing: a press runs under the input handlers' guards, where five
     errors switch a handler off, and these are reads no live client has
     been asked for here. ]]
local function read(ask, ...)
  if ask == nil then
    return nil
  end
  local answered, value = pcall(ask, ...)
  return answered and type(value) == "table" and value or nil
end

-- A player's name as the game writes one: a capital, and the rest small.
local function as_the_game_writes(name)
  return name:sub(1, 1):upper() .. name:sub(2):lower()
end

local function new(deps)
  local self = {}
  -- The cursor set and on its way: { id, index, at, sent, attack, packet }.
  -- `at` is the first packet, `sent` how many quarter seconds have had
  -- theirs, `packet` what was injected, and `attack` whether an /attack <t>
  -- is owed once the cursor reads as that mob.
  local pending = nil
  -- The last /attack <t> sent: { id, at }.
  local attacked = nil
  -- The mob you are fighting, or nil where nothing has said. Unknown after
  -- a reload too, until the next packet that names it.
  local fighting = nil

  local function note(line)
    if deps.note ~= nil then
      deps.note(line)
    end
  end

  local function engaged()
    local player = read(deps.get_player)
    return player ~= nil and player.status == ENGAGED and player or nil
  end

  local function cursor()
    local under = read(deps.get_mob_by_target, "t")
    return under ~= nil and under.id or nil
  end

  --- The assisted player's own mob: a target word's, or the one of that name.
  local function assisted(target)
    local word = target:match("^<(%w+)>$")
    if word ~= nil then
      return read(deps.get_mob_by_target, word:lower())
    end
    local written = as_the_game_writes(target)
    return read(deps.get_mob_by_name, written) or (written ~= target and read(deps.get_mob_by_name, target) or nil)
  end

  --[[ Whether a claim is yours or a member's of your party or alliance. A
       member is known by the mob the client holds for them, as the target
       bar reads a claim, so one outside the zone counts for nothing, and a
       party that cannot be read counts nobody but you. ]]
  local function ours(claim, you)
    if claim == you.id then
      return true
    end
    local party = read(deps.get_party)
    for _, key in ipairs(party ~= nil and PARTY_KEYS or {}) do
      local member = party[key]
      if type(member) == "table" and type(member.mob) == "table" and member.mob.id == claim then
        return true
      end
    end
    return false
  end

  --- Why a mob is none the cursor can be put on, or nil for a live monster.
  local function unfit(mob)
    if mob == nil or type(mob.id) ~= "number" then
      return "is not in range"
    end
    if mob.spawn_type ~= MONSTER then
      return "is no monster"
    end
    if mob.hpp == 0 then
      return "is dead"
    end
    if mob.valid_target == false then
      return "cannot be targeted"
    end
    return nil
  end

  --- The mob to switch to: the live monster the assisted player is on, where
  --- your side has claimed it. Nil and why, where there is none.
  local function their_mob(target, you)
    local player = assisted(target)
    if player == nil then
      return nil, target .. " is not in range"
    end
    -- The client keeps a target for players alone.
    if player.is_npc == true then
      return nil, target .. " is no player"
    end
    local index = player.target_index
    if type(index) ~= "number" or index <= 0 then
      return nil, target .. " has no target"
    end
    local mob = read(deps.get_mob_by_index, index)
    local why = unfit(mob)
    if why ~= nil then
      return nil, target .. "'s target " .. why
    end
    local claim = mob.claim_id
    if type(claim) ~= "number" or claim == 0 then
      return nil, target .. "'s target is unclaimed"
    end
    if not ours(claim, you) then
      return nil, target .. "'s target is not your party's"
    end
    return mob, nil, index
  end

  --[[ Puts the cursor on a mob and answers the packet that did, for the tick
       to inject again, or nil and why not. A field the library did not know
       would silently be a zero, which is a packet that clears the cursor:
       only one seen to carry both ids where the game's own does is
       injected. ]]
  local function set_cursor(you, mob)
    local built, raw = pcall(deps.target_packet, you.id, mob.id, you.index)
    local whole = built and type(raw) == "string" and #raw >= TARGET_OFFSET + 3
    if not whole or u32(raw, PLAYER_OFFSET) ~= you.id or u32(raw, TARGET_OFFSET) ~= mob.id then
      return nil, ("no target packet for %d"):format(mob.id)
    end
    if not pcall(deps.inject_incoming, TARGET_PACKET, raw) then
      return nil, ("the target packet for %d could not be injected"):format(mob.id)
    end
    return raw
  end

  local function attack(id, how)
    attacked = { id = id, at = deps.now() }
    deps.send_command(ATTACK)
    note(("assist: /attack <t> at %d%s"):format(id, how or ""))
  end

  --- A fight is with a monster: an id that could be a player's says nothing.
  local function fight(id)
    if type(id) == "number" and id >= FIRST_NPC_ID then
      fighting = id
    end
  end

  --[[ An assist press at that target. Answers whether it was dealt with
       here: false leaves the press to the game's own /assist. ]]
  function self.press(target)
    if deps.target_packet == nil or deps.inject_incoming == nil or type(target) ~= "string" then
      return false
    end
    local you = engaged()
    if you == nil then
      return false
    end
    local mob, why, index = their_mob(target, you)
    if mob == nil then
      -- The attack an earlier press was owed goes with it.
      pending = nil
      note(("assist while engaged: %s, sent as it is"):format(why))
      return false
    end
    local id = mob.id
    if pending ~= nil and pending.id == id then
      note(("assist while engaged: %d again, nothing sent"):format(id))
      return true
    end
    pending = nil
    if cursor() == id then
      -- Only a fight known to be on another mob is switched from here.
      if fighting == nil or fighting == id then
        note(("assist while engaged: %d is under <t>, nothing sent"):format(id))
      elseif attacked ~= nil and attacked.id == id and deps.now() - attacked.at < ATTACK_SECONDS then
        note(("assist while engaged: %d again, nothing sent"):format(id))
      else
        note(("assist while engaged: %d is under <t>, the fight is on %d"):format(id, fighting))
        attack(id)
      end
      return true
    end
    local packet, failure = set_cursor(you, mob)
    if packet == nil then
      note(("assist while engaged: %s, sent as it is"):format(failure))
      return false
    end
    -- On the mob already fought the cursor had only wandered off: it is
    -- brought back, and no attack is owed.
    local owed, now = fighting ~= id, deps.now()
    pending = { id = id, index = index, at = now, sent = 1, attack = owed, packet = packet }
    note(("assist while engaged: <t> set to %d%s"):format(id, owed and "" or ", the mob already fought"))
    return true
  end

  --[[ The mob you are fighting is kept from here on: the cursor cannot say,
       being free to rest on a party member, and the client reports nothing
       else of it. A parsed 0x028: a melee round of yours names the mob it
       lands on. ]]
  function self.on_action(act)
    if type(act) ~= "table" or act.category ~= MELEE_ROUND or type(act.targets) ~= "table" then
      return
    end
    local first, you = act.targets[1], read(deps.get_player)
    if you ~= nil and act.actor_id == you.id and type(first) == "table" then
      fight(first.id)
    end
  end

  --- A raw outgoing packet: an engage or a switch of your own names the mob
  --- you mean to fight, before any swing lands on it.
  function self.on_outgoing(id, data)
    if id ~= ACTION_OUT or type(data) ~= "string" or #data < OUT_CATEGORY_OFFSET + 1 then
      return
    end
    local low, high = data:byte(OUT_CATEGORY_OFFSET, OUT_CATEGORY_OFFSET + 1)
    if FIGHTS[low + high * 256] then
      fight(u32(data, OUT_TARGET_OFFSET))
    end
  end

  --- A raw 0x029: the game's own word for the mob it has you fighting.
  function self.on_message(data)
    if type(data) ~= "string" or #data < MESSAGE_OFFSET + 1 then
      return
    end
    local low, high = data:byte(MESSAGE_OFFSET, MESSAGE_OFFSET + 1)
    -- The number's top bit is a flag, as the queue reads it.
    local you = FIGHT_MESSAGES[(low + high * 256) % 32768] and read(deps.get_player) or nil
    if you ~= nil and u32(data, MESSAGE_ACTOR_OFFSET) == you.id then
      fight(u32(data, MESSAGE_ABOUT_OFFSET))
    end
  end

  --- A change of your status: the mob is forgotten once the fight is over.
  function self.on_status(status)
    if status ~= ENGAGED then
      fighting = nil
    end
  end

  --- Once per frame: the attack a set cursor is owed, once it reads as set,
  --- and the packet again while it does not.
  function self.tick()
    if pending == nil then
      return
    end
    local now = deps.now()
    local id, owed, waited = pending.id, pending.attack, now - pending.at
    -- Idle, /attack <t> would start a fight rather than switch one.
    if engaged() == nil then
      pending = nil
      note(("assist: no longer engaged, %d left"):format(id))
    elseif cursor() == id then
      pending = nil
      -- The fight may have come to that mob while the cursor was on its way.
      if owed and fighting == id then
        note(("assist: %d is the mob already fought, no /attack <t>"):format(id))
      elseif owed then
        attack(id, (" after %.2fs"):format(waited))
      end
    elseif waited >= CURSOR_SECONDS then
      pending = nil
      note(("assist: <t> never came to %d"):format(id))
    elseif waited >= pending.sent * RESEND_SECONDS and waited <= CURSOR_SECONDS - TAKE_SECONDS then
      --[[ The packet again, with as long to take as the one seen to. The mob
           is read again first: it was a live monster at the press, and one
           that has died since would have the cursor pulled onto its corpse. ]]
      local mob = read(deps.get_mob_by_index, pending.index)
      local why = unfit(mob) or (mob.id ~= id and "is not in range" or nil)
      if why ~= nil then
        pending = nil
        note(("assist: %d %s, <t> left where it is"):format(id, why))
        return
      end
      -- A frame that ran long has one packet for the quarters it ran over.
      pending.sent = math.floor(waited / RESEND_SECONDS) + 1
      -- One that throws is one that did not take: the wait goes on.
      if pcall(deps.inject_incoming, TARGET_PACKET, pending.packet) then
        note(("assist: <t> set to %d again"):format(id))
      else
        note(("assist: the target packet for %d could not be injected again"):format(id))
      end
    end
  end

  return self
end

return new
